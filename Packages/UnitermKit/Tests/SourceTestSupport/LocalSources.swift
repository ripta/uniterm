import Darwin
import FileWatching
import FileWatchingTestSupport
import Foundation
import LookupPool
import LookupServing
import LookupWire
@_exported import SourceAccess

extension SourceResolver {
  /// A resolver that looks at this Mac's own disk in the test process, for a test that makes real
  /// files. It makes and follows bookmarks with the helper's own code.
  public static func testing() -> SourceResolver {
    SourceResolver(lookups: .testing())
  }
}

/// Answers as the app's resolver does: an error says what the pool would say of it, and a cancelled
/// lookup is withdrawn, so nothing is concluded from it.
extension SourceLookups {
  private static var withdrawn: String { LookupUnchecked.withdrawn.message }

  public static func testing(_ system: SystemLookups = SystemLookups()) -> SourceLookups {
    SourceLookups(
      look: { path, _ in
        if Task.isCancelled { return .unchecked(withdrawn) }

        var found = stat()

        guard stat(path, &found) == 0 else {
          let code = errno

          if case .unchecked(let reason) = LookupAnswer(failure: .posix(code)) {
            return .unchecked(reason.message)
          }

          return .refused(code)
        }

        return .there(
          FileIdentity(
            device: UInt64(UInt32(bitPattern: found.st_dev)), inode: found.st_ino),
          at: real(path) ?? path, isFolder: found.st_mode & S_IFMT == S_IFDIR)
      },
      follow: { bookmark, _, _ in
        if Task.isCancelled { return .unchecked(withdrawn) }

        switch system.resolveBookmark(bookmark) {
        case .success(let target):
          guard let text = target.path.text else { return .nowhere }

          return .found(text, isStale: target.isStale, isInTrash: target.isInTrash)

        case .failure(let failure):
          if case .unchecked(let reason) = LookupAnswer(failure: failure) {
            return .unchecked(reason.message)
          }

          return .nowhere
        }
      },
      make: { path, _ in
        if Task.isCancelled { return nil }

        // The helper refuses a link on the way, such as the one macOS puts at /var.
        let name = (path as NSString).lastPathComponent

        guard let folder = real((path as NSString).deletingLastPathComponent),
          let asked = LookupPath((folder as NSString).appendingPathComponent(name)),
          case .success(let data) = system.makeBookmark(asked)
        else { return nil }

        return data
      },
      watching: DiskFileLooking(), folders: .testing(system))
  }

  private static func real(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }

    defer { free(resolved) }

    return String(cString: resolved)
  }
}
