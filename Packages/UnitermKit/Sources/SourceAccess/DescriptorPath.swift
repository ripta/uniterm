import Darwin
import Foundation
import PathNames

/// What asking the system for a path's real path found.
///
/// A path that is not valid UTF-8 is told apart and never repaired, since the repaired text can
/// name another file or folder, which a scope check would then judge and a caller open.
public enum RealPath: Equatable, Sendable {
  case path(String)
  case notUTF8
  case failed(Int32)

  /// The bytes of a path with every link in it resolved, or nil with `errno` set.
  public typealias Reader = @Sendable (String) -> [UInt8]?

  public static let system: Reader = { path in
    guard let pointer = realpath(path, nil) else { return nil }

    defer { free(pointer) }

    return Array(UnsafeRawBufferPointer(start: pointer, count: strlen(pointer)))
  }

  public static func of(_ path: String, reading: Reader = system) -> RealPath {
    guard let bytes = reading(path) else { return .failed(errno) }

    return decoding(bytes)
  }

  static func decoding(_ bytes: [UInt8]) -> RealPath {
    DescriptorPath.decoded(bytes).map(RealPath.path) ?? .notUTF8
  }

  public var value: String? {
    if case .path(let path) = self { path } else { nil }
  }
}

/// The names macOS keeps at the root as links into `/private`. The system reports the real path of
/// an opened file under `/private`, so a spelling under one of these is brought to the same form
/// before the two are compared, or before a lookup that follows no link is asked about it.
public enum PrivateAliases {
  public static let roots = ["/tmp", "/var", "/etc"]

  /// `path` under `/private` where it starts with one of `roots`, and without trailing slashes.
  public static func expanded(_ path: String) -> String {
    // Trimmed by bytes. A trim by characters takes a U+0600 along with the slash after it.
    var bytes = path.utf8[...]

    while bytes.count > 1 && bytes.last == UInt8(ascii: "/") { bytes.removeLast() }

    let result = String(decoding: bytes, as: UTF8.self)
    let names = PathNames.keepingEmpty(result)

    guard roots.contains(where: { names.starts(with: PathNames.keepingEmpty($0)) }) else {
      return result
    }

    return "/private" + result
  }
}

/// The one reader of an open descriptor's real path.
///
/// Two checks lean on it with different meanings. A scoped open asks whether the path lies inside
/// a scope. A terminal click asks whether it equals the string the pane showed. Both must decode
/// the system's answer the same way, so neither keeps its own copy.
public enum DescriptorPath {
  /// The real path of an open descriptor, as the system reports it. Nil when the system gives none,
  /// or one that no `String` holds as it is.
  public static func read(_ descriptor: Int32) -> String? {
    lookUp(descriptor).value
  }

  /// The same answer, for a caller that says why it got no path.
  public static func lookUp(_ descriptor: Int32) -> RealPath {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)

    guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return .failed(errno) }

    return .decoding(buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) })
  }

  /// Nil for bytes that are not UTF-8. See `RealPath`.
  static func decoded(_ bytes: [UInt8]) -> String? {
    String(validating: bytes, as: UTF8.self)
  }
}
