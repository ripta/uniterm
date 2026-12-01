import ControllerTestSupport
import Darwin
import Foundation
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// Ctrl-C while a script waits on page events, through the real helper, the wire, and the real
/// host, with a stand-in for the window layer that holds the waiting call.
///
/// The helper waits in one call to the app at a time, and the call is bounded by next-events'
/// maximum timeout. The interrupt flag reaches the script when that call returns. These prove that
/// the first Ctrl-C leaves a held call alone, that the script then stops with the interrupted exit
/// status, and that the helper never prints past the wait. They cannot prove the app's own hold of
/// the call, which the browser's hub tests prove.
@MainActor
final class ScriptNextEventsInterruptTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    windows = FakeWindowAPI()

    let center = StatusCenter()

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: windows)
    host.start()

    recordTestProcessAsSessionRoot(host)
  }

  override func tearDown() async throws {
    host.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  /// Catches a Ctrl-C that is lost while a next-events call is held, or one that ends the helper
  /// before the call returns. The script sits in the held call, takes the signal, and stops once
  /// the call answers, with the interrupted exit status and no output past the wait.
  func testCtrlCDuringAHeldNextEventsStopsTheScriptWhenTheCallReturns() async throws {
    let release = AsyncStream.makeStream(of: Void.self)

    windows.commandReplies = [
      "capabilities": .record(["available": .record(["browser/events": .bool(true)])]),
      "next-events": .record([
        "events": .array([]), "cursor": .integer(0), "dropped": .integer(0),
        "kinds": .array([.string("navigation-finished")]),
      ]),
    ]
    windows.commandHold = { command, count in
      guard command == "next-events", count >= 2 else { return }

      for await _ in release.stream { return }
    }

    let process = try ScriptFixtures.start(
      socket: host.instanceAddress, script: ScriptFixtures.script("next-events-wait"))

    let held = await waitUntil { self.windows.commandCounts["next-events"] ?? 0 >= 2 }

    XCTAssertTrue(held, "the script never reached its wait")
    XCTAssertEqual(process.signal(SIGINT), .sent)
    XCTAssertTrue(process.isRunning, "the interrupt ended a script held in a call")

    release.continuation.yield()

    let run = try await ScriptFixtures.finish(process)

    XCTAssertEqual(run.exit, .exited(130), run.standardError)
    XCTAssertEqual(run.standardOutput, "ready\n")
    XCTAssertFalse(run.standardError.contains("error"), "an interrupt read as a failure")
  }
}
