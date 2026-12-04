import AppletFixtures
import AppletKit
import XCTest

/// The handle store every applet with work that finishes later shares. These prove the contract
/// without a page: caps, owners, caller kinds, chunks, and when a slot is freed. The browser's own
/// tests prove what a page's result becomes before it reaches the store.
@MainActor
final class ResultStoreTests: XCTestCase {
  private let alice = AppletCaller(grant: "alice")
  private let bob = AppletCaller(grant: "bob")
  private let tab = AppletTabID.make()
  private let otherTab = AppletTabID.make()

  private func store(_ adjust: (inout ResultLimits) -> Void = { _ in }) -> ResultStore {
    var limits = ResultLimits()

    adjust(&limits)

    return ResultStore(limits: limits)
  }

  /// Catches a tab that takes handles without end, and an error that does not say how to free one.
  /// A second kind of work, standing in for PDF, find, and cookie handles, counts toward the same
  /// per-tab bound, since the store does not know what a handle is for.
  func testTheTabCapRefusesTheNextHandleAndTheErrorSaysHowToFreeOne() throws {
    let results = store { $0.handlesPerTab = 3 }

    for _ in 0..<3 { _ = try results.reserve(owner: alice, tab: tab, kind: .script) }

    XCTAssertThrowsError(try results.reserve(owner: alice, tab: tab, kind: .script)) {
      let error = $0 as? AppletCommandError

      XCTAssertEqual(error?.code, .busy)
      XCTAssertTrue(
        error?.message.contains("discard-result") == true, "\(String(describing: error))")
    }

    XCTAssertNoThrow(try results.reserve(owner: alice, tab: otherTab, kind: .script))
  }

  /// Catches a run cap that each store counts alone. A grant keeps part of its bytes in one store
  /// and the rest in another that shares its budget, as a PDF in a browser pane and a capture in the
  /// window's own store do. The total is refused past the cap, and a grant's bytes in a store that
  /// shares nothing do not count against it.
  func testTwoStoresInOneBudgetShareTheRunCap() throws {
    let budget = ResultBudget()
    var limits = ResultLimits()

    limits.bytesPerRun = 100

    let pane = ResultStore(limits: limits, budget: budget)
    let captures = ResultStore(limits: limits, budget: budget)
    let apart = ResultStore(limits: limits)

    let first = try pane.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertEqual(pane.complete(first, with: Data(count: 60)), 60)

    let second = try captures.reserve(owner: alice, tab: otherTab, kind: .script)

    XCTAssertNil(captures.complete(second, with: Data(count: 60)), "60 and 60 pass a cap of 100")
    XCTAssertNotNil(captures.failure(of: second))

    let fits = try captures.reserve(owner: alice, tab: otherTab, kind: .script)

    XCTAssertEqual(captures.complete(fits, with: Data(count: 40)), 40)
    XCTAssertEqual(pane.retainedBytes(of: alice), 100)
    XCTAssertEqual(captures.retainedBytes(of: alice), 100)

    let bobs = try captures.reserve(owner: bob, tab: otherTab, kind: .script)

    XCTAssertEqual(captures.complete(bobs, with: Data(count: 100)), 100, "another grant is its own")

    let alone = try apart.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertEqual(apart.complete(alone, with: Data(count: 100)), 100, "a store apart counts alone")
  }

  /// Catches a per-tab handle cap that each store counts alone. A tab that holds handles in two
  /// stores of one budget is refused at the cap in total, and a discard in either frees a slot.
  func testTwoStoresInOneBudgetShareTheTabHandleCap() throws {
    let budget = ResultBudget()
    var limits = ResultLimits()

    limits.handlesPerTab = 3

    let pane = ResultStore(limits: limits, budget: budget)
    let captures = ResultStore(limits: limits, budget: budget)

    _ = try pane.reserve(owner: alice, tab: tab, kind: .script)
    _ = try pane.reserve(owner: alice, tab: tab, kind: .script)

    let held = try captures.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertThrowsError(try captures.reserve(owner: alice, tab: tab, kind: .script))
    XCTAssertThrowsError(try pane.reserve(owner: alice, tab: tab, kind: .script))
    XCTAssertNoThrow(try captures.reserve(owner: alice, tab: otherTab, kind: .script))

    try captures.discard(held, by: alice)

    XCTAssertNoThrow(try pane.reserve(owner: alice, tab: tab, kind: .script))
  }

  /// Catches a store that stays in a budget it left. A store moved into a shared budget counts there
  /// and no longer in its old one.
  func testAStoreMovedIntoABudgetLeavesItsOld() throws {
    let shared = ResultBudget()
    let mine = ResultStore()
    let other = ResultStore(budget: shared)

    _ = try mine.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertEqual(other.count(on: tab), 0)

    mine.share(shared)

    XCTAssertEqual(other.count(on: tab), 1)
  }

