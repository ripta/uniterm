import Foundation
import LookupPool

/// Time that moves only when a test moves it.
public final class FakeClock: @unchecked Sendable {
  private struct Timer {
    let id: Int
    let due: Duration
    let body: @Sendable () -> Void
  }

  private let lock = NSLock()
  private var now = Duration.zero
  private var timers: [Timer] = []
  private var counter = 0

  public init() {}

  public var schedule: LookupSchedule {
    { delay, body in
      let id = self.lock.withLock {
        self.counter += 1
        self.timers.append(Timer(id: self.counter, due: self.now + delay, body: body))

        return self.counter
      }

      return { self.lock.withLock { self.timers.removeAll { $0.id == id } } }
    }
  }

  public func advance(_ step: Duration) {
    let end = lock.withLock { now + step }

    while let timer = lock.withLock({ () -> Timer? in
      guard let next = timers.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) else {
        now = end
        return nil
      }

      now = next.due
      timers.removeAll { $0.id == next.id }

      return next
    }) {
      timer.body()
    }
  }
}
