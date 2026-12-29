import DirectoryResolution
import Foundation
import LookupPool
import LookupWire
import SourceAccess

/// Looks up the folders the resolver asks about through the lookup helpers, one for each drive. A
/// drive that stopped answering holds its own helper and no thread of the app's.
public enum HelperFolderLooker {
  /// Has a wait name the drive that its lookup in `pool` has reached, which a path with a link on it
  /// does not say.
  @MainActor
  public static func nameWaits(over pool: LookupPool, to reads: DriveReads = .shared) {
    reads.askLookups { path in LookupPath(path).flatMap { pool.drive(waitingOn: $0) } }
  }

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
