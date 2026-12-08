import Foundation

extension String {
  /// The longest prefix that holds at most `limit` UTF-8 bytes and ends on a scalar boundary. The
  /// walk stops at the limit, so its cost grows with the limit and not with the string.
  public func scalarPrefix(utf8Bytes limit: Int) -> Substring {
    guard utf8.count > limit else { return self[...] }

    var used = 0
    var end = unicodeScalars.startIndex

    for scalar in unicodeScalars {
      let width = UTF8.width(scalar)

      guard used + width <= limit else { break }

      used += width
      end = unicodeScalars.index(after: end)
    }

    return Substring(unicodeScalars[..<end])
  }
}

/// A value converted to JSON under a source-byte budget, and how many bytes the budget cut.
public struct BudgetedJSON: Sendable, Equatable {
  public let value: JSONValue

  /// Source bytes left out: string, key, and data bytes past the budget.
  public let cutBytes: Int
}

/// Encodes any `Encodable` into a JSON value that holds at most `budget` source bytes.
///
/// Each string, key, and byte of data takes its length from the budget, and each element takes
/// one. Once the budget is spent the encoder builds nothing more. It only counts what it skips,
/// so memory stays within the budget and the result says exactly how much was cut. Data is written
/// as base64, as `JSONEncoder` writes it, and counts as the base64 text it would make.
enum BudgetedJSONEncoder {
  static func encode<Value: Encodable>(_ value: Value, budget: Int) throws -> BudgetedJSON {
    let sink = Sink(budget: budget)
    let root = Node()

    try Node.encode(value, into: root, sink: sink)

    return BudgetedJSON(value: root.json(), cutBytes: sink.cut)
  }

  fileprivate final class Sink {
    var budget: Int
    var cut = 0

    init(budget: Int) {
      self.budget = budget
    }

    var isSpent: Bool { budget <= 0 }

    /// Takes a string's bytes from the budget, and returns the part that fits.
    func take(_ text: String) -> String {
      let kept = text.scalarPrefix(utf8Bytes: max(budget, 0))

      budget -= kept.utf8.count
      cut += text.utf8.count - kept.utf8.count

      return String(kept)
    }

    /// Takes one element's place. False when the budget is spent, and the element is skipped.
    func admit() -> Bool {
      guard budget > 0 else { return false }

      budget -= 1

      return true
    }
  }

  fileprivate final class Node {
    enum Kind {
      case leaf(JSONValue)
      case object
      case array
    }

    var kind = Kind.leaf(.null)
    var fields: [String: Node] = [:]
    var items: [Node] = []

    func json() -> JSONValue {
      switch kind {
      case .leaf(let value): return value
      case .object: return .object(fields.mapValues { $0.json() })
      case .array: return .array(items.map { $0.json() })
      }
    }

    static func encode<Value: Encodable>(_ value: Value, into node: Node, sink: Sink) throws {
      if let data = value as? Data {
        node.kind = .leaf(.string(base64(data, sink: sink)))
      } else {
        try value.encode(to: NodeEncoder(node: node, sink: sink, codingPath: []))
      }
    }

    private static func base64(_ data: Data, sink: Sink) -> String {
      let room = max(sink.budget, 0) / 4 * 3
      let kept = data.prefix(room)

      sink.budget -= length(ofBase64: kept.count)
      sink.cut += length(ofBase64: data.count) - length(ofBase64: kept.count)

      return kept.base64EncodedString()
    }

    private static func length(ofBase64 count: Int) -> Int { (count + 2) / 3 * 4 }
  }

  private struct NodeEncoder: Encoder {
    let node: Node
    let sink: Sink
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
      node.kind = .object

      return KeyedEncodingContainer(KeyedContainer<Key>(node: node, sink: sink))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
      node.kind = .array

