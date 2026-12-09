import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import StatusKit
import TableData
import XCTest

@testable import AppletKit
@testable import DataViewerApplet

/// The data viewer's tab behavior that the other test files leave to chance: the order of adds, the
/// reports each operation makes, selection by number, and what each tab keeps. Every test asserts
/// counts, IDs, or states, and holds loads with the scripted reader instead of waiting on speed.
@MainActor
final class DataViewerTabBehaviorTests: XCTestCase {
  private struct Rig {
    let applet: DataViewerApplet
    let host: RecordingHost
    let scratch: Scratch
    let script: LoadScript
  }

  private func rig(
    files: [String] = ["a.csv"], budget: TableBudget? = nil, started: StartOrigin? = .user
  ) async throws -> Rig {
    let scratch = try Scratch(self)
    let script = LoadScript()
    let applet = DataViewerApplet(
      startDirectory: nil, budget: budget ?? makeBudget(), directories: DirectoryResolver.testing())
    let host = RecordingHost()

    applet.host = host
    applet.sessionLoader = script.loader

    for name in files {
      let file = try scratch.write(name, "id,key\n1,\(name)\n2,b\n")

      try applet.replaceSource(with: file, startDirectory: scratch.url.path)
    }

    if let started { applet.start(origin: started) }

    let done = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(done)

    return Rig(applet: applet, host: host, scratch: scratch, script: script)
  }

  @discardableResult
  private func add(_ name: String, to rig: Rig) throws -> AppletTabID {
    let file = try rig.scratch.write(name, "id,key\n1,\(name)\n2,b\n")

    return rig.applet.addTab(opening: file, startDirectory: rig.scratch.url.path, for: nil)
  }

  private func titles(_ applet: DataViewerApplet) -> [String] {
    applet.publishedTabs.all.map(\.title)
  }

  private func loaded(_ applet: DataViewerApplet) async -> Bool {
    await eventually {
      applet.tabs.allSatisfy { $0.restoreWaitsForStart || $0.session.phase == .loaded }
    }
  }

  // MARK: Reads

  /// Catches an open of a file a tab already shows that selects the old tab, or one that reuses its
  /// rows. The second open makes a second tab and reads the file again, so it shows the file as it
  /// is now, and the first tab keeps what it read.
  func testTheSameFileOpenedTwiceGivesTwoTabsAndTwoReads() async throws {
    let rig = try await rig()
    let file = rig.scratch.url.appendingPathComponent("a.csv")

    try Data("id,key\n1,CHANGED\n".utf8).write(to: file)

    let second = rig.applet.addTab(
      opening: file, startDirectory: rig.scratch.url.path, for: nil)

    let done = await loaded(rig.applet)
    XCTAssertTrue(done)
    XCTAssertEqual(titles(rig.applet), ["a.csv", "a.csv"])
    XCTAssertEqual(rig.applet.publishedTabs.selected, second)
    XCTAssertEqual(rig.script.reads(of: "a.csv"), 2)
    XCTAssertEqual(rig.applet.tabs[0].session.snapshot.text(row: 0, column: 1), "a.csv")
    XCTAssertEqual(rig.applet.tabs[1].session.snapshot.text(row: 0, column: 1), "CHANGED")
  }

  // MARK: Ordered adds

  /// Catches an add that lands where its start directory answered. Three adds whose directories
  /// answer in reverse still land in the order of the calls, with IDs in that order.
  func testAddsLandInCallOrderWhenStartDirectoriesAnswerInReverse() async throws {
    let rig = try await rig()
    let names = ["x1.csv", "x2.csv", "x3.csv"]
    let gates = Dictionary(uniqueKeysWithValues: names.map { ($0, LoadGate()) })

    rig.applet.sourceAdds.startDirectory = { url in
      await gates[url.lastPathComponent]?.wait()

      return "/synthetic"
    }

    let before = rig.applet.publishedTabs.all.map(\.id)
    var tasks: [Task<Void, Never>] = []

    for name in names {
      tasks.append(rig.applet.addTab(chosen: try rig.scratch.write(name, "x\n1\n")))
    }

    for name in names.reversed() { await gates[name]?.release() }

    for task in tasks { await task.value }

    XCTAssertEqual(titles(rig.applet), ["a.csv"] + names)
    XCTAssertEqual(Array(rig.applet.publishedTabs.all.map(\.id).prefix(1)), before)
    XCTAssertEqual(rig.applet.publishedTabs.selected, rig.applet.publishedTabs.all.last?.id)
  }

