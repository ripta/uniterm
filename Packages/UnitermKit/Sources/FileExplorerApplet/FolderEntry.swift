import AppletKit

/// One entry of a folder, as one listing saw it.
struct FolderEntry: Sendable, Equatable {
  var name: String

  /// True for what the catalog takes for a folder, a link to one included. A package is not one.
  var isFolder: Bool

  /// The modification time in seconds since the epoch, or nil when the entry could not be read. A
  /// link's is its own.
  var modified: Double?

  /// The size of the entry itself in bytes. A link's is that of the link.
  ///
  /// It is nil for a directory and a link to one, packages included, since a directory's entry says
  /// nothing of what it holds. It is nil too for an entry that could not be read.
  var size: Int64?

  /// False when the name on disk is not valid UTF-8, so `name` is a repair that may name no file,
  /// or another one.
  var hasExactName = true

  /// The name's bytes on disk when `name` is a repair of them. It tells the row from another, and
  /// nothing opens or names a file by it.
  var repairedFrom: [UInt8]?

  /// What tells one row from another when rows are picked. It is the name's bytes on disk. A repaired
  /// name's are marked with a zero byte, which no name holds, so they never meet an exact name's.
  var rowKey: [UInt8] { hasExactName ? Array(name.utf8) : [0] + (repairedFrom ?? Array(name.utf8)) }
}

/// The listing's order: folders first, then files, each by name.
enum FolderOrder {
  static func precedes(_ lhs: FolderEntry, _ rhs: FolderEntry) -> Bool {
    if lhs.isFolder != rhs.isFolder { return lhs.isFolder }

    return NameOrder.compare(lhs.name, rhs.name) == .orderedAscending
  }

  /// `sorted` with `batch` merged into it. Each new entry is placed by a binary search, so a large
  /// folder costs few name comparisons for each batch.
  static func merging(_ sorted: [FolderEntry], _ batch: [FolderEntry]) -> [FolderEntry] {
    var result: [FolderEntry] = []
    result.reserveCapacity(sorted.count + batch.count)

    var taken = 0

    for entry in batch.sorted(by: precedes) {
      let next = place(of: entry, in: sorted, from: taken)

      result.append(contentsOf: sorted[taken..<next])
      result.append(entry)
      taken = next
    }

    result.append(contentsOf: sorted[taken...])

    return result
  }

  /// Where `entry` stands in `sorted`, or nil when it is not there.
  static func index(of entry: FolderEntry, in sorted: [FolderEntry]) -> Int? {
    let index = place(of: entry, in: sorted, from: 0)

    guard index < sorted.count, sorted[index].name == entry.name else { return nil }

    return index
  }

  /// The first index at or after `start` whose entry does not precede `entry`.
  private static func place(of entry: FolderEntry, in sorted: [FolderEntry], from start: Int) -> Int
  {
    var low = start
    var high = sorted.count

    while low < high {
      let middle = (low + high) / 2

      if precedes(sorted[middle], entry) {
        low = middle + 1
      } else {
        high = middle
      }
    }

    return low
  }
}
