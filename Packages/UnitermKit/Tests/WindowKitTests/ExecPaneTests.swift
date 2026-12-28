import AppKit
import AppletFixtures
import AppletKit
import BrowserInspector
import BrowserModel
import CanvasApplet
import ControllerPackage
import DefaultsTestSupport
import DirectoryTestSupport
import ExecDriver
import ExecTestSupport
import ImageViewerApplet
import LayoutKit
import MapViewerApplet
import PaneModel
import Preferences
import ProcessTestSupport
import ScriptHost
import ScriptTestSupport
import ScriptWire
import SourceTestSupport
import TextViewerApplet
import XCTest

@testable import BrowserApplet
@testable import WindowKit

/// Real windows whose panes hold hosted fixtures, a real driver process, and the window side of
/// the host API. Every pane is a slides fixture, except one the test opens as a fake applet that
/// takes no commands.
///
/// These prove the pane's exec driver from Run to end: execution authority, launch inputs, shared
/// dispatch with remote callers, the disconnected rule, restore, and close. They cannot prove the
/// chrome on screen or the panel's buttons. The UI tests drive those.
@MainActor
final class ExecPaneFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-exec-test")
  let defaults: UserDefaults
  let windows: WindowSet
  let scripting: WindowScripting
  let scratch: URL

  /// The kind of applet the next pane gets.
  var nextIsFake = false
  var nextIsNotes = false
  var nextIsMap = false

  /// Opens a browser choice as a real browser, so a layout's browser pane is one a program can
  /// capture. Without it a browser choice is a slides fixture.
  var opensRealBrowser = false

  /// Shows a real browser's save panel. Nil leaves the browser's own default.
  var browserSavePanel: SavePanelPresenter?

  /// Makes the next pane's applet, once. It wins over the flags above.
  var nextApplet: (() -> any Applet)?

  /// What the values sheet answers, and the keys it was asked for.
  var values: [String: String]? = [:]
  private(set) var askedKeys: [[String]] = []

  static let declarations =
    AppletFixtures.declarations + [
      AppletTypeDeclaration(
        typeID: "fake", displayName: "Fake", symbolName: "questionmark", opens: [],
        controlSupport: [.remoteControlled]),
      AppletTypeDeclaration(
        typeID: CaptureFixture.typeID, displayName: "Capture fixture", symbolName: "camera",
        opens: [], controlSupport: ControlCombination.all),
      TextViewerApplet.typeDeclaration, MapViewerApplet.typeDeclaration,
      ImageViewerApplet.typeDeclaration, BrowserApplet.typeDeclaration,
      CanvasApplet.typeDeclaration,
    ]

  init() throws {
    let defaults = testDefaults.defaults
    let store = SettingsStore(defaults: defaults)
    let appearance = AppearanceController(store: store)

    self.defaults = defaults
    scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
      "exec-pane-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

    var factory: AppletFactory = { _, _ in SlidesFixture() }

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRestoredController: { identifier, restored in
        MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: ExecPaneFixture.declarations, content: .restored(restored),
          restorers: AppletRestorers(AppletFixtures.restorations),
          paletteExecutor: InlinePaletteExecutor.make(), directories: .testing(),
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      },
      makePoppedController: { identifier, pane, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: ExecPaneFixture.declarations, startingWith: applet, preservingPane: pane,
          paletteExecutor: InlinePaletteExecutor.make(), directories: .testing(),
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          appletTypes: ExecPaneFixture.declarations,
          paletteExecutor: InlinePaletteExecutor.make(), directories: .testing(),
          makeApplet: { choice, directory in try factory(choice, directory) }
        ).detachFromRealScreen()
      })

    scripting = WindowScripting(windows: windows, directories: .testing())
    windows.folderResolver = diskFolders
    windows.linkResolver = windows.folderResolver

    // A hosted choice, as a layout makes, gets its own fixture. Any other gets a slides fixture.
    factory = { [unowned self] choice, directory in
      if case .hosted(let typeID) = choice, let applet = AppletFixtures.make(typeID: typeID) {
        return applet
      }

      if case .textViewer = choice {
        return TextViewerApplet(
          startDirectory: directory?.path, directories: DirectoryResolver.testing(),
          sources: .testing())
      }

      if opensRealBrowser, case .browser = choice {
        return BrowserApplet(dataStore: .nonPersistent(), services: browserServices)
      }

      if let make = nextApplet {
        nextApplet = nil

        return make()
      }

      if nextIsNotes { return NotesFixture() }

      if nextIsMap {
        return MapViewerApplet(
          startDirectory: directory?.path, directories: .testing(), sources: .testing())
      }

      return nextIsFake ? FakeApplet() as any Applet : SlidesFixture()
    }
  }

  /// Each browser pane gets services of its own, so its first save's handle is `s1`.
  private var browserServices: BrowserServices {
    BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]),
      savePanel: browserSavePanel ?? SystemSavePanel.begin)
  }

  /// Ends every driver's group with SIGKILL before the windows close, the way a quit does. A close
  /// leaves the SIGKILL to a block that runs after the kill grace, which a test may set to a minute
  /// or which the test process may not outlive.
  func cleanUp() {
    windows.endDriversForQuit()

    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    try? FileManager.default.removeItem(at: scratch)
  }

  /// Opens a window whose values sheet and kill grace the test controls.
  func openWindow() throws -> MainWindowController {
    let controller = try windows.open()

    prepare(controller)
    return controller
  }

  func prepare(_ controller: MainWindowController) {
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.execKillGrace = .milliseconds(300)
    controller.execValuesAsker = { [unowned self] keys, _, _ in
      askedKeys.append(keys)
      return values
    }
  }

  func declaration(
    _ mode: String, _ rest: [String] = [], directory: String? = nil, keys: [String] = []
  ) throws -> ExecDeclaration {
    try ExecDeclaration(
      arguments: ExecTestDriver.arguments(mode, type: SlidesFixture.typeID, rest),
      directory: directory, environmentKeys: keys)
  }

  func slides(_ controller: MainWindowController, _ pane: NodeID) -> SlidesFixture? {
    controller.paneArea.applet(for: pane) as? SlidesFixture
  }

  func caller(_ controller: MainWindowController, _ pane: NodeID) -> ScriptCaller {
    ScriptCaller(connection: 1, window: controller.scriptWindowID, pane: pane)
  }

  /// Makes the connection of `caller` the owner of the pane's first tab, as if a layout it asked for
  /// had opened the pane. A script reaches only the tabs it owns, and a pane the test opens by hand
  /// belongs to no program.
  func adopt(_ controller: MainWindowController, _ pane: NodeID, as caller: ScriptCaller) {
    (controller.paneArea.applet(for: pane) as? any TabOwning)?
      .adoptFirstTab(for: WindowScripting.grant(of: caller))
  }

  /// The target of a command to a pane. An applet whose commands name a tab is addressed by the tab
  /// it shows, and any other by its pane.
  func commandTarget(_ controller: MainWindowController, _ pane: NodeID) -> ScriptTarget {
    guard let applet = controller.paneArea.applet(for: pane) as? any TabAddressing else {
      return windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue))
    }

    return windows.target(
      window: controller.scriptWindowID, pane: pane, tab: applet.publishedTabs.selected)
  }

  func command(
    _ controller: MainWindowController, _ pane: NodeID, _ name: String, _ arguments: String = "{}",
    type: String = SlidesFixture.typeID,
    version: ScriptSchemaVersion = ScriptSchemaVersion(major: 0),
    powers: @escaping @MainActor () -> Set<ControllerPermission> = { [] },
    stillAllowed: @escaping @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    try await scripting.sendCommand(
      to: commandTarget(controller, pane),
      appletType: type, schemaVersion: version, command: name, arguments: arguments,
      caller: caller(controller, pane), powers: powers, budget: .testing,
      stillAllowed: stillAllowed)
  }
}

