import Foundation

/// The catalog file's content: one entry for each source, in the order the user added them.
///
/// An entry this build cannot read is kept as the exact bytes it was written with. It is written
/// back unchanged, the build acts on nothing in it, and the manager says the file holds entries
/// the build could not read. Reading one entry never costs another. The unit that stays unread is
/// a whole entry, never a part of one the build reads.
public struct ContentBlockingCatalogDocument: Equatable, Sendable {
  public enum Item: Equatable, Sendable {
    case source(ContentBlockingSource)

    /// An entry as written, which a build that understands it can read.
    case unreadable(Data)
  }

  /// The file's own version. It is internal to the browser and starts at 1.
  public static let currentVersion = 1

  public var items: [Item]

  public init(items: [Item] = []) {
    self.items = items
  }

  public var sources: [ContentBlockingSource] {
    items.compactMap {
      if case .source(let source) = $0 { return source }

      return nil
    }
  }

  public var unreadableCount: Int {
    items.count - sources.count
  }

  public enum Outcome: Equatable, Sendable {
    case document(ContentBlockingCatalogDocument)

    /// The file names a version after this build's. Nothing in it is read, and nothing writes over
    /// it.
    case newer(version: Int)

    /// The file is not a catalog at all.
    case unreadable
  }

  public static func parse(_ data: Data) -> Outcome {
    guard data.count <= ContentBlockingBounds.maxCatalogBytes else { return .unreadable }

    let bytes = [UInt8](data)

    guard let members = RawJSON.members(of: bytes), let versionRange = members["version"],
      let version = try? JSONSerialization.jsonObject(
        with: Data(bytes[versionRange]), options: .fragmentsAllowed) as? Int
    else { return .unreadable }

    if version > currentVersion { return .newer(version: version) }

    guard version == currentVersion, let entriesRange = members["entries"],
      let elements = RawJSON.elements(of: entriesRange, in: bytes)
    else { return .unreadable }

    var seen: Set<UUID> = []
    var items: [Item] = []

    for range in elements {
      let slice = Data(bytes[range])

      if RawJSON.members(of: [UInt8](slice)) != nil,
        let entry = (try? JSONSerialization.jsonObject(with: slice)) as? [String: Any],
        let source = ContentBlockingSource(entry: entry), seen.insert(source.id).inserted
      {
        items.append(.source(source))
      } else {
        items.append(.unreadable(slice))
      }
    }

    return .document(ContentBlockingCatalogDocument(items: items))
  }

  /// What the catalog holds that this file does not: the starter list that ships in the app. It
  /// takes one of the sources and its bytes of the total, so a user's lists never push the sum
  /// past a bound once it is counted.
  public struct Reserve: Equatable, Sendable {
    public var items: Int
    public var bytes: Int

    public static let none = Reserve(items: 0, bytes: 0)

    public init(items: Int, bytes: Int) {
      self.items = items
      self.bytes = bytes
    }
  }

  /// Whether the catalog has room for one more list of `bytes`. A catalog counts the entries it
  /// cannot read too, since they take room in the file.
  ///
  /// `orphanBytes` is what the folder holds that no entry names, such as a version staged and never
  /// published. It counts toward the total, so a failing update cannot grow the folder past it.
  /// A replacement takes no new entry, so it passes `replacing: true` and skips the count of lists.
  public func checkRoom(
    adding bytes: Int, reserve: Reserve = .none, orphanBytes: Int = 0, replacing: Bool = false
  ) throws(ContentBlockingError) {
    guard replacing || items.count + reserve.items < ContentBlockingBounds.maxSources else {
      throw .catalogFull(
        "The browser keeps at most \(ContentBlockingBounds.maxSources) lists. Remove one first.")
    }

    let held = items.reduce(reserve.bytes) { total, item in
      switch item {
      case .source(let source): return total + source.storedBytes
      case .unreadable(let raw): return total + raw.count
      }
    }

    guard held + orphanBytes + bytes <= ContentBlockingBounds.maxTotalBytes else {
      let limit = ContentBlockingBounds.maxTotalBytes / (1024 * 1024)

      throw .catalogFull("The lists together may hold \(limit) MiB. Remove one first.")
    }
  }

  /// The compiled lists in `available` that nothing needs. A copy of a subscription other than the
  /// accepted one is stale, which covers a replacement staged and never published, and a version
  /// that publication replaced. A copy of an id the catalog does not hold is stale too, unless an
  /// entry this build cannot read may own it. The built-in list's copies are left to its own
  /// cleanup.
  public func staleCompiled(among available: [String], builtIn: UUID?) -> [String] {
    let current = Set(sources.map(\.compiledIdentifier))
    let all = Set(sources.map { $0.id.uuidString.lowercased() })

    let subscribed = Set(
      sources.filter { $0.subscription != nil || $0.conversion != nil }.map {
        $0.id.uuidString.lowercased()
      })

    let skip = builtIn?.uuidString.lowercased()

    return available.filter { identifier in
      guard !current.contains(identifier), identifier.count > 37,
        identifier[identifier.index(identifier.startIndex, offsetBy: 36)] == "-"
      else { return false }

      let prefix = String(identifier.prefix(36))

      guard UUID(uuidString: prefix) != nil, prefix != skip else { return false }

      if subscribed.contains(prefix) { return true }

      return unreadableCount == 0 && !all.contains(prefix)
    }
  }

