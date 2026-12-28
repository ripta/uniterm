/// Paces what a pane does by itself after uniterm ended its helper, so a drive that sticks each time
/// never has helpers ended and started in a loop. What the user asks for is not paced.
@MainActor
public final class RecoveryPace {
  /// How long after a pane recovered by itself before it may do so again.
  public nonisolated static let interval = 60.0

  private let scheduler: any WatchScheduler
  private var wait: (any ScheduledWork)?

  public init(scheduler: any WatchScheduler) {
    self.scheduler = scheduler
  }

  /// False while the last recovery is too recent. Otherwise starts the wait for the next one, and
  /// calls `elapsed` when it is over.
  public func begin(elapsed: @escaping @MainActor () -> Void) -> Bool {
    guard wait == nil else { return false }

    wait = scheduler.schedule(after: Self.interval) { [weak self] in
      self?.wait = nil
      elapsed()
    }

    return true
  }

  public func reset() {
    wait?.cancel()
    wait = nil
  }
}