  /// Catches a drop that blocks on its loads or drops a file. Three dropped files with every read
  /// held add three tabs at once, and no decode has run when the adds return.
  func testDroppedFilesAddTabsWhileEveryLoadIsHeld() async throws {
    let rig = try await rig()
    let names = ["d1.csv", "d2.csv", "d3.csv"]
    let gates = names.map { rig.script.holds($0) }
    let files = try names.map { try rig.scratch.write($0, "x\n1\n") }

    let tasks = rig.applet.addTabs(dropped: files)

    for task in tasks { await task.value }

    XCTAssertEqual(rig.applet.tabs.count, 4)
    XCTAssertEqual(titles(rig.applet), ["a.csv"] + names)

    for tab in rig.applet.tabs.dropFirst() {
      XCTAssertNotEqual(tab.session.phase, .loaded, "a read finished before the adds returned")
    }

    for gate in gates { await gate.release() }

    let done = await loaded(rig.applet)
    XCTAssertTrue(done)
  }

  // MARK: Reports

  /// Catches an operation that reports the whole tab list when it changed a few tabs. The host
  /// replays every report against its own copy. Only a change of authority names the whole list.
  func testNoOperationReportsTheWholeListExceptAnAuthorityChange() async throws {
    let rig = try await rig()
    let replayer = TabReportReplayer(rig.applet.publishedTabs)
    var wholeList: [String] = []
    var operation = "start"

    rig.host.onTabChange = { applet, change in
      guard let applet = applet as? DataViewerApplet else { return }

      if change.isWholeList { wholeList.append(operation) }

      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        XCTFail("\(operation) left the host stale: \(problem)")
      }
    }

    let applet = rig.applet

    operation = "add"
    try add("b.csv", to: rig)
    operation = "drop"
    for task in applet.addTabs(dropped: [
      try rig.scratch.write("c.csv", "x\n1\n"), try rig.scratch.write("d.csv", "x\n1\n"),
    ]) { await task.value }

    let done = await loaded(applet)
    XCTAssertTrue(done)

    operation = "select"
    applet.select(applet.tabs[0])
    operation = "retitle"
    let sent = try rig.scratch.write("sent.csv", "id,key\n9,sent\n")
    let load = try applet.replaceSource(
      withSent: sent, startDirectory: rig.scratch.url.path, intoTab: applet.tabs[2].id)
    try await load.value
    operation = "close"
    applet.select(applet.tabs[3])
    _ = await applet.closeCurrentTab()
    operation = "close others"
    _ = await applet.closeTabs(ids: [applet.tabs[1].id, applet.tabs[2].id])
    operation = "reopen"
    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    _ = applet.reopenTab(stamp: stamp, startingIn: nil, select: true)
    operation = "reopen hidden"
    let hidden = try XCTUnwrap(applet.closedTabStamps.first)
    _ = applet.reopenTab(stamp: hidden, startingIn: nil, select: false)

    XCTAssertEqual(wholeList, [], "an operation reported the whole list")

    operation = "authority"
    applet.authorityDidChange(PaneAuthority(owners: [AppletCaller(grant: "connection 1")]))

