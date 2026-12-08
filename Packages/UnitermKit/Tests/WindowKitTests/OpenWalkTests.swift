import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import FileRouting
import PaneModel
import Preferences
import XCTest

@testable import WindowKit

/// Records what the router hands to the system and what it asks, so no test launches an app.
@MainActor
final class RecordingHandoff: SystemHandoff {
  var app: String? = "Fixture Browser"
  var succeeds = true
  private(set) var opened: [URL] = []

  func applicationName(toOpen url: URL) -> String? { app }

  func open(_ url: URL) -> Bool {
    opened.append(url)
    return succeeds
  }
}

/// What the fixture's closures read and write. The router holds the closures, so they cannot hold
/// the fixture itself.
@MainActor
final class WalkBox {
  var type = "origin"

  /// Makes a `browser` pane that cannot take a link, so delivery to it fails.
  var browserTakesNoLinks = false
  var asked: [CloseConfirmation] = []
  var answer = true
  var chooserAnswer: String?
  var whileChoosing: (@MainActor () -> Void)?

  /// When set, a hand-off question stays up until a test answers it or its origin ends, as the
  /// real sheet does. With `ignoresLifetime`, it stays up past the end, so the router's own
  /// recheck is the only thing between a late yes and the app.
  var holds = false
  var ignoresLifetime = false
  var pending: CheckedContinuation<Bool, Never>?
  var pendingQueue: [CheckedContinuation<Bool, Never>] = []

  private var awaited = 0
  private var waiter: CheckedContinuation<Void, Never>?

  /// Returns once one more question has been asked than the last call saw.
  func nextQuestion() async {
    awaited += 1

    guard asked.count < awaited else { return }

    await withCheckedContinuation { waiter = $0 }
  }

  func questionAsked() {
    guard asked.count >= awaited, let waiter else { return }

    self.waiter = nil
    waiter.resume()
  }

  func answer(_ yes: Bool) {
    guard !pendingQueue.isEmpty else { return }

    pendingQueue.removeFirst().resume(returning: yes)
  }
}

/// Windows of fixture applets, a router over fixture declarations, and a handoff that launches
/// nothing. Panes are fixture applets with the type ID the test names, so the trees are the ones
/// each test draws and no production viewer takes part.
@MainActor
final class WalkFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-walk")
  let defaults: UserDefaults
  let windows: WindowSet
  let opener: RoutedOpener
  let handoff = RecordingHandoff()
  let directory: URL
  let box = WalkBox()

  /// With `editorOwns`, the editor claims plain text at the owner rank too, so the router asks.
  init(editorOwns: Bool = false, pathKind: @escaping PathKindReader = PathInspector.kind) throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-walk-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    defaults = testDefaults.defaults

    let store = SettingsStore(defaults: defaults)
    let appearance = AppearanceController(store: store)
    let box = box

    let makeApplet: AppletFactory = { _, _ in
      let takesLinks = box.type == "browser" && !box.browserTakesNoLinks
      let applet = takesLinks ? LinkFakeApplet() : FakeApplet()
      applet.typeID = box.type
      return applet
    }

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingWith: applet,
          directories: .testing(), makeApplet: makeApplet
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          directories: .testing(), makeApplet: makeApplet
        ).detachFromRealScreen()
      })

    let declarations = [
      AppletTypeDeclaration(
        typeID: "viewer", displayName: "Viewer", symbolName: "doc.text",
        opens: [OpenedType("public.plain-text", rank: .owner)]),
      AppletTypeDeclaration(
        typeID: "editor", displayName: "Editor", symbolName: "doc.text",
        opens: [OpenedType("public.plain-text", rank: editorOwns ? .owner : .alternate)]),
      AppletTypeDeclaration(
        typeID: "browser", displayName: "Browser", symbolName: "globe", opens: [],
        schemes: [OpenedScheme("http", rank: .owner), OpenedScheme("https", rank: .owner)]),
      AppletTypeDeclaration(
        typeID: LauncherApplet.identifier, displayName: "Launcher", symbolName: "square.grid.2x2",
        opens: [OpenedType("public.folder", rank: .owner)]),
    ]

    opener = RoutedOpener(
      windows: windows, declarations: declarations, factories: [:],
      store: SavedChoiceStore(defaults: defaults),
      chooser: { _ in
        box.whileChoosing?()
        return box.chooserAnswer
      }, pathKind: pathKind, handoff: handoff,
      confirmHandoff: { question, _, lifetime in
        box.asked.append(question)
        box.questionAsked()

        guard box.holds else { return box.answer }

        return await withCheckedContinuation { continuation in
          box.pendingQueue.append(continuation)

          if !box.ignoresLifetime {
            lifetime?.onEnd { box.answer(false) }
          }
        }
      })

    windows.routedOpener = opener
  }

  func cleanUp() {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    try? FileManager.default.removeItem(at: directory)
  }

  /// A window whose first pane is an applet of `type`.
  func window(first type: String = "origin") throws -> MainWindowController {
    box.type = type
    return try windows.open()
  }

  /// Splits `pane` and starts an applet of `type` in the new pane.
  @discardableResult
  func add(
    _ type: String, to controller: MainWindowController, from pane: NodeID, axis: Axis = .row
  ) throws -> NodeID {
    box.type = type
    return try XCTUnwrap(controller.openPane(.dataViewer, axis: axis, from: pane))
  }

  func textFile(_ name: String) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try Data("x".utf8).write(to: url)
    return url
  }

  func landed(_ route: OpenRoute) -> (controller: MainWindowController, pane: NodeID)? {
    guard case .pane(let anchor) = route else { return nil }

    return (anchor.controller, anchor.pane)
  }
}