  /// Catches a discard that does not free its slot, so a loop of runs and reads hits the cap.
  func testADiscardFreesTheSlotSoALoopOfAHundredNeverHitsTheCap() throws {
    let results = store { $0.handlesPerTab = 2 }

    for index in 0..<100 {
      let handle = try results.reserve(owner: alice, tab: tab, kind: .script)

      results.complete(handle, with: Data("v\(index)".utf8))

      guard
        case .chunk(let data, _) = try results.read(
          handle, by: alice, kind: .script, offset: 0)
      else { return XCTFail("no chunk") }

      XCTAssertEqual(String(decoding: data, as: UTF8.self), "v\(index)")
      try results.discard(handle, by: alice)
    }

    XCTAssertEqual(results.count, 0)
  }

  /// Catches a read that frees its slot, which would leave a script no chunk to retry.
  func testAReadDoesNotFreeTheSlotSoAChunkCanBeReadAgain() throws {
    let results = store()
    let handle = try results.reserve(owner: alice, tab: tab, kind: .script)

    results.complete(handle, with: Data("abc".utf8))

    for _ in 0..<2 {
      XCTAssertEqual(
        try results.read(handle, by: alice, kind: .script, offset: 0),
        .chunk(Data("abc".utf8), offset: 0))
    }
  }

  /// Catches a pending handle that reads as an empty result, which a script could not tell apart
  /// from a result of nothing.
  func testAnUnfinishedHandleReadsAsPendingAndAFailedOneCarriesItsError() throws {
    let results = store()
    let waiting = try results.reserve(owner: alice, tab: tab, kind: .script)
    let broken = try results.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertEqual(try results.read(waiting, by: alice, kind: .script, offset: 0), .pending)

    results.fail(broken, with: .object(["message": .string("boom")]))

    XCTAssertEqual(
      try results.read(broken, by: alice, kind: .script, offset: 0),
      .failed(.object(["message": .string("boom")])))
  }

  /// Catches a handle that another grant can read or free, and one a script and a driver share.
  func testAHandleBelongsToOneGrantAndOneKindOfCaller() throws {
    let results = store()
    let handle = try results.reserve(owner: alice, tab: tab, kind: .script)

    results.complete(handle, with: Data("x".utf8))

    XCTAssertThrowsError(try results.read(handle, by: bob, kind: .script, offset: 0)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .notFound)
    }

