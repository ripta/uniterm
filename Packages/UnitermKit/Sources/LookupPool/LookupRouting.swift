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
  /// The names of a path, with each empty one and each `.` left out.
  static func components(_ bytes: Data) -> [Data] {
    bytes.split(separator: UInt8(ascii: "/")).compactMap { name in
      name.elementsEqual(".".utf8) ? nil : Data(name)
    }
  }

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
    let names = unprefixed(components(path.bytes))
    var best: (depth: Int, exact: Bool, volume: MountedVolume)?

    for volume in volumes {
      let mount = unprefixed(components(volume.mountPoint))

      guard mount.count <= names.count else { continue }

      let exact = zip(mount, names).allSatisfy { $0 == $1 }

      guard exact || zip(mount, names).allSatisfy({ sameName($0, $1) }) else { continue }

      // A later entry covers an earlier one on the same point.
      if let best, (best.depth, best.exact ? 1 : 0) > (mount.count, exact ? 1 : 0) { continue }

      best = (mount.count, exact, volume)
    }

    return best.map { LookupDriveKey(volume: $0.volume) }
  }

  /// The data volume's folders are also reached from the root, as `/Volumes` is at
  /// `/System/Volumes/Data/Volumes`, and a mount there is listed by its short path only.
  private static func unprefixed(_ names: [Data]) -> [Data] {
    let data = ["System", "Volumes", "Data"]

    guard names.count > data.count, zip(data, names).allSatisfy({ sameName(Data($0.utf8), $1) })
    else { return names }

    return Array(names.dropFirst(data.count))
  }

  private static func sameName(_ left: Data, _ right: Data) -> Bool {
    if left == right { return true }

    guard let left = String(data: left, encoding: .utf8),
      let right = String(data: right, encoding: .utf8)
    else { return false }

    return left.folding(options: .caseInsensitive, locale: nil)
      == right.folding(options: .caseInsensitive, locale: nil)
  }
}
