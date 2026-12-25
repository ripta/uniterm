import Synchronization
import os

/// Watches one folder, and says when a listing of it is to be read again.
///
/// Events are filtered and merged off the main thread, so a burst costs one call of `onChange`,
/// which also runs off the main thread. A folder that never stops changing is reported once every
/// `ceiling` seconds.
public final class FolderWatcher: Sendable {
  public static let settle = 0.2
  public static let ceiling = 2.0

  private static let logger = Logger(subsystem: "dev.uniterm.app", category: "folder-watch")

  private struct State {
    var stopped = false
    var stream: FolderEventStream?

    /// The path `stream` watches.
    var path: String?

    /// True once the folder's path may lead elsewhere than when `stream` started.
    var stale = false

    /// Moves with each stream that is started, so one overtaken while it started is told apart.
    var generation = 0

    var window = BurstWindow(settle: FolderWatcher.settle, ceiling: FolderWatcher.ceiling)
    var due = 0.0
    var timerRuns = false
  }

  private let watching: FolderWatching
  private let onChange: @Sendable () -> Void
  private let state = Mutex(State())

  public init(_ watching: FolderWatching, onChange: @escaping @Sendable () -> Void) {
    self.watching = watching
    self.onChange = onChange
  }

  deinit {
    stop()
  }

  /// Watches the folder at `realPath`. It does nothing when that path is watched already and still
  /// leads where it did. Call it before reading the folder, so no change falls between the two.
  ///
  /// It can block for as long as the folder's mount takes to answer, so never call it on the main
  /// thread. No lock is held meanwhile, and `stop` returns at once.
  ///
  /// False when no stream could be started, or the watcher was stopped.
  @discardableResult
  public func arm(_ realPath: String) -> Bool {
    let (generation, watches) = state.withLock { state -> (Int?, Bool) in
      guard !state.stopped else { return (nil, false) }
      guard state.stale || state.path != realPath else { return (nil, true) }

      state.stale = false
      state.generation += 1

      return (state.generation, false)
    }

    guard let generation else { return watches }

    let base = FolderEventFilter.base(of: realPath)
    let stream = watching.open(realPath) { [weak self] events in
      self?.received(events, base: base)
    }

    if stream == nil {
      Self.logger.error("Could not watch a folder. Only focus lists it again.")
    }

    let unused = state.withLock { state -> FolderEventStream? in
      guard !state.stopped, state.generation == generation else { return stream }

      let old = state.stream
      state.stream = stream
      state.path = stream == nil ? nil : realPath

      return old
    }

    retire(unused)

    return state.withLock { !$0.stopped && $0.path == realPath }
  }

  /// Ends the watch for good. It returns at once.
  public func stop() {
    let stream = state.withLock { state -> FolderEventStream? in
      defer { state.stream = nil }
      state.stopped = true

      return state.stream
    }

    retire(stream)
  }

  private func retire(_ stream: FolderEventStream?) {
    if let stream { watching.retire(stream.end) }
  }

  private func received(_ events: FolderEvents, base: FolderEventFilter.Base) {
    var matters = false
    var movesRoot = false

    for index in 0..<events.count {
      let flags = events.flags[index]

      if FolderEventFilter.movesRoot(flags: flags) { movesRoot = true }

      if !matters {
        matters = FolderEventFilter.matters(events.paths[index], flags: flags, base: base)
      }
    }

    if movesRoot { state.withLock { $0.stale = true } }
    if matters { note() }
  }

  private func note() {
    let now = watching.clock.now()

    let delay = state.withLock { state -> Double? in
      guard !state.stopped else { return nil }

      state.due = state.window.note(at: now)

      guard !state.timerRuns else { return nil }

      state.timerRuns = true

      return state.due - now
    }

    if let delay { schedule(after: delay) }
  }

  private func schedule(after delay: Double) {
    watching.clock.schedule(after: delay) { [weak self] in self?.fire() }
  }

  /// One timer runs for a burst. A note that moved the due time makes it run again.
  private func fire() {
    let now = watching.clock.now()

    let (again, deliver) = state.withLock { state -> (Double?, Bool) in
      guard !state.stopped else { return (nil, false) }

      // A clock's sums may fall short of the due time by less than any event could matter.
      guard state.due - now < 0.000_001 else { return (state.due - now, false) }

      state.timerRuns = false
      state.window.close()

      return (nil, true)
    }

    if let again { schedule(after: again) }
    if deliver { onChange() }
  }
}
