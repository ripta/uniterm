import AppletKit
import Foundation

/// What the Pane Inspector draws for one value, and how many source bytes the cap cut from it.
struct InspectedText: Equatable, Sendable {
  var text: String
  var cutBytes: Int = 0
}

/// Turns raw values into the text the Pane Inspector draws and copies.
///
/// Every value is untrusted. A program may have set it. The drawn text escapes each control,
/// bidirectional, and default-ignorable scalar through `LaunchApprovalText.escaped`, so one escape
/// set serves every window that shows program text. The escape drops no scalar, so the drawn text
/// maps back to the exact value. Only the cap shortens a value, and the result says by how much.
///
/// The cap counts the value's source bytes: the UTF-8 length of each string and key, and the
/// bytes of verbatim data. It cuts on a scalar boundary before escaping, so an escape is never
/// split and the work grows with the cap and not with the value.
enum InspectorText {
  /// The most source bytes of one field the panel encodes, escapes, and draws.
  static let cap = 256 * 1024

  /// How many verbatim bytes one hex line holds.
  private static let hexLine = 16

  // MARK: Plain text

  static func plain(_ text: String, cap: Int = cap) -> InspectedText {
    let kept = prefix(of: text, utf8Bytes: cap)

    return InspectedText(
      text: LaunchApprovalText.escaped(String(kept)), cutBytes: text.utf8.count - kept.utf8.count)
  }

  /// The longest prefix that holds at most `utf8Bytes` bytes and ends on a scalar boundary.
  static func prefix(of text: String, utf8Bytes limit: Int) -> Substring {
    text.scalarPrefix(utf8Bytes: limit)
  }

  // MARK: Bytes

  /// Verbatim bytes as UTF-8 text when they are, and as hex when they are not. The kind is judged
  /// on the bytes the cap keeps, so a long value costs no more than the cap.
  static func bytes(_ data: Data, cap: Int = cap) -> InspectedText {
    let kept = data.prefix(cap)
    let cut = data.count - kept.count

    if let text = utf8Text(of: kept, cut: cut > 0) {
      return InspectedText(text: LaunchApprovalText.escaped(text), cutBytes: cut)
    }

    return InspectedText(text: hex(kept), cutBytes: cut)
  }

  /// The text of the bytes, or nil when they are not UTF-8. A cap that cut inside a scalar leaves
  /// up to three bytes of an unfinished one at the end, which do not make the data binary.
  private static func utf8Text(of data: Data, cut: Bool) -> String? {
    if let text = String(data: data, encoding: .utf8) { return text }

    guard cut else { return nil }

    for drop in 1...3 where data.count >= drop {
      if let text = String(data: data.dropLast(drop), encoding: .utf8) { return text }
    }

    return nil
  }

  private static let hexDigits = Array("0123456789abcdef".utf8)

  /// Lowercase hex pairs, sixteen to a line. It reads each byte once and calls nothing per byte.
  static func hex(_ data: some Collection<UInt8>) -> String {
    var bytes: [UInt8] = []

    bytes.reserveCapacity(data.count * 3)

    for (index, byte) in data.enumerated() {
      if index > 0 { bytes.append(index % hexLine == 0 ? 0x0A : 0x20) }

      bytes.append(hexDigits[Int(byte >> 4)])
      bytes.append(hexDigits[Int(byte & 0x0F)])
    }

    return String(decoding: bytes, as: UTF8.self)
  }

  /// What Copy puts on the pasteboard for verbatim bytes: the text when they are UTF-8, and the
  /// hex the panel shows when they are not. Both are the whole value, never the capped one.
  static func copyText(of data: Data) -> String {
    String(data: data, encoding: .utf8) ?? hex(data)
  }

  // MARK: JSON

  /// A JSON value, indented, with each key and string value escaped once. The shared helper
  /// escapes the backslash and every unsafe scalar. It has no quote escape, so `quoted` adds one
  /// on top of it, and a quote or a backslash a program wrote cannot read as a delimiter. Object
  /// keys come out sorted.
  static func json(_ value: JSONValue, cap: Int = cap) -> InspectedText {
    var drawing = JSONDrawing(budget: cap)

    drawing.draw(value, depth: 0)

    return InspectedText(text: drawing.output, cutBytes: drawing.cut)
  }

  /// A string as a JSON string literal, escaped. A backslash the program wrote shows doubled, and
  /// a quote it wrote shows as a backslash and a quote, so the panel's own escapes read apart.
  static func quoted(_ text: String) -> String {
    let escaped = LaunchApprovalText.escaped(text).replacingOccurrences(of: "\"", with: "\\\"")

    return "\"" + escaped + "\""
  }