    XCTAssertEqual(wholeList, ["authority"])
  }

  // MARK: Selection

  /// Catches a step that stops at an end, a number that selects the wrong tab, and 9 that selects
  /// the ninth tab instead of the last. Stepping wraps both ways, a number counts from 1, and 9 is
  /// the last tab.
  func testStepNumberAndLastTabSelectTheRightTab() async throws {
    let rig = try await rig()

    for name in ["b.csv", "c.csv", "d.csv"] { try add(name, to: rig) }

    let applet = rig.applet
    let ids = applet.publishedTabs.all.map(\.id)

    applet.select(applet.tabs[0])
    applet.step(by: -1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[3])
    applet.step(by: 1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[0])
    applet.step(by: 1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[1])

    applet.selectTab(number: 3)
    XCTAssertEqual(applet.publishedTabs.selected, ids[2])
    applet.selectTab(number: 1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[0])
    applet.selectTab(number: 9)
    XCTAssertEqual(applet.publishedTabs.selected, ids[3])
    applet.selectTab(number: 7)
    XCTAssertEqual(
      applet.publishedTabs.selected, ids[3], "a number past the tabs moved the selection")
  }

  // MARK: What a tab keeps

  /// Catches find, filter, and popover state that follows the selection. Each tab keeps its own
  /// query, filter text, find bar, and view. A popover over one tab is closed when the selection
  /// leaves, so it never shows over another tab.
  func testEachTabKeepsItsFindFilterAndFindBarAndNoPopoverFollows() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)

    let done = await loaded(rig.applet)
    XCTAssertTrue(done)

    let applet = rig.applet
    let first = applet.tabs[0]
    let second = applet.tabs[1]

    applet.select(first)
    first.session.setFind("a.csv")
    first.session.setFilter("a")
    applet.showFind()

    let firstView = try XCTUnwrap(first.view)
    XCTAssertTrue(firstView.isFindVisible)

    let popover = ValuePopover(
      ValueRequest(text: "whole", title: "key", rect: .zero, anchor: firstView),
      palette: applet.palette, pasteboard: NSPasteboard(name: .init("uniterm-test-\(UUID())")))
    first.valuePopover = popover

    applet.select(second)

    XCTAssertNil(first.valuePopover, "a popover stayed open over another tab")
    XCTAssertEqual(second.session.findQuery, "")
    XCTAssertEqual(second.session.query.filter, "")
    XCTAssertFalse(try XCTUnwrap(second.view).isFindVisible)

    second.session.setFind("b.csv")

    applet.select(first)

    XCTAssertEqual(first.session.findQuery, "a.csv")
    XCTAssertEqual(first.session.query.filter, "a")
    XCTAssertTrue(try XCTUnwrap(first.view).isFindVisible)
    XCTAssertTrue(first.view === firstView)
    XCTAssertEqual(second.session.findQuery, "b.csv")
  }

  // MARK: The selected flag

  /// Catches a session that competes for the load gate as selected when its tab is hidden. Every
  /// session says whether its tab is the selected one, wherever the tab came from: a new pane, an
  /// add, a select, a reopen with or without a select, and a restore. The gate's order under that
  /// flag is proved in `TableLoadGateTests` and `TablePressureTests`.
  func testOnlyTheSelectedTabsSessionCompetesAsSelected() async throws {
    let rig = try await rig()
    let applet = rig.applet

    func flags() -> [Bool] { applet.tabs.map { $0.primary.isSelected } }

    XCTAssertEqual(flags(), [true])

    try add("b.csv", to: rig)
    XCTAssertEqual(flags(), [false, true])

    applet.select(applet.tabs[0])
    XCTAssertEqual(flags(), [true, false])

    _ = await applet.closeCurrentTab()
    XCTAssertEqual(flags(), [true])

    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    _ = applet.reopenTab(stamp: stamp, startingIn: nil, select: false)
    XCTAssertEqual(flags(), [false, true], "a reopen without a select competed as selected")

    let again = try add("c.csv", to: rig)
    XCTAssertEqual(flags(), [false, false, true])
    XCTAssertEqual(applet.publishedTabs.selected, again)

    let restored = try DataViewerApplet(
      restoring: applet.describe(), budget: makeBudget(), directories: DirectoryResolver.testing())

    XCTAssertEqual(restored.tabs.map { $0.primary.isSelected }, [false, false, true])
  }

  // MARK: Reopen and restore origins

  /// Catches a reopened tab whose warnings are demoted as a restore's are. Reopen Closed Tab is the
  /// user's act, so a stopped load posts like a user's. A restored tab first selected later keeps
  /// the restore origin.
  func testAReopenedTabLoadsAsTheUsersAndARestoredHiddenTabKeepsTheRestoreOrigin() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)
    try add("c.csv", to: rig)

    let done = await loaded(rig.applet)
    XCTAssertTrue(done)

    _ = await rig.applet.closeCurrentTab()
    rig.applet.select(rig.applet.tabs[0])

    let restored = try DataViewerApplet(
      restoring: rig.applet.describe(), budget: makeBudget(),
      directories: DirectoryResolver.testing())
    let script = LoadScript()

    restored.sessionLoader = script.loader
    restored.start(origin: .restore)

    let first = await eventually { restored.session.phase == .loaded }
    XCTAssertTrue(first)

    restored.select(restored.tabs[1])

    let second = await eventually { restored.session.phase == .loaded }
    XCTAssertTrue(second)
    XCTAssertEqual(restored.tabs[1].loadOrigin, .restore)

    let stamp = try XCTUnwrap(restored.closedTabStamps.first)

    _ = restored.reopenTab(stamp: stamp, startingIn: nil, select: true)

    let third = await eventually { restored.session.phase == .loaded }
    XCTAssertTrue(third)
    XCTAssertEqual(restored.selected.loadOrigin, .user, "a reopened tab loaded as a restore")
  }

  // MARK: Saving

  /// Catches a restored tab that was never selected and saves back changed. Its entry keeps its
  /// bookmark bytes, path, and fields exactly as the layout held them, though it never loaded.
  func testARestoredTabThatWasNeverSelectedSavesBackUnchanged() async throws {
    let rig = try await rig()

    try add("b.csv", to: rig)
    rig.applet.select(rig.applet.tabs[0])

    var planted = rig.applet.describe()

    guard case .object(var fields) = planted.payload, case .array(var entries)? = fields["tabs"],
      case .object(var entry) = entries[1]
    else { return XCTFail("the payload has no tab list") }

    entry["bookmark"] = .string(Data([1, 2, 3, 4, 5]).base64EncodedString())
    entries[1] = .object(entry)
    fields["tabs"] = .array(entries)
    planted = AppletDescription(
      type: planted.type, version: planted.version, payload: .object(fields))

    let restored = try DataViewerApplet(
      restoring: planted, budget: makeBudget(), directories: DirectoryResolver.testing())

    restored.sessionLoader = rig.script.loader
    restored.start(origin: .restore)

    let first = await eventually { restored.session.phase == .loaded }
    XCTAssertTrue(first)

    guard case .object(let saved) = restored.savedDescription().payload,
      case .array(let savedEntries)? = saved["tabs"]
    else { return XCTFail("the saved payload has no tab list") }

    XCTAssertEqual(savedEntries[1], .object(entry))
  }

  // MARK: Send

  /// Catches a send that starts the named tab in the selected tab's folder. The named tab's own
  /// folder is the start directory of the record the send fills.
  func testASendStartsTheNamedTabInItsOwnFolder() async throws {
    let rig = try await rig()
    let other = rig.scratch.url.appendingPathComponent("other", isDirectory: true)

    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

    let file = other.appendingPathComponent("z.csv")

    try Data("x\n1\n".utf8).write(to: file)

    let second = rig.applet.addTab(opening: file, startDirectory: other.path, for: nil)
    let first = rig.applet.publishedTabs.first.id
    let sent = try rig.scratch.write("sent.csv", "id,key\n9,sent\n")

    XCTAssertEqual(rig.applet.currentDirectory, other.path)

    let load = try rig.applet.replaceSource(
      withSent: sent, startDirectory: other.path, intoTab: first)

    try await load.value

    XCTAssertEqual(rig.applet.tabByID[first]?.displayed.startDirectory, rig.scratch.url.path)
    XCTAssertEqual(rig.applet.publishedTabs.selected, second)
  }
}
