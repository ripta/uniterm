import AppKit
import AppletKit
import AppletTestSupport
import DefaultsTestSupport
import DirectoryTestSupport
import PaneModel
import Preferences
import Theme
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface
@testable import WindowKit

/// An engine that refuses to start a session in the directories it is given and hands every other
/// to a fake.
@MainActor
final class RefusingTabEngine: TerminalEngine {
  struct Refused: Error {}

  let inner = FakeEngine()
  var refused: Set<String>
  var anySessionRunningSomething = false

  init(refusing refused: Set<String> = []) { self.refused = refused }

  func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession {
    if refused.contains(launch.workingDirectory.path) { throw Refused() }

    return try inner.makeSession(
      launch: launch, clipboardPolicy: clipboardPolicy, area: area)
  }

  func apply(palette: ThemePalette) throws {}
}

/// What the terminal tells its host about its tabs, in a pane of 1,000. Each test asserts the exact
/// change the host hears and that it is not the whole list. A replayer keeps its own copy of the
/// list from the reports alone, and after every report the copy equals the published list.
@MainActor
final class TerminalTabReportTests: XCTestCase {
  private static let large = 1_000

  private var applet: TerminalApplet!
  private var host: RecordingHost!
  private var replayer: TabReportReplayer!
  private var problems: [String] = []
  private var engine = RefusingTabEngine()

  private let directories = DirectoryResolver.testing(home: "/home-x")
  private let testDefaults = TestDefaults(prefix: "uniterm-terminal-report")

  override func tearDown() async throws {
    applet?.close()
    testDefaults.discard()
  }

