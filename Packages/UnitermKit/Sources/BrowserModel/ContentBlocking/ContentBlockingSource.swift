import Foundation

/// One rule list the user imported. The catalog keeps the source bytes in a file of their own, so a
/// list can be compiled again, and keeps this record in the catalog file.
public struct ContentBlockingSource: Equatable, Sendable, Identifiable {
  /// The only kind this build reads.
  public static let kind = "webkit-json"

  public let id: UUID
  public var name: String

  /// The SHA-256 of the source bytes, in lowercase hexadecimal.
  public let hash: String
  public let byteCount: Int
  public let ruleCount: Int

  /// When the list was added, in seconds since 1970.
  public let added: Int

  public init(
    id: UUID, name: String, hash: String, byteCount: Int, ruleCount: Int, added: Int
  ) {
    self.id = id
    self.name = name
    self.hash = hash
    self.byteCount = byteCount
    self.ruleCount = ruleCount
    self.added = added
  }

  /// The name WebKit stores the compiled list under. It carries a prefix of the content hash, so
  /// the compiled list of one set of bytes is found again after a relaunch and never mistaken for
  /// the compiled list of other bytes. The format number does the same for the text compiled from the
  /// bytes.
  public var compiledIdentifier: String {
    "\(id.uuidString.lowercased())-\(hash.prefix(16))-f\(ContentBlockingRules.compileFormat)"
  }

  /// The name of the file that holds the source bytes, inside the catalog's folder for them.
  public var sourceFileName: String { "\(id.uuidString.lowercased()).json" }

  static let keys: Set<String> = ["added", "bytes", "hash", "id", "kind", "name", "rules"]

  var dictionary: [String: Any] {
    [
      "added": added, "bytes": byteCount, "hash": hash, "id": id.uuidString.lowercased(),
      "kind": Self.kind, "name": name, "rules": ruleCount,
    ]
  }

  /// Reads one entry. An entry with any key this build does not know, or any value it does not
  /// accept, is not read at all, so the build never acts on part of an entry.
  init?(entry: [String: Any]) {
    guard Set(entry.keys) == Self.keys, entry["kind"] as? String == Self.kind,
      let idText = entry["id"] as? String, let id = UUID(uuidString: idText),
      idText == id.uuidString.lowercased(),
      let name = entry["name"] as? String, name.count <= ContentBlockingBounds.maxNameLength,
      let hash = entry["hash"] as? String, hash.count == 64,
      hash.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
      let byteCount = entry["bytes"] as? Int,
      (1...ContentBlockingBounds.maxListBytes).contains(byteCount),
      let ruleCount = entry["rules"] as? Int,
      (1...ContentBlockingBounds.maxRules).contains(ruleCount),
      let added = entry["added"] as? Int, added >= 0
    else { return nil }

    self.init(
      id: id, name: name, hash: hash, byteCount: byteCount, ruleCount: ruleCount, added: added)
  }
}
