import ControllerTestSupport
import Darwin
import Foundation
import XCTest

@testable import ScriptRuntime

/// The command's clean start, held to what the planner decides and what the executor does when an
/// exec fails. Nothing here execs the test runner. The real re-exec runs in the package tests that
/// spawn the helper.
final class LoaderScrubTests: XCTestCase {
  /// Catches a scrub that counts a variable dyld never reads, or misses one it does. Xcode sets
  /// `__XPC_DYLD_` variables for an app under test, and a terminal in it passes them on.
  func testOnlyDyldVariablesAreLoaderVariables() {
    XCTAssertEqual(ControllerCommands.loaderVariables(in: ["HOME": "/", "PATH": "/bin"]), [])
    XCTAssertEqual(
      ControllerCommands.loaderVariables(
        in: [
          "DYLD_INSERT_LIBRARIES": "x", "DYLD_LIBRARY_PATH": "y",
          "__XPC_DYLD_FRAMEWORK_PATH": "z",
        ]),
      ["DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH"],
      "__XPC_DYLD_ variables mean nothing to dyld")
  }

  private func entries(_ lines: String...) -> [[UInt8]] { lines.map { Array($0.utf8) } }

  /// Catches a scrub that re-execs when nothing needs scrubbing, which would cost every start an
  /// exec, or that treats a stray marker as a loader variable.
  func testAnEnvironmentWithNoDyldKeyProceeds() {
    XCTAssertEqual(LoaderScrub.plan(entries: entries("HOME=/")), .proceed)
    XCTAssertEqual(LoaderScrub.plan(entries: []), .proceed)
    XCTAssertEqual(
      LoaderScrub.plan(entries: entries("\(LoaderScrub.marker)=1", "HOME=/")), .proceed,
      "the second image removes the marker and goes on")
    XCTAssertEqual(
      LoaderScrub.plan(entries: entries("__XPC_DYLD_FRAMEWORK_PATH=/tmp")), .proceed)
  }

  /// Catches a re-exec that keeps a DYLD_ key, drops another entry, or leaves no marker for the
  /// second image to recognize itself by.
  func testADyldKeyPlansOneReexecWithEveryDyldKeyRemoved() {
    let plan = LoaderScrub.plan(
      entries: entries(
        "DYLD_INSERT_LIBRARIES=/tmp/x.dylib", "HOME=/h", "DYLD_LIBRARY_PATH=/tmp",
        "UNITERM_SOCKET=/s", "__XPC_DYLD_FRAMEWORK_PATH=z"))

    XCTAssertEqual(
      plan,
      .reexec(
        entries: entries(
          "HOME=/h", "UNITERM_SOCKET=/s", "__XPC_DYLD_FRAMEWORK_PATH=z",
          "\(LoaderScrub.marker)=1")))
  }

  /// Catches a re-exec that rebuilds the environment through a dictionary. An entry with no `=`,
  /// a repeated key, and bytes that are not UTF-8 all go to the second image as the first held
  /// them, in order.
  func testTheReexecKeepsEntriesADictionaryWouldLose() {
    let odd: [[UInt8]] = [
      Array("NOEQUALS".utf8), Array("DUP=1".utf8), Array("DUP=2".utf8),
      Array("BYTES=".utf8) + [0xFF, 0xFE],
    ]
    let plan = LoaderScrub.plan(entries: [Array("DYLD_X=1".utf8)] + odd)

    XCTAssertEqual(plan, .reexec(entries: odd + [Array("\(LoaderScrub.marker)=1".utf8)]))
  }

  /// Catches a loop. A key that survives the one re-exec refuses the run and names the key, and
  /// the plan never asks for a second exec.
  func testAKeyThatSurvivesTheReexecRefusesAndNamesIt() {
    XCTAssertEqual(
      LoaderScrub.plan(
        entries: entries("\(LoaderScrub.marker)=1", "DYLD_LIBRARY_PATH=/tmp", "HOME=/h")),
      .refuse(key: "DYLD_LIBRARY_PATH"))
  }

  /// Catches an exec failure that goes on, or one that says nothing. A path that cannot be exec'd
  /// returns its reason, and so does a command that cannot find its own path.
  func testAFailedExecReturnsItsReasonAndNeverProceeds() {
    let missing = LoaderScrub.exec(
      path: Array("/nonexistent/uniterm".utf8), arguments: [Array("uniterm".utf8)], entries: [])

    XCTAssertEqual(missing, String(cString: strerror(ENOENT)))
    XCTAssertEqual(
      LoaderScrub.exec(path: nil, arguments: [Array("uniterm".utf8)], entries: []),
      "the command's own path is unknown")
  }

  /// Catches an in-process run that refuses over a DYLD_ key in its environment parameter. The
  /// refusal moved to process entry, so the command's code never sees the key and never refuses.
  func testARunInProcessIgnoresTheEnvironmentParameterForLoaderKeys() {
    let package = ControllerFixtures.package("janet-hello").path

    for arguments in [
      ["uniterm", "run", "--socket", "/nonexistent.sock", package],
      ["uniterm", "controller", "run", "--socket", "/nonexistent.sock", package],
    ] {
      XCTAssertNotEqual(
        ScriptHelperMain.run(
          arguments: arguments, identity: .unchecked,
          environment: ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"]),
        ScriptHelperMain.Exit.usage, "\(arguments)")
    }
  }
}
