import AppKit
import XCTest

/// A throwaway repro, never merged. It asks which apps a UI run reaches, so that each one loads
/// Apple's automation framework and holds a session from the run's testmanagerd.
///
/// The workflow starts four long-lived apps before the run. TextEdit stays behind the whole run.
/// Calculator is in front when the run starts, the way a helper app would be. The test brings
/// Stickies and then Chess forward from uniterm's own shell, so XCUITest never names either. Stickies
/// comes forward and goes behind again before XCUITest sends an event. Chess is in front when
/// XCUITest sends the next one.
final class AutomationReachReproUITests: UnitermUITestCase {
  func testWhichAppsARunReaches() throws {
    let app = launchApp()
    let terminal = waitForTerminal(in: app)

    app.typeText("echo repro-one\n")
    XCTAssertTrue(waitFor(terminal, timeout: 10) { $0.contains("repro-one") })

    app.typeText("sleep 2; open -b com.apple.Stickies; sleep 4; open -b com.apple.Chess\n")

    XCTAssertTrue(
      pollUntil(timeout: 30) {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Chess"
      }, "Chess never came forward")

    print("repro: frontmost before the next event: \(Self.frontmostName())")

    // XCUITest reads the frontmost app before it sends an event. Chess is in front here.
    app.typeText("echo repro-two\n")
    XCTAssertTrue(waitFor(terminal, timeout: 10) { $0.contains("repro-two") })

    print("repro: frontmost after the last event: \(Self.frontmostName())")
  }

  private static func frontmostName() -> String {
    guard let front = NSWorkspace.shared.frontmostApplication else { return "none" }

    return "\(front.bundleIdentifier ?? "no bundle ID") pid \(front.processIdentifier)"
  }
}
