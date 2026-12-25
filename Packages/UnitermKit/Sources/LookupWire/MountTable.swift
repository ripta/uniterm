import Darwin
import Foundation

/// One mounted volume, as the system's table has it.
public struct MountedVolume: Equatable, Sendable {
  /// Where it is mounted, as bytes.
  public let mountPoint: Data

  /// What is mounted, such as a device or a server's share.
  public let source: Data

  public let fileSystemType: String

  /// Tells one mount from another. A share that is mounted again gets a new one.
  public let identifier: UInt64

  public let isLocal: Bool

  public init(
    mountPoint: Data, source: Data, fileSystemType: String, identifier: UInt64, isLocal: Bool
  ) {
    self.mountPoint = mountPoint
    self.source = source
    self.fileSystemType = fileSystemType
    self.identifier = identifier
    self.isLocal = isLocal
  }
}

/// The record `getfsstat` fills. The C library gives a function the same name, which the array
/// shorthand would read in its place.
private typealias VolumeStatus = statfs

/// The system's mount table.
public enum MountTable {
  /// Reads the table without asking any file system, so a server that does not answer holds
  /// nothing up. `statfs` on a path would ask the server. Nil when the table cannot be read.
  public static func read() -> [MountedVolume]? {
    var capacity = Int(getfsstat(nil, 0, MNT_NOWAIT))

    guard capacity > 0 else { return nil }

    // A volume can be mounted between the count and the read, so a full buffer is read again.
    while true {
      capacity += 8

      var buffer = [VolumeStatus](repeating: VolumeStatus(), count: capacity)
      let count = buffer.withUnsafeMutableBufferPointer {
        getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<VolumeStatus>.stride), MNT_NOWAIT)
      }

      guard count >= 0 else { return nil }

      if Int(count) < capacity { return buffer.prefix(Int(count)).map(volume) }
    }
  }

  private static func volume(_ entry: VolumeStatus) -> MountedVolume {
    var entry = entry

    let high = UInt64(UInt32(bitPattern: entry.f_fsid.val.0))
    let low = UInt64(UInt32(bitPattern: entry.f_fsid.val.1))

    return MountedVolume(
      mountPoint: bytes(of: &entry.f_mntonname), source: bytes(of: &entry.f_mntfromname),
      fileSystemType: String(decoding: bytes(of: &entry.f_fstypename), as: UTF8.self),
      identifier: high << 32 | low, isLocal: entry.f_flags & UInt32(MNT_LOCAL) != 0)
  }

  /// The bytes of a fixed C character array, up to its first zero.
  private static func bytes<Field>(of field: inout Field) -> Data {
    withUnsafeBytes(of: &field) { Data($0.prefix { $0 != 0 }) }
  }
}
