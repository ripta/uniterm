import XCTest

@testable import TableData

/// The session under the system's memory-pressure level: a load that stops and starts again, a
/// sort that waits for normal, and a stop at the ceiling. Each wait ends on the session's own change
/// signal, so no test sleeps or polls.
@MainActor
final class TablePressureTests: XCTestCase {
  /// Waits until `condition` holds, checking after every change the session reports.
  private func settle(
    _ session: TableSession, _ condition: @escaping @MainActor () -> Bool
  ) async {
    if condition() { return }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let previous = session.onChange
      var done = false

      session.onChange = {
        previous?()

        guard !done, condition() else { return }

        done = true
        session.onChange = previous
        continuation.resume()
      }
    }
  }

  private func numbered(rows: Int, in scratch: Scratch, name: String = "n.csv") throws -> URL {
    var text = "id,key\n"
    for index in 0..<rows { text += "\(index),\((index * 7919) % 10007)\n" }

    return try scratch.write(name, text)
  }

  private func keys(_ session: TableSession) -> [Int] {
    (0..<session.visibleCount).compactMap {
      Int(session.snapshot.text(row: session.selection.row(at: $0), column: 1))
    }
  }

  /// Catches a load that pressure stops for good, and one that drops the rows it showed. Under a
  /// warning the load gets its floor and stops with the first rows, waiting. At normal it reads
  /// the file again and shows every row, and the rows on screen never fall below what the stop
  /// left until the new read passes them.
  func testALoadStoppedByPressureWaitsAndReadsAgainAtNormal() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 3_000)
    let session = TableSession(budget: budget, pageTarget: 1_000)

    budget.setPressureLevel(.warning)
    session.load(.file(try numbered(rows: 3_000, in: scratch)))

    await settle(session) { session.phase == .stoppedLowMemory }

    let held = session.snapshot.rowCount

    XCTAssertGreaterThan(held, 0)
    XCTAssertLessThan(held, 3_000)
    XCTAssertTrue(session.isWaitingForMemory)
    XCTAssertEqual(session.stopReason, .pressure)

    var fewest = Int.max
    let before = session.onChange

    session.onChange = {
      before?()
      fewest = min(fewest, session.snapshot.rowCount)
    }

    budget.setPressureLevel(.normal)

    await settle(session) { session.phase == .loaded }

    XCTAssertEqual(session.snapshot.rowCount, 3_000)
    XCTAssertEqual(session.visibleCount, 3_000)
    XCTAssertFalse(session.isWaitingForMemory)
    XCTAssertNil(session.stopReason)
    XCTAssertGreaterThanOrEqual(fewest, held)
  }

  /// Catches a stop that waits under the fallback rule. The fallback ends the load and does not
  /// resume it, so the session is not waiting and stays stopped when the level returns.
  func testTheFallbackRuleDoesNotWait() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 1 << 20, policy: .eventFallback)
    let session = TableSession(budget: budget, pageTarget: 1_000)
    let file = try numbered(rows: 20_000, in: scratch)

    session.loader = { source, lease, target, emit in
      budget.setPressureLevel(.warning)
      await TableLoader.load(source, lease: lease, pageTarget: target, emit: emit)
    }

    session.load(.file(file))

    await settle(session) { session.phase == .stoppedLowMemory }

    XCTAssertFalse(session.isWaitingForMemory)

    budget.setPressureLevel(.normal)

    XCTAssertEqual(session.phase, .stoppedLowMemory)
  }

  /// Catches a table that says it shows the new file while the rows on screen are still the old
  /// file's, because the read that would replace them has only started.
  func testARestartSaysTheFileWasReplacedOnlyOnceItShowsItsRows() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 3_000)
    let session = TableSession(budget: budget, pageTarget: 1_000)
    let file = try numbered(rows: 3_000, in: scratch)

    budget.setPressureLevel(.warning)
    session.load(.file(file))

    await settle(session) { session.phase == .stoppedLowMemory }

    var text = "id,key\n"
    for index in 0..<3_000 { text += "\(100_000 + index),1\n" }
    try Data(text.utf8).write(to: file, options: .atomic)

    var saidEarly = false

    session.onChange = {
      if session.replacement != nil, session.snapshot.rowCount > 0,
        session.snapshot.text(row: 0, column: 0) == "0"
      {
        saidEarly = true
      }
    }

    budget.setPressureLevel(.normal)

    await settle(session) { session.phase == .loaded }

    XCTAssertFalse(saidEarly)
    XCTAssertEqual(session.replacement, .showingNew)
  }

  /// Catches a stop at the ceiling that waits for pressure to end, and one that reads as the file's
  /// own budget. The stop shows the first rows, names the ceiling, and does not start again.
  func testAStopAtTheCeilingNamesItAndDoesNotResume() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 1_000, ceiling: 30_000)
    let session = TableSession(budget: budget, pageTarget: 1_000)

    session.load(.file(try numbered(rows: 20_000, in: scratch)))

    await settle(session) { session.phase == .stoppedAtBudget }

    XCTAssertEqual(session.stopReason, .ceiling)
    XCTAssertFalse(session.isWaitingForMemory)
    XCTAssertGreaterThan(session.snapshot.rowCount, 0)
    XCTAssertLessThan(session.snapshot.rowCount, 20_000)
  }

  /// Catches a sort skipped for pressure that never runs again, and one reported as lack of memory.
  /// The skipped sort shows file order with the pressure reason, and runs when the level returns.
  func testASortSkippedForPressureRunsAtNormal() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 0)
    let session = TableSession(budget: budget, pageTarget: 1_000)

    session.load(.file(try numbered(rows: 500, in: scratch)))
    await settle(session) { session.phase == .loaded }

    budget.setPressureLevel(.warning)
    session.setSort(SortSpec(column: .named("key"), ascending: true))

    await settle(session) { session.sortSkipReason == .pressure }

    XCTAssertEqual(session.selection, .rows((0..<500).map { UInt32($0) }))
    XCTAssertNotEqual(keys(session), keys(session).sorted())

    budget.setPressureLevel(.normal)

    await settle(session) { session.sortSkipReason == nil && session.selection != .all(count: 500) }

    XCTAssertEqual(keys(session), keys(session).sorted())
    XCTAssertEqual(session.visibleCount, 500)
  }

  /// Catches a tab loaded before a warning that cannot sort again, with several files, under both
  /// rules. Under the state guard each file sorts once the level is normal. Under the fallback
  /// rule each sorts while the warning stands, since a warning ends loads and nothing else.
  func testSeveralLoadedFilesSortAgainAfterAWarningUnderBothRules() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(rows: 500, in: scratch)

    for policy in [TableBudget.Policy.stateGuard, .eventFallback] {
      let budget = TableBudget(limit: 1 << 30, floor: 0, policy: policy)
      let sessions = (0..<2).map { _ in TableSession(budget: budget, pageTarget: 1_000) }

      for session in sessions {
        session.load(.file(file))
        await settle(session) { session.phase == .loaded }
      }

      budget.setPressureLevel(.warning)

      if policy == .stateGuard { budget.setPressureLevel(.normal) }

      for session in sessions {
        session.setSort(SortSpec(column: .named("key"), ascending: true))

        await settle(session) { session.selection != .all(count: 500) }

        XCTAssertNil(session.sortSkipReason, "\(policy)")
        XCTAssertEqual(keys(session), keys(session).sorted(), "\(policy)")
      }
    }
  }

  /// Catches a filter that needs memory. A filter reserves nothing, so it runs under a warning even
  /// when the file's floor is zero.
  func testAFilterRunsUnderPressure() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 0)
    let session = TableSession(budget: budget, pageTarget: 1_000)

    session.load(.file(try numbered(rows: 500, in: scratch)))
    await settle(session) { session.phase == .loaded }

    budget.setPressureLevel(.critical)
    session.setFilter("12")

    await settle(session) { session.visibleCount < 500 }

    XCTAssertGreaterThan(session.visibleCount, 0)
    XCTAssertNil(session.sortSkipReason)
  }

  /// Catches a small file that cannot open under pressure. The floor is granted, so a file that fits
  /// it loads whole while the warning stands.
  func testASmallFileLoadsUnderPressure() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 1 << 20)
    let session = TableSession(budget: budget)

    budget.setPressureLevel(.critical)
    session.load(.file(try numbered(rows: 50, in: scratch)))

    await settle(session) { session.phase == .loaded }

    XCTAssertEqual(session.snapshot.rowCount, 50)
    XCTAssertFalse(session.isWaitingForMemory)
  }

  /// Catches a session that does not hand its selected flag to the gate. A session starts
  /// unselected. With one place held, the session marked selected starts before an older one that
  /// is not. The gate's own ordering is proved in `TableLoadGateTests`.
  func testTheGateStartsTheSelectedSessionFirst() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 1 << 20, concurrentLoads: 1)
    let hold = HeldReads(holding: ["first"])

    func session(_ name: String) -> TableSession {
      let session = TableSession(budget: budget)

      session.loader = { source, lease, target, emit in
        await hold.read(name)
        await TableLoader.load(source, lease: lease, pageTarget: target, emit: emit)
      }

      return session
    }

    let first = session("first")
    let hidden = session("hidden")
    let shown = session("shown")

    XCTAssertFalse(hidden.isSelected)

    shown.isSelected = true

    let file = try numbered(rows: 10, in: scratch)

    first.load(.file(file))
    hidden.load(.file(file))
    shown.load(.file(file))

    XCTAssertEqual(budget.loadGate.active, 1)
    XCTAssertEqual(budget.loadGate.waiting, 2)

    hold.release("first")

    await settle(hidden) { hidden.phase == .loaded }
    await settle(shown) { shown.phase == .loaded }

    XCTAssertEqual(hold.order, ["first", "shown", "hidden"])
  }
}

/// Holds the named reads open until the test releases them, and records the order every read began
/// in. A read that is not named goes through.
final class HeldReads: @unchecked Sendable {
  private let lock = NSLock()
  private let held: Set<String>
  private var started: [String] = []
  private var released: Set<String> = []
  private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

  init(holding held: Set<String>) {
    self.held = held
  }

  var order: [String] { lock.withLock { started } }

  func read(_ name: String) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready = lock.withLock { () -> Bool in
        started.append(name)

        if !held.contains(name) || released.contains(name) { return true }

        waiting[name] = continuation
        return false
      }

      if ready { continuation.resume() }
    }
  }

  func release(_ name: String) {
    let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
      released.insert(name)
      return waiting.removeValue(forKey: name)
    }

    continuation?.resume()
  }
}
