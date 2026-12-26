import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import LayoutKit
import PaneModel
import Preferences
import ProcessInspection
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// Real windows and panes, with fake applets, behind the window side of the host API. Each test
/// builds its own set, so a window's ID and its panes' IDs are the ones a script would see.
///
/// Unless a test says otherwise, the script acts for the first window's first pane, which the user
/// has made remote-controlled. The fake applet type and the launcher declare remote control here,
/// so a test can make any of its panes a source or a member.
/// The paths a directory check saw, in order. A check runs off the main thread.
final class CheckLog: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String] = []

  func record(_ path: String) { lock.withLock { seen.append(path) } }

  var paths: [String] { lock.withLock { seen } }
}

/// The maker of the applets a restored layout builds, which a fixture's init can name before every
/// property is set.
@MainActor
final class RestoredAppletBox {
  var make: @MainActor () -> FakeApplet = { FakeApplet() }

  /// Applet types whose restore fails, so their panes restore as placeholders.
  var refused: Set<String> = []

  func restore(_ description: AppletDescription) throws -> any Applet {
    guard !refused.contains(description.type) else {
      throw AppletRestoreError.unsupported("a test refuses \(description.type)")
    }

    return make()
  }
}

@MainActor
final class ScriptingFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-scripting-test")
  let defaults: UserDefaults
  let store: SettingsStore
  let windows: WindowSet
  let scripting: WindowScripting
  let directories: DirectoryResolver

  /// Makes the applet for each pane a restored layout holds. A test replaces it to restore panes
  /// that record who owns their tabs.
  let restoredBox: RestoredAppletBox

  /// The choices the factory was asked for, oldest first.
  private(set) var choices: [AppletChoice] = []

  /// The directory each applet was asked to start in, oldest first.
  private(set) var requested: [String?] = []

  /// The same starts, with whether each was resolved or held.
  private(set) var requestedStarts: [StartDirectory?] = []

  /// The applets made, oldest first.
  private(set) var made: [FakeApplet] = []

  /// Makes the applet for the next request. A test replaces it to hand out a different stand-in.
  var make: @MainActor () -> FakeApplet = { FakeApplet() }

  /// Makes the applet for a choice a test wants a real applet for. Nil leaves the choice to `make`.
  var makeReal: @MainActor (AppletChoice) -> (any Applet)? = { _ in nil }

  /// Who the calls come from. `openWindow` sets it to the first window's first pane.
  var caller = ScriptCaller(connection: 1, window: 0, pane: NodeID(rawValue: 0))

  static let declarations = [
    AppletTypeDeclaration(
      typeID: "fake", displayName: "Fake", symbolName: "questionmark", opens: [],
      controlSupport: [.remoteControlled]),
    AppletTypeDeclaration(
      typeID: LauncherApplet.identifier, displayName: "Launcher", symbolName: "plus", opens: [],
      controlSupport: [.remoteControlled]),
    AppletTypeDeclaration(
      typeID: "terminal", displayName: "Terminal", symbolName: "terminal", opens: [],
      controlSupport: [.remoteControlled]),
    AppletTypeDeclaration(
      typeID: "data-viewer", displayName: "Data Viewer", symbolName: "tablecells", opens: []),
    AppletTypeDeclaration(
      typeID: "viewer", displayName: "Viewer", symbolName: "doc", opens: [],
      controlSupport: [.remoteControlled]),
  ]

  init(
    windowIDs: WindowIDSource = WindowIDSource(),
    directoryExists: @escaping @Sendable (String) -> Bool = { _ in true },
    look: DirectoryResolver.Look? = nil,
    declarations: [AppletTypeDeclaration] = ScriptingFixture.declarations
  ) {
    let defaults = testDefaults.defaults
    let store = SettingsStore(defaults: defaults)
    let appearance = AppearanceController(store: store)
    let directories = DirectoryResolver(
      look: look ?? DirectoryResolver.blocking(directoryExists), home: "/synthetic/home")

    self.defaults = defaults
    self.store = store
    self.directories = directories

    var factory: AppletFactory = { _, _ in FakeApplet() }
    let restoredBox = RestoredAppletBox()

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRestoredController: { identifier, restored in
        MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: declarations, content: .restored(restored),
          restorers: .testing { description in try restoredBox.restore(description) },
          paletteExecutor: InlinePaletteExecutor.make(), directories: directories,
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      },
      makePreparedController: { identifier, prepared in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: declarations, opening: prepared,
          paletteExecutor: InlinePaletteExecutor.make(), directories: directories,
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      },
      makePoppedController: { identifier, pane, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: declarations, startingWith: applet, preservingPane: pane,
          paletteExecutor: InlinePaletteExecutor.make(), directories: directories,
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      },
      windowIDs: windowIDs,
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          appletTypes: declarations,
          paletteExecutor: InlinePaletteExecutor.make(), directories: directories,
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      })

    windows.programPanes = WindowSet.ProgramPanes(
      declarations: declarations,
      makeApplet: { choice, directory in try factory(choice, directory) })
    scripting = WindowScripting(windows: windows, directories: directories)
    self.restoredBox = restoredBox

    factory = { [unowned self] choice, directory in
      choices.append(choice)
      requested.append(directory?.path)
      requestedStarts.append(directory)

      if let real = makeReal(choice) { return real }

      let applet = make()
      made.append(applet)

      return applet
    }
  }

  func cleanUp() {
    for controller in windows.controllers {
      controller.window?.close()
    }

    testDefaults.discard()
  }

  /// Opens a window and returns its controller and a reference to its first pane. The first
  /// window's first pane becomes the caller's, remote-controlled.
  func openWindow(enabled: Bool = true) throws -> (MainWindowController, ScriptPaneReference) {
    let controller = try windows.open()
    let pane = ScriptPaneReference(
      window: controller.scriptWindowID, pane: controller.focusedPane.rawValue)

    controller.window?.contentView?.layoutSubtreeIfNeeded()

    if windows.controllers.count == 1 {
      caller = ScriptCaller(connection: 1, window: pane.window, pane: controller.focusedPane)

      if enabled { controller.enableRemoteControl(controller.focusedPane) }
    }

    return (controller, pane)
  }

  // The calls as a script makes them, from `caller` unless a test names another.

  func listWindows(as who: ScriptCaller? = nil) throws -> ScriptValue {
    try scripting.listWindows(caller: who ?? caller)
  }

  func listPanes(window: UInt64, as who: ScriptCaller? = nil) throws -> ScriptValue {
    try scripting.listPanes(window: windowIdentity(window), caller: who ?? caller)
  }

  /// The identity a program names a window by. A window number that is not open has one too, which
  /// names nothing.
  func windowIdentity(_ window: UInt64) -> String { windows.windowIdentity(window) }

  /// The target that names a pane, by the identity the set gives it.
  func target(_ pane: ScriptPaneReference) -> ScriptTarget { windows.target(pane) }

  /// A layout leaf that names a pane already open, by its identity. The pane is in the caller's
  /// window unless a test names another.
  func leaf(_ pane: NodeID, in window: UInt64? = nil) -> String {
    let identity = windows.paneIdentity(pane, in: window ?? caller.window ?? 0)

    return #"{"pane-id":"\#(identity)"}"#
  }

  /// The target that names a tab of a pane.
  func target(_ pane: ScriptPaneReference, tab: AppletTabID) -> ScriptTarget {
    windows.target(window: pane.window, pane: NodeID(rawValue: pane.pane), tab: tab)
  }

  /// The pane an identity in a reply names, or nil for one that names no pane.
  func pane(of identity: ScriptValue?) -> NodeID? { windows.pane(of: identity) }

  /// The tab an identity in a reply names, or nil for one that names no tab.
  func tab(of identity: ScriptValue?) -> AppletTabID? { windows.tab(of: identity) }

  func openPane(
    kind: String, beside: ScriptPaneReference, axis: ScriptAxis?, directory: String?,
    access: ScriptPaneAccess = .disconnected, as who: ScriptCaller? = nil,
    stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    try await openPane(
      kind: kind, target: target(beside), axis: axis, directory: directory, access: access, as: who,
      stillAllowed: stillAllowed)
  }

  func openPane(
    kind: String, target: ScriptTarget, axis: ScriptAxis? = nil, directory: String? = nil,
    access: ScriptPaneAccess = .disconnected, as who: ScriptCaller? = nil,
    stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    try await scripting.openPane(
      kind: kind, beside: target, axis: axis, directory: directory, access: access,
      caller: who ?? caller, stillAllowed: stillAllowed)
  }

  func openTab(
    pane: ScriptPaneReference, directory: String?, as who: ScriptCaller? = nil,
    stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    try await scripting.openTab(
      pane: target(pane), directory: directory, caller: who ?? caller, stillAllowed: stillAllowed)
  }

  @discardableResult
  func prepareSend(to pane: ScriptPaneReference, as who: ScriptCaller? = nil) throws
    -> ScriptPaneReference
  {
    try scripting.prepareSend(to: sendTarget(pane), caller: who ?? caller)
  }

  @discardableResult
  func send(to pane: ScriptPaneReference, file: URL, as who: ScriptCaller? = nil) throws
    -> ScriptSend
  {
    try scripting.send(to: sendTarget(pane), file: file, caller: who ?? caller)
  }

  /// What a send names. An applet with tabs is sent to through its selected tab, and any other
  /// through its pane.
  private func sendTarget(_ pane: ScriptPaneReference) -> ScriptTarget {
    guard let controller = windows.controller(forScriptWindow: pane.window),
      let applet = controller.paneArea.applet(for: NodeID(rawValue: pane.pane)),
      applet is any TabAddressing
    else { return target(pane) }

    return target(pane, tab: applet.publishedTabs.selected)
  }

  /// Opens a pane the caller owns, remote-controlled, beside `pane`, and returns its ID.
  func openOwned(beside pane: ScriptPaneReference, as who: ScriptCaller? = nil) async throws
    -> NodeID
  {
    let reply = try await openPane(
      kind: "terminal", beside: pane, axis: nil, directory: nil, access: .remoteControlled,
      as: who)

    guard case .record(let fields) = reply, let owned = self.pane(of: fields["pane-id"]) else {
      throw ScriptCallError.failed("no pane in \(reply)")
    }

    return owned
  }
}

@MainActor
final class WindowScriptingTests: XCTestCase {
  private func makeFixture(
    windowIDs: WindowIDSource = WindowIDSource(),
    directoryExists: @escaping @Sendable (String) -> Bool = { _ in true }
  ) -> ScriptingFixture {
    let fixture = ScriptingFixture(windowIDs: windowIDs, directoryExists: directoryExists)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func record(_ value: ScriptValue) throws -> [String: ScriptValue] {
    guard case .record(let fields) = value else {
      XCTFail("expected a record, got \(value)")
      return [:]
    }

    return fields
  }

  private func array(_ value: ScriptValue) throws -> [ScriptValue] {
    guard case .array(let elements) = value else {
      XCTFail("expected an array, got \(value)")
      return []
    }

    return elements
  }

  private func assertError(
    _ kind: ScriptFailureKind, _ fragment: String? = nil, file: StaticString = #filePath,
    line: UInt = #line, _ body: () async throws -> Any
  ) async {
    do {
      let value = try await body()
      XCTFail("the call succeeded with \(value)", file: file, line: line)
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, kind, error.text, file: file, line: line)

      if let fragment {
        XCTAssertTrue(error.text.contains(fragment), error.text, file: file, line: line)
      }
    } catch {
      XCTFail("the call threw \(error)", file: file, line: line)
    }
  }

