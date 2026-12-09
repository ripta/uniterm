import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// The palette's tab index as a plain value: what it holds after each kind of report, and when it
/// says a pane must be read again. No window, no queue, no applet.
@MainActor
final class PaletteTabIndexTests: XCTestCase {
  private let pane = NodeID(rawValue: 1)
  private let other = NodeID(rawValue: 2)
  private let meta = PaletteTabMeta(typeID: "fake", appletName: "Fake", symbolName: "terminal")

  private func tab(_ title: String, _ details: [String] = []) -> AppletTab {
    AppletTab(id: .make(), title: title, details: details)
  }

  private func index(_ tabs: [AppletTab], in pane: NodeID? = nil) -> PaletteTabIndex {
    var index = PaletteTabIndex()

    index.ingest(pane: pane ?? self.pane, meta: meta, tabs: tabs)
    index.setOrder([pane ?? self.pane])

    return index
  }

  private func update(
    removed: Set<AppletTabID> = [], inserted: [(Int, AppletTab)] = [], changed: [AppletTab] = [],
    whole: [AppletTab]? = nil, count: Int
  ) -> PaneTabUpdate {
    PaneTabUpdate(
      removed: removed, inserted: inserted.map { .init(position: $0.0, tab: $0.1) },
      changed: changed, whole: whole, selected: .make(), count: count)
  }

  private func titles(_ index: PaletteTabIndex, in pane: NodeID? = nil) -> [String] {
    let pane = pane ?? self.pane

    return index.tabIDs(in: pane).compactMap { index.entry(pane: pane, tab: $0)?.title }
  }

  /// Catches an ingest that keeps what the pane held before. A swap or a re-read makes the pane hold
  /// exactly the tabs it is given, in their order, with the applet's type on every entry.
  func testIngestReplacesWhatThePaneHeld() {
    var held = index([tab("old a"), tab("old b")])
    let fresh = [tab("new a", ["/tmp"]), tab("new b")]

    held.ingest(
      pane: pane, meta: PaletteTabMeta(typeID: "other", appletName: "Other", symbolName: nil),
      tabs: fresh)

    XCTAssertEqual(titles(held), ["new a", "new b"])
    XCTAssertEqual(held.count(in: pane), 2)

    let entry = held.entry(pane: pane, tab: fresh[0].id)

    XCTAssertEqual(entry?.appletTypeID, "other")
    XCTAssertEqual(entry?.appletName, "Other")
    XCTAssertEqual(entry?.detail, "/tmp")
    XCTAssertNil(held.entry(pane: pane, tab: fresh[1].id)?.detail)
  }

  /// Catches a report applied in the wrong order. Removes go first, then inserts by position, then
  /// changes by ID. A tab that came back is in the removes and the inserts, so it ends up once, at
  /// its new place.
  func testAReportAppliesRemovesThenInsertsThenChanges() {
    let a = tab("a")
    let b = tab("b")
    let c = tab("c")
    var held = index([a, b, c])

    var moved = b
    moved.title = "b moved"

    let opened = tab("opened")
    var retitled = c
    retitled.title = "c retitled"

    var touched: [AppletTabID] = []

    let outcome = held.apply(
      update(
        removed: [b.id, a.id], inserted: [(0, moved), (2, opened)], changed: [retitled], count: 3),
      to: pane, touched: &touched)

    XCTAssertEqual(outcome, .applied)
    XCTAssertEqual(titles(held), ["b moved", "c retitled", "opened"])
    XCTAssertEqual(held.tabIDs(in: pane), [moved.id, c.id, opened.id])
    XCTAssertEqual(Set(touched), [moved.id, opened.id, c.id])
  }

  /// Catches an insert followed at once by its retitle that loses the retitle. The report reads the
  /// inserted tab by position and the changed tab by ID, in that order, so the later text wins.
  func testAnInsertThenItsRetitleKeepsTheNewTitle() {
    var held = index([tab("a")])
    let opened = tab("new")
    var touched: [AppletTabID] = []

    XCTAssertEqual(
      held.apply(update(inserted: [(1, opened)], count: 2), to: pane, touched: &touched), .applied)

    var retitled = opened
    retitled.title = "retitled"

    XCTAssertEqual(
      held.apply(update(changed: [retitled], count: 2), to: pane, touched: &touched), .applied)
    XCTAssertEqual(titles(held), ["a", "retitled"])
  }

  /// Catches a count check that trusts a tally of what was sent. A report whose count disagrees with
  /// the index's own count needs a re-read, even when the report applied cleanly. A remove that
  /// names an ID the pane never published shows as a count the live pane does not have.
  func testACountThatDisagreesNeedsAReread() {
    let a = tab("a")
    let b = tab("b")
    var touched: [AppletTabID] = []
    var missed = index([a, b])

    XCTAssertEqual(
      missed.apply(update(inserted: [(2, tab("missed"))], count: 4), to: pane, touched: &touched),
      .needsReread, "a missed insert leaves the index one short")

    var quiet = index([a, b])

    XCTAssertEqual(
      quiet.apply(update(removed: [AppletTabID.make()], count: 2), to: pane, touched: &touched),
      .applied, "the count matches, so nothing says the remove was wrong")

    var stranger = index([a, b])

    XCTAssertEqual(
      stranger.apply(update(removed: [AppletTabID.make()], count: 1), to: pane, touched: &touched),
      .needsReread, "a remove that names a stranger leaves the index above the live count")
  }

