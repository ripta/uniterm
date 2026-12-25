import Foundation

/// A message from uniterm. Each case is one framed message. A request's number is uniterm's own,
/// and each of its replies carries it.
public enum LookupAppMessage: Equatable, Sendable {
  case hello(version: UInt16)
  case info(request: UInt64, path: LookupPath)

  /// Lists a folder through one open of it. `folder` comes first, then the names in batches, and
  /// `listed` ends them.
  case list(request: UInt64, listing: LookupListing, path: LookupPath)

  /// Watches until `stop` names the same request. `watching` or `failed` answers the setup.
  case watch(request: UInt64, target: LookupWatchTarget, path: LookupPath)

  case stop(request: UInt64)
  case makeBookmark(request: UInt64, path: LookupPath)
  case resolveBookmark(request: UInt64, bookmark: Data)

  /// Opens a regular file for reading. The reply passes the open file.
  case open(request: UInt64, path: LookupPath)

  /// Nobody wants the request's answer any more. A request not yet answered is then answered
  /// `withdrawn`, once its call has returned, and one already answered is left alone.
  case withdraw(request: UInt64)

  /// A held listing may read its entries.
  case proceed(request: UInt64)

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .info: return 2
    case .list: return 3
    case .watch: return 4
    case .stop: return 5
    case .makeBookmark: return 6
    case .resolveBookmark: return 7
    case .open: return 8
    case .withdraw: return 9
    case .proceed: return 10
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version):
      body.put(version)

    case .list(let request, let listing, let path):
      body.put(request)
      body.put(listing.rawValue)
      body.put(path: path)

    case .info(let request, let path), .makeBookmark(let request, let path),
      .open(let request, let path):
      body.put(request)
      body.put(path: path)

    case .watch(let request, let target, let path):
      body.put(request)
      body.put(target.rawValue)
      body.put(path: path)

    case .stop(let request), .withdraw(let request), .proceed(let request):
      body.put(request)

    case .resolveBookmark(let request, let bookmark):
      body.put(request)
      body.put(bytes: bookmark)
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  /// The most body bytes a frame of `type` may declare. The helper checks this before it allocates
  /// the body.
  public static func bodyLimit(type: UInt8) -> Int {
    LookupProtocol.maxRequestBody
  }

  public static func decode(type: UInt8, body: Data) throws -> LookupAppMessage {
    var reader = ByteReader(body)
    let message: LookupAppMessage

    switch type {
    case 1:
      let version = try reader.u16()

      // A hello of another version may hold more than this build knows. It is still a mismatch,
      // and not a malformed message.
      if version != LookupProtocol.version { return .hello(version: version) }

      message = .hello(version: version)

    case 2:
      message = .info(request: try reader.u64(), path: try reader.path())

    case 3:
      let request = try reader.u64()

      guard let listing = LookupListing(rawValue: try reader.u8()) else {
        throw WireError.badValue("an unknown kind of listing")
      }

      message = .list(request: request, listing: listing, path: try reader.path())

    case 4:
      let request = try reader.u64()

      guard let target = LookupWatchTarget(rawValue: try reader.u8()) else {
        throw WireError.badValue("an unknown watch target")
      }

      message = .watch(request: request, target: target, path: try reader.path())

    case 5:
      message = .stop(request: try reader.u64())

    case 6:
      message = .makeBookmark(request: try reader.u64(), path: try reader.path())

    case 7:
      message = .resolveBookmark(
        request: try reader.u64(),
        bookmark: try reader.bytes(limit: LookupProtocol.maxBookmarkBytes))

    case 8:
      message = .open(request: try reader.u64(), path: try reader.path())

    case 9:
      message = .withdraw(request: try reader.u64())

    case 10:
      message = .proceed(request: try reader.u64())

    default:
      throw WireError.unknownType(type)
    }

    try reader.finished()

    return message
  }
}
