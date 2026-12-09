import ChildGuardWire
import Darwin
import Foundation
import ProcessInspection
import XCTest

@testable import ChildGuardRuntime

/// A process table the sweep reads and signals, with a clock the sweep's waits advance. Nothing
/// here touches a real process or sleeps.
final class FakeWorld: @unchecked Sendable {
  struct Entry {
    var started: Int
    var group: pid_t
    var session: pid_t
  }

  private let lock = NSLock()
  private var live: [pid_t: Entry] = [:]
  private let base = ContinuousClock.now
  private var elapsed = Duration.zero

  private(set) var signals: [(number: Int32, pid: pid_t)] = []
  private(set) var sleeps: [Duration] = []

  /// What a delivered signal does to the world. The default ignores every signal.
  var react: @Sendable (FakeWorld, Int32, pid_t) -> Void = { _, _, _ in }

  func add(_ pid: pid_t, started: Int, group: pid_t, session: pid_t) {
    lock.lock()
    live[pid] = Entry(started: started, group: group, session: session)
    lock.unlock()
  }

  func remove(_ pid: pid_t) {
    lock.lock()
    live[pid] = nil
    lock.unlock()
  }

  func isLive(_ pid: pid_t) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    return live[pid] != nil
  }

  var table: ProcessTable {
    ProcessTable(
      pids: { [self] in
        lock.lock()
        defer { lock.unlock() }

        return Array(live.keys)
      },
      startMicroseconds: { [self] in
        lock.lock()
        defer { lock.unlock() }

        return live[$0]?.started
      },
      group: { [self] pid in
        lock.lock()
        defer { lock.unlock() }

        return pid == getpid() ? getpgrp() : live[pid]?.group
      },
      session: { [self] pid in
        lock.lock()
        defer { lock.unlock() }

        return pid == getpid() ? getsid(0) : live[pid]?.session
      })
  }

  func sweeper(grace: Duration = .seconds(2)) -> ChildSweeper {
    ChildSweeper(
      table: table, grace: grace, poll: .milliseconds(100),
      now: { [self] in
        lock.lock()
        defer { lock.unlock() }

        return base.advanced(by: elapsed)
      },
      sleep: { [self] duration in
        lock.lock()
        elapsed += duration
        sleeps.append(duration)
        lock.unlock()
      },
      signal: { [self] number, member in
        lock.lock()
        let current = live[member.pid]?.started
        lock.unlock()

        guard current == member.startedMicroseconds else { return }

        lock.lock()
        signals.append((number, member.pid))
        lock.unlock()

        react(self, number, member.pid)
      })
  }

  func signals(to pid: pid_t) -> [Int32] {
    signals.filter { $0.pid == pid }.map(\.number)
  }

  var waited: Duration { sleeps.reduce(.zero, +) }
}

