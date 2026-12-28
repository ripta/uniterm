import DirectoryResolution
import Foundation
import LookupPool
import LookupWire

/// Looks up the folders the resolver asks about through the lookup helpers, one for each drive. A
/// drive that stopped answering holds its own helper and no thread of the app's.
public enum HelperFolderLooker {
  public static func look(over pool: LookupPool) -> DirectoryResolver.Look {
    { question in
      guard let path = LookupPath(question.path) else { return .notFolder }

      // A terminal's check has places of its own on each drive. Any other check has no pane that
      // shows it, so it is refused rather than kept waiting while an ended helper remains.
      let answer = await pool.answer(
        .info(path, followsLink: true), for: question.asker == .terminal ? .terminalCheck : .noPane,
        skippingRestartWait: question.skipsRestartWait)

      switch answer {
      case .yes(.info(let info, _)): return info.kind == .folder ? .folder : .notFolder
      case .yes: return .unchecked(LookupUnchecked.failed(EPROTO).message)
      case .no: return .notFolder
      case .unchecked(let reason): return .unchecked(reason.message)
      }
    }
  }
}
