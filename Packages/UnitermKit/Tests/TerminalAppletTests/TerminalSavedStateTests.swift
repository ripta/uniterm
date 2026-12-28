import AppKit
import AppletKit
import AppletTestSupport
import DefaultsTestSupport
import DirectoryTestSupport
import Preferences
import Theme
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface
@testable import WindowKit

/// An engine that refuses to start a session in one directory and hands every other to a fake.
@MainActor
private final class RefusingEngine: TerminalEngine {
  struct Refused: Error {}

  let inner = FakeEngine()
  let refused: String
  var anySessionRunningSomething = false

  init(refusing refused: String) { self.refused = refused }

  func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession {
    if launch.workingDirectory.path == refused { throw Refused() }

    return try inner.makeSession(
      launch: launch, clipboardPolicy: clipboardPolicy, area: area)
  }

  func apply(palette: ThemePalette) throws {}
}

/// The terminal's saved state: the revision the window checks, the record each tab keeps, and the
/// description built from the records. The window's own change check and snapshot run against the
/// real applet where the window decides.
@MainActor
final class TerminalSavedStateTests: XCTestCase {
  private let testDefaults = TestDefaults(prefix: "uniterm-terminal-saved")
  private var directory: URL!

  /// A session holds its applet weakly, and an applet holds its host weakly.
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-terminal-saved-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  override func tearDown() async throws {
    testDefaults.discard()
    try? FileManager.default.removeItem(at: directory)
  }

  private let directories = DirectoryResolver.testing(home: "/home-x")

  private func shell(
    tabs: Int = 1, engine: FakeEngine = FakeEngine(), store: ScrollbackStore? = nil
  ) -> TerminalApplet {
    let host = RecordingHost()
    host.answer = true
    hosts.append(host)

    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/tmp")), directories: directories,
      scrollbackStore: store)
    applet.host = host
    applet.start(origin: .user)
    retained.append(applet)

    for _ in 1..<max(tabs, 1) { applet.openResolvedTab(in: "/tmp") }