  // MARK: Lists

  /// Catches a caller that learns about windows other than its own, or a window ID that is not
  /// the one the window answers to. The caller's binding names its own pane and its control.
  func testListWindowsReportsOnlyTheCallersOwnWindow() async throws {
    let fixture = makeFixture()
    let (first, pane) = try fixture.openWindow()
    _ = try fixture.openWindow()

    first.window?.title = "Synthetic first"

    let listed = try array(try fixture.listWindows())

    XCTAssertEqual(listed.count, 1)

    let entry = try record(listed[0])

    XCTAssertEqual(entry["window-id"], .string(fixture.windowIdentity(first.scriptWindowID)))
    XCTAssertEqual(fixture.pane(of: entry["pane-id"]), NodeID(rawValue: pane.pane))
    XCTAssertNil(entry["window"], "a number rides under a key that now names an identity")
    XCTAssertNil(entry["pane"])
    XCTAssertEqual(entry["control"], .string("remote-controlled"))
    XCTAssertEqual(entry["title"], .string("Synthetic first"))
    XCTAssertNotNil(entry["key"])
    XCTAssertTrue(first.scriptWindowID > 0 && first.scriptWindowID <= ScriptProtocol.maxID)
  }

  /// Catches a controller zoom that is refused in a window that is not key, that leaves the focus
  /// mark on a hidden pane, or that rebuilds a pane view as it hides the others. Zoom answers with
  /// its outcome and the zoom report, and a second zoom is refused as already zoomed. It cannot
  /// prove the keyboard, since a package test cannot make a window key.
  func testControllerZoomInNonKeyWindowMovesTheFocusMarkAndKeepsViews() async throws {
    let fixture = makeFixture()
    let (controller, source) = try fixture.openWindow()
    let opened = try record(
      try await fixture.openPane(
        kind: "terminal", beside: source, axis: nil, directory: nil, access: .remoteControlled))
    let pane = try XCTUnwrap(fixture.pane(of: opened["pane-id"]))
    let target = fixture.target(ScriptPaneReference(window: source.window, pane: pane.rawValue))
    let sourcePane = NodeID(rawValue: source.pane)
    let sourceView = try XCTUnwrap(controller.paneArea.paneView(for: sourcePane))
    let paneView = try XCTUnwrap(controller.paneArea.paneView(for: pane))

    controller.paneArea.focus(sourcePane, keyboard: false)

    XCTAssertFalse(controller.window?.isKeyWindow == true)
    let notMember = try fixture.scripting.setPaneZoom(
      true, target: fixture.target(source), caller: fixture.caller)
    XCTAssertEqual(try record(notMember)["outcome"], .string("not-a-member"))

    let zoomed = try fixture.scripting.setPaneZoom(true, target: target, caller: fixture.caller)
    XCTAssertEqual(try record(zoomed)["outcome"], .string("zoomed"))
    XCTAssertEqual(controller.focusedPane, pane)
    XCTAssertEqual(paneView.frame, controller.paneArea.bounds)
    XCTAssertTrue(sourceView.isHidden)

    let alreadyZoomed = try fixture.scripting.setPaneZoom(
      true, target: target, caller: fixture.caller)
    let fields = try record(alreadyZoomed)
    XCTAssertEqual(fields["outcome"], .string("already-zoomed"))
    let report = try XCTUnwrap(fields["zoom"])
    XCTAssertEqual(try record(report)["origin"], .string("this-run"))
    XCTAssertEqual(try record(try array(fixture.listWindows())[0])["zoom"], report)

    controller.paneArea.focus(sourcePane, keyboard: false)
    XCTAssertNil(controller.paneArea.zoom)
    XCTAssertFalse(sourceView.isHidden)
    XCTAssertTrue(controller.paneArea.paneView(for: pane) === paneView)
  }

