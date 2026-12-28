import AppletKit
import DirectoryTestSupport

@testable import TerminalApplet

extension TerminalApplet {
  /// Opens a shell tab in a directory that is already resolved, so its session starts at once. A
  /// test about tabs that is not about their directory uses this. The user's own New Tab waits for
  /// its directory check, and the tests of that wait use `openTab()`.
  @discardableResult
  func openResolvedTab(in path: String = "/synthetic/tab") -> AppletTabID? {
    openTab(startingIn: .testing(path), for: nil)
  }
}

extension TerminalApplet {
  /// Reopens a closed tab as the window does: it begins the reopen, resolves the tab's directories
  /// off the main thread, and finishes it. The tab takes the selection.
  func reopenTab(stamp: UInt64, resolving resolver: DirectoryResolver) async -> TabReopenResult {
    switch beginReopen(stamp: stamp) {
    case .missing:
      return .missing

    case .noDirectory:
      return reopenTab(stamp: stamp, startingIn: .none, select: true)

    case .directory(_, let hint):
      let folder: ReopenFolder

      switch await resolver.resolve(hint, as: .terminal) {
      case .start(let directory): folder = .resolved(directory)
      case .unchecked(let path, let reason):
        folder = .unchecked(hint, path: path, reason: reason)
      }

      return reopenTab(stamp: stamp, startingIn: folder, select: true)
    }
  }
}
