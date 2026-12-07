import DirectoryTestSupport
import XCTest

@testable import TerminalSurface

/// A launch carries a resolved directory, so a raw path cannot reach a session start.
final class ResolvedLaunchTests: XCTestCase {
  /// Catches a launch whose directory type slips back to a string. The key path's type is the
  /// proof, and it stops compiling when the field is anything but a resolved directory. The
  /// check script `check-resolved-directory.sh` keeps the type from gaining a way to forge one.
  func testALaunchesDirectoryIsAResolvedDirectoryForShellsAndPrograms() {
    let path: KeyPath<TerminalLaunch, ResolvedDirectory> = \.workingDirectory

    let shell = TerminalLaunch.loginShell(workingDirectory: .testing("/synthetic/shell"))
    let program = TerminalLaunch.program(["vim"], workingDirectory: .testing("/synthetic/program"))

    XCTAssertEqual(shell[keyPath: path].path, "/synthetic/shell")
    XCTAssertEqual(program[keyPath: path].path, "/synthetic/program")
  }
}
