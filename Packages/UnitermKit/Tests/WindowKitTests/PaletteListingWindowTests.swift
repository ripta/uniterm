import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// How the palette's listing holds still and stays current while the worker runs, in a window of
/// fake applets stepped by hand. These prove what the index holds after the window's own events,
/// which keys wait, and which hide paths clear them. The spinner's look and real key events need the
/// UI tests.
@MainActor
final class PaletteListingWindowTests: XCTestCase {
  private var fixture: WindowFixture!
  private var stepped: SteppedPaletteExecutor!
  private var refreshWake: WakeScheduler!
  private var controller: MainWindowController { fixture.controller }
  private var palette: CommandPaletteView { controller.contentController.commandPalette }

  override func setUp() async throws {
    stepped = SteppedPaletteExecutor()
    fixture = try WindowFixture(paletteExecutor: stepped.executor)
    refreshWake = WakeScheduler()

    let refresh = refreshWake!

    controller.paletteWake = { delay, action in _ = refresh.schedule(delay, action) }
    controller.palettePendingWake = { _, _ in }
    stepped.drain()
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    fixture = nil
    stepped = nil
    refreshWake = nil
  }

  private func applet(_ pane: NodeID) throws -> FakeApplet {
    try XCTUnwrap(controller.paneArea.applet(for: pane) as? FakeApplet)
  }

  private func type(_ text: String) {
    palette.field.stringValue = text
    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  }

  private func tabs(_ titles: [String]) throws -> FakeApplet {
    let first = try applet(controller.focusedPane)

    first.tabCount = titles.count
    first.tabTitles = titles
    stepped.drain()

    return first
  }

  private func tabTitles() -> [String] {
    palette.entries.filter { $0.kind == .tab }.map(\.title)
  }

  /// Records the entry each choice names, then runs the window's own choice.
  private final class Chosen {
    var entries: [PaletteEntry] = []
  }

  private func recordChoices() -> Chosen {
    let chosen = Chosen()
    let original = palette.onChoose

    palette.onChoose = { entry in
      chosen.entries.append(entry)
      original?(entry)
    }

    return chosen
  }

  /// The ranking for `query`, computed straight from the applets with a fresh index and the
  /// listing's own function, so it shares nothing with the worker's state.
  private func oracleRanking(for query: String) throws -> [PaletteEntryID] {
    var index = PaletteTabIndex()

    for pane in controller.paneIDs {
      let applet = try applet(pane)

      index.ingest(
        pane: pane,
        meta: PaletteTabMeta(typeID: applet.typeID, appletName: "Fake", symbolName: "terminal"),
        tabs: applet.publishedTabs.all)
    }

    index.setOrder(controller.paneIDs)

    let target = controller.focusedPane
    var candidates = index.candidates(
      recency: controller.tabRecency, target: target,
      targetSelected: try applet(target).publishedTabs.selected)
    let tabCount = candidates.count

    candidates += controller.paletteNonTabCandidates(target: target).map { candidate in
      var placed = candidate

      placed.order += tabCount

      return placed
    }

    return PaletteListing.entries(
      candidates, query: query, filter: nil,
      appletTypes: controller.appletTypes.map(PaletteAppletType.init)
    ).map(\.id)
  }

  // MARK: The index

