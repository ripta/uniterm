import Darwin
import Foundation

/// Reads the environment a process started with, from outside it.
///
/// The kernel keeps the argument and environment strings an exec was given. Later `setenv` and
/// `unsetenv` calls in the process do not change them, and dyld's removal of loader variables from
/// a hardened process does not either. So the block shows what the image that runs was exec'd with,
/// which is what a re-exec controls.
public enum ProcessEnvironment {
  /// The `KEY=value` strings of `pid`, or nil when the system will not say. A process the caller
  /// did not start is usually refused.
  public static func read(pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0

    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
      return nil
    }

    var buffer = [UInt8](repeating: 0, count: size)

    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }

    let bytes = buffer.prefix(size)
    var count: Int32 = 0

    withUnsafeMutableBytes(of: &count) { $0.copyBytes(from: bytes.prefix(4)) }

    var strings = bytes.dropFirst(4).split(separator: 0, omittingEmptySubsequences: false)
      .map { String(decoding: $0, as: UTF8.self) }

    // The executable path comes first, then padding nuls, then argc arguments, then the environment.
    strings.removeFirst()

    while strings.first == "" { strings.removeFirst() }

    strings.removeFirst(Int(count))

    return strings.filter { !$0.isEmpty }
  }
}
