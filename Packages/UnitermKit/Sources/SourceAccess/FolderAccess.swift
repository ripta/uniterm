import Darwin
import Foundation
import LookupWire

/// A folder that was looked at, by its path and by which folder that was. Another folder that takes
/// the path is not read in its place.
public struct SourceFolder: Sendable, Equatable {
  public let path: String
  public let identity: FileIdentity

  public init(path: String, identity: FileIdentity) {
    self.path = path
    self.identity = identity
  }
}

/// What an open of a path or of a folder's member gave.
public struct PathOpening: Sendable {
  public let identity: FileIdentity

  public let isFolder: Bool

  /// The open file. Nil for a folder, which is named by `identity` and not held open.
  public let file: LookupFile?

  public let size: Int
  public let modified: timespec

  /// The path the system gives for what was opened.
  public let realPath: String?

  public init(
    identity: FileIdentity, isFolder: Bool, file: LookupFile?, size: Int, modified: timespec,
    realPath: String?
  ) {
    self.identity = identity
    self.isFolder = isFolder
    self.file = file
    self.size = size
    self.modified = modified
    self.realPath = realPath
  }
}

/// Why a folder that was looked at earlier was not read.
public enum FolderFailure: Error, Equatable, Sendable {
  /// The path no longer holds that folder. It was moved, removed, or another took its place.
  case replaced

  case access(SourceAccessError)
}

/// One part of a folder's listing.
public enum FolderRead: Sendable {
  case entries([LookupEntry])

  /// Every name was read.
  case finished

  case failed(FolderFailure)
}

/// What a listed name leads to, with links followed.
public enum NameTarget: Sendable, Equatable {
  case file(FileIdentity, modified: Double)

  /// Nothing, a folder, or anything else that is not a regular file.
  case other

  /// It could not be checked, so nothing may be concluded about it.
  case unchecked
}

/// The lookups and opens of a viewer that steps through a folder. None runs on the caller's thread,
/// and cancelling the task, or ending a listing's consumer, withdraws what is under way.
///
/// A `SourceAsk` with `isRenewal` set is for something nobody waits to see yet.
public struct FolderAccess: Sendable {
  /// Opens what is at a path, with links followed. A folder that may not be read is refused.
  public var open: @Sendable (String, SourceAsk) async -> Result<PathOpening, SourceAccessError>

  /// Opens a member of a folder by its name, through that very folder.
  public var openMember:
    @Sendable (SourceFolder, String, SourceAsk) async -> Result<PathOpening, FolderFailure>

  /// Reads the names of a folder. With `followsLinks` false, a link on the way to the folder is not
  /// followed, and the folder counts as replaced.
  public var list:
    @Sendable (SourceFolder, _ followsLinks: Bool, SourceAsk) -> AsyncStream<FolderRead>

  /// What a path leads to. The path is bytes, since a name in a folder need not be text.
  public var target: @Sendable (Data) async -> NameTarget

  /// Opens a path a program named, inside what it may read. `folder` is the folder that must still
  /// hold it, when it was stepped to in a listed one.
  public var scoped:
    @Sendable (String, ReadScope, ProtectedLocations, _ folder: FileIdentity?, SourceAsk) async ->
      Result<OpenedPath, ScopedOpenError>

  public init(
    open: @escaping @Sendable (String, SourceAsk) async -> Result<PathOpening, SourceAccessError>,
    openMember:
      @escaping @Sendable (SourceFolder, String, SourceAsk) async -> Result<
        PathOpening, FolderFailure
      >,
    list: @escaping @Sendable (SourceFolder, Bool, SourceAsk) -> AsyncStream<FolderRead>,
    target: @escaping @Sendable (Data) async -> NameTarget,
    scoped:
      @escaping @Sendable (
        String, ReadScope, ProtectedLocations, FileIdentity?, SourceAsk
      ) async -> Result<OpenedPath, ScopedOpenError>
  ) {
    self.open = open
    self.openMember = openMember
    self.list = list
    self.target = target
    self.scoped = scoped
  }
}
