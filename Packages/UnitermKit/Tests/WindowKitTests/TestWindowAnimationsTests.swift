import Foundation
import XCTest

/// Catches a package test process that animates its windows. An animation that never ends keeps a
/// dispatch thread, and enough of them stop every later test that needs one.
final class TestWindowAnimationsTests: XCTestCase {
  func testTheTestProcessTurnsWindowAnimationsOff() {
    let setting = UserDefaults.standard.object(forKey: "NSAutomaticWindowAnimationsEnabled")

    XCTAssertEqual(setting as? Bool, false)
  }
}
