import Foundation
import LookupWire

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
  static func drive(of path: LookupPath, in volumes: [MountedVolume]) -> LookupDriveKey? {
    MountTable.volume(of: path, in: volumes).map { LookupDriveKey(volume: $0) }
  }

  /// Whether the drive that holds a path is an automount with names still to go under it, so the
  /// share the path leads into is not mounted yet.
  static func awaitsAutomount(_ path: LookupPath, in volumes: [MountedVolume]) -> Bool {
    guard let held = MountTable.volume(of: path, in: volumes), isAutomount(held) else {
      return false
    }

    return MountPaths.passesAutomount(path.bytes, volumes: volumes)
  }

  private static func isAutomount(_ volume: MountedVolume) -> Bool {
    volume.fileSystemType == "autofs"
  }
}
