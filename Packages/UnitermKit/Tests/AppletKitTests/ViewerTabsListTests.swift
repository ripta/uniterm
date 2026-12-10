import XCTest

@testable import AppletKit

@MainActor
private final class StubTab: ViewerTab {
  let id = AppletTabID.make()
  let entry: AppletTabEntry

  init(_ title: String) {
    entry = AppletTabEntry(id: id, title: title)
  }
}

private struct StubRecord: Codable, Equatable, Sendable {
  var name: String
}

/// The list, the saved envelope, the kept record, and the closed list that every viewer with tabs
/// shares. Each test names the regression it catches.
@MainActor
final class ViewerTabsListTests: XCTestCase {
  private func list(_ names: [String], selected: Int = 0) -> ViewerTabs<StubTab> {
    ViewerTabs(tabs: names.map(StubTab.init), selected: selected)
  }

  private func titles(_ list: ViewerTabs<StubTab>) -> [String] {
    list.tabs.map(\.entry.title)
  }

  /// Catches a splice that leaves the storage, the store, the ID map, or the selection behind.
  func testASpliceChangesTheStorageTheStoreAndTheSelectionTogether() {
    let tabs = list(["a", "b", "c"])
    let added = StubTab("d")
    let removed = tabs.tabs[1]

    tabs.splice(removing: [1], inserting: [added], at: 2, selecting: added)

    XCTAssertEqual(titles(tabs), ["a", "c", "d"])
    XCTAssertEqual(tabs.store.entries.map(\.title), ["a", "c", "d"])
    XCTAssertNil(tabs.byID[removed.id])
    XCTAssertTrue(tabs.byID[added.id] === added)
    XCTAssertEqual(tabs.selected.id, added.id)
    XCTAssertEqual(tabs.selectedPosition, 2)
  }

  /// Catches a close that selects the tab before the closed one when a later tab stays.
  func testASelectedTabThatLeavesHandsTheSelectionToTheNextTabThatStays() {
    let tabs = list(["a", "b", "c", "d"], selected: 1)
    let leaving: Set = [tabs.tabs[1].id, tabs.tabs[2].id]

    XCTAssertEqual(tabs.successor(leaving: leaving).entry.title, "d")
  }

  /// Catches a close of the last tabs that selects nothing, or one that leaves.
  func testWhenNoLaterTabStaysTheNearestEarlierOneTakesTheSelection() {
    let tabs = list(["a", "b", "c", "d"], selected: 2)
    let leaving: Set = [tabs.tabs[2].id, tabs.tabs[3].id, tabs.tabs[1].id]

    XCTAssertEqual(tabs.successor(leaving: leaving).entry.title, "a")
  }

  /// Catches a close of an unselected tab that moves the selection.
  func testTheSelectionStaysWhenTheSelectedTabStays() {
    let tabs = list(["a", "b", "c"], selected: 2)

    XCTAssertEqual(tabs.successor(leaving: [tabs.tabs[0].id]).entry.title, "c")
  }

  /// Catches a number past the list that selects a tab, and a ninth key that does not mean last.
  func testNumbersCountFromOneAndNineIsTheLastTab() {
    let tabs = list(["a", "b", "c"])

    XCTAssertEqual(tabs.tab(number: 1)?.entry.title, "a")
    XCTAssertEqual(tabs.tab(number: 3)?.entry.title, "c")
    XCTAssertNil(tabs.tab(number: 4))
    XCTAssertEqual(tabs.tab(number: 9)?.entry.title, "c")
  }

  /// Catches a step that stops at an end, and a step in a list of one.
  func testSteppingWrapsAtBothEndsAndNeedsTwoTabs() {
    let tabs = list(["a", "b", "c"], selected: 2)

    XCTAssertEqual(tabs.tab(stepping: 1)?.entry.title, "a")
    XCTAssertEqual(tabs.tab(stepping: -2)?.entry.title, "a")
    XCTAssertNil(list(["only"]).tab(stepping: 1))
  }

  // MARK: The saved envelope

  private func envelope(_ fields: [String: JSONValue]) -> JSONValue { .object(fields) }

  /// Catches an empty list that restores a pane with no tab.
  func testAnEmptyTabListIsRefused() {
    XCTAssertThrowsError(
      try ViewerTabsPayload.decode(
        envelope(["tabs": .array([]), "selected": .number(0)]), viewer: "stub"))
  }

  /// Catches a selection that names no tab, whole or not.
  func testASelectionOutsideTheListIsRefused() {
    for place in [-1.0, 2.0, 0.5] {
      XCTAssertThrowsError(
        try ViewerTabsPayload.decode(
          envelope(["tabs": .array([.object([:]), .object([:])]), "selected": .number(place)]),
          viewer: "stub"),
        "\(place)")
    }
  }

