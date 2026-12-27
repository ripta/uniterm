import CoreServices
import Darwin

/// Which events of a watched folder change what a listing of it shows: those on the folder itself
/// and on its direct children.
///
/// A home folder receives every change beneath it, so paths are compared as bytes and no string is
/// made for one.
enum FolderEventFilter {
  private static let dropped = UInt32(
    kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
      | kFSEventStreamEventFlagRootChanged)

  private static let bookkeeping = UInt32(
    kFSEventStreamEventFlagHistoryDone | kFSEventStreamEventFlagEventIdsWrapped)

  private static let moved = UInt32(
    kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount
      | kFSEventStreamEventFlagUnmount)

  /// Where the Data volume is mounted. A stream on a folder under it reports every path from the
  /// volume's own root, without this prefix.
  private static let dataVolume = Array("/System/Volumes/Data".utf8)

  /// What events of one folder are compared with.
  struct Base {
    /// The folder's path as FSEvents spells it, with no trailing slash. The root has none.
    let bytes: [UInt8]

    /// True for a folder on the Data volume, whose `bytes` have lost the volume's prefix.
    let onDataVolume: Bool
  }

  static func base(of folder: String) -> Base {
    var bytes = Array(folder.utf8)

    while bytes.last == UInt8(ascii: "/") { bytes.removeLast() }

    let onDataVolume =
      bytes.starts(with: dataVolume)
      && (bytes.count == dataVolume.count || bytes[dataVolume.count] == UInt8(ascii: "/"))

    if onDataVolume { bytes.removeFirst(dataVolume.count) }

    return Base(bytes: bytes, onDataVolume: onDataVolume)
  }

  /// True when the event means the folder is to be listed again.
  ///
  /// Events that were dropped could have been any, so they count wherever they are. A path that is
  /// not under the folder counts too: it is an ancestor to scan again, or a spelling of the folder
  /// that this one does not match, which must never hide a change.
  static func matters(_ path: UnsafePointer<CChar>, flags: UInt32, base folder: Base) -> Bool {
    if flags & dropped != 0 { return true }
    if flags & bookkeeping != 0 { return false }

    var path = path
    var length = strlen(path)

    // A path that does come with the prefix is brought to the spelling of the rest.
    if folder.onDataVolume, length > dataVolume.count,
      dataVolume.withUnsafeBytes({ memcmp(path, $0.baseAddress, $0.count) == 0 }),
      path[dataVolume.count] == CChar(UInt8(ascii: "/"))
    {
      path += dataVolume.count
      length -= dataVolume.count
    }

    let base = folder.bytes

    while length > 0, path[length - 1] == CChar(UInt8(ascii: "/")) { length -= 1 }

    let slash = Int32(UInt8(ascii: "/"))
    let under =
      length > base.count && base.withUnsafeBytes { memcmp(path, $0.baseAddress, $0.count) == 0 }
      && Int32(path[base.count]) == slash

    guard under else { return true }

    let name = path + base.count + 1

    return memchr(name, slash, length - base.count - 1) == nil
  }

  /// True when the folder's path may now lead to another folder, so a stream on it is to be started
  /// again.
  static func movesRoot(flags: UInt32) -> Bool {
    flags & moved != 0
  }
}
