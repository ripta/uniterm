import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// How a console report is bounded and decoded, and how a watch behaves against a real page. The
/// decoder tests build the protocol's JSON by hand, so each cap is checked without a page. The
/// watch tests drive real web views and the hidden frontend.
@MainActor
final class ConsoleWatchTests: XCTestCase {
  private let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(available: [.inspectorConnection, .consoleEvents]))

  private func event(_ message: [String: Any], worker: String? = nil) -> InspectorEvent {
    let data = try! JSONSerialization.data(withJSONObject: ["message": message])

    return InspectorEvent(
      method: "Console.messageAdded", paramsJSON: String(decoding: data, as: UTF8.self),
      oversizedBytes: nil, worker: worker)
  }

  // MARK: Decoding

  /// Catches a report that reaches a caller past its caps: text, argument count and size, frames,
  /// and an object handle that would let a script reach into the page's heap. Each argument shows
  /// as a primitive or a description, and nothing carries an object id.
  func testAReportIsCutToItsCapsAndNeverCarriesAnObjectHandle() throws {
    let long = String(repeating: "é", count: 2000)
    let parameters: [[String: Any]] = (0..<12).map { index in
      index == 0
        ? [
          "type": "object", "objectId": "{\"injectedScriptId\":1,\"id\":7}", "className": "Object",
          "description": "Object",
        ]
        : ["type": "string", "value": long]
    }
    let frames: [[String: Any]] = (0..<9).map {
      [
        "functionName": "f\($0)", "url": "https://example.com/a.js", "scriptId": "1",
        "lineNumber": $0, "columnNumber": 2,
      ]
    }

    let entry = try XCTUnwrap(
      ConsoleDecoder.entry(
        from: event([
          "source": "javascript", "level": "error", "text": long, "url": "https://example.com/a.js",
          "line": 3, "column": 4, "parameters": parameters, "stackTrace": ["callFrames": frames],
        ])))

    XCTAssertEqual(entry.kind, .exception)
    XCTAssertEqual(entry.text.utf8.count, ConsoleLimits.textBytes)
    XCTAssertTrue(entry.textCut)
    XCTAssertEqual(entry.textBytes, 4000)
    XCTAssertEqual(entry.arguments.count, ConsoleLimits.arguments)
    XCTAssertTrue(entry.argumentsCut)
    XCTAssertEqual(entry.arguments[0], "Object")

    for argument in entry.arguments {
      XCTAssertLessThanOrEqual(argument.utf8.count, ConsoleLimits.argumentBytes)
      XCTAssertFalse(argument.contains("injectedScriptId"))
    }

    XCTAssertEqual(entry.frames.count, ConsoleLimits.frames)
    XCTAssertEqual(entry.line, 3)
    XCTAssertEqual(entry.column, 4)
  }

  /// Catches a name the page could invent, which a script then trusts. Source, level, and type come
  /// from fixed lists, and an unknown one reads as a plain value.
  func testSourceLevelAndTypeComeFromFixedLists() throws {
    let entry = try XCTUnwrap(
      ConsoleDecoder.entry(
        from: event(["source": "page-made-up", "level": "loud", "text": "x", "type": "nope"])))

    XCTAssertEqual(entry.source, "other")
    XCTAssertEqual(entry.level, "log")
    XCTAssertNil(entry.type)
    XCTAssertEqual(entry.kind, .message)

    let thrown = try XCTUnwrap(
      ConsoleDecoder.entry(from: event(["source": "javascript", "level": "error", "text": "x"])))
    let warned = try XCTUnwrap(
      ConsoleDecoder.entry(from: event(["source": "javascript", "level": "warning", "text": "x"])))
    let logged = try XCTUnwrap(
      ConsoleDecoder.entry(from: event(["source": "console-api", "level": "error", "text": "x"])))

    XCTAssertEqual(thrown.kind, .exception)
    XCTAssertEqual(warned.kind, .message, "only an error from script is an uncaught error")
    XCTAssertEqual(logged.kind, .message, "console.error is a message, not an exception")
  }

  /// Catches a network message that leaks a load's address, which browser network read owns.
  func testANetworkSourcedMessageIsNotReported() {
    XCTAssertNil(
      ConsoleDecoder.entry(
        from: event([
          "source": "network", "level": "error",
          "text": "Failed to load resource https://example.com/secret?token=1",
        ])))
  }

  /// Catches an oversized report that carries anything but its size, and a worker report that
  /// loses its worker.
  func testAnOversizedReportCarriesOnlyItsSizeAndAWorkerReportNamesItsWorker() throws {
    let big = try XCTUnwrap(
      ConsoleDecoder.entry(
        from: InspectorEvent(
          method: "Console.messageAdded", paramsJSON: nil, oversizedBytes: 40_000,
          worker: "worker:1")))

    XCTAssertTrue(big.oversized)
    XCTAssertEqual(big.text, "")
    XCTAssertEqual(big.textBytes, 40_000)
    XCTAssertEqual(big.worker, "worker:1")

    let small = try XCTUnwrap(
      ConsoleDecoder.entry(
        from: event(["source": "console-api", "level": "log", "text": "x"], worker: "worker:2")))

    XCTAssertEqual(small.worker, "worker:2")
    XCTAssertFalse(small.oversized)
  }

  /// Catches an admission that lets a script switch a domain on or off or talk to a worker. The
  /// frontend enables Console itself, so no command for it is admitted, and a worker is never sent
  /// a message.
  func testNoCommandThatSwitchesADomainOrTalksToAWorkerIsAdmitted() {
    let admission = InspectorAdmission.established

    for method in [
      "Console.enable", "Console.disable", "Worker.enable", "Worker.sendMessageToWorker",
      "Worker.disable", "Runtime.evaluate",
    ] {
      XCTAssertFalse(admission.admits(method: method), method)
    }

    XCTAssertTrue(admission.admits(event: "Console.messageAdded"))
    XCTAssertFalse(admission.admits(event: "Console.messageRepeatCountUpdated"))

    for event in [
      "Worker.workerCreated", "Worker.dispatchMessageFromWorker", "Worker.workerTerminated",
    ] {
      XCTAssertFalse(admission.admits(event: event), "\(event) never reaches the host as an event")
    }
  }

  /// Catches a stop reason that a script cannot tell apart from another, or one that carries text
  /// a page chose into its fixed name.
  func testEachEndHasAFixedNameForAScript() {
    let names = [
      ConsoleEnd.userInspector.name, ConsoleEnd.frontendGone.name,
      ConsoleEnd.invalidMessage("a page chose this").name,
      ConsoleEnd.revalidationFailed("x").name, ConsoleEnd.connectFailed("x").name,
      ConsoleEnd.cleanupFailed.name,
    ]

    XCTAssertEqual(
      names,
      [
        "user-inspector", "frontend-gone", "invalid-message", "revalidation-failed",
        "connect-failed", "cleanup-failed",
      ])
  }

  // MARK: Watching

  private final class Heard {
    var entries: [ConsoleEntry] = []
    var losses: [String: Int] = [:]
    var ends: [ConsoleEnd] = []

    func has(_ text: String) -> Bool { entries.contains { $0.text.contains(text) } }
  }

  private func start(_ fixture: InspectorFixture, _ heard: Heard) async throws -> ConsoleWatch {
    try await ConsoleWatch.start(
      on: fixture.webView, gate: gate,
      onEntry: { heard.entries.append($0) }, onLoss: { heard.losses[$0, default: 0] += $1 },
      onEnd: { heard.ends.append($0) })
  }

  private func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  /// Catches a watch that reports what the page logged before it started, which the user never
  /// asked a controller to see.
  func testAWatchReportsNothingFromBeforeItStarted() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    _ = try await fixture.webView.evaluateJavaScript("console.log('before the watch'); 0")

    let heard = Heard()
    let watch = try await start(fixture, heard)

    _ = try await fixture.webView.evaluateJavaScript("console.log('after the watch'); 0")

    let arrived = await until { heard.has("after the watch") }

    XCTAssertTrue(arrived)
    XCTAssertFalse(heard.has("before the watch"))

    await watch.stop()
  }

  /// Catches a capability that is off but still starts an inspector. The gate refuses before any
  /// view is touched.
  func testAWatchOnABuildWithoutTheCapabilityIsRefusedBeforeAnyInspectorStarts() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let off = PrivateCapabilityGate(report: PrivateCapabilityReport(available: []))

    do {
      _ = try await ConsoleWatch.start(
        on: fixture.webView, gate: off, onEntry: { _ in }, onLoss: { _, _ in }, onEnd: { _ in })

      XCTFail("a watch started with the capability off")
    } catch {
      XCTAssertEqual((error as? PrivateCapabilityError)?.capability, .consoleEvents)
    }

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    XCTAssertFalse(try inspector.isConnected())
  }

  /// Catches a stop that leaves the page's developer extras on, which keeps Inspect Element in its
  /// context menu after the controller is gone.
  func testStoppingTheWatchRestoresTheDeveloperExtras() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let preferences = fixture.webView.configuration.preferences

    XCTAssertEqual(try PrivateWebKit.callBool(.developerExtras, on: preferences), false)

    let watch = try await start(fixture, Heard())

    XCTAssertEqual(try PrivateWebKit.callBool(.developerExtras, on: preferences), true)

    await watch.stop()

    XCTAssertEqual(try PrivateWebKit.callBool(.developerExtras, on: preferences), false)
  }

  /// Catches a user who opens Web Inspector on a watched tab and the controller never hearing of
  /// it. The watch ends with a reason that names the user's inspector, and nothing more is
  /// reported after it.
  func testTheUserOpeningInspectorEndsTheWatchWithAReason() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let heard = Heard()
    let watch = try await start(fixture, heard)
    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()

    let ended = await until { !heard.ends.isEmpty }

    XCTAssertTrue(ended)
    XCTAssertEqual(heard.ends, [.userInspector])
    XCTAssertFalse(watch.isActive)

    let count = heard.entries.count

    _ = try await fixture.webView.evaluateJavaScript("console.log('late'); 0")
    try await Task.sleep(for: .milliseconds(500))

    XCTAssertEqual(heard.entries.count, count, "nothing is reported after the handoff")

    await watch.stop()
  }

  /// Catches a start while the user's own inspector is open. The watch never takes the tab from
  /// the user, and the failure says why.
  func testAStartWhileTheUsersInspectorIsOpenFailsAsUserInspector() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try inspector.show()

    do {
      _ = try await start(fixture, Heard())

      XCTFail("a watch started over the user's inspector")
    } catch {
      XCTAssertEqual((error as? ConsoleStartFailure)?.end, .userInspector)
    }
  }

  /// Catches a navigation to another site that silently ends the watch. A new page target is
  /// validated again by the watch, and a log made after the page loads arrives. What the new page
  /// logged while it loaded either arrives or is counted as lost.
  func testACrossSiteNavigationValidatesTheNewTargetAndLaterLogsArrive() async throws {
    let server = try await FixtureServer.start { request in
      .html(
        request.path == "/b"
          ? "<html><body><script>console.log('b loading')</script>b</body></html>"
          : "<html><body>a</body></html>")
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/a"))

    let heard = Heard()
    let watch = try await start(fixture, heard)

    _ = try await fixture.webView.evaluateJavaScript("console.log('on a'); 0")

    let first = await until { heard.has("on a") }

    XCTAssertTrue(first)

    let other = URL(string: "http://localhost:\(server.url("/b").port ?? 0)/b")!

    await fixture.load(url: other)

    var later = false

    for _ in 0..<200 where !later {
      _ = try? await fixture.webView.evaluateJavaScript("console.log('on b later'); 0")
      try await Task.sleep(for: .milliseconds(50))

      later = heard.has("on b later")
    }

    XCTAssertTrue(later, "\(heard.entries.map(\.text)) \(heard.losses) \(heard.ends)")
    XCTAssertTrue(heard.ends.isEmpty, "\(heard.ends)")
    XCTAssertTrue(watch.isActive)

    let loadTime = heard.has("b loading")
    let lost = heard.losses.values.reduce(0, +)

    XCTAssertTrue(
      loadTime || lost > 0,
      "the load-time log neither arrived nor was counted: \(heard.entries.map(\.text)) \(heard.losses)"
    )

    await watch.stop()
  }
}
