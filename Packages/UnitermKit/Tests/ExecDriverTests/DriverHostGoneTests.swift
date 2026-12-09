import Darwin
import ExecTestSupport
import Foundation
import ProcessTestSupport
import XCTest

/// Catches a fixture driver that outlives the process that started it.
///
/// The app starts a driver in a process group of its own, and only a live app ends that group. A
/// test process that dies with no teardown leaves every blind loop of the fixture running under
/// launchd for good. Each case starts the fixture in one blind mode from a throwaway shell, kills
/// the shell with SIGKILL, and expects the fixture's looping process to end by itself.
///
/// It cannot prove the app's own side of the group. The product tests prove that.
final class DriverHostGoneTests: XCTestCase {
  private enum Target {
    /// The fixture's own process, which the shell reports.
    case driver

    /// A process the fixture started, which names itself in the file.
    case child(String)
  }

  private struct Case {
    let mode: String
    let rest: [String]
    let target: Target
  }

  private var scratch = ""

  override func setUpWithError() throws {
    scratch = NSTemporaryDirectory() + "driver-host-gone-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)

    let path = scratch

    addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
  }

  private func cases() -> [Case] {
    [
      Case(mode: "ignore-term", rest: [], target: .driver),
      Case(mode: "stall", rest: [], target: .driver),
      Case(mode: "declare", rest: ["wait:\(scratch)/never"], target: .driver),
      Case(
        mode: "record-after", rest: ["\(scratch)/release", "\(scratch)/log"], target: .driver),
      Case(
        mode: "mixed-reads", rest: ["1", "1", "1", "0", "\(scratch)/gate", ""], target: .driver),
      Case(
        mode: "grandchild", rest: ["\(scratch)/grandchild.pid"], target: .child("grandchild.pid")),
      Case(
        mode: "escaped-child", rest: ["\(scratch)/release", "\(scratch)/escaped.pid"],
        target: .child("escaped.pid")),
    ]
  }

  func testEveryBlindModeEndsWhenItsHostIsKilled() throws {
    for item in cases() {
      try check(item)
    }
  }

  private func check(_ item: Case) throws {
    let shellPid = "\(scratch)/\(item.mode).shell.pid"
    let arguments = ExecTestDriver.arguments(item.mode, type: "fixture", item.rest)

    // The shell starts the fixture in the background, so the shell is the fixture's parent, and
    // killing it leaves the fixture's process behind.
    //
    // The shell then becomes a sleep that only the kill ends. A shell that waited on the fixture
    // would end by itself when the fixture exits, as a fixture reading an empty stdin does at once.
    let host = Process()

    host.executableURL = URL(fileURLWithPath: "/bin/sh")
    host.arguments =
      ["-c", "\"$@\" </dev/null >/dev/null 2>&1 & echo $! >\"$0\"; exec sleep 3600", shellPid]
      + arguments
    try host.run()

    addTeardownBlock { [host] in
      if host.isRunning { kill(host.processIdentifier, SIGKILL) }
    }

    let targetFile: String

    switch item.target {
    case .driver: targetFile = shellPid
    case .child(let name): targetFile = "\(scratch)/\(name)"
    }

    var target: ProcessRecord?

    XCTAssertTrue(
      poll(timeout: 10) {
        guard let text = try? String(contentsOfFile: targetFile, encoding: .utf8),
          let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let record = ProcessRecord(pid: pid)
        else { return false }

        target = record
        return true
      }, "\(item.mode): the fixture's process never appeared")

    guard let target else { return }

    addTeardownBlock { ProcessSender.signal(SIGKILL, target, expecting: .token) }

    // A host that ended by itself proves nothing about a kill, and a fixture that watches it can be
    // gone before the poll above reads its pid.
    XCTAssertTrue(host.isRunning, "\(item.mode): the host ended before the test killed it")

    kill(host.processIdentifier, SIGKILL)
    host.waitUntilExit()

    XCTAssertTrue(
      poll(timeout: 10) { kill(target.pid, 0) != 0 && errno == ESRCH },
      "\(item.mode): the fixture outlived the process that started it")
  }

  /// Polls until `condition` holds or `timeout` passes. The pauses only pace the polling.
  private func poll(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if condition() { return true }

      Thread.sleep(forTimeInterval: 0.02)
    }

    return condition()
  }
}