    return applet
  }

  private func fire(_ event: TerminalEvent, in applet: TerminalApplet, tab index: Int) throws {
    let session = try XCTUnwrap(applet.tabs[index].session as? FakeSession)

    session.onEvent?(event)
  }

  /// The description the applet's own fields imply, built apart from the assembly path.
  private func expected(_ applet: TerminalApplet, command: String?) -> JSONValue {
    let description = TerminalDescription(
      mode: applet.mode, command: command,
      tabs: applet.tabs.map {
        TerminalDescription.Tab(
          workingDirectory: $0.workingDirectory, startDirectory: $0.startPath,
          scrollback: $0.savedScrollback)
      },
      selectedTab: applet.selectedTabIndex)

    do {
      return try JSONValue(encoding: description)
    } catch {
      preconditionFailure("\(error)")
    }
  }

  private func recordBuilds(_ applet: TerminalApplet) -> Int {
    applet.tabs.reduce(0) { $0 + $1.recordBuilds }
  }

  // MARK: Revision and the window

  private func window(holding applet: TerminalApplet) throws -> MainWindowController {
    let store = SettingsStore(defaults: testDefaults.defaults)

    let controller = try MainWindowController(
      appearance: AppearanceController(store: store), settings: store, directories: .testing()
    ) { _, _ in applet }

    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.window?.orderFrontRegardless()

    return controller
  }

  private func savedTerminal(_ controller: MainWindowController) throws -> TerminalDescription {
    let window = try XCTUnwrap(controller.savedWindow())

    guard case .pane(_, let description, _) = window.tree else {
      throw XCTSkip("the saved tree is not a single pane")
    }

    return try TerminalDescription.decode(description)
  }

  // MARK: Cost

  /// Catches a change check or a save whose work grows with the tab count. The window's own check
  /// and snapshot run against a real terminal at 10 tabs and at 1,000. Work is counted as the
  /// encodes of a tab, so the test cannot flake. A burst of title changes and a save encode no tab
  /// at either size, and one directory change encodes one. A save that encoded every tab again, by
  /// any path, would encode a count that grows with the tabs. The wall-clock figures print for the
  /// record only.
  func testTheWorkPerChangeDoesNotGrowWithTheTabCount() throws {
    var perTitle: [Int: Int] = [:]
    var perSave: [Int: Int] = [:]
    var perDirectory: [Int: Int] = [:]
    var perDirectorySave: [Int: Int] = [:]

    for count in [10, 1000] {
      let applet = shell(tabs: count)
      let controller = try window(holding: applet)
      defer { controller.window?.close() }

      var calls = 0
      controller.onLayoutChange = { calls += 1 }

      _ = try savedTerminal(controller)

      let revision = applet.savedStateRevision
      var mark = TerminalDescription.TabEncodeProbe.count

      for index in 0..<50 { try fire(.titleChanged("t\(index)"), in: applet, tab: count - 1) }

      perTitle[count] = TerminalDescription.TabEncodeProbe.count - mark

      XCTAssertEqual(applet.savedStateRevision, revision, "\(count) tabs: a title moved it")
      XCTAssertEqual(calls, 0, "\(count) tabs: a title called for a save")

      mark = TerminalDescription.TabEncodeProbe.count

      let start = ContinuousClock.now
      _ = try savedTerminal(controller)
      let saveTime = ContinuousClock.now - start

      perSave[count] = TerminalDescription.TabEncodeProbe.count - mark

      mark = TerminalDescription.TabEncodeProbe.count
      try fire(.workingDirectoryChanged("/synthetic/\(count)"), in: applet, tab: 0)
      perDirectory[count] = TerminalDescription.TabEncodeProbe.count - mark

      XCTAssertEqual(calls, 1, "\(count) tabs: a directory change called for no save")

      mark = TerminalDescription.TabEncodeProbe.count
      _ = try savedTerminal(controller)
      perDirectorySave[count] = TerminalDescription.TabEncodeProbe.count - mark

      print("terminal save at \(count) tabs: \(saveTime)")
    }

    XCTAssertEqual(perTitle[10], 0)
    XCTAssertEqual(perTitle[1000], 0)
    XCTAssertEqual(perSave[10], 0)
    XCTAssertEqual(perSave[1000], 0)
    XCTAssertEqual(perDirectory[10], 1)
    XCTAssertEqual(perDirectory[1000], 1)
    XCTAssertEqual(perDirectorySave[10], 0)
    XCTAssertEqual(perDirectorySave[1000], 0)
  }

  /// Catches a saved change that never reaches the layout file. The window's own change check and
  /// snapshot run against a real terminal. A background tab's directory, the selection, and a tab
  /// opened, closed, and reopened each move the revision, call for a save, and reach the next
  /// snapshot. A title, a link hover, and a command that fails in the selected tab move nothing.
  func testEachSavedChangeCallsForASaveAndAQuietReportDoesNot() async throws {
    let applet = shell(tabs: 2)
    let controller = try window(holding: applet)
    defer { controller.window?.close() }

    var calls = 0
    controller.onLayoutChange = { calls += 1 }

    _ = try savedTerminal(controller)

    func settle(_ label: String, _ check: (TerminalDescription) -> Void) throws {
      XCTAssertGreaterThan(calls, 0, "\(label): the window never calls for a save")
      check(try savedTerminal(controller))
      calls = 0
    }

    func quiet(_ label: String, _ event: TerminalEvent) throws {
      let revision = applet.savedStateRevision

      try fire(event, in: applet, tab: applet.selectedTabIndex)

      XCTAssertEqual(applet.savedStateRevision, revision, "\(label): moved the revision")
      XCTAssertEqual(calls, 0, "\(label): called for a save")
    }

    try quiet("title", .titleChanged("building"))
    try quiet("link hover", .linkHovered("https://example.com"))
    let failing = try XCTUnwrap(applet.tabs[applet.selectedTabIndex].session as? FakeSession)
    failing.commandsAnswer = TerminalCommands(
      visible: [],
      lastFinished: TerminalCommandResult(
        number: TerminalCommandNumber(rawValue: 1), exitCode: 2, duration: .seconds(1)),
      hasMarks: true, isAlternateScreen: false)
    try quiet("failed command", .commandsChanged)
    XCTAssertEqual(applet.tabs[applet.selectedTabIndex].failedExitCode, 2)
    try quiet("remote host", .remoteHostReported("example.com"))

    var revision = applet.savedStateRevision

    try fire(.workingDirectoryChanged("/synthetic/background"), in: applet, tab: 0)
    XCTAssertNotEqual(applet.savedStateRevision, revision)

    try settle("a background directory") {
      XCTAssertEqual($0.tabs[0].workingDirectory, "/synthetic/background")
    }

    revision = applet.savedStateRevision
    applet.selectTab(at: 0)
    XCTAssertNotEqual(applet.savedStateRevision, revision)
    try settle("the selection") { XCTAssertEqual($0.selectedTab, 0) }

    revision = applet.savedStateRevision
    applet.openResolvedTab(in: "/synthetic/third")
    XCTAssertNotEqual(applet.savedStateRevision, revision)
    try settle("an opened tab") { XCTAssertEqual($0.tabs.count, 3) }

    revision = applet.savedStateRevision
    let closed = await applet.closeTab(at: 2)
    XCTAssertEqual(closed, .closed)
    XCTAssertNotEqual(applet.savedStateRevision, revision)
    try settle("a closed tab") { XCTAssertEqual($0.tabs.count, 2) }

    revision = applet.savedStateRevision
    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    XCTAssertNotEqual(applet.reopenTab(stamp: stamp, startingIn: .none, select: false), .missing)
    XCTAssertNotEqual(applet.savedStateRevision, revision)
    try settle("a reopened tab") { XCTAssertEqual($0.tabs.count, 3) }
  }

  /// Catches a first report from a restored pane that the window drops. No save has happened, so
  /// the window holds no mark for the pane, and the report must count as a layout change.
  func testARestoredPanesFirstReportBeforeAnySaveCountsAsAChange() async throws {
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp")]
    ).appletDescription()

    let restored = try TerminalApplet(
      engine: FakeEngine(), restoring: description, directories: directories)
    retained.append(restored)

    let controller = try window(holding: restored)
    defer { controller.window?.close() }

    var calls = 0
    controller.onLayoutChange = { calls += 1 }

    restored.host?.appletDidChange(restored)

    XCTAssertEqual(calls, 1)
  }

  /// Catches a start that drops a tab whose session failed and leaves the layout stale. The drop
  /// moves the revision, and the next saved description holds one tab.
  func testAStartThatDropsAFailedTabMovesTheRevisionAndReachesTheSave() throws {
    let engine = RefusingEngine(refusing: "/synthetic/bad")
    let host = RecordingHost()
    hosts.append(host)

    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/tmp")), directories: directories)
    applet.host = host
    retained.append(applet)
    applet.openResolvedTab(in: "/synthetic/bad")

    XCTAssertEqual(applet.tabs.count, 2)

    let revision = applet.savedStateRevision
    let before = try TerminalDescription.decode(applet.savedDescription())

    applet.start(origin: .user)

    XCTAssertNotEqual(applet.savedStateRevision, revision)

    let after = try TerminalDescription.decode(applet.savedDescription())

    XCTAssertEqual(before.tabs.count, 2)
    XCTAssertEqual(after.tabs.count, 1)
  }

  /// Catches an equal report that rebuilds a record or moves the revision. The same directory
  /// twice moves the revision once and builds the tab's record once.
  func testTheSameDirectoryReportedTwiceChangesOnce() throws {
    let applet = shell()
    let revision = applet.savedStateRevision
    let builds = recordBuilds(applet)

    try fire(.workingDirectoryChanged("/synthetic/a"), in: applet, tab: 0)

    let moved = applet.savedStateRevision

    XCTAssertNotEqual(moved, revision)
    XCTAssertEqual(recordBuilds(applet), builds + 1)

    try fire(.workingDirectoryChanged("/synthetic/a"), in: applet, tab: 0)

    XCTAssertEqual(applet.savedStateRevision, moved)
    XCTAssertEqual(recordBuilds(applet), builds + 1)
  }

  /// Catches a quit-time scrollback ID that the record misses, which would lose scrollback on the
  /// next launch. The ID and a start that resolves a different directory are saved fields too.
  func testScrollbackAndAResolvedStartRebuildTheRecord() async throws {
    let store = ScrollbackStore(directory: directory)
    let engine = FakeEngine()
    let applet = shell(tabs: 2, engine: engine, store: store)

    engine.sessions[0].scrollback = "output"

    let revision = applet.savedStateRevision
    applet.willQuit()

    XCTAssertNotEqual(applet.savedStateRevision, revision)

    let saved = try TerminalDescription.decode(applet.savedDescription())
    XCTAssertNotNil(saved.tabs[0].scrollback)
    XCTAssertNil(saved.tabs[1].scrollback)

    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/gone", startDirectory: "/tmp")]
    ).appletDescription()

    let restored = try TerminalApplet(
      engine: engine, restoring: description,
      directories: .testing(home: "/home-x", exists: { $0 != "/gone" }))
    retained.append(restored)
    restored.host = hosts[0]

    let waiting = restored.savedStateRevision
    restored.start(origin: .user)
    await restored.settleStarts()

    XCTAssertNotEqual(restored.savedStateRevision, waiting)

    let resolved = try TerminalDescription.decode(restored.savedDescription())
    XCTAssertEqual(resolved.tabs[0].workingDirectory, "/tmp")
    XCTAssertEqual(resolved.tabs[0].startDirectory, "/tmp")
  }

  // MARK: Payload

  /// Catches an assembled payload that drifts from the description's coding, which ADR-06 would
  /// then drop from every save without an error. The expected value is the encoding of a
  /// description built from the applet's raw fields. A shell and a program run through each kind
  /// of change, and the saved description and `describe()` both match every time.
  func testTheAssembledPayloadEqualsAnIndependentEncodeAfterEachChange() async throws {
    let store = ScrollbackStore(directory: directory)
    let engine = FakeEngine()
    let applet = shell(tabs: 2, engine: engine, store: store)

    func check(_ label: String, _ applet: TerminalApplet, command: String? = nil) {
      let want = expected(applet, command: command)

      XCTAssertEqual(applet.savedDescription().payload, want, label)
      XCTAssertEqual(applet.describe().payload, want, label)
    }

    check("start", applet)

    try fire(.workingDirectoryChanged("/synthetic/a"), in: applet, tab: 0)
    check("directory", applet)

    applet.openResolvedTab(in: "/synthetic/b")
    check("opened", applet)

    applet.selectTab(at: 0)
    check("selected", applet)

    engine.sessions[0].scrollback = "output"
    applet.willQuit()
    check("scrollback", applet)

    let closed = await applet.closeTab(at: 2)
    XCTAssertEqual(closed, .closed)
    check("closed", applet)

    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    XCTAssertNotEqual(applet.reopenTab(stamp: stamp, startingIn: .none, select: true), .missing)
    check("reopened", applet)

    let restored = try TerminalApplet(
      engine: engine, restoring: applet.describe(), directories: directories,
      scrollbackStore: store)
    retained.append(restored)
    check("restored", restored)

    await restored.settleStarts()
    check("restored and started", restored)

    let program = try TerminalApplet(engine: FakeEngine(), program: "vim", directories: directories)
    program.host = hosts[0]
    retained.append(program)
    program.start(origin: .user)
    check("program", program, command: "vim")

    try fire(.workingDirectoryChanged("/synthetic/p"), in: program, tab: 0)
    check("program directory", program, command: "vim")

    let programRestored = try TerminalApplet(
      engine: FakeEngine(), restoring: program.describe(), directories: directories)
    retained.append(programRestored)
    check("program restored", programRestored, command: "vim")
  }

  /// Catches a field added to the description or its tab that the assembly does not write, even one
  /// left nil. A fixture with every field set must encode exactly the keys the types declare.
  func testEveryStoredFieldOfTheDescriptionIsWritten() throws {
    let tab = TerminalDescription.Tab(
      workingDirectory: "/a", startDirectory: "/b", scrollback: "id", openedByGroupOwner: true)

    let full = TerminalDescription(mode: .program, command: "vim", tabs: [tab], selectedTab: 0)

    guard case .object(let top) = try JSONValue(encoding: full),
      case .array(let tabs) = top["tabs"], case .object(let first) = tabs[0]
    else { return XCTFail("the description does not encode as an object") }

    XCTAssertEqual(Set(top.keys), Set(Mirror(reflecting: full).children.compactMap(\.label)))
    XCTAssertEqual(Set(first.keys), Set(Mirror(reflecting: tab).children.compactMap(\.label)))

    let applet = try TerminalApplet(engine: FakeEngine(), program: "vim", directories: directories)
    retained.append(applet)

    guard case .object(let written) = applet.savedDescription().payload else {
      return XCTFail("the saved description is not an object")
    }

    XCTAssertEqual(Set(written.keys), Set(top.keys), "the assembly writes a different set of keys")

    let store = ScrollbackStore(directory: directory)
    let engine = FakeEngine()
    let withScrollback = shell(engine: engine, store: store)
    engine.sessions[0].scrollback = "output"
    withScrollback.willQuit()

    guard case .object(let saved) = withScrollback.savedDescription().payload,
      case .array(let records) = saved["tabs"], case .object(let record) = records[0]
    else { return XCTFail("the saved description has no tab record") }

    XCTAssertEqual(
      Set(record.keys), Set(first.keys).subtracting(["openedByGroupOwner"]),
      "a record writes a different set of keys")
  }

  // MARK: The saved description alone

  /// Catches a saved description that differs from `describe()` without its undo part, or an undo
  /// part that rides along at a save.
  func testTheSavedDescriptionIsDescribeWithoutItsUndoPart() async throws {
    let applet = shell(tabs: 3)
    let closed = await applet.closeTab(at: 2)
    XCTAssertEqual(closed, .closed)

    let full = applet.describe()

    XCTAssertNotNil(full.undoState)
    XCTAssertEqual(full.withoutUndoState, applet.savedDescription())
    XCTAssertNil(applet.savedDescription().undoState)
  }

  /// Catches a save that reaches the protocol's default instead of the terminal's own answer. The
  /// default builds `describe()`, which encodes the closed tabs. The window's save, through the
  /// applet type it holds, must build no undo part.
  func testTheWindowsSaveEncodesNoUndoPart() async throws {
    let applet = shell(tabs: 3)
    let closed = await applet.closeTab(at: 2)
    XCTAssertEqual(closed, .closed)

    let controller = try window(holding: applet)
    defer { controller.window?.close() }

    let before = applet.undoPartBuilds

    let held: any Applet = applet
    _ = held.savedDescription()
    _ = try savedTerminal(controller)

    XCTAssertEqual(applet.undoPartBuilds, before, "a save built the undo part")

    _ = applet.describe()

    XCTAssertEqual(applet.undoPartBuilds, before + 1)
  }

  // MARK: Restore and reopen

  /// Catches a restore or a reopen that builds a record more than once, or a first save that
  /// builds any. A restore builds each record when it makes the tab. The start that resolves a
  /// directory is a real change, so it may rebuild once. After that a save builds none.
  func testARestoreAndAReopenBuildEachRecordOnceAndASaveBuildsNone() async throws {
    let description = try TerminalDescription(
      mode: .shell,
      tabs: [.init(workingDirectory: "/tmp"), .init(workingDirectory: "/synthetic/b")]
    ).appletDescription()

    let restored = try TerminalApplet(
      engine: FakeEngine(), restoring: description, directories: directories)
    hosts.append(RecordingHost())
    restored.host = hosts.last
    retained.append(restored)

    XCTAssertEqual(restored.tabs.map(\.recordBuilds), [1, 1])

    _ = restored.savedDescription()

    XCTAssertEqual(restored.tabs.map(\.recordBuilds), [1, 1], "the first save built a record")

    restored.start(origin: .user)
    await restored.settleStarts()

    let started = restored.tabs.map(\.recordBuilds)

    XCTAssertTrue(started.allSatisfy { $0 <= 2 }, "a start rebuilt a record more than once")

    _ = restored.savedDescription()
    _ = restored.describe()

    XCTAssertEqual(restored.tabs.map(\.recordBuilds), started, "a save built a record")

    let applet = shell(tabs: 2)
    let closed = await applet.closeTab(at: 1)
    XCTAssertEqual(closed, .closed)

    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    let result = await applet.reopenTab(stamp: stamp, resolving: directories)
    XCTAssertNotEqual(result, .missing)

    XCTAssertEqual(applet.tabs.last?.recordBuilds, 1)

    let builds = recordBuilds(applet)
    _ = applet.savedDescription()

    XCTAssertEqual(recordBuilds(applet), builds, "the first save after a reopen built a record")
  }
}
