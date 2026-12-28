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

/// Which folder a request means, so another one that has taken its path is not mistaken for it.
public struct LookupFolderID: Equatable, Sendable {
  public var device: UInt64
  public var inode: UInt64

  public init(device: UInt64, inode: UInt64) {
    self.device = device
    self.inode = inode
  }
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

  /// The mode bits, and who owns the name, which say whether it may be read and written.
  public var mode: UInt32
  public var ownerID: UInt32
  public var groupID: UInt32

  public init(
    kind: LookupKind, linkTarget: Data?, size: UInt64, device: UInt64, inode: UInt64,
    modifiedSeconds: Int64, modifiedNanoseconds: UInt32, contentType: String?, mode: UInt32 = 0,
    ownerID: UInt32 = 0, groupID: UInt32 = 0
  ) {
    self.kind = kind
    self.linkTarget = linkTarget
    self.size = size
    self.device = device
    self.inode = inode
    self.modifiedSeconds = modifiedSeconds
    self.modifiedNanoseconds = modifiedNanoseconds
    self.contentType = contentType
    self.mode = mode
    self.ownerID = ownerID
    self.groupID = groupID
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

/// What stands behind a file that was opened, or a folder that would be, all of it read for that one
/// file or folder.
public struct LookupOpenedFacts: Equatable, Sendable {
  /// A regular file or a folder. Its identity, size, and date come from the open descriptor, and
  /// the content type from the path asked about, only while that path still names the same file.
  public var info: LookupInfo

  /// The path the system gives for the open descriptor, or nil when it gives none.
  public var realPath: LookupPath?

  /// Whether the volume of what was opened tells names apart by case. True when it could not be
  /// asked, which compares names exactly and so can only narrow what a folder covers.
  public var isCaseSensitive: Bool

  /// Whether the open folder comes beside the message. A regular file always does.
  public var passesFolder: Bool

  public init(
    info: LookupInfo, realPath: LookupPath?, isCaseSensitive: Bool = true,
    passesFolder: Bool = false
  ) {
    self.info = info
    self.realPath = realPath
    self.isCaseSensitive = isCaseSensitive
    self.passesFolder = passesFolder
  }
}

/// The first link a path passes through.
public struct LookupLink: Equatable, Sendable {
  /// Where the link stands among `MountPaths.components` of the path.
  public var name: Int

  /// What the link says it leads to, as the bytes it holds.
  public var target: Data

  public init(name: Int, target: Data) {
    self.name = name
    self.target = target
  }
}

/// Why a lookup gave no answer of its own.
public enum LookupFailure: Error, Equatable, Sendable {
  /// A call failed with this `errno`.
  case posix(Int32)

  /// An open was asked of something that holds no data to read, such as a folder or a FIFO.
  case notRegularFile(LookupKind)

  /// The folder the request named is not the one at the path, or nothing is there.
  case otherFolder

  /// True for what a file system says of a path it really looked at. Anything else, such as a
  /// server that did not answer, says nothing about the path.
  public var isAnswer: Bool {
    guard case .posix(let code) = self else { return true }

    switch code {
    case ENOENT, ENOTDIR, ELOOP, EACCES, EPERM, ENAMETOOLONG, EILSEQ, ENOTSUP, E2BIG: return true
    default: return false
    }
  }
}

/// Why a `reach` has no answer: the folder could not be looked at, or one of its names.
public struct LookupReachFailure: Error, Equatable, Sendable {
  /// Where the name stands among those asked about, or nil for the folder.
  public var row: Int?

  public var failure: LookupFailure

  public init(row: Int? = nil, failure: LookupFailure) {
    self.row = row
    self.failure = failure
  }
}
