import Dispatch
import SourceAccess
import Synchronization

/// Resolves every link in a folder's path, off the main thread, on a queue of the explorer's own.
///
/// A resolve can park its thread for as long as a dead network mount takes to answer. Requests for
/// one path share one resolve in flight, and at most `maximumInFlight` distinct paths are resolved
/// at once, so parked paths cannot use up every thread. A request beyond the bound waits in the
/// order it arrived for a slot to free. The app has one.
public final class FolderRealPaths: Sendable {
  public typealias Resolve = @Sendable (String) -> String?

  public static let defaultMaximumInFlight = 8

  private struct Parked {
    var path: String
    var continuation: CheckedContinuation<String?, Never>
  }

  private struct State {
    var running: [String: [CheckedContinuation<String?, Never>]] = [:]
    var queued: [Parked] = []
  }

  private let resolve: Resolve
  private let maximumInFlight: Int
  private let queue: DispatchQueue
  private let state = Mutex(State())

  public init(
    resolve: @escaping Resolve = { ReadScope.resolve([$0])[$0] },
    maximumInFlight: Int = FolderRealPaths.defaultMaximumInFlight
  ) {
    self.resolve = resolve
    self.maximumInFlight = max(1, maximumInFlight)
    self.queue = DispatchQueue(
      label: "dev.uniterm.file-explorer.real-path", qos: .userInitiated, attributes: .concurrent)
  }

  /// The path with every link resolved, or nil when it cannot be resolved.
  public func realPath(of path: String) async -> String? {
    await withCheckedContinuation { continuation in
      let start = state.withLock { state -> Bool in
        if state.running[path] != nil {
          state.running[path]?.append(continuation)
          return false
        }

        if state.running.count >= maximumInFlight {
          state.queued.append(Parked(path: path, continuation: continuation))
          return false
        }

        state.running[path] = [continuation]
        return true
      }

      if start { launch(path) }
    }
  }

  private func launch(_ path: String) {
    queue.async { [self] in
      finish(path, answer: resolve(path))
    }
  }

  private func finish(_ path: String, answer: String?) {
    var answered: [CheckedContinuation<String?, Never>] = []
    var started: [String] = []

    state.withLock { state in
      answered = state.running.removeValue(forKey: path) ?? []

      while state.running.count < maximumInFlight, !state.queued.isEmpty {
        let next = state.queued.removeFirst()

        if state.running[next.path] != nil {
          state.running[next.path]?.append(next.continuation)
        } else {
          state.running[next.path] = [next.continuation]
          started.append(next.path)
        }
      }
    }

    for continuation in answered { continuation.resume(returning: answer) }
    for path in started { launch(path) }
  }
}
