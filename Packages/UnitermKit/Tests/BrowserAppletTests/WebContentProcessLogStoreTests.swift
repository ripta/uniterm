import Darwin
import Foundation
import LogTestSupport
import OSLog
import ProcessInspection
import XCTest

@testable import BrowserApplet

/// The content-process kill's log lines, read back from the unified log store. `make test-package`
/// runs this class in a test process of its own, so the main run's log volume cannot quarantine it.
final class WebContentProcessLogStoreTests: XCTestCase {
  /// Catches a kill that hides a fall back to the id or a failure, and one that logs a process
  /// that was already gone. Each result goes to a made-up id, and nothing is signalled. It cannot
  /// show that a real content process ever takes the id path.
  ///
  /// The log line is the contract, and only the unified log holds it, so no cheaper layer can
  /// prove it. The test needs a readable log store for the current process. Its reads cost 1 to
  /// 3 s. It reads until the last expected entry shows, since the entries before it were written
  /// first.
  func testAKillLogsThePidPathAndFailuresButNotAGoneProcess() throws {
    let since = Date()
    let cases: [(pid: pid_t, result: ProcessInspection.SignalResult)] = [
      (4501, .byToken), (4502, .byPid), (4503, .gone), (4504, .unreached), (4505, .refused),
    ]

    for (pid, result) in cases {
      let process = WebContentProcess(
        pathOf: { _ in contentPath }, identify: { madeUp($0) }, signal: { _, _ in result })

      process.kill(madeUp(pid))
    }

    let logged = try OwnLog.entries(category: "browser", since: since) { read in
      read.contains { $0.composedMessage.contains("process 4505") }
    }

    func levels(_ pid: pid_t) -> [OSLogEntryLog.Level] {
      logged.filter { $0.composedMessage.contains("process \(pid)") }.map(\.level)
    }

    XCTAssertEqual(levels(4501), [], "a kill by token was logged")
    XCTAssertEqual(levels(4502), [.notice], "a kill by id was not logged")
    XCTAssertEqual(levels(4503), [], "a process that was gone was logged")
    XCTAssertEqual(levels(4504), [.error], "an unreached process was not logged as an error")
    XCTAssertEqual(levels(4505), [.error], "a refused process was not logged as an error")
  }
}
