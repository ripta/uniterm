import Darwin
import Foundation

/// The one reader of an open descriptor's real path.
///
/// Two checks lean on it with different meanings. A scoped open asks whether the path lies inside
/// a scope. A terminal click asks whether it equals the string the pane showed. Both must decode
/// the system's answer the same way, so neither keeps its own copy.
public enum DescriptorPath {
  /// The real path of an open descriptor, as the system reports it. Nil when the system gives none,
  /// or one that no `String` holds as it is.
  public static func read(_ descriptor: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)

    guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }

    return decoded(buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) })
  }

  /// Nil for bytes that are not UTF-8. Repaired, they would name another file or folder, which a
  /// scope check would then judge and a caller open.
  static func decoded(_ bytes: [UInt8]) -> String? {
    String(validating: bytes, as: UTF8.self)
  }
}
