import FileWatching
import Foundation
import LookupWire

/// The file a pane opens, and the bookmark that finds it again after a move.
public struct ResolvedSource: Sendable, Equatable {
  public let file: URL

  /// The bookmark to store. It names `file`, unless the stored one is yet to be renewed or could
  /// not be checked, or nothing said that it names another file and no new one could be made. It is
  /// the stored one then.
  public let bookmark: Data?

  /// Set when the stored path was missing and the bookmark found the file elsewhere.
  public let movedFrom: String?

  /// Set when `bookmark` is a stored one that nothing has looked at yet. The caller shows the file
  /// first and then asks for `renewedBookmark`, since the bookmark may name a drive that does not
  /// answer.
  public let renewsBookmark: Bool

  public init(file: URL, bookmark: Data?, movedFrom: String?, renewsBookmark: Bool = false) {
    self.file = file
    self.bookmark = bookmark
    self.movedFrom = movedFrom
    self.renewsBookmark = renewsBookmark
  }
}

/// What a lookup of a path, with links followed, found.
public enum SourcePathLook: Sendable, Equatable {
  /// Something is there. `at` is the path with every link on it followed.
  case there(FileIdentity, at: String, isFolder: Bool = false)

  /// The file system's own answer, as its `errno`.
  case refused(Int32)

  /// It could not be checked, for the reason given. Nothing may be concluded about the path.
  case unchecked(String)
}

/// Where a lookup of a bookmark led.
public enum SourceBookmarkLook: Sendable, Equatable {
  case found(String, isStale: Bool, isInTrash: Bool)

  /// The system answered that the file cannot be followed.
  case nowhere

  case unchecked(String)
}

/// Who a lookup is for.
public struct SourceAsk: Sendable, Equatable {
  /// The user asked once more, so the lookup does not wait for a new helper after repeated crashes.
  public var again: Bool

  /// The lookup renews a stored bookmark, and nobody waits to see a file.
  public var isRenewal: Bool

  public init(again: Bool = false, isRenewal: Bool = false) {
    self.again = again
    self.isRenewal = isRenewal
  }
}

/// The lookups a resolver makes. None runs on the caller's thread.
public struct SourceLookups: Sendable {
  /// What is at a path, with links followed.
  public var look: @Sendable (String, SourceAsk) async -> SourcePathLook

  /// Where a bookmark leads. The path says where the file was.
  public var follow: @Sendable (Data, String, SourceAsk) async -> SourceBookmarkLook

  /// A new bookmark of a path, of the link itself when it ends in one, or nil when none was made.
  public var make: @Sendable (String, SourceAsk) async -> Data?

  /// How a viewer watches the file it shows.
  public var watching: any FileLooking

  /// How a viewer lists a folder and opens what is in it.
  public var folders: FolderAccess

  public init(
    look: @escaping @Sendable (String, SourceAsk) async -> SourcePathLook,
    follow: @escaping @Sendable (Data, String, SourceAsk) async -> SourceBookmarkLook,
    make: @escaping @Sendable (String, SourceAsk) async -> Data?,
    watching: any FileLooking, folders: FolderAccess
  ) {
    self.look = look
    self.follow = follow
    self.make = make
    self.watching = watching
    self.folders = folders
  }
}

/// Turns a stored path and bookmark into the file to open.
///
/// The stored path wins while a path is there, because it is what the user named. A bookmark follows
/// the file's identity, so it would show a backup that a renderer rotated away instead of the fresh
/// file at the same path. The bookmark is used only when the path is known to be missing, never when
/// it could not be checked. Following it never mounts a volume or asks the user anything.
///
/// A path that is there is answered at once, with the stored bookmark as it is. Only a missing path,
/// and a caller that asks what a bookmark names, wait for the bookmark before the answer.
///
/// A stored bookmark is kept byte for byte while it names the file that opened, or while that could
/// not be checked. It is made again when it names another file, or when the system reports it stale,
/// and dropped only when it is known to name another file and no new one could be made.
///
/// A caller may refuse to follow a file into the Trash. A file moved there from elsewhere is then
/// reported as trashed. A path that already named a file in the Trash is the user's choice, and is
/// followed as any other.
public struct SourceResolver: Sendable {
  private let lookups: SourceLookups

  /// The turns that viewers' reads take, one set for the whole app.
  public let reads: DriveReads

  public init(lookups: SourceLookups, reads: DriveReads = .shared) {
    self.lookups = lookups
    self.reads = reads
  }

  /// How a viewer watches the file it shows.
  public var watching: any FileLooking { lookups.watching }

  /// How a viewer lists a folder and opens what is in it.
  public var folders: FolderAccess { lookups.folders }

  /// Which file `path` holds now, with links followed, or nil when it holds none or could not be
  /// checked.
  public func identity(at path: String) async -> FileIdentity? {
    guard case .there(let identity, _, _) = await lookups.look(path, SourceAsk()) else {
      return nil
    }

    return identity
  }

