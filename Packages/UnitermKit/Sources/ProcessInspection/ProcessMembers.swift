import Darwin
import Foundation

/// What the system says about every process, behind closures so a test can stand a fake table in
/// for it.
public struct ProcessTable: Sendable {
  /// Every process ID, zombies included.
  public var pids: @Sendable () -> [pid_t]

  /// The start time in microseconds of a live process. Nil for a process that is gone or a zombie.
  public var startMicroseconds: @Sendable (pid_t) -> Int?

  /// The process group a process belongs to.
  public var group: @Sendable (pid_t) -> pid_t?

  /// The session a process belongs to.
  public var session: @Sendable (pid_t) -> pid_t?

  public init(
    pids: @escaping @Sendable () -> [pid_t],
    startMicroseconds: @escaping @Sendable (pid_t) -> Int?,
    group: @escaping @Sendable (pid_t) -> pid_t?,
    session: @escaping @Sendable (pid_t) -> pid_t?
  ) {
    self.pids = pids
    self.startMicroseconds = startMicroseconds
    self.group = group
    self.session = session
  }

  public static let system = ProcessTable(
    pids: { ProcessInspection.allPIDs() },
    startMicroseconds: { ProcessInspection.startTimeMicroseconds(of: $0) },
    group: {
      let value = getpgid($0)

      return value > 0 ? value : nil
    },
    session: {
      let value = getsid($0)

      return value > 0 ? value : nil
    })
}

/// A process, named by its ID and the time it started, so a recycled ID is told apart.
public struct ProcessMember: Equatable, Hashable, Sendable {
  public let pid: pid_t
  public let startedMicroseconds: Int

  public init(pid: pid_t, startedMicroseconds: Int) {
    self.pid = pid
    self.startedMicroseconds = startedMicroseconds
  }
}

extension ProcessInspection {
  /// Which set of processes an ID names: the group the ID leads, or the session it leads.
  public enum MemberScope: Equatable, Sendable {
    case group
    case session
  }

  /// Every process ID in the system, zombies included. The list can be stale by the time the caller
  /// reads it.
  public static func allPIDs() -> [pid_t] {
    var capacity = 1024

    while true {
      var buffer = [pid_t](repeating: 0, count: capacity)
      let count = Int(proc_listallpids(&buffer, Int32(capacity * MemoryLayout<pid_t>.size)))

      guard count > 0 else { return [] }

      if count < capacity { return buffer.prefix(count).filter { $0 > 0 } }

      capacity *= 2
    }
  }

  /// The live processes in the group or session that `id` names, for the leader recorded with
  /// `recordedStartMicroseconds`.
  ///
  /// The system never gives a process ID to a new process while it names a group or a session that
  /// still has members. So a process with that ID and another start time means the recorded group
  /// or session is empty, and the ID is reused. The answer is then empty, and nothing of the new
  /// process is named. A leader that is gone, or the recorded one, leaves the members as they are.
  ///
  /// The rule rests on XNU's `forkproc`, which skips a candidate ID that a process, a group, or a
  /// session still holds. If that were false, a reused ID with a living group would read as empty.
  /// The sweep would then skip those members. It would never signal a process that is not a member.
  ///
  /// The caller's own group and session are never reported, and neither is process 1.
  public static func members(
    of id: pid_t, scope: MemberScope, recordedStartMicroseconds: Int,
    table: ProcessTable = .system
  ) -> [ProcessMember] {
    guard id > 1 else { return [] }

    if let current = table.startMicroseconds(id), current != recordedStartMicroseconds {
      return []
    }

    let own: pid_t? = scope == .group ? table.group(getpid()) : table.session(getpid())

    guard id != own else { return [] }

    var found: [ProcessMember] = []

    for pid in table.pids() where pid > 1 && pid != getpid() {
      let owner = scope == .group ? table.group(pid) : table.session(pid)

      guard owner == id, let started = table.startMicroseconds(pid) else { continue }

      found.append(ProcessMember(pid: pid, startedMicroseconds: started))
    }

    return found
  }
}
