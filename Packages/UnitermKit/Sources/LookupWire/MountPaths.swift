import Foundation
import PathNames

/// How a path is held against the mount table. uniterm uses it to choose a drive's helper, and the
/// helper to find the mount points in a folder, so the two agree.
///
/// Names are compared without regard to case or Unicode form, since a volume may hold them as the
/// same. A match that is too loose only sends a call to a network drive's helper, or leaves a name
/// unread. One that is too strict could send a call to a server from the local disk's helper.
public enum MountPaths {
  /// The names of a path, with each empty one and each `.` left out.
  public static func components(_ bytes: Data) -> [Data] {
    PathNames.droppingEmpty(bytes).compactMap { name in
      name.elementsEqual(".".utf8) ? nil : Data(name)
    }
  }

  /// The data volume's folders are also reached from the root, as `/Volumes` is at
  /// `/System/Volumes/Data/Volumes`, and a mount there is listed by its short path only.
  public static func unprefixed(_ names: [Data]) -> [Data] {
    let data = ["System", "Volumes", "Data"]

    guard names.count > data.count, zip(data, names).allSatisfy({ sameName(Data($0.utf8), $1) })
    else { return names }

    return Array(names.dropFirst(data.count))
  }

  /// Whether a path passes through more than one mount beside the startup disk's own, so that
  /// reaching what it names goes through a drive other than the one that holds it.
  public static func passesNestedMounts(_ path: Data, volumes: [MountedVolume]) -> Bool {
    let names = unprefixed(components(path))
    var passed: Set<[Data]> = []

    for volume in volumes {
      let mount = unprefixed(components(volume.mountPoint))

      if !mount.isEmpty, leads(mount, names) { passed.insert(mount) }
    }

    return passed.count > 1
  }

  /// Whether a path goes on under a mount that mounts shares as they are looked up. Looked up
  /// whole, it would take that mount's helper into a share the table does not list yet.
  public static func passesAutomount(_ path: Data, volumes: [MountedVolume]) -> Bool {
    let names = unprefixed(components(path))

    return volumes.contains { volume in
      let mount = unprefixed(components(volume.mountPoint))

      return volume.fileSystemType == "autofs" && mount.count < names.count && leads(mount, names)
    }
  }

  /// Whether something is mounted on a path itself.
  public static func isMountPoint(_ path: Data, volumes: [MountedVolume]) -> Bool {
    let names = unprefixed(components(path))

    return volumes.contains { volume in
      let mount = unprefixed(components(volume.mountPoint))

      return mount.count == names.count && leads(mount, names)
    }
  }

  private static func leads(_ mount: [Data], _ names: [Data]) -> Bool {
    mount.count <= names.count && zip(mount, names).allSatisfy { sameName($0, $1) }
  }

  public static func sameName(_ left: Data, _ right: Data) -> Bool {
    if left == right { return true }

    guard let left = String(data: left, encoding: .utf8),
      let right = String(data: right, encoding: .utf8)
    else { return false }

    return left.folding(options: .caseInsensitive, locale: nil)
      == right.folding(options: .caseInsensitive, locale: nil)
  }

  /// The names in `folder` that something is mounted on.
  public static func names(mountedIn folder: Data, volumes: [MountedVolume]) -> [Data] {
    let parent = unprefixed(components(folder))

    return volumes.compactMap { volume in
      var mount = unprefixed(components(volume.mountPoint))

      guard let name = mount.popLast(), mount.count == parent.count,
        zip(mount, parent).allSatisfy({ sameName($0, $1) })
      else { return nil }

      return name
    }
  }
}