  /// Catches a pane listing that leaves out the applet type, the control, the title, the directory
  /// the applet reports, or a tab, and a directory that shows up for an applet that reports none. A
  /// tab keeps its identity from one listing to the next. A pane the user opened is not the
  /// caller's, so it is left out.
  func testListPanesReportsTypeTitleDirectoryAndTabs() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.title = "Synthetic title"
      applet.currentDirectory = "/synthetic/here"
      applet.tabCount = 2
      return applet
    }

    let (controller, pane) = try fixture.openWindow()

    fixture.make = { FakeApplet() }

    let second = try await fixture.openOwned(beside: pane)
    _ = try XCTUnwrap(controller.openPane(.dataViewer, axis: .row))

    let panes = try array(try fixture.listPanes(window: pane.window))

    XCTAssertEqual(panes.count, 2)

    let first = try record(panes[0])

    XCTAssertEqual(fixture.pane(of: first["pane-id"]), NodeID(rawValue: pane.pane))
    XCTAssertEqual(first["window-id"], .string(fixture.windowIdentity(pane.window)))
    XCTAssertEqual(first["owner"], .string("user"))
    XCTAssertEqual(first["applet"], .string("fake"))
    XCTAssertEqual(first["control"], .string("remote-controlled"))
    XCTAssertEqual(first["title"], .string("Synthetic title"))
    XCTAssertEqual(first["held-directory"], .string("/synthetic/here"))
    XCTAssertNil(first["directory"], "the old key is retired")

    let tabs = try array(try XCTUnwrap(first["tabs"]))

    XCTAssertEqual(tabs.count, 2)
    XCTAssertEqual(try record(tabs[0])["selected"], .bool(true))
    XCTAssertEqual(try record(tabs[1])["selected"], .bool(false))

    XCTAssertNil(try record(panes[1])["held-directory"])
    XCTAssertEqual(fixture.pane(of: try record(panes[1])["pane-id"]), second)
    XCTAssertEqual(try record(panes[1])["owner"], .string("me"))

    let again = try array(try fixture.listPanes(window: pane.window))
    let againTabs = try array(try XCTUnwrap(try record(again[0])["tabs"]))

    XCTAssertEqual(againTabs, tabs, "a tab changed its identity between two listings")
  }

  /// Catches a listing of a window that is gone, or never was, that answers with panes. It must
  /// answer nothing.
  func testListPanesOfAWindowThatIsNotOpenIsNil() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    controller.window?.close()

    XCTAssertEqual(try fixture.listPanes(window: pane.window), .null)
    XCTAssertEqual(try fixture.listPanes(window: 12345), .null)
    XCTAssertEqual(try fixture.listPanes(window: UInt64.max), .null)
  }

  /// Catches a presenter display that follows the key window, or a rule that names a wrong pair.
  /// The primary display is the one at the origin. The audience display is the other one, and only
  /// when exactly two separate displays are in use. A mirror set, one display, and three or more
  /// each name no audience display, and each has an outcome of its own.
  func testPresenterDisplayPolicyUsesArrangementInsteadOfFocus() {
    let primary = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let audience = NSRect(x: -1920, y: 120, width: 1920, height: 1080)

    let both = PresenterDisplays(
      frames: [audience, primary], mirrored: false, separateSpaces: true)
    XCTAssertEqual(both.primary, primary)
    XCTAssertEqual(both.audience, audience)
    XCTAssertEqual(both.outcome, .fullScreen)
    XCTAssertEqual(
      PresenterDisplays(frames: [audience, primary], mirrored: false, separateSpaces: false)
        .outcome,
      .sharedSpaces)
    XCTAssertEqual(
      PresenterDisplays(frames: [primary], mirrored: true, separateSpaces: true).outcome,
      .mirroredDisplays)
    XCTAssertEqual(
      PresenterDisplays(frames: [primary], mirrored: false, separateSpaces: true).outcome,
      .oneDisplay)
    XCTAssertEqual(
      PresenterDisplays(
        frames: [primary, audience, audience.offsetBy(dx: -1920, dy: 0)],
        mirrored: false, separateSpaces: true
      ).outcome, .noAudienceDisplay)
  }

  /// Catches a run that reaches a window it did not open, or that opens a second. One display
  /// refuses the notes window and keeps the allowance. A layout that names an open pane is refused,
  /// since the window holds only new panes. Placement moves the source window to the audience
  /// display. The opened window holds a source-less group the run owns, and lists as opened. A
  /// stranger sees nothing in it. Closing the notes window leaves the source under the run's
  /// control and uses up the allowance.
  func testPresenterCanReachItsFreshWindowOnceAndClosingNotesLeavesSourceControl() async throws {
    let fixture = makeFixture()
    let (source, binding) = try fixture.openWindow()
    let slide = try await fixture.openOwned(beside: binding)
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)
    let audience = primary.offsetBy(dx: 1200, dy: 0)
    let layout = #"{"open":"terminal","control":"remote-controlled"}"#

    func open(_ plan: String = layout) async throws -> ScriptValue {
      try await fixture.scripting.openWindow(
        layout: plan, caller: fixture.caller, powers: { [] }, stillAllowed: {})
    }

    fixture.windows.presenterDisplays = {
      PresenterDisplays(frames: [primary], mirrored: false, separateSpaces: false)
    }
    let refused = try await open()
    XCTAssertEqual(try record(refused)["outcome"], .string("one-display"))
    XCTAssertEqual(fixture.windows.controllers.count, 1)

    fixture.windows.presenterDisplays = {
      PresenterDisplays(frames: [audience, primary], mirrored: false, separateSpaces: false)
    }

    await assertError(.badArgument) {
      try await open(fixture.leaf(NodeID(rawValue: binding.pane)))
    }
    XCTAssertEqual(fixture.windows.controllers.count, 1)

    let placed = try await fixture.scripting.placeWindow(caller: fixture.caller, stillAllowed: {})
    XCTAssertEqual(try record(placed)["outcome"], .string("shared-spaces"))
    XCTAssertEqual(source.window?.frame, audience, "the source window did not move to the audience")
    let opened = try await open()
    XCTAssertEqual(try record(opened)["outcome"], .string("shared-spaces"))
    let notes = try XCTUnwrap(fixture.windows.controllers.last)
    let owned = try XCTUnwrap(notes.paneIDs.first)
    XCTAssertTrue(notes.isMember(owned, ofGroupOwnedBy: GroupOwner(connection: 1)))
    XCTAssertNil(notes.paneArea.tree.groups.first?.source)
    XCTAssertEqual(notes.focusedPane, owned)

    let listed = try array(fixture.listWindows())
    XCTAssertEqual(listed.count, 2)
    XCTAssertEqual(
      try record(listed[0])["window-id"], .string(fixture.windowIdentity(binding.window)))
    XCTAssertEqual(try record(listed[1])["opened"], .bool(true))
    XCTAssertNil(try record(listed[1])["control"])
    XCTAssertNil(try record(listed[1])["pane-id"])
    XCTAssertEqual(try array(fixture.listPanes(window: notes.scriptWindowID)).count, 1)

    let stranger = ScriptCaller(
      connection: 2, window: binding.window, pane: NodeID(rawValue: binding.pane))
    XCTAssertEqual(try fixture.listPanes(window: notes.scriptWindowID, as: stranger), .null)
    let noteTarget = fixture.target(
      ScriptPaneReference(window: notes.scriptWindowID, pane: owned.rawValue))
    let zoomed = try fixture.scripting.setPaneZoom(true, target: noteTarget, caller: fixture.caller)
    XCTAssertEqual(try record(zoomed)["outcome"], .string("zoomed"))

    notes.window?.close()
    XCTAssertEqual(try fixture.listPanes(window: notes.scriptWindowID), .null)
    XCTAssertTrue(source.isMember(slide, ofGroupOwnedBy: GroupOwner(connection: 1)))
    await assertError(.refused, "one window") { try await open() }
  }

  /// Catches a new window that opens with panes below their minimum size. A layout into an existing
  /// window is refused when it does not fit. A layout for a new window is held to the same rule,
  /// against the room the window opens with. The refusal opens no window, closes each applet it
  /// built, and leaves the run its one window.
  func testAWindowLayoutThatDoesNotFitIsRefusedAndKeepsTheRunsOneWindow() async throws {
    let fixture = makeFixture()
    _ = try fixture.openWindow()
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary.offsetBy(dx: 1200, dy: 0), primary], mirrored: false,
        separateSpaces: false)
    }

    func open(_ leaves: Int) async throws -> ScriptValue {
      let panes = Array(repeating: #"{"open":"terminal"}"#, count: leaves).joined(separator: ",")

      return try await fixture.scripting.openWindow(
        layout: #"{"split":"row","children":[\#(panes)]}"#, caller: fixture.caller,
        powers: { [] }, stillAllowed: {})
    }

    let before = fixture.made.count

    await assertError(.refused, "does not fit") { try await open(6) }
    XCTAssertEqual(fixture.windows.controllers.count, 1)

    let refused = Array(fixture.made.dropFirst(before))

    XCTAssertEqual(refused.count, 6)
    XCTAssertTrue(refused.allSatisfy(\.closed), "a refused layout left an applet open")

    let fitting = try await open(3)

    XCTAssertEqual(try array(try XCTUnwrap(try record(fitting)["panes"])).count, 3)
    XCTAssertEqual(fixture.windows.controllers.count, 2)
  }

  /// Catches a presenter that reads the host's displays after a UI test asked for one. The host is
  /// asked for one display while the machine reports two. Placement and the notes window both
  /// answer one display, the source window stays where it was, and no window opens.
  func testAHostFixedToOneDisplayPlacesNothingAndOpensNoNotesWindow() async throws {
    let fixture = makeFixture()
    let (source, _) = try fixture.openWindow()
    let window = try XCTUnwrap(source.window)
    let before = window.frame
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary, primary.offsetBy(dx: 1200, dy: 0)], mirrored: false,
        separateSpaces: true)
    }
    fixture.windows.presentOnOneDisplay()

    let placed = try await fixture.scripting.placeWindow(caller: fixture.caller, stillAllowed: {})
    let opened = try await fixture.scripting.openWindow(
      layout: #"{"open":"terminal","control":"remote-controlled"}"#, caller: fixture.caller,
      powers: { [] }, stillAllowed: {})

    XCTAssertEqual(try record(placed)["outcome"], .string("one-display"))
    XCTAssertEqual(try record(opened)["outcome"], .string("one-display"))
    XCTAssertEqual(window.frame, before)
    XCTAssertEqual(fixture.windows.controllers.count, 1)
  }

  /// Catches a presentation whose two windows are saved as one, or whose notes group is lost in
  /// the file. Each window saves its own group. The source window's names its source pane. The
  /// notes window's has none, and both come back through the file with no owner, so a relaunch
  /// gives no run authority in either window.
  func testEachWindowOfAPresentationSavesAndRestoresItsOwnGroup() async throws {
    let fixture = makeFixture()
    let (source, binding) = try fixture.openWindow()
    let slide = try await fixture.openOwned(beside: binding)
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary, primary.offsetBy(dx: 1200, dy: 0)], mirrored: false,
        separateSpaces: false)
    }

    _ = try await fixture.scripting.openWindow(
      layout: #"{"open":"terminal","control":"remote-controlled"}"#, caller: fixture.caller,
      powers: { [] }, stillAllowed: {})

    let notes = try XCTUnwrap(fixture.windows.controllers.last)
    let owned = try XCTUnwrap(notes.paneIDs.first)
    let file = try LayoutCodec.encode(fixture.windows.savedLayout())
    let saved = try LayoutCodec.decode(file).windows

    XCTAssertEqual(saved.count, 2)

    guard case .group(_, let sourcePane, let sourceMembers, _, _) = saved[0].tree,
      case .group(_, let notesSource, let notesMembers, _, _) = saved[1].tree
    else { return XCTFail("a window saved no group: \(saved.map(\.tree))") }

    XCTAssertEqual(sourcePane, NodeID(rawValue: binding.pane))
    XCTAssertEqual(sourceMembers, [slide])
    XCTAssertNil(notesSource, "the notes group saved a source")
    XCTAssertEqual(notesMembers, [owned])

    let restoredSource = fixture.windows.open(restoring: RestoredWindow(saved: saved[0]))
    let restoredNotes = fixture.windows.open(restoring: RestoredWindow(saved: saved[1]))

    XCTAssertEqual(restoredSource.paneArea.tree.groups.map(\.owner), [nil])
    XCTAssertEqual(restoredNotes.paneArea.tree.groups.map(\.owner), [nil])
    XCTAssertEqual(restoredSource.paneArea.tree.groups.first?.source, sourcePane)
    XCTAssertNil(restoredNotes.paneArea.tree.groups.first?.source)
    XCTAssertEqual(restoredNotes.paneArea.tree.groups.first?.members, Set([owned]))
    XCTAssertEqual(source.paneArea.tree.groups.first?.owner, GroupOwner(connection: 1))
  }

  /// Catches a controller unzoom that ends the wrong zoom, or refuses the right one. A run ends a
  /// zoom of a member it owns, whoever made it: the user, this run, or a run that has since lost
  /// the group. A caller that does not own the member, and a pane the caller does not own, get
  /// not-a-member and change nothing. A pane that is not the zoomed one gets not-zoomed. The zoom
  /// report names the maker as the user, this run, or another controller, and a disconnected caller
  /// gets none.
  func testUnzoomEndsAnyZoomOnAnOwnedMemberAndRefusesTheRest() async throws {
    let fixture = makeFixture()
    let (controller, binding) = try fixture.openWindow()
    let owned = try await fixture.openOwned(beside: binding)
    let other = try await fixture.openOwned(beside: binding)
    let users = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row))
    let heir = ScriptCaller(
      connection: 2, window: binding.window, pane: NodeID(rawValue: binding.pane))

    controller.enableRemoteControl(users)

    func target(_ pane: NodeID) -> ScriptTarget {
      fixture.target(ScriptPaneReference(window: binding.window, pane: pane.rawValue))
    }

    func call(_ zoom: Bool, _ pane: NodeID, as who: ScriptCaller? = nil) throws -> ScriptValue {
      let reply = try fixture.scripting.setPaneZoom(
        zoom, target: target(pane), caller: who ?? fixture.caller)

      return try XCTUnwrap(try record(reply)["outcome"])
    }

    func origin(as who: ScriptCaller? = nil) throws -> ScriptValue? {
      guard
        case .record(let zoom)? = try record(try array(fixture.listWindows(as: who))[0])["zoom"]
      else { return nil }

      return zoom["origin"]
    }

    XCTAssertEqual(try call(false, owned), .string("not-zoomed"))
    XCTAssertNil(try origin())

    controller.paneArea.beginZoom(owned)

    XCTAssertEqual(try origin(), .string("user"))
    XCTAssertEqual(try call(false, other), .string("not-zoomed"))
    XCTAssertEqual(try call(false, owned, as: heir), .string("not-a-member"))
    XCTAssertEqual(try call(false, users), .string("not-a-member"))
    XCTAssertEqual(controller.paneArea.zoom?.pane, owned, "a refused unzoom ended the zoom")
    XCTAssertEqual(try call(false, owned), .string("unzoomed"))
    XCTAssertNil(controller.paneArea.zoom)

    XCTAssertEqual(try call(true, owned), .string("zoomed"))
    XCTAssertEqual(try origin(), .string("this-run"))
    XCTAssertEqual(try call(false, owned), .string("unzoomed"))
    XCTAssertNil(try origin())

    XCTAssertEqual(try call(true, owned), .string("zoomed"))

    let group = try XCTUnwrap(controller.paneArea.tree.groups.first?.id)

    controller.paneArea.releaseOwner(GroupOwner(connection: 1))
    XCTAssertTrue(controller.paneArea.adopt(group, by: GroupOwner(connection: 2)))

    XCTAssertEqual(try origin(as: heir), .string("another-controller"))
    XCTAssertEqual(try call(false, owned), .string("not-a-member"), "the old run kept its reach")
    XCTAssertEqual(controller.paneArea.zoom?.pane, owned)

    controller.disconnect(NodeID(rawValue: binding.pane))

    let listed = try record(try array(fixture.listWindows(as: heir))[0])

    XCTAssertEqual(listed["control"], .string("disconnected"))
    XCTAssertNil(listed["zoom"], "a disconnected caller read the zoom report")
    XCTAssertEqual(try call(false, owned, as: heir), .string("unzoomed"))
    XCTAssertNil(controller.paneArea.zoom)
  }

  /// Catches a program change that leaves the audience a hidden pane, or that ends a zoom it
  /// should keep. A controller's zoom in a window that is not key leaves the keyboard where it was
  /// and asks for it later, and a window that is still not key never hands it over. Closing or
  /// replacing a hidden pane keeps zoom. Replacing or closing the zoomed pane, a script's
  /// `open-pane`, a layout that makes panes, and the user's split each end it. The last new pane of
  /// a script's pane or layout takes focus.
  func testProgramChangesThatAddOrRemoveThePaneEndZoomAndHiddenOnesKeepIt() async throws {
    struct Scene {
      let fixture: ScriptingFixture
      let controller: MainWindowController
      let source: ScriptPaneReference
      let members: [NodeID]
      let keyboardBeforeZoom: Int
    }

    func scene() async throws -> Scene {
      let fixture = makeFixture()
      let (controller, source) = try fixture.openWindow()
      var members: [NodeID] = []

      for _ in 0..<3 { members.append(try await fixture.openOwned(beside: source)) }

      let first = try XCTUnwrap(controller.paneArea.applet(for: members[0]) as? FakeApplet)
      let keyboardBeforeZoom = first.focusCount

      let zoomed = try fixture.scripting.setPaneZoom(
        true,
        target: fixture.target(
          ScriptPaneReference(window: source.window, pane: members[0].rawValue)),
        caller: fixture.caller)

      XCTAssertEqual(try record(zoomed)["outcome"], .string("zoomed"))
      XCTAssertEqual(controller.paneArea.zoom?.pane, members[0])

      return Scene(
        fixture: fixture, controller: controller, source: source, members: members,
        keyboardBeforeZoom: keyboardBeforeZoom)
    }

    let waiting = try await scene()
    let applet = try XCTUnwrap(
      waiting.controller.paneArea.applet(for: waiting.members[0]) as? FakeApplet)

    XCTAssertTrue(waiting.controller.paneArea.needsZoomKeyboardFocus)
    XCTAssertEqual(
      applet.focusCount, waiting.keyboardBeforeZoom,
      "a zoom in a window that is not key took the keyboard")

    waiting.controller.restoreZoomKeyboardFocus()

    XCTAssertTrue(waiting.controller.paneArea.needsZoomKeyboardFocus)
    XCTAssertEqual(
      applet.focusCount, waiting.keyboardBeforeZoom,
      "a window that is not key handed over the keyboard")

    let hidden = try await scene()

    hidden.controller.closePane(hidden.members[1], appletEnded: false)
    XCTAssertEqual(hidden.controller.paneArea.zoom?.pane, hidden.members[0])
    XCTAssertNotNil(
      hidden.controller.paneArea.replace(hidden.members[2], with: FakeApplet()),
      "the hidden pane was not replaced")
    XCTAssertEqual(hidden.controller.paneArea.zoom?.pane, hidden.members[0])

    let replaced = try await scene()

    XCTAssertNotNil(replaced.controller.paneArea.replace(replaced.members[0], with: FakeApplet()))
    XCTAssertNil(replaced.controller.paneArea.zoom, "replacing the zoomed pane kept zoom")
    XCTAssertFalse(replaced.controller.paneArea.needsZoomKeyboardFocus)

    let closed = try await scene()

    closed.controller.closePane(closed.members[0], appletEnded: false)
    XCTAssertNil(closed.controller.paneArea.zoom, "closing the zoomed pane kept zoom")

    let opened = try await scene()
    let created = try await opened.fixture.openOwned(beside: opened.source)

    XCTAssertNil(opened.controller.paneArea.zoom, "open-pane kept zoom")
    XCTAssertEqual(opened.controller.focusedPane, created)

    let laidOut = try await scene()
    let source = NodeID(rawValue: laidOut.source.pane)
    let leaves =
      ([source] + laidOut.members).map { laidOut.fixture.leaf($0) }
      + [#"{"open":"terminal"}"#]
    let reply = try await laidOut.fixture.scripting.requestLayout(
      anchor: laidOut.fixture.target(laidOut.source),
      layout: #"{"split":"column","children":[\#(leaves.joined(separator: ","))]}"#,
      caller: laidOut.fixture.caller, stillAllowed: {})
    let panes = try array(try XCTUnwrap(try record(reply)["panes"]))
    let last = try XCTUnwrap(
      laidOut.fixture.pane(of: try record(try XCTUnwrap(panes.last))["pane-id"]))

    XCTAssertNil(laidOut.controller.paneArea.zoom, "a layout that made a pane kept zoom")
    XCTAssertEqual(laidOut.controller.focusedPane, last)
    XCTAssertFalse(laidOut.members.contains(last), "the last leaf was not a new pane")

    let split = try await scene()

    XCTAssertNotNil(
      split.controller.openPane(.dataViewer, axis: .column, from: split.members[0]))
    XCTAssertNil(split.controller.paneArea.zoom, "the user's split kept zoom")
  }

  /// Catches a zoom that outlives the pop-out of the pane it zoomed. The old window would keep its
  /// other panes hidden, with the zoomed pane gone, and `list-windows` would name a pane that is no
  /// longer there. A user's zoom and a controller's zoom each end with the move. The record clears,
  /// the new window starts unzoomed, and a later zoom of another member is not refused as already
  /// zoomed.
  func testPoppingOutAZoomedPaneEndsTheZoomWhoeverMadeIt() async throws {
    let fixture = makeFixture()
    let (source, binding) = try fixture.openWindow()
    let controllerZoomed = try await fixture.openOwned(beside: binding)
    let userZoomed = try await fixture.openOwned(beside: binding)
    let spare = try await fixture.openOwned(beside: binding)

    func zoomReport() throws -> ScriptValue? {
      try record(try array(fixture.listWindows())[0])["zoom"]
    }

    func target(_ pane: NodeID) -> ScriptTarget {
      fixture.target(ScriptPaneReference(window: binding.window, pane: pane.rawValue))
    }

    let zoomed = try fixture.scripting.setPaneZoom(
      true, target: target(controllerZoomed), caller: fixture.caller)

    XCTAssertEqual(try record(zoomed)["outcome"], .string("zoomed"))
    XCTAssertEqual(try record(try XCTUnwrap(zoomReport()))["origin"], .string("this-run"))

    source.popOutPane(controllerZoomed)

    XCTAssertEqual(fixture.windows.controllers.count, 2)
    XCTAssertNil(source.paneArea.zoom, "a controller's zoom outlived its pane")
    XCTAssertNil(try zoomReport(), "list-windows still names the zoom")
    XCTAssertNil(try XCTUnwrap(fixture.windows.controllers.last).paneArea.zoom)

    source.paneArea.beginZoom(userZoomed)

    XCTAssertEqual(try record(try XCTUnwrap(zoomReport()))["origin"], .string("user"))

    source.popOutPane(userZoomed)

    XCTAssertEqual(fixture.windows.controllers.count, 3)
    XCTAssertNil(source.paneArea.zoom, "a user's zoom outlived its pane")
    XCTAssertNil(try zoomReport(), "list-windows still names the zoom")

    let again = try fixture.scripting.setPaneZoom(
      true, target: target(spare), caller: fixture.caller)

    XCTAssertEqual(try record(again)["outcome"], .string("zoomed"))
  }

  /// Catches a disconnected caller that learns more than its binding. It sees no title and no zoom
  /// for its source window, and the same holds for the window its run opened. The opened window's
  /// record keeps its reference and its opened mark, which the caller already holds from
  /// `open-window`.
  func testADisconnectedCallerGetsNoTitleOrZoomForTheWindowItOpened() async throws {
    let fixture = makeFixture()
    let (source, binding) = try fixture.openWindow()
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary.offsetBy(dx: 1200, dy: 0), primary], mirrored: false,
        separateSpaces: false)
    }

    _ = try await fixture.scripting.openWindow(
      layout: #"{"open":"terminal","control":"remote-controlled"}"#, caller: fixture.caller,
      powers: { [] }, stillAllowed: {})

    let notes = try XCTUnwrap(fixture.windows.controllers.last)
    let owned = try XCTUnwrap(notes.paneIDs.first)

    notes.window?.title = "Synthetic notes"
    _ = try fixture.scripting.setPaneZoom(
      true,
      target: fixture.target(
        ScriptPaneReference(window: notes.scriptWindowID, pane: owned.rawValue)),
      caller: fixture.caller)

    let connected = try array(fixture.listWindows())

    XCTAssertEqual(try record(connected[1])["title"], .string("Synthetic notes"))
    XCTAssertNotNil(try record(connected[1])["zoom"])

    source.disconnect(NodeID(rawValue: binding.pane))

    let listed = try array(fixture.listWindows())

    XCTAssertEqual(listed.count, 2)

    for entry in listed.map({ try? record($0) }) {
      XCTAssertNil(
        entry?["title"], "a disconnected caller read a title: \(String(describing: entry))")
      XCTAssertNil(
        entry?["zoom"], "a disconnected caller read a zoom: \(String(describing: entry))")
      XCTAssertNil(entry?["key"])
    }

    XCTAssertEqual(try record(listed[0])["control"], .string("disconnected"))
    XCTAssertEqual(try record(listed[1])["opened"], .bool(true))
    XCTAssertEqual(
      try record(listed[1])["window-id"], .string(fixture.windowIdentity(notes.scriptWindowID)))
  }

  /// Catches a failed full-screen change that hides the move before it. The window has already
  /// moved to the audience display when the transition fails, so the error says the window moved,
  /// and the presenter never moves it again.
  func testPresenterReportsMovingBeforeFullScreenFails() async throws {
    let fixture = makeFixture()
    let (source, _) = try fixture.openWindow()
    let window = try XCTUnwrap(source.window)
    let before = window.frame
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)
    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary, primary.offsetBy(dx: 1200, dy: 0)], mirrored: false, separateSpaces: true)
    }
    fixture.scripting.togglePresenterFullScreen = { window, entering in
      XCTAssertTrue(entering)
      XCTAssertNotEqual(window.frame, before)
      throw ScriptCallError.refused("the transition did not settle")
    }

    await assertError(.failed, "moved") {
      try await fixture.scripting.placeWindow(caller: fixture.caller, stillAllowed: {})
    }
    XCTAssertNotEqual(window.frame, before, "a failed transition must not move the window again")
  }

  /// Catches a notes group that keeps its owner after the source window closes, or a notes window
  /// that closes with it. The group is there and owned before the close. After it, the same group
  /// has no owner, and the window stays open with its pane.
  func testClosingPresenterSourceReleasesTheNotesGroupWithoutClosingTheNotes() async throws {
    let fixture = makeFixture()
    let (source, _) = try fixture.openWindow()
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)
    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary, primary.offsetBy(dx: 1200, dy: 0)], mirrored: false, separateSpaces: false
      )
    }
    _ = try await fixture.scripting.openWindow(
      layout: #"{"open":"terminal","control":"remote-controlled"}"#,
      caller: fixture.caller, powers: { [] }, stillAllowed: {})
    let notes = try XCTUnwrap(fixture.windows.controllers.last)
    let before = try XCTUnwrap(notes.paneArea.tree.groups.first)
    XCTAssertEqual(before.owner, GroupOwner(connection: 1))

    source.window?.close()

    XCTAssertTrue(fixture.windows.controllers.contains { $0 === notes })
    XCTAssertEqual(notes.paneArea.paneCount, 1)

    let after = try XCTUnwrap(notes.paneArea.tree.groups.first)

    XCTAssertEqual(after.id, before.id)
    XCTAssertEqual(after.members, before.members)
    XCTAssertNil(after.owner, "the notes group kept its owner after the source closed")
  }

  // MARK: Opening panes

  /// Catches a pane that starts anywhere but the directory the call names, such as the neighbour's.
  func testAPaneOpenedByAScriptStartsInTheDirectoryTheCallNames() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.currentDirectory = "/synthetic/neighbour"
      return applet
    }

    let (controller, pane) = try fixture.openWindow()

    fixture.make = { FakeApplet() }

    let created = try record(
      try await fixture.openPane(
        kind: "data-viewer", beside: pane, axis: nil, directory: "/synthetic/named"))

    XCTAssertEqual(fixture.requested.last, "/synthetic/named")
    XCTAssertEqual(fixture.choices.last, .dataViewer)
    XCTAssertEqual(controller.paneIDs.count, 2)

    guard let id = fixture.pane(of: created["pane-id"]) else {
      return XCTFail("no pane in \(created)")
    }

    XCTAssertTrue(controller.contains(pane: id))
    XCTAssertEqual(created["window-id"], .string(fixture.windowIdentity(pane.window)))
    XCTAssertNotNil(fixture.tab(of: created["tab-id"]), "the new pane names its first tab")
  }

  /// Catches a canvas that a script cannot start. The kind `canvas` asks the factory for a canvas
  /// pane, in the script's group, and the reply names it.
  func testAScriptOpensACanvasPane() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    let created = try record(
      try await fixture.openPane(kind: "canvas", beside: pane, axis: nil, directory: nil))

    XCTAssertEqual(fixture.choices.last, .canvas)
    XCTAssertEqual(controller.paneIDs.count, 2)
    XCTAssertNotNil(fixture.pane(of: created["pane-id"]))
  }

  /// Catches a pane that starts in the working directory of whatever runs the script, or that
  /// ignores the directory its neighbour reports through the applet contract.
  func testAPaneOpenedWithNoDirectoryStartsWhereItsNeighbourReports() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.currentDirectory = "/synthetic/neighbour"
      return applet
    }

    let (_, pane) = try fixture.openWindow()

    fixture.make = { FakeApplet() }

    _ = try await fixture.openPane(
      kind: "terminal", beside: pane, axis: nil, directory: nil)

    XCTAssertEqual(fixture.requested.last, "/synthetic/neighbour")
    XCTAssertEqual(fixture.choices.last, .terminalShell)
  }

  /// Catches a script that reads the retired `directory` key off a `list-panes` reply and hands
  /// the answer back. The reply holds no such key, so the script passes nil, and the pane opens in
  /// the caller's own directory, as it did when a gone folder was left out.
  func testAScriptThatReadsTheRetiredDirectoryKeyOpensThePaneInTheCallersDirectory() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.currentDirectory = "/synthetic/neighbour"
      return applet
    }

    let (_, pane) = try fixture.openWindow()

    fixture.make = { FakeApplet() }

    let panes = try array(try fixture.listPanes(window: pane.window))
    let listed = try record(try XCTUnwrap(panes.first))

    var passedBack: String?

    if case .string(let value)? = listed["directory"] { passedBack = value }

    XCTAssertNil(passedBack)

    _ = try await fixture.openPane(
      kind: "terminal", beside: pane, axis: nil, directory: passedBack)

    XCTAssertEqual(fixture.requested.last, "/synthetic/neighbour")
  }

  /// Catches a neighbour that reports no directory being replaced by the app's own working
  /// directory. No directory flows in, and the factory picks the start.
  func testANeighbourWithNoDirectoryLeavesTheStartToTheFactory() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()

    _ = try await fixture.openPane(
      kind: "terminal", beside: pane, axis: nil, directory: nil)

    XCTAssertEqual(fixture.requested.count, 2)

    let asked = try XCTUnwrap(fixture.requested.last)

    XCTAssertNil(asked)
  }

  /// Catches a kind or directory the app accepts that it should refuse, and a pane that opens
  /// anyway. A refusal for a bad argument opens nothing.
  func testOpenPaneRefusesBadArgumentsAndOpensNothing() async throws {
    let fixture = makeFixture(directoryExists: { $0 == "/synthetic/exists" })
    let (controller, pane) = try fixture.openWindow()
    let made = fixture.made.count

    await assertError(.badArgument, "kind is not known") {
      try await fixture.openPane(kind: "bogus", beside: pane, axis: nil, directory: nil)
    }

    await assertError(.badArgument, "kind is not known") {
      try await fixture.openPane(
        kind: "launcher", beside: pane, axis: nil, directory: nil)
    }

    for directory in ["relative", "", "./here", "/synthetic/missing", "/a\u{0}b"] {
      await assertError(.badArgument, "directory") {
        try await fixture.openPane(
          kind: "terminal", beside: pane, axis: nil, directory: directory)
      }
    }

    await assertError(.badArgument, "browser has no directory") {
      try await fixture.openPane(
        kind: "browser", beside: pane, axis: nil, directory: "/synthetic/exists")
    }

    XCTAssertEqual(fixture.made.count, made)
    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// Catches an axis that the app ignores. Both axes split the pane when there is room.
  func testOpenPaneHonorsTheRequestedAxis() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    for axis in ScriptAxis.allCases {
      _ = try await fixture.openPane(
        kind: "terminal", beside: pane, axis: axis, directory: nil)
    }

    XCTAssertEqual(controller.paneIDs.count, 3)

    let frames = controller.paneArea.tree.layout(in: controller.paneArea.bounds.size).frames
    let first = try XCTUnwrap(frames[pane.pane.nodeID])
    let created = controller.paneIDs.dropFirst().compactMap { frames[$0] }

    XCTAssertEqual(created.count, 2)
    XCTAssertTrue(created.contains { $0.minX >= first.maxX - 1 }, "no pane sits beside the first")
    XCTAssertTrue(
      created.contains { $0.minY != first.minY || $0.maxY != first.maxY },
      "no pane is stacked with the first")
  }

  /// Catches a script-opened pane that leaves focus where it was. A program's split is the same
  /// split the user makes, so the new pane takes focus and its applet the keyboard. It cannot prove
  /// the first responder of a real window.
  func testAScriptOpenedPaneTakesFocusLikeTheUsersSplit() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let before = controller.focusedPane
    let made = fixture.made.count

    _ = try await fixture.openPane(kind: "terminal", beside: pane, axis: nil, directory: nil)

    XCTAssertEqual(controller.paneIDs.count, 2)
    let created = try XCTUnwrap(controller.paneIDs.first { $0 != before })
    XCTAssertEqual(controller.focusedPane, created)

    let opened = try XCTUnwrap(fixture.made.dropFirst(made).first)
    XCTAssertEqual(opened.focusCount, 1)
  }

  /// Catches a pane or tab opened for a caller whose authority ended while its directory was
  /// checked. The authority check runs after the directory check and before the layout changes,
  /// and a refusal from it leaves the window as it was.
  func testACallerRefusedAfterTheDirectoryCheckOpensNoPaneAndNoTab() async throws {
    let checked = DirectoryCheckLog()
    let fixture = makeFixture(directoryExists: { _ in
      checked.record()
      return true
    })

    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      return applet
    }

    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    var checksSeen: [Int] = []
    let refuse: @MainActor () throws -> Void = {
      checksSeen.append(checked.count)
      throw ScriptCallError.refused("synthetic refusal")
    }

    await assertError(.refused, "synthetic refusal") {
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: "/synthetic", stillAllowed: refuse)
    }

    await assertError(.refused, "synthetic refusal") {
      try await fixture.openTab(
        pane: pane, directory: "/synthetic", stillAllowed: refuse)
    }

    XCTAssertEqual(checksSeen, [1, 2], "the authority check ran before the directory check")
    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertEqual(applet.openedTabDirectories, [])
  }

  // MARK: Opening tabs

  /// Catches a program's tab that the applet cannot tell from the user's. The tab a script opens
  /// carries the script's grant into the applet, so a terminal can record its owner. Without it a
  /// controller could not capture its own tab.
  func testAProgramsOpenTabCarriesItsGrantToTheApplet() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    _ = try await fixture.openTab(pane: pane, directory: nil)

    XCTAssertEqual(
      applet.openedTabCallers,
      [AppletCaller(grant: "connection \(fixture.caller.connection)")])
  }

  /// Catches an open-tab that tells the applet its caller owns the pane's group when it does not,
  /// and one that never tells it for a pane the caller's own group holds. A caller that owns no
  /// group around a pane, such as a connection that names a user's pane, is never the group owner.
  func testOpenTabTellsTheAppletWhetherTheCallerOwnsThePanesGroup() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let users = try XCTUnwrap(fixture.made.first)

    let opened = try record(
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: nil, access: .remoteControlled))
    let own = try XCTUnwrap(fixture.pane(of: opened["pane-id"]))
    let owned = try XCTUnwrap(fixture.made.last)

    _ = try await fixture.openTab(pane: pane, directory: nil)
    _ = try await fixture.openTab(
      pane: ScriptPaneReference(window: pane.window, pane: own.rawValue), directory: nil)

    XCTAssertEqual(users.openedTabByGroupOwner, [false])
    XCTAssertEqual(owned.openedTabByGroupOwner, [true])
  }

  /// Catches a tab opened in the wrong place or with the wrong directory, and a reference that does
  /// not name the new tab. The reference's tab number must resolve to the tab the applet made.
  func testOpenTabStartsInTheNamedDirectoryAndReturnsTheNewTab() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      applet.currentDirectory = "/synthetic/pane"
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    let named = try record(
      try await fixture.openTab(pane: pane, directory: "/synthetic/tab"))
    let plain = try record(try await fixture.openTab(pane: pane, directory: nil))

    XCTAssertEqual(applet.openedTabDirectories, ["/synthetic/tab", nil])
    XCTAssertEqual(applet.tabCount, 3)
    XCTAssertEqual(named["window-id"], .string(fixture.windowIdentity(pane.window)))
    XCTAssertEqual(fixture.pane(of: named["pane-id"]), NodeID(rawValue: pane.pane))

    guard case .string(let first)? = named["tab-id"], case .string(let other)? = plain["tab-id"]
    else { return XCTFail("a tab answer has no tab identity") }

    XCTAssertNotEqual(first, other)
    XCTAssertEqual(
      fixture.tab(of: named["tab-id"]), applet.tabID(1),
      "the first new tab's identity names another tab")
    XCTAssertNil(named["tab"], "a number rides under a key that now names an identity")
  }

  /// Catches a host that hands an applet the pane's reported directory as if it were checked. The
  /// reported directory is only a hint. A call that names no directory resolves the applet's hint
  /// off the main thread first, in its order, and opens the tab in the answer. Each path is checked
  /// once, and the applet gets a resolved directory it does not check again.
  func testOpenTabResolvesTheAppletsHintOnceBeforeItOpensTheTab() async throws {
    let seen = CheckLog()
    let fixture = makeFixture(directoryExists: { path in
      seen.record(path)
      return path == "/synthetic/start"
    })

    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      applet.currentDirectory = "/synthetic/pane"
      applet.newTabHintValue = DirectoryHint(
        reported: "/synthetic/pane", starting: "/synthetic/start")
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    _ = try await fixture.openTab(pane: pane, directory: nil)

    XCTAssertEqual(applet.openedTabDirectories, ["/synthetic/start"])
    XCTAssertEqual(seen.paths, ["/synthetic/pane", "/synthetic/start"])
  }

  /// Catches an applet whose tabs have no directory, such as a browser's, being handed one. With no
  /// hint, the call passes none and checks nothing.
  func testOpenTabPassesNoDirectoryToAnAppletWithNoHint() async throws {
    let seen = CheckLog()
    let fixture = makeFixture(directoryExists: { path in
      seen.record(path)
      return true
    })

    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      applet.tabsStartInDirectory = false
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    _ = try await fixture.openTab(pane: pane, directory: nil)

    XCTAssertEqual(applet.openedTabDirectories, [nil])
    XCTAssertEqual(seen.paths, [])
  }

  /// Catches an open-tab that opens a tab the applet then refuses to start, or one that leaves a
  /// tab behind. The applet answers no tab, the call is refused, and the applet has the tabs it
  /// had.
  func testARefusedOpenTabLeavesNoTab() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      applet.refusesOpenedTab = true
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    await assertError(.refused, "the tab did not open") {
      try await fixture.openTab(pane: pane, directory: "/synthetic/tab")
    }

    XCTAssertEqual(applet.tabCount, 1)
  }

  /// Catches a named directory that is checked more than once, on the main thread, or one the
  /// factory is handed unchecked. A missing directory is refused with nothing built, and a present
  /// one reaches the factory as a resolved directory.
  func testANamedDirectoryIsCheckedOnceAndReachesTheFactoryResolved() async throws {
    let seen = CheckLog()
    let fixture = makeFixture(directoryExists: { path in
      seen.record(path)
      return path == "/synthetic/exists"
    })

    let (_, pane) = try fixture.openWindow()
    let made = fixture.made.count

    await assertError(.badArgument, "does not exist") {
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/gone")
    }

    XCTAssertEqual(fixture.made.count, made, "a refused open built an applet")
    XCTAssertEqual(seen.paths, ["/synthetic/gone"])

    _ = try await fixture.openPane(
      kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/exists")

    XCTAssertEqual(seen.paths, ["/synthetic/gone", "/synthetic/exists"])
    XCTAssertEqual(fixture.requestedStarts.last, .resolved(.testing("/synthetic/exists")))
  }

  /// Catches a pane opened with no directory that is handed a resolved one. The neighbour's reported
  /// directory is only held, and the applet checks it off the main thread before it starts.
  func testANeighboursDirectoryReachesTheFactoryHeld() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.currentDirectory = "/synthetic/neighbour"
      return applet
    }

    let (_, pane) = try fixture.openWindow()

    fixture.make = { FakeApplet() }

    _ = try await fixture.openPane(kind: "terminal", beside: pane, axis: nil, directory: nil)

    XCTAssertEqual(fixture.requestedStarts.last, .held("/synthetic/neighbour"))
  }

  /// Catches an open-tab that works on an applet with no tabs, a terminal that runs one program,
  /// or a browser asked for a directory it has no use for.
  func testOpenTabRefusesWhereTheAppletHasNoTabToOpen() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    applet.canOpenTab = false

    await assertError(.refused, "cannot open another tab") {
      try await fixture.openTab(pane: pane, directory: nil)
    }

    XCTAssertEqual(applet.tabCount, 1)

    applet.canOpenTab = true
    applet.tabsStartInDirectory = false

    await assertError(.badArgument, "no directory") {
      try await fixture.openTab(pane: pane, directory: "/synthetic/tab")
    }

    _ = try await fixture.openTab(pane: pane, directory: nil)

    let launcher = try XCTUnwrap(controller.openLauncher(axis: .row))
    let plain = ScriptPaneReference(window: pane.window, pane: launcher.rawValue)
    let fromLauncher = ScriptCaller(connection: 2, window: pane.window, pane: launcher)

    controller.enableRemoteControl(launcher)

    await assertError(.refused, "no tabs to open") {
      try await fixture.openTab(pane: plain, directory: nil, as: fromLauncher)
    }

    await assertError(.badArgument, "absolute path") {
      try await fixture.openTab(pane: pane, directory: "relative")
    }
  }

  // MARK: Sending

  /// Catches a send that never reaches the viewer, or that starts it in the private folder where
  /// the content waits. A split from that viewer would then start there too.
  func testSendHandsTheFileToAViewerAndStartsItInTheViewersDirectory() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.currentDirectory = "/synthetic/viewer"
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let file = URL(fileURLWithPath: "/private/synthetic/spool/report.csv")

    try fixture.prepareSend(to: pane)

    guard case .record(let filled) = try fixture.send(to: pane, file: file).reply else {
      return XCTFail("a send answered nothing")
    }

    XCTAssertEqual(fixture.pane(of: filled["pane-id"]), NodeID(rawValue: pane.pane))
    XCTAssertEqual(fixture.tab(of: filled["tab-id"]), applet.tabID(0), "a send names its tab")

    XCTAssertEqual(applet.replacedSources.map(\.file), [file])
    XCTAssertEqual(applet.replacedSources.map(\.start), ["/synthetic/viewer"])

    applet.currentDirectory = nil

    _ = try fixture.send(to: pane, file: file)

    XCTAssertEqual(applet.replacedSources.last?.start, NSHomeDirectory())
  }

  /// Catches a send that waits for the load, or one that gives the host no way to learn how the
  /// load ended. The send answers at once with the viewer's aside load, and the viewer is never
  /// asked to replace its source in place.
  func testASendAnswersAtOnceAndReturnsTheAsideLoad() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let held = HeldAside(URL(fileURLWithPath: "/private/synthetic/spool/a.csv"))

    applet.beginsAside = { _, _ in held.task }

    try fixture.prepareSend(to: pane)

    let sent = try fixture.send(to: pane, file: held.file)

    guard case .record = sent.reply else { return XCTFail("a send answered nothing") }

    XCTAssertTrue(applet.replacedSources.isEmpty)

    held.commit()
    try await sent.load.value
  }

  /// Catches a failed send that says nothing, one that says it twice, and a superseded send that
  /// speaks. A failed send posts the warning a drop does, once, and its load throws. A send
  /// superseded by a later send is cancelled and says nothing.
  func testAFailedSendWarnsOnceAndASupersededSendSaysNothing() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let first = HeldAside(URL(fileURLWithPath: "/private/synthetic/spool/first.csv"))
    let second = HeldAside(URL(fileURLWithPath: "/private/synthetic/spool/second.csv"))
    let baseline = controller.statusCenter.history.count

    applet.beginsAside = { file, _ in file == first.file ? first.task : second.task }

    let earlier = try fixture.send(to: pane, file: first.file)
    let later = try fixture.send(to: pane, file: second.file)

    second.fail(NSError(domain: "synthetic", code: 2))
    first.fail(CancellationError())

    for load in [earlier.load, later.load] {
      do {
        try await load.value
        XCTFail("a load that did not commit returned")
      } catch {}
    }

    let said = controller.statusCenter.history.dropFirst(baseline)

    XCTAssertEqual(said.count, 1, "\(said.map(\.text))")
    XCTAssertEqual(said.first?.level, .warning)
    XCTAssertTrue(said.first?.text.contains("second.csv") == true)
  }

  /// Catches a send that leaves a chosen swap still waiting to replace what the send showed. The
  /// chosen swap is cancelled, says nothing, and the send's load is the one the pane keeps.
  func testASendSupersedesAChosenSwapStillWaiting() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let chosen = HeldAside(URL(fileURLWithPath: "/private/synthetic/chosen.csv"))
    let sent = HeldAside(URL(fileURLWithPath: "/private/synthetic/spool/sent.csv"))
    let baseline = controller.statusCenter.history.count
    var begun = false

    applet.beginsAside = { file, _ in
      begun = true
      return file == chosen.file ? chosen.task : sent.task
    }

    let swap = applet.replaceSource(withDropped: chosen.file)

    for _ in 0..<50 where !begun { await Task.yield() }

    XCTAssertTrue(begun, "the chosen swap never began its load")

    _ = try fixture.send(to: pane, file: sent.file)
    await swap.value

    XCTAssertEqual(chosen.task?.isCancelled, true)
    XCTAssertEqual(controller.statusCenter.history.count, baseline)
    sent.commit()
  }

  /// Catches a send that cancels the opens a tab-adding viewer is still waiting on. Such a viewer
  /// never uses the swap, so a waiting open stays and lands after the send. A viewer that is not
  /// tab-adding still has its waiting swap cancelled, which `testASendSupersedesAChosenSwapStillWaiting`
  /// proves.
  func testASendLeavesAWaitingOpenOfATabAddingViewerAlone() async throws {
    let fixture = makeFixture()
    fixture.make = { AddingFakeApplet() }

    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first as? AddingFakeApplet)
    let chosen = HeldAside(URL(fileURLWithPath: "/private/synthetic/chosen.csv"))
    let sent = HeldAside(URL(fileURLWithPath: "/private/synthetic/spool/sent.csv"))
    var begun = false

    applet.beginsAside = { file, _ in
      begun = true
      return file == chosen.file ? chosen.task : sent.task
    }

    let swap = applet.replaceSource(withDropped: chosen.file)

    for _ in 0..<50 where !begun { await Task.yield() }

    XCTAssertTrue(begun, "the open never began its load")

    _ = try fixture.send(to: pane, file: sent.file)

    XCTAssertEqual(chosen.task?.isCancelled, false, "a send cancelled a waiting open")

    chosen.commit()
    sent.commit()
    await swap.value
  }

  /// Catches a send that reaches an applet that owns its input, even one that could also take a
  /// source. The refusal is the declared property, so it holds before the source check. A second
  /// applet that is not a source at all gets the other refusal.
  func testSendIsRefusedForAnAppletThatOwnsItsInputAndForOneThatShowsNoSource() async throws {
    let fixture = makeFixture()
    fixture.make = { OwnedInputApplet() }

    let (controller, pane) = try fixture.openWindow()
    let owned = try XCTUnwrap(fixture.made.first)
    let file = URL(fileURLWithPath: "/private/synthetic/spool/a.txt")

    await assertError(.refused, "owns this pane's input") {
      try fixture.prepareSend(to: pane)
      return 0
    }

    await assertError(.refused, "owns this pane's input") {
      try fixture.send(to: pane, file: file)
    }

    XCTAssertTrue(owned.replacedSources.isEmpty)

    let launcher = try XCTUnwrap(controller.openLauncher(axis: .row))
    let plain = ScriptPaneReference(window: pane.window, pane: launcher.rawValue)
    let fromLauncher = ScriptCaller(connection: 2, window: pane.window, pane: launcher)

    controller.enableRemoteControl(launcher)

    await assertError(.refused, "cannot show sent content") {
      try fixture.prepareSend(to: plain, as: fromLauncher)
      return 0
    }
  }

  /// Catches an applet's own failure to open the content being reported as success.
  func testSendReportsAnAppletThatCannotOpenTheContent() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    applet.replaceFailure = NSError(domain: "synthetic", code: 1)

    await assertError(.failed, "could not open the content") {
      try fixture.send(to: pane, file: URL(fileURLWithPath: "/private/synthetic/b.txt"))
    }
  }

  /// Catches a send that swaps a pane's source while a sheet is up. A sheet can be the pane's own
  /// Save question, so the pane must not change under it. The refusal is the one open-pane gives.
  func testSendIsRefusedWhileASheetIsUp() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let window = try XCTUnwrap(controller.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)
    XCTAssertNotNil(window.attachedSheet)

    let file = URL(fileURLWithPath: "/private/synthetic/spool/a.txt")

    await assertError(.refused, "waiting for an answer") {
      try fixture.prepareSend(to: pane)
      return 0
    }

    await assertError(.refused, "waiting for an answer") {
      try fixture.send(to: pane, file: file)
    }

    await assertError(.refused, "waiting for an answer") {
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: nil)
    }

    XCTAssertTrue(applet.replacedSources.isEmpty)

    window.endSheet(sheet)
  }

  /// Catches an open-tab that adds a tab while a sheet is up. The sheet can be the pane's own Save
  /// question, so open-tab waits as open-pane and send do. Without the gate the tab opens.
  func testOpenTabIsRefusedWhileASheetIsUp() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      return applet
    }

    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let window = try XCTUnwrap(controller.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)
    XCTAssertNotNil(window.attachedSheet)

    await assertError(.refused, "waiting for an answer") {
      try await fixture.openTab(pane: pane, directory: nil)
    }

    XCTAssertEqual(applet.tabCount, 1)

    window.endSheet(sheet)

    _ = try await fixture.openTab(pane: pane, directory: nil)

    XCTAssertEqual(applet.tabCount, 2, "the tab did not open once the sheet was answered")
  }

  // MARK: Directory check

  private final class ThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var checked: [Bool] = []

    func record() {
      lock.lock()
      checked.append(Thread.isMainThread)
      lock.unlock()
    }

    var onMain: [Bool] {
      lock.lock()
      defer { lock.unlock() }
      return checked
    }
  }

  /// Catches a directory check that runs on the main thread, where a stat on a hung network mount
  /// would freeze every window.
  func testTheDirectoryCheckRunsOffTheMainThread() async throws {
    let probe = ThreadProbe()
    let fixture = makeFixture(directoryExists: {
      _ in
      probe.record()
      return true
    })

    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      return applet
    }

    let (_, pane) = try fixture.openWindow()

    _ = try await fixture.openPane(
      kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/x")
    _ = try await fixture.openTab(pane: pane, directory: "/synthetic/y")

    XCTAssertEqual(probe.onMain, [false, false], "a directory check ran on the main thread")
  }

  /// Catches a pane that was looked up before the directory check and used after it. The window
  /// closes while the check waits, and the call must find the pane gone.
  func testAPaneThatClosesDuringTheDirectoryCheckIsNotFound() async throws {
    let gate = DispatchSemaphore(value: 0)
    let fixture = makeFixture(directoryExists: { _ in
      _ = gate.wait(timeout: .now() + 10)
      return true
    })

    let (controller, pane) = try fixture.openWindow()
    let made = fixture.made.count

    let call = Task { @MainActor in
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/x")
    }

    await Task.yield()
    controller.window?.close()
    gate.signal()

    do {
      _ = try await call.value
      XCTFail("the call opened a pane in a closed window")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .notFound)
    }

    XCTAssertEqual(fixture.made.count, made)
  }

  // MARK: Find

  /// Catches a find that returns a tab the caller's next command would refuse, a pane once for each
  /// of its tabs, or a tab with no pane. The caller's pane holds a tab the user opened, and the
  /// pane the caller made holds a tab it owns beside one the user opened. A tab result names its
  /// pane and is within the caller's tab scope. A pane result is listed once.
  func testFindReturnsTheTabsTheCallerMayNameAndEachPaneOnce() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      applet.tabCount = 2
      applet.title = "Synthetic"
      return applet
    }

    let (controller, pane) = try fixture.openWindow()
    let source = try XCTUnwrap(fixture.made.first)
    let owned = try await fixture.openOwned(beside: pane)
    let member = try XCTUnwrap(controller.paneArea.applet(for: owned) as? FakeApplet)
    let grant = AppletCaller(grant: "connection \(fixture.caller.connection)")

    source.tabOwners = [source.tabID(0): AppletCaller(grant: "connection 99")]
    member.tabOwners = [member.tabID(0): grant]

    func tabs(_ query: ScriptFindQuery) throws -> [[String: ScriptValue]] {
      try array(try fixture.scripting.find(query, caller: fixture.caller, access: .none))
        .map { try record($0) }
    }

    let mine = try tabs(ScriptFindQuery(subject: .tabs))

    XCTAssertFalse(
      mine.contains { fixture.pane(of: $0["pane-id"]) == NodeID(rawValue: pane.pane) },
      "a tab of the user's pane is outside the scope of a caller that runs in no tab of it")
    XCTAssertEqual(mine.count, 1)
    XCTAssertEqual(fixture.pane(of: mine[0]["pane-id"]), owned)
    XCTAssertEqual(fixture.tab(of: mine[0]["tab-id"]), member.tabID(0))
    XCTAssertEqual(mine[0]["owner"], .string("me"))
    XCTAssertEqual(mine[0]["window-id"], .string(fixture.windowIdentity(pane.window)))

    XCTAssertEqual(try tabs(ScriptFindQuery(subject: .tabs, owner: .user)).count, 0)
    XCTAssertEqual(try tabs(ScriptFindQuery(subject: .tabs, owner: .otherProgram)).count, 0)
    XCTAssertEqual(try tabs(ScriptFindQuery(subject: .tabs, applet: "viewer")).count, 0)
    XCTAssertEqual(try tabs(ScriptFindQuery(subject: .tabs, title: "Synthetic")).count, 1)
    XCTAssertEqual(try tabs(ScriptFindQuery(subject: .tabs, title: "nowhere")).count, 0)

    let panes = try tabs(ScriptFindQuery(subject: .panes))

    XCTAssertEqual(
      panes.compactMap { fixture.pane(of: $0["pane-id"]) }.sorted { $0.rawValue < $1.rawValue },
      [NodeID(rawValue: pane.pane), owned].sorted { $0.rawValue < $1.rawValue },
      "each pane the caller may address is listed once, though one holds two tabs")
    XCTAssertTrue(panes.allSatisfy { $0["tab-id"] == nil })
  }

  /// Catches a command that names a pane where an applet with tabs needs a tab, a command that acts
  /// on a pane given a tab, and an own-tab alias that a program with no tab holds. Each is refused
  /// by name before the applet hears of it.
  func testAnAppletWithTabsIsCommandedThroughATabAndAnExternalProgramHasNoOwnTab() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      return applet
    }

    let (controller, pane) = try fixture.openWindow()
    let owned = try await fixture.openOwned(beside: pane)
    let ownedReference = ScriptPaneReference(window: pane.window, pane: owned.rawValue)

    await assertError(.badArgument, "has tabs") {
      _ = try fixture.scripting.prepareSend(
        to: fixture.target(ownedReference), caller: fixture.caller)
      return 0
    }

    await assertError(.refused, "takes a pane") {
      try await fixture.scripting.openTab(pane: .ownTab, directory: nil, caller: fixture.caller)
    }

    let external = ScriptCaller(
      connection: fixture.caller.connection, source: .external(window: pane.window))

    await assertError(.refused, "no tab it can name") {
      _ = try fixture.scripting.prepareSend(to: .ownTab, caller: external)
      return 0
    }

    XCTAssertTrue(controller.paneIDs.contains(owned))
  }

  /// Catches an own-tab alias that names the wrong tab or none. A script that runs in the pane's
  /// second tab names that tab by the alias, and a send through it fills that tab. Once the applet
  /// scopes the caller's tabs to others, the same alias is refused as a place that is not open.
  func testOwnTabResolvesToTheTabTheScriptRunsInAndStaysInsideTheScope() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.tabCount = 2
      return applet
    }

    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let root = ProcessIdentity(pid: 4242, started: 1)
    let source = NodeID(rawValue: pane.pane)

    controller.sessionTabs[root] = (source, applet.tabID(1), 1)

    let caller = ScriptCaller(
      connection: fixture.caller.connection, window: pane.window, pane: source, root: root)
    let file = URL(fileURLWithPath: "/private/synthetic/spool/own.csv")

    guard
      case .record(let filled) = try fixture.scripting.send(
        to: .ownTab, file: file, caller: caller
      ).reply
    else { return XCTFail("a send answered nothing") }

    XCTAssertEqual(fixture.tab(of: filled["tab-id"]), applet.tabID(1))
    XCTAssertEqual(fixture.pane(of: filled["pane-id"]), source)
    XCTAssertEqual(applet.replacedSources.map(\.file), [file])

    applet.tabOwners = [applet.tabID(0): AppletCaller(grant: "connection 99")]

    await assertError(.notFound, "No place with that identity") {
      _ = try fixture.scripting.prepareSend(to: .ownTab, caller: caller)
      return 0
    }

    controller.sessionTabs[root] = nil

    await assertError(.refused, "no tab it can name") {
      _ = try fixture.scripting.prepareSend(to: .ownTab, caller: caller)
      return 0
    }
  }

  // MARK: Reported text

  /// Catches program text that reaches a script with C1 controls or bidirectional overrides, which
  /// the status bar already strips, and text that is not cut to the bound.
  func testReportedTextIsCleanedLikeStatusText() {
    let dirty = "a\u{0085}b\u{009B}c\u{202E}d\u{2066}e\u{0007}f\u{200F}g"

    XCTAssertEqual(WindowScripting.reported(dirty), "a b c" + "de f" + "g")

    let long = String(repeating: "\u{00E9}", count: 1000)

    XCTAssertLessThanOrEqual(WindowScripting.reported(long).utf8.count, 256)
  }

  // MARK: Open panes

  /// Catches a pane that a script sees as open after it closed. The host keeps a sent file only
  /// while its pane is open.
  func testIsOpenFollowsThePane() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    XCTAssertTrue(fixture.scripting.isOpen(pane))
    XCTAssertFalse(
      fixture.scripting.isOpen(ScriptPaneReference(window: pane.window, pane: pane.pane + 99)))

    controller.window?.close()

    XCTAssertFalse(fixture.scripting.isOpen(pane))
  }

  // MARK: Stale references

  /// Catches an identity from an earlier launch that lands on a pane of this one. Pane numbers
  /// restart at the same values in every launch, so only the identity can tell the launches apart.
  /// The second launch holds a pane with the same number, and the old identity must name nothing.
  func testAnIdentityFromAnEarlierLaunchResolvesToNothing() async throws {
    let earlier = makeFixture(windowIDs: WindowIDSource(draw: { 0x1111 }))
    let later = makeFixture(windowIDs: WindowIDSource(draw: { 0x2222 }))

    let (_, old) = try earlier.openWindow()
    let (_, current) = try later.openWindow()

    XCTAssertEqual(old.pane, current.pane, "the fixture must reuse the pane number")
    XCTAssertNotEqual(old.window, current.window)

    let stale = earlier.target(old)

    await assertError(.notFound) {
      try await later.scripting.openPane(
        kind: "terminal", beside: stale, axis: nil, directory: nil, access: .disconnected,
        caller: later.caller)
    }

    await assertError(.notFound) {
      try await later.scripting.openTab(pane: stale, directory: nil, caller: later.caller)
    }

    await assertError(.notFound) {
      _ = try later.scripting.prepareSend(to: stale, caller: later.caller)
      return 0
    }

    XCTAssertEqual(
      try later.scripting.listPanes(
        window: earlier.windowIdentity(old.window), caller: later.caller),
      .null)
    XCTAssertEqual(later.made.count, 1, "an earlier launch's identity opened something")
  }

  /// Catches an identity of a closed pane, a closed window, or a place that was never given out
  /// that resolves to anything. Every one gets the one answer a place the caller may not reach
  /// gets, so the answer says nothing about which places are open.
  func testIdentitiesOfWhatIsNotOpenNameNothingAndAnswerAlike() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let created = try record(
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: nil))

    let closedID = try XCTUnwrap(fixture.pane(of: created["pane-id"]))

    controller.closePane(closedID, appletEnded: true)

    let closed = ScriptPaneReference(window: pane.window, pane: closedID.rawValue)
    let never = ScriptTarget.place("p:never-given-out")

    var answers: Set<String> = []

    func note(_ error: ScriptCallError) {
      XCTAssertEqual(error.kind, .notFound)
      answers.insert(error.text)
    }

    for target in [fixture.target(closed), never] {
      do {
        _ = try await fixture.scripting.openTab(
          pane: target, directory: nil, caller: fixture.caller)
        XCTFail("a place that is not open took a tab")
      } catch let error as ScriptCallError {
        note(error)
      }
    }

    let edges: [UInt64] = [0, ScriptProtocol.maxID, ScriptProtocol.maxID + 1, UInt64.max]

    for edge in edges {
      for reference in [
        ScriptPaneReference(window: pane.window, pane: edge),
        ScriptPaneReference(window: edge, pane: pane.pane),
      ] {
        do {
          _ = try await fixture.openTab(pane: reference, directory: nil)
          XCTFail("a place that is not open took a tab")
        } catch let error as ScriptCallError {
          note(error)
        }
      }
    }

    controller.window?.close()

    do {
      _ = try await fixture.openTab(pane: pane, directory: nil)
      XCTFail("a closed window took a tab")
    } catch let error as ScriptCallError {
      note(error)
    }

    XCTAssertEqual(answers.count, 1, "the answers differ: \(answers)")
  }

  /// Catches a tab identity that names a tab it should not: one never issued, a tab that closed,
  /// and a tab of another pane. Each is refused as a place that is not open, and a tab opened later
  /// gets an identity never issued before.
  func testATabIdentityNamesOnlyAnOpenTabOfThatPane() async throws {
    let fixture = makeFixture()
    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true
      applet.tabCount = 2
      return applet
    }

    let (_, pane) = try fixture.openWindow()
    let other = try await fixture.openOwned(beside: pane)
    let applet = try XCTUnwrap(fixture.made.first)

    let listed = try array(try fixture.listPanes(window: pane.window))
    let tabs = try array(try XCTUnwrap(try record(listed[0])["tabs"]))
    let identities = try tabs.map { entry -> String in
      guard case .string(let text)? = try record(entry)["tab-id"] else { return "" }
      return text
    }

    let first = try XCTUnwrap(fixture.tab(of: .string(identities[0])))
    let second = try XCTUnwrap(fixture.tab(of: .string(identities[1])))

    XCTAssertNoThrow(
      try fixture.scripting.prepareSend(to: .place(identities[0]), caller: fixture.caller))

    await assertError(.notFound, "No place with that identity") {
      _ = try fixture.scripting.prepareSend(
        to: fixture.target(pane, tab: AppletTabID.make()), caller: fixture.caller)
      return 0
    }

    await assertError(.notFound, "No place with that identity") {
      _ = try fixture.scripting.prepareSend(
        to: fixture.target(
          ScriptPaneReference(window: pane.window, pane: other.rawValue), tab: first),
        caller: fixture.caller)
      return 0
    }

    applet.removeTab(at: 1)

    await assertError(.notFound, "No place with that identity") {
      _ = try fixture.scripting.prepareSend(
        to: fixture.target(pane, tab: second), caller: fixture.caller)
      return 0
    }

    let fresh = try record(try await fixture.openTab(pane: pane, directory: nil))

    guard case .string(let freshIdentity)? = fresh["tab-id"] else {
      return XCTFail("no tab identity")
    }

    XCTAssertFalse(identities.contains(freshIdentity), "a closed tab's identity was reused")
  }

  /// Catches a kind error that answers before the reach check. A program holding the identity of
  /// another window must get the one error for a place that is not open, not a text that says the
  /// place exists and is a window. Its own window's identity is the caller's to know, so it keeps
  /// the kind error.
  func testAnotherWindowsIdentityAnswersAsAPlaceThatIsNotOpen() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()
    let (_, elsewhere) = try fixture.openWindow()

    await assertError(.notFound, "No place with that identity") {
      _ = try fixture.scripting.prepareSend(
        to: .place(fixture.windowIdentity(elsewhere.window)), caller: fixture.caller)
      return 0
    }

    await assertError(.badArgument, "names a window") {
      _ = try fixture.scripting.prepareSend(
        to: .place(fixture.windowIdentity(pane.window)), caller: fixture.caller)
      return 0
    }
  }

  /// Catches a closed pane whose tab identities keep naming something. A controller that opens,
  /// lists, and closes panes all day would grow the table without bound. The closed pane's
  /// identities must name nothing, the open pane's must still resolve, and a later tab must get an
  /// identity never issued before.
  ///
  /// It cannot prove the drop for a tab that closes in a pane that stays open, which this test
  /// leaves alone.
  func testClosingAPaneDropsItsTabIdentities() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let source = try XCTUnwrap(fixture.made.first)
    let closing = try await fixture.openOwned(beside: pane)
    let member = try XCTUnwrap(fixture.made.last)
    member.tabCount = 3

    func identities(of paneID: NodeID) throws -> [String] {
      let listed = try array(try fixture.listPanes(window: pane.window))

      guard
        let entry = try listed.first(where: {
          fixture.pane(of: try record($0)["pane-id"]) == paneID
        })
      else { return [] }

      return try array(try XCTUnwrap(try record(entry)["tabs"])).map { tab in
        guard case .string(let text)? = try record(tab)["tab-id"] else { return "" }
        return text
      }
    }

    let kept = try identities(of: NodeID(rawValue: pane.pane))
    let dropped = try identities(of: closing)

    XCTAssertEqual(dropped.count, 3)

    controller.closePane(closing, appletEnded: false)

    XCTAssertFalse(controller.paneIDs.contains(closing))
    XCTAssertEqual(
      dropped.map { fixture.tab(of: .string($0)) }, [nil, nil, nil],
      "a closed pane's tab identities still name its tabs")
    XCTAssertEqual(kept.map { fixture.tab(of: .string($0)) }, [source.tabID(0)])

    source.openTab()

    let later = try identities(of: NodeID(rawValue: pane.pane))

    XCTAssertEqual(later.first, kept.first)
    XCTAssertFalse(dropped.contains(try XCTUnwrap(later.last)))
    XCTAssertFalse(kept.contains(try XCTUnwrap(later.last)))
  }

  /// Catches a tab closed inside a pane that stays open whose identity keeps naming it. A
  /// controller that opens and closes tabs in one long-lived pane would grow the table without
  /// bound. The reported remove drops the closed tab's identity, so it resolves to nothing and the
  /// table holds no entry for it in either direction. The pane's identity count equals its
  /// surviving tabs and does not grow over repeated open, list, and close cycles. Surviving tabs
  /// keep their identities, and every later tab gets an identity drawn fresh, equal to none seen.
  func testClosingATabDropsItsIdentityWhileThePaneStaysOpen() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let paneID = NodeID(rawValue: pane.pane)
    applet.tabCount = 3

    func tabIdentities() throws -> [String] {
      let listed = try array(try fixture.listPanes(window: pane.window))

      guard
        let entry = try listed.first(where: {
          fixture.pane(of: try record($0)["pane-id"]) == paneID
        })
      else { return [] }

      return try array(try XCTUnwrap(try record(entry)["tabs"])).map { tab in
        guard case .string(let text)? = try record(tab)["tab-id"] else { return "" }
        return text
      }
    }

    func held() -> Int {
      controller.placeIdentities.tabIdentityCount(in: paneID, of: controller.scriptWindowID)
    }

    let before = try tabIdentities()
    let closedID = applet.tabID(1)

    XCTAssertEqual(before.count, 3)
    XCTAssertEqual(held(), 3)

    applet.removeTab(at: 1)
    applet.tabsChanged(.removed(closedID))

    XCTAssertNil(
      fixture.tab(of: .string(before[1])), "a closed tab's identity still names a tab")
    XCTAssertEqual(fixture.tab(of: .string(before[0])), applet.tabID(0))
    XCTAssertEqual(fixture.tab(of: .string(before[2])), applet.tabID(1))
    XCTAssertNotEqual(closedID, applet.tabID(1))
    XCTAssertEqual(held(), 2)

    var seen = Set(before)

    for _ in 0..<4 {
      applet.openTab()

      let listed = try tabIdentities()
      let fresh = try XCTUnwrap(listed.last)

      XCTAssertEqual(listed.count, 3)
      XCTAssertEqual(held(), 3)
      XCTAssertFalse(seen.contains(fresh), "an identity was issued twice")
      seen.insert(fresh)

      let leaving = applet.tabID(2)

      applet.removeTab(at: 2)
      applet.tabsChanged(.removed(leaving))

      XCTAssertNil(fixture.tab(of: .string(fresh)))
      XCTAssertEqual(held(), 2)
    }

    XCTAssertEqual(try tabIdentities().first, before[0])
  }

  /// Catches a Close Other Tabs whose identities stay behind. One report names every closed tab, and
  /// the window drops each identity by its ID in that one pass. The kept tab keeps its own.
  func testClosingManyTabsInOneReportDropsEveryIdentity() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)
    let paneID = NodeID(rawValue: pane.pane)
    applet.tabCount = 6

    let listed = try array(try fixture.listPanes(window: pane.window))
    let entry = try XCTUnwrap(
      listed.first { fixture.pane(of: try record($0)["pane-id"]) == paneID })
    let identities = try array(try XCTUnwrap(try record(entry)["tabs"])).map { tab -> String in
      guard case .string(let text)? = try record(tab)["tab-id"] else { return "" }
      return text
    }

    XCTAssertEqual(identities.count, 6)

    let closing = (1..<6).map { applet.tabID($0) }

    for _ in 1..<6 { applet.removeTab(at: 1) }

    applet.tabsChanged(.removed(Set(closing)))

    XCTAssertEqual(
      identities.dropFirst().map { fixture.tab(of: .string($0)) }, Array(repeating: nil, count: 5))
    XCTAssertEqual(fixture.tab(of: .string(identities[0])), applet.tabID(0))
    XCTAssertEqual(
      controller.placeIdentities.tabIdentityCount(in: paneID, of: controller.scriptWindowID), 1)
  }

  // MARK: Popped-out panes

  /// Catches a popped-out member that stays in its controller's group, or a reference to it that
  /// still answers. The pane keeps its node ID in a window of its own, and the controller that
  /// opened it reaches it by neither the identity it held nor the one the new window gives. Its
  /// other members stay in the group. This cannot prove that a controller's calls end, since the
  /// fixture has no script host. `PopOutHostWindowTests` proves the revoke against the real host.
  func testAPoppedOutMemberLeavesItsGroupAndItsOwnerCannotReachIt() async throws {
    let fixture = makeFixture()
    let (source, home) = try fixture.openWindow()
    let popped = try await fixture.openOwned(beside: home)
    let staying = try await fixture.openOwned(beside: home)
    let owner = GroupOwner(connection: fixture.caller.connection)
    let applet = try XCTUnwrap(source.paneArea.applet(for: popped))
    let before = fixture.windows.paneIdentity(popped, in: home.window)

    XCTAssertTrue(source.isMember(popped, ofGroupOwnedBy: owner))
    XCTAssertEqual(source.control(of: popped).access, .remoteControlled)

    source.popOutPane(popped)

    let destination = try XCTUnwrap(fixture.windows.controllers.last)
    let after = fixture.windows.paneIdentity(popped, in: destination.scriptWindowID)

    XCTAssertFalse(destination === source)
    XCTAssertEqual(destination.paneIDs, [popped])
    XCTAssertTrue(destination.paneArea.applet(for: popped) === applet)
    XCTAssertTrue(destination.paneArea.tree.groups.isEmpty)
    XCTAssertFalse(source.contains(pane: popped))
    XCTAssertFalse(source.isMember(popped, ofGroupOwnedBy: owner))
    XCTAssertFalse(destination.isMember(popped, ofGroupOwnedBy: owner))
    XCTAssertTrue(source.isMember(staying, ofGroupOwnedBy: owner))
    XCTAssertEqual(destination.control(of: popped).access, .disconnected)
    XCTAssertTrue(destination.controllers(of: popped).isEmpty)

    XCTAssertNotEqual(before, after)
    XCTAssertNil(fixture.pane(of: .string(before)), "the pane's old identity still names it")

    for identity in [before, after] {
      let refused = try fixture.scripting.setPaneZoom(
        true, target: .place(identity), caller: fixture.caller)

      XCTAssertEqual(try record(refused)["outcome"], .string("not-a-member"))
    }

    XCTAssertNil(source.paneArea.zoom)
    XCTAssertNil(destination.paneArea.zoom)
  }
}

extension UInt64 {
  fileprivate var nodeID: NodeID { NodeID(rawValue: self) }
}

/// Counts the directory checks, which run off the main actor.
private final class DirectoryCheckLog: @unchecked Sendable {
  private let lock = NSLock()
  private var checks = 0

  func record() {
    lock.lock()
    checks += 1
    lock.unlock()
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }

    return checks
  }
}
