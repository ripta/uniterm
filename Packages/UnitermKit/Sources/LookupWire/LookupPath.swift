import Foundation

/// An absolute path as the bytes the file system gave. It is never turned into text on the way, so a
/// name that is not valid UTF-8 names the same file on both sides.
///
/// The initializers refuse what a C call would read as another path: a byte of zero, which ends a C
/// string early, and a path that is not absolute. A path past the bound is refused, never cut.
public struct LookupPath: Hashable, Sendable {
  public let bytes: Data

  public init?(bytes: Data) {
    guard bytes.first == UInt8(ascii: "/"), bytes.count <= LookupProtocol.maxPathBytes,
      !bytes.contains(0)
    else { return nil }

    self.bytes = Data(bytes)
  }

  public init?(_ text: String) {
    self.init(bytes: Data(text.utf8))
  }

  /// The path as text, or nil when its bytes are not valid UTF-8. Nothing repairs them, since a
  /// repaired name can be another file's own.
  public var text: String? {
    String(data: bytes, encoding: .utf8)
  }

  public func withCString<Result>(_ body: (UnsafePointer<CChar>) throws -> Result) rethrows
    -> Result
  {
    var terminated = bytes.map { CChar(bitPattern: $0) }
    terminated.append(0)

    return try terminated.withUnsafeBufferPointer { try body($0.baseAddress!) }
  }
}
