import AppKit
import TerminalTestSupport
import Theme
import XCTest

@testable import TerminalSurface

/// What an engine does with the start it is given, and what a second start asks of libghostty.
@MainActor
final class TerminalEngineStartTests: XCTestCase {
  private var sandbox: URL!

  override func setUp() async throws {
    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-start-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: sandbox)
  }

  /// Catches an engine that goes on after libghostty failed to start. It must throw the error the
  /// app's launch failure message reports, before it writes a config file. The alert itself is
  /// the app's, reached through the same error.
  func testAFailedStartThrowsAndWritesNoConfig() throws {
    let failed = TerminalEngineStart(code: 1, environment: BaseEnvironment([:]))
    let config = sandbox.appending(path: "config", directoryHint: .isDirectory)
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }

    XCTAssertThrowsError(
      try GhosttyTerminalEngine(
        start: failed, base: BaseEnvironment([:]),
        configStore: TerminalConfigStore(directory: config),
        paneCommandDirectory: TestTerminal.helper, scriptAddress: nil, palette: .latte,
        pasteboard: pasteboard)
    ) { error in
      guard case TerminalEngineError.initFailed(let code) = error else {
        return XCTFail("threw \(error), not initFailed")
      }

      XCTAssertEqual(code, 1)
    }

    XCTAssertFalse(
      FileManager.default.fileExists(atPath: config.path), "the failed engine wrote its config")
  }

  /// Catches a second start that asks for another resources directory and silently gets the
  /// first one, which libghostty keeps for the process. The same directory returns the first
  /// start.
  func testASecondStartWithAnotherDirectoryThrows() throws {
    let first = try TestTerminal.start()

    XCTAssertEqual(
      try TerminalEngineStart.start(resourcesDirectory: TestTerminal.resources).code, first.code)
    XCTAssertEqual(
      try TerminalEngineStart.start(resourcesDirectory: TestTerminal.resources).environment,
      first.environment)

    XCTAssertThrowsError(
      try TerminalEngineStart.start(resourcesDirectory: sandbox.appending(path: "other-ghostty"))
    ) { error in
      guard case TerminalEngineError.startedWithOtherOptions = error else {
        return XCTFail("threw \(error), not startedWithOtherOptions")
      }
    }
  }
}
