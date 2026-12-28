import Darwin
import Foundation
import HelperHost
import LookupWire
import XCTest

/// Makes a receive fail after a while instead of hanging the run.
func limitReads(_ socket: FramedSocket, seconds: Int = 30) {
  var time = timeval(tv_sec: seconds, tv_usec: 0)

  _ = setsockopt(
    socket.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
}

/// A folder of the test's own, by its real path, removed when the test ends.
func scratchFolder(_ test: XCTestCase) throws -> String {
  let made = FileManager.default.temporaryDirectory.appending(
    path: "uniterm-lookup-\(UUID().uuidString)")

  try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
  test.addTeardownBlock { try? FileManager.default.removeItem(at: made) }

  guard let resolved = realpath(made.path, nil) else { throw POSIXError(.ENOENT) }

  defer { free(resolved) }

  return String(cString: resolved)
}

/// A running helper with a connected channel. `UNITERM_LOOKUP_HELPER` names the one built into the
/// app, which `make test-helper-sandbox` sets. Without it the package's own build runs.
///
/// Only the thread that runs the test uses it, the test's teardown included.
final class RunningHelper: @unchecked Sendable {
  let process: HelperProcess
  let channel: LookupChannel
  private var reaped = false

  static var executable: URL {
    let named = ProcessInfo.processInfo.environment["UNITERM_LOOKUP_HELPER"] ?? ""

    return named.isEmpty ? packageExecutable : URL(fileURLWithPath: named)
  }

  static var packageExecutable: URL {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
    let products = bundle?.bundleURL.deletingLastPathComponent()

    return (products ?? URL(fileURLWithPath: ".")).appendingPathComponent("LookupHelper")
  }

  init(_ test: XCTestCase, connects: Bool = true) throws {
    process = try HelperProcess.spawn(executable: Self.executable)
    limitReads(process.socket)
    channel = LookupChannel(socket: process.socket)
    test.addTeardownBlock { [self] in end() }

    if connects { try channel.connect() }
  }

  /// Waits for the helper to exit by itself, and returns its raw `waitpid` status.
  func exitStatus() -> Int32 {
    var status: Int32 = 0

    while waitpid(process.pid, &status, 0) < 0, errno == EINTR {}

    reaped = true

    return status
  }

  private func end() {
    guard !reaped else { return }

    process.kill()
    _ = exitStatus()
  }
}
