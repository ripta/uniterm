import XCTest

@testable import TableData

/// The memory budget of the data viewer's tables: a limit for each file, a guard that follows the
/// system's pressure level, and a ceiling over every file together.
final class TableBudgetTests: XCTestCase {
  /// Catches a budget counted across files. Each lease reaches the limit on its own, so a full file
  /// never refuses another. A lease past its limit is refused beyond its floor.
  func testEachLeaseHasItsOwnLimit() {
    let budget = TableBudget(limit: 1_000, floor: 100)
    let first = budget.makeLease()
    let second = budget.makeLease()

    XCTAssertEqual(first.reserve(1_000), .granted)
    XCTAssertEqual(first.reserve(1), .overBudget)
    XCTAssertEqual(second.reserve(1_000), .granted)
    XCTAssertEqual(second.reserve(1), .overBudget)
    XCTAssertEqual(budget.used, 2_000)
  }

  /// Catches a close that does not give memory back, and a released lease that still grants. A
  /// loader that is slow to notice its cancellation must not take bytes back after the release.
  /// Releasing and dropping the lease both free every reserved byte at once.
  func testReleasingALeaseGivesTheBytesBackAndRefusesMore() {
    let budget = TableBudget(limit: 1_000, floor: 0)
    let lease = budget.makeLease()

    XCTAssertEqual(lease.reserve(600), .granted)
    lease.release()
    XCTAssertEqual(budget.used, 0)

    XCTAssertNotEqual(lease.reserve(600), .granted)
    XCTAssertEqual(budget.used, 0)
  }

  /// Catches a dropped lease that keeps its bytes.
  func testDroppingALeaseGivesTheBytesBack() {
    let budget = TableBudget(limit: 1_000, floor: 0)
    var lease: TableBudget.Lease? = budget.makeLease()

    XCTAssertEqual(lease?.reserve(600), .granted)
    lease = nil
    XCTAssertEqual(budget.used, 0)
  }

  /// Catches a floor that does not hold past the limit: the lease gets its floor and nothing past
  /// it.
  func testTheFloorHoldsWhenTheLimitIsSmaller() {
    let budget = TableBudget(limit: 10, floor: 50)
    let lease = budget.makeLease()

    XCTAssertEqual(lease.reserve(50), .granted)
    XCTAssertEqual(lease.reserve(1), .overBudget)
  }

  /// Catches a warning that spares the loads that exist, or one that blocks later leases, under the
  /// fallback rule. Work on loaded rows is not a load, so a warning leaves it alone. A return to
  /// normal changes nothing.
  func testTheFallbackRuleEndsExistingLoadsOnly() {
    let budget = TableBudget(limit: 1_000, floor: 0, policy: .eventFallback)
    let before = budget.makeLease()

    budget.setPressureLevel(.warning)

    XCTAssertEqual(before.reserve(1), .memoryPressure)
    XCTAssertEqual(before.reserveForWork(1), .granted)
    XCTAssertEqual(budget.makeLease().reserve(1), .granted)

    budget.setPressureLevel(.normal)

    XCTAssertEqual(before.reserve(1), .memoryPressure)
  }

  /// Catches a guard that is an event. Under the state guard a lease made during pressure gets no
  /// byte past its floor, and a lease that was made before the warning is refused too. Back at
  /// normal both reserve again.
  func testTheStateGuardRefusesPastTheFloorWhileTheLevelHolds() {
    let budget = TableBudget(limit: 1_000, floor: 100)
    let before = budget.makeLease()

    XCTAssertEqual(before.reserve(60), .granted)

    budget.setPressureLevel(.warning)

    let during = budget.makeLease()

    XCTAssertEqual(during.reserve(100), .granted)
    XCTAssertEqual(during.reserve(1), .memoryPressure)
    XCTAssertEqual(before.reserve(40), .granted)
    XCTAssertEqual(before.reserve(1), .memoryPressure)
    XCTAssertEqual(before.reserveForWork(1), .memoryPressure)

    budget.setPressureLevel(.critical)

    XCTAssertEqual(during.reserve(1), .memoryPressure)

    budget.setPressureLevel(.normal)

    XCTAssertEqual(during.reserve(1), .granted)
    XCTAssertEqual(before.reserveForWork(1), .granted)
  }

  /// Catches a level that is lost when it does not change, and an observer that outlives its
  /// token. Each change of level reaches every observer once, and a repeat of the same level does
  /// not.
  func testObserversHearEachChangeOfLevelUntilTheirTokenIsDropped() {
    let budget = TableBudget(limit: 1_000, floor: 0)
    let heard = LevelLog()
    var token: TableBudget.PressureObservation? = budget.observePressure { heard.add($0) }

    budget.setPressureLevel(.warning)
    budget.setPressureLevel(.warning)
    budget.setPressureLevel(.normal)

    XCTAssertEqual(heard.levels, [.warning, .normal])
    XCTAssertNotNil(token)

    token = nil
    budget.setPressureLevel(.critical)

    XCTAssertEqual(heard.levels, [.warning, .normal])
    XCTAssertEqual(budget.level, .critical)
  }

  /// Catches a ceiling that does not bound every file together, and one that takes a file's floor.
  /// Past the ceiling a lease past its floor is refused with its own reason. A lease within its
  /// floor still reserves.
  func testTheCeilingBoundsEveryLeaseTogetherButNotTheFloor() {
    let budget = TableBudget(limit: 1_000, floor: 50, ceiling: 300)
    let first = budget.makeLease()
    let second = budget.makeLease()

    XCTAssertEqual(first.reserve(200), .granted)
    XCTAssertEqual(second.reserve(100), .granted)
    XCTAssertEqual(second.reserve(1), .overCeiling)

    let third = budget.makeLease()

    XCTAssertEqual(third.reserve(50), .granted)
    XCTAssertEqual(third.reserve(1), .overCeiling)

    first.release()

    XCTAssertEqual(second.reserve(1), .granted)
  }

  /// Catches a sort that cannot see why it was refused. A sort under pressure past the floor gets
  /// the pressure answer, and a sort past the limit gets the budget answer.
  func testWorkReservationsNameTheirRefusal() {
    let budget = TableBudget(limit: 100, floor: 10)
    let lease = budget.makeLease()

    XCTAssertEqual(lease.reserveForWork(101), .overBudget)

    budget.setPressureLevel(.warning)

    XCTAssertEqual(lease.reserveForWork(11), .memoryPressure)
    XCTAssertEqual(lease.reserveForWork(10), .granted)
  }
}

final class LevelLog: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [TableBudget.PressureLevel] = []

  func add(_ level: TableBudget.PressureLevel) {
    lock.withLock { seen.append(level) }
  }

  var levels: [TableBudget.PressureLevel] { lock.withLock { seen } }
}
