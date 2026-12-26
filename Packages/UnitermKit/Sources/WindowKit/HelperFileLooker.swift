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

  /// The helper opens the file, so a file that routes is one that can be read now. The open file
  /// goes with the facts, for its viewer to read.
  private static func look(at file: URL, again: Bool, over pool: LookupPool) async -> FileLook {
    guard let path = LookupPath(file.path) else { return .refused(.unreadable) }

    let answer = await pool.answer(.open(path), for: .noPane, skippingRestartWait: again)

    switch answer {
    case .yes(.opened(let opened, let reached)):
      let checked = opened.file.map {
        CheckedFile(
          file: $0,
          identity: FileIdentity(device: opened.info.device, inode: opened.info.inode))
      }

      return found(opened.info, at: reached, checked: checked)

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
