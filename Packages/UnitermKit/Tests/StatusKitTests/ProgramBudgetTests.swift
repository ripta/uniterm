import XCTest

@testable import StatusKit

/// The budgets a program's commands spend. Every refill reads an injected clock, so no test waits.
@MainActor
final class ProgramBudgetTests: XCTestCase {
  private var now: TimeInterval = 1_000
  private var budgets: ProgramBudgets!

  override func setUp() async throws {
    budgets = ProgramBudgets(clock: { [unowned self] in self.now })
  }

  /// Spends one turn the way a gated move does.
  private func take(_ kind: ProgramBudgetKind, _ key: String = "a") -> ProgramBudgets.Outcome {
    budgets.take(kind, for: key) { true }
  }

  /// Catches a size changed in one place. Each kind holds 6 turns and refills one every 10 seconds,
  /// so the bursts sum to 24 and the steady rates to 24 takings a minute. The numbers are written
  /// out here, apart from the constant.
  func testEveryKindHoldsSixTurnsAndRefillsOneEveryTenSeconds() {
    XCTAssertEqual(ProgramBudgetKind.allCases.count, 4)

    for kind in ProgramBudgetKind.allCases {
      XCTAssertEqual(kind.size.turns, 6, "\(kind)")
      XCTAssertEqual(kind.size.refill, 10, "\(kind)")
    }

    XCTAssertEqual(ProgramBudgetKind.allCases.map(\.size.turns).reduce(0, +), 24)
    XCTAssertEqual(ProgramBudgetKind.allCases.map { 60 / $0.size.refill }.reduce(0, +), 24)
  }

  /// Catches a burst that is too big or too small, and a refill that is not one turn at a time.
  /// The program spends its burst at once, is refused, then gets one turn back after 10 seconds.
  func testABurstThenOneTurnPerRefill() {
    for _ in 0..<6 { XCTAssertEqual(take(.keyboard), .moved) }

    XCTAssertEqual(take(.keyboard), .refused(first: true))

    now += 9.9

    XCTAssertEqual(take(.keyboard), .refused(first: false))

    now += 0.1

    XCTAssertEqual(take(.keyboard), .moved)
    XCTAssertEqual(take(.keyboard), .refused(first: false))
  }

  /// Catches a query that spends, posts, or reads the wrong time. It answers nil while a turn is
  /// there, then the seconds until the next one comes back, and changes nothing by being asked.
  func testTheWaitForATurnIsReadWithoutSpendingOne() {
    XCTAssertNil(budgets.secondsUntilTurn(.opening, for: "a"), "a source with no entry has turns")

    for _ in 0..<5 { _ = take(.opening) }

    XCTAssertNil(budgets.secondsUntilTurn(.opening, for: "a"), "one turn is left")
    XCTAssertNil(budgets.secondsUntilTurn(.opening, for: "a"), "asking twice spends nothing")

    _ = take(.opening)

    let wait = budgets.secondsUntilTurn(.opening, for: "a")

    XCTAssertEqual(try XCTUnwrap(wait), 10, accuracy: 0.001)
    XCTAssertEqual(take(.opening), .refused(first: true), "the query did not post for the stretch")

    now += 4

    XCTAssertEqual(try XCTUnwrap(budgets.secondsUntilTurn(.opening, for: "a")), 6, accuracy: 0.001)
    XCTAssertNil(budgets.secondsUntilTurn(.keyboard, for: "a"), "kinds are apart")
    XCTAssertNil(budgets.secondsUntilTurn(.opening, for: "b"), "sources are apart")

    now += 6

    XCTAssertNil(budgets.secondsUntilTurn(.opening, for: "a"))
  }

  /// Catches a budget that never refills in full. After a minute with no spending, the whole burst
  /// is back.
  func testAWaitRestoresTheWholeBurst() {
    for _ in 0..<6 { _ = take(.opening) }

    now += 60

    for _ in 0..<6 { XCTAssertEqual(take(.opening), .moved) }

    XCTAssertEqual(take(.opening), .refused(first: true))
  }

  /// Catches one kind that refuses another, and one source that spends another's turns.
  func testKindsAndSourcesSpendApart() {
    for _ in 0..<6 { _ = take(.keyboard) }

    XCTAssertEqual(take(.keyboard), .refused(first: true))
    XCTAssertEqual(take(.selection), .moved)
    XCTAssertEqual(take(.opening), .moved)
    XCTAssertEqual(take(.questions), .moved)
    XCTAssertEqual(take(.keyboard, "b"), .moved)
  }

  /// Catches a move that spends before it happens, which would charge a program for a focus move
  /// AppKit refused. A move that fails takes nothing, and the budget stays whole.
  func testAMoveThatDoesNotHappenTakesNoTurn() {
    for _ in 0..<20 {
      XCTAssertEqual(budgets.take(.keyboard, for: "a") { false }, .notMoved)
    }

    XCTAssertEqual(budgets.sourceCount, 0)

    for _ in 0..<6 { XCTAssertEqual(take(.keyboard), .moved) }
  }

