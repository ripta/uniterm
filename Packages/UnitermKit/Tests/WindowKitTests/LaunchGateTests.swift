import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import FileRouting
import LayoutKit
import PaneModel
import Preferences
import XCTest

@testable import WindowKit

private let finder = SenderIdentity(
  pid: 100, pidVersion: 1, signingIdentifier: "com.apple.finder", teamIdentifier: nil,
  isPlatformBinary: true, isAppleAnchored: true, opener: "Finder")

/// What the app's hooks saw, in the order they ran.
@MainActor
private final class Probe {
  var log: [String] = []
  var openAnchors: [RouteAnchor?] = []
  var openTasks: [Task<Void, Never>] = []

  /// Every command a hook ran, and the activates and hides the gate did, in the order they came.
  var order: [String] = []

  func ran(_ name: String) {
    log.append(name)
    order.append(name)
  }

  var pickedWindows: [NSWindow?] = []
  var answer: [URL] = []
  var fileOpens: FileOpenCommands?
  weak var windows: WindowSet?
}

/// A window set, a command registry and menu, a routed opener, and a launch gate over fake
/// applets. It is the app's launch wiring with the real system left out: nothing hides or quits the
/// test runner, and nothing touches the clipboard.
@MainActor
private final class GateFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-launch-gate")
  let directory: URL
  let probe = Probe()
  let box = RoutedBox()
  let notifications = NotificationCenter()
  let windows: WindowSet
  let registry: CommandRegistry
  let menu: CommandMenu
  let gate: LaunchGate
  let coordinator: LaunchOpenCoordinator
  private(set) var restorers = AppletRestorers([])
  private(set) var stores: [LayoutStore] = []

  static let screens = [
    ScreenArea(
      frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
      visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
  ]

  init(openImmediately: Bool = false) throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-launch-gate-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let probe = probe
    let box = box
    let settings = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: settings)

    let registry = CommandRegistry(
      app: AppCommandHooks(
        newWindow: {
          probe.ran("new window")
          _ = try? probe.windows?.open()
        },
        showSettings: { probe.ran("settings") },
        showPendingRequests: { probe.ran("pending requests") },
        installCommandLineTool: { probe.ran("install") },
        openFile: { anchor in
          probe.ran("open file")
          probe.openAnchors.append(anchor)

          if let fileOpens = probe.fileOpens {
            probe.openTasks.append(Task { @MainActor in await fileOpens.open(from: anchor) })
          }
        },
        quitApp: { probe.ran("quit") }),
      screenshots: ScreenshotService(
        pasteboard: NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))))
    self.registry = registry

    let restore = AppletRestorers.testing { description in
      guard case .string(let title) = description.payload else {
        throw AppletRestoreError.corrupt("no title")
      }

      let applet = FakeApplet()
      applet.title = title
      return applet
    }
    restorers = restore

    let make: AppletFactory = { _, _ in
      let applet = FakeApplet()
      applet.title = "new"
      return applet
    }

    let windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      screens: { Self.screens },
      makeRestoredController: { identifier, restored in
        MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier, commands: registry,
          content: .restored(restored), restorers: restore, directories: .testing(),
          makeApplet: make
        ).detachFromRealScreen()
      },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier, commands: registry,
          startingWith: applet, directories: .testing(), makeApplet: make
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier,
          startingIn: directory, commands: registry, restorers: restore,
          directories: .testing(), makeApplet: make
        ).detachFromRealScreen()
      })

    self.windows = windows
    probe.windows = windows

    let declarations = [
      AppletTypeDeclaration(
        typeID: "viewer", displayName: "Viewer", symbolName: "doc.text",
        opens: [OpenedType("public.plain-text", rank: .owner)]),
      AppletTypeDeclaration(
        typeID: "terminal", displayName: "Terminal", symbolName: "terminal",
        opens: [OpenedType("public.folder", rank: .owner)]),
    ]

    var factories: [String: AppletSourceFactory] = [:]

    for id in ["viewer", "terminal"] {
      factories[id] = { source, start in
        let file = source.url

        box.entries.append((file, start))

        let applet = FakeApplet()
        applet.title = id
        applet.currentDirectory = start
        box.made.append(applet)
        return applet
      }
    }

    let opener = RoutedOpener(
      windows: windows, declarations: declarations, factories: factories,
      look: testLook(), patience: patient, store: SavedChoiceStore(defaults: testDefaults.defaults),
      confirmBatch: { _, _ in true })

    coordinator = LaunchOpenCoordinator(
      windows: windows, opener: opener,
      openFallbackWindow: {
        probe.ran("fallback window")
        _ = try? probe.windows?.open()
      })

    probe.fileOpens = FileOpenCommands(
      opener: opener,
      directories: DirectoryResolver(home: FileManager.default.homeDirectoryForCurrentUser.path),
      picker: { _, window in
        probe.pickedWindows.append(window)
        return probe.answer
      })

    gate = LaunchGate(
      center: notifications, hide: { probe.order.append("hide") },
      activate: { probe.order.append("activate") })
    gate.openIfNone = { (try? windows.openIfNone()) ?? false }
    gate.connectOpens { [coordinator] urls, sender in coordinator.receive(urls, from: sender) }

    registry.launchGate = gate

    menu = CommandMenu(
      registry: registry, activeController: { [weak windows] in windows?.activeController })

    if openImmediately {
      gate.finish()
    }
  }

  func cleanUp() {
    for controller in windows.controllers { controller.window?.close() }

    for store in stores { store.release() }

    // The gate and the file opens hold the windows, and the windows hold both through the registry.
    // Without this, each test's windows outlive it.
    registry.launchGate = nil
    probe.fileOpens = nil

    testDefaults.discard()
    try? FileManager.default.removeItem(at: directory)
  }

  /// Runs the menu item of a command, as a click or a key equivalent does.
  func perform(_ id: CommandID) throws {
    menu.performCommand(CommandMenuItem(try XCTUnwrap(registry.command(id))))
  }

  /// A launch over `layoutDirectory`, with the open coordinator's pending answer wired as the app
  /// wires it.
  func persistence(
    over layoutDirectory: URL, readHold: @escaping @Sendable () -> Void = {}
  ) -> LayoutPersistence {
    let store = LayoutStore(directory: layoutDirectory)
    stores.append(store)

    return LayoutPersistence(
      store: store, windows: windows, restorers: restorers, scheduler: WakeScheduler().schedule,
      afterLaunch: { $0() }, readHold: readHold)
  }

  @discardableResult
  func launch(_ persistence: LayoutPersistence) async throws -> LayoutPersistence.Outcome {
    switch await persistence.launch(hasPendingOpen: { [coordinator] in coordinator.hasPending }) {
    case .finished(let outcome):
      return outcome

    case .failed(let error):
      throw error

    case .quit:
      throw XCTSkip("the launch ended on a quit")
    }
  }

  func folder(_ name: String) throws -> URL {
    let url = directory.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func textFile(_ name: String) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try Data("x".utf8).write(to: url)
    return url
  }

  func plantLayout(windows count: Int) throws -> URL {
    let layoutDirectory = directory.appendingPathComponent("layout", isDirectory: true)
    try FileManager.default.createDirectory(at: layoutDirectory, withIntermediateDirectories: true)

    let layout = SavedLayout(
      windows: (0..<count).map { savedWindow(tree: savedPane(1, "saved\($0)")) })
    try LayoutCodec.encode(layout).write(to: layoutDirectory.appendingPathComponent("layout.json"))

    return layoutDirectory
  }

  /// The windows and the pane count of each, so two launches compare as one value.
  var shape: [Int] { windows.controllers.map { $0.paneIDs.count } }
}

