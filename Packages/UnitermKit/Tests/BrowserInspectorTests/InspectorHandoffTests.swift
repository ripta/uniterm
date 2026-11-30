import WebKit
import XCTest

@testable import BrowserInspector

/// What happens when the user opens Web Inspector on a tab a hidden session holds. The user's
/// inspector wins. The tests open it the way WebKit's own menu does, by showing the view's
/// inspector.
@MainActor
final class InspectorHandoffTests: XCTestCase {
  func testUserOpeningInspectorStopsAdmissionBeforeCleanupAndLateRepliesCannotReviveIt()
    async throws
  {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .measurement, admission: .measurement)

    _ = try await connection.connect()

    let slow = Task { @MainActor in
      try await connection.send("Runtime.evaluate", paramsJSON: InspectorConnectionTests.busy)
    }

    while connection.inFlightCommands == 0 { await Task.yield() }

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()

    XCTAssertTrue(try inspector.isVisible(), "the user can still open Web Inspector on the tab")
    XCTAssertEqual(connection.state, .handedOff, "admission stops as the window appears")
    XCTAssertEqual(connection.inFlightCommands, 0)
    XCTAssertNil(connection.lastCleanup, "cleanup has not finished when admission stops")

    do {
      _ = try await slow.value

      XCTFail("a pending command must end with the bridge")
    } catch {
      XCTAssertEqual(error as? InspectorError, .bridgeEnded(.userInspector))
    }

    do {
      _ = try await connection.send("Runtime.evaluate", paramsJSON: #"{"expression":"1"}"#)

      XCTFail("a command after the handoff must be refused")
    } catch {
      XCTAssertEqual(error as? InspectorError, .bridgeEnded(.userInspector))
    }

    await connection.end()

    XCTAssertEqual(connection.lastCleanup, .confirmed)

    let frontend = try XCTUnwrap(try inspector.frontendView())
    let bridge = try await frontend.evaluateJavaScript(
      "window.\(InspectorBridgeScript.globalName).alive")

    XCTAssertEqual(bridge as? Bool, false, "the bridge is retired in the frontend")

    let forged =
      #"{"session":"old","gen":1,"seq":999,"kind":"event","method":"Console.messageAdded","params":{}}"#
    let before = connection.ingressStats

    _ = try await frontend.evaluateJavaScript(
      "window.webkit.messageHandlers.\(InspectorConnection.handlerName).postMessage(\(jsString(forged))); 0"
    )

    for _ in 0..<2000 where connection.ingressStats.rejected == before.rejected {
      await Task.yield()
    }

    XCTAssertEqual(
      connection.ingressStats.rejectionsByReason["inactive"], 1,
      "a message from the stopped session is refused")
    XCTAssertEqual(connection.state, .handedOff, "a late message revives nothing")
    XCTAssertEqual(connection.ingressStats.accepted, before.accepted)

    await connection.close()
  }

  func testReconnectWaitsForTheUserInspectorToClose() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)
    let first = try await connection.connect()
    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()

    let reached = await waitForState(.handedOff, on: connection)

    XCTAssertTrue(reached)

    do {
      _ = try await connection.connect()

      XCTFail("connect must wait for the user's inspector to close")
    } catch {
      XCTAssertEqual(error as? InspectorError, .userInspectorOpen)
    }

    try inspector.hide()

    let second = try await connection.connect()

    XCTAssertGreaterThan(second.generation, first.generation)

    let reply = try await connection.send("Console.getLoggingChannels")

    XCTAssertTrue(reply.resultJSON.contains("channels"))

    await connection.close()
  }

  /// The shipped frontend enables Console for itself. A handoff that switched it off would leave
  /// the user's inspector blind to the page's warnings, and the frontend does not switch it back
  /// on when it is shown.
  func testHandoffLeavesTheDomainsTheFrontendOwnsAlone() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let frontend = try frontendView(of: fixture.webView)

    func warnings(atLeast count: Int) async throws -> Int {
      var seen = 0

      for _ in 0..<2000 where seen < count {
        let value = try await frontend.evaluateJavaScript("WI.consoleManager.warningCount")

        seen = (value as? Int) ?? 0
      }

      return seen
    }

    _ = try await fixture.webView.evaluateJavaScript("console.warn('before'); 0")

    let beforeHandoff = try await warnings(atLeast: 1)

    XCTAssertEqual(beforeHandoff, 1, "the frontend had enabled Console itself")

    try PrivateInspector.attach(to: fixture.webView).inspector.show()
    await connection.end()

    XCTAssertEqual(connection.lastCleanup, .confirmed)

    _ = try await fixture.webView.evaluateJavaScript("console.warn('after'); 0")

    let afterHandoff = try await warnings(atLeast: 2)

    XCTAssertEqual(afterHandoff, 2, "the user's inspector still sees the page's warnings")

    await connection.close()
  }

  /// The user closes their inspector while the old session's cleanup is still running, and the
  /// controller connects again at once. The new session must come up whole.
  func testAReconnectDuringCleanupIsNotOverwrittenByTheOldCleanup() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()

    XCTAssertEqual(connection.state, .handedOff)
    XCTAssertNil(connection.lastCleanup, "the old cleanup has not run yet")

    try inspector.hide()

    let second = try await connection.connect()

    XCTAssertEqual(connection.state, .ready, "the old cleanup must not end the new session")
    XCTAssertEqual(connection.generation, second.generation)
    XCTAssertEqual(connection.targetID, second.targetID)

    let reply = try await connection.send("Console.getLoggingChannels")

    XCTAssertTrue(reply.resultJSON.contains("channels"))

    await connection.close()
  }

  /// A reload takes the bridge with its document. There is no bridge to clean, and the session
  /// ends for the reason it ended.
  func testAFrontendReloadEndsTheSessionAsFrontendGone() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let frontend = try frontendView(of: fixture.webView)

    frontend.reload()

    let reached = await waitForState(.ended(.frontendGone), on: connection)

    XCTAssertTrue(reached, "state \(connection.state)")

    await connection.end()

    XCTAssertEqual(connection.lastCleanup, .notNeeded)

    await connection.close()
  }
}

func jsString(_ text: String) -> String {
  let data = try! JSONSerialization.data(withJSONObject: [text])
  let array = String(decoding: data, as: UTF8.self)

  return String(array.dropFirst().dropLast())
}
