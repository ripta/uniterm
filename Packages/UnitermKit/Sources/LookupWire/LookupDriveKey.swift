import Foundation

/// Which drive a path or a file is on, for what waits and what runs on each. A drive is told apart by
/// its mount, so a share that is mounted again is another drive.
public struct LookupDriveKey: Hashable, Sendable {
  public var identifier: UInt64
  public var fileSystemType: String
  public var source: Data

  /// The volumes of the startup disk, which count as one drive.
  public static let startupDisk = LookupDriveKey(
    identifier: 0, fileSystemType: "", source: Data())

  public init(identifier: UInt64, fileSystemType: String, source: Data) {
    self.identifier = identifier
    self.fileSystemType = fileSystemType
    self.source = source
  }

  public init(volume: MountedVolume) {
    let mountPoint = volume.mountPoint
    let isStartup =
      mountPoint == Data("/".utf8)
      || volume.isLocal && volume.fileSystemType == "apfs"
        && mountPoint.starts(with: Data("/System/Volumes/".utf8))

    if isStartup {
      self = .startupDisk
    } else {
      self.init(
        identifier: volume.identifier, fileSystemType: volume.fileSystemType, source: volume.source)
    }
  }

  /// The drive of an open file, by the device number its `fstat` gave, with no call that could ask a
  /// server. A device that no mounted volume has, as after a forced unmount, is a drive of its own.
  public static func holding(device: UInt64, in volumes: [MountedVolume]) -> LookupDriveKey {
    if let volume = volumes.last(where: { $0.device == device }) {
      return LookupDriveKey(volume: volume)
    }

    return LookupDriveKey(identifier: device, fileSystemType: "unmounted", source: Data())
  }
}

extension MountedVolume {
  /// The device number that files on this volume report, which is the first half of its file system
  /// ID.
  public var device: UInt64 { identifier >> 32 }
}

extension MountTable {
  /// The volume that holds a path, read from the table alone.
  ///
  /// The longest mount point that leads the path wins. Names are compared without regard to case or
  /// Unicode form, since a volume may hold them as the same, and a path to a network drive must
  /// never pass for a local one. Only the choice is loose: the path is sent with its own bytes.
  public static func volume(of path: LookupPath, in volumes: [MountedVolume]) -> MountedVolume? {
    let names = MountPaths.unprefixed(MountPaths.components(path.bytes))
    var best: (depth: Int, exact: Bool, volume: MountedVolume)?

    for volume in volumes {
      let mount = MountPaths.unprefixed(MountPaths.components(volume.mountPoint))

      guard mount.count <= names.count else { continue }

      let exact = zip(mount, names).allSatisfy { $0 == $1 }

      guard exact || zip(mount, names).allSatisfy({ MountPaths.sameName($0, $1) }) else { continue }

      // A later entry covers an earlier one on the same point.
      if let best, (best.depth, best.exact ? 1 : 0) > (mount.count, exact ? 1 : 0) { continue }

      best = (mount.count, exact, volume)
    }

    return best.map(\.volume)
  }
}
