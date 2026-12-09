import Foundation
import ListWire

/// One rule list the user imported. The catalog keeps the source bytes in a file of their own, so a
/// list can be compiled again, and keeps this record in the catalog file.
public struct ContentBlockingSource: Equatable, Sendable, Identifiable {
  /// The kind of a list imported once. A subscription's kind is `ContentBlockingSubscription.kind`.
  public static let kind = "webkit-json"

  public let id: UUID
  public var name: String

  /// The SHA-256 of the source bytes, in lowercase hexadecimal.
  public let hash: String
  public let byteCount: Int
  public let ruleCount: Int

  /// When the list was added, in seconds since 1970.
  public let added: Int

  /// Set for a source that refreshes from a web address. The hash, byte count, and rule count
  /// then describe the accepted version.
  public var subscription: ContentBlockingSubscription?

  /// Set for a source made from filter text. The hash, byte count, and rule count then describe
  /// the converted rules, and this names the text they came from.
  public var conversion: ContentBlockingConversion?

  public init(
    id: UUID, name: String, hash: String, byteCount: Int, ruleCount: Int, added: Int,
    subscription: ContentBlockingSubscription? = nil,
    conversion: ContentBlockingConversion? = nil
  ) {
    self.id = id
    self.name = name
    self.hash = hash
    self.byteCount = byteCount
    self.ruleCount = ruleCount
    self.added = added
    self.subscription = subscription
    self.conversion = conversion
  }

  /// The bytes the source takes in the catalog's folder toward the bound on the total: the rules,
  /// and the text they came from with the report of its conversion. The record does not hold the
  /// report's length, so a report counts at the longest one the converter may write.
  public var storedBytes: Int {
    guard let conversion else { return byteCount }

    return byteCount + conversion.textBytes + ListProtocol.maxReportBytes
  }

  /// The source with a newly accepted version in place of this one. The id, name, and the time it
  /// was added stay.
  public func accepting(
    _ validated: ValidatedRuleList, subscription: ContentBlockingSubscription?,
    conversion: ContentBlockingConversion? = nil
  ) -> ContentBlockingSource {
    ContentBlockingSource(
      id: id, name: name, hash: validated.hash, byteCount: validated.byteCount,
      ruleCount: validated.ruleCount, added: added, subscription: subscription,
      conversion: conversion)
  }

  /// The name WebKit stores the compiled list under. It carries a prefix of the content hash, so
  /// the compiled list of one set of bytes is found again after a relaunch and never mistaken for
  /// the compiled list of other bytes. The format number does the same for the text compiled from the
  /// bytes.
  public var compiledIdentifier: String {
    "\(id.uuidString.lowercased())-\(hash.prefix(16))-f\(ContentBlockingRules.compileFormat)"
  }

  /// The name of the file that holds the source bytes, inside the catalog's folder for them. A
  /// subscription's file carries the hash, so a replacement is staged beside the accepted version
  /// and never over it.
  public var sourceFileName: String {
    guard subscription != nil || conversion != nil else {
      return "\(id.uuidString.lowercased()).json"
    }

    return "\(id.uuidString.lowercased())-\(hash.prefix(16)).json"
  }

  /// The names of the files that hold the accepted filter text and the report of its conversion.
  /// The text carries its hash. The report carries the converter's revision too, since a new
  /// converter makes a new report from the same text.
  public static func textFileName(id: UUID, textHash: String) -> String {
    "\(id.uuidString.lowercased())-\(textHash.prefix(16)).txt"
  }

  public static func reportFileName(id: UUID, textHash: String, converter: Int) -> String {
    "\(id.uuidString.lowercased())-\(textHash.prefix(16))-c\(converter).report"
  }

  public var textFileName: String? {
    conversion.map { Self.textFileName(id: id, textHash: $0.textHash) }
  }

  public var reportFileName: String? {
    conversion.map {
      Self.reportFileName(id: id, textHash: $0.textHash, converter: $0.converter)
    }
  }

  /// Every file in the catalog's folder for sources that this source needs.
  public var fileNames: [String] {
    [sourceFileName] + [textFileName, reportFileName].compactMap { $0 }
  }

  static let keys: Set<String> = ["added", "bytes", "hash", "id", "kind", "name", "rules"]

  var kind: String {
    switch (subscription != nil, conversion != nil) {
    case (false, false): return Self.kind
    case (true, false): return ContentBlockingSubscription.kind
    case (false, true): return ContentBlockingConversion.importKind
    case (true, true): return ContentBlockingConversion.subscriptionKind
    }
  }

  var dictionary: [String: Any] {
    var entry: [String: Any] = [
      "added": added, "bytes": byteCount, "hash": hash, "id": id.uuidString.lowercased(),
      "kind": kind, "name": name, "rules": ruleCount,
    ]

    if let subscription { entry.merge(subscription.dictionary) { current, _ in current } }

    if let conversion { entry["conversion"] = conversion.dictionary }

    return entry
  }

  /// Reads one entry. An entry with any key this build does not know, or any value it does not
  /// accept, is not read at all, so the build never acts on part of an entry.
  init?(entry: [String: Any]) {
    let kind = entry["kind"] as? String

    let subscribed = Self.keys.union(ContentBlockingSubscription.extraKeys)

    guard
      (kind == Self.kind && Set(entry.keys) == Self.keys)
        || (kind == ContentBlockingSubscription.kind && Set(entry.keys) == subscribed)
        || (kind == ContentBlockingConversion.importKind
          && Set(entry.keys) == Self.keys.union(["conversion"]))
        || (kind == ContentBlockingConversion.subscriptionKind
          && Set(entry.keys) == subscribed.union(["conversion"])),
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

    var subscription: ContentBlockingSubscription?

    var conversion: ContentBlockingConversion?

    if kind == ContentBlockingSubscription.kind
      || kind == ContentBlockingConversion.subscriptionKind
    {
      guard let read = ContentBlockingSubscription(entry: entry) else { return nil }

      subscription = read
    }

    if kind == ContentBlockingConversion.importKind
      || kind == ContentBlockingConversion.subscriptionKind
    {
      guard let read = ContentBlockingConversion(entry: entry["conversion"]) else { return nil }

      conversion = read
    }

    self.init(
      id: id, name: name, hash: hash, byteCount: byteCount, ruleCount: ruleCount, added: added,
      subscription: subscription, conversion: conversion)
  }
}
