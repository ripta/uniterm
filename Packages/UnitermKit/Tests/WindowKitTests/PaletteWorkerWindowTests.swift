import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// The palette's ranking off the main thread, in a window of fake applets. Every test here steps
/// the worker by hand, so the order of sends, ranks, and answers is the test's own and no timer or
/// sleep is involved. These prove which answers land, which are dropped, what waits, and what the
/// main thread reads. Real keyboard events and the spinner's look need the UI tests.
@MainActor
final class PaletteWorkerWindowTests: XCTestCase {
  private var fixture: WindowFixture!
  private var stepped: SteppedPaletteExecutor!
  private var refreshWake: WakeScheduler!
  private var pendingWake: WakeScheduler!
  private var controller: MainWindowController { fixture.controller }
  private var palette: CommandPaletteView { controller.contentController.commandPalette }

  override func setUp() async throws {
    stepped = SteppedPaletteExecutor()
    fixture = try WindowFixture(paletteExecutor: stepped.executor)
    refreshWake = WakeScheduler()
    pendingWake = WakeScheduler()

    let refresh = refreshWake!
    let pending = pendingWake!

    controller.paletteWake = { delay, action in _ = refresh.schedule(delay, action) }
    controller.palettePendingWake = { delay, action in _ = pending.schedule(delay, action) }
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    fixture = nil
    stepped = nil
    refreshWake = nil
    pendingWake = nil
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

  /// Catches a keystroke that ranks on the main thread. Typing sends the query and waits. The rows
  /// on show stay the previous query's until the answer lands.
  func testTypingSendsTheQueryAndTheRowsChangeWhenTheAnswerLands() throws {
    _ = try tabs(["alpha", "beta", "gamma"])
    controller.showCommandPalette()
    stepped.drain()

    let before = palette.entries.map(\.id)

    type("alp")

    XCTAssertTrue(palette.isAwaitingRows)
    XCTAssertEqual(palette.entries.map(\.id), before)
    XCTAssertEqual(stepped.pendingWorkerJobs, 1)

    stepped.runWorker()

    XCTAssertEqual(palette.entries.map(\.id), before, "the answer waits for the main thread")
    XCTAssertEqual(stepped.pendingAnswers, 1)

    stepped.runMain()

    XCTAssertFalse(palette.isAwaitingRows)
    XCTAssertEqual(tabTitles(), ["alpha"])
  }

  /// Catches a burst of keystrokes that ranks each one. The worker skips every query a newer one
  /// has passed, so only the last ranks.
  func testABurstOfKeystrokesRanksOnlyTheLastQuery() throws {
    _ = try tabs(["alpha", "beta", "gamma"])
    controller.showCommandPalette()
    stepped.drain()

    let before = controller.paletteWorker.probes

    for text in ["a", "al", "alp", "alph", "alpha"] { type(text) }

    stepped.drain()

    let after = controller.paletteWorker.probes

    XCTAssertEqual(after.ranks - before.ranks, 1)
    XCTAssertEqual(after.skippedRanks - before.skippedRanks, 4)
    XCTAssertEqual(tabTitles(), ["alpha"])
  }

  /// Catches an older answer that lands after a newer query was sent. It must not replace the rows
  /// the newer text will bring, and it must not release the keys waiting on that text.
  func testAnOlderAnswerIsDroppedOnceANewerQueryIsSent() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()

    let before = palette.entries.map(\.id)

    type("alp")
    stepped.runWorker()
    type("bet")
    stepped.runMain()

    XCTAssertTrue(palette.isAwaitingRows, "the answer for the older text must not count")
    XCTAssertEqual(palette.entries.map(\.id), before, "the older answer replaced the rows")

    stepped.drain()

    XCTAssertEqual(tabTitles(), ["beta"])
    XCTAssertFalse(palette.isAwaitingRows)
  }

  /// Catches work that outlives the palette. Hiding while a ranking is on its way drops the answer
  /// and leaves nothing to rank for a hidden palette.
  func testHidingDropsTheAnswerAndTheListing() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()
    type("alp")
    controller.hideCommandPalette(restoringFocus: true)

