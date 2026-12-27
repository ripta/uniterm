import FileWatching
import Synchronization

/// The clock of a watcher that works off the main thread, advanced by hand. A timer runs on the
/// thread that advances the clock past it, in order of due time.
public final class ManualWatchClock: WatchClock {
  private struct Timer {
    var due: Double
    var work: @Sendable () -> Void
  }

  private struct State {
    var time = 0.0
    var timers: [Timer] = []
  }

  private let state = Mutex(State())

  public init() {}

  public func now() -> Double { state.withLock { $0.time } }

  public func schedule(after delay: Double, _ work: @escaping @Sendable () -> Void) {
    state.withLock { $0.timers.append(Timer(due: $0.time + delay, work: work)) }
  }

  public func advance(by seconds: Double) {
    let target = now() + seconds

    while let work = state.withLock({ state -> (@Sendable () -> Void)? in
      let due = state.timers.indices.filter { state.timers[$0].due <= target + 0.000_001 }

      guard let next = due.min(by: { state.timers[$0].due < state.timers[$1].due }) else {
        return nil
      }

      let timer = state.timers.remove(at: next)
      state.time = max(state.time, timer.due)

      return timer.work
    }) {
      work()
    }

    state.withLock { $0.time = target }
  }
}
