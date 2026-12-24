import WebKit
import XCTest

@testable import BrowserInspector

/// The content process read that hang recovery and the debug test hook share. It checks the
/// selector's name and encoding first and does not wait on the compatibility record.
@MainActor
final class PrivateWebKitReadTests: XCTestCase {
  func testTheContentProcessOfALoadedViewIsAnotherProcessThanTheApp() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let pid = try XCTUnwrap(PrivateWebKit.contentProcessIdentifier(of: fixture.webView))

    XCTAssertGreaterThan(pid, 1)
    XCTAssertNotEqual(pid, getpid())
    XCTAssertEqual(pid, try PrivateWebKit.processIdentifier(of: fixture.webView))
  }

  /// A probe over an empty record keeps every capability off. The read still answers, so hang
  /// recovery works whatever the record holds.
  func testTheReadAnswersWhileTheRecordKeepsEveryCapabilityOff() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let probe = PrivateCapabilityProbe(
      record: .success(WebKitCompatibilityRecord(entries: [])),
      relayAllowed: PrivateIngress.relayAllowed,
      classNamed: { NSClassFromString($0) })

    XCTAssertTrue(probe.report().available.isEmpty)
    XCTAssertNotNil(
      PrivateWebKit.contentProcessIdentifier(of: fixture.webView),
      "hang recovery must work whatever the record holds")
  }

  /// The cookie write the app awaits at quit. Like the read, it runs whatever the record holds, since
  /// a login must not be lost where every capability is off.
  func testTheCookieWriteAnswersWhileTheRecordKeepsEveryCapabilityOff() async {
    let probe = PrivateCapabilityProbe(
      record: .success(WebKitCompatibilityRecord(entries: [])),
      relayAllowed: PrivateIngress.relayAllowed,
      classNamed: { NSClassFromString($0) })

    XCTAssertTrue(probe.report().available.isEmpty)

    let store = WKWebsiteDataStore.nonPersistent()
    let answered = expectation(description: "the write answered")
    let asked = PrivateWebKit.flushCookiesToDisk(of: store.httpCookieStore) { answered.fulfill() }

    XCTAssertTrue(asked, "this build lacks the cookie write")

    await fulfillment(of: [answered], timeout: 5)
  }
}
