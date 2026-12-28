import AppKit
import XCTest

@testable import AppletKit

/// When a viewer pane says that its user arrived or left, which is when a watch that was ended comes
/// back, or a recovery nobody asked for is withdrawn. A test window is never key, so the container
/// is told which windows are.
@MainActor
final class ViewerKeyboardTests: XCTestCase {
  /// Catches a pane that does not say the keyboard came, says it again for a move inside the pane,
  /// or does not say that it left.
  func testThePaneSaysWhenTheKeyboardArrivesAndLeaves() async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    let pane = ViewerTabContainerView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
    let inside = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    let further = NSTextField(frame: NSRect(x: 0, y: 40, width: 100, height: 20))
    let outside = NSTextField(frame: NSRect(x: 220, y: 0, width: 100, height: 20))
    var arrived = 0
    var left = 0

    pane.windowIsKey = { _ in true }
    pane.onKeyboardArrived = { arrived += 1 }
    pane.onKeyboardLeft = { left += 1 }
    pane.addSubview(inside)
    pane.addSubview(further)
    window.contentView?.addSubview(pane)
    window.contentView?.addSubview(outside)

    window.makeFirstResponder(inside)
    await pane.pendingKeyboardCheck?.value

    XCTAssertEqual([arrived, left], [1, 0])
    XCTAssertTrue(pane.hasKeyboard)

    window.makeFirstResponder(further)
    await pane.pendingKeyboardCheck?.value

    XCTAssertEqual([arrived, left], [1, 0])

    window.makeFirstResponder(outside)
    await pane.pendingKeyboardCheck?.value

    XCTAssertEqual([arrived, left], [1, 1])
    XCTAssertFalse(pane.hasKeyboard)
  }
}
