import ChildGuardWire
import Darwin
import Foundation
import ProcessInspection

/// Ends the registered children once the app is gone. Every child is signalled first, then one
/// wait covers them all, then what is left gets SIGKILL. The whole sweep takes the grace period at
/// most, however many children there are.
///
/// Every signal goes to a process named by its ID and its start time, so a process that took a
/// recycled ID is never signalled. A leader that was reused is told apart by
/// `ProcessInspection.members`.
public struct ChildSweeper: Sendable {
  public var table: ProcessTable
  public var grace: Duration

  /// How often the wait looks at who is left.
  public var poll: Duration

  public var now: @Sendable () -> ContinuousClock.Instant
  public var sleep: @Sendable (Duration) -> Void
  public var signal: @Sendable (Int32, ProcessMember) -> Void

  public init(
    table: ProcessTable = .system, grace: Duration = .seconds(2),
    poll: Duration = .milliseconds(20),
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
    sleep: @escaping @Sendable (Duration) -> Void = { duration in
      let parts = duration.components
      var request = timespec(
        tv_sec: Int(parts.seconds), tv_nsec: Int(parts.attoseconds / 1_000_000_000))

      nanosleep(&request, nil)
    },
    signal: @escaping @Sendable (Int32, ProcessMember) -> Void = { number, member in
      _ = ProcessInspection.signal(
        number, pid: member.pid, startedMicroseconds: member.startedMicroseconds)
    }
  ) {
    self.table = table
    self.grace = grace
    self.poll = poll
    self.now = now
    self.sleep = sleep
    self.signal = signal
  }

  /// What a sweep sends a kind of child, and whom each step reaches. This is the one place that
  /// decides the scope.
  ///
  /// A driver is asked to end with SIGTERM and continued. A terminal gets what an orderly quit
  /// gives it: a continue and a hangup to every process of its session. A member that ignores the
  /// hangup, such as a `nohup` job, survives as it does after Cmd-Q. The forced end then reaches
  /// the leader's own group only, which is `login`. Change `terminalForcedScope` to `.session` to
  /// end the whole session instead.
  struct Plan {
    var first: [Int32]
    var firstScope: ProcessInspection.MemberScope
    var forcedScope: ProcessInspection.MemberScope
  }

  static let terminalForcedScope: ProcessInspection.MemberScope = .group

  static func plan(for kind: ChildKind) -> Plan {
    switch kind {
    case .exec:
      Plan(first: [SIGTERM, SIGCONT], firstScope: .group, forcedScope: .group)

    case .terminal:
      Plan(first: [SIGCONT, SIGHUP], firstScope: .session, forcedScope: terminalForcedScope)
    }
  }

  private func members(
    of child: ChildRegistration, scope: ProcessInspection.MemberScope
  ) -> [ProcessMember] {
    ProcessInspection.members(
      of: child.pid, scope: scope,
      recordedStartMicroseconds: child.startedMicroseconds, table: table)
  }

  public func sweep(_ children: [ChildRegistration]) {
    var asked: [[ProcessMember]] = []

    for child in children {
      let plan = Self.plan(for: child.kind)
      let reached = members(of: child, scope: plan.firstScope)

      for member in reached {
        for number in plan.first {
          signal(number, member)
        }
      }

      asked.append(reached)
    }

    func alive(_ member: ProcessMember) -> Bool {
      table.startMicroseconds(member.pid) == member.startedMicroseconds
    }

    let deadline = now().advanced(by: grace)

    while now() < deadline, asked.contains(where: { $0.contains(where: alive) }) {
      sleep(poll)
    }

    var forced: Set<ProcessMember> = []

    for (child, reached) in zip(children, asked) {
      let plan = Self.plan(for: child.kind)

      forced.formUnion(members(of: child, scope: plan.forcedScope))

      // A survivor of the first step is killed only when it is in the forced scope as well. A
      // terminal's members outside its leader's group are left to the hangup.
      if plan.forcedScope == plan.firstScope {
        forced.formUnion(reached.filter(alive))
      }
    }

    for member in forced {
      signal(SIGKILL, member)
    }
  }
}
