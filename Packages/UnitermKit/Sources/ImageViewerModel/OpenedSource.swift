import Darwin
import Foundation
import LookupWire
import PathNames
import SourceAccess

/// A regular file opened read-only. It owns the descriptor, which the helper receives.
public final class OpenedImageFile: @unchecked Sendable {
  public let descriptor: Int32
  public let path: String
  public let modified: Double
  public let size: Int

  /// The device of the drive that holds the file, which decides how its bytes reach the decoder.
  public let device: UInt64

  /// True for a copy on this Mac of a file of another drive.
  public let isLocalCopy: Bool

  /// The real path of the opened file, as the system reports it. It differs from `path` when a
  /// link led to the file. A controller is told about an image only when this lies in its scope.
  public let realPath: String?

  /// Set when the descriptor belongs to a file a lookup helper opened, which closes it off the main
  /// thread. This file then closes nothing.
  private let owner: LookupFile?

  fileprivate init(
    descriptor: Int32, path: String, modified: Double, size: Int, device: UInt64,
    realPath: String?, owner: LookupFile? = nil, isLocalCopy: Bool = false
  ) {
    self.descriptor = descriptor
    self.path = path
    self.modified = modified
    self.size = size
    self.device = device
    self.owner = owner
    self.isLocalCopy = isLocalCopy
    self.realPath = realPath
  }

  /// A file a lookup helper opened and passed, with what the helper said of it.
  fileprivate convenience init(
    passed file: LookupFile, path: String, modified: Double, size: Int, device: UInt64,
    realPath: String? = nil
  ) {
    let descriptor = file.withDescriptor { $0 }

    self.init(
      descriptor: descriptor, path: path, modified: modified, size: size, device: device,
      realPath: realPath ?? DescriptorPath.read(descriptor), owner: file)
  }

  /// Nil when the open gave no file, as for a folder.
  convenience init?(_ opening: PathOpening, path: String) {
    guard !opening.isFolder, let file = opening.file else { return nil }

    self.init(
      passed: file, path: path, modified: OpenedFolder.seconds(opening.modified),
      size: opening.size, device: opening.identity.device, realPath: opening.realPath)
  }

  deinit {
    if owner == nil { Darwin.close(descriptor) }
  }

  public var name: String { (path as NSString).lastPathComponent }

  /// The largest image the viewer reads, which is the largest the decoder maps.
  public static let maxBytes = 1 << 30

  /// A copy of this file on this Mac, so that the decoder holds no file of a drive that can stop
  /// answering. It reads the drive, so it runs inside the file's turn. The copy keeps the name, the
  /// time, and the real path of the file it was made from.
  ///
  /// Where the disk has no room for a copy, this is the file itself, and the decoder can wait on its
  /// drive.
  public func localCopy(
    held: LocalCopy.Held,
    freeSpace: (Int32) throws -> Int = { try LocalCopy.freeSpace(of: $0) },
    isCancelled: () -> Bool
  ) throws -> OpenedImageFile {
    let source = owner ?? LookupFile.passed(dup(descriptor))
    let copy = try LocalCopy.make(
      of: source, path: path, size: size, limit: Self.maxBytes, held: held,
      isCancelled: isCancelled, freeSpace: freeSpace)

    // With no room for a copy, the decoder gets the file itself and can wait on its drive.
    guard let copy else { return self }

    return OpenedImageFile(
      descriptor: copy.file.withDescriptor { $0 }, path: path, modified: modified, size: copy.size,
      device: device, realPath: realPath, owner: copy.file, isLocalCopy: true)
  }
}

/// A folder that was looked at. It holds no descriptor. Its listing and its members are asked for by
/// its path and by which folder it was, so another folder that takes the path is never read in its
/// place.
///
/// A folder a controller named is scoped. It keeps the scope it was opened in, and opens every
/// member through it, so a member that is a link out of the controller's scope is refused as any
/// other path is. Listing such a folder never follows a link, so it never looks at a target outside
/// the scope.
public final class OpenedFolder: Sendable {
  public let folder: SourceFolder
  let access: FolderAccess
  private let scope: Scope?

  /// The folder with every link to it followed, as it was when it was opened, or nil when the
  /// system named none.
  public let realPath: String?

  private struct Scope: Sendable {
    let read: ReadScope
    let protected: ProtectedLocations
  }

  public init(_ folder: SourceFolder, access: FolderAccess, realPath: String? = nil) {
    self.folder = folder
    self.access = access
    self.realPath = realPath
    scope = nil
  }

  /// A folder opened inside a controller's read scope. Nothing of the open is held on to.
  public init?(scoped opened: OpenedPath, path: String, access: FolderAccess) {
    guard case .folder = opened.kind, let identity = opened.openedIdentity else { return nil }

    folder = SourceFolder(path: path, identity: identity)
    self.access = access
    realPath = path
    scope = Scope(read: opened.scope, protected: opened.protected)
  }

