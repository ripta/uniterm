/// Reads a run of bytes as a file path the way the kernel does. A slash is the byte 0x2F, wherever
/// it stands.
///
/// Swift compares and splits a `String` by characters. A combining mark, a zero-width joiner, or a
/// variation selector after a slash makes one character with it, and U+0600 before a slash does the
/// same. A test or a split by characters then passes over a slash that the kernel sees.
///
/// Splitting at the slash byte cuts no UTF-8 sequence, so each name of a `String` is a `String`
/// with its bytes unchanged. Comparing the names is left to the caller.
public enum PathNames {
  private static let slash = UInt8(ascii: "/")

  /// True when the path starts at the root.
  public static func isAbsolute<Path: Collection>(_ path: Path) -> Bool
  where Path.Element == UInt8 {
    path.first == slash
  }

  public static func isAbsolute(_ path: String) -> Bool {
    isAbsolute(path.utf8)
  }

  /// True when a slash is anywhere in `path`, so that it is more than one file name.
  public static func holdsSlash(_ path: String) -> Bool {
    path.utf8.contains(slash)
  }

  /// What stands before, between, and after the slashes, empty names included. A leading slash
  /// gives an empty first name, and a trailing one an empty last name, so joining the names with a
  /// slash gives the path back.
  public static func keepingEmpty<Path: Collection>(_ path: Path) -> [Path.SubSequence]
  where Path.Element == UInt8 {
    path.split(separator: slash, omittingEmptySubsequences: false)
  }

  public static func keepingEmpty(_ path: String) -> [String] {
    keepingEmpty(path.utf8).map { String(decoding: $0, as: UTF8.self) }
  }

  /// The names with the empty ones dropped. `.` and `..` are names like any other.
  public static func droppingEmpty<Path: Collection>(_ path: Path) -> [Path.SubSequence]
  where Path.Element == UInt8 {
    path.split(separator: slash, omittingEmptySubsequences: true)
  }

  public static func droppingEmpty(_ path: String) -> [String] {
    droppingEmpty(path.utf8).map { String(decoding: $0, as: UTF8.self) }
  }
}
