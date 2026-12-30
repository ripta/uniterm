import Darwin
import Foundation
import PathNames
import SourceAccess

/// Whether a source is one image or a folder of them.
public enum SourceKind: String, Codable, Sendable, Equatable {
  case file
  case folder
}

/// The image a restore or a reload wants back.
public struct WantedImage: Sendable, Equatable {
  public var name: String
  public var modified: Double?

  public init(name: String, modified: Double?) {
    self.name = name
    self.modified = modified
  }
}

/// A source, found and opened, with what is known about its folder.
///
/// The listing is not part of it. A folder is scanned after the load, so the pane can show an
/// image before the scan ends.
public struct LoadedSource: Sendable {
  public let resolved: ResolvedSource
  public let kind: SourceKind

  /// The folder to scan. A single file's folder is scanned too, so its siblings can be stepped
  /// through. Nil when that folder cannot be opened.
  public let folder: OpenedFolder?

  /// True when a single file's folder could not be opened, for example under macOS privacy
  /// protection. The pane shows the file and cannot step.
  public let folderNotListed: Bool

  /// Why the folder could not be checked, when that is why it is not listed.
  public var folderUnchecked: String?

  /// The image to show now. Nil when only the scan can say which one, as for a folder opened
  /// fresh, or a restore whose stored image is gone.
  public let image: OpenedImageFile?

  /// True when the image was read from a checked file and its path holds another file now.
  public var replacedSinceOpen = false
}

public enum SourceLoadFailure: Error, Sendable, Equatable, LocalizedError {
  case access(SourceAccessError)
  case notAnImage(name: String)
  case noImages(folder: String)
  case kindChanged(path: String, expected: SourceKind)

  /// The file had to be opened again and its drive did not answer. The text says so.
  case unchecked(String)

  public var errorDescription: String? {
    switch self {
    case .unchecked(let message):
      return message

    case .access(let error):
      return error.errorDescription

    case .notAnImage(let name):
      return "\u{201C}\(name)\u{201D} is not an image uniterm can show."

    case .noImages(let folder):
      return "\u{201C}\(SourceAccessError.name(of: folder))\u{201D} has no images in it."

    case .kindChanged(let path, let expected):
      let now = expected == .folder ? "a file" : "a folder"
      let was = expected == .folder ? "a folder" : "a file"

      return "\u{201C}\(SourceAccessError.name(of: path))\u{201D} is now \(now). It was \(was)."
    }
  }
}

/// Finds and opens a source. Every path is looked at and opened by a lookup helper.
public enum SourceLoader {
  @concurrent
  public static func load(
    path: String, bookmark: Data?, storedKind: SourceKind?, wanted: WantedImage?,
    sort: ImageSort, types: SupportedImageTypes, source: SourceFile? = nil,
    sources: SourceResolver, ask: SourceAsk = SourceAsk()
  ) async -> Result<LoadedSource, SourceLoadFailure> {
    let checked: CheckedFile?

    do {
      checked = try await source?.take()
    } catch {
      return .failure(.unchecked(error.localizedDescription))
    }

    var resolved: ResolvedSource

    switch await sources.resolve(path: path, bookmark: bookmark, ask: ask) {
    case .success(let found):
      resolved = found

    // The file was handed over open, so a path that has lost it since still has it to show.
    case .failure(let error) where checked != nil:
      var kept: Data?

      if case .unchecked = error { kept = bookmark }

      let file = URL(fileURLWithPath: path, isDirectory: storedKind == .folder)

      resolved = ResolvedSource(file: file, bookmark: kept, movedFrom: nil)

    case .failure(.unchecked(let at, let reason)):
      return .failure(failure(.unchecked(path: at, reason: reason)))

    case .failure(let error):
      guard storedKind == .file, let candidate = sibling(of: path, wanted: wanted) else {
        return .failure(.access(error))
      }

      switch await sources.resolve(path: candidate, bookmark: nil, ask: ask) {
      case .success(let found):
        resolved = ResolvedSource(file: found.file, bookmark: found.bookmark, movedFrom: candidate)

      case .failure(.unchecked(let at, let reason)):
        return .failure(failure(.unchecked(path: at, reason: reason)))

      case .failure:
        return .failure(.access(error))
      }
    }

    var opened: OpenedSource

    let first: Result<OpenedSource, SourceAccessError>

    if let checked {
      first = SourceOpener.open(checked, path: resolved.file.path)
    } else {
      first = await open(resolved.file.path, sources, ask)
    }

    switch first {
    case .success(let source): opened = source
    case .failure(let error): return .failure(failure(error))
    }

    if let storedKind, kind(of: opened) != storedKind {
      let target = await sources.target(of: bookmark, otherThan: resolved.file.path, ask: ask)

      if case .failure(let error) = target { return .failure(failure(error)) }

      guard case .success(let moved?) = target else {
        return .failure(.kindChanged(path: path, expected: storedKind))
      }

      let found = await open(moved, sources, ask)

      if case .failure(let error) = found, case .unchecked = error {
        return .failure(failure(error))
      }

      guard case .success(let source) = found, kind(of: source) == storedKind else {
        return .failure(.kindChanged(path: path, expected: storedKind))
      }

      opened = source
      resolved = ResolvedSource(
        file: URL(fileURLWithPath: moved, isDirectory: storedKind == .folder), bookmark: bookmark,
        movedFrom: moved)
    }

    return await loaded(
      opened, resolved: resolved, wanted: wanted, types: types, checked: checked, sources: sources,
      ask: ask)
  }

