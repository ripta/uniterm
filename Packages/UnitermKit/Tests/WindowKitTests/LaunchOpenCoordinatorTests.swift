import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import FileRouting
import PaneModel
import Preferences
import ScriptHost
import StatusKit
import XCTest

@testable import WindowKit

private let finder = SenderIdentity(
  pid: 100, pidVersion: 1, signingIdentifier: "com.apple.finder", teamIdentifier: nil,
  isPlatformBinary: true, isAppleAnchored: true, opener: "Finder")

/// A type system that fails the test when it is asked about a path. A refused open must not look
/// up the type of a path, so it must not reach this.
private final class WatchedTypes: ContentTypeSystem, @unchecked Sendable {
  private let real = SystemContentTypes()
  private let lock = NSLock()
  private var asked: [URL] = []

  var lookups: [URL] {
    lock.withLock { asked }
  }

  func identifier(of url: URL) -> String? {
    lock.withLock { asked.append(url) }
    return real.identifier(of: url)
  }

  func identifiers(forExtension ext: String) -> [String] {
    real.identifiers(forExtension: ext)
  }

  func conforms(_ identifier: String, to other: String) -> Bool {
    real.conforms(identifier, to: other)
  }

  func isKnown(_ identifier: String) -> Bool { real.isKnown(identifier) }
}

@MainActor
private final class OpenFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-launch-open")
  let defaults: UserDefaults
  let windows: WindowSet
  let coordinator: LaunchOpenCoordinator
  let types = WatchedTypes()
  let directory: URL

  init() throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-launch-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    defaults = testDefaults.defaults

    let store = SettingsStore(defaults: defaults)
    let appearance = AppearanceController(store: store)

    let makeApplet: AppletFactory = { _, _ in FakeApplet() }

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

    // A PDF stands in for a tab file: its preparation always asks, and the question waits until a
    // test answers it, so an open can be held on its question.
    let declarations = [
      AppletTypeDeclaration(
        typeID: "terminal", displayName: "Terminal", symbolName: "terminal",
        opens: [OpenedType("public.folder", rank: .owner)]),
      AppletTypeDeclaration(
        typeID: "tabs", displayName: "Tabs", symbolName: "globe",
        opens: [OpenedType("com.adobe.pdf", rank: .owner)]),
    ]

    let box = FactoryBox()

    let factories: [String: AppletSourceFactory] = [
      "terminal": { source, start in
        let file = source.url
        box.entries.append((file, start))
        let applet = FakeApplet()
        applet.currentDirectory = start
        return applet
      }
    ]

    self.box = box

    let holder = Holder()
    self.holder = holder

    let preparations = [
      "tabs": AppletSourcePreparation(
        prepare: { _, _, _, _ in
          .success(
            PreparedSource(
              payload: 0,
              question: OpenQuestion(title: "Open?", detail: "asks.", confirmTitle: "Open")
            ))
        },
        make: { _, _, _ in FakeApplet() })
    ]

    let opener = RoutedOpener(
      windows: windows, declarations: declarations, factories: factories,
      look: testLook(types: types), patience: patient, preparations: preparations, types: types,
      store: SavedChoiceStore(defaults: defaults),
      confirmPrepared: { _, _ in
        holder.asked?.resume()
        holder.asked = nil

        return await withCheckedContinuation { holder.answer = $0 }
      })

    coordinator = LaunchOpenCoordinator(
      windows: windows, opener: opener,
      now: { holder.clock },
      openFallbackWindow: {
        holder.fallbackWindows += 1
        _ = try? holder.windows?.open()
      })

    holder.windows = windows
  }

  let box: FactoryBox
  let holder: Holder

  func cleanUp() {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    try? FileManager.default.removeItem(at: directory)
  }

  func folder(_ name: String) throws -> URL {
    let url = directory.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// Ends the launch as the app does, with a window open, then closes the window. The next open
  /// then arrives in a running app that has no window.
  func finishLaunchAndCloseEveryWindow() throws {
    _ = try windows.open()
    coordinator.launchFinished()

    for controller in windows.controllers { controller.window?.close() }
  }

  /// Waits until the coordinator's drain ends. Routing runs off the main thread, so a fixed number
  /// of yields can return before it lands, and a test of what did not happen then proves nothing.
  func settle() async {
    await coordinator.idle()
  }
}

@MainActor
private final class FactoryBox {
  var entries: [(file: URL, start: String)] = []
}

@MainActor
private final class Holder {
  var fallbackWindows = 0
  var clock: TimeInterval = 0
  weak var windows: WindowSet?

  /// Resumed when a preparation's question goes up.
  var asked: CheckedContinuation<Void, Never>?

  /// The question that is up, until a test answers it.
  var answer: CheckedContinuation<Bool, Never>?
}

