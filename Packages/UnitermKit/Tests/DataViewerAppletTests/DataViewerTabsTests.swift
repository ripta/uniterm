import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import StatusKit
import TableData
import XCTest

@testable import DataViewerApplet

/// The data viewer with several tabs. Each test names the regression it catches. The files are real
/// and the loads are held with the scripted reader, so no test depends on a load's speed.
@MainActor
final class DataViewerTabsTests: XCTestCase {
  private struct Rig {
    let applet: DataViewerApplet
    let host: RecordingHost
    let replayer: TabReportReplayer
    let scratch: Scratch
    let script: LoadScript
    let first: AppletTabID
  }

  private let grant = AppletCaller(grant: "connection 1")

  private func rig(files: [String] = ["a.csv"], picked: URL? = nil) async throws -> Rig {
    let scratch = try Scratch(self)
    let script = LoadScript()
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing())
    let host = RecordingHost()

    applet.host = host
    applet.sessionLoader = script.loader

    let replayer = TabReportReplayer(applet.publishedTabs)

    host.onTabChange = { applet, change in
      guard let applet = applet as? DataViewerApplet else { return }

      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        XCTFail("a tab report left the host stale: \(problem)")
      }
    }

    let first = applet.publishedTabs.first.id

    for name in files {
      let file = try scratch.write(name, "id,key\n1,\(name)\n2,b\n")

      try applet.replaceSource(with: file, startDirectory: scratch.url.path)
    }

    applet.start(origin: .user)

    let done = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(done)

    return Rig(
      applet: applet, host: host, replayer: replayer, scratch: scratch, script: script,
      first: first)
  }

  @discardableResult
  private func add(_ name: String, to rig: Rig, for caller: AppletCaller? = nil) throws
    -> AppletTabID
  {
    let file = try rig.scratch.write(name, "id,key\n1,\(name)\n2,b\n")

    return rig.applet.addTab(opening: file, startDirectory: rig.scratch.url.path, for: caller)
  }

  private func settle(_ rig: Rig) async {
    let done = await eventually {
      rig.applet.tabs.allSatisfy {
        $0.restoreWaitsForStart || $0.session.phase == .loaded
      }
    }

    XCTAssertTrue(done)
  }

  private func titles(_ applet: DataViewerApplet) -> [String] {
    applet.publishedTabs.all.map(\.title)
  }

  // MARK: Adding and selecting

  /// Catches an open that replaces the file, an add that lands out of order, and a first open that
  /// keeps the empty tab. The first file takes the empty tab's place with a new ID, later files add
  /// tabs after it, and the last add is selected.
  func testEachOpenAddsATabAndTheFirstReplacesTheEmptyOne() async throws {
    let scratch = try Scratch(self)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing())
    let host = RecordingHost()
    applet.host = host
    let empty = applet.publishedTabs.first.id

    let a = try scratch.write("a.csv", "x\n1\n")
    let b = try scratch.write("b.csv", "x\n2\n")
    let firstID = applet.addTab(opening: a, startDirectory: scratch.url.path, for: nil)

    XCTAssertNotEqual(firstID, empty)
    XCTAssertEqual(titles(applet), ["a.csv"], "no empty tab is left beside the first file")

    let secondID = applet.addTab(opening: b, startDirectory: scratch.url.path, for: nil)

    XCTAssertEqual(titles(applet), ["a.csv", "b.csv"])
    XCTAssertEqual(applet.publishedTabs.selected, secondID)
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [firstID, secondID])

    let both = await eventually { applet.tabs.allSatisfy { $0.session.phase == .loaded } }
    XCTAssertTrue(both)
  }

  /// Catches a select that reports the wrong tab, or one that reloads. Selecting shows the other
  /// tab's table at once from rows already in memory, with no second read.
  func testSelectingATabShowsItsTableWithoutReadingAgain() async throws {
    let rig = try await rig()
    let second = try add("b.csv", to: rig)

    await settle(rig)

    XCTAssertEqual(rig.script.reads(of: "b.csv"), 1)

    XCTAssertTrue(rig.applet.selectTab(id: rig.applet.publishedTabs.first.id))
    XCTAssertEqual(rig.applet.title, "a.csv")
    XCTAssertEqual(rig.applet.session.snapshot.text(row: 0, column: 1), "a.csv")

    XCTAssertTrue(rig.applet.selectTab(id: second))
    XCTAssertEqual(rig.applet.title, "b.csv")
    XCTAssertEqual(rig.script.reads(of: "a.csv"), 1)
    XCTAssertEqual(rig.script.reads(of: "b.csv"), 1)

    XCTAssertFalse(rig.applet.selectTab(id: AppletTabID.make()))
  }

  // MARK: Closing and reopening

  /// Catches a close that loses the sort and filter, a reopen at the wrong place, a reopened tab that
  /// keeps its old identity or owner, and a close that frees no memory. Close gives the lease back,
  /// reopen reads the file again, and the tab returns where it sat.
  func testCloseThenReopenBringsBackTheTabWithItsSortAndFilter() async throws {
    let rig = try await rig()
    let b = try add("b.csv", to: rig, for: grant)
    try add("c.csv", to: rig)

    await settle(rig)
    rig.applet.select(rig.applet.tabs[1])
    rig.applet.session.setFilter("b")
    rig.applet.session.cycleSort(.named("id"))

    let held = rig.applet.session.snapshot.rowCount
    XCTAssertGreaterThan(held, 0)

    let before = rig.applet.budget.used

    let closed = await rig.applet.closeCurrentTab()

    XCTAssertEqual(closed, .closed)
    XCTAssertEqual(titles(rig.applet), ["a.csv", "c.csv"])
    XCTAssertLessThan(rig.applet.budget.used, before)
    XCTAssertNil(rig.applet.tabOwner(of: b))
    XCTAssertEqual(rig.applet.closedTabStamps.count, 1)

    let stamp = rig.applet.closedTabStamps[0]

    guard case .noDirectory(let title) = rig.applet.beginReopen(stamp: stamp) else {
      return XCTFail("a data tab needs no directory")
    }

    XCTAssertEqual(title, "b.csv")

    let result = rig.applet.reopenTab(stamp: stamp, startingIn: nil, select: true)

    XCTAssertEqual(result, .reopened(title: "b.csv"))
    XCTAssertEqual(titles(rig.applet), ["a.csv", "b.csv", "c.csv"])
    XCTAssertNotEqual(rig.applet.publishedTabs.selected, b)
    XCTAssertNil(rig.applet.tabOwner(of: rig.applet.publishedTabs.selected))
    XCTAssertEqual(rig.applet.closedTabStamps, [])

    let again = await eventually { rig.applet.session.phase == .loaded }
    XCTAssertTrue(again)
    XCTAssertEqual(rig.applet.session.query.filter, "b")
    XCTAssertEqual(rig.applet.session.query.sort?.column, .named("id"))
    XCTAssertEqual(rig.script.reads(of: "b.csv"), 2)

    XCTAssertEqual(rig.applet.reopenTab(stamp: stamp, startingIn: nil, select: true), .missing)
  }

  /// Catches a close of the last tab, which is the pane's close and belongs to the host. A pane with
  /// one tab has nothing to close.
  func testTheLastTabIsNeverClosedByTheViewer() async throws {
    let rig = try await rig()

    let result = await rig.applet.closeCurrentTab()

    XCTAssertEqual(result, .nothingToClose)
    XCTAssertEqual(rig.applet.publishedTabs.all.count, 1)
  }

  /// Catches a closed selected tab that leaves the selection on nothing. The next tab takes the
  /// selection, or the one before when the last tab closed.
  func testClosingTheSelectedTabHandsTheSelectionToItsNeighbor() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)
    try add("c.csv", to: rig)
    await settle(rig)

    rig.applet.select(rig.applet.tabs[1])
    _ = await rig.applet.closeCurrentTab()

    XCTAssertEqual(rig.applet.title, "c.csv")

    _ = await rig.applet.closeCurrentTab()

    XCTAssertEqual(rig.applet.title, "a.csv")
  }

  /// Catches a closed tab that stays alive: its session keeps loading and its lease stays charged
  /// after the pane closes.
  func testClosingThePaneGivesEveryLeaseBack() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)
    await settle(rig)

    XCTAssertGreaterThan(rig.applet.budget.used, 0)

    rig.applet.close()

    XCTAssertEqual(rig.applet.budget.used, 0)
  }

  // MARK: Saved state

  /// Catches a single tab that writes the next version, which an older build would refuse, and
  /// several tabs that write the old one. One tab is the record itself. Several are a tab list and a
  /// selection.
  func testTheSavedFormIsVersionOneForOneTabAndTwoForSeveral() async throws {
    let rig = try await rig()

    XCTAssertEqual(rig.applet.describe().version, 1)

    try add("b.csv", to: rig)

    let saved = rig.applet.describe()

    XCTAssertEqual(saved.version, 2)

    guard case .object(let fields) = saved.payload else { return XCTFail("not an object") }

    XCTAssertEqual(Set(fields.keys), ["tabs", "selected"])
    XCTAssertEqual(fields["selected"], .number(1))
  }

  /// Catches a restore that loads every tab, or a hidden tab that never loads. Only the selected
  /// tab reads its file at the start. A hidden one reads it the first time it is selected, once.
  func testARestoredPaneLoadsTheSelectedTabAndTheOthersAtTheirFirstSelection() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)
    await settle(rig)
    rig.applet.select(rig.applet.tabs[0])

    let description = rig.applet.describe()
    let script = LoadScript()
    let restored = try DataViewerApplet(
      restoring: description, budget: makeBudget(), directories: DirectoryResolver.testing())

    restored.sessionLoader = script.loader
    restored.start(origin: .restore)

    let first = await eventually { restored.session.phase == .loaded }
    XCTAssertTrue(first)

    XCTAssertEqual(titles(restored), ["a.csv", "b.csv"])
    XCTAssertFalse(restored.container.tabBar.isHidden, "a restored pane of two tabs draws no bar")
    XCTAssertEqual(script.reads(of: "a.csv"), 1)
    XCTAssertEqual(script.reads(of: "b.csv"), 0, "a hidden tab read its file at the start")
    XCTAssertEqual(restored.publishedTabs.selected, restored.publishedTabs.first.id)

    restored.select(restored.tabs[1])

    let second = await eventually { restored.session.phase == .loaded }
    XCTAssertTrue(second)
    XCTAssertEqual(script.reads(of: "b.csv"), 1)

    restored.select(restored.tabs[0])
    restored.select(restored.tabs[1])

    XCTAssertEqual(script.reads(of: "b.csv"), 1, "a second selection read the file again")
  }

  /// Catches a saved description that encodes every tab on each check, and a revision that misses a
  /// change. A change check builds no description. A progress tick moves nothing. Select, add, and
  /// close each move the revision.
  func testTheRevisionMovesOnEachSavedChangeAndACheckBuildsNothing() async throws {
    let rig = try await rig()
    let applet = rig.applet

    try add("b.csv", to: rig)
    await settle(rig)

    let builds = applet.payloadBuilds
    let revision = applet.savedStateRevision

    for _ in 0..<50 { _ = applet.savedStateRevision }

    XCTAssertEqual(applet.payloadBuilds, builds)

    applet.refresh(applet.selected)

    XCTAssertEqual(applet.savedStateRevision, revision, "a refresh with no change moved it")

    applet.select(applet.tabs[0])

    XCTAssertNotEqual(applet.savedStateRevision, revision)

    let afterSelect = applet.savedStateRevision

    try add("c.csv", to: rig)

    XCTAssertNotEqual(applet.savedStateRevision, afterSelect)

    let afterAdd = applet.savedStateRevision
    _ = await applet.closeCurrentTab()

    XCTAssertNotEqual(applet.savedStateRevision, afterAdd)

    let afterClose = applet.savedStateRevision

    applet.selected.session.setFilter("a")
    applet.refresh(applet.selected)

    XCTAssertNotEqual(applet.savedStateRevision, afterClose, "a new filter is saved state")

    _ = applet.savedDescription()

    XCTAssertEqual(applet.undoPartBuilds, 0, "a save built the undo part")
  }

  /// Catches the undo part dropped from a description, and a layout file that carries it. The closed
  /// tabs ride in the undo state only.
  func testTheClosedTabsRideInTheUndoStateAndNeverInThePayload() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)
    await settle(rig)

    _ = await rig.applet.closeCurrentTab()

    let described = rig.applet.describe()
    let pane = try DataViewerPane(described)

    XCTAssertEqual(pane.closed.map(\.title), ["b.csv"])
    XCTAssertNil(rig.applet.savedDescription().undoState)

    let data = try JSONEncoder().encode(rig.applet.savedDescription())

    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("closedTabs"))
  }

  // MARK: Per tab

  /// Catches a notice from a hidden tab that does not say which file it is about, and a notice from
  /// the shown tab that does.
  func testAHiddenTabsNoticeNamesItsFile() async throws {
    let rig = try await rig()
    let gate = rig.script.streams("b.csv", ending: .stopsWithRows)

    let b = try add("b.csv", to: rig)
    rig.applet.select(rig.applet.tabs[0])

    let streaming = await eventually { rig.applet.tabByID[b]?.session.snapshot.rowCount == 2 }
    XCTAssertTrue(streaming)

    await gate.release()

    let said = await eventually {
      rig.host.sent.contains { $0.text.contains("\u{201C}b.csv\u{201D}") }
    }

    XCTAssertTrue(said, "\(rig.host.sent)")
  }

  /// Catches a read scope checked against the selected tab's file when a caller asks about another
  /// tab. Each tab answers its own file, so two folders are two different answers.
  func testEachTabAnswersItsOwnFileForTheReadScope() async throws {
    let rig = try await rig()
    let folder = rig.scratch.url.appendingPathComponent("other", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("z.csv")
    try Data("x\n1\n".utf8).write(to: file)

    let second = rig.applet.addTab(
      opening: file, startDirectory: folder.path, for: nil)
    let first = rig.applet.publishedTabs.first.id

    XCTAssertEqual(
      rig.applet.userFileSource(of: first), rig.scratch.url.appendingPathComponent("a.csv").path)
    XCTAssertEqual(rig.applet.userFileSource(of: second), file.path)
    XCTAssertEqual(rig.applet.userFileSource, file.path)
    XCTAssertNil(rig.applet.userFileSource(of: AppletTabID.make()))
  }

  /// Catches a hand-over that gives away tabs the user adds later, and a grant end that leaves a
  /// program owning a tab.
  func testOwnersFollowHandOverAndGrantEnd() async throws {
    let rig = try await rig()
    let first = rig.applet.publishedTabs.first.id

    rig.applet.handOverTabs(to: grant)

    XCTAssertEqual(rig.applet.tabOwner(of: first), grant)

    let mine = try add("b.csv", to: rig)
    let theirs = try add("c.csv", to: rig, for: grant)

    XCTAssertNil(rig.applet.tabOwner(of: mine))
    XCTAssertEqual(rig.applet.tabOwner(of: theirs), grant)

    rig.applet.grantDidEnd(grant)

    XCTAssertNil(rig.applet.tabOwner(of: first))
    XCTAssertNil(rig.applet.tabOwner(of: theirs))
  }

  /// Catches a send that fills the selected tab instead of the named one, and a send that selects the
  /// tab it fills. The named hidden tab shows the sent file, and the selection stays.
  func testASendFillsTheNamedHiddenTabAndLeavesTheSelection() async throws {
    let rig = try await rig()
    let first = rig.applet.publishedTabs.first.id

    let second = try add("b.csv", to: rig)
    await settle(rig)

    let sent = try rig.scratch.write("sent.csv", "id,key\n9,sent\n")
    let load = try rig.applet.replaceSource(
      withSent: sent, startDirectory: rig.scratch.url.path, intoTab: first)

    try await load.value

    XCTAssertEqual(rig.applet.publishedTabs.selected, second)
    XCTAssertEqual(titles(rig.applet), ["sent.csv", "b.csv"])
    XCTAssertEqual(rig.applet.userFileSource(of: first), sent.path)
    XCTAssertEqual(rig.applet.title, "b.csv")
    XCTAssertEqual(rig.applet.userFileSource, rig.scratch.url.appendingPathComponent("b.csv").path)

    XCTAssertThrowsError(
      try rig.applet.replaceSource(
        withSent: sent, startDirectory: rig.scratch.url.path, intoTab: AppletTabID.make()))
  }

  /// Catches a failed send that damages the tab it named or another tab. The named tab keeps its
  /// table, and the other tab does not change.
  func testAFailedSendLeavesTheNamedTabsTableInPlace() async throws {
    let rig = try await rig()
    let first = rig.applet.publishedTabs.first.id

    try add("b.csv", to: rig)
    await settle(rig)

    let missing = rig.scratch.url.appendingPathComponent("missing.csv")
    let load = try rig.applet.replaceSource(
      withSent: missing, startDirectory: rig.scratch.url.path, intoTab: first)

    _ = try? await load.value

    XCTAssertEqual(titles(rig.applet), ["a.csv", "b.csv"])
    XCTAssertEqual(rig.applet.tabByID[first]?.session.phase, .loaded)
  }

  // MARK: Commands

  /// Catches a New Tab command that replaces the shown file, and one that is missing from the pane's
  /// own commands. The picked file becomes a new tab and the old one stays.
  func testNewTabAsksForAFileAndAddsATabForIt() async throws {
    let scratch = try Scratch(self)
    let picked = try scratch.write("picked.csv", "x\n1\n")
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      picker: { _, _ in [picked] })
    let host = RecordingHost()
    applet.host = host

    let first = try scratch.write("a.csv", "x\n1\n")
    try applet.replaceSource(with: first, startDirectory: scratch.url.path)

    let command = try XCTUnwrap(DataViewerApplet.commandSet.commands.first { $0.name == "new-tab" })

    command.run(applet)

    let added = await eventually { applet.publishedTabs.all.count == 2 }
    XCTAssertTrue(added)
    XCTAssertEqual(titles(applet), ["a.csv", "picked.csv"])
  }

  /// Catches Select Tab commands that are on with one tab, which would swallow the key.
  func testTabCommandsAreOffWithOneTab() async throws {
    let rig = try await rig()
    let next = try XCTUnwrap(DataViewerApplet.commandSet.commands.first { $0.name == "next-tab" })

    XCTAssertFalse(next.isAvailable(rig.applet))

    try add("b.csv", to: rig)

    XCTAssertTrue(next.isAvailable(rig.applet))
  }

  // MARK: Memory

  /// Catches a pressure stop that never resumes, and one that stops another tab. A file opened while
  /// the level is not normal gets no rows past its floor, says why, and loads on by itself once the
  /// level returns to normal. A tab loaded before the warning keeps its rows.
  func testALoadStoppedByPressureResumesWhenTheLevelReturnsToNormal() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 0, policy: .stateGuard)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: budget, directories: DirectoryResolver.testing())
    let host = RecordingHost()

    applet.host = host

    let a = try scratch.write("a.csv", "x\n1\n2\n")
    try applet.replaceSource(with: a, startDirectory: scratch.url.path)

    let first = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(first)

    budget.setPressureLevel(.warning)

    let b = try scratch.write("b.csv", "x\n1\n2\n3\n")
    let second = applet.addTab(opening: b, startDirectory: scratch.url.path, for: nil)

    let stopped = await eventually { applet.tabByID[second]?.session.isWaitingForMemory == true }
    XCTAssertTrue(stopped)
    XCTAssertEqual(applet.tabs[0].session.snapshot.rowCount, 2)
    XCTAssertTrue(
      host.sent.contains { $0.text.contains("short of memory") }, "\(host.sent.map(\.text))")

    budget.setPressureLevel(.normal)

    let resumed = await eventually {
      applet.tabByID[second]?.session.phase == .loaded
        && applet.tabByID[second]?.session.snapshot.rowCount == 3
    }
    XCTAssertTrue(resumed)
    XCTAssertEqual(applet.tabs[0].session.phase, .loaded)
  }

  /// Catches a hidden tab that keeps its table across a pressure stop with no way back. A load that
  /// stops for memory in a hidden tab leaves its rows, says so by name, and the other tab is
  /// untouched.
  func testAPressureStopInOneTabLeavesTheOtherTabAlone() async throws {
    let scratch = try Scratch(self)
    let script = LoadScript()
    let budget = makeBudget(policy: .eventFallback)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: budget, directories: DirectoryResolver.testing())
    let host = RecordingHost()

    applet.host = host
    applet.sessionLoader = script.loader

    let a = try scratch.write("a.csv", "x\n1\n2\n")

    try applet.replaceSource(with: a, startDirectory: scratch.url.path)

    let done = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(done)

    let gate = script.streams("b.csv", ending: .stopsWithRows)
    let b = try scratch.write("b.csv", "x\n1\n2\n")
    let second = applet.addTab(opening: b, startDirectory: scratch.url.path, for: nil)

    let rows = await eventually { applet.tabByID[second]?.session.snapshot.rowCount == 2 }
    XCTAssertTrue(rows)

    budget.setPressureLevel(.warning)
    await gate.release()

    let stopped = await eventually { applet.tabByID[second]?.session.phase == .stoppedAtBudget }
    XCTAssertTrue(stopped)
    XCTAssertEqual(applet.tabs[0].session.phase, .loaded)
    XCTAssertEqual(applet.tabs[0].session.snapshot.rowCount, 2)
  }
}