/// The walk that every user open follows, proven on fixture applets and fixture pane trees.
@MainActor
final class OpenWalkTests: XCTestCase {
  private var fixture: WalkFixture!

  override func setUpWithError() throws {
    fixture = try WalkFixture()
  }

  override func tearDown() async throws {
    fixture.cleanUp()
  }

  private let link = URL(string: "https://example.com/page")!

  private func anchor(_ controller: MainWindowController, _ pane: NodeID) -> RouteAnchor {
    RouteAnchor(controller: controller, pane: pane)
  }

  /// Catches a walk that breaks a tie by reading order. In the flat row [browser|browser|origin],
  /// both browsers are two edges from the origin, and the adjacent one wins.
  func testAFlatRowOpensInTheAdjacentCapablePane() async throws {
    let controller = try fixture.window(first: "browser")
    let first = controller.focusedPane
    let second = try fixture.add("browser", to: controller, from: first)
    let origin = try fixture.add("origin", to: controller, from: second)

    XCTAssertEqual(controller.paneIDs, [first, second, origin])

    let route = await fixture.opener.route(link, from: anchor(controller, origin))

    XCTAssertEqual(fixture.landed(route)?.pane, second)
  }

  /// Catches a walk that ranks by shared-ancestor level. In H[A, V[O, H[C, D]]] with browsers A and
  /// C, both are three edges from O, and the browser in O's own subtree wins.
  func testADeeperSharedSplitWinsAtTheSameDistance() async throws {
    let controller = try fixture.window(first: "browser")
    let a = controller.focusedPane
    let o = try fixture.add("origin", to: controller, from: a)
    let c = try fixture.add("browser", to: controller, from: o, axis: .column)
    try fixture.add("origin", to: controller, from: c)

    let distances = controller.paneArea.tree.edgeDistances(from: o)

    XCTAssertEqual(distances[a], distances[c])

    let route = await fixture.opener.route(link, from: anchor(controller, o))

    XCTAssertEqual(fixture.landed(route)?.pane, c)
  }

  /// Catches a walk that skips the origin. An origin that can open the target takes it.
  func testTheOriginIsCheckedFirst() async throws {
    let controller = try fixture.window(first: "browser")
    let origin = controller.focusedPane

    try fixture.add("browser", to: controller, from: origin)

    let route = await fixture.opener.route(link, from: anchor(controller, origin))

    XCTAssertEqual(fixture.landed(route)?.pane, origin)
  }

  /// Catches a walk that reaches into another window. The only browser is in the second window, so
  /// the origin's window has no capable pane, and the user is asked.
  func testTheWalkNeverLeavesTheOriginsWindow() async throws {
    let first = try fixture.window()
    _ = try fixture.window(first: "browser")

    let route = await fixture.opener.route(link, from: anchor(first, first.focusedPane))

    guard case .handedToSystem = route else { return XCTFail("expected a hand-off, got \(route)") }

    XCTAssertEqual(fixture.box.asked.count, 1)
  }

  /// Catches an open with no origin that starts anywhere but the most recently key window's focused
  /// pane.
  func testAnOpenWithNoOriginStartsAtTheMostRecentlyKeyWindow() async throws {
    let older = try fixture.window(first: "browser")
    let newer = try fixture.window(first: "browser")

    fixture.windows.noteKey(newer)

    let route = await fixture.opener.route(link, from: nil)

    XCTAssertTrue(fixture.landed(route)?.controller === newer)
    XCTAssertEqual(fixture.landed(route)?.pane, newer.focusedPane)

    fixture.windows.noteKey(older)

    let again = await fixture.opener.route(link, from: nil)

    XCTAssertTrue(fixture.landed(again)?.controller === older)
  }

