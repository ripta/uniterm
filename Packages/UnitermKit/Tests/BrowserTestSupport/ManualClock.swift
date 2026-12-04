import Foundation
import Synchronization

/// A clock a test moves by hand. A sleep returns only when the test advances the clock past its
/// deadline, so a bound of seconds never costs seconds.
public final class ManualClock: Clock, Sendable {
  public struct Instant: InstantProtocol, Sendable {
    public var offset: Duration

    public init(offset: Duration = .zero) { self.offset = offset }

    public func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }

    public func duration(to other: Instant) -> Duration { other.offset - offset }

    public static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private struct Sleeper {
    var deadline: Instant
    var continuation: CheckedContinuation<Void, Error>
  }

  private struct State {
    var now = Instant()
    var sleepers: [UInt64: Sleeper] = [:]
    var cancelled: Set<UInt64> = []
    var next: UInt64 = 0
  }

  private let state = Mutex(State())

  public init() {}

  public var now: Instant { state.withLock { $0.now } }

  public var minimumResolution: Duration { .zero }

  /// How many sleeps wait on the clock now.
  public var sleeping: Int { state.withLock { $0.sleepers.count } }

  public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
    let id = state.withLock { state -> UInt64 in
      state.next += 1

      return state.next
    }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let outcome = state.withLock { state -> Int in
          if state.cancelled.remove(id) != nil { return 2 }

          if deadline <= state.now { return 1 }

          state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)

          return 0
        }

        if outcome == 1 { continuation.resume() }

        if outcome == 2 { continuation.resume(throwing: CancellationError()) }
      }
    } onCancel: {
      let sleeper = state.withLock { state -> Sleeper? in
        if let sleeper = state.sleepers.removeValue(forKey: id) { return sleeper }

        state.cancelled.insert(id)

        return nil
      }

      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  /// Moves the clock forward and wakes every sleep whose deadline has passed.
  public func advance(by duration: Duration) {
    let due = state.withLock { state -> [Sleeper] in
      state.now = state.now.advanced(by: duration)

      let ready = state.sleepers.filter { $0.value.deadline <= state.now }

      for key in ready.keys { state.sleepers[key] = nil }

      return Array(ready.values)
    }

    for sleeper in due { sleeper.continuation.resume() }
  }
}
