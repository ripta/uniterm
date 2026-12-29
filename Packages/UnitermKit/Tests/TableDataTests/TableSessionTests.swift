import SourceTestSupport
import XCTest

@testable import TableData

/// The session through its public surface: a load, a query, a replacement, and a close, on real
/// files. The waits poll the session's own state, so no test sleeps for a fixed time.
@MainActor
final class TableSessionTests: XCTestCase {
  private func until(
    _ session: TableSession, timeout: Double = 10, _ condition: () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(10))
    }

    return condition()
  }

  private func numbered(rows: Int, in scratch: Scratch, name: String = "n.csv") throws -> URL {
    var text = "id,key\n"
    for index in 0..<rows { text += "\(index),\((index * 7919) % 10007)\n" }

    return try scratch.write(name, text)
  }

  private func texts(_ session: TableSession, column: Int) -> [String] {
    (0..<session.visibleCount).map {
      session.snapshot.text(row: session.selection.row(at: $0), column: column)
    }
  }

  /// Catches a session that never finishes, or one that shows a different count than the file holds.
  func testALoadEndsLoadedWithEveryRow() async throws {
    let scratch = try Scratch(self)
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())

    session.load(.file(try numbered(rows: 50, in: scratch)))

    let done = await until(session) { session.phase == .loaded }
    XCTAssertTrue(done)
    XCTAssertEqual(session.visibleCount, 50)
    XCTAssertEqual(session.snapshot.columns.map(\.title), ["id", "key"])
  }

  /// Catches a restored query that takes effect while rows are still arriving, and a stored sort on
  /// a column the file lacks that survives as an error. The sort waits for the end of the load. The
  /// absent column is dropped and the filter stays.
  func testARestoredQueryWaitsForTheLoadAndDropsAnAbsentColumn() async throws {
    let scratch = try Scratch(self)
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())
    let file = try numbered(rows: 30, in: scratch)

    session.load(
      .file(file),
      restoring: TableQuery(sort: SortSpec(column: .named("gone"), ascending: false), filter: "1"))

    XCTAssertEqual(session.query.sort?.column, .named("gone"))

    let done = await until(session) { session.phase == .loaded }
    XCTAssertTrue(done)

    let filtered = await until(session) { session.visibleCount < 30 }
    XCTAssertTrue(filtered)
    XCTAssertNil(session.query.sort)
    XCTAssertEqual(session.query.filter, "1")

    session.load(
      .file(file),
      restoring: TableQuery(sort: SortSpec(column: .named("id"), ascending: false)))

    let sorted = await until(session) {
      session.phase == .loaded && self.texts(session, column: 0).first == "29"
    }
    XCTAssertTrue(sorted)
    XCTAssertEqual(session.query.sort?.column, .named("id"))
  }

  /// Catches rows that show out of order while a sorted load grows. Every state the view sees
  /// during the load, and after it, is sorted by the key column.
  func testRowsArrivingUnderASortNeverShowOutOfOrder() async throws {
    let scratch = try Scratch(self)
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing(), pageTarget: 2_000)
    let file = try numbered(rows: 60_000, in: scratch)
    var violations = 0
    var observed = 0

    session.onChange = { [unowned session] in
      let keys = (0..<session.visibleCount).compactMap {
        Int(session.snapshot.text(row: session.selection.row(at: $0), column: 1))
      }

      observed += 1

      if session.query.sort != nil, session.selection != .all(count: session.snapshot.rowCount),
        zip(keys, keys.dropFirst()).contains(where: { $0 > $1 })
      {
        violations += 1
      }
    }

    session.load(.file(file))
    session.setSort(SortSpec(column: .named("key"), ascending: true))

    let done = await until(session, timeout: 60) {
      session.phase == .loaded && session.visibleCount == 60_000
        && session.selection != .all(count: 60_000)
    }

    XCTAssertTrue(done)
    XCTAssertGreaterThan(observed, 2)
    XCTAssertEqual(violations, 0)

    let keys = texts(session, column: 1).compactMap { Int($0) }
    XCTAssertEqual(keys, keys.sorted())
  }

  /// Catches a sorted result that takes effect without the session saying so, as one did while newer
  /// rows waited for the next run. A view that opens a cell then reads another row than it drew.
  func testEverySortedResultIsToldAsItTakesEffect() async throws {
    let scratch = try Scratch(self)
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())
    let file = try numbered(rows: 200_000, in: scratch)
    let (gate, open) = AsyncStream.makeStream(of: Void.self)

    // The partial table is cut from the finished one, so more rows arrive exactly when asked.
    session.loader = { read, emit in
      let events = EventLog()
      await TableLoader.load(read, emit: events.add)

      guard case .finished(let final, _, let progress)? = events.events.last else { return }

      emit(.snapshot(TableSnapshot(columns: final.columns, pages: [final.pages[0]]), progress))
      for await _ in gate {}
      emit(.snapshot(final, progress))
    }

    session.load(.file(file))
    _ = await until(session) { session.snapshot.rowCount > 0 }

    let partial = session.snapshot.rowCount
    XCTAssertLessThan(partial, 200_000)

    var told = session.selection
    session.onChange = { [unowned session] in told = session.selection }

    // The rows that arrive during the sort make its result stale.
    session.setSort(SortSpec(column: .named("key"), ascending: true))
    open.finish()

    let sorted = await until(session, timeout: 60) { session.selection != .all(count: partial) }

    XCTAssertTrue(sorted)
    XCTAssertTrue(told == session.selection, "the sorted rows took effect untold")
  }

  /// Catches a newer file that inherits the old file's sort and filter, and an old load that keeps
  /// writing rows into the new table.
  func testOpeningAnotherFileClearsTheQueryAndTheOldRows() async throws {
    let scratch = try Scratch(self)
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())

    session.load(.file(try numbered(rows: 40, in: scratch, name: "a.csv")))
    _ = await until(session) { session.phase == .loaded }
    session.setFilter("1")
    session.setSort(SortSpec(column: .named("id"), ascending: false))

    let second = try scratch.write("b.csv", "id,key\nx,y\n")
    session.load(.file(second))

    XCTAssertEqual(session.query, TableQuery())

    let done = await until(session) { session.phase == .loaded }
    XCTAssertTrue(done)
    XCTAssertEqual(session.visibleCount, 1)
    XCTAssertEqual(texts(session, column: 0), ["x"])
  }

  /// Catches a close that keeps the pane's memory. Closing mid-load gives every reserved byte back
  /// and stops the rows.
  func testClosingFreesTheBudgetAtOnce() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 1 << 20)
    let session = TableSession(budget: budget, sources: .testing(), pageTarget: 1_000)

    session.load(.file(try numbered(rows: 20_000, in: scratch)))
    let reserved = await until(session) { budget.used > 0 }
    XCTAssertTrue(reserved)

    session.close()

    XCTAssertEqual(budget.used, 0)
    XCTAssertEqual(session.phase, .idle)
    XCTAssertEqual(session.visibleCount, 0)
  }

  /// Catches a failed load that loses a stored query. A file that is missing keeps the sort and
  /// filter, so saving the layout does not lose them.
  func testAFailedLoadKeepsTheStoredQuery() async throws {
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())
    let query = TableQuery(sort: SortSpec(column: .named("id"), ascending: true), filter: "x")

    session.fail(.missing(path: "/nope.csv"), restoring: query)

    XCTAssertEqual(session.phase, .failed(.missing(path: "/nope.csv")))
    XCTAssertEqual(session.query, query)
  }

  /// Catches a budget stop that hides which rows are shown. The phase says it stopped, and the
  /// count stays below the file's.
  func testAFileOverTheBudgetStopsAndSortsOnlyWhatItHolds() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 6_000, floor: 0)
    let session = TableSession(budget: budget, sources: .testing(), pageTarget: 1_000)

    session.load(.file(try numbered(rows: 3_000, in: scratch)))
    let stopped = await until(session) { session.phase == .stoppedAtBudget }
    XCTAssertTrue(stopped)

    let held = session.snapshot.rowCount
    XCTAssertLessThan(held, 3_000)

    session.setSort(SortSpec(column: .named("key"), ascending: true))
    let sorted = await until(session) { session.selection != .all(count: held) }
    XCTAssertTrue(sorted)
    XCTAssertEqual(session.visibleCount, held)
  }

  // MARK: One budget for each file

  /// Catches a budget shared by every file, which cuts a later file short. Under a limit that holds
  /// one such table and a half, a second and a third session each read every row, since each
  /// counts only its own bytes. The test reads the table's own cost, so it holds under any page
  /// layout.
  func testEachSessionReachesTheRowsAPlainOpenReads() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(rows: 2_000, in: scratch)
    let probe = TableBudget(limit: 1 << 30, floor: 0)
    let alone = TableSession(budget: probe, sources: .testing(), pageTarget: 1_000)

    alone.load(.file(file))

    let measured = await until(alone) { alone.phase == .loaded }
    XCTAssertTrue(measured)

    let cost = probe.used
    let budget = TableBudget(limit: cost + cost / 2, floor: 0)
    let sessions = (0..<3).map { _ in
      TableSession(budget: budget, sources: .testing(), pageTarget: 1_000)
    }

    for session in sessions { session.load(.file(file)) }

    for session in sessions {
      let done = await until(session) { session.phase == .loaded }
      XCTAssertTrue(done)
      XCTAssertEqual(session.snapshot.rowCount, 2_000)
    }

    XCTAssertEqual(budget.used, cost * 3)
  }
}
