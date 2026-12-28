import Foundation

extension ByteWriter {
  mutating func put(path: LookupPath) {
    put(bytes: path.bytes)
  }

  mutating func put(entry: LookupEntry) {
    put(bytes: entry.name)
    put(entry.kind.rawValue)
    put(UInt8(entry.details == nil ? 0 : 1))

    if let details = entry.details {
      put(details.size)
      put(UInt64(bitPattern: details.modifiedSeconds))
      put(details.modifiedNanoseconds)
    }

    put(bytes: Data((entry.contentType ?? "").utf8))
  }

  mutating func put(folder: LookupFolderID?) {
    put(UInt8(folder == nil ? 0 : 1))

    if let folder {
      put(folder.device)
      put(folder.inode)
    }
  }

  mutating func put(failure: LookupFailure) {
    switch failure {
    case .posix(let code):
      put(UInt8(1))
      put(UInt32(bitPattern: code))

    case .notRegularFile(let kind):
      put(UInt8(2))
      put(UInt32(kind.rawValue))

    case .otherFolder:
      put(UInt8(3))
    }
  }

  mutating func put(info: LookupInfo) {
    put(info.kind.rawValue)
    put(bytes: info.linkTarget ?? Data())
    put(info.size)
    put(info.device)
    put(info.inode)
    put(UInt64(bitPattern: info.modifiedSeconds))
    put(info.modifiedNanoseconds)
    put(bytes: Data((info.contentType ?? "").utf8))
    put(info.mode)
    put(info.ownerID)
    put(info.groupID)
  }
}

extension ByteReader {
  mutating func path() throws -> LookupPath {
    guard let path = LookupPath(bytes: try bytes(limit: LookupProtocol.maxPathBytes)) else {
      throw WireError.badValue("a path that is not absolute, or holds a zero byte")
    }

    return path
  }

  mutating func kind() throws -> LookupKind {
    guard let kind = LookupKind(rawValue: try u8()) else {
      throw WireError.badValue("an unknown file kind")
    }

    return kind
  }

  mutating func flag() throws -> Bool {
    switch try u8() {
    case 0: return false
    case 1: return true
    default: throw WireError.badValue("a flag that is neither 0 nor 1")
    }
  }

  mutating func text(limit: Int) throws -> String {
    guard let text = String(data: try bytes(limit: limit), encoding: .utf8) else {
      throw WireError.badValue("a string is not UTF-8")
    }

    return text
  }

  mutating func failure() throws -> LookupFailure {
    switch try u8() {
    case 1:
      return .posix(Int32(bitPattern: try u32()))

    case 2:
      guard let value = UInt8(exactly: try u32()), let kind = LookupKind(rawValue: value)
      else { throw WireError.badValue("an unknown file kind") }

      return .notRegularFile(kind)

    case 3:
      return .otherFolder

    default:
      throw WireError.badValue("an unknown failure")
    }
  }

  mutating func folder() throws -> LookupFolderID? {
    try flag() ? LookupFolderID(device: try u64(), inode: try u64()) : nil
  }

  mutating func info() throws -> LookupInfo {
    let kind = try kind()
    let target = try bytes(limit: LookupProtocol.maxPathBytes)

    guard target.isEmpty == (kind != .link), !target.contains(0) else {
      throw WireError.badValue("a link target that does not fit what was found")
    }
    let size = try u64()
    let device = try u64()
    let inode = try u64()
    let seconds = Int64(bitPattern: try u64())
    let nanoseconds = try u32()
    let type = try text(limit: LookupProtocol.maxTypeBytes)

    let mode = try u32()
    let owner = try u32()
    let group = try u32()

    return LookupInfo(
      kind: kind, linkTarget: target.isEmpty ? nil : target, size: size, device: device,
      inode: inode,
      modifiedSeconds: seconds, modifiedNanoseconds: nanoseconds,
      contentType: type.isEmpty ? nil : type, mode: mode, ownerID: owner, groupID: group)
  }

  /// The bytes of one name in a folder, which can name nothing outside it.
  mutating func entryName() throws -> Data {
    let name = try bytes(limit: LookupProtocol.maxNameBytes)

    guard !name.isEmpty, !name.contains(0), !name.contains(UInt8(ascii: "/")),
      name != Data(".".utf8), name != Data("..".utf8)
    else {
      throw WireError.badValue("a name that is no entry of a folder")
    }

    return name
  }

  mutating func entry() throws -> LookupEntry {
    let name = try entryName()
    let found = try kind()
    let details =
      try flag()
      ? LookupEntryDetails(
        size: try u64(), modifiedSeconds: Int64(bitPattern: try u64()),
        modifiedNanoseconds: try u32()) : nil
    let type = try text(limit: LookupProtocol.maxTypeBytes)

    return LookupEntry(
      name: name, kind: found, details: details, contentType: type.isEmpty ? nil : type)
  }
}
