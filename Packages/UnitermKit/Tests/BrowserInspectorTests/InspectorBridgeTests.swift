import WebKit
import XCTest

@testable import BrowserInspector

/// The frontend half of the bridge, driven on its own. Each test installs a bridge with a token it
/// holds, so it can speak to the frontend as a host would, and as a host from an old session
/// would.
@MainActor
final class InspectorBridgeTests: XCTestCase {
  private struct Rig {
    var fixture: InspectorFixture
    var connection: InspectorConnection
    var frontend: WKWebView
    var client: InspectorBridgeClient
    var target: String
  }

  private func rig(admission: InspectorAdmission = .established) async throws -> Rig {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)
    let proof = try await connection.connect()
    let frontend = try frontendView(of: fixture.webView)
    let client = InspectorBridgeClient(
      frontend: frontend, token: "test-\(UUID().uuidString)", generation: 9000)

    try await client.install(
      handlerName: InspectorConnection.handlerName, expectations: .connectionProof,
      admission: admission)

    for _ in 0..<2000 {
      let answer = try await client.deliver(["op": "inspect"])

      if (answer["hooked"] as? Bool) == true { break }
    }

    return Rig(
      fixture: fixture, connection: connection, frontend: frontend, client: client,
      target: proof.targetID)
  }

  func testNoCommandRunsBeforeTheTargetIsValidated() async throws {
    let rig = try await rig()
    let answer = try await rig.client.deliver([
      "op": "send", "requestId": 1, "method": "Console.getLoggingChannels",
    ])

    XCTAssertEqual(answer["ok"] as? Bool, false)
    XCTAssertEqual(answer["error"] as? String, "target-not-validated")

    await rig.connection.close()
  }

  func testOnlyTheLivePageTargetValidatesAndNoCommandNamesAnotherTargetOrMethod() async throws {
    let rig = try await rig()

    let other = try await rig.client.deliver(["op": "validate", "target": "page-0"])

    XCTAssertEqual(
      other["error"] as? String, "target-refused", "only the live page target validates")

    let valid = try await rig.client.deliver(["op": "validate", "target": rig.target])

    XCTAssertEqual(valid["ok"] as? Bool, true)

    let cases: [(String, [String: Any])] = [
      ("target-refused", ["method": "Console.getLoggingChannels", "target": "frame-1"]),
      ("method-refused", ["method": "Target.sendMessageToTarget"]),
      ("method-refused", ["method": "Runtime.evaluate"]),
      ("method-refused", ["method": "Network.getResponseBody"]),
      ("method-refused", ["method": "runtime.evaluate"]),
    ]

    for (index, item) in cases.enumerated() {
      var command: [String: Any] = ["op": "send", "requestId": 10 + index]

      command.merge(item.1) { $1 }

      let answer = try await rig.client.deliver(command)

      XCTAssertEqual(answer["error"] as? String, item.0, "\(item.1)")
    }

    await rig.connection.close()
  }

  func testTheFrontendRefusesAStaleTokenAndAReplayedSequence() async throws {
    let rig = try await rig()
    let bridge = "window.\(InspectorBridgeScript.globalName)"

    let first = InspectorBridgeClient(
      frontend: rig.frontend, token: "first", generation: 9001)

    try await first.install(
      handlerName: InspectorConnection.handlerName, expectations: .connectionProof,
      admission: .established)

    let second = InspectorBridgeClient(
      frontend: rig.frontend, token: "second", generation: 9002)

    try await second.install(
      handlerName: InspectorConnection.handlerName, expectations: .connectionProof,
      admission: .established)

    let stale = try await first.deliver(["op": "subscribe", "events": []])

    XCTAssertEqual(stale["error"] as? String, "stale-session", "an old session's token")

    _ = try await second.deliver(["op": "subscribe", "events": []])

    let replayed = try await rig.frontend.evaluateJavaScript(
      "\(bridge).deliver('second', \(jsString(#"{"op":"subscribe","n":1,"events":[]}"#)))")

    XCTAssertEqual((replayed as? String).map { $0.contains("replayed") }, true)

    await rig.connection.close()
  }

  func testAMessageTheHostGateDoesNotKnowIsRefusedAsAnOldSession() async throws {
    let rig = try await rig()
    let before = rig.connection.ingressStats
    let forged =
      #"{"session":"an-old-session","gen":1,"seq":5000,"kind":"event","method":"Console.messageAdded"}"#

    _ = try await rig.frontend.evaluateJavaScript(
      "window.webkit.messageHandlers.\(InspectorConnection.handlerName).postMessage(\(jsString(forged))); 0"
    )

    for _ in 0..<2000 where rig.connection.ingressStats.rejected == before.rejected {
      await Task.yield()
    }

    XCTAssertGreaterThanOrEqual(
      rig.connection.ingressStats.rejectionsByReason["wrongSession"] ?? 0, 1,
      "the rig's own bridge also posts under a token the connection does not know")
    XCTAssertEqual(rig.connection.ingressStats.accepted, before.accepted)

    await rig.connection.close()
  }

  func testTheBridgeCountsAndReleasesPendingCommands() async throws {
    let rig = try await rig(admission: .measurement)

    _ = try await rig.client.deliver(["op": "validate", "target": rig.target])

    let busy: [String: Any] = [
      "expression": "(function(){var t=Date.now();while(Date.now()-t<300){}return 1})()"
    ]

    for id in 1...3 {
      let sent = try await rig.client.deliver([
        "op": "send", "requestId": id, "method": "Runtime.evaluate", "params": busy,
      ])

      XCTAssertEqual(sent["ok"] as? Bool, true)
    }

    let three = try await rig.client.deliver(["op": "pending"])

    XCTAssertEqual(three["count"] as? Int, 3)

    _ = try await rig.client.deliver(["op": "release", "requestId": 2])

    let two = try await rig.client.deliver(["op": "pending"])

    XCTAssertEqual(two["count"] as? Int, 2)

    let refused = try await rig.client.deliver(["op": "dispose"])

    XCTAssertEqual(refused["error"] as? String, "control-active", "the debugger guard is state")

    _ = try await rig.client.deliver(["op": "ctl-reset"])

    let retired = try await rig.client.deliver(["op": "dispose"])

    XCTAssertEqual(retired["pending"] as? Int, 2, "dispose reports what it still held")

    await rig.connection.close()
  }
}
