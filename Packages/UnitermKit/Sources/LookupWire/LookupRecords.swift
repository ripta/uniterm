import Foundation

/// What a name is.
public enum LookupKind: UInt8, Sendable, Equatable {
  case regularFile = 1
  case folder = 2
  case link = 3
  case fifo = 4
  case characterDevice = 5
  case blockDevice = 6
  case socket = 7
  case unknown = 8
}

/// What the helper found at a path.
public struct LookupInfo: Equatable, Sendable {
  /// What the name is. A link is `link`, whatever it leads to, since nothing follows it.
  public var kind: LookupKind

  /// What a link says it leads to, as the bytes it holds. Set for a link and nothing else.
  public var linkTarget: Data?

  public var size: UInt64
  public var device: UInt64
  public var inode: UInt64
  public var modifiedSeconds: Int64
  public var modifiedNanoseconds: UInt32

  /// The content type identifier of a file or folder. Nil for a link, when the system gives none, and for a
  /// path that is not valid text, which is never asked about by a repaired name.
  public var contentType: String?

  public init(
    kind: LookupKind, linkTarget: Data?, size: UInt64, device: UInt64, inode: UInt64,
    modifiedSeconds: Int64, modifiedNanoseconds: UInt32, contentType: String?
  ) {
    self.kind = kind
    self.linkTarget = linkTarget
    self.size = size
    self.device = device
    self.inode = inode
    self.modifiedSeconds = modifiedSeconds
    self.modifiedNanoseconds = modifiedNanoseconds
    self.contentType = contentType
  }
}

/// One name in a listed folder.
public struct LookupEntry: Equatable, Sendable {
  public var name: Data
  public var kind: LookupKind

  public init(name: Data, kind: LookupKind) {
    self.name = name
    self.kind = kind
  }
}

/// Why a lookup gave no answer of its own.
public enum LookupFailure: Error, Equatable, Sendable {
  /// A call failed with this `errno`.
  case posix(Int32)

  /// An open was asked of something that holds no data to read, such as a folder or a FIFO.
  case notRegularFile(LookupKind)
}

/// What a watch follows.
public enum LookupWatchTarget: UInt8, Sendable, Equatable {
  /// A folder and everything under it, through FSEvents.
  case folder = 1

  /// One file, through its descriptor.
  case file = 2
}
