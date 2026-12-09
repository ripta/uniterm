import AppletKit
import AppletTestSupport
import XCTest

/// The change value and the store's journal. The journal is the one place a change is built for an
/// applet that keeps a store, so each rule here is a rule every such applet reports by.
@MainActor
final class AppletTabChangeTests: XCTestCase {
  private func entries(_ names: [String]) -> [AppletTabEntry] {
    names.map { AppletTabEntry(id: .make(), title: $0) }
  }

  private func makeStore(_ count: Int = 5) -> AppletTabStore {
    AppletTabStore(entries: entries((0..<count).map { "tab \($0)" }))
  }

  // MARK: The value

  /// Catches a factory that builds a value naming a tab when it was given none. An empty set, an
  /// empty range, and `none` all say nothing changed, so a host given one does no work.
  func testEmptyFactoriesSayNothingChanged() {
    XCTAssertTrue(AppletTabChange.none.isNone)
    XCTAssertTrue(AppletTabChange.changed(Set<AppletTabID>()).isNone)
    XCTAssertTrue(AppletTabChange.removed(Set<AppletTabID>()).isNone)
    XCTAssertTrue(AppletTabChange.inserted(3..<3).isNone)
    XCTAssertFalse(AppletTabChange.selection.isNone)
    XCTAssertTrue(AppletTabChange.selection.namesNoTab)
    XCTAssertFalse(AppletTabChange.all.namesNoTab)
  }

  /// Catches a whole-list value that also names tabs, which a host would read twice.
  func testTheWholeListNamesNothingElse() {
    let id = AppletTabID.make()
    let merged = AppletTabChange.changed(id).merging(.all)

    XCTAssertEqual(merged, .all)
    XCTAssertTrue(merged.changed.isEmpty)
    XCTAssertTrue(merged.removed.isEmpty)
    XCTAssertTrue(merged.inserted.isEmpty)
  }

  /// Catches a merge that keeps a changed tab the same event removed, or drops a part. Removes and
  /// changes combine, and a tab that left is not also read as changed.
  func testMergingCombinesPartsAndDropsAChangeToARemovedTab() {
    let kept = AppletTabID.make()
    let gone = AppletTabID.make()

    let merged = AppletTabChange.changed([kept, gone])
      .merging(.removed(gone))
      .merging(.selection)

    XCTAssertEqual(merged.changed, [kept])
    XCTAssertEqual(merged.removed, [gone])
    XCTAssertTrue(merged.selectionMoved)
  }

  /// Catches a merge that keeps positions a later insert or remove moved. Inserts read by position,
  /// so two of them, or an insert and a later remove, can only be exact as the whole list.
  func testMergingInsertsThatCouldDisagreeAboutPositionsGivesTheWholeList() {
    XCTAssertEqual(AppletTabChange.inserted(1..<2).merging(.inserted(3..<4)), .all)
    XCTAssertEqual(AppletTabChange.inserted(1..<2).merging(.removed(.make())), .all)

    let exact = AppletTabChange.removed(.make()).merging(.inserted(1..<2))

    XCTAssertEqual(exact.inserted, [1..<2])
    XCTAssertFalse(exact.isWholeList)
  }

  // MARK: The journal

  /// Catches writes at construction that a host would hear of later. A store starts with nothing to
  /// report, whatever it was built with.
  func testAFreshStoreHasNothingToReport() {
    XCTAssertTrue(makeStore().takeChange().isNone)
  }

  /// Catches an insert reported at the wrong place, and a bulk insert split into one range per tab.
  /// A bulk insert is one range, and two apart are two. Separate inserts that touch are one range.
  func testInsertsReportTheirPositionsAsRanges() {
    let store = makeStore()
    let list = AppletTabList(following: store)

    store.insert(entries(["a", "b", "c"]), at: 2)

    XCTAssertEqual(store.takeChange().inserted, [2..<5])

    store.insert(entries(["d"]), at: 0)
    store.insert(entries(["e"]), at: 6)

    XCTAssertEqual(store.takeChange().inserted, [0..<1, 6..<7])

    store.insert(entries(["f"]), at: 3)
    store.insert(entries(["g"]), at: 4)

    XCTAssertEqual(store.takeChange().inserted, [3..<5])
    XCTAssertEqual(list.count, 12)
  }

