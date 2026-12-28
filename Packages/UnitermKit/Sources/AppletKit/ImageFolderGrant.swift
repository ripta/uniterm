import Darwin
import Foundation
import LookupWire
import SourceAccess

/// What one read of a slide's image asks of the disk. The folder is canonical, and `relative` is
/// the names of the base folder below it.
public struct ImageFolderRead: Sendable {
  public let folder: String
  public let relative: [String]
  public let name: String
  public let comparison: PathComparison
  public let protected: ProtectedLocations
  public let limit: Int
}

/// Reads one image off the main actor. The reader owns every disk check, so the grant holds none.
public typealias ImageFolderReader = @Sendable (ImageFolderRead) async -> Data?

/// A regular file the grant opened, for a reader that takes a descriptor and not bytes. It owns the
/// descriptor, which closes off the main thread once nothing holds `file`. The path is not kept.
public final class GrantedFile: Sendable {
  public let file: LookupFile
  public let size: Int

  public init(descriptor: Int32, size: Int) {
    file = LookupFile.passed(descriptor)
    self.size = size
  }

  public var descriptor: Int32 { file.withDescriptor { $0 } }
}

/// Opens one file for a reader that takes a descriptor. A file past `limit` bytes, a file that is
/// not a regular file, and any file outside the grant are nil, with no way to tell them apart.
public typealias ImageFolderOpener = @Sendable (ImageFolderRead) async -> GrantedFile?

/// Opens the file a read names, inside the folder and nowhere else, or nil. Every disk check is the
/// opener's, since the grant holds none.
public typealias ImageFolderLookup = @Sendable (ImageFolderRead) async -> OpenedPath?

/// The input file's folder a run holds, as the window hands it to dispatch with a command's caller.
///
/// The folder is canonical, and its comparison and protected list are what the run's own approval
/// used. Equality is by folder alone, so a caller whose folder changed reads as a different grant.
public struct AppletInputFolder: Sendable, Equatable {
  public let folder: String
  public let comparison: PathComparison
  public let protected: ProtectedLocations

  let reader: ImageFolderReader
  let opener: ImageFolderOpener

  /// `lookup` finds and opens each file. A reader or an opener other than the default is for a
  /// caller that wants to see each read, such as a test that holds one open.
  public init(
    folder: String, comparison: PathComparison = .exact, protected: ProtectedLocations = .current,
    lookup: @escaping ImageFolderLookup, reader: ImageFolderReader? = nil,
    opener: ImageFolderOpener? = nil, reads: DriveReads = .shared
  ) {
    self.folder = folder
    self.comparison = comparison
    self.protected = protected
    self.reader = reader ?? { await Self.read($0, finding: lookup, reads: reads) }
    self.opener = opener ?? { await Self.open($0, finding: lookup) }
  }

  @concurrent
  private static func open(
    _ request: ImageFolderRead, finding lookup: ImageFolderLookup
  ) async -> GrantedFile? {
    guard let opened = await lookup(request), case .file(let info) = opened.kind,
      info.size <= request.limit
    else { return nil }

    let descriptor = opened.takeDescriptor()

    guard descriptor >= 0 else { return nil }

    return GrantedFile(descriptor: descriptor, size: info.size)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.folder == rhs.folder
  }

  /// The bytes are read in a turn of the file's drive. A read whose caller is gone lets go of what
  /// it has read.
  @concurrent
  private static func read(
    _ request: ImageFolderRead, finding lookup: ImageFolderLookup, reads: DriveReads
  ) async -> Data? {
    guard let opened = await lookup(request), case .file(let info) = opened.kind else { return nil }

    let held = ReadBytes()

    return try? await withTaskCancellationHandler {
      try await reads.run(onDriveOfOpen: opened.fileDescriptor, as: .view) { turn in
        try RegularFile.read(
          descriptor: opened.fileDescriptor, path: request.name, size: info.size,
          limit: request.limit, into: held, isCancelled: { turn.isCancelled }
        ).get()
      }
    } onCancel: {
      held.drop()
    }
  }
}

/// The one thing a viewer may do with a run's input folder: read the images of a slide, below the
/// base folder a command named.
///
/// Dispatch makes it, and only for a command whose schema declares a granted folder. It holds no
/// path the applet can read back, and it offers no other read. Each read asks whether the run's
/// grant still holds, before the read starts and again before the bytes are handed over, so a read
/// in flight when the grant ends serves nothing. An applet that keeps it with the content it
/// shows gets the same answer at a later render.
@MainActor
public final class ImageFolderGrant: Equatable {
  private let input: AppletInputFolder
  private let relative: [String]
  private let isLive: @MainActor () -> Bool

  init(input: AppletInputFolder, relative: [String], isLive: @escaping @MainActor () -> Bool) {
    self.input = input
    self.relative = relative
    self.isLive = isLive
  }

  /// The bytes of the image `name` names below the base folder, or nil. Nil covers every failure
  /// alike: a name outside the folder, a protected place, a missing file, a file past `limit`, and
  /// a grant that ended.
  public func readImage(named name: String, limit: Int) async -> Data? {
    guard isLive() else { return nil }

    let data = await input.reader(
      ImageFolderRead(
        folder: input.folder, relative: relative, name: name, comparison: input.comparison,
        protected: input.protected, limit: limit))

    guard isLive() else { return nil }

    return data
  }

  /// Opens the file `name` names below the base folder and gives it to `use` while the grant
  /// stands. Nil covers every failure alike, as `readImage` does, and covers a grant that ended
  /// before the open or while `use` ran. A result that finished after the grant ended is dropped, so
  /// a step after Revoke reads and shows nothing.
  public func withFile<Result: Sendable>(
    named name: String, limit: Int, _ use: (GrantedFile) async -> Result?
  ) async -> Result? {
    guard isLive() else { return nil }

    let file = await input.opener(
      ImageFolderRead(
        folder: input.folder, relative: relative, name: name, comparison: input.comparison,
        protected: input.protected, limit: limit))

    guard let file, isLive() else { return nil }

    let result = await use(file)

    guard isLive() else { return nil }

    return result
  }

  nonisolated public static func == (lhs: ImageFolderGrant, rhs: ImageFolderGrant) -> Bool {
    lhs === rhs
  }
}
