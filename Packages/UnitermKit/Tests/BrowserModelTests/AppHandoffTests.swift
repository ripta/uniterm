import XCTest

@testable import BrowserModel

final class AppHandoffTests: XCTestCase {
  /// Catches a page or refused scheme that could reach an app. Only a scheme that is neither a
  /// page nor refused may hand off.
  func testPageAndRefusedSchemesNeverHandOff() {
    for scheme in ["http", "HTTPS", "about", "blob", "data", "file", "javascript", "", "unknown"] {
      XCTAssertFalse(AppHandoff.mayHandOff(scheme: scheme), scheme)
    }

    for scheme in ["mailto", "ssh", "tel", "slack", "vnc", "x-apple.systempreferences"] {
      XCTAssertTrue(AppHandoff.mayHandOff(scheme: scheme), scheme)
    }
  }

  /// Catches a question skipped for an app that runs code, and `mailto:` that asks. Only `mailto:`
  /// opens without a question, in any letter case.
  func testOnlyMailtoOpensWithoutAsking() throws {
    XCTAssertTrue(AppHandoff.opensWithoutAsking(try XCTUnwrap(URL(string: "mailto:a@example.com"))))
    XCTAssertTrue(AppHandoff.opensWithoutAsking(try XCTUnwrap(URL(string: "MAILTO:a@example.com"))))
    XCTAssertFalse(AppHandoff.opensWithoutAsking(try XCTUnwrap(URL(string: "ssh://host"))))
    XCTAssertFalse(AppHandoff.opensWithoutAsking(try XCTUnwrap(URL(string: "tel:1"))))
  }
}
