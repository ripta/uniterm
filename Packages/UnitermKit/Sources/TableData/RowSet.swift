import Foundation

/// Rows of a file, by number. A sort or a filter moves a row to another place among the rows shown,
/// and its number stays.
///
/// It holds one bit for each row up to the highest it has. Its cost then follows the number of rows,
/// and not how scattered they are, and a sorted table's rows are scattered all over the file.
public struct RowSet: Sendable, Equatable {
  private var words: [UInt64] = []

  public private(set) var count = 0

  public var isEmpty: Bool { count == 0 }

  public init() {}

  /// The rows shown at `places` among the rows of `selection`.
  public init(at places: IndexSet, in selection: RowSelection) {
    let places = places.intersection(IndexSet(integersIn: 0..<selection.count))

    guard let last = places.last else { return }

    switch selection {
    case .all:
      words = [UInt64](repeating: 0, count: last >> 6 + 1)

      for range in places.rangeView { fill(range) }

    case .rows(let rows):
      words = [UInt64](repeating: 0, count: Int(rows.max() ?? 0) >> 6 + 1)

      rows.withUnsafeBufferPointer { rows in
        words.withUnsafeMutableBufferPointer { words in
          for range in places.rangeView {
            for place in range {
              let row = Int(rows[place])
              words[row >> 6] |= 1 << UInt64(row & 63)
            }
          }
        }
      }
    }

    recount()
  }

  public func contains(_ row: Int) -> Bool {
    row >= 0 && row >> 6 < words.count && words[row >> 6] & (1 << UInt64(row & 63)) != 0
  }

  /// Where the set's rows are among the rows of `selection`, which holds rows of a file that has
  /// `rowCount` of them. A row the selection lacks has no place.
  public func places(in selection: RowSelection, of rowCount: Int) -> IndexSet {
    guard !isEmpty else { return [] }

    // Every row, as after Select All, is one range in any order.
    if holdsFirst(rowCount) { return IndexSet(integersIn: 0..<selection.count) }

    var places = IndexSet()
    var start: Int?
    var end = 0

    func note(_ place: Int, _ held: Bool) {
      if held {
        if start == nil { start = place }
      } else if let first = start {
        places.insert(integersIn: first..<place)
        start = nil
      }
    }

    switch selection {
    case .all(let shown):
      end = min(shown, words.count << 6)

      for place in 0..<end { note(place, contains(place)) }

    case .rows(let rows):
      end = rows.count

      rows.withUnsafeBufferPointer { rows in
        for place in rows.indices { note(place, contains(Int(rows[place]))) }
      }
    }

    note(end, false)

    return places
  }

  private func holdsFirst(_ rowCount: Int) -> Bool {
    let whole = rowCount >> 6

    guard count >= rowCount, words.count >= (rowCount + 63) >> 6,
      words.prefix(whole).allSatisfy({ $0 == .max })
    else { return false }

    let rest: UInt64 = 1 << UInt64(rowCount & 63) - 1

    return rest == 0 || words[whole] & rest == rest
  }

  private mutating func fill(_ range: Range<Int>) {
    var row = range.lowerBound

    while row < range.upperBound {
      if row & 63 == 0, range.upperBound - row >= 64 {
        words[row >> 6] = .max
        row += 64
      } else {
        words[row >> 6] |= 1 << UInt64(row & 63)
        row += 1
      }
    }
  }

  private mutating func recount() {
    count = words.reduce(0) { $0 + $1.nonzeroBitCount }
  }
}

extension RowSelection {
  /// Where a row of the file is among the rows shown, or nil when they lack it.
  public func place(of row: Int) -> Int? {
    switch self {
    case .all(let count): return row >= 0 && row < count ? row : nil
    case .rows(let rows): return rows.firstIndex(of: UInt32(row))
    }
  }

  /// Whether every row shown here is at the same place in `next`, as when a load adds rows to a
  /// table in file order.
  public func keepsPlaces(in next: RowSelection) -> Bool {
    if case .all(let before) = self, case .all(let after) = next { return after >= before }

    return self == next
  }
}