    let before = controller.paletteWorker.probes

    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.ranks, before.ranks, "a hidden palette ranks")
    XCTAssertTrue(palette.entries.isEmpty)
    XCTAssertNil(controller.paletteShownGeneration)

    let applet = try applet(controller.focusedPane)
    applet.tabTitles = ["alpha 2", "beta"]
    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.refreshes, before.refreshes)
  }

  /// Catches a Down that acts on the old rows and a Return that runs the wrong tab. Keys that read
  /// the list wait for the answer and then act on the first choice of the new text, in order.
  func testKeysPressedWhileAnAnswerIsPendingReplayInOrderAgainstTheNewRows() throws {
    let first = try tabs(["alpha one", "alpha two", "beta"])
    controller.showCommandPalette()
    stepped.drain()

    type("alpha")
    palette.press(.down)
    palette.press(.enter)

    XCTAssertEqual(palette.queuedKeys, [.down, .enter])
    XCTAssertEqual(first.selectedTabIndex, 0, "nothing ran against the old rows")

    stepped.drain()

    XCTAssertTrue(palette.queuedKeys.isEmpty)
    XCTAssertTrue(palette.isHidden, "Return ran after the rows arrived")
    XCTAssertEqual(first.selectedTabIndex, 1)
  }

  /// Catches a key pressed for one text acting on a list for another. A text change voids the keys
  /// pressed against the old text.
  func testATextChangeClearsTheQueuedKeys() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()

    type("a")
    palette.press(.down)

    XCTAssertEqual(palette.queuedKeys, [.down])

    type("al")

    XCTAssertTrue(palette.queuedKeys.isEmpty)
  }

  /// Catches a queued key that survives a hide and runs in the next show.
  func testHidingClearsTheQueuedKeys() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()

    type("a")
    palette.press(.enter)
    controller.hideCommandPalette(restoringFocus: true)

    XCTAssertTrue(palette.queuedKeys.isEmpty)

    stepped.drain()
    controller.showCommandPalette()
    stepped.drain()

    XCTAssertFalse(palette.isHidden, "no stale Return ran in the new show")
  }

  /// Catches a pending state that shows at once, or never. The wake arms once for a burst, and an
  /// answer that lands first leaves the field as it was.
  func testThePendingStateShowsOnlyWhenTheAnswerIsOverdue() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()
    pendingWake.fire()

    for text in ["a", "al", "alp"] { type(text) }

    XCTAssertFalse(palette.isPending)
    XCTAssertEqual(pendingWake.pending.count, 1, "a burst shares one wake")

    pendingWake.fire()

    XCTAssertFalse(palette.isPending, "the wake armed for the first key, and a newer one waits")
    XCTAssertEqual(pendingWake.pending.count, 1, "it arms again for the newer query")

    pendingWake.fire()

    XCTAssertTrue(palette.isPending)
    XCTAssertFalse(palette.entries.isEmpty, "the old rows stay while pending")

    stepped.drain()

    XCTAssertFalse(palette.isPending)

    type("b")
    stepped.drain()
    pendingWake.fire()

    XCTAssertFalse(palette.isPending, "an answer that landed first needs no spinner")
  }

  /// Catches a lone query that never shows the pending state. One query that waits one full delay
  /// is overdue.
  func testALoneQueryIsOverdueAfterOneWake() throws {
    _ = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()
    pendingWake.fire()

    type("a")
    pendingWake.fire()

    XCTAssertTrue(palette.isPending)
  }

  /// Catches a page that holds the whole ranking. The view holds the first page and the total, a
  /// Down near the end fetches the next page, and the keys wait for it.
  func testThePalettePagesAndAFetchRunsWhenSelectionNearsTheEnd() throws {
    palette.pageSize = 4
    _ = try tabs((0..<12).map { "tab \($0)" })
    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    let total = palette.totalCount

    XCTAssertEqual(palette.entries.count, 4)
    XCTAssertGreaterThanOrEqual(total, 12)

    let start = try XCTUnwrap(palette.selection)

    for _ in 0..<4 { palette.press(.down) }

    XCTAssertTrue(palette.isFetchingRows, "the fourth Down passes the held rows")

    stepped.drain()

    XCTAssertGreaterThan(palette.entries.count, 4)

    let selectable = palette.entries.filter(\.isSelectable).map(\.id)
    let reached = try XCTUnwrap(selectable.firstIndex(of: start)) + 4

    XCTAssertEqual(palette.selection, selectable[reached], "Down moved onto the next row")
    XCTAssertEqual(palette.totalCount, total)
    XCTAssertEqual(controller.paletteWorker.probes.fetches, 1)
  }

  /// Catches Up on the first row that stops there with a page loaded. The wrap goes to the last row
  /// of the whole ranking, which fetches the rest.
  func testUpOnTheFirstRowWrapsToTheLastRowOfTheWholeRanking() throws {
    palette.pageSize = 4
    _ = try tabs((0..<12).map { "tab \($0)" })
    controller.showCommandPalette()
    type("tab")
    stepped.drain()

    let first = palette.selection

    palette.press(.up)
    stepped.drain()

    XCTAssertNotEqual(palette.selection, first)
    XCTAssertEqual(palette.entries.count, palette.totalCount)
    XCTAssertEqual(palette.selection, palette.entries.last(where: \.isSelectable)?.id)
  }

  /// Catches a retitle that re-sorts the list. A background retitle updates the row where it stands.
  func testARetitleUpdatesTheRowInPlaceAndMovesNothing() throws {
    let first = try tabs(["alpha", "alphabet", "beta"])
    controller.showCommandPalette()
    type("alp")
    stepped.drain()

    let order = palette.entries.map(\.id)

    first.tabTitles = ["alpha", "zzz alphabet", "beta"]
    first.tabsChanged(.changed(first.tabID(1)))
    refreshWake.fire()
    stepped.drain()

    XCTAssertEqual(palette.entries.map(\.id), order)
    XCTAssertEqual(tabTitles().contains("zzz alphabet"), true)
  }

  /// Catches a new tab that joins the list while the user reads it. It appears only when the user
  /// types.
  func testANewTabDoesNotAppearUntilTheUserTypes() throws {
    let first = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    type("a")
    stepped.drain()

    let order = palette.entries.map(\.id)

    first.openTab()
    first.tabTitles = ["alpha", "beta", "alpine"]
    refreshWake.fire()
    stepped.drain()

    XCTAssertEqual(palette.entries.map(\.id), order)

    type("al")
    stepped.drain()

    XCTAssertTrue(tabTitles().contains("alpine"))
  }

  /// Catches a closed tab whose row leaves. It stays, and choosing it says it has closed.
  func testAClosedTabsRowStaysAndChoosingItSaysItClosed() throws {
    let first = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()

    let row = try XCTUnwrap(palette.entries.first { $0.title == "beta" })

    let closed = first.tabID(1)

    first.removeTab(at: 1)
    first.tabsChanged(.removed(closed))
    refreshWake.fire()
    stepped.drain()

    XCTAssertNotNil(palette.entries.first { $0.id == row.id })

    palette.onChoose?(row)

    XCTAssertFalse(palette.isHidden)
    XCTAssertEqual(fixture.center.history.last?.text, "\u{201C}beta\u{201D} has closed.")
  }

  /// Catches a report the index cannot apply being lost. The worker asks for a re-read, the window
  /// reads the pane whole, and the index then holds the live tabs.
  func testAReportTheIndexCannotApplyTriggersOneReread() throws {
    let first = try tabs(["alpha", "beta"])
    controller.showCommandPalette()
    stepped.drain()

    first.removeTab(at: 0)
    first.tabsChanged(.changed(first.tabID(0)))
    stepped.drain()

    XCTAssertEqual(controller.paletteWorker.probes.rereads, 1)

    type("")
    stepped.drain()

    XCTAssertEqual(tabTitles().count, 1, "the index holds the live tab and no stale one")
  }

  /// Catches a keystroke or a report that reads every tab on the main thread. Typing reads no
  /// applet's title, and a report reads only the tab it names.
  func testTheMainThreadReadsNoTabsToRankOrToSendAKeystroke() throws {
    let first = try tabs((0..<200).map { "tab \($0)" })
    controller.showCommandPalette()
    stepped.drain()

    first.titleReads = 0

    let before = controller.paletteWorker.probes.neutralizations
    let ranks = controller.paletteWorker.probes.ranks

    for text in ["t", "ta", "tab"] {
      type(text)
      stepped.drain()
    }

    XCTAssertEqual(first.titleReads, 0)
    XCTAssertEqual(controller.paletteWorker.probes.ranks - ranks, 3, "the worker ranked each")
    XCTAssertEqual(controller.paletteWorker.probes.neutralizations, before)
  }
}
