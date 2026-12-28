import AppKit
import XCTest

/// Drags a window by its top edge, for the tests that prove the title bar still moves the window.
///
/// macOS holds a dragged window for a moment as one of its edges reaches the Dock or the side of the
/// screen. The window then trails the pointer, and it can end the drag short of it. A window at the
/// default size starts near enough to the Dock for an 80-point drag to cross that edge. So these
/// tests drag a small window whose edges stay clear of all of them.
extension UnitermUITestCase {
  /// Plants one terminal in a window with room to move by `dragByTopEdge` on a 1024 by 768 screen,
  /// the smallest the tests run on. Call it before the launch.
  func plantWindowWithRoomToDrag() throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":150,"y":250,"width":600,"height":400},"highWaterMark":1,\
      "tree":{"kind":"pane","id":1,"applet":{"type":"terminal","version":1,\
      "payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}}}]}
      """)
  }

  /// Drags `window` by a point in its title bar, and checks that it followed the pointer.
  func dragByTopEdge(
    _ window: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    let distance = CGVector(dx: 120, dy: 80)
    let before = window.frame
    let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(
      CGVector(dx: 0, dy: 10))
    start.press(forDuration: 0.2, thenDragTo: start.withOffset(distance))

    let after = window.frame
    let screens = NSScreen.screens.map { "\($0.frame) visible \($0.visibleFrame)" }
    let report = "The window went from \(before) to \(after). The screens were \(screens)"

    XCTAssertEqual(
      after.origin.x - before.origin.x, distance.dx, accuracy: 20, report, file: file, line: line)
    XCTAssertEqual(
      after.origin.y - before.origin.y, distance.dy, accuracy: 20, report, file: file, line: line)
    XCTAssertEqual(
      after.size.width, before.size.width, accuracy: 1, report, file: file, line: line)
  }
}
