import WebKit
import XCTest

@testable import BrowserInspector

/// Readiness is the only gate in front of an inspector-backed command. These tests change the
/// session while a validation or a send is in flight, and feed the host the messages a broken
/// frontend would send.
@MainActor
final class InspectorReadinessTests: XCTestCase {
  private var fixtures: [InspectorFixture] = []

  override func tearDown() async throws {
    fixtures = []
  }

  private func connected(
    admission: InspectorAdmission = .established, log: LinkLog = LinkLog()
  ) async throws -> (InspectorFixture, InspectorConnection, LinkLog) {
    let fixture = InspectorFixture()

    fixtures.append(fixture)

    await fixture.load()

    let connection = InspectorConnection(
      webView: fixture.webView, admission: admission, makeLink: log.factory)

    _ = try await connection.connect()

    return (fixture, connection, log)
  }

  /// Catches a validation answer that lands after its session stopped or was replaced and still
  /// marks the connection ready. The first connect is held at its validation. The session ends and
  /// a second connect starts. Releasing the first must neither ready nor end the second.
  func testALateValidationCannotReadyAStoppedSessionOrItsReplacement() async throws {
    let fixture = InspectorFixture()

    fixtures.append(fixture)

    await fixture.load()

    let log = LinkLog()
    let connection = InspectorConnection(webView: fixture.webView, makeLink: log.factory)

    let first = Task { @MainActor in try await connection.connect() }

    await log.waitForLinks(1)

    let stale = log.links[0]

    stale.holds["validate"] = .after

    await stale.waitUntilHeld()
    await connection.end()

    XCTAssertEqual(connection.state, .ended(.requested))

    let second = Task { @MainActor in try await connection.connect() }

    await log.waitForLinks(2)

    let replacement = log.links[1]

    replacement.holds["validate"] = .after

    await replacement.waitUntilHeld()

    XCTAssertEqual(connection.state, .connecting)

    stale.release()

    do {
      _ = try await first.value

      XCTFail("a stopped session must not become ready")
    } catch {
      XCTAssertEqual(error as? InspectorError, .bridgeEnded(.requested))
    }

    XCTAssertEqual(connection.state, .connecting, "the late answer readied the replacement")

    replacement.release()

    _ = try await second.value

    XCTAssertEqual(connection.state, .ready)
    XCTAssertEqual(connection.generation, replacement.generation)

    await connection.close()
  }

  /// Catches a revalidation that overwrites a target change which arrived while it waited.
  func testALateRevalidationCannotReadyATargetThatChangedMeanwhile() async throws {
    let (_, connection, log) = try await connected()
    let link = log.links[0]
    let target = try XCTUnwrap(connection.targetID)

    link.holds["validate"] = .after

    let revalidation = Task { @MainActor in try await connection.revalidateTarget() }

    await link.waitUntilHeld()
    link.forge("targetChanged", ["old": target, "new": NSNull()], on: connection)

    XCTAssertEqual(connection.state, .needsValidation)

    link.release()

    do {
      try await revalidation.value

      XCTFail("a target that changed during validation is not validated")
    } catch {
      XCTAssertEqual(error as? InspectorError, .targetNeedsValidation)
    }

    XCTAssertEqual(connection.state, .needsValidation)
    XCTAssertNil(connection.targetID)

    link.holds = [:]

    try await connection.revalidateTarget()

    XCTAssertEqual(connection.state, .ready, "a fresh validation still recovers")

    await connection.close()
  }

  /// Catches a revalidation that reports a mismatch and leaves the session sending commands.
  func testAMetadataMismatchOnRevalidationEndsTheSession() async throws {
    let (_, connection, _) = try await connected()

    connection.expectations.commands.append(.init("Uniterm.noSuchCommand"))

    do {
      try await connection.revalidateTarget()

      XCTFail("the registrations no longer match")
    } catch let InspectorError.metadataMismatch(items) {
      XCTAssertTrue(items.joined().contains("Uniterm.noSuchCommand"))
    }

    await connection.end()

    guard case .ended(.revalidationFailed(let why)) = connection.state else {
      return XCTFail("the session must end, not \(connection.state)")
    }

    XCTAssertTrue(why.contains("Uniterm.noSuchCommand"), why)
    XCTAssertNil(connection.targetID)

    do {
      _ = try await connection.send("Console.getLoggingChannels")

      XCTFail("an ended session sends nothing")
    } catch {
      XCTAssertEqual(error as? InspectorError, .bridgeEnded(connection.state.endReason))
    }

    await connection.close()
  }