  private func makeApplet(tabs: Int, engine: RefusingTabEngine? = nil, start: Bool = true) {
    host = RecordingHost()
    host.answer = true

    self.engine = engine ?? RefusingTabEngine()

    applet = TerminalApplet(
      engine: self.engine, start: .resolved(.testing("/tmp")), directories: directories)
    applet.host = host

    if start { applet.start(origin: .user) }

    for _ in 1..<max(tabs, 1) { applet.openResolvedTab(in: "/tmp") }

    replayer = TabReportReplayer(applet.publishedTabs)
    problems = []

    host.onTabChange = { [unowned self] applet, change in
      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        problems.append(problem)
      }
    }
    host.forgetReports()
  }

  private var reports: [AppletTabChange] { host.tabChangeValues }

  private func fire(_ event: TerminalEvent, tab index: Int) throws {
    let session = try XCTUnwrap(applet.tabs[index].session as? FakeSession)

    session.onEvent?(event)
  }

  /// Catches a title change reported as more than its tab. The host hears that tab's ID, with no
  /// insert, no remove, and no selection move.
  func testATitleChangeIsReportedByIDInALargePane() throws {
    makeApplet(tabs: Self.large)

    try fire(.titleChanged("vim notes"), tab: 500)

    XCTAssertEqual(reports, [.changed(applet.tabs[500].id)])
    XCTAssertEqual(applet.publishedTabs.title(of: applet.tabs[500].id), "vim notes")
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a directory change that no report names, which would leave the palette searching a
  /// stale directory. The directory lives outside the entry, so the applet marks it. An equal report
  /// changes nothing and tells the host nothing.
  func testADirectoryChangeIsReportedByIDAndAnEqualOneIsNot() throws {
    makeApplet(tabs: Self.large)

    try fire(.workingDirectoryChanged("/synthetic/elsewhere"), tab: 300)

    XCTAssertEqual(reports, [.changed(applet.tabs[300].id)])
    XCTAssertEqual(
      applet.publishedTabs.details(of: applet.tabs[300].id), ["/synthetic/elsewhere"])

    try fire(.workingDirectoryChanged("/synthetic/elsewhere"), tab: 300)

    XCTAssertEqual(reports.count, 1)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches an open reported as the whole list or at the wrong place. The new tab sits right after
  /// the selected one, so the host hears the insert there and the selection move.
  func testAnOpenIsReportedAsOneInsertAndTheSelectionMove() throws {
    makeApplet(tabs: Self.large)
    applet.selectTab(at: 10)
    host.forgetReports()

    let opened = try XCTUnwrap(applet.openResolvedTab(in: "/synthetic/new"))
    let report = try XCTUnwrap(reports.first)

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(report.inserted, [11..<12])
    XCTAssertEqual(applet.tabs[11].id, opened)
    XCTAssertTrue(report.selectionMoved)
    XCTAssertTrue(report.removed.isEmpty)
    XCTAssertTrue(report.changed.isEmpty)
    XCTAssertFalse(report.isWholeList)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a selection change that names a tab. Only the selection moves.
  func testASelectionChangeIsReportedAsTheSelectionAlone() {
    makeApplet(tabs: Self.large)

    applet.selectTab(at: 700)

    XCTAssertEqual(reports, [.selection])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a close reported by position or as the whole list. The host hears the closed tab's ID.
  /// The selected tab stays, so the selection does not move.
  func testACloseIsReportedByTheClosedTabsID() async throws {
    makeApplet(tabs: Self.large)
    applet.selectTab(at: 10)
    host.forgetReports()

    let closing = applet.tabs[600].id
    let result = await applet.closeTabs(ids: [closing])

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(reports, [.removed(closing)])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a close of the selected tab that leaves the host with a stale selection. The tab goes,
  /// and the selection moves to its neighbor. One report says both.
  func testClosingTheSelectedTabReportsTheRemoveAndTheSelection() async throws {
    makeApplet(tabs: 20)
    applet.selectTab(at: 5)
    host.forgetReports()

    let closing = applet.tabs[5].id

    _ = await applet.closeTabs(ids: [closing])

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.removed, [closing])
    XCTAssertEqual(reports.first?.selectionMoved, true)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a close of several tabs that misses one. The applet closes them one at a time, each with
  /// its own correct report, so the reports together name every closed ID and the copy matches after
  /// each. One report for the set would be cheaper for the array removes and is left to the bug that
  /// owns those walks.
  func testClosingSeveralTabsReportsEveryClosedID() async throws {
    makeApplet(tabs: 100)
    applet.selectTab(at: 0)
    host.forgetReports()

    let closing = [applet.tabs[10].id, applet.tabs[40].id, applet.tabs[90].id]
    let result = await applet.closeTabs(ids: closing)

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(
      reports.reduce(into: Set<AppletTabID>()) { $0.formUnion($1.removed) }, Set(closing))
    XCTAssertTrue(reports.allSatisfy { !$0.isWholeList && $0.inserted.isEmpty })
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a start that drops the tabs whose sessions failed and reports them one by one, or as
  /// the whole list. The drop is one remove of every failed tab's ID, and the selection moves, since
  /// the selected tab was one of them.
  func testTheStartTimeDropOfFailedTabsIsOneRemoveOfTheirIDs() throws {
    let refusing = RefusingTabEngine(refusing: ["/synthetic/bad"])

    makeApplet(tabs: 1, engine: refusing, start: false)

    let bad = [
      try XCTUnwrap(applet.openResolvedTab(in: "/synthetic/bad")),
      try XCTUnwrap(applet.openResolvedTab(in: "/synthetic/bad")),
    ]

    host.forgetReports()
    applet.start(origin: .user)

    XCTAssertEqual(applet.tabs.count, 1)
    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.removed, Set(bad))
    XCTAssertEqual(reports.first?.selectionMoved, true)
    XCTAssertEqual(reports.first?.inserted, [])
    XCTAssertEqual(reports.first?.isWholeList, false)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a start that reports a change when no tab changed. Every tab starts, so the host hears
  /// nothing about tabs.
  func testAStartThatDropsNothingReportsNothingAboutTabs() {
    makeApplet(tabs: 3, start: false)
    host.forgetReports()

    applet.start(origin: .user)

    XCTAssertTrue(reports.isEmpty, "\(reports)")
  }

  /// Catches an authority change that names no tab, or one that misses the chips. It may touch
  /// every tab's marker, so the host hears the whole list, and the controlled tab carries its chip
  /// while the others carry none.
  func testAnAuthorityChangeIsReportedAsTheWholeList() {
    makeApplet(tabs: 5)

    let controlled = applet.tabs[2].id

    applet.authorityDidChange(PaneAuthority(controlling: [controlled: ["a controller"]]))

    XCTAssertEqual(reports, [.all])
    XCTAssertEqual(
      applet.publishedTabs.all.map { !$0.markers.isEmpty },
      applet.tabs.map { $0.id == controlled })
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a reopened tab reported at the wrong place. A tab goes back to its old index.
  func testAReopenedTabIsReportedAtItsOldIndex() async throws {
    makeApplet(tabs: 50)
    applet.selectTab(at: 0)

    _ = await applet.closeTabs(ids: [applet.tabs[30].id])

    host.forgetReports()

    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    let result = applet.reopenTab(
      stamp: stamp, startingIn: .resolved(.testing("/tmp")), select: false)

    guard case .reopened = result else { return XCTFail("\(result)") }

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.inserted, [30..<31])
    XCTAssertEqual(reports.first?.selectionMoved, false)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a lookup by ID that walks the tabs. At 1,000 tabs and at 10, `contains`, a read of the
  /// published list, and `selectTab(id:)` read the same number of entries. The count would grow with
  /// the tab count if any of them scanned. An ID that is not held answers false. A selection that
  /// moves the bar is the bar's own work and is not counted here, so the tab asked for is the one
  /// already selected.
  func testLookupsByIDReadAConstantNumberOfEntries() throws {
    func reads(_ tabs: Int) -> Int {
      makeApplet(tabs: tabs)

      let target = applet.selectedTab!.id
      let stranger = AppletTabID.make()
      let before = applet.tabStore.entryReads

      XCTAssertTrue(applet.publishedTabs.contains(target))
      XCTAssertFalse(applet.publishedTabs.contains(stranger))
      XCTAssertTrue(applet.selectTab(id: target))
      XCTAssertFalse(applet.selectTab(id: stranger))
      XCTAssertNil(applet.tabByID(stranger))
      XCTAssertTrue(applet.tabByID(target) === applet.selectedTab)

      return applet.tabStore.entryReads - before
    }

    let small = reads(10)
    let big = reads(Self.large)

    XCTAssertEqual(big, small)
    XCTAssertLessThanOrEqual(big, 4)
  }

  /// Catches a window that reads more than the tab a terminal report names. In a real window, one
  /// retitle and one directory change read the same number of entries at 1,000 tabs as at 100, and
  /// the values the window hears name that tab with its title and directory. The wake is left
  /// unfired.
  func testTheWindowReadsANamedTerminalTabByIDWithNoScan() throws {
    func reads(_ tabs: Int) throws -> Int {
      host = RecordingHost()
      engine = RefusingTabEngine()
      problems = []

      let built = TerminalApplet(
        engine: engine, start: .resolved(.testing("/tmp")), directories: directories)

      applet = built

      let store = SettingsStore(defaults: testDefaults.defaults)
      let controller = try MainWindowController(
        appearance: AppearanceController(store: store), settings: store, directories: .testing()
      ) { _, _ in built }

      defer { controller.window?.close() }

      controller.window?.contentView?.layoutSubtreeIfNeeded()

      var updates: [PaneTabUpdate] = []
      controller.paneTabUpdateSink = { _, update in updates.append(update) }

      built.start(origin: .user)

      for _ in 1..<tabs { built.openResolvedTab(in: "/tmp") }

      updates = []

      let index = tabs / 2
      let target = built.tabs[index]
      let before = built.tabStore.entryReads

      try fire(.titleChanged("vim notes"), tab: index)
      try fire(.workingDirectoryChanged("/synthetic/notes"), tab: index)

      let used = built.tabStore.entryReads - before

      XCTAssertEqual(updates.count, 2)
      XCTAssertEqual(updates[0].changed.map(\.title), ["vim notes"])
      XCTAssertEqual(updates[1].changed.map(\.details), [["/synthetic/notes"]])
      XCTAssertEqual(updates.flatMap { $0.changed.map(\.id) }, [target.id, target.id])
      XCTAssertTrue(updates.allSatisfy { $0.whole == nil && $0.inserted.isEmpty })

      return used
    }

    let small = try reads(100)
    let big = try reads(Self.large)

    XCTAssertEqual(big, small)
    XCTAssertGreaterThan(small, 0)
  }

  /// Catches a restored program tab whose launch directory is a fallback, when running it changes
  /// the directory and no report names the tab. The saved path is gone, so the shell starts in home.
  /// The reports alone must rebuild the published list, details included.
  func testRunningARestoredProgramReportsADirectoryThatFellBackToHome() async throws {
    let description = try TerminalDescription(
      mode: .program, command: "./deploy.sh", tabs: [.init(workingDirectory: "/synthetic/gone")]
    ).appletDescription()

    host = RecordingHost()
    host.answer = true

    applet = try TerminalApplet(
      engine: engine, restoring: description,
      directories: .testing(home: "/home-x", exists: { $0 != "/synthetic/gone" }))
    applet.host = host
    applet.start(origin: .user)

    replayer = TabReportReplayer(applet.publishedTabs)
    problems = []

    host.onTabChange = { [unowned self] applet, change in
      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        problems.append(problem)
      }
    }
    host.forgetReports()

    let id = applet.tabs[0].id

    XCTAssertEqual(applet.publishedTabs.details(of: id), ["/synthetic/gone"])

    applet.runPendingProgram()
    await applet.settleStarts()

    XCTAssertEqual(applet.publishedTabs.details(of: id), ["/home-x"])
    XCTAssertNil(replayer.mismatch(against: applet.publishedTabs))
    XCTAssertEqual(reports, [.changed(id)])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }
}
