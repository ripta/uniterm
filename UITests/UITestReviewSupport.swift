import AppKit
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

  /// Keeps a window together with a popover that reaches past its edge. A window's own screenshot
  /// stops at the window's frame, so it cuts such a popover. `content` is an element inside the
  /// popover, and `margin` is how far the popover's chrome reaches past it. The part that lies off
  /// the main screen is left out.
  func keepForReview(
    _ window: XCUIElement, withPopoverAround content: XCUIElement, margin: CGFloat, check: String,
    name: String
  ) throws {
    let screen = try XCTUnwrap(NSScreen.screens.first, "no screen").frame.size
    let frame = window.frame
      .union(content.frame.insetBy(dx: -margin, dy: -margin))
      .intersection(CGRect(origin: .zero, size: screen))

    try keepScreenRegionForReview(frame, check: check, name: name)
  }

  /// Keeps the part of the main screen that `frame` covers, under the name a review screenshot
  /// has. `frame` is a window's frame, read while the app still answered accessibility queries.
  /// It stands in for `keepForReview` where no element can be resolved. The capture is of the
  /// screen, as an element's is, so the app that was frontmost is kept beside it.
  func keepScreenRegionForReview(_ frame: CGRect, check: String, name: String) throws {
    let screen = try XCTUnwrap(NSScreen.screens.first, "no screen").frame.size

    XCTAssertTrue(
      CGRect(origin: .zero, size: screen).contains(frame),
      "the window \(frame) is not whole on the main screen, which is \(screen)")

    let capture = try XCTUnwrap(
      XCUIScreen.main.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      "the screen capture could not be read")
    let scale = CGFloat(capture.width) / screen.width
    let region = CGRect(
      x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale,
      height: frame.height * scale
    ).integral
    let cropped = try XCTUnwrap(capture.cropping(to: region), "the capture holds no window")
    let attachment = XCTAttachment(image: NSImage(cgImage: cropped, size: frame.size))

    attachment.name = "review--\(check)--\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)

    let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
    let record = XCTAttachment(string: "Review capture \(check)--\(name): frontmost \(frontmost)")

    record.name = "review-frontmost--\(check)--\(name).txt"
    record.lifetime = .keepAlways
    add(record)
  }
}
