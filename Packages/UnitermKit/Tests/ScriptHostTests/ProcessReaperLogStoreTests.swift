import Darwin
import Foundation
import LogTestSupport
import OSLog
import ProcessInspection
import XCTest

@testable import ScriptHost

/// The reaper's log lines, read back from the unified log store. `make test-package` runs this
/// class in a test process of its own, so the main run's log volume cannot quarantine it.
final class ProcessReaperLogStoreTests: XCTestCase {
  /// Catches a reaper that hides a kill which fell back to the process ID, or one that failed,
  /// and one that logs a helper that was already gone. Each result goes to a made-up process ID,
  /// and nothing is signalled. It cannot show that a real helper ever takes the process ID path.
  ///
  /// The log line is the contract, and only the unified log holds it, so no cheaper layer can
  /// prove it. The test needs a readable log store for the current process. Its reads cost 1 to
  /// 3 s. It reads until the last expected entry shows, since the entries before it were written
  /// first.
  func testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper() throws {
    let since = Date()
    let cases: [(pid: pid_t, result: ProcessInspection.SignalResult)] = [
      (4401, .byToken), (4402, .byPid), (4403, .gone), (4404, .unreached), (4405, .refused),
    ]

    for (pid, result) in cases {
      let reaper = ProcessReaper.guarded(delay: .seconds(2), signal: { _, _, _ in result })

      reaper.kill(
        ProcessReaper.Target(
          identity: ProcessIdentity(pid: pid, started: 1), startedMicroseconds: 1_000_000))
    }

    let logged = try OwnLog.entries(category: "repl", since: since) { read in
      read.contains { $0.composedMessage.contains("helper 4405") }
    }

    func levels(_ pid: pid_t) -> [OSLogEntryLog.Level] {
      logged.filter { $0.composedMessage.contains("helper \(pid)") }.map(\.level)
    }

    XCTAssertEqual(levels(4401), [], "a kill by token was logged")
    XCTAssertEqual(levels(4402), [.notice], "a kill by process ID was not logged")
    XCTAssertEqual(levels(4403), [], "a helper that was gone was logged")
    XCTAssertEqual(levels(4404), [.error], "an unreached helper was not logged as an error")
    XCTAssertEqual(levels(4405), [.error], "a refused helper was not logged as an error")
  }
}