/// Holds the sweep's order and its bound. The processes are fakes, so the grace period is a clock the
/// sweep advances, and a test never waits.
final class ChildSweeperTests: XCTestCase {
  func testATerminalSessionIsContinuedAndHungUpAndOnlyTheLeadersGroupIsKilled() {
    let world = FakeWorld()

    world.add(100, started: 1000, group: 100, session: 100)
    world.add(101, started: 1001, group: 101, session: 100)
    world.add(102, started: 1002, group: 102, session: 100)
    world.add(103, started: 1003, group: 100, session: 100)
    world.add(900, started: 9000, group: 900, session: 900)

    // The shell acts on the hangup. The leader and a process of its group ignore everything but
    // SIGKILL. A third process in a group of its own ignores the hangup, like a nohup job.
    world.react = { world, number, pid in
      if number == SIGHUP && pid == 101 { world.remove(pid) }
    }

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 100, startedMicroseconds: 1000, kind: .terminal)
    ])

    XCTAssertEqual(world.signals(to: 100), [SIGCONT, SIGHUP, SIGKILL])
    XCTAssertEqual(world.signals(to: 103), [SIGCONT, SIGHUP, SIGKILL])
    XCTAssertEqual(world.signals(to: 101), [SIGCONT, SIGHUP])
    XCTAssertEqual(
      world.signals(to: 102), [SIGCONT, SIGHUP], "a member that ignores the hangup was killed")
    XCTAssertEqual(world.signals(to: 900), [], "a process outside the session was signalled")
  }

  func testTheTerminalScopeIsOneValueAndWholeSessionIsAOneLineChange() {
    XCTAssertEqual(ChildSweeper.plan(for: .terminal).forcedScope, ChildSweeper.terminalForcedScope)
    XCTAssertEqual(ChildSweeper.plan(for: .terminal).firstScope, .session)
    XCTAssertEqual(ChildSweeper.plan(for: .exec).forcedScope, .group)
  }

  func testAnExecGroupGetsTermThenContThenKill() {
    let world = FakeWorld()

    world.add(200, started: 2000, group: 200, session: 1)
    world.add(201, started: 2001, group: 200, session: 1)

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 200, startedMicroseconds: 2000, kind: .exec)
    ])

    XCTAssertEqual(world.signals(to: 200), [SIGTERM, SIGCONT, SIGKILL])
    XCTAssertEqual(world.signals(to: 201), [SIGTERM, SIGCONT, SIGKILL])
  }

  func testAGroupThatEndsOnTermIsNotKilled() {
    let world = FakeWorld()

    world.add(200, started: 2000, group: 200, session: 1)

    world.react = { world, number, pid in
      if number == SIGTERM { world.remove(pid) }
    }

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 200, startedMicroseconds: 2000, kind: .exec)
    ])

    XCTAssertEqual(world.signals(to: 200), [SIGTERM])
    XCTAssertEqual(world.waited, .zero, "the sweep waited for children that had already ended")
  }

  func testTheWholeSweepWaitsAtMostTheGraceNoMatterHowManyChildren() {
    let world = FakeWorld()

    for index in 0..<20 {
      let pid = pid_t(300 + index)

      world.add(pid, started: 3000 + index, group: pid, session: 1)
    }

    let children = (0..<20).map {
      ChildRegistration(
        id: UInt32($0), pid: pid_t(300 + $0), startedMicroseconds: 3000 + $0, kind: .exec)
    }

    world.sweeper(grace: .seconds(2)).sweep(children)

    XCTAssertLessThanOrEqual(world.waited, .seconds(2) + .milliseconds(100))
    XCTAssertGreaterThanOrEqual(world.waited, .seconds(2))
  }

  func testARecycledLeaderIsNeverSignalledEvenWhenAnotherProcessHoldsItsPid() {
    let world = FakeWorld()

    // Pid 400 was a leader at 4000. Another process now has the pid and a later start time.
    world.add(400, started: 4999, group: 400, session: 400)
    world.add(401, started: 4998, group: 400, session: 400)

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 400, startedMicroseconds: 4000, kind: .exec),
      ChildRegistration(id: 2, pid: 400, startedMicroseconds: 4000, kind: .terminal),
    ])

    XCTAssertEqual(world.signals.count, 0)
    XCTAssertEqual(world.waited, .zero)
  }

  func testAGoneLeaderWithSurvivingMembersStillEndsThem() {
    let world = FakeWorld()

    world.add(501, started: 5001, group: 500, session: 1)

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 500, startedMicroseconds: 5000, kind: .exec)
    ])

    XCTAssertEqual(world.signals(to: 501), [SIGTERM, SIGCONT, SIGKILL])
  }

  func testAChildThatAlreadyEndedLeavesNothingToSignal() {
    let world = FakeWorld()

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 600, startedMicroseconds: 6000, kind: .terminal),
      ChildRegistration(id: 2, pid: 601, startedMicroseconds: 6001, kind: .exec),
    ])

    XCTAssertEqual(world.signals.count, 0)
  }

  func testAProcessThatForksDuringTheGraceIsKilledToo() {
    let world = FakeWorld()

    world.add(700, started: 7000, group: 700, session: 700)

    // The shell forks once it is continued, and the new process stays.
    world.react = { world, number, pid in
      if number == SIGCONT && pid == 700 {
        world.remove(700)
        world.add(701, started: 7001, group: 700, session: 700)
      }
    }

    world.sweeper().sweep([
      ChildRegistration(id: 1, pid: 700, startedMicroseconds: 7000, kind: .terminal)
    ])

    XCTAssertEqual(world.signals(to: 701), [SIGKILL])
  }
}
