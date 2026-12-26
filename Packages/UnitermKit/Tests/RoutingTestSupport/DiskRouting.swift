import AppletKit
import Darwin
import FileRouting
import Foundation

/// Classifies a path, and a test passes a reader that records what it was asked.
public typealias PathKindReader = @Sendable (URL) -> Result<FileKind, RouteRefusal>

/// What a test reads from its own disk in place of a lookup helper's look. The router itself reads
/// nothing.
public enum DiskLook {
  /// Classifies a path with `lstat`, and `stat` after a symlink. Neither opens the path.
  public static func kind(of url: URL) -> Result<FileKind, RouteRefusal> {
    var info = stat()

    guard lstat(url.path, &info) == 0 else {
      return .failure(errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable)
    }

    if info.st_mode & S_IFMT == S_IFLNK {
      guard stat(url.path, &info) == 0 else {
        return .failure(
          errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? .missing : .unreadable)
      }
    }

    switch info.st_mode & S_IFMT {
    case S_IFREG: return .success(.regularFile)
    case S_IFDIR: return .success(.folder)
    case S_IFIFO: return .failure(.special(kind: "a FIFO"))
    case S_IFCHR, S_IFBLK: return .failure(.special(kind: "a device"))
    case S_IFSOCK: return .failure(.special(kind: "a socket"))
    default: return .failure(.special(kind: "not a regular file or folder"))
    }
  }

  /// The facts a look would learn of `file`: its kind, and the type and extension of what it leads
  /// to.
  public static func look(
    at file: URL, types: any ContentTypeSystem = SystemContentTypes(),
    kind: PathKindReader = DiskLook.kind
  ) -> Result<FileFacts, RouteRefusal> {
    kind(file).map { found in
      let target = file.resolvingSymlinksInPath()

      return FileFacts(
        kind: found, type: types.identifier(of: target), targetExtension: target.pathExtension)
    }
  }
}

extension FileRouter {
  public func inspect(_ file: URL) -> FileInspection {
    switch DiskLook.look(at: file, types: types) {
    case .failure(let refusal): return .refused(refusal)
    case .success(let facts): return Self.inspection(of: file, facts: facts)
    }
  }

  public func decide(_ file: URL) -> RouteDecision {
    switch DiskLook.look(at: file, types: types) {
    case .failure(let refusal): return .refused(file: file, refusal)
    case .success(let facts): return decide(file, facts: facts)
    }
  }
}
