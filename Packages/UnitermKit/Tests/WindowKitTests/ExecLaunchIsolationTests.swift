import Foundation
import RepoFiles
import XCTest

/// The structural guarantee behind "scripts cannot approve their own requests or activate Run":
/// no code a script or a driver reaches holds a path to the launch authority or to Run.
///
/// It reads the package's sources, so a change that wires a script call, a driver command, or the
/// window side of the host API to either one fails here, whatever the call is named. It cannot
/// prove the panel's buttons are pressed only by a person. That is the panel's own job.
final class ExecLaunchIsolationTests: XCTestCase {
  private static let modules = [
    "CJanet": RepoFile.folder("Packages/UnitermKit/Sources/CJanet"),
    "ExecDriver": RepoFile.folder("Packages/UnitermKit/Sources/ExecDriver"),
    "ScriptHelper": RepoFile.folder("Packages/UnitermKit/Sources/ScriptHelper"),
    "ScriptHost": RepoFile.folder("Packages/UnitermKit/Sources/ScriptHost"),
    "ScriptRuntime": RepoFile.folder("Packages/UnitermKit/Sources/ScriptRuntime"),
    "ScriptWire": RepoFile.folder("Packages/UnitermKit/Sources/ScriptWire"),
    "WindowKit": RepoFile.folder("Packages/UnitermKit/Sources/WindowKit"),
  ]

  private func files(in module: String) throws -> [URL] {
    let folder = try XCTUnwrap(Self.modules[module], "no declared folder for \(module)")

    return try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    ).filter { ["swift", "c", "h"].contains($0.pathExtension) }
  }

  /// Catches a script or driver path that names the launch authority, Run, or a declaration.
  func testNoScriptOrDriverPathReachesLaunchAuthorityOrRun() throws {
    let windowScripting = try XCTUnwrap(Self.modules["WindowKit"])
      .appendingPathComponent("WindowScripting.swift")
    let reachable =
      try ["ScriptHost", "ScriptWire", "ScriptRuntime", "ScriptHelper", "CJanet", "ExecDriver"]
      .flatMap(files)
      + [windowScripting]

    let forbidden = [
      "ExecLaunchAuthority", "launchAuthority", "runExecDriver", "declareExecDriver",
      "execAttachments", "verifyDriverPackage", "askToLaunchPackage", "ExecPackageRun", "askDriver",
      "adoptionRequests",
    ]

    XCTAssertGreaterThan(reachable.count, 20, "the sources were not found")

    for file in reachable where file.lastPathComponent != "janet.c" {
      let text = try String(contentsOf: file, encoding: .utf8)

      for name in forbidden {
        XCTAssertFalse(text.contains(name), "\(file.lastPathComponent) names \(name)")
      }
    }
  }

  /// Catches a second caller of Run or of a launch decision. Run starts only from the pane's own
  /// strip and a values sheet the user answered, and a decision comes only from the panel.
  func testRunAndDecisionsHaveOnlyTheirLocalCallers() throws {
    var runCallers: Set<String> = []
    var decideCallers: Set<String> = []

    for file in try files(in: "WindowKit") {
      let text = try String(contentsOf: file, encoding: .utf8)

      if text.contains("runExecDriver(pane)") { runCallers.insert(file.lastPathComponent) }

      if text.contains("launches.decide(") || text.contains("launchAuthority.decide(") {
        decideCallers.insert(file.lastPathComponent)
      }
    }

    XCTAssertEqual(runCallers, ["MainWindowController.swift", "MainWindowController+Exec.swift"])
    XCTAssertEqual(decideCallers, ["PendingRequestsWindowController.swift"])
  }

  /// Catches a second caller of an adoption decision. A run's request to adopt a restored group is
  /// answered only by the Pending Requests panel, so no script call can approve its own.
  func testAdoptionDecisionsComeOnlyFromThePanel() throws {
    var callers: Set<String> = []

    for file in try files(in: "WindowKit") + files(in: "ScriptHost") {
      let text = try String(contentsOf: file, encoding: .utf8)

      if text.contains("adoptionRequests.decide(") { callers.insert(file.lastPathComponent) }
    }

    XCTAssertEqual(callers, ["PendingRequestsWindowController.swift"])
  }

  /// Catches a path that starts a driver, or verifies and asks for a package launch, outside the
  /// flow that Run begins. `start` is private to its file, so a second caller fails to compile.
  /// This test also reads the package launch's own file, and fails when a verification or a prompt
  /// for one is started from anywhere else, or when the start is no longer private.
  func testThePackageLaunchPathHasOnlyItsLocalCallers() throws {
    var verifyCallers: Set<String> = []
    var askCallers: Set<String> = []
    var startCallers: Set<String> = []
    var startIsPrivate = false

    for file in try files(in: "WindowKit") {
      let name = file.lastPathComponent
      let text = try String(contentsOf: file, encoding: .utf8)

      if text.contains("verifyDriverPackage(for:")
        && name != "MainWindowController+ExecPackage.swift"
      {
        verifyCallers.insert(name)
      }

      if text.contains("askToLaunchPackage(launch") { askCallers.insert(name) }

      if text.contains("start(launch, on:") { startCallers.insert(name) }

      if text.contains("private func start(\n    _ launch: ExecLaunch") { startIsPrivate = true }
    }

    XCTAssertEqual(verifyCallers, ["MainWindowController+Exec.swift"])
    XCTAssertEqual(askCallers, ["MainWindowController+Exec.swift"])
    XCTAssertEqual(startCallers, ["MainWindowController+Exec.swift"])
    XCTAssertTrue(startIsPrivate, "the launch start is no longer private to its file")
  }
}
