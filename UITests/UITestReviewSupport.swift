import XCTest

/// Helpers for the tests that keep screenshots for a person to judge. They change only what a
/// user changes in the app: its Settings window and the size of its own window.
extension UnitermUITestCase {
  /// Opens Settings, picks an appearance, and closes Settings so a main window is key again. A
  /// screenshot of a window grabs whatever covers it, so Settings must be gone before one.
  func chooseAppearance(_ title: String, in app: XCUIApplication) {
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.appears(timeout: 5), "Settings never opened")

    let control = settings.radioGroups["appearance-control"]
    XCTAssertTrue(control.appears(timeout: 5))
    control.radioButtons[title].click()

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(settings, timeout: 5), "Settings never closed")
  }

  /// Drags the window's bottom right corner until the window is `width` wide, or as close as its
  /// minimum and the screen allow.
  func resize(_ window: XCUIElement, toWidth width: CGFloat) {
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(
      CGVector(dx: -2, dy: -2))
    corner.press(
      forDuration: 0.1,
      thenDragTo: corner.withOffset(CGVector(dx: width - window.frame.width, dy: 0)))
  }

  /// Gives a redraw after a change a moment to land before a screenshot.
  func settleForScreenshot() {
    Thread.sleep(forTimeInterval: 0.5)
  }
}