@MainActor
final class LaunchOpenCoordinatorTests: XCTestCase {
  private func makeFixture() throws -> OpenFixture {
    let fixture = try OpenFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func messages(_ fixture: OpenFixture) -> [String] {
    fixture.windows.controllers.flatMap { $0.statusCenter.history.map(\.text) }
  }

  // MARK: Placement

  /// Catches a Finder open that lands in a window other than the one that was key last. The first
  /// window is key last, though the second is newer. The folder splits beside the first window's
  /// focused pane and starts there.
  func testAFinderFolderOpensBesideTheFocusedPaneOfTheMostRecentlyKeyWindow() async throws {
    let fixture = try makeFixture()
    let first = try fixture.windows.open()
    let second = try fixture.windows.open()
    fixture.windows.noteKey(first)
    fixture.coordinator.launchFinished()

    let folder = try fixture.folder("project")
    fixture.coordinator.receive([folder], from: finder)
    await fixture.settle()

    XCTAssertEqual(first.paneIDs.count, 2)
    XCTAssertEqual(second.paneIDs.count, 1)
    XCTAssertEqual(fixture.box.entries.map(\.start), [folder.path])
    XCTAssertEqual(fixture.windows.controllers.count, 2)
  }

  /// Catches a Finder open that reaches the window set with no window open. It opens one window
  /// that holds only the routed terminal.
  func testAFolderWithNoWindowOpensARoutedOnlyWindow() async throws {
    let fixture = try makeFixture()
    try fixture.finishLaunchAndCloseEveryWindow()

    fixture.coordinator.receive([try fixture.folder("project")], from: finder)
    await fixture.settle()

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(fixture.windows.controllers[0].paneIDs.count, 1)
    XCTAssertEqual(fixture.box.entries.count, 1)
    XCTAssertEqual(fixture.holder.fallbackWindows, 0)
  }

  /// Catches a package that opens as a folder. Through the Launch Services path, a bundle is
  /// refused as an unsupported type and no pane opens.
  func testAPackageIsRefusedThroughTheLaunchServicesPath() async throws {
    let fixture = try makeFixture()
    let window = try fixture.windows.open()
    fixture.coordinator.launchFinished()

    let bundle = try fixture.folder("Thing.app")
    try Data("x".utf8).write(to: bundle.appendingPathComponent("note.txt"))
    fixture.coordinator.receive([bundle], from: finder)
    await fixture.settle()

    XCTAssertTrue(fixture.box.entries.isEmpty)
    XCTAssertEqual(window.paneIDs.count, 1)
    XCTAssertFalse(messages(fixture).isEmpty)
  }

  // MARK: Cold launch

  /// Catches an open that runs before layout restore ends. It waits, reports itself pending so the
  /// layout opens no default window, and runs when the launch finishes.
  func testAnOpenBeforeRestoreWaitsAndThenReplays() async throws {
    let fixture = try makeFixture()

    fixture.coordinator.receive([try fixture.folder("project")], from: finder)
    await fixture.settle()

    XCTAssertTrue(fixture.coordinator.hasPending)
    XCTAssertTrue(fixture.windows.controllers.isEmpty)
    XCTAssertTrue(fixture.box.entries.isEmpty)

    fixture.coordinator.launchFinished()
    await fixture.settle()

    XCTAssertFalse(fixture.coordinator.hasPending)
    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(fixture.windows.controllers[0].paneIDs.count, 1)
    XCTAssertEqual(fixture.box.entries.count, 1, "one terminal, and no other shell")
    XCTAssertEqual(fixture.holder.fallbackWindows, 0)
  }

  /// Catches an open the user made counting against a budget. Twenty opens from Finder in a row
  /// all open, and no source ever holds a budget.
  func testTheUsersOwnOpensFromFinderAreNeverCounted() async throws {
    let fixture = try makeFixture()

    fixture.coordinator.launchFinished()

    for index in 0..<20 {
      fixture.coordinator.receive([try fixture.folder("p\(index)")], from: finder)
      await fixture.settle()
    }

    XCTAssertEqual(fixture.windows.programBudgets.sourceCount, 0)
    XCTAssertEqual(fixture.box.entries.count, 20)
  }

  /// Catches a launch that ends with no window when every waiting open fails. The fallback opens
  /// one.
  func testAWindowOpensWhenTheReplayLeavesNone() async throws {
    let fixture = try makeFixture()
    let missing = fixture.directory.appendingPathComponent("gone", isDirectory: true)

    fixture.coordinator.receive([missing], from: finder)
    fixture.coordinator.launchFinished()
    await fixture.settle()

    XCTAssertEqual(fixture.holder.fallbackWindows, 1)
    XCTAssertEqual(fixture.windows.controllers.count, 1)
  }

  /// Catches a fallback that opens a shell window after a warm open that failed with no window.
  /// Only the launch replay opens one.
  func testAFailedWarmOpenWithNoWindowOpensNoShell() async throws {
    let fixture = try makeFixture()
    try fixture.finishLaunchAndCloseEveryWindow()
    await fixture.settle()

    fixture.coordinator.receive(
      [fixture.directory.appendingPathComponent("gone", isDirectory: true)], from: finder)
    await fixture.settle()

    XCTAssertEqual(fixture.holder.fallbackWindows, 0)
    XCTAssertTrue(fixture.windows.controllers.isEmpty)
  }

  // MARK: Several files

  /// Catches a batch that gives up when one file fails. The good folders open one pane each, and
  /// the bad one is one summary message.
  func testABatchOpensOnePanePerFileAndSummarizesFailures() async throws {
    let fixture = try makeFixture()
    _ = try fixture.windows.open()
    fixture.coordinator.launchFinished()

    let good = [try fixture.folder("a"), try fixture.folder("b")]
    let bad = fixture.directory.appendingPathComponent("missing", isDirectory: true)

    fixture.coordinator.receive(good + [bad], from: finder)
    await fixture.settle()

    XCTAssertEqual(fixture.box.entries.count, 2)
    XCTAssertEqual(fixture.windows.controllers.flatMap(\.paneIDs).count, 3)
    XCTAssertEqual(messages(fixture).filter { $0.contains("missing") }.count, 1)
  }

  /// A web URL is not a local file. It is dropped with one message and the files beside it open.
  func testNonFileURLsAreDroppedWithOneMessage() async throws {
    let fixture = try makeFixture()
    _ = try fixture.windows.open()
    fixture.coordinator.launchFinished()

    fixture.coordinator.receive(
      [URL(string: "https://example.com")!, try fixture.folder("a")], from: finder)
    await fixture.settle()

    XCTAssertEqual(fixture.box.entries.count, 1)
    XCTAssertEqual(messages(fixture).filter { $0.contains("not local files") }.count, 1)
  }

  // MARK: The bound on program opens

  /// Catches a program that loops `uniterm open` under a session's standing allowance and queues an
  /// unbounded line of opens, each of which may raise a question of its own. Program opens that
  /// wait count against the same bound as a requester's waiting questions. Past it the window
  /// layer stops admitting opens, and an open under the allowance is busy before anything is
  /// queued. An open the user just allowed is still queued, and the user's own opens from Finder
  /// never count.
  func testProgramOpensPastTheBoundAreBusyUnlessTheUserJustAllowedThem() throws {
    let fixture = try makeFixture()
    let opener = ScriptFileOpener(windows: fixture.windows, coordinator: fixture.coordinator)
    let bound = LaunchOpenCoordinator.programOpenBound

    XCTAssertEqual(bound, 16)

    fixture.coordinator.receive([try fixture.folder("finder")], from: finder)

    for index in 0..<bound {
      XCTAssertTrue(opener.admitsOpen, "refused at \(index)")
      try opener.open(["/synthetic/\(index)"], from: nil, approval: .namedRequest)
    }

    XCTAssertEqual(fixture.coordinator.programOpensWaiting, bound)
    XCTAssertFalse(opener.admitsOpen)

    XCTAssertThrowsError(
      try opener.open(["/synthetic/late"], from: nil, approval: .standingAllowance(.testing))
    ) { error in
      XCTAssertEqual((error as? ScriptCallError)?.kind, .busy)
    }

    XCTAssertEqual(fixture.coordinator.programOpensWaiting, bound)

    try opener.open(["/synthetic/allowed"], from: nil, approval: .namedRequest)

    XCTAssertEqual(fixture.coordinator.programOpensWaiting, bound + 1)
  }

  /// Catches a bound that stops counting an open once it leaves the queue, so a program whose
  /// first open waits on a tab file's question can queue one more than the bound. The open held on
  /// its question counts, so 15 more fill the bound, and an open under a standing allowance is
  /// then busy. The answer frees it.
  func testAnOpenHeldOnItsQuestionCountsAgainstTheBound() async throws {
    let fixture = try makeFixture()
    let opener = ScriptFileOpener(windows: fixture.windows, coordinator: fixture.coordinator)
    let tabs = fixture.directory.appendingPathComponent("tabs.pdf")

    try Data("%PDF-1.4\n".utf8).write(to: tabs)

    _ = try fixture.windows.open()
    fixture.coordinator.launchFinished()

    await withCheckedContinuation { asked in
      fixture.holder.asked = asked
      try? opener.open([tabs.path], from: nil, approval: .namedRequest)
    }

    XCTAssertEqual(fixture.coordinator.programOpensWaiting, 1, "the held open is not counted")
    XCTAssertTrue(opener.admitsOpen)

    for index in 1..<LaunchOpenCoordinator.programOpenBound {
      try opener.open([tabs.path + ".\(index)"], from: nil, approval: .namedRequest)
    }

    // A path with no file, so an open the bound let through would fail at once and ask nothing.
    XCTAssertThrowsError(
      try opener.open([tabs.path + ".late"], from: nil, approval: .standingAllowance(.testing))
    ) {
      XCTAssertEqual(($0 as? ScriptCallError)?.kind, .busy)
    }

    fixture.holder.answer?.resume(returning: false)
    fixture.holder.answer = nil
    await fixture.settle()

    XCTAssertEqual(fixture.coordinator.programOpensWaiting, 0)
    XCTAssertTrue(fixture.coordinator.admitsProgramOpen)
  }
}