  /// Catches an inserted tab reported again as changed. The publish that follows an insert
  /// updates the entry, and the host reads an inserted tab by position anyway.
  func testATabInsertedAndThenUpdatedIsReportedAsAnInsertOnly() {
    let store = makeStore()
    let entry = entries(["new"])[0]

    store.insert([entry], at: 1)

    XCTAssertTrue(entry.update(title: "renamed", markers: .init()))

    let change = store.takeChange()

    XCTAssertEqual(change.inserted, [1..<2])
    XCTAssertTrue(change.changed.isEmpty)
  }

  /// Catches a tab that opened and closed between two reports. The host never saw it, so it is in
  /// neither set.
  func testATabInsertedAndRemovedBeforeAReportIsInNeitherSet() {
    let store = makeStore()
    let entry = entries(["fleeting"])[0]

    store.insert([entry], at: 2)
    store.remove(at: [2])

    XCTAssertTrue(store.takeChange().isNone)
  }

  /// Catches a remove that names a position or loses an ID. A remove names every ID, and a bulk
  /// remove names them all at once.
  func testRemovesReportEveryIDThatLeft() {
    let store = makeStore(6)
    let ids = store.entries.map(\.id)

    store.remove(at: [1, 3, 4])

    let change = store.takeChange()

    XCTAssertEqual(change.removed, [ids[1], ids[3], ids[4]])
    XCTAssertTrue(change.inserted.isEmpty)
  }

  /// Catches a tab that leaves and returns before a report, which would leave the host holding its
  /// old copy at the old place. The ID is in both sets, so a host drops the old copy and reads the
  /// new one.
  func testATabThatLeavesAndReturnsIsInBothSets() {
    let store = makeStore()
    let entry = store.entries[1]

    store.remove(at: [1])
    store.insert([entry], at: 3)

    let change = store.takeChange()

    XCTAssertEqual(change.removed, [entry.id])
    XCTAssertEqual(change.inserted, [3..<4])
  }

  /// Catches an entry update that goes unreported, and an equal update that is reported anyway.
  func testOnlyAnEntryThatReallyChangedIsReportedAsChanged() {
    let store = makeStore()
    let entry = store.entries[2]

    XCTAssertFalse(entry.update(title: entry.title, markers: entry.markers))
    XCTAssertTrue(store.takeChange().isNone)

    XCTAssertTrue(entry.update(title: "retitled", markers: entry.markers))
    XCTAssertEqual(store.takeChange(), .changed(entry.id))
  }

  /// Catches a change to what lives outside the entry, such as a working directory, that no report
  /// names. An applet marks it. A tab the store does not hold is ignored.
  func testAMarkedTabIsReportedAndAStrangerIsNot() {
    let store = makeStore()

    store.markChanged(store.entries[0].id)
    store.markChanged(.make())

    XCTAssertEqual(store.takeChange(), .changed(store.entries[0].id))
  }

  /// Catches a whole-list mark that survives its report, which would read the pane in full forever.
  func testTheWholeListMarkEndsWithItsReport() {
    let store = makeStore()

    store.markWholeList()
    store.entries[0].update(title: "x", markers: .init())

    XCTAssertEqual(store.takeChange(), .all)
    XCTAssertTrue(store.takeChange().isNone)
  }

  /// Catches a reconcile that reorders held tabs and reports it as nothing. The value has no move
  /// form, so a reorder is the whole list. A reconcile that only adds and removes stays exact.
  func testReconcileReportsAReorderAsTheWholeListAndAnAddAsAnInsert() {
    let store = makeStore(3)
    let ids = store.entries.map(\.id)
    let added = AppletTabID.make()

    store.reconcile(ids: [ids[2], ids[1], ids[0]]) { AppletTabEntry(id: $0, title: "") }

    XCTAssertEqual(store.takeChange(), .all)

    store.reconcile(ids: [ids[2], added, ids[0]]) { AppletTabEntry(id: $0, title: "") }

    let change = store.takeChange()

    XCTAssertEqual(change.removed, [ids[1]])
    XCTAssertEqual(change.inserted, [1..<2])
    XCTAssertFalse(change.isWholeList)
  }