  private static func open(_ path: String, _ sources: SourceResolver, _ ask: SourceAsk) async
    -> Result<OpenedSource, SourceAccessError>
  {
    switch await sources.folders.open(path, ask) {
    case .failure(let error):
      return .failure(error)

    case .success(let opening):
      if opening.isFolder {
        let folder = SourceFolder(path: path, identity: opening.identity)

        return .success(
          .folder(OpenedFolder(folder, access: sources.folders, realPath: opening.realPath)))
      }

      guard let file = OpenedImageFile(opening, path: path) else {
        return .failure(.permissionDenied(path: path))
      }

      return .success(.file(file))
    }
  }

  /// A lookup that could not be made is told apart, since asking again may answer it.
  private static func failure(_ error: SourceAccessError) -> SourceLoadFailure {
    if case .unchecked = error { return .unchecked(error.localizedDescription) }

    return .access(error)
  }

  /// Loads a source a controller named, which the host already opened inside the controller's read
  /// scope. The result has the same shape as a load by path, so the pane takes both the same way.
  ///
  /// A folder opens its members through the scope, so a member that is a link out of it is refused.
  /// A file's folder is opened through the scope too, and a file whose folder the scope cannot
  /// open shows alone, as a file whose folder macOS protects does.
  @concurrent
  public static func load(
    opened: OpenedPath, scope: ReadScope, realPath: String, sort: ImageSort,
    types: SupportedImageTypes, sources: SourceResolver
  ) async -> Result<LoadedSource, SourceLoadFailure> {
    let resolved: ResolvedSource

    if case .success(let found) = await sources.resolve(path: realPath, bookmark: nil) {
      resolved = found
    } else {
      resolved = ResolvedSource(
        file: URL(fileURLWithPath: realPath, isDirectory: opened.kind == .folder), bookmark: nil,
        movedFrom: nil)
    }

    switch opened.kind {
    case .folder:
      guard let folder = OpenedFolder(scoped: opened, path: realPath, access: sources.folders)
      else {
        return .failure(.access(.unreadable(path: realPath, reason: "it could not be opened")))
      }

      return .success(
        LoadedSource(
          resolved: resolved, kind: .folder, folder: folder, folderNotListed: false, image: nil))

    case .file:
      let name = (realPath as NSString).lastPathComponent

      guard types.supports(fileName: name) else { return .failure(.notAnImage(name: name)) }

      let file: OpenedImageFile

      let protected = opened.protected

      switch SourceOpener.file(opened, path: realPath) {
      case .success(let kept): file = kept
      case .failure(let error): return .failure(.access(error))
      }

      let parent = (realPath as NSString).deletingLastPathComponent

      let container = await sources.folders.scoped(parent, scope, protected, nil, SourceAsk())
      var unchecked: String?

      if case .failure(.unchecked(let reason)) = container { unchecked = reason }

      guard case .success(let found) = container,
        let folder = OpenedFolder(scoped: found, path: parent, access: sources.folders)
      else {
        return .success(
          LoadedSource(
            resolved: resolved, kind: .file, folder: nil, folderNotListed: true,
            folderUnchecked: unchecked, image: file))
      }

      return .success(
        LoadedSource(
          resolved: resolved, kind: .file, folder: folder, folderNotListed: false, image: file))
    }
  }

