import Foundation

/// How a caller reads what an applet answers. A handle made by one kind is never read by the
/// other, since a result is kept in the form its caller reads.
public enum AppletCallerKind: Sendable, Hashable {
  /// A script run through ScriptWire. It reads Janet data notation, and a chunk is at most a
  /// script reply's room.
  case script

  /// An exec driver. It reads JSON, and a chunk's bytes reach it as a base64 string.
  case driver
}

/// An applet's answer: a JSON object, and bytes that ride beside it as named fields of that object.
///
/// `JSONValue` is also the stored form of applet descriptions, so it never holds bytes. A chunk of
/// a PNG, a PDF, or serialized text is bytes, and a text cut at a byte offset can split a UTF-8
/// sequence. The bytes sit in `bytes` under the field name they take in the reply. A script
/// receives them as an immutable string. An exec driver receives them as a base64 string, in the
/// same field.
public struct AppletReply: Sendable, Equatable {
  public var value: JSONValue
  public var bytes: [String: Data]

  public init(_ value: JSONValue, bytes: [String: Data] = [:]) {
    self.value = value
    self.bytes = bytes
  }

  /// The reply as one JSON value, each byte field a base64 string. An exec driver reads this form.
  public var flattened: JSONValue {
    guard !bytes.isEmpty, case .object(var fields) = value else { return value }

    for (name, data) in bytes { fields[name] = .string(data.base64EncodedString()) }

    return .object(fields)
  }
}