  /// Catches a payload that is not an object or holds no list, and the error that names the wrong
  /// viewer.
  func testAPayloadWithNoTabListNamesTheViewerInItsError() {
    XCTAssertThrowsError(try ViewerTabsPayload.decode(.array([]), viewer: "stub")) { error in
      XCTAssertEqual(
        error as? AppletRestoreError, .corrupt("stub description has no tab list"))
    }
  }

  /// Catches an envelope that drops an entry's tree or the selection on the way through.
  func testAnEnvelopeRoundTripsTheTreesAndTheSelection() throws {
    let trees: [JSONValue] = [.object(["name": .string("a")]), .object(["name": .string("b")])]
    let payload = ViewerTabsPayload.encode(trees: trees, selected: 1)
    let decoded = try ViewerTabsPayload.decode(payload, viewer: "stub")

    XCTAssertEqual(decoded.trees, trees)
    XCTAssertEqual(decoded.selected, 1)
  }

  // MARK: The kept record

  /// Catches a change check that encodes again when nothing changed, and one that keeps a stale
  /// tree after a change.
  func testTheKeptTreeChangesOnlyWhenTheRecordDoes() throws {
    var kept = KeptRecord(StubRecord(name: "a"))
    let first = kept.tree

    XCTAssertFalse(kept.sync(to: StubRecord(name: "a")))
    XCTAssertEqual(kept.tree, first)
    XCTAssertTrue(kept.sync(to: StubRecord(name: "b")))
    XCTAssertEqual(kept.tree, try JSONValue(encoding: StubRecord(name: "b")))
  }

  /// Catches a restored record that is written back from the record instead of the tree it was
  /// read from, which would drop fields this build does not know.
  func testARestoredRecordKeepsTheTreeItWasReadFrom() {
    let tree = JSONValue.object(["name": .string("a"), "future": .number(1)])
    var kept = KeptRecord(record: StubRecord(name: "a"), tree: tree)

    XCTAssertFalse(kept.sync(to: StubRecord(name: "a")))
    XCTAssertEqual(kept.tree, tree)
  }

  // MARK: Closed tabs

  /// Catches a list that grows past the depth, and one that forgets the newest.
  func testTheClosedListKeepsTheNewestUpToTheDepth() {
    var closed = ClosedViewerTabs<StubRecord>()

    for stamp in 0..<UInt64(ClosedViewerTabs<StubRecord>.depth + 3) {
      closed.record(
        ClosedViewerTab(stamp: stamp, index: 0, title: "t", record: StubRecord(name: "\(stamp)")))
    }

    XCTAssertEqual(closed.items.count, ClosedViewerTabs<StubRecord>.depth)
    XCTAssertEqual(closed.stamps.first, UInt64(ClosedViewerTabs<StubRecord>.depth + 2))
    XCTAssertNil(closed.entry(stamp: 0))
  }

  /// Catches a reopen that answers for a tab the list no longer holds.
  func testAReopenNamesItsTitleAndAMissingStampIsMissing() {
    var closed = ClosedViewerTabs<StubRecord>()

    closed.record(ClosedViewerTab(stamp: 7, index: 1, title: "seven", record: StubRecord(name: "")))

    XCTAssertEqual(closed.beginReopen(stamp: 7), .noDirectory(title: "seven"))
    XCTAssertEqual(closed.beginReopen(stamp: 8), .missing)

    closed.remove(stamp: 7)

    XCTAssertEqual(closed.beginReopen(stamp: 7), .missing)
  }

  /// Catches a list restored with more tabs than the depth allows.
  func testARestoredClosedListIsCutToTheDepth() {
    let many = (0..<30).map {
      ClosedViewerTab(stamp: UInt64($0), index: 0, title: "t", record: StubRecord(name: ""))
    }

    XCTAssertEqual(ClosedViewerTabs(many).items.count, ClosedViewerTabs<StubRecord>.depth)
  }

  // MARK: Markers

  /// Catches a tab that shows an authority marker for a grant that does not own it, or one that
  /// loses its chip.
  func testAMarkerNamesTheOwnerAndTheChipNamesTheControllers() {
    let owner = AppletCaller(grant: "one")
    let other = AppletCaller(grant: "two")
    let id = AppletTabID.make()
    let authority = PaneAuthority(
      owners: [owner], controlling: [id: ["chief"]], drivers: ["driver"])

    var expected = AppletMarkerSet()

    expected.insert(AppletMarker(kind: .authority, owners: [owner]))
    expected.insert(AppletMarker(kind: .chip, controllers: ["chief", "driver"]))

    XCTAssertEqual(authority.markers(forTab: id, ownedBy: owner), expected)

    var chipOnly = AppletMarkerSet()

    chipOnly.insert(AppletMarker(kind: .chip, controllers: ["chief", "driver"]))

    XCTAssertEqual(authority.markers(forTab: id, ownedBy: other), chipOnly)
    XCTAssertEqual(authority.markers(forTab: id, ownedBy: nil), chipOnly)
    XCTAssertEqual(PaneAuthority.none.markers(forTab: id, ownedBy: owner), AppletMarkerSet())
  }
}
