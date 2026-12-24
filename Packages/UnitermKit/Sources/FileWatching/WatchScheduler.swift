import Foundation

/// The clock and the timers of a watcher that works off the main thread. A test supplies one that
/// it advances by hand. A timer is never cancelled: its owner ignores one that no longer applies.
public protocol WatchClock: Sendable {
  /// Seconds on a clock that never goes back.
  func now() -> Double

  /// Runs `work` off the main thread after `delay` seconds.
  func schedule(after delay: Double, _ work: @escaping @Sendable () -> Void)
}

/// The real clock and a background queue.
public struct DispatchWatchClock: WatchClock {
  public init() {}

  public func now() -> Double {
    ProcessInfo.processInfo.systemUptime
  }

  public func schedule(after delay: Double, _ work: @escaping @Sendable () -> Void) {
    DispatchQueue.global(qos: .userInitiated).asyncAfter(
      deadline: .now() + max(0, delay), execute: work)
  }
}

/// Work that a scheduler has not run yet.
public protocol ScheduledWork: AnyObject {
  func cancel()
}

/// The clock and the timers a watcher uses. A test supplies one that it advances by hand, so no
/// test waits in real time for a coalescing window.
@MainActor
public protocol WatchScheduler: AnyObject {
  /// Seconds on a clock that never goes back.
  func now() -> Double

  /// Runs `work` on the main actor after `delay` seconds.
  func schedule(after delay: Double, _ work: @escaping @MainActor () -> Void) -> any ScheduledWork
}

/// The real clock and the main queue.
@MainActor
public final class DispatchWatchScheduler: WatchScheduler {
  private final class Item: ScheduledWork {
    var item: DispatchWorkItem?

    func cancel() {
      item?.cancel()
      item = nil
    }
  }

  public init() {}

  public func now() -> Double {
    ProcessInfo.processInfo.systemUptime
  }

  public func schedule(after delay: Double, _ work: @escaping @MainActor () -> Void)
    -> any ScheduledWork
  {
    let handle = Item()
    let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }

    handle.item = item
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: item)

    return handle
  }
}
