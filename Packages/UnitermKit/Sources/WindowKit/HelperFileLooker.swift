import FileRouting
import Foundation
import LookupPool
import LookupWire
import SourceAccess

/// Looks at files to open through the lookup helpers, one for each drive. A drive that stopped
/// answering holds its own helper and no thread of the app's.
public enum HelperFileLooker {
  public static func looker(over pool: LookupPool) -> FileLooker {
    { file, again in await look(at: file, again: again, over: pool) }
  }

  /// A looker for a path that a pane showed as text. The path must name the file or folder itself,
  /// with no link anywhere on it, or nothing opens, since a program chose the text and the user
  /// read only that. One open of the helper is both the check and what the viewer reads.
  public static func shown(over pool: LookupPool) -> FileLooker {
    { file, again in await look(atShown: file, again: again, over: pool) }
  }

  private static func look(atShown file: URL, again: Bool, over pool: LookupPool) async -> FileLook
  {
    let expected = PrivateAliases.expanded(file.path)

    guard PathComparison.plainComponents(of: expected) != nil, let path = LookupPath(expected)
    else {
      return .refused(.leadsElsewhere)
    }

    let answer = await pool.answer(
      .open(path), for: .noPane, links: .report, skippingRestartWait: again)

    switch answer {
    case .yes(.opened(let opened, let reached)):
      // A folder that may not be searched has no real path, and nothing shows it is the one.
      guard let real = opened.realPath?.text else { return .refused(.nothingThere) }
      guard PrivateAliases.expanded(real) == expected else { return .refused(.leadsElsewhere) }

      let look = found(opened.info, at: reached, checked: checked(opened))

      if case .refused = look { return .refused(.nothingThere) }

      return look

    case .yes(.link), .no(.posix(ELOOP)):
      return .refused(.leadsElsewhere)

    case .no:
      return .refused(.nothingThere)

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes:
      return .unchecked(LookupUnchecked.failed(EPROTO).message)
    }
  }

  private static func checked(_ opened: LookupOpened) -> CheckedFile? {
    opened.file.map {
      CheckedFile(
        file: $0, identity: FileIdentity(device: opened.info.device, inode: opened.info.inode),
        facts: CheckedFile.Facts(
          size: Int(clamping: opened.info.size),
          modified: timespec(
            tv_sec: Int(opened.info.modifiedSeconds),
            tv_nsec: Int(opened.info.modifiedNanoseconds)),
          realPath: opened.realPath?.text))
    }
  }

  /// The helper opens the file, so a file that routes is one that can be read now. The open file
  /// goes with the facts, for its viewer to read.
  private static func look(at file: URL, again: Bool, over pool: LookupPool) async -> FileLook {
    guard let path = LookupPath(file.path) else { return .refused(.unreadable) }

    let answer = await pool.answer(.open(path), for: .noPane, skippingRestartWait: again)

    switch answer {
    case .yes(.opened(let opened, let reached)):
      return found(opened.info, at: reached, checked: checked(opened))

    case .no(.posix(EACCES)), .no(.posix(EPERM)):
      // A file that may not be read still has a kind and a type, so its viewer can say why it
      // shows nothing.
      let info = await pool.answer(
        .info(path, followsLink: true), for: .noPane, skippingRestartWait: again)

      switch info {
      case .yes(.info(let info, let reached)): return found(info, at: reached)
      case .unchecked(let reason): return .unchecked(reason.message)
      default: return .refused(.unreadable)
      }

    case .no(let failure):
      return .refused(refusal(for: failure))

    case .unchecked(let reason):
      return .unchecked(reason.message)

    case .yes:
      return .unchecked(LookupUnchecked.failed(EPROTO).message)
    }
  }

  private static func found(
    _ info: LookupInfo, at reached: LookupPath, checked: CheckedFile? = nil
  ) -> FileLook {
    let kind: FileKind

    switch info.kind {
    case .regularFile: kind = .regularFile
    case .folder: kind = .folder
    default: return .refused(refusal(for: .notRegularFile(info.kind)))
    }

    let target = reached.text ?? ""

    return .found(
      FileFacts(
        kind: kind, type: info.contentType,
        targetExtension: (target as NSString).pathExtension, checked: checked))
  }

  private static func refusal(for failure: LookupFailure) -> RouteRefusal {
    switch failure {
    case .posix(let code):
      return code == ENOENT || code == ENOTDIR || code == ELOOP ? .missing : .unreadable

    case .otherFolder:
      return .nothingThere

    case .notRegularFile(let kind):
      switch kind {
      case .fifo: return .special(kind: "a FIFO")
      case .characterDevice, .blockDevice: return .special(kind: "a device")
      case .socket: return .special(kind: "a socket")
      default: return .special(kind: "not a regular file or folder")
      }
    }
  }
}
