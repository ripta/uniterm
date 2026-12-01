import Foundation

/// A value a page's script returned, once it has crossed into Swift. It holds only what both
/// serializations can write. A JavaScript `undefined` and `null` are both `null`, an object's keys
/// are always strings, and a number is a finite double.
public indirect enum ResultValue: Sendable, Equatable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([ResultValue])
  case object([String: ResultValue])
}

/// The two text forms a result is kept in, and the bounds both enforce.
///
/// A script reads Janet data notation, which its own `parse` reads without evaluating anything. An
/// exec driver reads JSON with its own parser. Both forms write the same mapping from a JavaScript
/// value: object keys are strings, `null` is `:null` in Janet and `null` in JSON, NaN and the
/// infinities are the strings `"NaN"`, `"Infinity"`, and `"-Infinity"`, and a Date is an ISO 8601
/// string in UTC.
///
/// A result is refused before it is kept when it nests past `maxDepth` or its text passes the byte
/// cap. The writer stops at the cap, so a result far past it costs no more than the cap.
public enum ResultText {
  public enum Failure: Error, Equatable, Sendable {
    case tooDeep
    case tooLarge
  }

  /// How deep a result may nest, for both forms.
  public static let maxDepth = 32

  public static func write(
    _ value: ResultValue, as kind: AppletCallerKind, maxBytes: Int
  ) throws(Failure) -> Data {
    var out = Data()

    out.reserveCapacity(min(maxBytes, 4096))

    switch kind {
    case .script: try janet(value, depth: 0, into: &out, limit: maxBytes)
    case .driver: try json(value, depth: 0, into: &out, limit: maxBytes)
    }

    return out
  }

  // MARK: Numbers

  /// A finite double in the fewest digits that read back as the same value. A whole number below
  /// 2^53 has no fraction. Negative zero keeps its sign.
  static func number(_ value: Double) -> String {
    if value == 0 { return value.sign == .minus ? "-0.0" : "0" }

    if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
      return String(Int64(value))
    }

    return "\(value)"
  }

  static func nonFinite(_ value: Double) -> String? {
    if value.isNaN { return "NaN" }

    if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }

    return nil
  }

  // MARK: Janet data notation

  private static func janet(
    _ value: ResultValue, depth: Int, into out: inout Data, limit: Int
  ) throws(Failure) {
    guard depth <= maxDepth else { throw .tooDeep }
    guard out.count <= limit else { throw .tooLarge }

    switch value {
    case .null:
      out.append(contentsOf: ":null".utf8)

    case .bool(let flag):
      out.append(contentsOf: (flag ? "true" : "false").utf8)

    case .number(let number):
      if let word = nonFinite(number) {
        janetString(word, into: &out)
      } else {
        out.append(contentsOf: Self.number(number).utf8)
      }

    case .string(let text):
      janetString(text, into: &out)

    case .array(let items):
      out.append(UInt8(ascii: "["))

      for (index, item) in items.enumerated() {
        if index > 0 { out.append(UInt8(ascii: " ")) }

        try janet(item, depth: depth + 1, into: &out, limit: limit)
      }

      out.append(UInt8(ascii: "]"))

    case .object(let fields):
      out.append(UInt8(ascii: "{"))

      for (index, key) in fields.keys.sorted().enumerated() {
        if index > 0 { out.append(UInt8(ascii: " ")) }

        janetString(key, into: &out)
        out.append(UInt8(ascii: " "))

        try janet(fields[key] ?? .null, depth: depth + 1, into: &out, limit: limit)
      }

      out.append(UInt8(ascii: "}"))
    }

    guard out.count <= limit else { throw .tooLarge }
  }

  /// The Janet string literal for `text`, for a caller that embeds a result in a script.
  public static func janetStringLiteral(_ text: String, into out: inout Data) {
    janetString(text, into: &out)
  }

  /// A Janet string literal. Janet reads a string as bytes, so any text is written as itself except
  /// the quote, the backslash, and the control bytes, which take an escape the reader reverses.
  static func janetString(_ text: String, into out: inout Data) {
    out.append(UInt8(ascii: "\""))

    for byte in text.utf8 {
      switch byte {
      case UInt8(ascii: "\""): out.append(contentsOf: [0x5C, 0x22])
      case UInt8(ascii: "\\"): out.append(contentsOf: [0x5C, 0x5C])
      case 0x0A: out.append(contentsOf: [0x5C, UInt8(ascii: "n")])
      case 0x0D: out.append(contentsOf: [0x5C, UInt8(ascii: "r")])
      case 0x09: out.append(contentsOf: [0x5C, UInt8(ascii: "t")])

      case 0..<0x20, 0x7F:
        out.append(contentsOf: [0x5C, UInt8(ascii: "x")])
        out.append(contentsOf: String(format: "%02x", byte).utf8)

      default:
        out.append(byte)
      }
    }

    out.append(UInt8(ascii: "\""))
  }

  // MARK: JSON

  private static func json(
    _ value: ResultValue, depth: Int, into out: inout Data, limit: Int
  ) throws(Failure) {
    guard depth <= maxDepth else { throw .tooDeep }
    guard out.count <= limit else { throw .tooLarge }

    switch value {
    case .null:
      out.append(contentsOf: "null".utf8)

    case .bool(let flag):
      out.append(contentsOf: (flag ? "true" : "false").utf8)

    case .number(let number):
      if let word = nonFinite(number) {
        jsonString(word, into: &out)
      } else if number == 0 && number.sign == .minus {
        out.append(contentsOf: "-0.0".utf8)
      } else {
        out.append(contentsOf: Self.number(number).utf8)
      }

    case .string(let text):
      jsonString(text, into: &out)

    case .array(let items):
      out.append(UInt8(ascii: "["))

      for (index, item) in items.enumerated() {
        if index > 0 { out.append(UInt8(ascii: ",")) }

        try json(item, depth: depth + 1, into: &out, limit: limit)
      }

      out.append(UInt8(ascii: "]"))

    case .object(let fields):
      out.append(UInt8(ascii: "{"))

      for (index, key) in fields.keys.sorted().enumerated() {
        if index > 0 { out.append(UInt8(ascii: ",")) }

        jsonString(key, into: &out)
        out.append(UInt8(ascii: ":"))

        try json(fields[key] ?? .null, depth: depth + 1, into: &out, limit: limit)
      }

      out.append(UInt8(ascii: "}"))
    }

    guard out.count <= limit else { throw .tooLarge }
  }

  static func jsonString(_ text: String, into out: inout Data) {
    out.append(UInt8(ascii: "\""))

    for byte in text.utf8 {
      switch byte {
      case UInt8(ascii: "\""): out.append(contentsOf: [0x5C, 0x22])
      case UInt8(ascii: "\\"): out.append(contentsOf: [0x5C, 0x5C])
      case 0x0A: out.append(contentsOf: [0x5C, UInt8(ascii: "n")])
      case 0x0D: out.append(contentsOf: [0x5C, UInt8(ascii: "r")])
      case 0x09: out.append(contentsOf: [0x5C, UInt8(ascii: "t")])

      case 0..<0x20, 0x7F:
        out.append(contentsOf: "\\u00".utf8)
        out.append(contentsOf: String(format: "%02x", byte).utf8)

      default:
        out.append(byte)
      }
    }

    out.append(UInt8(ascii: "\""))
  }
}
