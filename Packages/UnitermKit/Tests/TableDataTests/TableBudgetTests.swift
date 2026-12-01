import XCTest

@testable import TableData

/// The one budget that every data viewer pane shares.
final class TableBudgetTests: XCTestCase {
  /// Catches a budget counted per pane. Two leases draw on one limit, and a lease that is over
  /// the limit is refused beyond its floor.
  func testLeasesShareOneLimit() {
    let budget = TableBudget(limit: 1_000, floor: 100)
    let first = budget.makeLease()
    let second = budget.makeLease()

    XCTAssertEqual(first.reserve(900), .granted)
    XCTAssertEqual(second.reserve(100), .granted)
    XCTAssertEqual(second.reserve(1), .overBudget)
    XCTAssertEqual(budget.used, 1_000)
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

  /// Catches a floor that does not hold when the budget is spent: the lease gets its floor and
  /// nothing past it.
  func testTheFloorHoldsWhenTheBudgetIsSpent() {
    let budget = TableBudget(limit: 100, floor: 50)
    let hog = budget.makeLease()
    XCTAssertEqual(hog.reserve(100), .granted)

    let late = budget.makeLease()
    XCTAssertEqual(late.reserve(50), .granted)
    XCTAssertEqual(late.reserve(1), .overBudget)
  }

  /// Catches a warning that spares the loads that exist, or one that blocks later leases. Work on
  /// loaded rows is not a load, so a warning leaves it alone.
  func testAMemoryWarningEndsExistingLoadsOnly() {
    let budget = TableBudget(limit: 1_000, floor: 0)
    let before = budget.makeLease()

    budget.memoryPressureWarning()

    XCTAssertEqual(before.reserve(1), .memoryPressure)
    XCTAssertEqual(before.reserveForWork(1), .granted)
    XCTAssertEqual(budget.makeLease().reserve(1), .granted)
  }
}

/// A pane that loads a file beside the table it shows holds two leases, budgeted as one pane.
final class TablePairedLeaseTests: XCTestCase {
  /// Catches a new file that is cut short by the table it replaces. A table of 900 beside a file of
  /// 800 reaches every byte of it, since neither lease counts the other's bytes. A lease of another
  /// pane counts both, so it gets nothing past its floor.
  func testPairedLeasesDoNotCountEachOthersBytes() {
    let budget = TableBudget(limit: 1_000, floor: 10)
    let old = budget.makeLease()
    let new = budget.makeLease(pairedWith: old)
    let other = budget.makeLease()

    XCTAssertEqual(old.reserve(900), .granted)
    XCTAssertEqual(new.reserve(800), .granted)
    XCTAssertEqual(budget.used, 1_700)

    XCTAssertEqual(new.reserve(200), .granted)
    XCTAssertEqual(new.reserve(1), .overBudget)
    XCTAssertEqual(other.reserve(10), .granted)
    XCTAssertEqual(other.reserve(1), .overBudget)
  }

  /// Catches an old table that is still loading and gets cut short by the file beside it. Both
  /// leases keep reserving up to the limit, and the old lease is refused only at its own limit.
  func testATableStillLoadingIsNotCutShortByTheFileBesideIt() {
    let budget = TableBudget(limit: 1_000, floor: 10)
    let old = budget.makeLease()
    let new = budget.makeLease(pairedWith: old)

    XCTAssertEqual(old.reserve(600), .granted)
    XCTAssertEqual(new.reserve(600), .granted)
    XCTAssertEqual(old.reserve(400), .granted)
    XCTAssertEqual(old.reserve(1), .overBudget)
  }

  /// Catches a pairing that outlives the lease, which would let a later lease dodge the limit. A
  /// released lease gives its bytes back and leaves the pair, and a lease made beside the survivor
  /// pairs with it alone.
  func testAReleasedLeaseLeavesItsPair() {
    let budget = TableBudget(limit: 1_000, floor: 0)
    let old = budget.makeLease()
    let new = budget.makeLease(pairedWith: old)

    XCTAssertEqual(old.reserve(900), .granted)
    old.release()
    XCTAssertEqual(budget.used, 0)

    let next = budget.makeLease(pairedWith: new)
    XCTAssertEqual(new.reserve(900), .granted)
    XCTAssertEqual(next.reserve(900), .granted)

    let stranger = budget.makeLease()
    XCTAssertEqual(stranger.reserve(1), .overBudget)
  }
}