  /// A frontend with no page target, or an answer the host cannot read, is as broken as a
  /// mismatch.
  func testARevalidationAnswerWithNoTargetOrNoRegistrationsEndsTheSession() async throws {
    let answers: [(String, ([String: Any]) -> [String: Any])] = [
      ("no target", { _ in ["ok": true] }),
      ("no registrations", { ["ok": true, "target": $0["target"] as Any] }),
    ]

    for (label, answer) in answers {
      let (_, connection, log) = try await connected()

      log.links[0].inspectAnswer = answer

      do {
        try await connection.revalidateTarget()

        XCTFail("\(label): the answer cannot validate")
      } catch {
        XCTAssertNotNil(error as? InspectorError, label)
      }

      await connection.end()

      guard case .ended(.revalidationFailed) = connection.state else {
        XCTFail("\(label): the session must end, not \(connection.state)")
        await connection.close()

        continue
      }

      await connection.close()
    }
  }

  /// Catches an accepted envelope that does not decode and is dropped, which leaves a session
  /// running on a frontend the host no longer understands.
  func testAnAcceptedEnvelopeThatDoesNotDecodeInvalidatesTheSession() async throws {
    let broken: [(String, String, [String: Any])] = [
      ("reply with no request id", "reply", ["ok": true]),
      ("event with no method", "event", ["params": [:]]),
      ("unknown kind", "surprise", [:]),
    ]

    for (label, kind, fields) in broken {
      let (_, connection, log) = try await connected()

      log.links[0].forge(kind, fields, on: connection)
      await connection.end()

      guard case .ended(.ingressViolation) = connection.state else {
        XCTFail("\(label): the session must end, not \(connection.state)")
        await connection.close()

        continue
      }

      XCTAssertNil(connection.targetID, label)

      await connection.close()
    }
  }

  /// Catches an event whose value breaks its schema reaching the controller, and an event nobody
  /// admitted reaching it. The first event is well formed and must arrive, so the others are not
  /// dropped by a harness that never delivers.
  func testAnEventThatBreaksItsSchemaIsNotDeliveredAndEndsTheSession() async throws {
    let (_, connection, log) = try await connected()
    let link = log.links[0]
    let good: [String: Any] = [
      "level": "log", "source": "console-api", "text": "hi", "type": "log", "line": 1,
      "column": 1, "repeatCount": 1, "url": "https://example.com/",
    ]

    link.forge(
      "event", ["method": "Console.messageAdded", "params": ["message": good]], on: connection)

    XCTAssertEqual(connection.state, .ready)

    link.forge(
      "event", ["method": "Console.messageAdded", "params": ["message": 5]], on: connection)
    await connection.end()

    guard case .ended(.ingressViolation) = connection.state else {
      return XCTFail("the session must end, not \(connection.state)")
    }

    await connection.close()

    var delivered: [InspectorEvent] = []

    for await event in connection.events { delivered.append(event) }

    XCTAssertEqual(delivered.map(\.method), ["Console.messageAdded"])
    XCTAssertTrue(delivered[0].paramsJSON?.contains("\"hi\"") ?? false)
  }

  func testAnEventNobodyAdmittedEndsTheSession() async throws {
    let (_, connection, log) = try await connected()

    log.links[0].forge(
      "event", ["method": "Debugger.scriptParsed", "params": [:]], on: connection)
    await connection.end()

    guard case .ended(.ingressViolation) = connection.state else {
      return XCTFail("the session must end, not \(connection.state)")
    }

    await connection.close()

    for await event in connection.events { XCTFail("delivered \(event)") }
  }

  /// Catches a reply whose result breaks the method's schema reaching the caller. The command is
  /// held before it reaches the frontend, so the forged reply is the only one.
  func testAReplyThatBreaksItsSchemaFailsTheCommandAndEndsTheSession() async throws {
    let (_, connection, log) = try await connected()
    let link = log.links[0]

    link.holds["send"] = .before

    let pending = Task { @MainActor in try await connection.send("Console.getLoggingChannels") }

    await link.waitUntilHeld()

    let requestId = try XCTUnwrap(link.heldRequestId)

    link.forge(
      "reply", ["requestId": requestId, "ok": true, "result": ["channels": 5]], on: connection)

    do {
      _ = try await pending.value

      XCTFail("a malformed result must not reach the caller")
    } catch {
      guard case InspectorError.bridgeEnded(.ingressViolation) = error else {
        return XCTFail("\(error)")
      }
    }

    await connection.end()
    link.release()

    guard case .ended(.ingressViolation) = connection.state else {
      return XCTFail("the session must end, not \(connection.state)")
    }

    await connection.close()
  }
}

extension InspectorConnection.State {
  var endReason: InspectorEnd {
    if case .ended(let reason) = self { return reason }

    return .requested
  }
}
