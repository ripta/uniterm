import AppletKit
import Foundation

/// One entry of a folder, as one listing saw it.
struct FolderEntry: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    /// What the catalog takes for a folder, a link to one included. A package is not one.
    case folder

    case file

    /// A link whose drive has not said what it leads to.
    case link
  }

  var name: String
  var kind: Kind

  /// The modification time in seconds since the epoch, or nil when the entry was not looked at. A
  /// link's is its own.
  var modified: Double?

  /// The size of the entry itself in bytes. A link to a file shows that of the link.
  ///
  /// It is nil for a directory and a link to one, packages included, since a directory's entry says
  /// nothing of what it holds. It is nil too for a link not yet known, and for an entry that was not
  /// looked at.
  var size: Int64?

  /// False when the name on disk is not valid UTF-8, so `name` is a repair that may name no file,
  /// or another one.
  var hasExactName: Bool

  /// The name's bytes on disk. They tell a row from another, and they are what the next lookup of
  /// the entry carries.
  var nameBytes: [UInt8]

  /// True for a link, whatever it leads to.
  private(set) var isLink = false

  /// The size of a link itself, kept for when it turns out to lead to a file.
  private(set) var linkSize: Int64?

  init(
    name: String, isFolder: Bool, modified: Double?, size: Int64?, hasExactName: Bool = true,
    nameBytes: [UInt8]? = nil
  ) {
    self.name = name
    kind = isFolder ? .folder : .file
    self.modified = modified
    self.size = size
    self.hasExactName = hasExactName
    self.nameBytes = nameBytes ?? Array(name.utf8)
  }

  /// A link that nothing is known of yet.
  init(
    link name: String, modified: Double?, ownSize: Int64?, hasExactName: Bool = true,
    nameBytes: [UInt8]? = nil
  ) {
    self.init(
      name: name, isFolder: false, modified: modified, size: nil, hasExactName: hasExactName,
      nameBytes: nameBytes)
    kind = .link
    isLink = true
    linkSize = ownSize
  }

  var isFolder: Bool { kind == .folder }

  /// What tells one row from another when rows are picked. An exact name's bytes and a repaired
  /// name's can never be equal.
  var rowKey: [UInt8] { nameBytes }

  /// Gives a link the kind its drive answered with.
  mutating func take(_ leadsTo: FolderLinks.Answer) {
    guard isLink else { return }

    kind = leadsTo == .folder ? .folder : .file
    size = leadsTo == .other ? linkSize : nil
  }

  /// A name as text, and whether the text is the name's own bytes. A name that is not valid UTF-8
  /// is repaired, so it can still be shown.
  static func text(of bytes: [UInt8]) -> (text: String, isExact: Bool) {
    let exact = (bytes + [0]).withUnsafeBufferPointer {
      $0.baseAddress!.withMemoryRebound(to: CChar.self, capacity: $0.count) {
        String(validatingCString: $0)
      }
    }

    if let exact { return (exact, true) }

    return (String(decoding: bytes, as: UTF8.self), false)
  }
}

/// The listing's order: folders first, then files and links not yet known, each by name.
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
