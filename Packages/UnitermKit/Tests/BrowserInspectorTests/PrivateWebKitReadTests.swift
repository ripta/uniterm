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
  /// recovery works on a build the smoke tests have not passed.
  func testTheReadAnswersWhileTheRecordKeepsEveryCapabilityOff() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let probe = PrivateCapabilityProbe(
      build: .current(), revision: AdapterRevision.current,
      record: .success(WebKitCompatibilityRecord(entries: [])),
      relayAllowed: PrivateIngress.relayAllowed,
      classNamed: { NSClassFromString($0) })

    XCTAssertTrue(probe.report().available.isEmpty)
    XCTAssertNotNil(
      PrivateWebKit.contentProcessIdentifier(of: fixture.webView),
      "hang recovery must work on a build the smoke tests have not passed")
  }
}