  /// With `followsBookmark` false, a missing path is missing, and the bookmark only says which
  /// bytes to keep.
  public func resolve(
    path: String, bookmark: Data?, followsBookmark: Bool = true, followsIntoTrash: Bool = true,
    ask: SourceAsk = SourceAsk()
  ) async -> Result<ResolvedSource, SourceAccessError> {
    let stored = Self.usable(bookmark)

    switch await lookups.look(path, ask) {
    case .unchecked(let reason):
      return .failure(.unchecked(path: path, reason: reason))

    case .there(_, _, let isFolder):
      let file = URL(fileURLWithPath: path, isDirectory: isFolder)

      if let stored {
        return .success(
          ResolvedSource(file: file, bookmark: stored, movedFrom: nil, renewsBookmark: true))
      }

      let made = await lookups.make(path, ask)

      return .success(ResolvedSource(file: file, bookmark: made, movedFrom: nil))

    case .refused(let code):
      guard code == ENOENT || code == ENOTDIR, followsBookmark, let stored else {
        return .failure(.posix(code, path: path))
      }

      return await followed(stored, from: path, followsIntoTrash: followsIntoTrash, ask: ask)
    }
  }

  /// The bookmark to store for a file that was answered before its stored bookmark was looked at.
  /// It is the stored one when the path or the bookmark cannot be checked now.
  public func renewedBookmark(
    of source: ResolvedSource, ask: SourceAsk = SourceAsk(isRenewal: true)
  ) async -> Data? {
    guard source.renewsBookmark, let stored = Self.usable(source.bookmark) else {
      return source.bookmark
    }

    let path = source.file.path

    guard case .there(let identity, _, _) = await lookups.look(path, ask) else { return stored }

    return await refreshed(stored, of: path, identity: identity, ask: ask)
  }

  /// Where a bookmark leads, when that is somewhere else than `path`. For a path that now holds
  /// something other than what was stored there.
  public func target(
    of bookmark: Data?, otherThan path: String, ask: SourceAsk = SourceAsk()
  ) async -> Result<String?, SourceAccessError> {
    guard let stored = Self.usable(bookmark) else { return .success(nil) }

    switch await lookups.follow(stored, path, ask) {
    case .found(let found, _, _): return .success(found == path ? nil : found)
    case .nowhere: return .success(nil)
    case .unchecked(let reason): return .failure(.unchecked(path: path, reason: reason))
    }
  }

  /// A bookmark that the helper would not take says nothing, so it counts as none.
  private static func usable(_ bookmark: Data?) -> Data? {
    guard let bookmark, !bookmark.isEmpty, bookmark.count <= LookupProtocol.maxBookmarkBytes
    else { return nil }

    return bookmark
  }

  /// The file a bookmark finds, for a path that is missing.
  private func followed(
    _ stored: Data, from path: String, followsIntoTrash: Bool, ask: SourceAsk
  ) async -> Result<ResolvedSource, SourceAccessError> {
    let found = await lookups.follow(stored, path, ask)
    let moved: String

    switch found {
    case .unchecked(let reason):
      return .failure(.unchecked(path: path, reason: reason))

    case .nowhere:
      return .failure(.missing(path: path))

    case .found(let at, _, let isInTrash):
      moved = at

      // Judged before the file is looked at, since the system may not let anyone look into a Trash.
      if !followsIntoTrash, isInTrash {
        switch await namesTrash(path, ask: ask) {
        case .success(true): break
        case .success(false): return .failure(.trashed(path: path))
        case .failure(let error): return .failure(error)
        }
      }
    }

    switch await lookups.look(moved, ask) {
    case .unchecked(let reason):
      return .failure(.unchecked(path: path, reason: reason))

    case .refused:
      return .failure(.missing(path: path))

    case .there(let identity, _, let isFolder):
      let kept = await refreshed(stored, of: moved, identity: identity, ask: ask, following: found)

      return .success(
        ResolvedSource(
          file: URL(fileURLWithPath: moved, isDirectory: isFolder), bookmark: kept,
          movedFrom: moved))
    }
  }

  /// Whether the file `path` names is in a Trash, by its own names or through a link to its folder.
  /// The file need not be there.
  private func namesTrash(_ path: String, ask: SourceAsk) async -> Result<Bool, SourceAccessError> {
    if TrashLocation.holds(path) { return .success(true) }

    switch await lookups.look((path as NSString).deletingLastPathComponent, ask) {
    case .there(_, let folder, _): return .success(TrashLocation.holds(folder))
    case .refused: return .success(false)
    case .unchecked(let reason): return .failure(.unchecked(path: path, reason: reason))
    }
  }

  /// The bookmark to store for the file at `path`, which is `identity`. `following` is where
  /// `stored` leads, when that is known already.
  private func refreshed(
    _ stored: Data, of path: String, identity: FileIdentity, ask: SourceAsk,
    following: SourceBookmarkLook? = nil
  ) async -> Data? {
    let found: SourceBookmarkLook

    if let following {
      found = following
    } else {
      found = await lookups.follow(stored, path, ask)
    }

    switch found {
    case .unchecked:
      return stored

    // Nothing says that it names another file, so it stays unless a new one can be made.
    case .nowhere:
      return await lookups.make(path, ask) ?? stored

    case .found(let named, let isStale, _):
      switch await lookups.look(named, ask) {
      case .unchecked:
        return stored

      case .there(let other, _, _) where other == identity:
        guard isStale else { return stored }

        return await lookups.make(path, ask) ?? stored

      case .refused(let code) where code != ENOENT && code != ENOTDIR:
        return await lookups.make(path, ask) ?? stored

      case .there, .refused:
        return await lookups.make(path, ask)
      }
    }
  }
}
