import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// Drives a real web view through the hidden inspector frontend. These tests record the proof the
/// adapter exists to produce, so each prints what it measured.
@MainActor
final class InspectorConnectionTests: XCTestCase {
  func testHiddenFrontendConnectsWithoutAWindowAndCarriesACommandAndAnEvent() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)
    let proof = try await connection.connect()

    print("INSPECTOR-PROOF \(proof)")

    XCTAssertEqual(connection.state, .ready)
    XCTAssertEqual(connection.targetID, proof.targetID)
    XCTAssertTrue(proof.connectedWithoutWindow, "the frontend should connect with no window")
    XCTAssertNil(try frontendView(of: fixture.webView).window)

    let reply = try await connection.send("Console.getLoggingChannels")

    XCTAssertNotNil(
      try jsonObject(reply.resultJSON)["channels"] as? [[String: Any]], "the reply to one command")

    try await connection.subscribe(to: ["Console.messageAdded"])

    _ = try await fixture.webView.evaluateJavaScript("console.log('from the page'); 0")

    let event = await firstEvent(of: connection, method: "Console.messageAdded")

    print("INSPECTOR-EVENT \(String(describing: event))")

    XCTAssertTrue(
      event?.paramsJSON?.contains("from the page") ?? false,
      "one protocol event, with no Console.enable from the adapter")

    await connection.close()
  }

  func testFrontendRunsInAContentProcessOutsideTheApp() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)
    let proof = try await connection.connect()

    print(
      "INSPECTOR-PROCESS host=\(proof.hostProcessID) frontend=\(proof.frontendProcessID) "
        + "inspected=\(String(describing: proof.inspectedProcessID))")

    XCTAssertNotEqual(proof.frontendProcessID, getpid())
    XCTAssertGreaterThan(proof.frontendProcessID, 1)
    XCTAssertNotEqual(proof.frontendProcessID, proof.inspectedProcessID)
    XCTAssertTrue(proof.frontendRunsOutsideHost)

    await connection.close()
  }

  func testMethodsThatCouldReturnAnUnboundedResultOrChangeTheUsersInspectorAreRefused()
    async throws
  {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    for method in [
      "Runtime.evaluate", "Network.getResponseBody", "Page.getResourceContent", "Console.enable",
      "Console.disable", "Debugger.enable", "Target.sendMessageToTarget", "runtime.evaluate",
      "Runtime", "A.b.c",
    ] {
      do {
        _ = try await connection.send(method)

        XCTFail("\(method) must be refused before anything is sent")
      } catch {
        XCTAssertEqual(error as? InspectorError, .methodRefused(method))
      }
    }

    do {
      try await connection.subscribe(to: ["Debugger.scriptParsed"])

      XCTFail("an event nobody established must be refused")
    } catch {
      XCTAssertEqual(error as? InspectorError, .methodRefused("Debugger.scriptParsed"))
    }

    XCTAssertEqual(connection.inFlightCommands, 0)

    await connection.close()
  }

  /// The frontend enables Console, Debugger, and Heap itself when it connects. Page data from
  /// those domains flows from the page target alone. The bridge forwards only the validated page
  /// target's events, so an event reaching the host proves the frontend's own instrumentation sits
  /// on that target.
  func testFrontendEnabledDomainsReachTheHostOnlyFromTheValidatedPageTarget() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .measurement, admission: .measurement)

    let proof = try await connection.connect()

    try await connection.subscribe(to: ["Debugger.scriptParsed"])

    _ = try await fixture.webView.evaluateJavaScript("eval('1+1'); 0")

    let event = await firstEvent(of: connection, method: "Debugger.scriptParsed")

    XCTAssertNotNil(event, "the frontend had enabled Debugger before the adapter sent anything")
    XCTAssertEqual(connection.targetID, proof.targetID)

    await connection.close()
  }

  func testACommandThatTimesOutIsReleasedInTheFrontend() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    var timeouts = InspectorConnection.Timeouts()

    timeouts.command = .milliseconds(100)

    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .measurement, admission: .measurement,
      timeouts: timeouts)

    _ = try await connection.connect()

    do {
      _ = try await connection.send("Runtime.evaluate", paramsJSON: Self.busy)

      XCTFail("the page is busy past the timeout")
    } catch {
      XCTAssertEqual(error as? InspectorError, .timedOut)
    }

    XCTAssertEqual(connection.inFlightCommands, 0)

    await connection.end()

    XCTAssertEqual(
      connection.lastCleanup, .confirmed,
      "the frontend holds nothing for the command the host gave up on: "
        + (connection.lastCleanupFailure ?? "no failure recorded"))

    await connection.close()
  }

  func testACancelledCommandFreesItsSlotAtOnce() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .measurement, admission: .measurement)

    _ = try await connection.connect()

    let slow = Task { @MainActor in
      try await connection.send("Runtime.evaluate", paramsJSON: Self.busy)
    }

    while connection.inFlightCommands == 0 { await Task.yield() }

    slow.cancel()

    do {
      _ = try await slow.value

      XCTFail("a cancelled command must not wait for its reply")
    } catch {
      XCTAssertTrue(error is CancellationError, "\(error)")
    }

    XCTAssertEqual(connection.inFlightCommands, 0)

    await connection.end()

    XCTAssertEqual(
      connection.lastCleanup, .confirmed, connection.lastCleanupFailure ?? "no failure recorded")

    await connection.close()
  }

  /// Catches control command ids that grow past their span into the raw ids. With a span of three,
  /// eight resets each send the cache restore as a control command, and the ids stay inside the span while every reset
  /// still gets its answer.
  func testControlCommandIdsCycleInsideTheirSpan() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(
      webView: fixture.webView,
      makeLink: { InspectorBridgeClient(frontend: $0, token: $1, generation: $2, controlIDSpan: 3) }
    )

    _ = try await connection.connect()

    let client = try XCTUnwrap(connection.session?.client)
    let before = try await client.deliver(["op": "stats"])

    for round in 0..<8 {
      let cache = try await client.deliver(
        ["op": "ctl-cache", "disabled": true, "requestId": 900 + round])
      let reply = try await client.deliver(["op": "ctl-reset", "scope": "network"])

      XCTAssertEqual(cache["ok"] as? Bool, true, "cache \(round): \(cache)")
      XCTAssertEqual(reply["ok"] as? Bool, true, "reset \(round): \(reply)")
    }

    let after = try await client.deliver(["op": "stats"])
    let sent = (after["ctlSent"] as? NSNumber)?.intValue ?? -1

    XCTAssertGreaterThan(
      sent, (before["ctlSent"] as? NSNumber)?.intValue ?? 0, "the resets sent no control command")
    XCTAssertLessThanOrEqual(sent, 3, "a control id left its span")

    await connection.close()
  }

  /// A failed cleanup records why it failed, so a failure on CI names its cause. A bridge that
  /// still holds a command and a bridge that never answers fail for different reasons.
  func testAFailedCleanupNamesItsCause() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let held = LinkLog()
    let clock = ManualClock()
    let silent = InspectorConnection(webView: fixture.webView, clock: clock, makeLink: held.factory)

    _ = try await silent.connect()

    let link = try XCTUnwrap(held.links.first)

    link.holds["dispose"] = .before

    let ending = Task { await silent.end() }

    await link.waitUntilHeld()

    // The cleanup's time limit sleeps in a task of its own, which can start after the dispose is
    // held. A sleep that starts after the advance takes its deadline from the advanced time, and
    // nothing advances the clock again.
    let limited = await until { clock.sleeping == 1 }

    XCTAssertTrue(limited, "the cleanup's time limit never waited on the clock")

    clock.advance(by: .seconds(4))

    // The manual clock bounds none of the cleanup's own waits, so this one fails by name.
    let ended = await until { silent.lastCleanup != nil }

    XCTAssertTrue(ended, "the cleanup never ended after its time limit passed")

    guard ended else { return }

    await ending.value

    XCTAssertEqual(silent.lastCleanup, .failed)
    XCTAssertEqual(silent.lastCleanupFailure, "no answer within 3.0 seconds")

    link.release()
    await silent.close()

    let busy = LinkLog()
    let holding = InspectorConnection(webView: fixture.webView, makeLink: busy.factory)

    _ = try await holding.connect()

    try XCTUnwrap(busy.links.first).cannedAnswers["dispose"] = ["ok": true, "pending": 1]

    await holding.end()

    XCTAssertEqual(holding.lastCleanup, .failed)
    XCTAssertTrue(
      holding.lastCleanupFailure?.hasPrefix("the bridge answered dispose with") == true,
      holding.lastCleanupFailure ?? "no failure recorded")

    await holding.close()
  }

  static let busy =
    #"{"expression":"(function(){var t=Date.now();while(Date.now()-t<600){}return 1})()"}"#

  /// Polls in real time until `condition` holds or `seconds` pass. The pauses only pace the polling.
  private func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }
}
