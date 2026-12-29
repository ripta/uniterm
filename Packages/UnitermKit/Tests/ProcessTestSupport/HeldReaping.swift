import Darwin
import HelperHost
import os

/// Holds a helper's reap back until the test lets it go, as a process stuck on a dead drive holds it.
///
/// A test releases it when it ends. A helper whose exit is never seen is looked for, with its socket
/// held, for as long as the test process runs.
public final class HeldReaping: Sendable {
  private struct State {
    var isHeld = true
    var pids: Set<pid_t> = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public func reaping(exitDelay: Duration = .seconds(2)) -> HelperReaping {
    HelperReaping(
      reap: { pid in
        let isHeld = self.state.withLock { state in
          state.pids.insert(pid)

          return state.isHeld
        }

        return isHeld ? nil : HelperReaping.system.reap(pid)
      }, exitDelay: exitDelay)
  }

  /// Reaps each helper it held, so a later test that counts the process's children finds none. Every
  /// one must have ended or be ending.
  public func release() {
    let pids = state.withLock { state in
      state.isHeld = false

      return state.pids
    }

    for pid in pids {
      var status: Int32 = 0

      while waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }
  }
}