  /// Catches a refused move that still runs, and a refusal that spends. The move closure must not
  /// run once the budget is out.
  func testARefusedMoveNeverRuns() {
    for _ in 0..<6 { _ = take(.keyboard) }

    var ran = false

    XCTAssertEqual(
      budgets.take(.keyboard, for: "a") {
        ran = true
        return true
      }, .refused(first: true))
    XCTAssertFalse(ran)
  }

  /// Catches a limit line that repeats within a stretch, and one that never comes back. The first
  /// refusal is first, the rest of the stretch are not, and a refusal once the budget is whole
  /// again is first once more.
  func testOnlyTheFirstRefusalOfAStretchIsFirst() {
    for _ in 0..<6 { _ = take(.keyboard) }

    XCTAssertEqual(take(.keyboard), .refused(first: true))
    XCTAssertEqual(take(.keyboard), .refused(first: false))

    now += 10

    XCTAssertEqual(take(.keyboard), .moved)
    XCTAssertEqual(take(.keyboard), .refused(first: false), "one turn back is not a new stretch")

    now += 60

    for _ in 0..<6 { _ = take(.keyboard) }

    XCTAssertEqual(take(.keyboard), .refused(first: true))
  }

  /// Catches a store that grows without bound, and one that forgets a budget that is not full. A
  /// budget is dropped only once it is full again, and a drop never refills one early.
  func testAFullBudgetIsDroppedAndOneThatIsNotNeverIs() {
    for index in 0..<50 {
      for _ in 0..<6 { _ = take(.keyboard, "source-\(index)") }
    }

    XCTAssertEqual(budgets.sourceCount, 50, "a budget that is not full is kept, whatever the count")

    now += 59.9

    XCTAssertEqual(budgets.sourceCount, 50, "one turn short of full is not full")

    now += 0.1

    XCTAssertEqual(budgets.sourceCount, 0)

    for _ in 0..<5 { _ = take(.keyboard, "late") }

    now += 5

    XCTAssertEqual(take(.keyboard, "late"), .moved, "the one turn it still holds")
    XCTAssertEqual(take(.keyboard, "late"), .refused(first: true), "half a refill is no turn")
  }

  /// Catches a session budget that outlives its generation. Ending the source drops it at once,
  /// full or not, and another source's budget stays.
  func testEndingASourceDropsItsBudget() {
    for _ in 0..<6 { _ = take(.keyboard, "session:1:2:3") }

    _ = take(.keyboard, "session:1:2:4")
    _ = take(.keyboard, "other")

    budgets.end(source: "session:1:2:3")

    XCTAssertEqual(take(.keyboard, "session:1:2:3"), .moved)

    XCTAssertEqual(budgets.sourceCount, 3)
  }

  /// Catches a limit line that names no program, that lacks the refill, or that hides where to
  /// stop the program. An open allowance has no program to revoke, so it names the session's pane.
  func testTheLimitLineNamesTheProgramTheKindAndWhereToStopIt() {
    let program = ProgramBudgetSource(key: "k", name: "deploy", window: 1, pane: 2)
    let line = program.limitLine(for: .keyboard)

    XCTAssertEqual(
      line,
      "deploy is out of keyboard turns. Its budget refills over time, one turn every 10 seconds. "
        + "Revoke it from the pane's control badge to stop it.")

    let allowance = ProgramBudgetSource(
      key: "k", name: "Terminal session in Pane 3", window: 1, pane: 3, style: .openAllowance)

    XCTAssertEqual(
      allowance.limitLine(for: .opening),
      "Terminal session in Pane 3 is out of opening turns. Its budget refills over time, one turn "
        + "every 10 seconds. Stopping the loop or ending the session in that pane ends the opens.")

    let sender = ProgramBudgetSource(
      key: "k", name: "Launcher", window: nil, pane: nil, style: .sendingApp)

    XCTAssertEqual(
      sender.limitLine(for: .opening),
      "Launcher is out of opening turns. Its budget refills over time, one turn every 10 seconds. "
        + "Quitting Launcher ends its allowance to open files.")
  }

  /// Catches a refusal that reads differently on the wire than in the docs. Each kind names what it
  /// ran out of and says the budget refills over time.
  func testTheRefusalNamesTheKindAndSaysTheBudgetRefills() {
    XCTAssertEqual(
      ProgramBudgetKind.keyboard.refusalText,
      "This program is out of keyboard turns. Its budget refills over time, one turn every 10 "
        + "seconds, so try again later.")

    for kind in ProgramBudgetKind.allCases {
      XCTAssertTrue(kind.refusalText.contains("refills over time"), "\(kind)")
    }
  }
}