/// The launch gate holds every command and entry point but Quit until the launch finishes. While
/// the launch is synchronous nothing arrives early, so these tests drive each entry point through
/// the gate before it finishes.
@MainActor
final class LaunchGateTests: XCTestCase {
  private func makeFixture(openImmediately: Bool = false) throws -> GateFixture {
    let fixture = try GateFixture(openImmediately: openImmediately)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  // MARK: Commands

  /// Catches a command that runs during the launch, or one that replays out of order. A menu
  /// click and a key equivalent both reach the menu's action, so one path stands for both.
  func testCommandsReplayInArrivalOrderAfterTheLaunchFinishes() throws {
    let fixture = try makeFixture()

    try fixture.perform(.showSettings)
    try fixture.perform(.newWindow)
    try fixture.perform(.installCommandLineTool)
    try fixture.perform(.showPendingRequests)

    XCTAssertTrue(fixture.probe.log.isEmpty, "nothing runs while the launch runs")
    XCTAssertTrue(fixture.windows.controllers.isEmpty)

    fixture.gate.finish()

    XCTAssertEqual(
      fixture.probe.log, ["settings", "new window", "install", "pending requests"])
    XCTAssertEqual(fixture.windows.controllers.count, 1)
  }

  /// Catches a command that still waits after the launch. With the gate finished, a click runs at
  /// once.
  func testCommandsRunAtOnceAfterTheLaunchFinishes() throws {
    let fixture = try makeFixture(openImmediately: true)

    try fixture.perform(.showSettings)

    XCTAssertEqual(fixture.probe.log, ["settings"])
  }

  /// Catches a command held by a path that bypasses the registry's no-window run. It holds too,
  /// and it says it has not run.
  func testARunWithNoWindowIsHeldToo() throws {
    let fixture = try makeFixture()

    XCTAssertFalse(fixture.registry.runWithoutWindow(.newWindow))
    XCTAssertTrue(fixture.probe.log.isEmpty)

    fixture.gate.finish()

    XCTAssertEqual(fixture.probe.log, ["new window"])
  }

  /// Catches a Quit that waits for a launch whose read has no bound.
  func testQuitRunsAtOnce() throws {
    let fixture = try makeFixture()

    try fixture.perform(.showSettings)
    try fixture.perform(.quit)

    XCTAssertEqual(fixture.probe.log, ["quit"])
    XCTAssertEqual(fixture.gate.held, [.command(.showSettings)])
  }

  /// Catches a command held at the hook, which would replay File > Open with the anchor it had
  /// when it arrived. It arrives with no window and replays with the window that opened since. The
  /// panel hangs from that window, and the file lands beside its focused pane.
  func testFileOpenReadsTheActiveWindowAndPaneWhenItReplays() async throws {
    let fixture = try makeFixture()
    let file = try fixture.textFile("a.txt")
    fixture.probe.answer = [file]

    try fixture.perform(.openFile)

    XCTAssertTrue(fixture.probe.openAnchors.isEmpty)

    let controller = try fixture.windows.open()
    fixture.gate.finish()

    let anchor = try XCTUnwrap(fixture.probe.openAnchors.first.flatMap { $0 })
    XCTAssertTrue(anchor.controller === controller)
    XCTAssertEqual(anchor.pane, controller.focusedPane)

    for task in fixture.probe.openTasks { await task.value }

    XCTAssertEqual(fixture.probe.pickedWindows.count, 1)
    XCTAssertTrue(fixture.probe.pickedWindows[0] === controller.window)
    XCTAssertEqual(controller.paneIDs.count, 2)
    XCTAssertEqual(fixture.box.entries.map(\.file), [file])
    XCTAssertEqual(fixture.windows.controllers.count, 1)
  }

  // MARK: Dock click

  /// Catches a held Dock click that tells AppKit to go on, which would unminimize or open on its
  /// own. A held click says it was handled.
  func testAHeldDockClickAnswersThatItWasHandled() throws {
    let fixture = try makeFixture()

    XCTAssertFalse(fixture.gate.shouldHandleReopen())
    XCTAssertTrue(fixture.windows.controllers.isEmpty)
  }

  /// Catches a Dock click that replays as a plain new window. A restored launch must end with only
  /// its saved windows.
  func testARestoredLaunchWithADockClickHeldEndsWithOnlyTheSavedWindows() async throws {
    let fixture = try makeFixture()
    let layout = try fixture.plantLayout(windows: 2)

    XCTAssertFalse(fixture.gate.shouldHandleReopen())

    let outcome = try await fixture.launch(fixture.persistence(over: layout))
    fixture.coordinator.launchFinished()
    fixture.gate.finish()

    XCTAssertEqual(outcome, .restored(windows: 2))
    XCTAssertEqual(fixture.windows.controllers.count, 2)
  }

  /// Catches a Dock click that does nothing once the launch has ended with no window open.
  func testADockClickAfterTheLaunchOpensAWindowOnlyWhenNoneIsOpen() throws {
    let fixture = try makeFixture(openImmediately: true)

    XCTAssertFalse(fixture.gate.shouldHandleReopen(), "no window was open, so one opened")
    XCTAssertEqual(fixture.windows.controllers.count, 1)

    XCTAssertTrue(fixture.gate.shouldHandleReopen(), "a window is open, so AppKit goes on")
    XCTAssertEqual(fixture.windows.controllers.count, 1)
  }

  // MARK: Activate and Hide

  /// Catches a replay that runs before the app is activated. The gate owns the order, so the
  /// delegate cannot move it. A command that shows a window must find the app active.
  func testTheGateActivatesTheAppBeforeItReplaysAnything() throws {
    let fixture = try makeFixture()

    try fixture.perform(.showSettings)
    try fixture.perform(.newWindow)
    _ = fixture.gate.shouldHandleReopen()

    XCTAssertTrue(fixture.probe.order.isEmpty)

    fixture.gate.finish()
    fixture.gate.finish()

    XCTAssertEqual(fixture.probe.order, ["activate", "settings", "new window"])
  }

  /// Catches a Hide the replay undoes. Hide is held ahead of Settings and New Window, and both
  /// show a window and activate the app in the real app. The Hide applies once, after them.
  func testAHeldHideAppliesOnceAfterTheWholeReplay() throws {
    let fixture = try makeFixture()

    try fixture.perform(.hideApp)
    try fixture.perform(.showSettings)
    try fixture.perform(.newWindow)
    try fixture.perform(.hideApp)

    XCTAssertTrue(fixture.probe.order.isEmpty)

    fixture.gate.finish()

    XCTAssertEqual(fixture.probe.order, ["activate", "settings", "new window", "hide"])
  }

  /// Catches a Hide from outside the app, such as the Dock menu's, that the activate undoes. It
  /// hides once, after the replay.
  func testAHideFromOutsideDuringTheLaunchAppliesOnceAfterTheReplay() throws {
    let fixture = try makeFixture()

    try fixture.perform(.newWindow)
    fixture.notifications.post(name: NSApplication.didHideNotification, object: nil)
    fixture.notifications.post(name: NSApplication.didHideNotification, object: nil)

    XCTAssertTrue(fixture.probe.order.isEmpty)

    fixture.gate.finish()

    XCTAssertEqual(fixture.probe.order, ["activate", "new window", "hide"])
  }

  /// Catches a Hide again that nobody asked for. Without a Hide during the launch, the app stays
  /// shown, and a Hide after the launch is the user's own.
  func testNoHideIsAppliedWithoutOneDuringTheLaunch() throws {
    let fixture = try makeFixture()

    fixture.gate.finish()
    fixture.notifications.post(name: NSApplication.didHideNotification, object: nil)

    XCTAssertEqual(fixture.probe.order, ["activate"])
  }

  // MARK: Finder opens

  /// Catches an open that arrives before the coordinator exists, and is lost or replayed late.
  /// The opens reach the coordinator in the order they came.
  func testOpensBeforeTheCoordinatorExistsReachItInOrder() {
    let gate = LaunchGate(center: NotificationCenter(), hide: {}, activate: {})
    var received: [[URL]] = []

    gate.receiveOpen([URL(fileURLWithPath: "/synthetic/a")], from: nil)
    gate.receiveOpen([URL(fileURLWithPath: "/synthetic/b")], from: nil)

    gate.connectOpens { urls, _ in received.append(urls) }
    gate.receiveOpen([URL(fileURLWithPath: "/synthetic/c")], from: nil)

    XCTAssertEqual(
      received.map { $0.map(\.path) }, [["/synthetic/a"], ["/synthetic/b"], ["/synthetic/c"]])
  }

  /// Catches a deferral that changes where a Finder open lands. The same launch runs twice: once
  /// with the Cmd-N pressed after the launch, and once with the Cmd-N held during it. The windows
  /// and panes must match.
  ///
  /// The unheld run is a model of today's order, not a capture of it. It presses Cmd-N after the
  /// launch returns and before the coordinator's drain task runs. Whether the real app's event loop
  /// runs the task or the key event first is not something a package test can settle.
  func testAFinderOpenAndAHeldNewWindowPlaceAsTheUnheldLaunchPlacesThem() async throws {
    func run(held: Bool) async throws -> [Int] {
      let fixture = try makeFixture(openImmediately: !held)
      let folder = try fixture.folder("project")

      if held {
        try fixture.perform(.newWindow)
      }

      fixture.coordinator.receive([folder], from: finder)
      XCTAssertTrue(fixture.coordinator.hasPending)

      let layout = fixture.directory.appendingPathComponent("layout", isDirectory: true)
      try await fixture.launch(fixture.persistence(over: layout))
      fixture.coordinator.launchFinished()

      if held {
        fixture.gate.finish()
      } else {
        try fixture.perform(.newWindow)
      }

      await fixture.coordinator.idle()

      XCTAssertEqual(fixture.box.entries.map(\.file), [folder])
      return fixture.shape
    }

    let unheld = try await run(held: false)
    let held = try await run(held: true)

    XCTAssertEqual(held, unheld)
    XCTAssertEqual(held, [2], "the routed terminal splits beside the Cmd-N window's shell")
  }

  // MARK: Window decisions

  /// Catches a held command counted as a pending open. A fresh launch makes its default window,
  /// and the replayed Cmd-N adds its own beside it.
  func testAFreshLaunchWithANewWindowHeldEndsWithTheDefaultAndTheNewWindow() async throws {
    let fixture = try makeFixture()

    try fixture.perform(.newWindow)
    XCTAssertFalse(fixture.coordinator.hasPending)

    let layout = fixture.directory.appendingPathComponent("layout", isDirectory: true)
    let outcome = try await fixture.launch(fixture.persistence(over: layout))
    fixture.coordinator.launchFinished()

    XCTAssertEqual(outcome, .fresh)
    XCTAssertEqual(fixture.windows.controllers.count, 1, "the launch opened its default window")

    fixture.gate.finish()

    XCTAssertEqual(fixture.windows.controllers.count, 2)
    XCTAssertEqual(fixture.probe.log, ["new window"])
  }

  // MARK: Quit during the read

  /// Catches a quit that replays a held command, opens a window for a routed open, or finishes the
  /// gate. With a Cmd-N held and a routed open queued, a quit during the read ends the launch with
  /// no window, nothing replayed, and the layout file byte for byte as it was.
  func testAQuitDuringTheReadReplaysNothingAndOpensNoWindow() async throws {
    let fixture = try makeFixture()
    let layout = try fixture.plantLayout(windows: 1)
    let file = layout.appendingPathComponent("layout.json")
    let original = try Data(contentsOf: file)
    let folder = try fixture.folder("project")

    try fixture.perform(.newWindow)
    fixture.coordinator.receive([folder], from: finder)

    let arrived = XCTestExpectation(description: "the read reached its hold")
    let release = DispatchSemaphore(value: 0)
    let persistence = fixture.persistence(
      over: layout,
      readHold: {
        arrived.fulfill()
        release.wait()
      })

    var replies = 0
    let ended = XCTestExpectation(description: "the launch ended")

    persistence.launch(
      hasPendingOpen: { [coordinator = fixture.coordinator] in coordinator.hasPending },
      completion: { end in
        if case .quit = end { ended.fulfill() }
      })

    await fulfillment(of: [arrived], timeout: 60)

    XCTAssertEqual(persistence.requestQuit { replies += 1 }, .holding)
    release.signal()
    await fulfillment(of: [ended], timeout: 60)

    XCTAssertEqual(replies, 1)
    XCTAssertTrue(fixture.windows.controllers.isEmpty)
    XCTAssertEqual(fixture.probe.log, [], "the held Cmd-N did not replay")
    XCTAssertFalse(fixture.gate.isFinished)
    XCTAssertTrue(fixture.coordinator.hasPending, "the routed open is still waiting")
    XCTAssertEqual(try Data(contentsOf: file), original)
    XCTAssertTrue(fixture.box.entries.isEmpty)
  }

  // MARK: Launches with no saved layout

  /// Catches a launch path that never reaches the end of the launch. A lock that cannot be taken
  /// and a second instance each open no saved layout, and still replay the held command and the
  /// routed open that waited. It runs the real `LayoutPersistence` for both.
  func testAnUnavailableLayoutAndASecondInstanceReplayHeldCommandsAndRoutedOpens() async throws {
    enum Path: CaseIterable {
      case lockCannotBeTaken
      case secondInstance
    }

    for path in Path.allCases {
      let fixture = try makeFixture()
      let folder = try fixture.folder("project")

      try fixture.perform(.newWindow)
      fixture.coordinator.receive([folder], from: finder)

      switch path {
      case .lockCannotBeTaken:
        let notFolder = fixture.directory.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: notFolder)

        let outcome = try await fixture.launch(fixture.persistence(over: notFolder))
        XCTAssertEqual(outcome, .unavailable)

      case .secondInstance:
        let shared = fixture.directory.appendingPathComponent("shared", isDirectory: true)

        let other = try makeFixture()
        try await other.launch(other.persistence(over: shared))

        let outcome = try await fixture.launch(fixture.persistence(over: shared))
        XCTAssertEqual(outcome, .secondInstance)
      }

      XCTAssertTrue(fixture.windows.controllers.isEmpty, "\(path): the routed open waits")

      fixture.coordinator.launchFinished()
      fixture.gate.finish()
      await fixture.coordinator.idle()

      XCTAssertEqual(fixture.probe.log, ["new window"], "\(path)")
      XCTAssertEqual(fixture.box.entries.map(\.file), [folder], "\(path)")
      XCTAssertFalse(fixture.coordinator.hasPending, "\(path)")
      XCTAssertTrue(fixture.gate.isFinished, "\(path)")
    }
  }