  /// Catches an origin pane that closes while the user answers a chooser and is then used anyway.
  /// The open falls back to the window that was key last. The stale origin's own window also holds
  /// a viewer, so a walk from the stale origin would land there.
  func testAnOriginThatClosesInFlightFallsBackToTheNoOriginAnchor() async throws {
    fixture.cleanUp()
    fixture = try WalkFixture(editorOwns: true)

    let stale = try fixture.window()
    let staleOrigin = stale.focusedPane
    try fixture.add("viewer", to: stale, from: staleOrigin)

    let live = try fixture.window(first: "viewer")

    fixture.windows.noteKey(live)

    fixture.box.chooserAnswer = "viewer"
    fixture.box.whileChoosing = { [stale] in stale.closePane(staleOrigin, appletEnded: true) }

    let route = await fixture.opener.route(
      try fixture.textFile("a.txt"), from: anchor(stale, staleOrigin))

    XCTAssertFalse(stale.contains(pane: staleOrigin))
    XCTAssertTrue(fixture.landed(route)?.controller === live)
    XCTAssertEqual(fixture.landed(route)?.pane, live.focusedPane)
  }

  /// Catches a pane inside a controller-owned group that the user's own open lands in. The owned
  /// browser is nearer, and the farther browser outside every group wins.
  func testAPaneInAControllerOwnedGroupIsNeverACandidate() async throws {
    let controller = try fixture.window(first: "browser")
    let far = controller.focusedPane
    let origin = try fixture.add("origin", to: controller, from: far)

    let applet = FakeApplet()
    applet.typeID = "browser"

    let owned = try controller.paneArea.split(
      origin, .row, adding: applet, for: GroupOwner(connection: 7))

    XCTAssertNotNil(controller.owner(of: owned))

    let distances = controller.paneArea.tree.edgeDistances(from: origin)

    XCTAssertLessThan(try XCTUnwrap(distances[owned]), try XCTUnwrap(distances[far]))

    let route = await fixture.opener.route(link, from: anchor(controller, origin))

    XCTAssertEqual(fixture.landed(route)?.pane, far)
  }

  /// Catches a `file:` URL matched by its scheme. A browser pane is nearest, and the file still
  /// goes to the viewer that owns its type.
  func testAFileURLIsMatchedAsAFileNotByScheme() async throws {
    let controller = try fixture.window(first: "browser")
    let browser = controller.focusedPane
    let origin = try fixture.add("origin", to: controller, from: browser)
    let viewer = try fixture.add("viewer", to: controller, from: origin)

    let file = try fixture.textFile("a.txt")

    XCTAssertTrue(file.isFileURL)

    let route = await fixture.opener.route(file, from: anchor(controller, origin))

    XCTAssertEqual(fixture.landed(route)?.pane, viewer)
  }

  /// Catches a saved per-type choice that a nearer pane of another applet overrides. The viewer owns
  /// plain text and is adjacent. The saved choice names the editor, which is farther.
  func testASavedChoiceIsHonoredWhenAnotherAppletIsNearer() async throws {
    fixture.defaults.set(
      ["public.plain-text": "editor"], forKey: SavedChoiceStore.defaultsKey)

    let controller = try fixture.window(first: "editor")
    let editor = controller.focusedPane
    let origin = try fixture.add("origin", to: controller, from: editor)
    try fixture.add("viewer", to: controller, from: origin)

    let route = await fixture.opener.route(
      try fixture.textFile("a.txt"), from: anchor(controller, origin))

    XCTAssertEqual(fixture.landed(route)?.pane, editor)
  }

  /// Catches a saved choice that falls back to a nearer applet when its own has no pane. The caller
  /// gets a new pane of the saved applet, not the viewer beside the origin.
  func testASavedChoiceWithNoPaneAsksForANewPaneOfThatApplet() async throws {
    fixture.defaults.set(
      ["public.plain-text": "editor"], forKey: SavedChoiceStore.defaultsKey)

    let controller = try fixture.window()
    let origin = controller.focusedPane
    try fixture.add("viewer", to: controller, from: origin)

    let route = await fixture.opener.route(
      try fixture.textFile("a.txt"), from: anchor(controller, origin))

    guard case .newPane(_, let type, _, _) = route else { return XCTFail("got \(route)") }

    XCTAssertEqual(type, "editor")
  }

