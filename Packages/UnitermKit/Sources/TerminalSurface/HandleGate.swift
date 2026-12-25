import os

/// Lets a thread other than the main one call into an object that the main thread frees, such as a
/// surface. A call holds the gate while it runs, and `close` waits for the one in flight, so no call
/// runs once `close` has returned.
///
/// A call must not wait for the main thread, which may be the one waiting in `close`.
final class HandleGate<Handle>: @unchecked Sendable {
  private let handle: OSAllocatedUnfairLock<Handle?>

  /// Set before `close` waits for `handle`. An unfair lock lets a thread that calls in a loop take it
  /// again ahead of the waiting one.
  private let closing = OSAllocatedUnfairLock(initialState: false)

  init(_ handle: Handle) {
    self.handle = OSAllocatedUnfairLock(uncheckedState: handle)
  }

  var isClosed: Bool { closing.withLock { $0 } }

  /// Nil once the gate is closed, and the body does not run.
  func withHandle<Value>(_ body: (Handle) -> Value) -> Value? {
    guard !isClosed else { return nil }

    return handle.withLockUnchecked { handle in
      handle.map(body)
    }
  }

  func close() {
    closing.withLock { $0 = true }
    handle.withLockUnchecked { $0 = nil }
  }
}