      return UnkeyedContainer(node: node, sink: sink)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
      SingleContainer(node: node, sink: sink)
    }
  }

  private struct SingleContainer: SingleValueEncodingContainer {
    let node: Node
    let sink: Sink
    var codingPath: [any CodingKey] { [] }

    func encodeNil() throws { node.kind = .leaf(.null) }
    func encode(_ value: Bool) throws { node.kind = .leaf(.bool(value)) }
    func encode(_ value: String) throws { node.kind = .leaf(.string(sink.take(value))) }
    func encode(_ value: Double) throws { node.kind = .leaf(.number(value)) }
    func encode(_ value: Float) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: Int) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: Int8) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: Int16) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: Int32) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: Int64) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: UInt) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: UInt8) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: UInt16) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: UInt32) throws { node.kind = .leaf(.number(Double(value))) }
    func encode(_ value: UInt64) throws { node.kind = .leaf(.number(Double(value))) }

    func encode<T: Encodable>(_ value: T) throws {
      try Node.encode(value, into: node, sink: sink)
    }
  }

  private struct UnkeyedContainer: UnkeyedEncodingContainer {
    let node: Node
    let sink: Sink
    var codingPath: [any CodingKey] { [] }
    var count: Int { node.items.count + skipped }

    private var skipped = 0

    init(node: Node, sink: Sink) {
      self.node = node
      self.sink = sink
    }

    /// The node an element writes into. A skipped element writes into a node nothing keeps, so
    /// it costs a pass over its own value and no memory.
    private mutating func next() -> Node {
      let child = Node()

      if sink.admit() {
        node.items.append(child)
      } else {
        skipped += 1
      }

      return child
    }

    mutating func encodeNil() throws { next().kind = .leaf(.null) }
    mutating func encode(_ value: Bool) throws { next().kind = .leaf(.bool(value)) }
    mutating func encode(_ value: String) throws {
      let child = next()

      child.kind = .leaf(.string(sink.take(value)))
    }
    mutating func encode(_ value: Double) throws { next().kind = .leaf(.number(value)) }
    mutating func encode(_ value: Float) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: Int) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: Int8) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: Int16) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: Int32) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: Int64) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: UInt) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: UInt8) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: UInt16) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: UInt32) throws { next().kind = .leaf(.number(Double(value))) }
    mutating func encode(_ value: UInt64) throws { next().kind = .leaf(.number(Double(value))) }

    mutating func encode<T: Encodable>(_ value: T) throws {
      try Node.encode(value, into: next(), sink: sink)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type)
      -> KeyedEncodingContainer<NestedKey>
    {
      let child = next()

      child.kind = .object

      return KeyedEncodingContainer(KeyedContainer<NestedKey>(node: child, sink: sink))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
      let child = next()

      child.kind = .array

      return UnkeyedContainer(node: child, sink: sink)
    }

    mutating func superEncoder() -> any Encoder {
      NodeEncoder(node: next(), sink: sink, codingPath: [])
    }
  }

  private struct KeyedContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let node: Node
    let sink: Sink
    var codingPath: [any CodingKey] { [] }

    /// The node a key writes into. Its key takes its bytes from the budget. A key past the
    /// budget is counted and written into a node nothing keeps.
    private func child(for key: Key) -> Node {
      let child = Node()

      guard sink.admit() else {
        sink.cut += key.stringValue.utf8.count

        return child
      }

      node.fields[sink.take(key.stringValue)] = child

      return child
    }

    func encodeNil(forKey key: Key) throws { child(for: key).kind = .leaf(.null) }
    func encode(_ value: Bool, forKey key: Key) throws {
      child(for: key).kind = .leaf(.bool(value))
    }
    func encode(_ value: String, forKey key: Key) throws {
      let child = child(for: key)

      child.kind = .leaf(.string(sink.take(value)))
    }
    func encode(_ value: Double, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(value))
    }
    func encode(_ value: Float, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: Int, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: Int8, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: Int16, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: Int32, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: Int64, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: UInt, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: UInt8, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: UInt16, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: UInt32, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }
    func encode(_ value: UInt64, forKey key: Key) throws {
      child(for: key).kind = .leaf(.number(Double(value)))
    }

    func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
      try Node.encode(value, into: child(for: key), sink: sink)
    }

    func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type, forKey key: Key)
      -> KeyedEncodingContainer<NestedKey>
    {
      let child = child(for: key)

      child.kind = .object

      return KeyedEncodingContainer(KeyedContainer<NestedKey>(node: child, sink: sink))
    }

    func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
      let child = child(for: key)

      child.kind = .array

      return UnkeyedContainer(node: child, sink: sink)
    }

    func superEncoder() -> any Encoder {
      NodeEncoder(node: Node(), sink: sink, codingPath: [])
    }

    func superEncoder(forKey key: Key) -> any Encoder {
      NodeEncoder(node: child(for: key), sink: sink, codingPath: [])
    }
  }
}
