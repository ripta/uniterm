import Darwin
import Foundation
import XCTest

@testable import ProcessInspection

/// Holds the rule that tells a group or session of a recorded leader from a recycled leader pid.
/// A signal sent on a wrong answer reaches an unrelated process.
final class ProcessMembersTests: XCTestCase {
  private struct Entry {
    var started: Int
    var group: pid_t
    var session: pid_t
  }

  private func table(_ live: [pid_t: Entry]) -> ProcessTable {
    ProcessTable(
      pids: { Array(live.keys) + [getpid()] },
      startMicroseconds: { live[$0]?.started ?? ($0 == getpid() ? 1 : nil) },
      group: { $0 == getpid() ? getpgrp() : live[$0]?.group },
      session: { $0 == getpid() ? getsid(0) : live[$0]?.session })
  }

  func testTheMembersOfARecordedLeadersGroupAreThoseInThatGroup() {
    let world = table([
      50: Entry(started: 500, group: 50, session: 50),
      51: Entry(started: 501, group: 50, session: 50),
      52: Entry(started: 502, group: 52, session: 50),
    ])

    XCTAssertEqual(
      Set(
        ProcessInspection.members(
          of: 50, scope: .group, recordedStartMicroseconds: 500, table: world)),
      [
        ProcessMember(pid: 50, startedMicroseconds: 500),
        ProcessMember(pid: 51, startedMicroseconds: 501),
      ])

    XCTAssertEqual(
      Set(
        ProcessInspection.members(
          of: 50, scope: .session, recordedStartMicroseconds: 500, table: world
        )
        .map(\.pid)),
      [50, 51, 52])
  }

  func testAnotherProcessThatHoldsTheLeadersPidMeansTheGroupIsEmpty() {
    let world = table([
      50: Entry(started: 999, group: 50, session: 50),
      51: Entry(started: 998, group: 50, session: 50),
    ])

    XCTAssertEqual(
      ProcessInspection.members(
        of: 50, scope: .group, recordedStartMicroseconds: 500, table: world), [])
    XCTAssertEqual(
      ProcessInspection.members(
        of: 50, scope: .session, recordedStartMicroseconds: 500, table: world), [])
  }

  func testAGoneLeaderStillNamesItsSurvivingMembers() {
    let world = table([51: Entry(started: 501, group: 50, session: 50)])

    XCTAssertEqual(
      ProcessInspection.members(
        of: 50, scope: .group, recordedStartMicroseconds: 500, table: world),
      [ProcessMember(pid: 51, startedMicroseconds: 501)])
  }

  func testAProcessWithoutAStartTimeIsLeftOut() {
    let world = table([
      50: Entry(started: 500, group: 50, session: 50)
    ])
    let zombie = ProcessTable(
      pids: { [50, 51] },
      startMicroseconds: { world.startMicroseconds($0) },
      group: { $0 == getpid() ? getpgrp() : 50 },
      session: { $0 == getpid() ? getsid(0) : 50 })

    XCTAssertEqual(
      ProcessInspection.members(
        of: 50, scope: .group, recordedStartMicroseconds: 500, table: zombie),
      [ProcessMember(pid: 50, startedMicroseconds: 500)])
  }

  func testTheCallersOwnGroupAndSessionAreNeverReported() {
    let world = table([:])

    XCTAssertEqual(
      ProcessInspection.members(
        of: getpgrp(), scope: .group, recordedStartMicroseconds: 1, table: world), [])
    XCTAssertEqual(
      ProcessInspection.members(
        of: getsid(0), scope: .session, recordedStartMicroseconds: 1, table: world), [])
  }

  func testInitAndNothingBelowItAreNeverReported() {
    let world = table([1: Entry(started: 1, group: 1, session: 1)])

    for id in [pid_t(1), 0, -3] {
      XCTAssertEqual(
        ProcessInspection.members(
          of: id, scope: .group, recordedStartMicroseconds: 1, table: world), [])
    }
  }