  /// Catches a file that opens in place in an applet that cannot take a file as its source. A
  /// launcher pane declared for folders is no candidate for a file, but is for a URL walk.
  func testAFileIsCapableInPlaceOnlyInAnAppletThatReplacesItsSource() throws {
    let controller = try fixture.window()
    let origin = controller.focusedPane

    controller.openLauncher(axis: .row, from: origin)

    let launcher = LauncherApplet.identifier
    let from = anchor(controller, origin)

    XCTAssertNil(OpenWalk.destination(appletTypeID: launcher, kind: .file, from: from))
    XCTAssertNotNil(OpenWalk.destination(appletTypeID: launcher, kind: .url, from: from))
  }

  /// Catches a folder that goes to a running pane of the applet. The launcher stands in for the
  /// terminal, which never takes a folder in place, so the caller is asked for a new pane.
  func testAFolderWhoseAppletNeverTakesAFileInPlaceAsksForANewPane() async throws {
    let controller = try fixture.window()
    let origin = controller.focusedPane

    controller.openLauncher(axis: .row, from: origin)

    let route = await fixture.opener.route(fixture.directory, from: anchor(controller, origin))

    guard case .newPane(_, let type, _, _) = route else { return XCTFail("got \(route)") }

    XCTAssertEqual(type, LauncherApplet.identifier)
  }

  /// Catches a long link that fills the question, and one whose end is cut with no mark. The detail
  /// shows the start of the address and an ellipsis.
  func testALongLinkIsShortenedInTheQuestion() async throws {
    let controller = try fixture.window()
    let long = try XCTUnwrap(
      URL(string: "https://example.com/" + String(repeating: "a", count: 500)))

    fixture.box.answer = false

    _ = await fixture.opener.route(long, from: anchor(controller, controller.focusedPane))

    let detail = try XCTUnwrap(fixture.box.asked.first).detail

    XCTAssertLessThan(detail.count, 400)
    XCTAssertTrue(detail.hasSuffix("\u{2026}"))
  }

  /// Catches a URL with no capable pane that opens anything without asking, or that cancels badly.
  /// The question names the app, and cancel hands nothing to the system.
  func testNoCapablePaneAsksOnceAndCancelDoesNothing() async throws {
    let controller = try fixture.window()

    fixture.box.answer = false

    let route = await fixture.opener.route(link, from: anchor(controller, controller.focusedPane))

    guard case .cancelled = route else { return XCTFail("got \(route)") }

    XCTAssertEqual(fixture.box.asked.count, 1)
    XCTAssertTrue(try XCTUnwrap(fixture.box.asked.first).title.contains("Fixture Browser"))
    XCTAssertEqual(fixture.handoff.opened, [])

    fixture.box.answer = true

    let accepted = await fixture.opener.route(
      link, from: anchor(controller, controller.focusedPane))

    guard case .handedToSystem(let url) = accepted else { return XCTFail("got \(accepted)") }

    XCTAssertEqual(url, link)
    XCTAssertEqual(fixture.handoff.opened, [link])
  }

  /// Catches a `mailto:` link that asks. The mail app opens with no question.
  func testMailtoOpensWithoutAQuestion() async throws {
    let controller = try fixture.window()
    let mail = URL(string: "mailto:someone@example.com")!

    let route = await fixture.opener.route(mail, from: anchor(controller, controller.focusedPane))

    guard case .handedToSystem = route else { return XCTFail("got \(route)") }

    XCTAssertEqual(fixture.box.asked.count, 0)
    XCTAssertEqual(fixture.handoff.opened, [mail])
  }

  /// Catches a link whose scheme no app handles, which has nothing to hand off and says so.
  func testASchemeNoAppHandlesIsRefusedWithoutAQuestion() async throws {
    let controller = try fixture.window()

    fixture.handoff.app = nil

    let route = await fixture.opener.route(
      URL(string: "nothing://x")!, from: anchor(controller, controller.focusedPane))

    guard case .refused = route else { return XCTFail("got \(route)") }

    XCTAssertEqual(fixture.box.asked.count, 0)
    XCTAssertEqual(fixture.handoff.opened, [])
  }

