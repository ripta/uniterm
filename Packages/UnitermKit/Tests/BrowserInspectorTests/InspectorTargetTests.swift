import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// A command goes only to the page target the tab owns, and a replacement needs validating again.
@MainActor
final class InspectorTargetTests: XCTestCase {
  /// A cross-site navigation swaps the page's process, and the page target is replaced with it.
  func testAReplacementTargetNeedsFreshValidation() async throws {
    let server = try await FixtureServer.start()
    let fixture = InspectorFixture()

    await fixture.load(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/")))

    let connection = InspectorConnection(webView: fixture.webView)
    let first = try await connection.connect()

    await fixture.load(url: try XCTUnwrap(URL(string: "http://localhost:\(server.port)/")))

    let swapped = await waitForState(.needsValidation, on: connection, seconds: 20)

    XCTAssertTrue(swapped, "a cross-site navigation must replace the page target")
    XCTAssertNil(connection.targetID)

    do {
      _ = try await connection.send("Console.getLoggingChannels")

      XCTFail("a replacement target must be validated first")
    } catch {
      XCTAssertEqual(error as? InspectorError, .targetNeedsValidation)
    }

    try await connection.revalidateTarget()

    XCTAssertEqual(connection.state, .ready)
    XCTAssertNotNil(connection.targetID)
    XCTAssertNotEqual(connection.targetID, first.targetID)

    let reply = try await connection.send("Console.getLoggingChannels")

    XCTAssertTrue(reply.resultJSON.contains("channels"))

    await connection.close()
  }

  func testACommittedProvisionalTargetInvalidatesTheValidatedTarget() async throws {
    try await losingTheTarget { target in
      """
      InspectorBackend.backendConnection.dispatch(JSON.stringify({
        method: "Target.didCommitProvisionalTarget",
        params: { oldTargetId: "\(target)", newTargetId: "page-replacement" } })); 0
      """
    }
  }

  func testADestroyedTargetInvalidatesTheValidatedTarget() async throws {
    try await losingTheTarget { target in
      """
      InspectorBackend.backendConnection.dispatch(JSON.stringify({
        method: "Target.targetDestroyed", params: { targetId: "\(target)" } })); 0
      """
    }
  }

  /// Feeds the frontend the event WebKit sends when a target goes away, so the bridge's loss path
  /// runs without depending on a process swap.
  private func losingTheTarget(_ event: (String) -> String) async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)
    let proof = try await connection.connect()
    let frontend = try frontendView(of: fixture.webView)

    _ = try? await frontend.evaluateJavaScript(event(proof.targetID))

    let reached = await waitForState(.needsValidation, on: connection)

    XCTAssertTrue(reached, "state \(connection.state)")
    XCTAssertNil(connection.targetID)

    do {
      _ = try await connection.send("Console.getLoggingChannels")

      XCTFail("a lost target must be validated again")
    } catch {
      XCTAssertEqual(error as? InspectorError, .targetNeedsValidation)
    }

    await connection.close()
  }
}