  public var path: String { folder.path }

  /// True when the folder opens its members through a controller's read scope.
  public var isScoped: Bool { scope != nil }

  /// Opens the file named `name` in this folder. A name with a slash is refused.
  public func openFile(named name: String, ask: SourceAsk = SourceAsk()) async -> Result<
    OpenedImageFile, FolderFailure
  > {
    let full = (path as NSString).appendingPathComponent(name)

    guard !PathNames.holdsSlash(name), !name.isEmpty else {
      return .failure(.access(.missing(path: full)))
    }

    if let scope { return await openScoped(full, in: scope, ask) }

    switch await access.openMember(folder, name, ask) {
    case .failure(let failure):
      return .failure(failure)

    case .success(let opening):
      guard let file = OpenedImageFile(opening, path: full) else {
        return .failure(.access(.notARegularFile(path: full, kind: "a folder")))
      }

      return .success(file)
    }
  }

  private func openScoped(_ full: String, in scope: Scope, _ ask: SourceAsk) async -> Result<
    OpenedImageFile, FolderFailure
  > {
    switch await access.scoped(full, scope.read, scope.protected, folder.identity, ask) {
    case .failure(let error):
      // A name that is not there says nothing while its folder may be gone with it.
      if error == .missing || error == .unavailable,
        let lost = await lostFolder(at: full, in: scope, ask)
      {
        return .failure(lost)
      }

      switch error {
      case .otherFolder: return .failure(.replaced)
      case .missing: return .failure(.access(.missing(path: full)))
      case .denied: return .failure(.access(.permissionDenied(path: full)))
      case .unchecked(let reason):
        return .failure(.access(.unchecked(path: full, reason: reason)))

      default:
        return .failure(
          .access(
            .unreadable(path: full, reason: "it is outside the folders the program may read")))
      }

    case .success(let member):
      return SourceOpener.file(member, path: full).mapError { .access($0) }
    }
  }

  /// Why `full` cannot be judged by its own name: the folder it was listed in is no longer at its
  /// path, or could not be checked. Nil when the folder stands as it was.
  private func lostFolder(at full: String, in scope: Scope, _ ask: SourceAsk) async
    -> FolderFailure?
  {
    switch await access.scoped(path, scope.read, scope.protected, nil, ask) {
    case .success(let found):
      return found.kind == .folder && found.openedIdentity == folder.identity ? nil : .replaced

    case .failure(.unchecked(let reason)):
      return .access(.unchecked(path: full, reason: reason))

    case .failure:
      return .replaced
    }
  }

  static func seconds(_ time: timespec) -> Double {
    Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
  }
}

public enum OpenedSource: Sendable {
  case file(OpenedImageFile)
  case folder(OpenedFolder)
}

/// Takes what was opened and checked already. The viewer opens nothing by path itself.
public enum SourceOpener {
  /// Reads from a file that was checked and opened already, whatever `path` holds now.
  public static func open(_ checked: CheckedFile, path: String) -> Result<
    OpenedSource, SourceAccessError
  > {
    func opened(_ modified: timespec, _ size: Int) -> OpenedSource {
      .file(
        OpenedImageFile(
          passed: checked.file, path: path, modified: OpenedFolder.seconds(modified), size: size,
          device: checked.identity.device, realPath: checked.facts?.realPath))
    }

    // What the helper read is used, since a look at the file can block on a drive that stopped
    // answering, and no turn is held here.
    if let facts = checked.facts { return .success(opened(facts.modified, facts.size)) }

    return RegularFile.info(of: checked, path: path).map { opened($0.modified, $0.size) }
  }

  /// The file of a scoped open. A file a helper passed is kept as it is, and no copy is made.
  public static func file(_ opened: OpenedPath, path: String) -> Result<
    OpenedImageFile, SourceAccessError
  > {
    guard case .file(let info) = opened.kind else {
      return .failure(.notARegularFile(path: path, kind: "a folder"))
    }

    if let passed = opened.checkedFile {
      return .success(
        OpenedImageFile(
          passed: passed.file, path: path, modified: OpenedFolder.seconds(info.modified),
          size: info.size, device: passed.identity.device))
    }

    return regularFile(descriptor: opened.takeDescriptor(), path: path)
  }

  /// Takes ownership of `descriptor`. It is kept when it is a regular file, and closed otherwise.
  public static func regularFile(descriptor: Int32, path: String) -> Result<
    OpenedImageFile, SourceAccessError
  > {
    switch RegularFile.check(descriptor: descriptor, path: path) {
    case .failure(let error):
      return .failure(error)

    case .success(let info):
      return .success(
        OpenedImageFile(
          descriptor: descriptor, path: path, modified: OpenedFolder.seconds(info.modified),
          size: info.size, device: MountTable.device(ofOpen: descriptor),
          realPath: DescriptorPath.read(descriptor)))
    }
  }
}
