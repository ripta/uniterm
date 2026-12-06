import Darwin
import XCTest

@testable import ProcessInspection

/// Whether a process has a controlling terminal, read from a real child. The child is a session
/// leader, so its terminal is exactly what the test gives it. The child says it is ready on a pipe,
/// so the test reads only once the child has acted, and no test waits on a clock.
final class ControllingTerminalTests: XCTestCase {
  private struct Spawned {
    let pid: pid_t
    let ready: Int32
    let hold: Int32
  }

  /// Spawns `/bin/sh -c script` as a new session leader with no controlling terminal. Its standard
  /// output is a pipe the test reads, and its standard input is a pipe the test holds open.
  private func spawn(_ script: String) throws -> Spawned {
    var out: [Int32] = [-1, -1]
    var gate: [Int32] = [-1, -1]

    XCTAssertEqual(pipe(&out), 0)
    XCTAssertEqual(pipe(&gate), 0)

    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?

    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)

    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }

    posix_spawn_file_actions_adddup2(&actions, gate[0], STDIN_FILENO)
    posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO)

    for descriptor in out + gate { posix_spawn_file_actions_addclose(&actions, descriptor) }

    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

    let words: [String] = ["/bin/sh", "-c", script]
    let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]

    defer { for word in arguments { free(word) } }

    var pid: pid_t = 0

    XCTAssertEqual(posix_spawn(&pid, "/bin/sh", &actions, &attributes, arguments, environ), 0)
    close(out[1])
    close(gate[0])

    return Spawned(pid: pid, ready: out[0], hold: gate[1])
  }

  private func waitUntilReady(_ child: Spawned) {
    var byte: UInt8 = 0

    XCTAssertEqual(read(child.ready, &byte, 1), 1, "the child never said it was ready")
  }

  private func finish(_ child: Spawned) {
    kill(child.pid, SIGKILL)
    close(child.hold)
    close(child.ready)

    var status: Int32 = 0

    waitpid(child.pid, &status, 0)
  }

  /// Catches a process that has no terminal read as having one, which would tell the user to resume
  /// it with `fg` in a terminal that does not exist. The child is a session leader that never
  /// opened a terminal, as a launchd job is.
  func testASessionLeaderThatOpenedNoTerminalHasNone() throws {
    let child = try spawn("echo r; exec /bin/cat")

    defer { finish(child) }

    waitUntilReady(child)

    XCTAssertEqual(ProcessInspection.hasControllingTerminal(pid: child.pid), false)
  }

  /// Catches a read that always says no. A session leader that opens a pseudo-terminal's slave
  /// without `O_NOCTTY` takes it as its controlling terminal, and the read says so. The same read of
  /// the process with no terminal, above, says no, so the two together prove it reads the
  /// process's own terminal.
  func testASessionLeaderThatOpenedAPseudoTerminalHasOne() throws {
    var master: Int32 = -1
    var slave: Int32 = -1

    XCTAssertEqual(openpty(&master, &slave, nil, nil, nil), 0)

    defer {
      close(master)
      close(slave)
    }

    guard let name = ttyname(slave) else { return XCTFail("the pseudo-terminal has no name") }

    let child = try spawn("exec 0<\(String(cString: name)); echo r; exec /bin/cat")

    defer { finish(child) }

    waitUntilReady(child)

    XCTAssertEqual(ProcessInspection.hasControllingTerminal(pid: child.pid), true)
  }

  /// Catches a pid that is gone reading as a process with no terminal.
  func testAProcessThatIsGoneReadsAsUnknown() throws {
    let child = try spawn("echo r; exec /bin/cat")

    waitUntilReady(child)
    finish(child)

    XCTAssertNil(ProcessInspection.hasControllingTerminal(pid: child.pid))
  }
}