  public func encoded() -> Data {
    var data = Data("{\"version\":\(Self.currentVersion),\"entries\":[".utf8)

    for (index, item) in items.enumerated() {
      if index > 0 { data.append(UInt8(ascii: ",")) }

      switch item {
      case .source(let source):
        let entry = try? JSONSerialization.data(
          withJSONObject: source.dictionary, options: [.sortedKeys, .withoutEscapingSlashes])

        data.append(entry ?? Data("{}".utf8))

      case .unreadable(let raw):
        data.append(raw)
      }
    }

    data.append(contentsOf: Array("]}".utf8))

    return data
  }
}

/// Finds where JSON values start and end, without reading what they mean. The catalog uses it to
/// keep an entry's exact bytes. It balances brackets and skips strings, and the decoder that reads
/// each slice does the validating.
///
/// An object that repeats a key is refused. Foundation keeps the last of two equal keys, and another
/// reader may keep the first, so one entry could carry two meanings and a rewrite would drop one.
enum RawJSON {
  static func members(of bytes: [UInt8]) -> [String: Range<Int>]? {
    var index = skipSpace(bytes, 0)

    guard index < bytes.count, bytes[index] == UInt8(ascii: "{") else { return nil }

    index += 1

    var members: [String: Range<Int>] = [:]

    while true {
      index = skipSpace(bytes, index)

      guard index < bytes.count else { return nil }

      if bytes[index] == UInt8(ascii: "}") { return members }

      if bytes[index] == UInt8(ascii: ",") {
        index += 1
        continue
      }

      guard bytes[index] == UInt8(ascii: "\""), let keyEnd = end(of: bytes, at: index),
        let key = try? JSONSerialization.jsonObject(
          with: Data(bytes[index..<keyEnd]), options: .fragmentsAllowed) as? String
      else { return nil }

      index = skipSpace(bytes, keyEnd)

      guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }

      index = skipSpace(bytes, index + 1)

      guard let valueEnd = end(of: bytes, at: index) else { return nil }

      guard members.updateValue(index..<valueEnd, forKey: key) == nil else { return nil }

      index = valueEnd
    }
  }

  static func elements(of range: Range<Int>, in bytes: [UInt8]) -> [Range<Int>]? {
    guard bytes[range.lowerBound] == UInt8(ascii: "[") else { return nil }

    var index = range.lowerBound + 1
    var elements: [Range<Int>] = []

    while true {
      index = skipSpace(bytes, index)

      guard index < range.upperBound else { return nil }

      if bytes[index] == UInt8(ascii: "]") { return elements }

      if bytes[index] == UInt8(ascii: ",") {
        index += 1
        continue
      }

      guard let valueEnd = end(of: bytes, at: index) else { return nil }

      elements.append(index..<valueEnd)
      index = valueEnd
    }
  }

  private static func skipSpace(_ bytes: [UInt8], _ start: Int) -> Int {
    var index = start

    while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }

    return index
  }

  /// The index one past the value that starts at `start`.
  private static func end(of bytes: [UInt8], at start: Int) -> Int? {
    guard start < bytes.count else { return nil }

    switch bytes[start] {
    case UInt8(ascii: "\""):
      return endOfString(bytes, start)

    case UInt8(ascii: "{"), UInt8(ascii: "["):
      var depth = 0
      var index = start

      while index < bytes.count {
        switch bytes[index] {
        case UInt8(ascii: "\""):
          guard let next = endOfString(bytes, index) else { return nil }

          index = next
          continue

        case UInt8(ascii: "{"), UInt8(ascii: "["):
          depth += 1

        case UInt8(ascii: "}"), UInt8(ascii: "]"):
          depth -= 1

          if depth == 0 { return index + 1 }

        default:
          break
        }

        index += 1
      }

      return nil

    default:
      var index = start

      while index < bytes.count, ![0x2C, 0x5D, 0x7D, 0x20, 0x09, 0x0A, 0x0D].contains(bytes[index])
      {
        index += 1
      }

      return index > start ? index : nil
    }
  }

  private static func endOfString(_ bytes: [UInt8], _ start: Int) -> Int? {
    var index = start + 1

    while index < bytes.count {
      switch bytes[index] {
      case UInt8(ascii: "\\"):
        index += 2

      case UInt8(ascii: "\""):
        return index + 1

      default:
        index += 1
      }
    }

    return nil
  }
}
