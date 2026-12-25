import Darwin
import Foundation
import HelperWire
import XCTest

@testable import HelperHost

/// What a helper's reader reports as its process ends, with the reap held back for as long as a
/// test says.
final class HelperProcessTests: XCTestCase {
  private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []

    let closed = DispatchSemaphore(value: 0)
    let delayed = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)

    var all: [String] { lock.withLock { names } }

    func add(_ read: HelperRead<Int>) {
      switch read {
      case .message: break
      case .violation: lock.withLock { names.append("violation") }

      case .closed:
        lock.withLock { names.append("closed") }
        closed.signal()

      case .exitDelayed:
        lock.withLock { names.append("exitDelayed") }
        delayed.signal()

      case .exited(let status):
        lock.withLock { names.append("exited \(status & 0x7F)") }
        exited.signal()
      }
    }
  }

  private final class Held: @unchecked Sendable {
    private let lock = NSLock()
    private var held = true

    var isHeld: Bool {
      get { lock.withLock { held } }
      set { lock.withLock { held = newValue } }
    }
  }

  /// A helper that never reads its socket, and stays until it is killed.
  private func spawn(_ reaping: HelperReaping) throws -> (HelperProcess, Reports) {
    let process = try HelperProcess.spawn(
      executable: URL(fileURLWithPath: "/usr/bin/yes"), reaping: reaping)
    let reports = Reports()

    process.startReading(
      threadName: "uniterm.test.reader", bodyLimit: { _ in 0 }, decode: { _, _ in 0 },
      deliver: { reports.add($0) })

    return (process, reports)
  }

  private func reapAtEnd(_ pid: pid_t) {
    addTeardownBlock {
      var status: Int32 = 0

      while waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }
  }

  /// Catches the end of the connection reported only once the process is gone, or out of order.
  func testAKillReportsTheClosedConnectionAndThenTheExit() throws {
    let (process, reports) = try spawn(.system)

    process.kill()

    XCTAssertEqual(reports.exited.wait(timeout: .now() + 30), .success)
    XCTAssertEqual(reports.all, ["closed", "exited \(SIGKILL)"])
    XCTAssertFalse(process.kill())
  }

  /// Catches an exit that is slow reported as nothing, or one reported late being lost. A process
  /// stuck in a call on a dead drive does not go when it is killed.
  func testAnExitThatIsSlowIsReportedDelayedAndStillArrives() throws {
    let held = Held()
    let system = HelperReaping.system
    let (process, reports) = try spawn(
      HelperReaping(
        reap: { held.isHeld ? nil : system.reap($0) }, exitDelay: .milliseconds(1)))

    process.kill()

    XCTAssertEqual(reports.delayed.wait(timeout: .now() + 30), .success)
    XCTAssertEqual(reports.all, ["closed", "exitDelayed"])

    held.isHeld = false

    // The exit notice has come and gone, so only the looks that follow it can find the process.
    XCTAssertEqual(reports.exited.wait(timeout: .now() + 30), .success)
    XCTAssertEqual(reports.all, ["closed", "exitDelayed", "exited \(SIGKILL)"])
  }

  private static func threadCount() -> Int {
    var threads: thread_act_array_t?
    var count: mach_msg_type_number_t = 0

    guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else {
      return 0
    }

    for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads[index]) }

    vm_deallocate(
      mach_task_self_, vm_address_t(bitPattern: threads),
      vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))

    return Int(count)
  }

  /// Catches a thread held for each ended helper that has not exited, as a reader or a wait would
  /// be. Forty of them would show as forty threads.
  func testAnEndedHelperThatHasNotExitedHoldsNoThread() throws {
    let count = 40
    let before = Self.threadCount()
    var ended: [(HelperProcess, Reports)] = []

    for _ in 0..<count {
      let (process, reports) = try spawn(
        HelperReaping(reap: { _ in nil }, exitDelay: .milliseconds(1)))

      reapAtEnd(process.pid)
      process.kill()
      ended.append((process, reports))
    }

    for (_, reports) in ended {
      XCTAssertEqual(reports.delayed.wait(timeout: .now() + 30), .success)
      XCTAssertEqual(reports.all, ["closed", "exitDelayed"])
    }

    // The queues' own threads come and go, and number far fewer than the helpers.
    XCTAssertLessThan(Self.threadCount(), before + count / 2)
  }
}
