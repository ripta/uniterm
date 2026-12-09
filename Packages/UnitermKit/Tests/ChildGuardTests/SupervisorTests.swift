import ChildGuardWire
import Darwin
import Foundation
import HelperWire
import ProcessInspection
import XCTest

@testable import ChildGuardRuntime

/// What the supervisor decided, and what it said.
private final class Outcome: @unchecked Sendable {
  private let condition = NSCondition()
  private var swept: Bool?
  private var reports: [String] = []

  func finish(_ sweep: Bool) {
    condition.lock()
    swept = swept ?? sweep
    condition.broadcast()
    condition.unlock()
  }

  func say(_ text: String) {
    condition.lock()
    reports.append(text)
    condition.unlock()
  }

  /// The decision, or nil when none came in time.
  func wait(timeout: TimeInterval) -> Bool? {
    let deadline = Date().addingTimeInterval(timeout)

    condition.lock()
    defer { condition.unlock() }

    while swept == nil {
      guard condition.wait(until: deadline) else { return swept }
    }

    return swept
  }

  var said: [String] {
    condition.lock()
    defer { condition.unlock() }

    return reports
  }
}

/// A host the test controls: what the supervisor reads of it, and the watch on it.
private final class FakeHost: @unchecked Sendable {
  private let lock = NSLock()
  private var current: ProcessInspection.Liveness = .running(started: 5000)
  private let exited = DispatchSemaphore(value: 0)

  var liveness: ProcessInspection.Liveness {
    get {
      lock.lock()
      defer { lock.unlock() }

      return current
    }
    set {
      lock.lock()
      current = newValue
      lock.unlock()
    }
  }

  /// The watch's exit report, as the kernel gives it.
  func exit() { exited.signal() }

  func watch(arms: Bool = true, holds: Bool = true) -> ChildGuardMain.HostWatch {
    ChildGuardMain.HostWatch(
      arm: { arms },
      wait: { [exited] in
        exited.wait()

        return holds
      })
  }
}

/// Holds the guard's decisions with the host and the socket under the test's control. The guard
/// sweeps only when the app is confirmed gone and no stand-down is pending. Every other case ends
/// the guard without a sweep. Nothing here uses a real process, and the waits are the bounds the
/// supervisor is given.
final class SupervisorTests: XCTestCase {
  private var held: [FramedSocket] = []

  override func tearDown() {
    for socket in held { socket.shutdownAndClose() }

    held = []
  }

  private struct Rig {
    let host: FakeHost
    let outcome: Outcome
    let app: FramedSocket
  }

  /// Starts a supervisor on its own thread. `hostStarted` is what the guard was told of the app.
  private func start(
    hostStarted: Int? = 5000, watch: (FakeHost) -> ChildGuardMain.HostWatch,
    exitWait: Duration = .milliseconds(1500)
  ) throws -> Rig {
    let (app, guardSide) = try FramedSocket.pair()
    let host = FakeHost()
    let outcome = Outcome()

    held += [app, guardSide]

    let supervisor = ChildGuardMain.Supervisor(
      host: 4242, hostStarted: hostStarted, socket: guardSide,
      sweeper: ChildSweeper(table: FakeWorld().table), watch: watch(host),
      liveness: { _ in host.liveness }, report: { outcome.say($0) }, exitWait: exitWait,
      poll: .milliseconds(10), leave: { outcome.finish($0) })

    let thread = Thread { supervisor.run() }

    thread.stackSize = 1 << 20
    thread.start()

    return Rig(host: host, outcome: outcome, app: app)
  }

  func testAnExitReportedWithTheHostGoneSweeps() throws {
    let rig = try start { $0.watch() }

    rig.host.liveness = .gone
    rig.host.exit()
    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), true)
  }

  /// A watch that cannot start must not read as the app's death. The guard polls instead, and
  /// sweeps once the app is confirmed gone. Catches a guard that sweeps a running app's children.
  func testAWatchThatCannotStartDoesNotSweepWhileTheHostRuns() throws {
    let rig = try start(watch: { $0.watch(arms: false) }, exitWait: .milliseconds(200))

    XCTAssertNil(rig.outcome.wait(timeout: 0.5), "the guard decided while the app ran")

    rig.host.liveness = .gone
    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), true)
    XCTAssertTrue(rig.outcome.said.contains { $0.contains("could not start") })
  }

  func testAWatchThatFailsLaterDoesNotSweepWhileTheHostRuns() throws {
    let rig = try start(watch: { $0.watch(holds: false) }, exitWait: .milliseconds(200))

    rig.host.exit()

    XCTAssertNil(rig.outcome.wait(timeout: 0.5), "the guard swept for a failed watch")

    rig.host.liveness = .gone
    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), true)
  }

  func testAnExitReportWhileTheHostStillReadsAsRunningDoesNotSweep() throws {
    let rig = try start(watch: { $0.watch() }, exitWait: .milliseconds(300))

    rig.host.exit()
    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), false)
  }

  func testAHostThatCannotBeReadEndsTheGuardWithoutASweep() throws {
    let rig = try start { $0.watch() }

    rig.host.liveness = .unreadable
    rig.host.exit()
    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), false)
    XCTAssertTrue(rig.outcome.said.contains { $0.contains("could not be read") })
  }

  func testAHostWhoseIdentityWasNeverReadEndsTheGuardWithoutASweep() throws {
    let rig = try start(hostStarted: nil) { $0.watch() }

    XCTAssertEqual(rig.outcome.wait(timeout: 10), false)
  }

  func testAPidTakenByAnotherProcessReadsAsTheHostGone() throws {
    let rig = try start { $0.watch() }

    rig.host.liveness = .running(started: 9999)
    rig.host.exit()
    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), true)
  }

  /// After a frame the guard cannot read, a stand-down may sit unread behind it. The guard ends
  /// without a sweep, even though the app then dies. Catches a reader that parks and lets the
  /// app's exit sweep.
  func testAFrameTheGuardCannotReadEndsItWithoutASweepAndSaysSo() throws {
    let rig = try start { $0.watch() }

    try rig.app.send(FrameHeader.frame(type: 0x7F, body: Data()))

    XCTAssertEqual(rig.outcome.wait(timeout: 10), false)
    XCTAssertTrue(rig.outcome.said.contains { $0.contains("cannot read") })

    rig.host.liveness = .gone
    rig.host.exit()

    XCTAssertEqual(rig.outcome.wait(timeout: 1), false)
  }

  /// The app's stand-down reaches the guard after the exit report, because the reader is slow.
  /// The stand-down must still win. Catches a fixed drain that decides before the stream ends.
  func testAStandDownThatArrivesAfterTheExitReportStillWins() throws {
    let rig = try start { $0.watch() }

    rig.host.liveness = .gone
    rig.host.exit()

    XCTAssertNil(rig.outcome.wait(timeout: 0.6), "the guard decided before the stream ended")

    try rig.app.send(GuardMessage.standDown.frame)

    XCTAssertEqual(rig.outcome.wait(timeout: 10), false)
  }

  func testAStreamThatEndsAfterTheExitReportThenSweeps() throws {
    let rig = try start { $0.watch() }

    rig.host.liveness = .gone
    rig.host.exit()

    XCTAssertNil(rig.outcome.wait(timeout: 0.6))

    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), true)
  }

  func testASocketThatClosesWhileTheHostRunsEndsTheGuardWithoutASweep() throws {
    let rig = try start(watch: { $0.watch() }, exitWait: .milliseconds(300))

    rig.app.shutdownAndClose()

    XCTAssertEqual(rig.outcome.wait(timeout: 10), false)
  }
}