  /// Catches a replay that waits on a layout object. With no layout folder the app delegate builds
  /// no `LayoutPersistence`, opens its own window unless an open waits, and goes on to finish the
  /// launch. This models that branch with the same calls. It cannot prove the delegate takes the
  /// branch. The UI tests cover that.
  func testALaunchWithNoLayoutFolderStillReplaysHeldCommandsAndRoutedOpens() async throws {
    let fixture = try makeFixture()
    let folder = try fixture.folder("project")

    try fixture.perform(.newWindow)
    fixture.coordinator.receive([folder], from: finder)

    if !fixture.coordinator.hasPending {
      try fixture.windows.open()
    }

    XCTAssertTrue(fixture.windows.controllers.isEmpty, "the routed open waits")

    fixture.coordinator.launchFinished()
    fixture.gate.finish()
    await fixture.coordinator.idle()

    XCTAssertEqual(fixture.probe.log, ["new window"])
    XCTAssertEqual(fixture.box.entries.map(\.file), [folder])
    XCTAssertTrue(fixture.gate.isFinished)
  }

  // MARK: Wiring

  /// Catches a replay that loses the active window because the gate and the menu were wired in the
  /// other order. The gate is assigned after the menu is built, as the app never does, and File >
  /// Open must still find its anchor at replay.
  func testAGateAssignedAfterTheMenuStillReplaysThroughTheActiveWindow() throws {
    let fixture = try makeFixture()
    let late = LaunchGate(center: NotificationCenter(), hide: {}, activate: {})

    fixture.registry.launchGate = late

    try fixture.perform(.openFile)
    XCTAssertTrue(fixture.probe.openAnchors.isEmpty)

    let controller = try fixture.windows.open()
    late.finish()

    let anchor = try XCTUnwrap(fixture.probe.openAnchors.first.flatMap { $0 })
    XCTAssertTrue(anchor.controller === controller)
  }

  // MARK: Re-entry

  /// Catches a command that arrives during the replay and runs ahead of the ones still waiting.
  /// It goes to the end of the line.
  func testACommandThatArrivesDuringTheReplayRunsLast() throws {
    let fixture = try makeFixture()
    var injected = false

    fixture.gate.runCommand = { [unowned fixture] id in
      fixture.probe.log.append(id.rawValue)

      if !injected {
        injected = true
        try? fixture.perform(.showPendingRequests)
      }
    }

    try fixture.perform(.showSettings)
    try fixture.perform(.newWindow)

    fixture.gate.finish()

    XCTAssertEqual(
      fixture.probe.log,
      [
        CommandID.showSettings.rawValue, CommandID.newWindow.rawValue,
        CommandID.showPendingRequests.rawValue,
      ])
  }
}
