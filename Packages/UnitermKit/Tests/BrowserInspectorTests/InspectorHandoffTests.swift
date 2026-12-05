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

    XCTAssertEqual(
      connection.lastCleanup, .confirmed, connection.lastCleanupFailure ?? "no failure recorded")

    let frontend = try await loadedFrontend(of: inspector)
    let bridge = try await frontend.evaluateJavaScript(
      "window.\(InspectorBridgeScript.globalName) === undefined || window.\(InspectorBridgeScript.globalName).alive === false"
    )

    XCTAssertEqual(bridge as? Bool, true, "the bridge is gone or retired in the frontend")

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
  /// on when it is shown. The handoff reopens the inspector onto the shared stores, so the count
  /// starts again with the new document.
  func testHandoffLeavesTheDomainsTheFrontendOwnsAlone() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    func warnings(atLeast count: Int) async throws -> Int {
      var seen = 0
      let end = Date().addingTimeInterval(20)

      while seen < count, Date() < end {
        let frontend = try await loadedFrontend(of: inspector)
        let value = try? await frontend.evaluateJavaScript("WI.consoleManager.warningCount")

        seen = (value as? Int) ?? 0

        if seen < count { try await Task.sleep(for: .milliseconds(25)) }
      }

      return seen
    }

    _ = try await fixture.webView.evaluateJavaScript("console.warn('before'); 0")

    let beforeHandoff = try await warnings(atLeast: 1)

    XCTAssertEqual(beforeHandoff, 1, "the frontend had enabled Console itself")

    try inspector.show()
    await connection.end()

    XCTAssertEqual(
      connection.lastCleanup, .confirmed, connection.lastCleanupFailure ?? "no failure recorded")

    _ = try await fixture.webView.evaluateJavaScript("console.warn('after'); 0")

    let afterHandoff = try await warnings(atLeast: 1)

    XCTAssertGreaterThanOrEqual(
      afterHandoff, 1, "the user's inspector still sees the page's warnings")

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

  /// The frontend of `inspector` once it has loaded, so a read never meets a document that is
  /// still on its way.
  private func loadedFrontend(of inspector: PrivateInspector) async throws -> WKWebView {
    let end = Date().addingTimeInterval(30)

    while Date() < end {
      try await Task.sleep(for: .milliseconds(100))

      if let frontend = try inspector.frontendView(), !frontend.isLoading,
        frontend.url?.scheme == "inspector-resource"
      {
        return frontend
      }
    }

    throw InspectorError.frontendNotReady("the user's inspector never loaded")
  }

  /// What the user's inspector runs on. It reads and writes nothing in the shared stores. It only
  /// asks whether the replacement is in place.
  private func storage(of inspector: PrivateInspector) async throws -> (
    replaced: Bool, indexedDB: String
  ) {
    let source =
      "return JSON.stringify([window.\(InspectorStorageIsolation.marker) === true, typeof indexedDB, typeof WI])"
    let end = Date().addingTimeInterval(30)

    while Date() < end {
      let frontend = try await loadedFrontend(of: inspector)

      if let text = try? await frontend.callAsyncJavaScript(
        source, arguments: [:], in: nil, contentWorld: .page) as? String,
        let values = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any],
        values.last as? String == "object", let replaced = values.first as? Bool,
        let kind = values.dropFirst().first as? String
      {
        return (replaced, kind)
      }
    }

    throw InspectorError.frontendNotReady("the user's inspector never answered")
  }

  private func usersInspectorStorage(of webView: WKWebView) async throws -> (
    replaced: Bool, indexedDB: String
  ) {
    let inspector = try PrivateInspector.attach(to: webView).inspector

    try inspector.show()

    defer { try? inspector.hide() }

    return try await storage(of: inspector)
  }

  /// Catches the hidden frontend's in-memory stores reaching the user's inspector. A watch that
  /// ends leaves its frontend connected, and WebKit shows that same view when the user opens Inspect
  /// Element later. Before the release, the user's inspector read `true` and no IndexedDB, so it
  /// lost their settings, breakpoints, and overrides.
  func testTheUsersInspectorOpenedAfterAnEndedWatchRunsOnTheSharedStores() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()
    await connection.end()

    let storage = try await usersInspectorStorage(of: fixture.webView)

    XCTAssertFalse(storage.replaced, "the user's inspector runs on the bridge's in-memory stores")
    XCTAssertEqual(storage.indexedDB, "object")

    await connection.close()
  }

  /// Catches the same leak after a close, where WebKit hands the same view back to the user.
  func testTheUsersInspectorOpenedAfterAClosedWatchRunsOnTheSharedStores() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()
    await connection.close()

    let storage = try await usersInspectorStorage(of: fixture.webView)

    XCTAssertFalse(storage.replaced, "the user's inspector runs on the bridge's in-memory stores")
    XCTAssertEqual(storage.indexedDB, "object")
  }

  /// Catches a handoff that leaves the user's now visible inspector on the bridge's in-memory
  /// stores. The release reopens the inspector after the bridge's cleanup, so WebKit loads a fresh
  /// frontend, and it is wired to the page like any other.
  func testAHandoffReopensTheUsersInspectorOntoTheSharedStores() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()
    defer { try? inspector.hide() }

    await connection.end()

    XCTAssertEqual(
      connection.lastCleanup, .confirmed, connection.lastCleanupFailure ?? "no failure recorded")

    let reading = try await storage(of: inspector)

    XCTAssertFalse(reading.replaced, "the visible inspector stayed on the in-memory stores")
    XCTAssertEqual(reading.indexedDB, "object")

    await connection.close()
  }

  /// Catches a hidden watch that cannot start on a tab where the user's inspector has been open.
  /// The frontend the user left loaded without the replacement, and a reload of it never answered.
  /// The connection now reopens the inspector so WebKit loads a document that has the script.
  func testAWatchStartsOnATabTheUsersInspectorWasOpenOn() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()

    let before = try await storage(of: inspector)

    XCTAssertFalse(before.replaced)

    try inspector.hide()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let hidden = try frontendView(of: fixture.webView)
    let reading = try await hidden.callAsyncJavaScript(
      "return window.\(InspectorStorageIsolation.marker) === true", arguments: [:], in: nil,
      contentWorld: .page)

    XCTAssertEqual(reading as? Bool, true, "the hidden frontend runs on the shared stores")

    await connection.end()

    let after = try await usersInspectorStorage(of: fixture.webView)

    XCTAssertFalse(after.replaced)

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
