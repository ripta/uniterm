import Darwin
import ProcessInspection
import XCTest

@testable import ProcessInspection

/// What the process readers report for a live process, a missing one, and one that has exited but
/// was not yet collected. Every liveness check in the script host rests on these answers.
final class ProcessInspectionTests: XCTestCase {
  /// Catches a missing process read as one that started at second zero. For a PID with no
  /// process, sysctl succeeds and returns an empty record, which must read as no process.
  func testAProcessThatDoesNotExistHasNoStartTimeAndNoParent() {
    let missing: pid_t = 999_999

    XCTAssertNil(ProcessInspection.startTime(of: missing))
    XCTAssertNil(ProcessInspection.startTimeMicroseconds(of: missing))
    XCTAssertNil(ProcessInspection.parent(of: missing))
    XCTAssertFalse(ProcessInspection.isRunning(pid: missing, started: 0))
  }

  /// Catches a zombie read as running. A peer that exited keeps a kernel record until its parent
  /// collects it, and a child that inherited its socket would otherwise keep its authority for that
  /// long. The child here has exited and is left uncollected on purpose.
  func testAnExitedProcessThatIsNotYetCollectedIsNotRunning() throws {
    var pid: pid_t = 0
    let path = "/usr/bin/true"
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]

    defer {
      for word in argv { free(word) }
    }

    XCTAssertEqual(posix_spawn(&pid, path, nil, nil, &argv, environ), 0)

    let started = ProcessInspection.startTime(of: pid)
    var exited = siginfo_t()

    XCTAssertEqual(waitid(P_PID, id_t(pid), &exited, WEXITED | WNOWAIT), 0)

    defer {
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }

    XCTAssertEqual(kill(pid, 0), 0, "the child was collected before the check")
    XCTAssertNil(ProcessInspection.startTime(of: pid), "a zombie reported a start time")
    XCTAssertNil(ProcessInspection.startTimeMicroseconds(of: pid), "a zombie reported a start")
    XCTAssertNil(ProcessInspection.parent(of: pid), "a zombie reported a parent")
    XCTAssertFalse(ProcessInspection.isRunning(pid: pid, started: started ?? 0))
  }

  /// Catches a reader that cannot see a live process. The test process has a start time, a
  /// parent, and reads as running under that start time.
  func testTheTestProcessHasAStartTimeAndAParent() throws {
    let started = try XCTUnwrap(ProcessInspection.startTime(of: getpid()))
    let microseconds = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: getpid()))

    XCTAssertEqual(microseconds / 1_000_000, started, "the two readers disagree on the second")
    XCTAssertEqual(ProcessInspection.parent(of: getpid())?.pid, getppid())
    XCTAssertTrue(ProcessInspection.isRunning(pid: getpid(), started: started))
    XCTAssertFalse(ProcessInspection.isRunning(pid: getpid(), started: started - 1))
  }

  /// Catches a child list that misses a live child, lists a process that is not one, or reads a
  /// count of PIDs as a count of bytes. The child is a real `sleep`.
  func testChildrenAndNameOfARealChild() throws {
    var pid: pid_t = 0
    let path = "/bin/sleep"
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("30"), nil]

    defer {
      for word in argv { free(word) }
    }

    XCTAssertEqual(posix_spawn(&pid, path, nil, nil, &argv, environ), 0)

    defer {
      kill(pid, SIGKILL)

      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }

    XCTAssertTrue(ProcessInspection.children(of: getpid()).contains(pid))
    XCTAssertEqual(ProcessInspection.name(of: pid), "sleep")
    XCTAssertEqual(ProcessInspection.children(of: pid), [])
  }

  /// Catches a name or a child list for a PID with no process.
  func testAProcessThatDoesNotExistHasNoNameAndNoChildren() {
    XCTAssertNil(ProcessInspection.name(of: 999_999))
    XCTAssertEqual(ProcessInspection.children(of: 999_999), [])
  }

  /// Catches a reader that takes the environment for arguments, or reads past a count the bytes
  /// cannot hold. Only the first `argc` strings after the executable path are arguments.
  func testTheArgumentLayoutYieldsOnlyTheCountedArguments() {
    var bytes = withUnsafeBytes(of: Int32(2)) { Array($0) }

    bytes += Array("/usr/bin/python3".utf8) + [UInt8](repeating: 0, count: 8)
    bytes += Array("python3".utf8) + [0] + Array("good.py".utf8) + [0]
    bytes += Array("SECRET=1".utf8) + [0]

    XCTAssertEqual(ProcessInspection.parseArguments(bytes), ["python3", "good.py"])

    var short = withUnsafeBytes(of: Int32(5)) { Array($0) }

    short += Array("/bin/x".utf8) + [0, 0] + Array("x".utf8) + [0]

    XCTAssertNil(ProcessInspection.parseArguments(short))
    XCTAssertNil(ProcessInspection.parseArguments([1, 0]))
  }

  /// Catches an empty first argument skipped as padding, which would shift every argument and read
  /// the first environment variable as an argument. The padding is the path and its terminator
  /// rounded up to 8 bytes, and nothing more. A trailing empty argument is kept too.
  func testAnEmptyArgumentIsAnArgumentAndNeverPadding() {
    func layout(path: String, _ arguments: [String], environment: [String]) -> [UInt8] {
      var bytes = withUnsafeBytes(of: Int32(arguments.count)) { Array($0) }
      let used = path.utf8.count + 1

      bytes += Array(path.utf8) + [UInt8](repeating: 0, count: (used + 7) / 8 * 8 - used + 1)

      for text in arguments + environment { bytes += Array(text.utf8) + [0] }

      return bytes
    }

    for path in ["/bin/sleep", "/bin/x", "/usr/bin/true", "/a/seven7", "/a/eight88"] {
      XCTAssertEqual(
        ProcessInspection.parseArguments(layout(path: path, ["", "x"], environment: ["SECRET=1"])),
        ["", "x"], path)
      XCTAssertEqual(
        ProcessInspection.parseArguments(layout(path: path, ["x", ""], environment: ["SECRET=1"])),
        ["x", ""], path)
    }
  }

  /// Catches a reader that cannot read a live process the way the sheet needs. The test process's
  /// own arguments name its own executable first.
  func testTheArgumentsOfALiveProcessAreRead() throws {
    let arguments = try XCTUnwrap(ProcessInspection.arguments(of: getpid()))

    XCTAssertFalse(arguments.isEmpty)
    XCTAssertNil(ProcessInspection.arguments(of: 999_999))
  }
}

final class ProcessPathDecodingTests: XCTestCase {
  /// Catches an executable path that is repaired, and then compared or read as another file's.
  func testAPathThatIsNotUTF8IsNoPath() {
    XCTAssertNotNil(ProcessInspection.executablePath(of: getpid()))
    XCTAssertEqual(
      ProcessInspection.executablePath(of: getpid(), reading: { _ in Array("/bin/ls".utf8) }),
      "/bin/ls")
    XCTAssertNil(
      ProcessInspection.executablePath(
        of: getpid(), reading: { _ in Array("/bin/l".utf8) + [0xFF] }))
  }
}
