import ControllerPackage
import Darwin
import Foundation
import ScriptTestSupport
import XCTest

@testable import ScriptHost

/// Names and paths that are not valid UTF-8, where the app and the command act on them. Each is
/// refused, and none is repaired into text that can name another file.
final class NamesNotUTF8Tests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = try ScriptFixtures.makeSocketDirectory()
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private let invalid = Array("/synthetic/a".utf8) + [0xFF]

  /// Catches a driver package read from a repaired path, which is another folder.
  func testADriverPackageAtSuchAPathIsRefused() {
    XCTAssertThrowsError(
      try DriverPackageVerifier.verify(
        at: "/synthetic/package", runsRoot: directory, reading: { [invalid] _ in invalid })
    ) {
      XCTAssertTrue("\($0)".contains("not valid UTF-8"), "\($0)")
    }
  }

  /// Catches a native entry whose running process would be matched by a repaired path.
  func testANativeEntryAtSuchAPathIsRefused() {
    guard
      case .failure(let refusal) = ScriptHost.nativeEntryPath(
        "/synthetic/entry", reading: { [invalid] _ in invalid })
    else { return XCTFail("the entry was admitted") }

    XCTAssertTrue(refusal.text.contains("not valid UTF-8"), refusal.text)
  }

  /// Runs the command with `arguments` and `environment` as these exact bytes, which no `String` can
  /// hold, and returns its exit status and standard error.
  private func runCommand(
    _ arguments: [[UInt8]], environment: [[UInt8]] = [], invokedAs: [UInt8]? = nil
  ) throws -> (
    status: Int32, errors: String
  ) {
    func pointers(_ strings: [[UInt8]]) -> [UnsafeMutablePointer<CChar>?] {
      strings.map { bytes in
        let copy = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count + 1)

        for (index, byte) in bytes.enumerated() { copy[index] = CChar(bitPattern: byte) }

        copy[bytes.count] = 0

        return copy
      } + [nil]
    }

    let helper = ScriptFixtures.helper().path
    let argv = pointers([invokedAs ?? Array(helper.utf8)] + arguments)
    let envp = pointers(environment)

    defer { for pointer in argv + envp { pointer?.deallocate() } }

    let output = Pipe()
    var actions: posix_spawn_file_actions_t?

    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }

    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_adddup2(
      &actions, output.fileHandleForWriting.fileDescriptor, STDERR_FILENO)

    var pid = pid_t()

    XCTAssertEqual(posix_spawn(&pid, helper, &actions, nil, argv, envp), 0)
    try output.fileHandleForWriting.close()

    let errors = try output.fileHandleForReading.readToEnd() ?? Data()
    var status: Int32 = 0

    XCTAssertEqual(waitpid(pid, &status, 0), pid)

    return ((status >> 8) & 0xFF, String(decoding: errors, as: UTF8.self))
  }

  /// Catches a command that repairs an argument and then reads the file the repair names. The
  /// second run sets a loader variable, so the command starts itself again and must hand its
  /// arguments on as they were.
  func testTheCommandRefusesAnArgumentThatIsNotUTF8() throws {
    let twin = directory.appendingPathComponent("a\u{FFFD}.janet")

    try Data("(print 1)\n".utf8).write(to: twin)

    let argument = Array("\(directory.path)/a".utf8) + [0xFF] + Array(".janet".utf8)

    for environment in [[], [Array("DYLD_LIBRARY_PATH=/nonexistent".utf8)]] {
      let run = try runCommand([Array("lint".utf8), argument], environment: environment)

      XCTAssertEqual(run.status, 64, run.errors)
      XCTAssertTrue(run.errors.contains("argument 2 is not valid UTF-8"), run.errors)
    }
  }

  /// Catches a command run by a path that is not valid UTF-8 naming an argument number where it
  /// should say what is wrong and what to rename.
  func testTheCommandRunByAPathThatIsNotUTF8SaysItsOwnPathIsNot() throws {
    let path = Array("/synthetic/a".utf8) + [0xFF] + Array("/uniterm".utf8)
    let run = try runCommand([Array("lint".utf8)], invokedAs: path)

    XCTAssertEqual(run.status, 78, run.errors)
    XCTAssertTrue(run.errors.contains("uniterm's own path is not valid UTF-8"), run.errors)
  }

  /// Catches a command that connects to the socket a repaired address names.
  func testTheCommandRefusesASocketAddressThatIsNotUTF8() throws {
    let address = Array("UNITERM_SOCKET=\(directory.path)/s".utf8) + [0xFF]
    let run = try runCommand(
      [Array("open".utf8), Array("/synthetic/file".utf8)], environment: [address])

    XCTAssertEqual(run.status, 69, run.errors)
    XCTAssertTrue(run.errors.contains("UNITERM_SOCKET is not valid UTF-8"), run.errors)
  }
}