  /// Catches a retitle of a tab the index lacks being dropped. A report naming a tab the index does
  /// not hold needs a re-read.
  func testAChangedTabTheIndexLacksNeedsAReread() {
    var held = index([tab("a")])
    var touched: [AppletTabID] = []

    XCTAssertEqual(
      held.apply(update(changed: [tab("stranger")], count: 1), to: pane, touched: &touched),
      .needsReread)
    XCTAssertEqual(
      held.apply(update(inserted: [(5, tab("far"))], count: 2), to: pane, touched: &touched),
      .needsReread, "an insert past the end cannot be placed")
  }

  /// Catches a report for a pane the index never read, which must not be dropped silently.
  func testAReportForAnUnknownPaneNeedsAReread() {
    var held = index([tab("a")])
    var touched: [AppletTabID] = []

    XCTAssertEqual(
      held.apply(update(changed: [tab("x")], count: 1), to: other, touched: &touched),
      .needsReread)
  }

  /// Catches a whole-list report that merges with what the pane held. The whole form replaces the
  /// pane's tabs, and tabs the list no longer holds are gone.
  func testAWholeListReplacesThePane() {
    let kept = tab("kept")
    var held = index([kept, tab("gone")])
    var touched: [AppletTabID] = []
    let fresh = tab("fresh")

    XCTAssertEqual(
      held.apply(update(whole: [fresh, kept], count: 2), to: pane, touched: &touched), .applied)
    XCTAssertEqual(titles(held), ["fresh", "kept"])
  }

  /// Catches a candidate list that does not follow the tree. The tabs come out pane by pane in the
  /// order the window sent, so a split, a move, or an undo changes which of two tied tabs comes first.
  func testCandidatesFollowThePaneOrder() {
    var held = index([tab("t1")], in: pane)

    held.ingest(pane: other, meta: meta, tabs: [tab("t2")])
    held.setOrder([pane, other])

    XCTAssertEqual(
      held.candidates(recency: [], target: pane, targetSelected: nil).map(\.entry.title),
      ["t1", "t2"])

    held.setOrder([other, pane])

    let flipped = held.candidates(recency: [], target: pane, targetSelected: nil)

    XCTAssertEqual(flipped.map(\.entry.title), ["t2", "t1"])
    XCTAssertEqual(flipped.map(\.order), [0, 1])
  }

  /// Catches a recency rank that counts a tab that is gone. The rank is dense over the tabs the
  /// index still holds, so a live tab keeps its boost when a more recent one closes.
  func testRecencyCountsOnlyLiveTabs() {
    let a = tab("a")
    let b = tab("b")
    let c = tab("c")
    let held = index([a, b, c])
    let keys = [
      PaletteTabKey(pane: pane, tab: b.id), PaletteTabKey(pane: pane, tab: .make()),
      PaletteTabKey(pane: pane, tab: a.id),
    ]

    let ranks = held.candidates(recency: keys, target: pane, targetSelected: c.id)
      .reduce(into: [String: Int]()) { result, candidate in
        if let rank = candidate.recencyRank { result[candidate.entry.title] = rank }
      }

    XCTAssertEqual(ranks, ["b": 0, "a": 1])
  }

  /// Catches a current-tab flag that comes from the index and goes stale. It comes from the target
  /// and its selected tab each time.
  func testTheCurrentFlagMarksOnlyTheTargetsSelectedTab() {
    let a = tab("a")
    let b = tab("b")
    let held = index([a, b])
    let candidates = held.candidates(recency: [], target: pane, targetSelected: b.id)

    XCTAssertEqual(candidates.map(\.entry.isCurrent), [false, true])
    XCTAssertEqual(
      held.candidates(recency: [], target: other, targetSelected: b.id).map(\.entry.isCurrent),
      [false, false])
  }

  /// Catches a neutralizing pass that runs per read. It runs once for each tab that arrives or
  /// changes, and a read of the candidates runs none.
  func testNeutralizingRunsOnceForEachTabThatArrivesOrChanges() {
    var held = index([tab("a"), tab("b")])

    XCTAssertEqual(held.neutralizations, 2)

    _ = held.candidates(recency: [], target: pane, targetSelected: nil)

    XCTAssertEqual(held.neutralizations, 2)

    var touched: [AppletTabID] = []

    _ = held.apply(
      update(changed: [AppletTab(id: held.tabIDs(in: pane)[0], title: "a2")], count: 2), to: pane,
      touched: &touched)

    XCTAssertEqual(held.neutralizations, 3)
  }
}
