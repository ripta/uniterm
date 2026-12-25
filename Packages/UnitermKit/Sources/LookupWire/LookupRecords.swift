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

/// What the file system says of a listed name itself. A link's are the link's own.
public struct LookupEntryDetails: Equatable, Sendable {
  public var size: UInt64
  public var modifiedSeconds: Int64
  public var modifiedNanoseconds: UInt32

  public init(size: UInt64, modifiedSeconds: Int64, modifiedNanoseconds: UInt32) {
    self.size = size
    self.modifiedSeconds = modifiedSeconds
    self.modifiedNanoseconds = modifiedNanoseconds
  }
}

/// One name in a listed folder.
public struct LookupEntry: Equatable, Sendable {
  public var name: Data

  /// What the name is. A link is `link`, since a listing follows none. A mount point is `folder`,
  /// read from the mount table.
  public var kind: LookupKind

  /// Nil for a mount point, which is not looked at, and for a name that could not be looked at.
  public var details: LookupEntryDetails?

  /// The content type identifier of a folder that was looked at, which tells a package apart. Nil
  /// for anything else, and for a name that is not valid text.
  public var contentType: String?

  public init(
    name: Data, kind: LookupKind, details: LookupEntryDetails? = nil, contentType: String? = nil
  ) {
    self.name = name
    self.kind = kind
    self.details = details
    self.contentType = contentType
  }
}

/// How a folder is listed.
public enum LookupListing: UInt8, Sendable, Equatable {
  /// The entries follow the folder's path at once.
  case plain = 0

  /// The entries wait until uniterm says to go on, so it can watch the folder before the first is
  /// read. The call keeps its place meanwhile.
  case held = 1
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