  func testTheRealTableNamesAChildInItsOwnGroup() throws {
    var attributes: posix_spawnattr_t?

    posix_spawnattr_init(&attributes)
    posix_spawnattr_setpgroup(&attributes, 0)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))

    defer { posix_spawnattr_destroy(&attributes) }

    var pid: pid_t = 0
    let arguments = [strdup("/bin/sleep"), strdup("60"), nil]

    defer { for pointer in arguments { free(pointer) } }

    XCTAssertEqual(posix_spawn(&pid, "/bin/sleep", nil, &attributes, arguments, environ), 0)

    defer {
      kill(pid, SIGKILL)

      var status: Int32 = 0

      waitpid(pid, &status, 0)
    }

    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: pid))

    XCTAssertEqual(
      ProcessInspection.members(of: pid, scope: .group, recordedStartMicroseconds: started),
      [ProcessMember(pid: pid, startedMicroseconds: started)])
    XCTAssertEqual(
      ProcessInspection.members(of: pid, scope: .group, recordedStartMicroseconds: started + 1),
      [])
  }

  /// A leader that exits leaves its session to a member, and the member still names the old
  /// session. The reuse rule rests on the kernel not handing a pid out while a group or session
  /// still carries it. XNU's `forkproc` skips a candidate pid that `pghash_exists_locked` or
  /// `session_find_locked` finds, in addition to a live process. Were that false, a new process
  /// could take the leader's pid with a later start time. The rule would then read the session as
  /// empty, the sweep would skip its members, and no process would be signalled by mistake.
  func testASessionOutlivesItsLeaderAndItsMembersAreStillFound() throws {
    var attributes: posix_spawnattr_t?
    var actions: posix_spawn_file_actions_t?
    var descriptors: [Int32] = [0, 0]

    // The leader would exit as soon as it names its member, and a zombie has no start time to
    // read. It waits instead for this pipe to close, which the test does once it has the time.
    var release: [Int32] = [0, 0]

    XCTAssertEqual(pipe(&descriptors), 0)
    XCTAssertEqual(pipe(&release), 0)

    posix_spawnattr_init(&attributes)
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
    posix_spawn_file_actions_adddup2(&actions, descriptors[1], 1)
    posix_spawn_file_actions_adddup2(&actions, release[0], 0)
    posix_spawn_file_actions_addclose(&actions, release[1])
    posix_spawn_file_actions_addclose(&actions, descriptors[0])

    defer {
      posix_spawnattr_destroy(&attributes)
      posix_spawn_file_actions_destroy(&actions)
    }

    var leader: pid_t = 0
    let arguments = [
      strdup("/bin/sh"), strdup("-c"), strdup("sleep 120 </dev/null >/dev/null & echo $!; read _"),
      nil,
    ]

    defer { for pointer in arguments { free(pointer) } }

    XCTAssertEqual(posix_spawn(&leader, "/bin/sh", &actions, &attributes, arguments, environ), 0)
    Darwin.close(descriptors[1])
    Darwin.close(release[0])

    var buffer = [UInt8](repeating: 0, count: 32)
    let count = read(descriptors[0], &buffer, buffer.count)

    Darwin.close(descriptors[0])

    let member = try XCTUnwrap(
      pid_t(
        String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self).trimmingCharacters(
          in: .whitespacesAndNewlines)))

    defer { kill(member, SIGKILL) }

    let started = ProcessInspection.startTimeMicroseconds(of: leader)

    Darwin.close(release[1])

    var status: Int32 = 0

    waitpid(leader, &status, 0)

    let recorded = try XCTUnwrap(started, "the leader's start time could not be read")

    XCTAssertNil(ProcessInspection.startTimeMicroseconds(of: leader), "the leader still runs")
    XCTAssertEqual(getsid(member), leader, "the member does not keep the leader's session")

    let memberStarted = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: member))

    XCTAssertEqual(
      ProcessInspection.members(of: leader, scope: .session, recordedStartMicroseconds: recorded),
      [ProcessMember(pid: member, startedMicroseconds: memberStarted)])
  }
}
