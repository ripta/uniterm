import Foundation

/// A message from the lookup helper. uniterm validates each one and trusts none of them.
///
/// Every request gets exactly one final reply. For a watch that reply is `watching`, or one that says
/// it was not set up.
///
/// `changed` carries the number of a `watch` request, or the watch number a listing gave.
public enum LookupHelperMessage: Equatable, Sendable {
  case hello(version: UInt16)

  /// The helper will not serve this app, and ends the connection.
  case refused(text: String)

  case info(request: UInt64, info: LookupInfo)

  /// A listing's folder is open. `realPath` is the path of the open folder, which the entries are
  /// read from, or nil when the system gives none. It comes once, before any entry. `isWatched` is
  /// true when the folder is watched under the listing's watch number.
  case folder(request: UInt64, realPath: LookupPath?, isWatched: Bool)

  case entries(request: UInt64, entries: [LookupEntry])
  case listed(request: UInt64)

  /// The watch is set up. Each `changed` of the request follows it.
  case watching(request: UInt64)
  case changed(request: UInt64)

  case bookmark(request: UInt64, bookmark: Data)
  case resolved(request: UInt64, path: LookupPath, isStale: Bool)

  /// The open file comes beside this message, one descriptor for each.
  case opened(request: UInt64)

  /// The request's last message when it could not be answered.
  case failed(request: UInt64, failure: LookupFailure)

  /// The request's last message when it was withdrawn first. Its call has returned.
  case withdrawn(request: UInt64)

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .refused: return 2
    case .info: return 3
    case .entries: return 4
    case .listed: return 5
    case .watching: return 6
    case .changed: return 7
    case .bookmark: return 8
    case .resolved: return 9
    case .opened: return 10
    case .failed: return 11
    case .withdrawn: return 12
    case .folder: return 13
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version):
      body.put(version)

    case .refused(let text):
      body.put(string: text, limit: LookupProtocol.maxTextBytes)

    case .info(let request, let info):
      body.put(request)
      body.put(info: info)

    case .entries(let request, let entries):
      body.put(request)
      body.put(UInt16(entries.count))

      for entry in entries {
        body.put(entry: entry)
      }

    case .folder(let request, let realPath, let isWatched):
      body.put(request)
      body.put(UInt8(isWatched ? 1 : 0))
      body.put(UInt8(realPath == nil ? 0 : 1))

      if let realPath { body.put(path: realPath) }

    case .listed(let request), .watching(let request), .changed(let request),
      .opened(let request), .withdrawn(let request):
      body.put(request)

    case .bookmark(let request, let bookmark):
      body.put(request)
      body.put(bytes: bookmark)

    case .resolved(let request, let path, let isStale):
      body.put(request)
      body.put(path: path)
      body.put(isStale ? UInt8(1) : UInt8(0))

    case .failed(let request, let failure):
      body.put(request)

      switch failure {
      case .posix(let code):
        body.put(UInt8(1))
        body.put(UInt32(bitPattern: code))

      case .notRegularFile(let kind):
        body.put(UInt8(2))
        body.put(UInt32(kind.rawValue))
      }
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  public static func bodyLimit(type: UInt8) -> Int {
    LookupProtocol.maxReplyBody
  }

  public static func decode(type: UInt8, body: Data) throws -> LookupHelperMessage {
    var reader = ByteReader(body)
    let message: LookupHelperMessage

    switch type {
    case 1:
      let version = try reader.u16()

      if version != LookupProtocol.version { return .hello(version: version) }

      message = .hello(version: version)

    case 2:
      message = .refused(text: try reader.string(limit: LookupProtocol.maxTextBytes))

    case 3:
      message = .info(request: try reader.u64(), info: try reader.info())

    case 4:
      let request = try reader.u64()
      let count = Int(try reader.u16())

      guard count <= LookupProtocol.maxBatchEntries else {
        throw WireError.tooLong(declared: count, limit: LookupProtocol.maxBatchEntries)
      }

      var entries: [LookupEntry] = []

      for _ in 0..<count {
        entries.append(try reader.entry())
      }

      message = .entries(request: request, entries: entries)

    case 5:
      message = .listed(request: try reader.u64())

    case 6:
      message = .watching(request: try reader.u64())

    case 7:
      message = .changed(request: try reader.u64())

    case 8:
      message = .bookmark(
        request: try reader.u64(),
        bookmark: try reader.bytes(limit: LookupProtocol.maxBookmarkBytes))

    case 9:
      message = .resolved(
        request: try reader.u64(), path: try reader.path(), isStale: try reader.flag())

    case 10:
      message = .opened(request: try reader.u64())

    case 11:
      let request = try reader.u64()
      let failure: LookupFailure

      switch try reader.u8() {
      case 1:
        failure = .posix(Int32(bitPattern: try reader.u32()))

      case 2:
        guard let value = UInt8(exactly: try reader.u32()), let kind = LookupKind(rawValue: value)
        else { throw WireError.badValue("an unknown file kind") }

        failure = .notRegularFile(kind)

      default:
        throw WireError.badValue("an unknown failure")
      }

      message = .failed(request: request, failure: failure)

    case 12:
      message = .withdrawn(request: try reader.u64())

    case 13:
      let request = try reader.u64()
      let isWatched = try reader.flag()

      message = .folder(
        request: request, realPath: try reader.flag() ? try reader.path() : nil,
        isWatched: isWatched)

    default:
      throw WireError.unknownType(type)
    }

    try reader.finished()

    return message
  }
}
