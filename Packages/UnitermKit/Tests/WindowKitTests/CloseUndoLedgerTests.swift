import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

@MainActor
final class CloseUndoLedgerTests: XCTestCase {
  private func closed(
    _ number: Int, restorers: AppletRestorers = AppletRestorers([]),
    scheduler: ClosePreparation.Scheduler? = nil
  ) -> ClosedPane {
    ClosedPane(
      stamp: UInt64(number),
      placement: PanePlacement(
        neighbor: NodeID(rawValue: 100), axis: .row, side: .after, weight: 1),
      description: AppletDescription(type: "fake", version: 1, payload: .string("\(number)")),
      title: "Close \(number)",
      preparation: ClosePreparation.start(
        AppletDescription(type: "fake", version: 1, payload: .string("\(number)")),
        restorers: restorers, scheduler: scheduler))
  }

  /// Restorers whose step waits for the gate, so no entry's box has a result while a test looks.
  private func held(by gate: StepGate) -> AppletRestorers {
    AppletRestorers([
      AppletRestoration(
        typeID: "fake", step: { gate.run($0) }, build: { _ in FakeApplet() })
    ])
  }

  /// Catches a trim that drops the newest close. With a depth of 2, the third push drops the
  /// first, and the newest stays on top.
  func testPushingPastTheDepthDropsTheOldestClose() {
    var ledger = CloseUndoLedger(policy: CloseUndoPolicy(stackDepth: 2))

    ledger.push(closed(1))
    ledger.push(closed(2))
    ledger.push(closed(3))

    XCTAssertEqual(ledger.entries.map(\.title), ["Close 2", "Close 3"])
    XCTAssertEqual(ledger.entries.last?.title, "Close 3")
  }

  /// Catches a removal that takes the newest entry when an older one was named. Removing by stamp
  /// takes only that entry, and an unknown stamp changes nothing.
  func testRemovingByStampTakesOnlyThatEntry() {
    var ledger = CloseUndoLedger(policy: .standard)

    ledger.push(closed(1))
    ledger.push(closed(2))
    ledger.push(closed(3))
    ledger.remove(stamp: 2)

    XCTAssertEqual(ledger.entries.map(\.title), ["Close 1", "Close 3"])

    ledger.remove(stamp: 99)

    XCTAssertEqual(ledger.entries.count, 2)
  }

  /// Catches an entry that leaves the ledger with its box still alive. Removing an entry, trimming
  /// past the depth, and clearing all drop the boxes while their steps still run, since the steps
  /// hold their boxes weakly.
  func testEveryWayAnEntryLeavesTheLedgerFreesItsBox() {
    let gate = StepGate(open: false)
    defer { gate.open() }

    // A worker holds its box strongly while it claims the step. Every box gets its own thread, and
    // the ledger drops a box only once its step waits at the gate, past the claim.
    let scheduler = ClosePreparation.Scheduler(limit: 3) { body in
      Thread { body() }.start()

      return true
    }

    var ledger = CloseUndoLedger(policy: CloseUndoPolicy(stackDepth: 2))

    ledger.push(closed(1, restorers: held(by: gate), scheduler: scheduler))
    ledger.push(closed(2, restorers: held(by: gate), scheduler: scheduler))

    for _ in 1...2 {
      XCTAssertEqual(gate.began.wait(timeout: .now() + 30), .success, "a step never began")
    }

    weak let first = ledger.entries[0].preparation
    weak let second = ledger.entries[1].preparation

    ledger.push(closed(3, restorers: held(by: gate), scheduler: scheduler))

    XCTAssertEqual(gate.began.wait(timeout: .now() + 30), .success, "the third step never began")
    XCTAssertNil(first, "a trimmed entry's box lives on")
    XCTAssertNotNil(second)

    ledger.remove(stamp: 2)

    XCTAssertNil(second, "a removed entry's box lives on")

    weak let third = ledger.entries[0].preparation

    XCTAssertNotNil(third)

    ledger.removeAll()

    XCTAssertNil(third, "a cleared entry's box lives on")
  }

  /// Catches entries compared by value alone. Two entries with equal fields and their own boxes
  /// differ, and a copy of an entry equals it, because the copy shares the box.
  func testEntriesAreEqualOnlyWhenTheyShareTheirBox() {
    let one = closed(1)

    XCTAssertEqual(one, one)
    XCTAssertNotEqual(one, closed(1))
  }

  /// Catches a filled box that outlives its entry. The step has ended and stored its result. The
  /// thread's block has returned too, which the test's own thread reports, so nothing else holds
  /// the box. Removing the entry then frees it.
  func testAFilledBoxIsFreedWhenItsEntryIsDropped() {
    let finished = DispatchSemaphore(value: 0)

    let spawn: ClosePreparation.Spawn = { body in
      Thread {
        body()
        finished.signal()
      }.start()

      return true
    }

    var ledger = CloseUndoLedger(policy: .standard)

    ledger.push(
      closed(1, scheduler: ClosePreparation.Scheduler(limit: 1, spawn: spawn)))

    weak let box = ledger.entries[0].preparation

    XCTAssertEqual(finished.wait(timeout: .now() + 30), .success, "the step never ended")
    XCTAssertNotNil(box)

    ledger.remove(stamp: 1)

    XCTAssertNil(box, "a filled box outlives its entry")
  }
}
