import BrowserTestSupport
import Darwin
import WebKit
import XCTest

@testable import BrowserInspector

/// What reaches the app from the frontend, and what the app refuses to take. The frontend slices
/// before it reports, so an oversized protocol message arrives as a notice.
@MainActor
final class InspectorBoundaryTests: XCTestCase {
  private func measuring(_ fixture: InspectorFixture) -> InspectorConnection {
    InspectorConnection(
      webView: fixture.webView, expectations: .measurement, admission: .measurement)
  }

  func testAnOversizedReplyReachesTheAppOnlyAsANoticeWithItsSize() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = measuring(fixture)

    _ = try await connection.connect()

    let payload = 4 * 1024 * 1024

    do {
      _ = try await connection.send(
        "Runtime.evaluate",
        paramsJSON: #"{"expression":"'x'.repeat(\#(payload))","returnByValue":true}"#)

      XCTFail("a reply past the forward limit must not be forwarded")
    } catch let InspectorError.protocolError(message) {
      XCTAssertTrue(message.contains("past the forward limit"), message)
    }

    XCTAssertLessThan(
      connection.ingressStats.largestAcceptedBytes, payload / 8,
      "the app received a notice, not the payload")

    let small = try await connection.send(
      "Runtime.evaluate", paramsJSON: #"{"expression":"7*6","returnByValue":true}"#)

    XCTAssertTrue(small.resultJSON.contains("42"), "the session keeps working after the notice")

    await connection.close()
  }

  /// No flag on `Runtime.evaluate` bounds what a page script can return, so the method is not
  /// admitted. Without `returnByValue`, a string result still comes back whole.
  func testNoFlagBoundsARuntimeEvaluateResult() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = measuring(fixture)

    _ = try await connection.connect()

    do {
      _ = try await connection.send(
        "Runtime.evaluate",
        paramsJSON: #"{"expression":"'x'.repeat(1048576)","returnByValue":false}"#)

      XCTFail("a string result past the limit must not be forwarded")
    } catch let InspectorError.protocolError(message) {
      XCTAssertTrue(message.contains("past the forward limit"), message)
    }

    await connection.close()
  }

  /// The forward limit counts UTF-8 bytes. Ten thousand characters of CJK text are 30,000 bytes.
  func testTheForwardLimitCountsBytesNotCharacters() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = measuring(fixture)

    _ = try await connection.connect()

    let ascii = try await connection.send(
      "Runtime.evaluate", paramsJSON: #"{"expression":"'x'.repeat(10000)","returnByValue":true}"#)

    XCTAssertGreaterThan(ascii.resultJSON.utf8.count, 10_000, "10 KB of ASCII fits")

    do {
      _ = try await connection.send(
        "Runtime.evaluate",
        paramsJSON: #"{"expression":"'字'.repeat(10000)","returnByValue":true}"#)

      XCTFail("30,000 bytes of CJK text must pass the limit as a notice")
    } catch let InspectorError.protocolError(message) {
      XCTAssertTrue(message.contains("past the forward limit"), message)
    }

    await connection.close()
  }

  func testAnOversizedEventReachesTheAppAsANoticeWithItsSize() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()
    try await connection.subscribe(to: ["Console.messageAdded"])

    _ = try await fixture.webView.evaluateJavaScript("console.log('y'.repeat(100000)); 0")

    let event = await firstEvent(of: connection, method: "Console.messageAdded")

    XCTAssertNil(event?.paramsJSON, "an event past the limit carries no body")
    XCTAssertGreaterThan(event?.oversizedBytes ?? 0, 100_000)

    await connection.close()
  }

  /// WebKit routes a whole protocol result through the app's process before the frontend can
  /// slice it. This test measures the app process's peak footprint during a 16 MiB result and
  /// during a control where the page builds the same string and returns only its length. Only the
  /// result that travels may grow the footprint.
  ///
  /// No cheaper layer can prove this. The route lives inside WebKit, and the only observable is
  /// the process's memory. The test cannot prove the bound for other macOS builds, and a heap
  /// that already holds enough free pages would hide the transient, so the check skips when the
  /// measurement is unavailable and the margin is half the payload.
  func testWebKitRoutesALargeResultThroughTheAppProcessSoBulkResultsStayOff() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = measuring(fixture)

    _ = try await connection.connect()

    let payload = 16 * 1024 * 1024

    func peakGrowth(_ expression: String) async throws -> Int64? {
      malloc_zone_pressure_relief(nil, 0)

      guard Footprint.resetPeak(of: getpid()), let before = Footprint.read(of: getpid()) else {
        return nil
      }

      do {
        _ = try await connection.send(
          "Runtime.evaluate",
          paramsJSON: #"{"expression":"\#(expression)","returnByValue":true}"#)
      } catch InspectorError.protocolError {
      }

      guard let after = Footprint.read(of: getpid()) else { return nil }

      return Int64(after.intervalPeak) - Int64(before.current)
    }

    let control = try await peakGrowth("'x'.repeat(\(payload)).length")
    let travelled = try await peakGrowth("'x'.repeat(\(payload))")

    try XCTSkipIf(control == nil || travelled == nil, "the footprint is not measurable here")

    print("INSPECTOR-INGRESS payload=\(payload) control=\(control!) travelled=\(travelled!)")

    XCTAssertLessThan(control!, Int64(payload / 4), "a small result does not grow the app")
    XCTAssertGreaterThan(
      travelled!, Int64(payload / 2), "a large result passes through the app's process")

    XCTAssertFalse(InspectorConnection.bulkResultsAvailable(for: .consoleEvents))

    await connection.close()
  }
}
