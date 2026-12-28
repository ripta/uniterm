import Darwin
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

  /// As `resolving`, for whoever judges links.
  public static func tracing(over pool: LookupPool) -> FolderResolving {
    { folder in await resolve(folder, over: pool, tracing: true) }
  }

  /// `tracing` also says which parts of the path are links, which takes a look at each of them.
  /// Without it the answer says nothing of links. The walk is made even when the whole path could
  /// not be opened, since it may show that only what a link leads to did not answer.
  static func resolve(
    _ folder: String, over pool: LookupPool, for asker: LookupAsker = .noPane,
    priority: LookupPriority = .normal, again: Bool = false, tracing: Bool = false
  ) async -> FolderResolution {
    guard let path = LookupPath(folder) else { return .gone }

    let whole = await pool.answer(
      .open(path), for: asker, priority: priority, skippingRestartWait: again)
    let opened = resolution(of: whole)

    guard tracing, opened != .notUTF8, var walk = LinkWalk(folder) else { return opened }

    while let next = walk.next {
      guard let part = LookupPath(next) else { return .gone }

      let answer = await pool.answer(
        .info(part, followsLink: false), for: asker, priority: priority, links: .report,
        skippingRestartWait: again)

      switch seen(at: part, by: answer) {
      case .plain(let identity):
        walk.passed(identity)

      case .missing:
        walk.missing()

      case .unchecked(let reason):
        return .unchecked(reason)

      case .link:
        let followed = await pool.answer(
          .open(part), for: asker, priority: priority, skippingRestartWait: again)
        let target = resolution(of: followed)

        if case .unchecked(let reason) = target { return walk.unfollowed(reason) }

        if target.isUnchecked { return target }

        walk.linked(
          to: target.realPath.flatMap { real in identity(of: followed).map { (real, $0) } })
      }
    }

    return walk.conclude(opened, identity: identity(of: whole))
  }

  private static func identity(of answer: LookupAnswer) -> FileIdentity? {
    guard case .yes(.opened(let opened, _)) = answer else { return nil }

    return FileIdentity(device: opened.info.device, inode: opened.info.inode)
  }

  /// What stands at one part of a path, by a look that follows no link.
  enum Part: Equatable {
    case plain(FileIdentity)
    case link, missing
    case unchecked(String)
  }

  static func seen(at path: LookupPath, by answer: LookupAnswer) -> Part {
    switch answer {
    case .yes(.info(let info, _)):
      return info.kind == .link
        ? .link : .plain(FileIdentity(device: info.device, inode: info.inode))

    // A link above the part asked about was not there when the parts before it were looked at.
    case .yes(.link(let at, _)):
      return at == path ? .link : .unchecked(LinkWalk.changedReason)

    case .no(.posix(ENOENT)), .no(.posix(ENOTDIR)):
      return .missing

    case .no(.posix(ELOOP)):
      return .link

    case .no(.posix(EACCES)), .no(.posix(EPERM)):
      return .unchecked("A folder on its path may not be searched.")

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes, .no:
      return .unchecked("A part of its path could not be looked at.")
    }
  }

  static func resolution(of answer: LookupAnswer) -> FolderResolution {
    switch answer {
    case .yes(.opened(let opened, let reached)):
      guard let real = (opened.realPath ?? reached).text else { return .notUTF8 }

      return .real(
        path: real, comparison: PathComparison(isCaseSensitive: opened.isCaseSensitive),
        isFolder: opened.info.kind == .folder, links: nil)

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes, .no:
      return .gone
    }
  }
}