  /// Catches a selection move that is missed or reported when nothing moved. Writing the same
  /// selection is not a move, and a selection that moved and came back is not one either.
  func testTheSelectionIsReportedOnlyWhenItDiffersFromTheLastReport() {
    let store = makeStore()
    let ids = store.entries.map(\.id)

    store.selected = ids[0]
    XCTAssertTrue(store.takeChange().isNone)

    store.selected = ids[3]
    XCTAssertEqual(store.takeChange(), .selection)

    store.selected = ids[1]
    store.selected = ids[3]
    XCTAssertTrue(store.takeChange().isNone)
  }

  /// Catches a journal that outlives a drain. The second drain after any change says nothing.
  func testADrainEmptiesTheJournal() {
    let store = makeStore()

    store.insert(entries(["a"]), at: 0)
    store.entries[2].update(title: "x", markers: .init())
    store.remove(at: [3])

    XCTAssertFalse(store.takeChange().isNone)
    XCTAssertTrue(store.takeChange().isNone)
  }

  // MARK: The replayer over the journal

  /// Catches a report that, applied the way a host applies it, gives a list that differs from the
  /// published one. The same steps run against a replayer that keeps its own copy. After each
  /// report the copy matches, and after a step that sent none the copy still matches.
  func testReplayingEveryKindOfReportKeepsTheCopyEqualToTheList() {
    let store = makeStore(8)
    let list = AppletTabList(following: store)
    let replayer = TabReportReplayer(list)
    let ids = store.entries.map(\.id)

    func step(_ name: String, _ body: () -> Void) {
      body()

      XCTAssertNil(replayer.replay(store.takeChange(), from: list), name)
    }

    step("a retitle") { store.entries[4].update(title: "retitled", markers: .init()) }
    step("details") {
      store.details = { $0 == ids[2] ? ["/somewhere"] : [] }
      store.markChanged(ids[2])
    }
    step("a bulk open") { store.insert(entries(["x", "y", "z"]), at: 3) }
    step("two inserts apart") {
      store.insert(entries(["p"]), at: 0)
      store.insert(entries(["q"]), at: 9)
    }
    step("a close of several") { store.remove(at: [2, 5, 6]) }
    step("a leave and return") {
      let entry = store.entries[1]

      store.remove(at: [1])
      store.insert([entry], at: 4)
    }
    step("a selection") { store.selected = store.entries[3].id }
    step("an open and select") {
      let entry = entries(["selected"])[0]

      store.insert([entry], at: 2)
      store.selected = entry.id
    }
    step("a close of the selected tab") {
      let selected = store.entries.firstIndex { $0.id == store.selected }!

      store.remove(at: [selected])
      store.selected = store.entries[0].id
    }
    step("a reorder") {
      store.reconcile(ids: Array(store.entries.map(\.id).reversed())) {
        AppletTabEntry(id: $0, title: "")
      }
    }
    step("the whole list") {
      store.markWholeList()
      store.entries[0].update(title: "again", markers: .init())
    }

    XCTAssertNil(replayer.mismatch(against: list))
  }

  /// Catches a replayer that always agrees. A change nobody reported leaves the copy stale, and a
  /// report that omits the selection move is caught too.
  func testTheReplayerCatchesAChangeThatWasNotReported() {
    let store = makeStore()
    let list = AppletTabList(following: store)
    let replayer = TabReportReplayer(list)

    store.entries[1].update(title: "silent", markers: .init())

    XCTAssertNotNil(replayer.mismatch(against: list))

    _ = store.takeChange()
    store.selected = store.entries[2].id

    XCTAssertNotNil(replayer.replay(.none, from: list))
  }
}
