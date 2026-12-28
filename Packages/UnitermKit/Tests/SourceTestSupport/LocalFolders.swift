import Darwin
import Foundation
import LookupPool
import LookupServing
import LookupWire
import SourceAccess

/// Lists and opens on this Mac's own disk in the test process, with the helper's own calls. A scoped
/// open is `ScopedOpen`'s, since the app's asks a helper.
extension FolderAccess {
  public static func testing(_ system: SystemLookups = SystemLookups()) -> FolderAccess {
    FolderAccess(
      open: { path, _ in
        if Task.isCancelled { return .failure(withdrawn(path)) }

        // The helper refuses a link on the way, such as the one macOS puts at /var.
        guard let real = realPath(path) else { return .failure(.posix(errno, path: path)) }
        guard let asked = LookupPath(real) else { return .failure(.missing(path: path)) }

        return opening(system.openHeld(asked), at: path).mapError {
          guard case .access(let error) = $0 else { return .missing(path: path) }

          return error
        }
      },
      openMember: { folder, name, _ in
        let path = (folder.path as NSString).appendingPathComponent(name)

        if Task.isCancelled { return .failure(.access(withdrawn(path))) }

        guard let real = realPath(folder.path) else { return .failure(.replaced) }
        guard let asked = LookupPath((real as NSString).appendingPathComponent(name)) else {
          return .failure(.access(.missing(path: path)))
        }

        let wanted = LookupFolderID(
          device: folder.identity.device, inode: folder.identity.inode)
        var found = system.openMember(asked, of: wanted)

        // The pool follows a link at the name, so this does too.
        if case .failure(.posix(ELOOP)) = found {
          guard let target = realPath(path), let followed = LookupPath(target) else {
            return .failure(.access(.missing(path: path)))
          }

          found = system.openHeld(followed)
        }

        return opening(found, at: path)
      },
      list: { folder, followsLinks, _ in
        AsyncStream { continuation in
          let text = followsLinks ? realPath(folder.path) ?? folder.path : folder.path

          guard let asked = LookupPath(text) else {
            continuation.yield(.failed(.replaced))
            continuation.finish()
            return
          }

          let wanted = LookupFolderID(
            device: folder.identity.device, inode: folder.identity.inode)
          let failure = system.list(asked, of: wanted, opened: { _ in true }, wanted: { true }) {
            continuation.yield(.entries($0))
          }

          switch failure {
          case nil: continuation.yield(.finished)

          case .otherFolder, .posix(ELOOP): continuation.yield(.failed(.replaced))

          case .posix(let code):
            continuation.yield(.failed(.access(.posix(code, path: folder.path))))

          case .notRegularFile:
            continuation.yield(.failed(.access(.missing(path: folder.path))))
          }

          continuation.finish()
        }
      },
      target: { bytes in
        var found = stat()
        var name = bytes.map { CChar(bitPattern: $0) }
        name.append(0)

        guard name.withUnsafeBufferPointer({ stat($0.baseAddress!, &found) }) == 0,
          found.st_mode & S_IFMT == S_IFREG
        else { return .other }

        return .file(
          FileIdentity(found),
          modified: Double(found.st_mtimespec.tv_sec)
            + Double(found.st_mtimespec.tv_nsec) / 1_000_000_000)
      },
      scoped: { path, scope, protected, folder, _ in
        let found = ScopedOpen.open(path: path, in: scope, protected: protected)

        // As the helper's walk answers: a folder on the way that is gone is a missing name, or a
        // path outside the scope when it was the scope's own. Only a folder that stands at the path
        // and is another one is told apart.
        if case .failure(.unavailable) = found { return found }

        if let folder,
          let standing = FileIdentity.at(path: (path as NSString).deletingLastPathComponent),
          standing != folder
        {
          return .failure(.otherFolder)
        }

        return found
      })
  }

  private static func withdrawn(_ path: String) -> SourceAccessError {
    .unchecked(path: path, reason: LookupUnchecked.withdrawn.message)
  }

  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }

    defer { free(resolved) }

    return String(cString: resolved)
  }

  private static func opening(
    _ found: Result<LookupOpenedFile, LookupFailure>, at path: String
  ) -> Result<PathOpening, FolderFailure> {
    switch found {
    case .failure(.otherFolder):
      return .failure(.replaced)

    case .failure(.posix(let code)):
      return .failure(.access(.posix(code, path: path)))

    case .failure(.notRegularFile(let kind)):
      let mode: mode_t = kind == .fifo ? S_IFIFO : kind == .folder ? S_IFDIR : S_IFCHR

      return .failure(
        .access(.notARegularFile(path: path, kind: SourceAccessError.kind(of: mode))))

    case .success(let opened):
      let info = opened.facts.info
      let isFolder = info.kind == .folder
      let file = opened.descriptor.map { LookupFile(descriptor: $0, device: info.device) }

      return .success(
        PathOpening(
          identity: FileIdentity(device: info.device, inode: info.inode), isFolder: isFolder,
          file: isFolder ? nil : file, size: Int(clamping: info.size),
          modified: timespec(
            tv_sec: Int(info.modifiedSeconds), tv_nsec: Int(info.modifiedNanoseconds)),
          realPath: opened.facts.realPath?.text))
    }
  }
}
