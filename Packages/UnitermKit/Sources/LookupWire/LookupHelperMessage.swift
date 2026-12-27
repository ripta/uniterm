import Foundation

/// A message from the lookup helper. uniterm validates each one and trusts none of them.
///
/// Every request gets exactly one final reply. For a watch that reply is `watching`, or one that says
/// it was not set up.
///
/// `changed` and `unwatched` carry the watch number that a `watch` request or a listing gave.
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

  /// The watch is set up.
  case watching(request: UInt64)

  /// What a watch watches changed. It can come before `watching`.
  case changed(watch: UInt64)

  /// The watch of a name is gone, since its folder could not be held any longer, or no descriptor
  /// was left to open what is now at the name. It can come before `watching`. Asking to watch again
  /// says why.
  case unwatched(watch: UInt64)

  case bookmark(request: UInt64, bookmark: Data)
  /// `isInTrash` is judged before the file is opened, since a Trash may not be opened at all.
  case resolved(request: UInt64, path: LookupPath, isStale: Bool, isInTrash: Bool)

  /// The answer to `open` and `openHeld`. A regular file comes open beside this message, one
  /// descriptor for each. A folder comes with its facts and, for `openHeld` alone, open too.
  case opened(request: UInt64, facts: LookupOpenedFacts)

  /// The request's last message when its path was not looked up, because a link stands on it. It
  /// says which link, so uniterm goes on from there.
  case linked(request: UInt64, link: LookupLink)

  /// The request's last message when it could not be answered.
  case failed(request: UInt64, failure: LookupFailure)

  /// The request's last message when it was withdrawn first. Its call has returned.
  case withdrawn(request: UInt64)

  /// The folder and names of a `reach` have answered. `elsewhere` holds, in rising order, where in
  /// its names stand the links and mount points, which were not looked past.
  case reached(request: UInt64, elsewhere: [UInt16])

  /// The last message of a `reach` whose folder answered and one of whose names could not be looked
  /// at. `row` is where that name stands among them.
  case unreached(request: UInt64, row: UInt16, failure: LookupFailure)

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
    case .reached: return 14
    case .unreached: return 15
    case .linked: return 16
    case .unwatched: return 17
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

    case .listed(let number), .watching(let number), .changed(let number),
      .unwatched(let number), .withdrawn(let number):
      body.put(number)

    case .opened(let request, let facts):
      body.put(request)
      body.put(info: facts.info)
      body.put(UInt8(facts.realPath == nil ? 0 : 1))

      if let realPath = facts.realPath { body.put(path: realPath) }

      body.put(UInt8(facts.isCaseSensitive ? 1 : 0))
      body.put(UInt8(facts.passesFolder ? 1 : 0))

    case .linked(let request, let link):
      body.put(request)
      body.put(UInt16(truncatingIfNeeded: link.name))
      body.put(bytes: link.target)

    case .bookmark(let request, let bookmark):
      body.put(request)
      body.put(bytes: bookmark)

    case .reached(let request, let elsewhere):
      body.put(request)
      body.put(UInt16(elsewhere.count))

      for index in elsewhere {
        body.put(index)
      }

    case .resolved(let request, let path, let isStale, let isInTrash):
      body.put(request)
      body.put(path: path)
      body.put(isStale ? UInt8(1) : UInt8(0))
      body.put(isInTrash ? UInt8(1) : UInt8(0))

    case .failed(let request, let failure):
      body.put(request)
      body.put(failure: failure)

    case .unreached(let request, let row, let failure):
      body.put(request)
      body.put(row)
      body.put(failure: failure)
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
      message = .changed(watch: try reader.u64())

    case 8:
      message = .bookmark(
        request: try reader.u64(),
        bookmark: try reader.bytes(limit: LookupProtocol.maxBookmarkBytes))

    case 9:
      message = .resolved(
        request: try reader.u64(), path: try reader.path(), isStale: try reader.flag(),
        isInTrash: try reader.flag())

    case 10:
      let request = try reader.u64()
      let info = try reader.info()

      guard info.kind == .regularFile || info.kind == .folder else {
        throw WireError.badValue("an opened file that is neither a file nor a folder")
      }

      let realPath = try reader.flag() ? try reader.path() : nil

      let isCaseSensitive = try reader.flag()
      let passesFolder = try reader.flag()

      guard !passesFolder || info.kind == .folder else {
        throw WireError.badValue("a passed folder that is not a folder")
      }

      message = .opened(
        request: request,
        facts: LookupOpenedFacts(
          info: info, realPath: realPath, isCaseSensitive: isCaseSensitive,
          passesFolder: passesFolder))

    case 11:
      message = .failed(request: try reader.u64(), failure: try reader.failure())

    case 12:
      message = .withdrawn(request: try reader.u64())

    case 13:
      let request = try reader.u64()
      let isWatched = try reader.flag()

      message = .folder(
        request: request, realPath: try reader.flag() ? try reader.path() : nil,
        isWatched: isWatched)

    case 14:
      let request = try reader.u64()
      let count = Int(try reader.u16())

      guard count <= LookupProtocol.maxReachNames else {
        throw WireError.tooLong(declared: count, limit: LookupProtocol.maxReachNames)
      }

      var elsewhere: [UInt16] = []

      for _ in 0..<count {
        elsewhere.append(try reader.u16())
      }

      message = .reached(request: request, elsewhere: elsewhere)

    case 15:
      let request = try reader.u64()
      let row = try reader.u16()

      guard row < LookupProtocol.maxReachNames else {
        throw WireError.badValue("a row past the most names")
      }

      message = .unreached(request: request, row: row, failure: try reader.failure())

    case 16:
      let request = try reader.u64()
      let name = Int(try reader.u16())
      let target = try reader.bytes(limit: LookupProtocol.maxPathBytes)

      guard !target.isEmpty, !target.contains(0) else {
        throw WireError.badValue("a link that leads nowhere")
      }

      message = .linked(request: request, link: LookupLink(name: name, target: target))

    case 17:
      message = .unwatched(watch: try reader.u64())

    default:
      throw WireError.unknownType(type)
    }

    try reader.finished()

    return message
  }
}