  /// Opens the image named `name` in `folder`, as a step or a prefetch does. A file deleted since
  /// the scan reports as missing.
  @concurrent
  public static func openImage(
    in folder: OpenedFolder, named name: String, ask: SourceAsk = SourceAsk()
  ) async -> Result<OpenedImageFile, FolderFailure> {
    await folder.openFile(named: name, ask: ask)
  }

  private static func loaded(
    _ opened: OpenedSource, resolved: ResolvedSource, wanted: WantedImage?,
    types: SupportedImageTypes, checked: CheckedFile?, sources: SourceResolver, ask: SourceAsk
  ) async -> Result<LoadedSource, SourceLoadFailure> {
    switch opened {
    case .file(let file):
      guard types.supports(fileName: file.name) else {
        return .failure(.notAnImage(name: file.name))
      }

      var loaded = await loadFile(
        file, resolved: resolved, wanted: wanted, types: types, sources: sources, ask: ask)

      // A path that holds nothing now was left, not replaced.
      if let checked,
        case .file(let now, _) = await sources.folders.target(Data(resolved.file.path.utf8)),
        now != checked.identity
      {
        loaded.replacedSinceOpen = true
      }

      return .success(loaded)

    case .folder(let folder):
      var image: OpenedImageFile?

      if let wanted, types.supports(fileName: wanted.name),
        case .success(let file) = await folder.openFile(named: wanted.name, ask: ask)
      {
        image = file
      }

      return .success(
        LoadedSource(
          resolved: resolved, kind: .folder, folder: folder, folderNotListed: false, image: image))
    }
  }

  /// A file opened by the user, or restored. Its folder is opened so the scan can list its siblings.
  /// A restore asks for the image that was showing, which may be a sibling of the stored file.
  private static func loadFile(
    _ file: OpenedImageFile, resolved: ResolvedSource, wanted: WantedImage?,
    types: SupportedImageTypes, sources: SourceResolver, ask: SourceAsk
  ) async -> LoadedSource {
    let parent = (file.path as NSString).deletingLastPathComponent
    let container = await open(parent, sources, ask)

    guard case .success(.folder(let folder)) = container else {
      var unchecked: String?

      if case .failure(.unchecked(_, let reason)) = container { unchecked = reason }

      return LoadedSource(
        resolved: resolved, kind: .file, folder: nil, folderNotListed: true,
        folderUnchecked: unchecked, image: file)
    }

    var image: OpenedImageFile? = file

    if let wanted, wanted.name != file.name {
      image = nil

      if types.supports(fileName: wanted.name),
        case .success(let sibling) = await folder.openFile(named: wanted.name, ask: ask)
      {
        image = sibling
      }
    }

    return LoadedSource(
      resolved: resolved, kind: .file, folder: folder, folderNotListed: false, image: image)
  }

  /// Where the wanted image would be in the folder the stored path used to be in, for when the
  /// stored file and its bookmark are both gone.
  private static func sibling(of path: String, wanted: WantedImage?) -> String? {
    guard let wanted, !PathNames.holdsSlash(wanted.name), !wanted.name.isEmpty else { return nil }

    return ((path as NSString).deletingLastPathComponent as NSString)
      .appendingPathComponent(wanted.name)
  }

  private static func kind(of source: OpenedSource) -> SourceKind {
    switch source {
    case .file: return .file
    case .folder: return .folder
    }
  }
}
