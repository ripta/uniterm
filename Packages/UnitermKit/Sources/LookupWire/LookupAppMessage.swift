import Foundation

/// A message from uniterm. Each case is one framed message. A request's number is uniterm's own,
/// and each of its replies carries it.
public enum LookupAppMessage: Equatable, Sendable {
  case hello(version: UInt16)
  case info(request: UInt64, path: LookupPath)

  /// Lists a folder through one open of it. `folder` comes first, then the names in batches, and
  /// `listed` ends them.
  ///
  /// With a `watch` other than 0, the open folder is watched under that number before a name is
  /// read. A later listing that names the number keeps the stream, unless the folder has moved.
  ///
  /// With `of`, the folder at the path has to be that one, or no name is read and the answer is that
  /// another folder is there.
  case list(request: UInt64, watch: UInt64, path: LookupPath, of: LookupFolderID? = nil)

  /// Watches one name in its folder, under the number `watch`, until `stop` names it. The name may
  /// be missing. `watching` or `failed` answers the setup. A number that watches already is set up
  /// anew.
  case watch(request: UInt64, watch: UInt64, path: LookupPath)

  /// Ends the watch of a number that a listing or a `watch` request gave.
  case stop(watch: UInt64)
  case makeBookmark(request: UInt64, path: LookupPath)
  case resolveBookmark(request: UInt64, bookmark: Data)

  /// Opens a regular file for reading. The reply passes the open file.
  case open(request: UInt64, path: LookupPath)

  /// Opens a regular file or a folder for reading. The reply passes the open file or folder, for a
  /// caller that reads a folder only through what the helper opened.
  case openHeld(request: UInt64, path: LookupPath)

  /// Opens a regular file for reading by its name in the folder `of`, which has to be the one at the
  /// path's parent. The file is opened through that open folder, so no other folder's file can be.
  case openMember(request: UInt64, path: LookupPath, of: LookupFolderID)

  /// Nobody wants the request's answer any more. A request not yet answered is then answered
  /// `withdrawn`, once its call has returned, and one already answered is left alone.
  case withdraw(request: UInt64)

  /// Looks at a folder and then at each of `names` in it, following nothing, as a drag of them
  /// asks. `reached` answers once each has answered, and `unreached` when one of the names could not be
  /// looked at.
  case reach(request: UInt64, folder: LookupPath, names: [Data])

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
    case .reach: return 10
    case .openHeld: return 11
    case .openMember: return 12
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version):
      body.put(version)

    case .list(let request, let watch, let path, let folder):
      body.put(request)
      body.put(watch)
      body.put(path: path)
      body.put(folder: folder)

    case .openMember(let request, let path, let folder):
      body.put(request)
      body.put(path: path)
      body.put(folder: folder)

    case .info(let request, let path), .makeBookmark(let request, let path),
      .open(let request, let path), .openHeld(let request, let path):
      body.put(request)
      body.put(path: path)

    case .watch(let request, let watch, let path):
      body.put(request)
      body.put(watch)
      body.put(path: path)

    case .stop(let number), .withdraw(let number):
      body.put(number)

    case .resolveBookmark(let request, let bookmark):
      body.put(request)
      body.put(bytes: bookmark)

    case .reach(let request, let folder, let names):
      body.put(request)
      body.put(path: folder)
      body.put(UInt16(names.count))

      for name in names {
        body.put(bytes: name)
      }
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  /// The most body bytes a frame of `type` may declare. The helper checks this before it allocates
  /// the body.
  public static func bodyLimit(type: UInt8) -> Int {
    type == 10 ? LookupProtocol.maxReachBody : LookupProtocol.maxRequestBody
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
      message = .list(
        request: try reader.u64(), watch: try reader.u64(), path: try reader.path(),
        of: try reader.folder())

    case 4:
      let request = try reader.u64()
      let watch = try reader.u64()

      // 0 stands for no watch in a listing.
      guard watch != 0 else { throw WireError.badValue("a watch with no number") }

      message = .watch(request: request, watch: watch, path: try reader.path())

    case 5:
      message = .stop(watch: try reader.u64())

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
      let request = try reader.u64()
      let folder = try reader.path()
      let count = Int(try reader.u16())

      guard count <= LookupProtocol.maxReachNames else {
        throw WireError.tooLong(declared: count, limit: LookupProtocol.maxReachNames)
      }

      var names: [Data] = []

      for _ in 0..<count {
        names.append(try reader.entryName())
      }

      message = .reach(request: request, folder: folder, names: names)

    case 11:
      message = .openHeld(request: try reader.u64(), path: try reader.path())

    case 12:
      let request = try reader.u64()
      let path = try reader.path()

      guard let folder = try reader.folder() else {
        throw WireError.badValue("a member of no folder")
      }

      message = .openMember(request: request, path: path, of: folder)

    default:
      throw WireError.unknownType(type)
    }

    try reader.finished()

    return message
  }
}