  /// Catches a window whose first pane is not in the index until the palette shows. The first pane's
  /// tabs are ingested when the window starts. A report that arrives for a pane the index never
  /// ingested ingests it instead of being lost.
  func testTheFirstPaneIsIngestedBeforeTheFirstShowAndAnEarlyReportIsNotLost() throws {
    XCTAssertGreaterThanOrEqual(controller.paletteWorker.probes.ingests, 1)

    let second = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row))
    let applet = try applet(second)

    applet.tabCount = 3
    applet.tabTitles = ["one", "two", "three"]
    stepped.drain()

    controller.paletteIngested[second] = nil
    controller.sendToPaletteWorker(.dropPane(second))
    controller.paletteSentOrder = []
    controller.syncPaletteTree()

    applet.tabTitles = ["one", "two", "three"]
    stepped.drain()
    controller.showCommandPalette()
    type("three")
    stepped.drain()

    XCTAssertEqual(tabTitles(), ["three"])
  }

  /// Catches a replaced applet whose old tabs stay in the list. The pane keeps its ID, so the window
  /// reads the swap from the applet's identity. The launcher's tab leaves and the new applet's tabs
  /// list.
  func testAReplacedAppletDropsTheOldTabsAndListsTheNewOnes() throws {
    let launcherPane = try XCTUnwrap(
      controller.openLauncher(axis: .row, from: controller.focusedPane))
    let launcher = try XCTUnwrap(controller.paneArea.applet(for: launcherPane) as? LauncherApplet)
    let oldTabs = launcher.publishedTabs.all.map {
      PaletteEntryID.tab(pane: launcherPane, tab: $0.id)
    }

    stepped.drain()
    controller.showCommandPalette()
    type("")
    stepped.drain()

    XCTAssertTrue(oldTabs.allSatisfy { id in palette.entries.contains { $0.id == id } })

    controller.hideCommandPalette(restoringFocus: true)
    launcher.launcher.choose(.terminal)
    launcher.launcher.open()
    stepped.drain()

    let replacement = try applet(launcherPane)

    replacement.tabCount = 2
    replacement.tabTitles = ["new one", "new two"]
    stepped.drain()

    controller.showCommandPalette()
    type("")
    stepped.drain()

    let listed = Set(palette.entries.map(\.id))

    XCTAssertTrue(oldTabs.allSatisfy { !listed.contains($0) }, "the old applet's tab is gone")
    XCTAssertTrue(tabTitles().contains("new one"))
    XCTAssertTrue(tabTitles().contains("new two"))
  }

  /// Catches a missed insert that never shows. An applet that opens a tab without a report leaves
  /// the index one short. The next report's count says so, the window reads the pane again, and a
  /// query then lists the tab.
  func testAMissedInsertShowsOnceTheNextReportHealsThePane() throws {
    let first = try tabs(["alpha", "beta"])

    first.openTabWithoutReport()
    first.tabsChanged(.changed(first.tabID(0)))
    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.rereads, 1)

    controller.showCommandPalette()
    type("")
    stepped.drain()

    XCTAssertEqual(tabTitles().count, 3)
  }

  /// Catches a report naming a tab the index lacks being ignored. The pane is read again.
  func testAReportNamingAnUnknownTabReadsThePaneAgain() throws {
    let first = try tabs(["alpha", "beta"])

    first.removeTab(at: 1)

    let stranger = first.openTabWithoutReport()

    first.tabsChanged(.changed(stranger))
    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.rereads, 1)

    controller.showCommandPalette()
    type("")
    stepped.drain()

    XCTAssertTrue(
      palette.entries.contains { $0.id == .tab(pane: controller.focusedPane, tab: stranger) })
  }

  /// Catches several wrong reports for one pane in flight costing a re-read each. The worker skips
  /// the pane's later reports until the re-read arrives, so one wrong report costs one read.
  func testOneWrongReportCostsOneRereadWithMoreReportsInFlight() throws {
    let first = try tabs(["alpha", "beta"])

    first.openTabWithoutReport()
    first.tabsChanged(.changed(first.tabID(0)))
    first.tabsChanged(.changed(first.tabID(1)))
    first.tabsChanged(.changed(first.tabID(0)))

    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.rereads, 1)
  }

  /// Catches an insert and its retitle applied out of order. Both are sent before the worker runs,
  /// and the retitle still wins over the insert's first title.
  func testAnInsertFollowedAtOnceByItsRetitleKeepsTheLaterTitle() throws {
    let first = try tabs(["alpha", "beta"])

    first.openTab()
    first.tabTitles = ["alpha", "beta", "gamma"]

    XCTAssertGreaterThanOrEqual(stepped.pendingWorkerJobs, 2)

    stepped.drain()
    controller.showCommandPalette()
    type("gamma")
    stepped.drain()

    XCTAssertEqual(tabTitles(), ["gamma"])
  }

  /// Catches tied entries that ignore the tree. Panes whose tabs tie rank in tree order, after the
  /// current tab.
  func testTiedEntriesFollowTheTreeOrder() throws {
    let first = controller.focusedPane

    try applet(first).title = "same"

    let second = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row, from: first))

    try applet(second).title = "same"

    let third = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row, from: second))

    try applet(third).title = "same"
    controller.paneArea.focus(first, keyboard: false)
    controller.tabRecency = []
    stepped.drain()
    controller.showCommandPalette()
    type("same")
    stepped.drain()

    let panes = palette.entries.compactMap { entry -> NodeID? in
      if case .tab(let pane, _) = entry.id { return pane }

      return nil
    }

    XCTAssertEqual(panes, controller.paneIDs.filter { panes.contains($0) })
    XCTAssertEqual(panes.count, 3)
  }

  /// Catches a closed tab that keeps its recency boost. A tab removed by a report leaves the list,
  /// so a live tab keeps its place in the ranking.
  func testARemovedTabLeavesTheRecencyList() throws {
    let first = try tabs(["alpha", "beta", "gamma"])

    first.selectTab(at: 2)
    controller.paneArea.focus(controller.focusedPane, keyboard: false)

    let closing = first.tabID(2)
    let key = PaletteTabKey(pane: controller.focusedPane, tab: closing)

    XCTAssertTrue(controller.tabRecency.contains(key))

    first.removeTab(at: 2)
    first.tabsChanged(.removed(closing))

    XCTAssertFalse(controller.tabRecency.contains(key))
  }

  /// Catches a tab found by name but not by its working directory. The directory rides in the
  /// details, which the index keeps neutralized beside the title.
  func testATabIsStillFoundByItsWorkingDirectory() throws {
    let first = try tabs(["shell", "editor"])

    first.tabDetails = [1: ["/Users/nobody/zebra-project"]]
    stepped.drain()
    controller.showCommandPalette()
    type("zebra")
    stepped.drain()

    XCTAssertEqual(tabTitles(), ["editor"])
  }

  /// Catches neutralizing that runs on the main thread. A long title arrives in a report. The main
  /// thread sends it, and the probe for neutralizing does not move until the worker's job runs. The
  /// entry is then cut at the cap.
  func testALongTitleIsCutAtItsCapOnTheWorker() throws {
    let long = String(repeating: "x", count: 100_000)
    let first = try tabs(["short", "other"])

    stepped.drain()

    let before = controller.paletteWorker.probes.neutralizations

    first.tabTitles = ["short", long]

    XCTAssertGreaterThan(stepped.pendingWorkerJobs, 0)
    XCTAssertEqual(
      controller.paletteWorker.probes.neutralizations, before,
      "the main thread neutralized a title")

    stepped.runWorker(stepped.pendingWorkerJobs)

    XCTAssertGreaterThan(controller.paletteWorker.probes.neutralizations, before)

    stepped.runMain(stepped.pendingAnswers)
    controller.showCommandPalette()
    type("xxx")
    stepped.drain()

    XCTAssertEqual(tabTitles().first?.unicodeScalars.count, PaletteText.maximumLength)
  }

  // MARK: Updates in place

  /// Catches a re-rank that moves the highlight. The highlighted entry sits below the rows the view
  /// holds, a background update lands, and the highlight stays on its entry.
  func testTheHighlightStaysAcrossAnUpdateEvenBelowTheHeldRows() throws {
    palette.pageSize = 3

    let first = try tabs((0..<10).map { "tab \($0)" })

    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    for _ in 0..<6 { palette.press(.down) }

    stepped.drain()

    let chosen = try XCTUnwrap(palette.selection)

    first.tabTitles = (0..<10).map { "tab \($0) edited" }
    first.tabsChanged(.changed(Set((0..<10).map(first.tabID))))
    refreshWake.fire()
    stepped.drain()

    XCTAssertEqual(palette.selection, chosen)
    XCTAssertFalse(tabTitles().isEmpty)
    XCTAssertTrue(tabTitles().allSatisfy { $0.hasSuffix("edited") }, "the update landed")
  }

  /// Catches an arrow press that an update in flight undoes. Down pressed between the update's send
  /// and its reply keeps the arrowed entry, and Return opens that tab and no other.
  func testAnArrowPressedWhileAnUpdateIsInFlightKeepsItsEntry() throws {
    let first = try tabs(["tab a", "tab b", "tab c"])

    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    let chosen = recordChoices()
    let start = try XCTUnwrap(palette.selection)

    first.tabTitles = ["tab a", "tab b edited", "tab c"]
    first.tabsChanged(.changed(first.tabID(1)))
    refreshWake.fire()
    palette.press(.down)

    let arrowed = try XCTUnwrap(palette.selection)

    XCTAssertNotEqual(arrowed, start)

    stepped.drain()

    XCTAssertEqual(palette.selection, arrowed)

    palette.press(.enter)

    XCTAssertEqual(chosen.entries.map(\.id), [arrowed])
    XCTAssertEqual(arrowed, .tab(pane: controller.focusedPane, tab: first.tabID(1)))
    XCTAssertEqual(first.selectedTabIndex, 1)
  }

  /// Catches fetched pages that do not join into the full ranking. Two real fetches run, an update
  /// in place lands between them, and the rows end in exactly the order a ranking computed straight
  /// from the applets gives, commands interleaved.
  func testFetchedPagesJoinIntoTheFullRankingWithAnUpdateBetween() throws {
    palette.pageSize = 4

    let first = try tabs((0..<12).map { "tab \($0)" })

    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    let expected = try oracleRanking(for: "tab")
    let before = controller.paletteWorker.probes.fetches

    XCTAssertGreaterThan(expected.count, palette.pageSize * 2, "the list needs three pages")
    XCTAssertEqual(palette.entries.count, palette.pageSize)

    for _ in 0..<palette.pageSize { palette.press(.down) }

    XCTAssertTrue(palette.isFetchingRows)
    stepped.runWorker(stepped.pendingWorkerJobs)

    first.tabTitles = (0..<12).map { "tab \($0) x" }
    refreshWake.fire()
    stepped.drain()

    for _ in 0..<(palette.pageSize * 2) { palette.press(.down) }

    stepped.drain()

    var guardrail = 0

    while palette.entries.count < palette.totalCount, guardrail < 40 {
      palette.press(.down)
      stepped.drain()
      guardrail += 1
    }

    XCTAssertGreaterThanOrEqual(controller.paletteWorker.probes.fetches - before, 2)
    XCTAssertEqual(palette.entries.map(\.id), expected)
    XCTAssertTrue(tabTitles().allSatisfy { $0.hasSuffix(" x") }, "the update landed in place")
  }

  /// Catches Return after a Down that waits on a fetch acting on another row. An update lands
  /// first, and Return still opens the row Down reached, which is the third selectable row after
  /// the first choice in the full ranking.
  func testReturnWhileAFetchIsPendingOpensTheRowDownReached() throws {
    palette.pageSize = 3

    let first = try tabs((0..<9).map { "tab \($0)" })

    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    let ranking = try oracleRanking(for: "tab")
    let chosen = recordChoices()
    let start = try XCTUnwrap(palette.selection)

    for _ in 0..<3 { palette.press(.down) }

    XCTAssertTrue(palette.isFetchingRows, "the third Down waits on a fetch")

    first.tabTitles = (0..<9).map { "tab \($0)!" }
    first.tabsChanged(.changed(first.tabID(0)))
    refreshWake.fire()
    palette.press(.enter)

    stepped.drain()

    let selectable = ranking.filter { id in
      guard let entry = palette.entries.first(where: { $0.id == id }) else { return true }

      return entry.isSelectable
    }
    let expected = selectable[try XCTUnwrap(selectable.firstIndex(of: start)) + 3]

    XCTAssertEqual(chosen.entries.map(\.id), [expected])
  }

  /// Catches a hidden palette that ranks while a background page retitles in a loop.
  func testAHiddenPaletteRanksNothingWhileATabRetitlesInALoop() throws {
    let first = try tabs(["alpha", "beta"])

    controller.showCommandPalette()
    type("a")
    stepped.drain()
    controller.hideCommandPalette(restoringFocus: true)
    stepped.drain()

    let before = controller.paletteWorker.probes

    for count in 0..<50 {
      first.tabTitles = ["alpha \(count)", "beta"]
      first.tabsChanged(.changed(first.tabID(0)))
      refreshWake.fire()
      stepped.drain()
    }

    let after = controller.paletteWorker.probes

    XCTAssertEqual(after.ranks, before.ranks)
    XCTAssertEqual(after.refreshes, before.refreshes)
  }

  /// Catches a pane that closes under the palette leaving a command's availability stale. Next Tab
  /// from a pane of another type runs in the nearest pane that has tabs to step through. Closing
  /// that pane dims the row with no keystroke, and the row stays where it was.
  func testAPaneClosingUnderThePaletteUpdatesWhichCommandsCanRun() throws {
    fixture.cleanUp()

    let registry = CommandRegistry.testing()

    registry.register(FakeApplet.otherCommandSet)
    stepped = SteppedPaletteExecutor()
    fixture = try WindowFixture(
      commands: registry, appletTypes: [WindowFixture.fakeType, FakeApplet.otherType],
      paletteExecutor: stepped.executor)

    let first = controller.focusedPane
    let second = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row, from: first))

    try applet(first).typeID = "other"

    let stepping = try applet(second)

    stepping.tabCount = 2
    stepped.drain()
    controller.paneArea.focus(first, keyboard: false)
    controller.showCommandPalette()
    type("next tab")
    stepped.drain()

    let before = palette.entries.map(\.id)

    XCTAssertEqual(palette.entries.first { $0.id == .command(.fakeNextTab) }?.isSelectable, true)

    controller.closePane(second, appletEnded: true)
    stepped.drain()

    XCTAssertFalse(controller.paneIDs.contains(second))
    XCTAssertEqual(palette.entries.first { $0.id == .command(.fakeNextTab) }?.isSelectable, false)
    XCTAssertEqual(palette.entries.map(\.id), before)
  }

  /// Catches a tab change in the target pane that leaves Next Tab enabled. When the pane drops to one
  /// tab, the row's availability updates with no keystroke.
  func testADropToOneTabDisablesNextTabWithNoKeystroke() throws {
    let first = try tabs(["alpha", "beta"])

    controller.showCommandPalette()
    type("next tab")
    stepped.drain()

    let before = palette.entries.first { $0.id == .command(.fakeNextTab) }

    XCTAssertEqual(before?.isSelectable, true)

    let closing = first.tabID(1)

    first.removeTab(at: 1)
    first.tabsChanged(.removed(closing))
    refreshWake.fire()
    stepped.drain()

    XCTAssertEqual(palette.entries.first { $0.id == .command(.fakeNextTab) }?.isSelectable, false)
  }

  // MARK: Keys

  /// Catches a text change that drops a Return pressed after it. Arrows pressed against the old text
  /// are void, and a Return pressed for the new text still runs.
  func testATextChangeDiscardsArrowsButAKeptReturnStillRuns() throws {
    let first = try tabs(["alpha one", "alpha two", "beta"])

    controller.showCommandPalette()
    stepped.drain()
    type("a")
    palette.press(.down)
    palette.press(.down)
    type("alpha")
    palette.press(.enter)

    XCTAssertEqual(palette.queuedKeys, [.enter])

    let chosen = recordChoices()

    stepped.drain()

    XCTAssertEqual(chosen.entries.count, 1)
    XCTAssertEqual(
      chosen.entries.first?.id, .tab(pane: controller.focusedPane, tab: first.tabID(0)))
    XCTAssertTrue(palette.isHidden)
  }

  /// Catches a hide path that leaves a queued key behind. Escape, a click outside, the hotkey, and a
  /// change of placement each clear the queue. Closing the window has its own test.
  func testEveryWayOfHidingThePaletteClearsTheQueuedKeys() throws {
    _ = try tabs(["alpha", "beta"])

    func queueAKey() {
      controller.showCommandPalette()
      stepped.drain()
      type("a")
      palette.press(.enter)

      XCTAssertEqual(palette.queuedKeys, [.enter])
    }

    queueAKey()
    _ = palette.control(
      palette.field, textView: NSTextView(),
      doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertTrue(palette.queuedKeys.isEmpty, "Escape")
    stepped.drain()

    queueAKey()

    let outside = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: NSPoint(x: 2, y: 2), modifierFlags: [], timestamp: 0,
        windowNumber: controller.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1))

    XCTAssertTrue(controller.paletteWillHandleMouseDown(outside))
    XCTAssertTrue(palette.queuedKeys.isEmpty, "a click outside")
    stepped.drain()

    queueAKey()
    controller.dispatch(.showCommandPalette)
    XCTAssertTrue(palette.queuedKeys.isEmpty, "the hotkey")
    stepped.drain()

    queueAKey()
    controller.paletteSettingsDidChange(to: PalettePlacement.Value(mode: .docked, edge: .top))
    XCTAssertTrue(palette.queuedKeys.isEmpty, "a change of placement")
    stepped.drain()
  }

  /// Catches a queued key that survives closing the window.
  func testClosingTheWindowClearsTheQueuedKeysAndDropsLateAnswers() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()
    type("a")
    palette.press(.enter)

    controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))

    XCTAssertTrue(palette.queuedKeys.isEmpty)

    stepped.drain()

    XCTAssertTrue(palette.queuedKeys.isEmpty)
  }

  // MARK: Go-to links

  /// Catches a go-to walk that reruns on a keystroke or a retitle. The links are found once at show.
  /// A retitle of the selected tab leaves its markers alone and finds none. A report that brings
  /// other markers on the selected tab finds them again at the next wake.
  func testTheGoToLinksAreFoundAtShowAndAgainOnlyWhenTheTargetsMarkersChange() throws {
    let first = try tabs(["alpha", "beta"])
    let selected = first.tabID(0)

    controller.showCommandPalette()
    stepped.drain()

    XCTAssertEqual(controller.paletteGoToBuilds, 1)

    for text in ["a", "al", "alp"] {
      type(text)
      stepped.drain()
    }

    XCTAssertEqual(controller.paletteGoToBuilds, 1, "typing found links")

    for count in 0..<5 {
      first.retitleWithoutReport(at: 0, to: "alpha \(count)")
      first.tabsChanged(.changed(selected))
      refreshWake.fire()
      stepped.drain()
    }

    XCTAssertEqual(controller.paletteGoToBuilds, 1, "a retitle found links")

    first.tabMarkers[selected] = [AppletMarker(kind: .chip, controllers: ["someone"])]
    first.tabsChanged(.changed(selected))
    refreshWake.fire()
    stepped.drain()

    XCTAssertEqual(controller.paletteGoToBuilds, 2, "a marker change finds the links again")
  }

  /// Catches the near-end fetch landing at a moment no test picked. Building a table row queues the
  /// check, and no page is fetched until the test runs it.
  func testTheNearEndFetchWaitsForTheTestToRunIt() throws {
    palette.pageSize = 4
    _ = try tabs((0..<12).map { "tab \($0)" })
    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    let before = controller.paletteWorker.probes.fetches

    palette.layoutSubtreeIfNeeded()
    fixture.layout()
    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.fetches, before)

    fixture.runDeferredFetches()
    stepped.drain()

    XCTAssertGreaterThanOrEqual(controller.paletteWorker.probes.fetches, before)
  }
}
