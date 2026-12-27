import Darwin

/// The helper's limit on open files. A process starts with a soft limit of 256, which about a
/// hundred watches of names use up, at two descriptors each.
///
/// Only the helper's limit is raised. Its profile denies starting programs, so no process inherits
/// it.
enum LookupFileLimit {
  /// The most the system lets a process set for itself while its hard limit is unlimited, or less
  /// when the hard limit or the system's limit for one process is lower. A limit that cannot be
  /// raised is kept, and a watch that finds no descriptor then fails and says so.
  static func raise() {
    var limit = rlimit()

    guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }

    var wanted = min(rlim_t(OPEN_MAX), limit.rlim_max)
    var perProcess: Int32 = 0
    var size = MemoryLayout<Int32>.size

    if sysctlbyname("kern.maxfilesperproc", &perProcess, &size, nil, 0) == 0 {
      wanted = min(wanted, rlim_t(max(perProcess, 0)))
    }

    guard wanted > limit.rlim_cur else { return }

    limit.rlim_cur = wanted
    _ = setrlimit(RLIMIT_NOFILE, &limit)
  }
}