  /// Catches a new pane that a caller places beside a pane that closed while the user chose. The
  /// route carries the origin as it stood after the wait, so the stale pane is never named.
  func testANewPaneCarriesTheOriginCheckedAfterTheWait() async throws {
    fixture.cleanUp()
    fixture = try WalkFixture(editorOwns: true)

    let stale = try fixture.window()
    let staleOrigin = stale.focusedPane
    try fixture.add("origin", to: stale, from: staleOrigin)

    let live = try fixture.window()

    fixture.windows.noteKey(live)

    fixture.box.chooserAnswer = "viewer"
    fixture.box.whileChoosing = { [stale] in stale.closePane(staleOrigin, appletEnded: true) }

    let route = await fixture.opener.route(
      try fixture.textFile("a.txt"), from: anchor(stale, staleOrigin))

    guard case .newPane(_, _, _, let origin) = route else { return XCTFail("got \(route)") }

    XCTAssertTrue(origin?.controller === live)
    XCTAssertEqual(origin?.pane, live.focusedPane)

    let kept = try fixture.window()

    fixture.box.whileChoosing = nil

    let again = await fixture.opener.route(
      try fixture.textFile("b.txt"), from: anchor(kept, kept.focusedPane))

    guard case .newPane(_, _, _, let sameOrigin) = again else { return XCTFail("got \(again)") }

    XCTAssertTrue(sameOrigin?.controller === kept)
  }

  /// Catches a program's open that borrows the user's focus. A program whose pane is gone, or that
  /// names none, is refused by name before any file is looked at or any question asked, even with
  /// a window open that holds a capable pane.
  func testAProgramNeverFallsBackToTheUsersFocus() async throws {
    let spy = PathSpy()
    fixture.cleanUp()
    fixture = try WalkFixture(pathKind: spy.reader)

    let window = try fixture.window(first: "browser")
    let other = try fixture.window(first: "viewer")
    let gone = other.focusedPane
    try fixture.add("origin", to: other, from: gone)

    fixture.windows.noteKey(window)
    other.closePane(gone, appletEnded: true)

    let file = try fixture.textFile("a.txt")

    for target in [link, file] {
      for from in [nil, anchor(other, gone)] {
        let route = await fixture.opener.route(target, from: from, caller: .program)

        guard case .refused(let message) = route else { return XCTFail("got \(route)") }

        XCTAssertEqual(message, RoutedOpener.sourcePaneGone)
      }
    }

    XCTAssertEqual(spy.looked, [])
    XCTAssertEqual(fixture.box.asked.count, 0)
    XCTAssertEqual(fixture.handoff.opened, [])

    let user = await fixture.opener.route(link, from: anchor(other, gone))

    XCTAssertTrue(fixture.landed(user)?.controller === window)
  }

  /// Catches a program that hands a link to macOS when no pane opens it. The user's open asks. A
  /// program's open is refused and asks nothing.
  func testAProgramWithNoCapablePaneIsRefusedAndNeverHandsOff() async throws {
    let controller = try fixture.window()

    let route = await fixture.opener.route(
      link, from: anchor(controller, controller.focusedPane), caller: .program)

    guard case .refused = route else { return XCTFail("got \(route)") }

    XCTAssertEqual(fixture.box.asked.count, 0)
    XCTAssertEqual(fixture.handoff.opened, [])

    let browser = try fixture.window(first: "browser")
    let ok = await fixture.opener.route(
      link, from: anchor(browser, browser.focusedPane), caller: .program)

    XCTAssertEqual(fixture.landed(ok)?.pane, browser.focusedPane)
  }

  /// Catches a program's open that walks to a pane the user made. The program's own pane is not a
  /// browser, and a user's browser sits right beside it. The open is refused by name, and the
  /// browser is not reached. The user's open from the same pane still walks to that browser.
  func testAProgramsOpenNeverWalksToAUsersPane() async throws {
    let controller = try fixture.window(first: "origin")
    let origin = controller.focusedPane
    let users = try fixture.add("browser", to: controller, from: origin)

    let program = await fixture.opener.route(
      link, from: anchor(controller, origin), caller: .program)

    guard case .refused(let message) = program else { return XCTFail("got \(program)") }

    XCTAssertEqual(message, "No pane opens https links.")
    XCTAssertEqual(fixture.box.asked.count, 0)
    XCTAssertEqual(fixture.handoff.opened, [])

    let user = await fixture.opener.route(link, from: anchor(controller, origin))

    XCTAssertEqual(fixture.landed(user)?.pane, users)

    let other = try fixture.add("browser", to: controller, from: users)
    let named = await fixture.opener.route(link, from: anchor(controller, users), caller: .program)

    XCTAssertEqual(fixture.landed(named)?.pane, users)
    XCTAssertNotEqual(fixture.landed(named)?.pane, other)
  }
}
