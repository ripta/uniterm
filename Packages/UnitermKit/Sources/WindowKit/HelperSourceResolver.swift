import Foundation
import LookupPool
import LookupWire
import SourceAccess

/// Finds a viewer's file again through the lookup helpers, one for each drive. A drive that stopped
/// answering holds its own helper and no thread of the app's.
public enum HelperSourceResolver {
  public static func resolver(over pool: LookupPool) -> SourceResolver {
    SourceResolver(
      lookups: SourceLookups(
        look: { path, ask in await look(at: path, ask, over: pool) },
        follow: { bookmark, path, ask in await follow(bookmark, from: path, ask, over: pool) },
        make: { path, ask in await bookmark(of: path, ask, over: pool) },
        watching: HelperFileLooking(pool: pool), folders: HelperFolderAccess.over(pool)))
  }

  /// A pane waits for these, so they wait out an ended helper that has not exited.
  private static func answer(_ lookup: Lookup, _ ask: SourceAsk, over pool: LookupPool) async
    -> LookupAnswer
  {
    await pool.answer(
      lookup, for: .pane, priority: ask.isRenewal ? .background : .normal,
      skippingRestartWait: ask.again)
  }

  private static func look(at path: String, _ ask: SourceAsk, over pool: LookupPool) async
    -> SourcePathLook
  {
    guard let asked = LookupPath(path) else {
      return .refused(path.utf8.count > LookupProtocol.maxPathBytes ? ENAMETOOLONG : EINVAL)
    }

    switch await answer(.info(asked, followsLink: true), ask, over: pool) {
    case .yes(.info(let info, let reached)):
      return .there(
        FileIdentity(device: info.device, inode: info.inode), at: reached.text ?? path,
        isFolder: info.kind == .folder)

    case .no(.posix(let code)):
      return .refused(code)

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes, .no(.notRegularFile), .no(.otherFolder):
      return .unchecked(LookupUnchecked.failed(EPROTO).message)
    }
  }

  private static func follow(
    _ bookmark: Data, from path: String, _ ask: SourceAsk, over pool: LookupPool
  ) async -> SourceBookmarkLook {
    switch await answer(.resolveBookmark(bookmark, hint: LookupPath(path)), ask, over: pool) {
    case .yes(.resolved(let found, let isStale, let isInTrash)):
      // A name that is not text could not be opened by the viewers, which take paths as text.
      guard let text = found.text else { return .nowhere }

      return .found(text, isStale: isStale, isInTrash: isInTrash)

    case .no:
      return .nowhere

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes:
      return .unchecked(LookupUnchecked.failed(EPROTO).message)
    }
  }

  private static func bookmark(of path: String, _ ask: SourceAsk, over pool: LookupPool) async
    -> Data?
  {
    guard let asked = LookupPath(path),
      case .yes(.bookmark(let data)) = await answer(.makeBookmark(asked), ask, over: pool)
    else { return nil }

    return data
  }
}
