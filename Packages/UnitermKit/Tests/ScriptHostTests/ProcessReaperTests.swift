import Darwin
import Foundation
import ProcessInspection
import ScriptTestSupport
import XCTest

@testable import ScriptHost

/// What a reaper's guarded call reported, in order.
final class SignalResults: @unchecked Sendable {
  private let lock = NSLock()
  private var results: [ProcessInspection.SignalResult] = []

  var all: [ProcessInspection.SignalResult] { lock.withLock { results } }

  /// The live guarded call, recording what it reports.
  func live(_ number: Int32, _ pid: pid_t, _ started: Int) -> ProcessInspection.SignalResult {
    let result = ProcessInspection.signal(number, pid: pid, startedMicroseconds: started)

    lock.withLock { results.append(result) }

    return result
  }
}

/// The reaper's kill against real processes, and what it logs. These pin the fix and not the bug,
/// since no test can force the system to hand a freed process ID to another process.
final class ProcessReaperTests: XCTestCase {
  /// A child that is recorded, then execs `/bin/sleep`. It returns once the exec shows, with the
  /// record from before it.
  private func recordedChildThatExecs() async throws -> (HelperHandle, ProcessReaper.Target) {
    let gate = Pipe()
    let child = try HelperHandle.spawn(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "read line; exec /bin/sleep 30"], environment: [:],
      standardInput: .file(gate.fileHandleForReading), standardOutput: .null,
      standardError: .null, deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)])

    try gate.fileHandleForReading.close()

    let recorded = ProcessReaper.Target.reading(child.pid)

    XCTAssertEqual(recorded.identity.started, ProcessInspection.startTime(of: child.pid))

    try gate.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
    try gate.fileHandleForWriting.close()

    let deadline = Date().addingTimeInterval(10)

    while ProcessInspection.executablePath(of: child.pid) != "/bin/sleep" && Date() < deadline {
      try await Task.sleep(for: .milliseconds(1))
    }

    XCTAssertEqual(ProcessInspection.executablePath(of: child.pid), "/bin/sleep")

    return (child, recorded)
  }

  /// Catches a reaper that loses a helper which exec'd. The record from before the exec still
  /// names the process, and the live reaper ends it.
  func testTheLiveReaperEndsAChildThatExecd() async throws {
    let (child, recorded) = try await recordedChildThatExecs()

    defer { child.signal(SIGKILL) }

    ProcessReaper.live.killNow(recorded)

    let exit = try await child.waitForExit()

    XCTAssertEqual(exit, .signalled(SIGKILL))
  }

  /// Catches a live reaper that kills by a start time checked to the second, or by the process ID
  /// alone. A record one microsecond off, in the same second, must send nothing.
  ///
  /// The reaper gets the off record first. The test then ends the child with SIGTERM through its
  /// handle. An exit by SIGTERM shows the reaper sent nothing. An exit by SIGKILL shows its signal
  /// landed.
  ///
  /// SIGKILL is fatal from the moment it is sent, so a SIGKILL the reaper sent wins over the later
  /// SIGTERM.
  func testTheLiveReaperLeavesAChildWhoseStartTimeIsOneMicrosecondOff() async throws {
    let (child, recorded) = try await recordedChildThatExecs()

    defer { child.signal(SIGKILL) }

    let started = recorded.startedMicroseconds
    let off = ProcessReaper.Target(
      identity: recorded.identity,
      startedMicroseconds: started % 1_000_000 < 999_999 ? started + 1 : started - 1)

    ProcessReaper.live.killNow(off)

    XCTAssertEqual(child.signal(SIGTERM), .sent)

    let exit = try await child.waitForExit()

    XCTAssertEqual(exit, .signalled(SIGTERM), "a start one microsecond off was signalled")
  }
}