    XCTAssertThrowsError(try results.read(handle, by: alice, kind: .driver, offset: 0)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .refused)
    }

    XCTAssertThrowsError(try results.discard(handle, by: bob))
    XCTAssertTrue(results.holds(handle))
  }

  /// Catches chunks that overrun a reply, drop a byte, or repeat one. A result is read in chunks no
  /// larger than the caller kind's ceiling, and joining them by their length rebuilds it.
  func testChunksAreBoundedByTheCallerKindAndJoinBackToTheResult() throws {
    let results = store {
      $0.scriptChunkBytes = 100
      $0.driverChunkBytes = 250
    }

    let data = Data((0..<1000).map { UInt8($0 % 251) })

    for (kind, ceiling) in [(AppletCallerKind.script, 100), (.driver, 250)] {
      let handle = try results.reserve(owner: alice, tab: tab, kind: kind)

      results.complete(handle, with: data)

      var joined = Data()

      while joined.count < data.count {
        guard
          case .chunk(let chunk, let offset) = try results.read(
            handle, by: alice, kind: kind, offset: joined.count)
        else { return XCTFail("no chunk") }

        XCTAssertEqual(offset, joined.count)
        XCTAssertLessThanOrEqual(chunk.count, ceiling)
        joined.append(chunk)
      }

      XCTAssertEqual(joined, data)

      guard
        case .chunk(let end, _) = try results.read(
          handle, by: alice, kind: kind, offset: data.count)
      else { return XCTFail("no end chunk") }

      XCTAssertTrue(end.isEmpty)

      XCTAssertThrowsError(try results.read(handle, by: alice, kind: kind, offset: data.count + 1))
    }
  }

  /// Catches a result past the per-result cap that is kept, and a run that keeps more than its
  /// share across handles. Each refusal reads back as the handle's own failure with the reason.
  func testAResultOverItsCapAndARunOverItsShareAreRefused() throws {
    let results = store {
      $0.bytesPerResult = 100
      $0.bytesPerRun = 150
    }

    let big = try results.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertNil(results.complete(big, with: Data(count: 101)))

    guard
      case .failed(.object(let fields)) = try results.read(
        big, by: alice, kind: .script, offset: 0)
    else { return XCTFail("the oversized result was kept") }

    XCTAssertNotNil(fields["message"])

    let first = try results.reserve(owner: alice, tab: tab, kind: .script)
    let second = try results.reserve(owner: alice, tab: tab, kind: .script)
    let others = try results.reserve(owner: bob, tab: otherTab, kind: .script)

    XCTAssertEqual(results.complete(first, with: Data(count: 100)), 100)
    XCTAssertNil(results.complete(second, with: Data(count: 100)))
    XCTAssertEqual(results.complete(others, with: Data(count: 100)), 100)
    XCTAssertEqual(results.retainedBytes(of: alice), 100)
  }

  /// Catches a slot that outlives its grant, its tab, or the applet. Run end and revocation free
  /// the grant's slots, a closed tab frees its own, and a result finished after its slot was freed
  /// is dropped.
  func testSlotsAreFreedAtGrantEndTabCloseAndClose() throws {
    let results = store()
    let mine = try results.reserve(owner: alice, tab: tab, kind: .script)
    let yours = try results.reserve(owner: bob, tab: tab, kind: .script)
    let elsewhere = try results.reserve(owner: alice, tab: otherTab, kind: .script)

    results.end(owner: alice)

    XCTAssertFalse(results.holds(mine))
    XCTAssertFalse(results.holds(elsewhere))
    XCTAssertTrue(results.holds(yours))
    XCTAssertNil(results.complete(mine, with: Data("late".utf8)))

    results.end(tab: tab)

    XCTAssertEqual(results.count, 0)

    _ = try results.reserve(owner: alice, tab: tab, kind: .script)
    results.removeAll()

    XCTAssertEqual(results.count, 0)
  }

  /// Catches work in flight that escapes the run budget. A pending slot counts what it reserved,
  /// so four transfers that each hold a copy twice over cannot take 32 MiB together before any
  /// of them finishes. The next one is refused with a clear error, and a finished or failed slot
  /// gives its reservation back.
  func testAReservationCountsTowardTheRunCapWhileTheWorkRuns() throws {
    let results = store { $0.bytesPerRun = 100 }

    let first = try results.reserve(owner: alice, tab: tab, kind: .script, holding: 60)

    XCTAssertEqual(results.retainedBytes(of: alice), 60)

    XCTAssertThrowsError(
      try results.reserve(owner: alice, tab: otherTab, kind: .script, holding: 50)
    ) {
      let error = $0 as? AppletCommandError

      XCTAssertEqual(error?.code, .busy)
      XCTAssertTrue(
        error?.message.contains("Discard results") == true, "\(String(describing: error))")
    }

    XCTAssertNoThrow(try results.reserve(owner: bob, tab: tab, kind: .script, holding: 100))

    results.fail(first, with: .object(["message": .string("gone")]))

    XCTAssertEqual(results.retainedBytes(of: alice), 0, "a failed slot holds nothing")
    XCTAssertNoThrow(try results.reserve(owner: alice, tab: otherTab, kind: .script, holding: 100))
  }

  /// Catches a finished slot that counts its own reservation twice. Work that reserved twice its
  /// result finishes inside the cap, and what it keeps afterwards is the result alone.
  func testAFinishingSlotDoesNotCountItsOwnReservationAgainstItself() throws {
    let results = store { $0.bytesPerRun = 100 }
    let handle = try results.reserve(owner: alice, tab: tab, kind: .script, holding: 100)

    XCTAssertEqual(results.complete(handle, with: Data(count: 50)), 50)
    XCTAssertEqual(results.retainedBytes(of: alice), 50)
  }

  /// Catches a reservation that is never given back. Shrinking it, as when the frontend's copy is
  /// released, frees the budget at once, and it never grows.
  func testShrinkingAReservationFreesTheBudgetAndNeverGrowsIt() throws {
    let results = store { $0.bytesPerRun = 100 }
    let handle = try results.reserve(owner: alice, tab: tab, kind: .script, holding: 80)

    results.shrinkReservation(of: handle, to: 40)

    XCTAssertEqual(results.retainedBytes(of: alice), 40)

    results.shrinkReservation(of: handle, to: 90)

    XCTAssertEqual(results.retainedBytes(of: alice), 40)
  }

  /// Catches a handle with no reservation that behaves differently from before.
  func testAHandleThatReservesNothingCountsNothingUntilItCompletes() throws {
    let results = store { $0.bytesPerRun = 10 }
    let handle = try results.reserve(owner: alice, tab: tab, kind: .script)

    XCTAssertEqual(results.retainedBytes(of: alice), 0)
    XCTAssertNil(results.complete(handle, with: Data(count: 11)))
  }

  /// Catches a read-hold count that is smaller than the bytes a run may keep divided by the chunk
  /// ceiling, which would refuse a driver that sends every read for all its handles at once.
  func testTheHeldReadCountCoversEveryChunkARunMayKeepWithAMargin() {
    let limits = ResultLimits.live

    XCTAssertGreaterThanOrEqual(
      limits.heldReads * limits.driverChunkBytes, limits.bytesPerRun + 16 * limits.driverChunkBytes)
  }
}
