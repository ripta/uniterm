import Darwin
import Foundation

/// The footprint of a process, read from the kernel. The interval peak catches a transient that
/// came and went, which the current value misses.
public enum Footprint {
  public struct Reading: Sendable {
    public var current: UInt64
    public var intervalPeak: UInt64
  }

  /// Starts a fresh interval for `pid`. libproc declares the call but the Swift import omits it, so
  /// the symbol is looked up by name. It returns false when this macOS lacks it.
  @discardableResult
  public static func resetPeak(of pid: pid_t) -> Bool {
    typealias Reset = @convention(c) (pid_t) -> Int32

    guard
      let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_reset_footprint_interval")
    else { return false }

    return unsafeBitCast(symbol, to: Reset.self)(pid) == 0
  }

  public static func read(of pid: pid_t) -> Reading? {
    var info = rusage_info_v4()

    let status = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
      }
    }

    guard status == 0 else { return nil }

    return Reading(
      current: info.ri_phys_footprint, intervalPeak: info.ri_interval_max_phys_footprint)
  }
}
