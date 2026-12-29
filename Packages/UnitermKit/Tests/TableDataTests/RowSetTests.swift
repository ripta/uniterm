import XCTest

@testable import TableData

/// Rows of a file by number, as a highlight keeps them while a sort and a filter move them.
final class RowSetTests: XCTestCase {
  /// Catches a set that keeps places where it should keep rows, or loses one across the word
  /// boundaries of its bits.
  func testRowsComeBackAtTheirPlacesInAnotherOrder() {
    let order: [UInt32] = (0..<200).reversed()
    let set = RowSet(at: IndexSet([0, 1, 100]), in: .rows(order))

    XCTAssertEqual(set.count, 3)
    XCTAssertEqual([199, 198, 99].map(set.contains), [true, true, true])
    XCTAssertEqual(set.places(in: .all(count: 200), of: 200), IndexSet([99, 198, 199]))
    XCTAssertEqual(set.places(in: .rows(order), of: 200), IndexSet([0, 1, 100]))
  }

  /// Catches a row that a filter hides taking another row's place, and a set that forgets it.
  func testARowTheSelectionLacksHasNoPlace() {
    let set = RowSet(at: IndexSet([1, 70]), in: .all(count: 100))

    XCTAssertEqual(set.places(in: .rows([70, 2]), of: 100), IndexSet([0]))
    XCTAssertEqual(set.places(in: .rows([]), of: 100), IndexSet())
    XCTAssertEqual(set.places(in: .all(count: 100), of: 100), IndexSet([1, 70]))
  }

  /// Catches the short cut for every row taken when one row is missing, and a place past the end.
  func testEveryRowIsToldFromAllButOne() {
    for rows in [1, 63, 64, 65, 128, 130] {
      let every = RowSet(at: IndexSet(integersIn: 0..<rows), in: .all(count: rows))
      let shown = RowSelection.rows((0..<UInt32(rows)).reversed())

      XCTAssertEqual(every.places(in: shown, of: rows), IndexSet(integersIn: 0..<rows), "\(rows)")

      var places = IndexSet(integersIn: 0..<rows)
      places.remove(rows - 1)

      let short = RowSet(at: places, in: .all(count: rows))

      XCTAssertFalse(
        short.places(in: shown, of: rows).contains(0), "row \(rows - 1) of \(rows) was added")
    }

    let past = RowSet(at: IndexSet([2, 9]), in: .all(count: 3))

    XCTAssertEqual(past.count, 1)
  }

  /// Catches a highlight that is taken to have rows that arrived after it was made.
  func testRowsThatArriveLaterAreNotIn() {
    let before = RowSet(at: IndexSet(integersIn: 0..<10), in: .all(count: 10))

    XCTAssertEqual(before.places(in: .all(count: 20), of: 20), IndexSet(integersIn: 0..<10))
  }
}