extension MainWindowController {
  /// Runs the pane's driver, and returns once its folder has been looked up, so that the run has
  /// asked, started, or ended.
  @MainActor
  func runSettled(_ pane: NodeID, file: StaticString = #filePath, line: UInt = #line) async {
    runExecDriver(pane)
    await settleRun(pane, file: file, line: line)
  }

  @MainActor
  func settleRun(_ pane: NodeID, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(15)

    while case .verifying? = execAttachments[pane]?.state {
      guard Date() < deadline else {
        return XCTFail("the run's checks never ended", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }
}

@MainActor
final class ExecPaneTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what)", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func deck(_ titles: [String]) -> String {
    #"{"name":"set-deck","arguments":{"titles":[\#(titles.map { "\"\($0)\"" }.joined(separator: ","))]}}"#
  }

  private func isRunning(_ controller: MainWindowController, _ pane: NodeID) -> Bool {
    controller.execAttachments[pane]?.channel?.isConnected == true
  }

  /// Catches a driver that starts before approval, a request that does not show the exact inputs
  /// it binds, or an approved driver whose stdout does not drive the applet.
  func testRunWaitsForApprovalThenTheDriverDrivesTheApplet() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try controller.declareExecDriver(fixture.declaration("script", [deck(["A", "B"])]), for: pane)
    await controller.runSettled(pane)

