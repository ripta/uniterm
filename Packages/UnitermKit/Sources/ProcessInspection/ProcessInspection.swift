import Darwin
import Foundation

/// Reads process information from the system, and signals a process only while it is the one a
/// caller recorded. It has no dependencies, so any module can use it.
///
/// `proc_pidinfo` refuses a setuid-root process, such as the `/usr/bin/login` that libghostty
/// spawns, for a caller that is not root. `sysctl(KERN_PROC_PID)` reads it.
public enum ProcessInspection {
  /// The start time of the given process, in seconds since epoch. Returns nil when the process
  /// does not exist, has exited, or the system refuses the query.
  public static func startTime(of pid: pid_t) -> Int? {
    guard let info = record(of: pid) else { return nil }

    return Int(info.kp_proc.p_starttime.tv_sec)
  }

  /// The start time of the given process, in microseconds since epoch. Returns nil when the process
  /// does not exist, has exited, or the system refuses the query.
  ///
  /// A later process that takes a freed pid starts later, unless the system clock was set back in
  /// between. So a pid and this time name one process. An exec keeps both.
  public static func startTimeMicroseconds(of pid: pid_t) -> Int? {
    guard let info = record(of: pid) else { return nil }

    let started = info.kp_proc.p_starttime

    return Int(started.tv_sec) * 1_000_000 + Int(started.tv_usec)
  }

  /// What a query about one process found.
  public enum Liveness: Equatable, Sendable {
    /// The process exists and is not a zombie.
    case running(started: Int)

    /// The system answered, and no running process has the ID.
    case gone

    /// The system refused or failed the query, so nothing is known.
    case unreadable
  }

  /// Tells a process that is gone from one that cannot be read. `startTimeMicroseconds` returns nil
  /// for both. A caller that acts on a death needs the difference.
  public static func liveness(of pid: pid_t) -> Liveness {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size

    guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return .unreadable }

    guard size == MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { return .gone }

    guard info.kp_proc.p_stat != CChar(SZOMB) else { return .gone }

    let started = info.kp_proc.p_starttime

    return .running(started: Int(started.tv_sec) * 1_000_000 + Int(started.tv_usec))
  }

  /// The parent PID and start time of the given process. Returns nil when the process does not
  /// exist, has no parent, or the system refuses the query.
  public static func parent(of pid: pid_t) -> (pid: pid_t, started: Int)? {
    guard let info = record(of: pid) else { return nil }

    let parentPid = info.kp_eproc.e_ppid

    guard parentPid > 0 else { return nil }

    guard let started = startTime(of: parentPid) else { return nil }

    return (pid: parentPid, started: started)
  }

  /// True when a process with the given ID and start time is running.
  public static func isRunning(pid: pid_t, started: Int) -> Bool {
    guard let actual = startTime(of: pid) else { return false }

    return actual == started
  }

  /// The executable path of the given process. Returns nil when the process does not exist or the
  /// system refuses the query.
  public static func executablePath(of pid: pid_t) -> String? {
    executablePath(of: pid, reading: pathBytes)
  }

  /// `reading` stands in for the kernel's answer, which a test sets to a path the disk cannot hold.
  static func executablePath(of pid: pid_t, reading: (pid_t) -> [UInt8]?) -> String? {
    reading(pid).flatMap(decodedPath)
  }

  private static func pathBytes(of pid: pid_t) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    let length = proc_pidpath(pid, &buffer, UInt32(MAXPATHLEN))

    guard length > 0 else { return nil }

    return Array(buffer.prefix(Int(length)))
  }

  /// Nil for a path that is not valid UTF-8, which is never repaired into another file's path.
  static func decodedPath(_ bytes: [UInt8]) -> String? {
    String(validating: bytes, as: UTF8.self)
  }

  /// The name the kernel keeps for the given process, which is the last component of the path it
  /// ran, cut to the kernel's limit. Returns nil when the process does not exist.
  public static func name(of pid: pid_t) -> String? {
    var buffer = [UInt8](repeating: 0, count: 256)
    let length = proc_name(pid, &buffer, UInt32(buffer.count))

    guard length > 0 else { return nil }

    return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
  }

  /// The arguments the given process was started with, program name first. They are only what the
  /// process was told: a program may rewrite them in its own memory, and a script an interpreter
  /// runs is named only here. Returns nil when the process does not exist or the system refuses
  /// the query. The environment is never read past.
  public static func arguments(of pid: pid_t) -> [String]? {
    var limit: Int32 = 0
    var size = MemoryLayout<Int32>.size
    var argmax: [Int32] = [CTL_KERN, KERN_ARGMAX]

    guard sysctl(&argmax, 2, &limit, &size, nil, 0) == 0, limit > 0 else { return nil }

    var buffer = [UInt8](repeating: 0, count: Int(limit))
    var length = buffer.count
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]

    guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0 else { return nil }

    return parseArguments(Array(buffer.prefix(length)))
  }

  /// Reads the `KERN_PROCARGS2` layout: a native-endian argument count, the executable path, NULs
  /// that pad the path and its terminator to a multiple of 8 bytes, then that many NUL-terminated
  /// arguments. The padding is skipped by that rule alone, so an empty first argument is read as
  /// one. A count that the bytes cannot hold is nil, and no argument is read from the environment
  /// that follows.
  static func parseArguments(_ bytes: [UInt8]) -> [String]? {
    let header = MemoryLayout<Int32>.size

    guard bytes.count > header else { return nil }

    var count: Int32 = 0

    withUnsafeMutableBytes(of: &count) { $0.copyBytes(from: bytes[0..<header]) }

    guard count >= 0 else { return nil }

    var index = header

    while index < bytes.count, bytes[index] != 0 { index += 1 }

    let pathLength = index - header
    let padded = (pathLength + 1 + 7) / 8 * 8

    index = header + padded

    var arguments: [String] = []

    while arguments.count < Int(count) {
      guard index < bytes.count else { return nil }

      var end = index

      while end < bytes.count, bytes[end] != 0 { end += 1 }

      guard end < bytes.count else { return nil }

      arguments.append(String(decoding: bytes[index..<end], as: UTF8.self))
      index = end + 1
    }

    return arguments
  }

  /// The direct children of the given process that are alive now. A child that exits or forks
  /// while this runs may be missing or new by the time the caller looks at it.
  public static func children(of pid: pid_t) -> [pid_t] {
    var capacity = 64

    while true {
      var buffer = [pid_t](repeating: 0, count: capacity)

      // The call returns a count of PIDs, not bytes.
      let count = Int(proc_listchildpids(pid, &buffer, Int32(capacity * MemoryLayout<pid_t>.size)))

      guard count > 0 else { return [] }

      if count < capacity { return buffer.prefix(count).filter { $0 > 0 } }

      capacity *= 2
    }
  }

  /// The kernel's record of a live process. For a PID that does not exist, sysctl succeeds but
  /// returns no bytes, so the size and the PID are both checked.
  ///
  /// A zombie has exited and only waits for its parent to collect it. It still has a record, but
  /// it is not running, so a socket it left behind must carry none of its authority.
  static func record(of pid: pid_t) -> kinfo_proc? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size

    guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }

    guard size == MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { return nil }

    guard info.kp_proc.p_stat != CChar(SZOMB) else { return nil }

    return info
  }
}
