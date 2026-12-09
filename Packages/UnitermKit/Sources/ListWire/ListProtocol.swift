import Foundation
@_exported import HelperWire

/// What the protocol version and its sizes mean for both sides. A mismatch is refused before any
/// list moves.
public enum ListProtocol {
  /// The app's own pairing with the list converter in its bundle, and no program's contract. A
  /// helper left over from an older build reads as a mismatch and not as a crash on a message it
  /// does not know.
  public static let version: UInt16 = 1

  /// The converter's own revision, which the helper says in its hello. The app converts nothing
  /// itself, so it holds the number it expects and refuses a helper that names another. A test
  /// pins it to the converter's constant, so the two never move apart.
  public static let converterVersion: UInt16 = 3

  public static let socketDescriptor: Int32 = HelperChannel.socketDescriptor

  public static let mismatchText =
    "The list converter and uniterm come from different versions. Relaunch uniterm."

  /// The most bytes of filter text one request carries. It equals the browser's bound on one list,
  /// and a test pins the two together.
  public static let maxTextBytes = 8 * 1024 * 1024

  /// The most bytes of converted rules one reply carries. The browser's bound on one list is the
  /// same number, so a conversion that passes it is refused by name.
  public static let maxJSONBytes = 8 * 1024 * 1024

  /// The most bytes a conversion report may take, encoded.
  public static let maxReportBytes = 64 * 1024

  /// The largest body a message other than the text and the rules may carry.
  public static let maxControlBody = 64 * 1024

  public static let maxMessageBytes = 512

  /// What a report keeps of a filter as an example, and how many it keeps for each reason.
  public static let maxExamples = 3
  public static let maxExampleLength = 120
}

/// A request from the app. Each case is one framed message.
public enum ListAppMessage: Equatable, Sendable {
  case hello(version: UInt16, converter: UInt16)

  /// Converts the filter text. The text is untrusted, and the helper checks its size before it
  /// reads it.
  case convert(request: UInt32, text: Data)

  case ping(nonce: UInt32)

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .convert: return 2
    case .ping: return 3
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version, let converter):
      body.put(version)
      body.put(converter)

    case .convert(let request, let text):
      body.put(request)
      body.put(raw: text)

    case .ping(let nonce):
      body.put(nonce)
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  /// The most body bytes a frame of `type` may declare. The helper checks this before it allocates
  /// the body.
  public static func bodyLimit(type: UInt8) -> Int {
    type == 2 ? ListProtocol.maxTextBytes + 4 : ListProtocol.maxControlBody
  }

  public static func decode(type: UInt8, body: Data) throws -> ListAppMessage {
    var reader = ByteReader(body)

    switch type {
    case 1:
      let version = try reader.u16()
      let converter = try reader.u16()
      try reader.finished()

      return .hello(version: version, converter: converter)

    case 2:
      let request = try reader.u32()

      return .convert(request: request, text: reader.rest())

    case 3:
      let nonce = try reader.u32()
      try reader.finished()

      return .ping(nonce: nonce)

    default:
      throw WireError.unknownType(type)
    }
  }
}

/// Why a conversion did not produce a list.
public enum ListFailureKind: UInt8, Sendable, Equatable {
  /// The conversion ran and refused the list, because an exception in it cannot be bounded or
  /// because nothing in it converts.
  case rejected = 1

  /// The text or the converted list is past a bound.
  case limit = 2

  /// The text is not UTF-8.
  case unreadable = 3
}

/// A message from the helper. The app validates each one and trusts none of them.
public enum ListHelperMessage: Equatable, Sendable {
  case hello(version: UInt16, converter: UInt16)

  /// What the conversion kept and left out. It comes before the rules, and before a rejection.
  case report(request: UInt32, summary: ConversionSummary)

  /// The converted rules as WebKit JSON, and how many there are. The app checks them like any list.
  case converted(request: UInt32, ruleCount: UInt32, json: Data)

  /// The last message of a successful reply.
  case done(request: UInt32)

  case failure(request: UInt32, kind: ListFailureKind, text: String)
  case pong(nonce: UInt32)

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .report: return 2
    case .converted: return 3
    case .done: return 4
    case .failure: return 5
    case .pong: return 6
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version, let converter):
      body.put(version)
      body.put(converter)

    case .report(let request, let summary):
      body.put(request)
      body.put(raw: summary.encoded())

    case .converted(let request, let count, let json):
      body.put(request)
      body.put(count)
      body.put(raw: json)

    case .done(let request):
      body.put(request)

    case .failure(let request, let kind, let text):
      body.put(request)
      body.put(kind.rawValue)
      body.put(string: text, limit: ListProtocol.maxMessageBytes)

    case .pong(let nonce):
      body.put(nonce)
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  public static func bodyLimit(type: UInt8) -> Int {
    switch type {
    case 2: return ListProtocol.maxReportBytes + 4
    case 3: return ListProtocol.maxJSONBytes + 8
    default: return ListProtocol.maxControlBody
    }
  }

  public static func decode(type: UInt8, body: Data) throws -> ListHelperMessage {
    var reader = ByteReader(body)

    switch type {
    case 1:
      let version = try reader.u16()
      let converter = try reader.u16()
      try reader.finished()

      return .hello(version: version, converter: converter)

    case 2:
      let request = try reader.u32()

      return .report(request: request, summary: try ConversionSummary.decode(reader.rest()))

    case 3:
      let request = try reader.u32()
      let count = try reader.u32()

      return .converted(request: request, ruleCount: count, json: reader.rest())

    case 4:
      let request = try reader.u32()
      try reader.finished()

      return .done(request: request)

    case 5:
      let request = try reader.u32()

      guard let kind = ListFailureKind(rawValue: try reader.u8()) else {
        throw WireError.badValue("an unknown failure kind")
      }

      let text = try reader.string(limit: ListProtocol.maxMessageBytes)
      try reader.finished()

      return .failure(request: request, kind: kind, text: text)

    case 6:
      let nonce = try reader.u32()
      try reader.finished()

      return .pong(nonce: nonce)

    default:
      throw WireError.unknownType(type)
    }
  }

  /// What the app checks of the helper's hello. The converter number is the helper's own revision,
  /// so a helper that converts by other rules than the app expects is refused up front.
  public static func validateHello(_ message: ListHelperMessage) throws {
    guard case .hello(let version, let converter) = message else {
      throw WireError.badValue("the helper did not start with a hello")
    }

    guard version == ListProtocol.version else {
      throw WireError.versionMismatch(found: version, expected: ListProtocol.version)
    }

    guard converter == ListProtocol.converterVersion else {
      throw WireError.versionMismatch(found: converter, expected: ListProtocol.converterVersion)
    }
  }
}
