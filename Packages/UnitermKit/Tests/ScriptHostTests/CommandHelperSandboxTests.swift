import ControllerTestSupport
import Darwin
import Foundation
import ScriptTestSupport
import StatusKit
import XCTest

@testable import ScriptHost

/// Checks the `uniterm` command built into the app. `make test-helper-sandbox` names it with
/// `UNITERM_COMMAND_HELPER`. Without the variable the test skips, since a package build has no
/// bundle command.
///
/// The app accepts a controller run only from the bundle's own command, matched by its code hash.
/// That match means nothing if dyld can load other code into the command first. With System
/// Integrity Protection on, the command's hardened runtime makes dyld drop the loader variables.
/// With it off, the command removes them itself by re-exec when it starts. Either way the image
/// that runs a script holds none.
///
/// The command holds one entitlement, for unsigned executable memory, so that `--allow ffi-jit`
/// still runs under the hardened runtime.
final class CommandHelperSandboxTests: XCTestCase {
  private var shippedCommand: URL? {
    ProcessInfo.processInfo.environment["UNITERM_COMMAND_HELPER"].flatMap {
      $0.isEmpty ? nil : URL(fileURLWithPath: $0)
    }
  }

  /// Catches a shipped command signed without the hardened runtime, or with an entitlement that
  /// lets dyld variables in, and a command that runs with a `DYLD_` key in its environment.
  ///
  /// The command runs a script that prints its own environment, with `DYLD_INSERT_LIBRARIES`
  /// naming an ad hoc signed library of the test's own. With SIP on, dyld drops the variable and
  /// the library never loads. With SIP off, the library loads into the first image, and the
  /// command then removes the variable by re-exec. A SIP-off CI runner printed `ran-clean
  /// library-loaded=yes`, so library validation did not kill the command.
  ///
  /// The test still accepts a command killed before `main`, since a later macOS release may change
  /// library validation. The probe prints one line that names which happened, so a CI log records
  /// it.
  @MainActor
  func testTheShippedCommandCarriesTheHardenedRuntimeAndStartsCleanUnderInjection() async throws {
    guard let command = shippedCommand else {
      throw XCTSkip(
        "UNITERM_COMMAND_HELPER names no shipped command. Run make test-helper-sandbox.")
    }

    let identity = try XCTUnwrap(CodeIdentity.ofFile(at: command), "the command is not signed")

    XCTAssertTrue(identity.hasHardenedRuntime, "the shipped command has no hardened runtime")
    XCTAssertFalse(identity.allowsLoaderVariables, "the shipped command lets dyld variables in")

    let work = try ControllerFixtures.temporaryFolder()

    defer { try? FileManager.default.removeItem(at: work) }

    let library = try Self.makeInjectionLibrary(in: work)
    let script = work.appendingPathComponent("environment.janet")

    try Data((LoaderInjection.probe + "\n").utf8).write(to: script)

    let directory = try ScriptFixtures.makeSocketDirectory()
    let center = StatusCenter()
    let host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) })

    host.start()
    recordTestProcessAsSessionRoot(host)

    defer {
      host.stop()
      try? FileManager.default.removeItem(at: directory)
    }

    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }

    environment["UNITERM_SOCKET"] = nil
    environment["DYLD_INSERT_LIBRARIES"] = library.path

    let run = try await ScriptFixtures.finish(
      try HelperHandle.spawn(
        executable: command,
        arguments: ["run", "--allow", "env", "--socket", host.instanceAddress, script.path],
        environment: environment,
        deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)]))

    let loaded = run.standardError.contains(Self.injectionBanner)

    switch run.exit {
    case .exited(0):
      XCTAssertEqual(run.standardOutput, LoaderInjection.cleanReport, run.standardError)
      print("loader-probe: outcome=ran-clean library-loaded=\(loaded ? "yes" : "no")")

    case .signalled(let signal):
      XCTAssertEqual(run.standardOutput, "", "the command ran before it was killed")
      print("loader-probe: outcome=killed-before-main signal=\(signal) library-loaded=no")

    case .exited(let status):
      XCTAssertEqual(run.standardOutput, "", "the command ran and failed: \(run.standardError)")
      XCTAssertTrue(run.standardError.contains("dyld"), run.standardError)
      print("loader-probe: outcome=killed-before-main status=\(status) library-loaded=no")
    }
  }

  private static let injectionBanner = "UNITERM-TEST-LIBRARY-LOADED"

  /// An ad hoc signed library whose initializer writes `injectionBanner` to standard error. It is
  /// not Apple's. A SIP-off CI runner loaded it into the hardened command, so library validation
  /// did not refuse an ad hoc signed library there.
  private static func makeInjectionLibrary(in folder: URL) throws -> URL {
    let source = folder.appendingPathComponent("injected.c")
    let library = folder.appendingPathComponent("injected.dylib")

    try Data(
      """
      #include <stdio.h>
      __attribute__((constructor)) static void injected(void) {
        fputs("\(injectionBanner)\\n", stderr);
      }
      """.utf8
    ).write(to: source)

    for (tool, arguments) in [
      ("/usr/bin/clang", ["-dynamiclib", "-o", library.path, source.path]),
      ("/usr/bin/codesign", ["--force", "--sign", "-", library.path]),
    ] {
      let process = Process()

      process.executableURL = URL(fileURLWithPath: tool)
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()

      guard process.terminationStatus == 0 else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: library.path])
      }
    }

    return library
  }

  /// Catches a shipped command that the kernel kills when JIT code runs, as it does under the
  /// hardened runtime without the entitlement for unsigned executable memory. The sample maps
  /// machine code that returns 42 and calls it, so it fails when the command is signed otherwise.
  @MainActor
  func testTheShippedCommandRunsJITCodeWhenAllowed() async throws {
    guard let command = shippedCommand else {
      throw XCTSkip(
        "UNITERM_COMMAND_HELPER names no shipped command. Run make test-helper-sandbox.")
    }

    let directory = try ScriptFixtures.makeSocketDirectory()
    let center = StatusCenter()
    let host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) })

    host.start()
    recordTestProcessAsSessionRoot(host)

    defer {
      host.stop()
      try? FileManager.default.removeItem(at: directory)
    }

    let process = try ScriptFixtures.start(
      socket: host.instanceAddress, script: ScriptFixtures.script("jit-sample"),
      allow: ["ffi-jit", "ffi-use"], executable: command)
    let run = try await ScriptFixtures.finish(process)

    if case .signalled(let signal) = run.exit {
      XCTFail("the command was killed by signal \(signal)")
    }

    XCTAssertEqual(run.status, 0, run.standardError)
    XCTAssertEqual(run.standardOutput, "42\n", run.standardError)
  }

  /// Catches a shipped command whose `open` fails under the hardened runtime, or that sends a
  /// relative path as written. The command runs in a folder with a relative argument, and the app
  /// receives the folder's real path joined to it. This also shows the bundle command carries the
  /// `open` command at all, since an older build answers an unknown command with the usage status.
  @MainActor
  func testTheShippedCommandResolvesARelativePathForOpen() async throws {
    guard let command = shippedCommand else {
      throw XCTSkip(
        "UNITERM_COMMAND_HELPER names no shipped command. Run make test-helper-sandbox.")
    }

    let directory = try ScriptFixtures.makeSocketDirectory()
    let center = StatusCenter()
    let opener = ShippedOpenRecorder()
    let host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) })

    host.fileOpener = opener
    host.start()
    recordTestProcessAsSessionRoot(host)

    let requests = host.permissionRequests
    let answering = requests.changes.add {
      for row in requests.rows { requests.decide(row.id, .allowOnce) }
    }

    defer {
      withExtendedLifetime(answering) {}
      host.stop()
      try? FileManager.default.removeItem(at: directory)
    }

    let resolved = try XCTUnwrap(realpath(directory.path, nil))

    defer { free(resolved) }

    let run = try await ScriptFixtures.finish(
      try HelperHandle.spawn(
        executable: command, arguments: ["open", "--socket", host.instanceAddress, "relative.txt"],
        environment: ProcessInfo.processInfo.environment, directory: directory,
        deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)]))

    XCTAssertEqual(run.status, 0, run.standardError)
    XCTAssertEqual(opener.paths, [[String(cString: resolved) + "/relative.txt"]])
  }
}

@MainActor
private final class ShippedOpenRecorder: ScriptFileOpening {
  private(set) var paths: [[String]] = []

  func open(_ paths: [String], from caller: ScriptCaller?, approval: ScriptOpenApproval) {
    self.paths.append(paths)
  }
  func label(of caller: ScriptCaller) -> String? { nil }

  var admitsOpen: Bool { true }
}
