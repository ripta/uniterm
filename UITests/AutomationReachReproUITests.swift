import AppKit
import XCTest

/// A throwaway repro, never merged. It asks which apps a UI run reaches, so that each one loads
/// Apple's automation framework and holds a session from the run's testmanagerd.
///
/// The workflow starts the long-lived apps before the run. Finder stays behind the whole run.
/// Calculator is in front when the run starts, the way a helper app would be. The test brings
/// Stickies and then Chess forward from uniterm's own shell, so XCUITest never names either. Stickies
/// comes forward and goes behind again before XCUITest sends an event. Chess is in front when
/// XCUITest sends the next one. TextEdit is the one app the test names.
final class AutomationReachReproUITests: UnitermUITestCase {
  func testWhichAppsARunReaches() throws {
    let app = launchApp()
    let terminal = waitForTerminal(in: app)

    app.typeText("echo repro-one\n")
    XCTAssertTrue(waitFor(terminal, timeout: 10) { $0.contains("repro-one") })

    app.typeText("sleep 2; open -b com.apple.Stickies; sleep 4; open -b com.apple.Chess\n")

    // `pollUntil` sleeps the main thread, so NSWorkspace never hears the activation. This wait
    // runs the main run loop instead.
    let deadline = Date().addingTimeInterval(60)
    while NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.Chess",
      Date() < deadline
    {
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    XCTAssertEqual(
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.Chess",
      "Chess never came forward")

    print("repro: frontmost before the next event: \(Self.frontmostName())")

    // XCUITest reads the frontmost app before it sends an event. Chess is in front here.
    app.typeText("echo repro-two\n")
    XCTAssertTrue(waitFor(terminal, timeout: 10) { $0.contains("repro-two") })

    print("repro: frontmost after the event: \(Self.frontmostName())")

    // The positive control. A test that names an app reaches it, as the earlier repro showed, so
    // TextEdit should crash after the restart. Without that crash, no other app's survival means
    // anything.
    let control = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
    control.activate()
    XCTAssertTrue(control.wait(for: .runningForeground, timeout: 10), "TextEdit never came forward")

    print("repro: named TextEdit, windows=\(control.windows.count)")
  }

  private static func frontmostName() -> String {
    guard let front = NSWorkspace.shared.frontmostApplication else { return "none" }

    return "\(front.bundleIdentifier ?? "no bundle ID") pid \(front.processIdentifier)"
  }
}
