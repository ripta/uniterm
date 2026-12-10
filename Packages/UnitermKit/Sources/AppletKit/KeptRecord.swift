import Foundation

/// A tab's saved record as the layout file holds it, encoded.
///
/// The tree is rebuilt only when the record the tab holds stops matching the one it was built from,
/// so a change check copies a tree and encodes nothing. A tab restored from a file and never loaded
/// keeps the tree it was read from, whatever the build wrote into it.
public struct KeptRecord<Record: Codable & Equatable & Sendable>: Sendable {
  /// The record as a tree.
  public private(set) var tree: JSONValue

  private var record: Record

  /// A record that holds no tree yet. It is encoded now.
  public init(_ record: Record) {
    self.record = record
    tree = Self.encode(record)
  }

  /// A record read from a layout file, with the tree it was read from.
  public init(record: Record, tree: JSONValue) {
    self.record = record
    self.tree = tree
  }

  /// Brings the kept record up to date with `current`. True when it changed, so the viewer moves its
  /// revision.
  public mutating func sync(to current: Record) -> Bool {
    guard current != record else { return false }

    record = current
    tree = Self.encode(current)

    return true
  }

  /// The record as a tree. The fields are plain values, so a failure is a programming error, and
  /// the fallback holds no fields so the layout still saves.
  public static func encode(_ record: Record) -> JSONValue {
    if let tree = try? JSONValue(encoding: record) { return tree }

    assertionFailure("a viewer record failed to encode")

    return .object([:])
  }
}