    let requests = fixture.windows.launchAuthority.requests

    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.launch.arguments.last, deck(["A", "B"]))
    XCTAssertEqual(requests.first?.launch.directory, controller.execEnvironment?.home)
    XCTAssertEqual(requests.first?.launch.environment, [:])
    XCTAssertEqual(requests.first?.target.pane, pane)
    XCTAssertNil(controller.execAttachments[pane]?.channel, "the driver started before approval")
    XCTAssertEqual(fixture.slides(controller, pane)?.titles, [])

    fixture.windows.launchAuthority.decide(try XCTUnwrap(requests.first?.id), .allowOnce)

    await waitUntil("the driver sets the deck") {
      fixture.slides(controller, pane)?.titles == ["A", "B"]
    }

    XCTAssertEqual(controller.control(of: pane).driver, .exec)
    XCTAssertEqual(controller.control(of: pane).access, .disconnected)
  }

  /// Catches Allow once that covers a second launch, and a pane grant that prompts again when only
  /// the arguments change, or that covers a broader program, directory, key set, or pane.
  func testAllowOnceIsOnceAndAGrantCoversOnlyItsScope() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(fixture.declaration("exit", ["0"]), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the first run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }
      return false
    }

    await controller.runSettled(pane)

    XCTAssertEqual(authority.requests.count, 1, "Allow once covered a second launch")

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the granted run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }
      return false
    }

    try controller.declareExecDriver(fixture.declaration("exit", ["7"]), for: pane)
    await controller.runSettled(pane)

    XCTAssertTrue(authority.requests.isEmpty, "other arguments in the granted scope asked again")
    XCTAssertNotNil(controller.execAttachments[pane]?.channel)

    await waitUntil("the varied run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }
      return false
    }

    let broader = [
      try fixture.declaration("exit", ["0"], directory: fixture.scratch.path),
      try fixture.declaration("exit", ["0"], keys: ["EXTRA"]),
      try ExecDeclaration(
        arguments: ["/bin/sh", "-c", "exit 0"], directory: nil, environmentKeys: []),
    ]

    fixture.values = ["EXTRA": "x"]

    for declaration in broader {
      try controller.declareExecDriver(declaration, for: pane)
      await controller.runSettled(pane)

      await waitUntil("\(declaration.arguments.suffix(2)) asks") { !authority.requests.isEmpty }

      XCTAssertEqual(authority.requests.count, 1, "\(declaration) ran without asking")
      XCTAssertNil(controller.execAttachments[pane]?.channel, "\(declaration) ran without asking")

      authority.decide(try XCTUnwrap(authority.requests.first?.id), .deny)
    }

    controller.openPane(.terminalShell, axis: .row)
    let other = controller.focusedPane

    try controller.declareExecDriver(fixture.declaration("exit", ["0"]), for: other)
    await controller.runSettled(other)

    XCTAssertEqual(authority.requests.count, 1, "the grant covered another pane")
    XCTAssertEqual(authority.requests.first?.target.pane, other)
  }

  /// Catches a remote command that reaches a disconnected pane while its driver commands it, a
  /// remote command that skips the type or version check, and an applet with no commands that
  /// takes one. The driver's commands and the remote ones meet in the same dispatch.
  func testRemoteAndExecShareDispatchAndDisconnectedRefusesOnlyRemote() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try controller.declareExecDriver(
      fixture.declaration("script", [deck(["A", "B", "C"])]), for: pane)
    await controller.runSettled(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

    await waitUntil("the driver sets the deck") {
      fixture.slides(controller, pane)?.titles.count == 3
    }

    do {
      _ = try await fixture.command(controller, pane, "show-slide", #"{"index":2}"#)
      XCTFail("a disconnected pane took a remote command")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
    }

    XCTAssertEqual(fixture.slides(controller, pane)?.index, 0)

    controller.enableRemoteControl(pane)

    let reply = try await fixture.command(controller, pane, "show-slide", #"{"index":2}"#)

    XCTAssertEqual(reply, .record(["index": .integer(2), "title": .string("C")]))

    for (type, version, name, arguments, kind) in [
      (
        ChartFixture.typeID, ScriptSchemaVersion(major: 0), "status", "{}",
        ScriptFailureKind.unsupported
      ),
      (SlidesFixture.typeID, ScriptSchemaVersion(major: 2), "status", "{}", .unsupported),
      (SlidesFixture.typeID, ScriptSchemaVersion(major: 1), "status", "{}", .unsupported),
      (SlidesFixture.typeID, ScriptSchemaVersion(major: 0, minor: 1), "status", "{}", .unsupported),
      (SlidesFixture.typeID, ScriptSchemaVersion(major: 0), "run", "{}", .badArgument),
      (
        SlidesFixture.typeID, ScriptSchemaVersion(major: 0), "show-slide", #"{"index":"1"}"#,
        .badArgument
      ),
      (SlidesFixture.typeID, ScriptSchemaVersion(major: 0), "show-slide", "[1]", .badArgument),
      (
        SlidesFixture.typeID, ScriptSchemaVersion(major: 0), "show-slide", "not json",
        .badArgument
      ),
    ] {
      do {
        _ = try await fixture.command(
          controller, pane, name, arguments, type: type, version: version)
        XCTFail("\(type) \(version) \(name) was taken")
      } catch let error as ScriptCallError {
        XCTAssertEqual(error.kind, kind, "\(type) \(version) \(name) \(arguments)")
      }
    }

    XCTAssertEqual(fixture.slides(controller, pane)?.index, 2)

    fixture.nextIsFake = true
    controller.openPane(.terminalShell, axis: .row)
    let fake = controller.focusedPane
    controller.enableRemoteControl(fake)

    do {
      _ = try await fixture.command(controller, fake, "status", type: "fake")
      XCTFail("an applet with no commands took one")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
      XCTAssertTrue(error.text.contains("takes no commands"), error.text)
    }

    XCTAssertThrowsError(try controller.declareExecDriver(fixture.declaration("exit"), for: fake))
  }

  /// Catches a remote command whose grant ends after the checks and before delivery, and still
  /// takes effect.
  func testAuthorityEndingBeforeDeliveryLeavesNoEffect() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let turns = Turns()

    controller.dispatcher = ControlDispatcher { turns.pending.append($0) }
    controller.enableRemoteControl(pane)

    let deck = Task { @MainActor in
      try await fixture.command(controller, pane, "set-deck", #"{"titles":["A","B"]}"#)
    }

    await waitUntil("the deck waits in the queue") { controller.dispatcher.queuedCount == 1 }
    turns.run()
    _ = try await deck.value

    let pending = Task { @MainActor in
      try await fixture.command(controller, pane, "show-slide", #"{"index":1}"#)
    }

    await waitUntil("the command waits in the queue") { controller.dispatcher.queuedCount == 1 }

    controller.disconnect(pane)
    turns.run()

    do {
      _ = try await pending.value
      XCTFail("a command delivered after disconnect took effect")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
    }

    XCTAssertEqual(fixture.slides(controller, pane)?.index, 0)

    controller.enableRemoteControl(pane)

    let carried = Task { @MainActor in
      try await fixture.command(controller, pane, "show-slide", #"{"index":1}"#)
    }

    await waitUntil("the carried command waits") { controller.dispatcher.queuedCount == 1 }

    controller.disconnect(pane)
    controller.enableRemoteControl(pane)
    turns.run()

    do {
      _ = try await carried.value
      XCTFail("a command queued before a disconnect ran after the pane was enabled again")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
    }

    XCTAssertEqual(fixture.slides(controller, pane)?.index, 0)

    let allowed = Flag(true)
    let revoked = Task { @MainActor in
      try await fixture.command(
        controller, pane, "show-slide", #"{"index":1}"#,
        stillAllowed: {
          guard allowed.on else { throw ScriptCallError.refused("revoked") }
        })
    }

    await waitUntil("the second command waits") { controller.dispatcher.queuedCount == 1 }

    allowed.on = false
    turns.run()

    do {
      _ = try await revoked.value
      XCTFail("a command delivered after its grant ended took effect")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.text, "revoked")
    }

    XCTAssertEqual(fixture.slides(controller, pane)?.index, 0)
  }

  /// Catches a driver command that waited in the queue and still runs once the driver no longer
  /// drives the pane: after the driver is replaced by a new declaration, or after the pane closes.
  func testADriverCommandQueuedBeforeItsDriverEndedLeavesNoEffect() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let turns = Turns()

    controller.dispatcher = ControlDispatcher { turns.pending.append($0) }
    controller.openPane(.terminalShell, axis: .row)

    for (pane, end) in [(controller.paneIDs[0], "replaced"), (controller.paneIDs[1], "closed")] {
      let applet = try XCTUnwrap(fixture.slides(controller, pane))

      try controller.declareExecDriver(fixture.declaration("script", [deck(["A"])]), for: pane)
      await controller.runSettled(pane)
      fixture.windows.launchAuthority.decide(
        try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

      await waitUntil("the driver's set-deck waits in the queue") {
        controller.dispatcher.queuedCount == 1
      }

      if end == "replaced" {
        try controller.declareExecDriver(fixture.declaration("exit"), for: pane)
      } else {
        controller.closePane(pane, appletEnded: false)
      }

      turns.run()

      XCTAssertEqual(applet.titles, [], "a command ran after its driver was \(end)")
    }
  }

  /// Catches a layout that saves an environment value, a restored exec pane that runs anything,
  /// and a Run that does not wait for the values and the approval.
  func testARestoredExecPaneRunsNothingUntilValuesAndApproval() async throws {
    let fixture = try makeFixture()
    let first = try fixture.openWindow()
    let output = fixture.scratch.appendingPathComponent("env")

    try first.declareExecDriver(
      fixture.declaration("env", [output.path], keys: ["SYNTHETIC_TOKEN"]), for: first.focusedPane)
    first.execAttachments[first.focusedPane]?.values = ["SYNTHETIC_TOKEN": "secret-value"]

    let saved = try XCTUnwrap(first.savedWindow())
    let text = String(
      decoding: try LayoutCodec.encode(SavedLayout(windows: [saved])), as: UTF8.self)

    XCTAssertTrue(text.contains("SYNTHETIC_TOKEN"), text)
    XCTAssertFalse(text.contains("secret-value"), "the layout holds an environment value")

    let restored = fixture.windows.open(
      restoring: RestoredWindow(saved: try LayoutCodec.decode(Data(text.utf8)).windows[0]))
    fixture.prepare(restored)

    let pane = restored.focusedPane
    let authority = fixture.windows.launchAuthority

    XCTAssertEqual(restored.execStatus(of: pane)?.action, "Run")
    XCTAssertTrue(authority.requests.isEmpty)
    XCTAssertNil(restored.execAttachments[pane]?.channel)

    fixture.values = nil
    await restored.runSettled(pane)

    await waitUntil("the values sheet is answered") { fixture.askedKeys.count == 1 }
    await waitUntil("the cancelled run settles") {
      if case .idle? = restored.execAttachments[pane]?.state { return true }
      return false
    }

    XCTAssertEqual(fixture.askedKeys, [["SYNTHETIC_TOKEN"]])
    XCTAssertTrue(authority.requests.isEmpty, "a run with no values asked for approval")

    fixture.values = ["SYNTHETIC_TOKEN": "fresh"]
    await restored.runSettled(pane)

    await waitUntil("the run asks for approval") { authority.requests.count == 1 }

    XCTAssertEqual(authority.requests.first?.launch.environment, ["SYNTHETIC_TOKEN": "fresh"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), "it ran before approval")

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the driver writes its environment") {
      (try? String(contentsOf: output, encoding: .utf8))?.contains("SYNTHETIC_TOKEN=fresh") == true
    }
  }

  /// Catches an undo reopen that loses a pane's exec declaration. The declaration survives a close
  /// and a reopen, with no run attached, and a save writes it again. The pane is restored through
  /// the registered step and build, as undo does.
  func testAnExecDeclarationSurvivesACloseAReopenAndASave() async throws {
    let fixture = try makeFixture()
    let first = try fixture.openWindow()

    first.openPane(.terminalShell, axis: .row)

    let restored = fixture.windows.open(
      restoring: RestoredWindow(saved: try XCTUnwrap(first.savedWindow())))
    fixture.prepare(restored)

    let pane = try XCTUnwrap(restored.paneIDs.last)
    let declaration = try fixture.declaration("ignore-term")

    try restored.declareExecDriver(declaration, for: pane)
    restored.paneArea.focus(pane)
    restored.dispatch(.close)

    XCTAssertNil(restored.execAttachments[pane])

    await restored.reopenClosed()

    let reopened = try XCTUnwrap(restored.paneIDs.last)

    XCTAssertNotEqual(reopened, pane)
    XCTAssertEqual(restored.execAttachments[reopened]?.declaration, declaration)
    XCTAssertNil(restored.execAttachments[reopened]?.channel, "the reopened pane ran something")
    XCTAssertEqual(
      try savedExecDeclarations(XCTUnwrap(restored.savedWindow()).tree), [declaration])
  }

  private func savedExecDeclarations(_ node: SavedNode) -> [ExecDeclaration] {
    switch node {
    case .pane(_, _, let control):
      return control.exec.map { [$0] } ?? []

    case .split(_, _, let children):
      return children.flatMap { savedExecDeclarations($0.node) }

    case .group(_, _, _, _, let inner):
      return savedExecDeclarations(inner)

    case .kept:
      return []
    }
  }

  /// Catches a pane close that leaves the driver's authority in place, or that waits for the child.
  func testClosingThePaneEndsAuthorityAtOnceAndTheChildAfter() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    controller.openPane(.terminalShell, axis: .row)
    let pane = controller.focusedPane

    try controller.declareExecDriver(fixture.declaration("ignore-term"), for: pane)
    await controller.runSettled(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

    await waitUntil("the driver connects") { isRunning(controller, pane) }

    let channel = try XCTUnwrap(controller.execAttachments[pane]?.channel)
    let pid = try XCTUnwrap(channel.pid)
    let started = Date()

    controller.closePane(pane, appletEnded: false)

    XCTAssertLessThan(Date().timeIntervalSince(started), 0.2, "the close waited for the child")
    XCTAssertFalse(channel.isConnected)
    XCTAssertNil(controller.execAttachments[pane])

    await waitUntil("the child is gone") { kill(pid, 0) != 0 }
  }

  /// Catches a move that leaves the driver's run or its launch grant bound to the pane in a window
  /// it left, or that drops the declaration a saved layout would keep. The run and the grant name
  /// the old window, so both end. The declaration moves with the pane and waits for the user's Run.
  func testPoppingOutThePaneEndsItsDriverAndGrantAndKeepsItsDeclaration() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    controller.openPane(.terminalShell, axis: .row)
    let pane = controller.focusedPane
    let declaration = try fixture.declaration("ignore-term")
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the driver connects") { isRunning(controller, pane) }

    let channel = try XCTUnwrap(controller.execAttachments[pane]?.channel)
    let pid = try XCTUnwrap(channel.pid)
    let applet = try XCTUnwrap(fixture.slides(controller, pane))

    XCTAssertEqual(authority.grants.count, 1)

    controller.popOutPane(pane)

    let destination = try XCTUnwrap(fixture.windows.controllers.last)

    XCTAssertFalse(destination === controller)
    XCTAssertTrue(fixture.slides(destination, pane) === applet)
    XCTAssertFalse(channel.isConnected)
    XCTAssertNil(controller.execAttachments[pane])
    XCTAssertTrue(authority.grants.isEmpty, "the launch grant followed the pane or outlived it")
    XCTAssertEqual(controller.control(of: pane).driver, .none, "the old window kept the driver")

    let moved = try XCTUnwrap(destination.execAttachments[pane])

    XCTAssertEqual(moved.declaration, declaration)
    XCTAssertFalse(moved.isBusy)
    XCTAssertNil(moved.channel)
    XCTAssertEqual(destination.control(of: pane).driver, .none)
    XCTAssertEqual(destination.control(of: pane).access, .disconnected)

    await waitUntil("the child is gone") { kill(pid, 0) != 0 }
  }

  /// Catches a move that leaves a question standing for a pane that has left. A launch request, and
  /// a permission question of a terminal or of the pane's scripts, name the window and the pane. The
  /// user could otherwise allow an operation for a pane the window no longer holds. Each ends
  /// unanswered, a question about another pane stays, and the old window keeps no control mode or
  /// generation for the pane.
  func testPoppingOutThePaneEndsItsUndecidedQuestionsAndForgetsItsControl() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    controller.openPane(.terminalShell, axis: .row)
    let pane = controller.focusedPane
    let other = try XCTUnwrap(controller.paneIDs.first { $0 != pane })
    let authority = fixture.windows.launchAuthority
    let permissions = fixture.windows.permissionRequests
    let window = controller.scriptWindowID

    controller.enableRemoteControl(pane)
    try controller.declareExecDriver(try fixture.declaration("ignore-term"), for: pane)
    await controller.runSettled(pane)

    XCTAssertEqual(authority.requests.count, 1, "the run waits for the user")
    XCTAssertEqual(controller.control(of: pane).access, .remoteControlled)

    var answers: [String: PermissionRequests.Answer] = [:]

    func ask(_ requester: PermissionRequests.Requester, as name: String) {
      _ = permissions.ask(
        PermissionRequests.Key(requester: requester, power: "clipboard-read"), subject: name,
        title: "Read the clipboard", detail: "", sessionTitle: "Allow for This Run"
      ) { answers[name] = $0 }
    }

    ask(.terminal(window: window, pane: pane.rawValue), as: "terminal")
    ask(.paneScripts(window: window, pane: pane.rawValue), as: "scripts")
    ask(.terminal(window: window, pane: other.rawValue), as: "other")

    controller.popOutPane(pane)

    let destination = try XCTUnwrap(fixture.windows.controllers.last)

    XCTAssertFalse(destination === controller)
    XCTAssertTrue(authority.requests.isEmpty, "the launch request outlived the move")
    XCTAssertEqual(answers["terminal"], .withdrawn)
    XCTAssertEqual(answers["scripts"], .withdrawn)
    XCTAssertNil(answers["other"], "a question about another pane ended with the move")
    XCTAssertEqual(permissions.rows.count, 1)

    XCTAssertEqual(controller.control(of: pane).access, .disconnected)
    XCTAssertEqual(controller.control(of: pane).generation, 0)
    XCTAssertEqual(destination.control(of: pane).access, .disconnected)
  }

  /// Catches a script or driver command that reaches a window command. The user's commands, Pop
  /// Out Pane among them, are theirs alone. A command goes to the applet's own schema, the only
  /// door a remote caller or a driver has to a pane, and that schema names none of uniterm's window
  /// commands. The test sends every registered window command, under its full ID and its short
  /// name, through the dispatch that remote callers and drivers share. The control call shows the
  /// pane takes commands, so each refusal must say the applet has no such command.
  ///
  /// It cannot prove that no other route reaches a window command. The wire call table test lists
  /// each script call by name, so a call added for that purpose changes a line a reviewer sees.
  func testNoCommandFromAScriptOrADriverNamesAWindowCommand() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    controller.openPane(.terminalShell, axis: .row)
    let pane = controller.focusedPane
    controller.enableRemoteControl(pane)

    _ = try await fixture.command(controller, pane, "status")

    let windowCommands = CommandRegistry().commands.map(\.id.rawValue)

    XCTAssertTrue(windowCommands.contains(CommandID.popOutPane.rawValue))

    for id in windowCommands {
      for name in [id, id.replacingOccurrences(of: "uniterm.", with: "")] {
        do {
          _ = try await fixture.command(controller, pane, name)
          XCTFail("\(name) was taken")
        } catch let error as ScriptCallError {
          XCTAssertEqual(error.kind, .badArgument, name)
          XCTAssertTrue(error.text.contains("has no command"), "\(name): \(error.text)")
        }
      }
    }

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(controller.paneIDs.count, 2)
    XCTAssertTrue(controller.contains(pane: pane))
  }

  // MARK: Pending replies

  /// A remote-controlled notes pane beside the first one, and the notes fixture in it.
  private func notesPane(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController
  ) -> (pane: NodeID, notes: NotesFixture) {
    fixture.nextIsNotes = true
    controller.openPane(.terminalShell, axis: .row)
    fixture.nextIsNotes = false

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    return (pane, controller.paneArea.applet(for: pane) as! NotesFixture)
  }

  private func startWait(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID,
    stillAllowed: @escaping @MainActor () throws -> Void = {}
  ) -> Task<ScriptValue, Error> {
    Task { @MainActor in
      try await fixture.command(
        controller, pane, "wait-for-notes", #"{"contains":"go"}"#, type: NotesFixture.typeID,
        stillAllowed: stillAllowed)
    }
  }

  /// What a script call settled with, or nil when it had not settled within 3 seconds. A nil has
  /// already failed the test, so a regression fails in seconds and never hangs.
  private func settled(
    _ what: String, file: StaticString = #filePath, line: UInt = #line,
    _ task: Task<ScriptValue, Error>
  ) async -> Result<ScriptValue, Error>? {
    let box = SettledBox()

    Task { @MainActor in box.result = await task.result }

    await waitUntil("\(what) settles", timeout: 3, file: file, line: line) { box.result != nil }

    return box.result
  }

  private func settled(
    _ what: String, file: StaticString = #filePath, line: UInt = #line,
    _ call: @escaping @MainActor () async throws -> ScriptValue
  ) async -> Result<ScriptValue, Error>? {
    await settled(what, file: file, line: line, Task { @MainActor in try await call() })
  }

  /// Catches a waiting command that holds the main thread or the queue, or whose answer never
  /// reaches the script. The script's wait stays pending while another command runs, then the
  /// answer arrives.
  func testAScriptCommandCanWaitWhileOthersRun() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, notes) = notesPane(fixture, controller)
    let waiting = startWait(fixture, controller, pane)

    await waitUntil("the wait is pending") { controller.dispatcher.pendingCount == 1 }

    let other = await settled("an unrelated command") {
      try await fixture.command(
        controller, pane, "set-notes", #"{"text":"almost"}"#, type: NotesFixture.typeID)
    }

    XCTAssertEqual(try other?.get(), .record(["length": .integer(6)]))
    XCTAssertEqual(controller.dispatcher.pendingCount, 1)

    let ending = await settled("the ending command") {
      try await fixture.command(
        controller, pane, "set-notes", #"{"text":"go"}"#, type: NotesFixture.typeID)
    }

    XCTAssertNotNil(ending)

    let answer = await settled("the wait", waiting)

    XCTAssertEqual(try answer?.get(), .record(["length": .integer(2)]))
    XCTAssertEqual(controller.dispatcher.pendingCount, 0)
    XCTAssertEqual(notes.waitingCount, 0)
  }

  /// Catches a waiting script that outlives what authorized it. A disconnect, the end of the
  /// script's connection, a revoked grant, and the pane's close each fail the wait at once. The
  /// applet is told to drop it, and nothing ran.
  func testEachWayAScriptLosesAuthorityFailsItsWaitAtOnce() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    func failure(of task: Task<ScriptValue, Error>) async -> ScriptCallError? {
      guard case .failure(let error)? = await settled("the wait", task) else { return nil }

      return error as? ScriptCallError
    }

    var (pane, notes) = notesPane(fixture, controller)
    var waiting = startWait(fixture, controller, pane)

    await waitUntil("the first wait is pending") { controller.dispatcher.pendingCount == 1 }
    controller.disconnect(pane)

    let disconnected = await failure(of: waiting)

    XCTAssertEqual(disconnected?.kind, .refused)
    XCTAssertEqual(controller.dispatcher.pendingCount, 0)
    XCTAssertEqual(notes.cancelledWaits, 1)
    XCTAssertEqual(notes.waitingCount, 0)

    controller.enableRemoteControl(pane)

    let ended = Flag(true)

    waiting = startWait(fixture, controller, pane) {
      guard ended.on else { throw ScriptCallError.refused("the script ended") }
    }

    await waitUntil("the second wait is pending") { controller.dispatcher.pendingCount == 1 }
    ended.on = false
    controller.controllerEnded(1)

    let finished = await failure(of: waiting)

    XCTAssertEqual(finished?.text, "the script ended")
    XCTAssertEqual(controller.dispatcher.pendingCount, 0)
    XCTAssertEqual(notes.cancelledWaits, 2)

    waiting = startWait(fixture, controller, pane)

    await waitUntil("the third wait is pending") { controller.dispatcher.pendingCount == 1 }
    controller.closePane(pane, appletEnded: false)

    let closed = await failure(of: waiting)

    XCTAssertEqual(closed?.kind, .notFound)
    XCTAssertEqual(controller.dispatcher.pendingCount, 0)
    XCTAssertEqual(notes.cancelledWaits, 3)

    (pane, notes) = notesPane(fixture, controller)
    waiting = startWait(fixture, controller, pane)

    await waitUntil("the fourth wait is pending") { controller.dispatcher.pendingCount == 1 }
    controller.window?.close()

    let windowClosed = await failure(of: waiting)

    XCTAssertEqual(windowClosed?.kind, .notFound)
    XCTAssertEqual(controller.dispatcher.pendingCount, 0)
  }

  /// Catches a control change that leaves a script's wait pending. Starting a driver on the pane
  /// issues a new control generation, so the script's grant over the pane is stale. The wait
  /// fails at once, with the applet told to drop it, and does not hold its slot until the applet
  /// settles it.
  func testStartingADriverFailsAScriptsWaitOnThePane() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, notes) = notesPane(fixture, controller)
    let waiting = startWait(fixture, controller, pane)

    await waitUntil("the wait is pending") { controller.dispatcher.pendingCount == 1 }

    try controller.declareExecDriver(fixture.declaration("silent"), for: pane)
    await controller.runSettled(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

    await waitUntil("the wait fails", timeout: 3) { controller.dispatcher.pendingCount == 0 }

    guard controller.dispatcher.pendingCount == 0 else {
      return XCTFail("a wait survived a driver starting on its pane")
    }

    XCTAssertEqual(notes.cancelledWaits, 1)

    guard case .failure(let error)? = await settled("the wait", waiting) else {
      return XCTFail("a wait survived a driver starting on its pane")
    }

    XCTAssertEqual((error as? ScriptCallError)?.kind, .refused)
  }

  /// Catches a pending reply that reaches a script whose grant ended while the applet held it. The
  /// grant ends with no revalidation, and the applet then completes the wait. The second check
  /// refuses it, so the script sees the revocation and not the answer.
  func testACompletedWaitChecksTheScriptsGrantAgain() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, _) = notesPane(fixture, controller)
    let allowed = Flag(true)
    let waiting = startWait(fixture, controller, pane) {
      guard allowed.on else { throw ScriptCallError.refused("revoked") }
    }

    await waitUntil("the wait is pending") { controller.dispatcher.pendingCount == 1 }
    allowed.on = false

    let ending = await settled("the ending command") {
      try await fixture.command(
        controller, pane, "set-notes", #"{"text":"go"}"#, type: NotesFixture.typeID)
    }

    XCTAssertNotNil(ending)

    guard case .failure(let error)? = await settled("the wait", waiting) else {
      return XCTFail("a wait answered a script whose grant had ended")
    }

    XCTAssertEqual((error as? ScriptCallError)?.text, "revoked")
  }

  /// Catches a command that ran but whose reply a script cannot hold, reported as an ordinary
  /// failure. The script must learn that the command took effect.
  func testAReplyAScriptCannotHoldSaysTheCommandRan() {
    var deep = JSONValue.string("bottom")

    for _ in 0...ScriptValue.maxDepth { deep = .array([deep]) }

    let wide = JSONValue.object(
      Dictionary(uniqueKeysWithValues: (0...ScriptValue.maxRecordFields).map { ("k\($0)", .null) }))

    for reply in [deep, wide] {
      XCTAssertThrowsError(try WindowScripting.scriptValue(reply, depth: 0)) { error in
        XCTAssertEqual((error as? ScriptCallError)?.kind, .replyLost)
        XCTAssertTrue(
          (error as? ScriptCallError)?.text.contains("the command ran") == true, "\(error)")
      }
    }
  }

  /// Catches a quit that leaves a driver running. The driver ignores SIGTERM and its group is its
  /// own, so only a SIGKILL that goes out before the app exits ends it. The kill grace is far
  /// longer than the test, so the delayed SIGKILL of an ordinary close cannot be what ends it.
  func testQuitEndsEveryDriverBeforeTheAppExits() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.execKillGrace = .seconds(60)
    try controller.declareExecDriver(fixture.declaration("ignore-term"), for: pane)
    await controller.runSettled(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

    await waitUntil("the driver connects") { isRunning(controller, pane) }

    let pid = try XCTUnwrap(controller.execAttachments[pane]?.channel?.pid)
    let driver = try XCTUnwrap(ProcessRecord(pid: pid), "the connected driver has no start time")
    let started = Date()

    addTeardownBlock { ProcessSender.signal(SIGKILL, driver, expecting: .token) }

    fixture.windows.endDriversForQuit()

    XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the quit waited without a bound")

    await waitUntil("the driver is gone", timeout: 3) { kill(pid, 0) != 0 }
  }

  /// Catches a fixture cleanup that leaves a driver for the kill grace to end. A test that fails
  /// with a long grace, or a process that ends before the delayed SIGKILL, would leave a driver
  /// that ignores SIGTERM running for good. The cleanup ends every driver's group before it
  /// returns. It cannot prove the cleanup runs when the test process itself is killed.
  func testTheFixtureCleanUpEndsADriverThatIgnoresSigtermWithoutWaitingForTheKillGrace()
    async throws
  {
    let fixture = try ExecPaneFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.execKillGrace = .seconds(60)
    try controller.declareExecDriver(fixture.declaration("ignore-term"), for: pane)
    await controller.runSettled(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

    await waitUntil("the driver connects") { isRunning(controller, pane) }

    let pid = try XCTUnwrap(controller.execAttachments[pane]?.channel?.pid)
    let driver = try XCTUnwrap(ProcessRecord(pid: pid), "the connected driver has no start time")

    addTeardownBlock { ProcessSender.signal(SIGKILL, driver, expecting: .token) }

    fixture.cleanUp()

    await waitUntil("the driver is gone", timeout: 3) { kill(pid, 0) != 0 }
  }

  /// Catches a stalled driver that holds the main thread: while it neither reads nor writes, and
  /// the applet floods it with events, main-thread work still runs within a turn.
  ///
  /// The clicks themselves cost the main thread time on any machine, and a CI runner is several
  /// times slower. So the flood is measured against the same clicks with no driver running, not
  /// against a fixed time.
  func testAStalledDriverNeverHoldsTheMainThread() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let clicks = 20_000

    try controller.declareExecDriver(fixture.declaration("stall"), for: pane)

    let idle = try XCTUnwrap(fixture.slides(controller, pane))
    let idleStarted = Date()

    for _ in 0..<clicks { idle.button.performClick(nil) }

    let idleCost = Date().timeIntervalSince(idleStarted)

    await controller.runSettled(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)

    await waitUntil("the driver connects") { isRunning(controller, pane) }

    let applet = try XCTUnwrap(fixture.slides(controller, pane))
    let started = Date()

    for _ in 0..<clicks { applet.button.performClick(nil) }

    let floodCost = Date().timeIntervalSince(started)

    XCTAssertLessThan(
      floodCost, 2 * idleCost, "the flood cost \(floodCost) s against \(idleCost) s with no driver")

    let turned = Flag(false)
    DispatchQueue.main.async { MainActor.assumeIsolated { turned.on = true } }

    await waitUntil("the main thread takes another turn", timeout: 2) { turned.on }
  }

  /// Catches a launch asked about, or started, from a folder that could not be checked, and one
  /// that Run cannot try again.
  func testALaunchFromAFolderThatCannotBeCheckedAsksNothingUntilRunChecksIt() async throws {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let folders = SwitchedFolders()
    let directory = fixture.scratch.path

    fixture.windows.folderResolver = folders.resolving
    fixture.windows.linkResolver = fixture.windows.folderResolver
    folders.lose(directory)

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(
      fixture.declaration("exit", ["0"], directory: directory), for: pane)
    await controller.runSettled(pane)

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    guard case .ended(let message) = attachment.state else { return XCTFail("\(attachment.state)") }

    XCTAssertEqual(
      message,
      MainWindowController.uncheckedLaunchFolder(directory, reason: SwitchedFolders.reason))
    XCTAssertTrue(authority.requests.isEmpty, "a folder that does not answer was asked about")

    folders.find(directory)
    await controller.runSettled(pane)

    XCTAssertEqual(authority.requests.count, 1)
  }

  /// Catches a start that changes into a folder that stopped answering while the user was being
  /// asked, which would hold the main thread.
  func testAFolderLostWhileTheUserAnswersStartsNothing() async throws {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let folders = SwitchedFolders()
    let directory = fixture.scratch.path

    fixture.windows.folderResolver = folders.resolving
    fixture.windows.linkResolver = fixture.windows.folderResolver

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(
      fixture.declaration("exit", ["0"], directory: directory), for: pane)
    await controller.runSettled(pane)

    // The start looks up the folder the prompt named, which is where the written one leads.
    folders.lose(try XCTUnwrap(authority.requests.first).launch.directory)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)
    await controller.settleRun(pane)

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    guard case .ended(let message) = attachment.state else { return XCTFail("\(attachment.state)") }

    XCTAssertTrue(message.contains("could not be checked"), message)
    XCTAssertNil(attachment.channel)
    XCTAssertEqual(attachment.run, 0)
  }
}

@MainActor
private final class SettledBox {
  var result: Result<ScriptValue, Error>?
}

@MainActor
private final class Flag {
  var on: Bool

  init(_ on: Bool) { self.on = on }
}

/// The dispatcher's turns, held so a test runs them when it chooses.
@MainActor
private final class Turns {
  var pending: [@MainActor () -> Void] = []

  func run() {
    let bodies = pending
    pending = []
    for body in bodies { body() }
  }
}

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}
