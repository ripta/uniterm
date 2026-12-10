import AppKit
import XCTest

extension XCTestCase {
  /// The app a test brings forward to make uniterm inactive.
  static let otherAppBundle = "com.apple.calculator"

  /// Brings Calculator forward and waits until it is the frontmost app.
  ///
  /// XCUITest loads Apple's automation framework into each app a test drives. A test that drives
  /// Finder puts that framework into the user's own Finder, and a run once crashed it. Calculator
  /// has a tiny accessibility tree, and a test that launches it also quits it.
  ///
  /// A Calculator that was already running is activated and left running.
  @MainActor
  @discardableResult
  func bringCalculatorForward() -> XCUIApplication {
    let calculator = XCUIApplication(bundleIdentifier: Self.otherAppBundle)

    if calculator.state == .notRunning {
      calculator.launch()

      addTeardownBlock {
        if calculator.state != .notRunning {
          calculator.terminate()
        }
      }
    } else {
      calculator.activate()
    }

    XCTAssertTrue(
      pollUntil(timeout: 10) {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.otherAppBundle
      }, "Calculator never came forward")

    return calculator
  }
}
