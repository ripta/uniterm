import LookupPool
import LookupWire
import SourceAccess

/// Where folders lead, asked of the lookup helpers, so a drive that stops answering holds no thread
/// of the app's.
///
/// The path is the system's for the folder, opened with every link followed. A folder that may not
/// be searched has none, and is named by the path walked to it.
public enum LookupFolderResolver {
  public static func resolving(over pool: LookupPool) -> FolderResolving {
    { folder in await resolve(folder, over: pool) }
  }

  static func resolve(
    _ folder: String, over pool: LookupPool, for asker: LookupAsker = .noPane,
    priority: LookupPriority = .normal, again: Bool = false
  ) async -> FolderResolution {
    guard let path = LookupPath(folder) else { return .gone }

    return resolution(
      of: await pool.answer(
        .open(path), for: asker, priority: priority, skippingRestartWait: again))
  }

  static func resolution(of answer: LookupAnswer) -> FolderResolution {
    switch answer {
    case .yes(.opened(let opened, let reached)):
      guard let real = (opened.realPath ?? reached).text else { return .notUTF8 }

      return .real(
        path: real, comparison: PathComparison(isCaseSensitive: opened.isCaseSensitive),
        isFolder: opened.info.kind == .folder)

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes, .no:
      return .gone
    }
  }
}
