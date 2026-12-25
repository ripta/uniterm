import Foundation
import LookupWire

/// Which helper looks a path up. A drive is told apart by its mount, so a share that is mounted
/// again is another drive.
struct LookupDriveKey: Hashable, Sendable {
  var identifier: UInt64
  var fileSystemType: String
  var source: Data

  /// The volumes of the startup disk, which share one helper.
  static let startupDisk = LookupDriveKey(identifier: 0, fileSystemType: "", source: Data())

  init(identifier: UInt64, fileSystemType: String, source: Data) {
    self.identifier = identifier
    self.fileSystemType = fileSystemType
    self.source = source
  }

  init(volume: MountedVolume) {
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
}

enum LookupRouting {
  static func path(_ components: [Data]) -> LookupPath? {
    var bytes = Data()

    for name in components {
      bytes.append(UInt8(ascii: "/"))
      bytes.append(name)
    }

    return LookupPath(bytes: bytes.isEmpty ? Data("/".utf8) : bytes)
  }

  /// The drive that holds a path, read from the mount table alone.
  ///
  /// The longest mount point that leads the path wins. Names are compared without regard to case or
  /// Unicode form, since a volume may hold them as the same, and a path to a network drive must
  /// never reach the local helper. Only the choice is loose: the path is sent with its own bytes.
  static func drive(of path: LookupPath, in volumes: [MountedVolume]) -> LookupDriveKey? {
    volume(of: path, in: volumes).map { LookupDriveKey(volume: $0) }
  }

  /// Whether a path passes through more than one mount beside the startup disk's own, so that
  /// reaching what it names goes through a drive other than the one that holds it.
  static func passesNestedMounts(_ path: LookupPath, in volumes: [MountedVolume]) -> Bool {
    let names = MountPaths.unprefixed(MountPaths.components(path.bytes))
    var passed: Set<[Data]> = []

    for volume in volumes {
      let mount = MountPaths.unprefixed(MountPaths.components(volume.mountPoint))

      guard !mount.isEmpty, mount.count <= names.count,
        zip(mount, names).allSatisfy({ MountPaths.sameName($0, $1) })
      else { continue }

      passed.insert(mount)
    }

    return passed.count > 1
  }

  /// Whether a path goes on under a mount that mounts shares as they are looked up. Looked up
  /// whole, it would take that mount's helper into a share the table does not list yet.
  static func passesAutomount(_ path: LookupPath, in volumes: [MountedVolume]) -> Bool {
    let names = MountPaths.unprefixed(MountPaths.components(path.bytes))

    return volumes.contains { volume in
      let mount = MountPaths.unprefixed(MountPaths.components(volume.mountPoint))

      return isAutomount(volume) && mount.count < names.count
        && zip(mount, names).allSatisfy({ MountPaths.sameName($0, $1) })
    }
  }

  /// Whether the drive that holds a path is an automount with names still to go under it, so the
  /// share the path leads into is not mounted yet.
  static func awaitsAutomount(_ path: LookupPath, in volumes: [MountedVolume]) -> Bool {
    guard let held = volume(of: path, in: volumes), isAutomount(held) else { return false }

    return passesAutomount(path, in: volumes)
  }

  private static func isAutomount(_ volume: MountedVolume) -> Bool {
    volume.fileSystemType == "autofs"
  }

  static func volume(of path: LookupPath, in volumes: [MountedVolume]) -> MountedVolume? {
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