  /// The pretty-printed JSON of the whole value, for Copy. It is raw and uncapped.
  static func copyText(of value: JSONValue) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    guard let data = try? encoder.encode(value) else { return "" }

    return String(decoding: data, as: UTF8.self)
  }

  /// The `limit` smallest strings of `keys`, in order. It keeps a heap of at most `limit` strings,
  /// so sorting a wide object costs n log limit and never n log n.
  static func smallest(_ limit: Int, of keys: Dictionary<String, JSONValue>.Keys) -> [String] {
    guard limit > 0 else { return [] }

    guard keys.count > limit else { return keys.sorted() }

    var heap: [String] = []

    func siftUp(_ start: Int) {
      var child = start

      while child > 0, heap[(child - 1) / 2] < heap[child] {
        heap.swapAt(child, (child - 1) / 2)
        child = (child - 1) / 2
      }
    }

    func siftDown() {
      var parent = 0

      while true {
        var largest = parent

        for child in [2 * parent + 1, 2 * parent + 2]
        where child < heap.count && heap[largest] < heap[child] {
          largest = child
        }

        guard largest != parent else { return }

        heap.swapAt(parent, largest)
        parent = largest
      }
    }

    for key in keys {
      if heap.count < limit {
        heap.append(key)
        siftUp(heap.count - 1)
      } else if key < heap[0] {
        heap[0] = key
        siftDown()
      }
    }

    return heap.sorted()
  }

  private static func number(_ value: Double) -> String {
    if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }

    return String(value)
  }

  private struct JSONDrawing {
    var budget: Int
    var output = ""
    var cut = 0

    init(budget: Int) {
      self.budget = budget
    }

    mutating func draw(_ value: JSONValue, depth: Int) {
      switch value {
      case .null: output += "null"
      case .bool(let flag): output += flag ? "true" : "false"
      case .number(let number): output += InspectorText.number(number)
      case .string(let text):
        let drawn = string(text)
        output += drawn

      case .array(let items):
        guard !items.isEmpty else {
          output += "[]"
          return
        }

        output += "[\n"

        for (index, item) in items.enumerated() {
          guard budget > 0 else {
            cut += Self.size(of: items[index...])
            output += indent(depth + 1) + "\u{2026}\n"
            break
          }

          budget -= 1
          output += indent(depth + 1)
          draw(item, depth: depth + 1)
          output += index == items.count - 1 ? "\n" : ",\n"
        }

        output += indent(depth) + "]"

      case .object(let fields):
        guard !fields.isEmpty else {
          output += "{}"
          return
        }

        output += "{\n"

        let keys = InspectorText.smallest(max(budget, 0), of: fields.keys)
        var drawnKeys: [String] = []

        for key in keys {
          guard budget > 0 else { break }

          budget -= 1

          let drawn = string(key)

          output += drawnKeys.isEmpty ? "" : ",\n"
          output += indent(depth + 1) + drawn + ": "
          draw(fields[key]!, depth: depth + 1)
          drawnKeys.append(key)
        }

        output += "\n"

        if drawnKeys.count < fields.count {
          cut += Self.size(ofFields: fields, except: drawnKeys)
          output += indent(depth + 1) + "\u{2026}\n"
        }

        output += indent(depth) + "}"
      }
    }

    private mutating func string(_ text: String) -> String {
      let kept = InspectorText.prefix(of: text, utf8Bytes: max(budget, 0))

      budget -= kept.utf8.count
      cut += text.utf8.count - kept.utf8.count

      return InspectorText.quoted(String(kept))
    }

    private func indent(_ depth: Int) -> String {
      String(repeating: "  ", count: depth)
    }

    /// The source bytes a value holds: its strings and keys. It only counts, and draws nothing.
    static func size(of values: ArraySlice<JSONValue>) -> Int {
      values.reduce(0) { $0 + size(of: $1) }
    }

    /// The bytes of every field the drawing did not reach. It counts in one pass, and builds no
    /// array of the fields it skips.
    static func size(ofFields fields: [String: JSONValue], except drawn: [String]) -> Int {
      let kept = Set(drawn)

      return fields.reduce(0) { total, field in
        kept.contains(field.key) ? total : total + field.key.utf8.count + size(of: field.value)
      }
    }

    static func size(of value: JSONValue) -> Int {
      switch value {
      case .null, .bool, .number: return 0
      case .string(let text): return text.utf8.count
      case .array(let items): return size(of: items[...])
      case .object(let fields):
        return fields.reduce(0) { $0 + $1.key.utf8.count + size(of: $1.value) }
      }
    }
  }
}
