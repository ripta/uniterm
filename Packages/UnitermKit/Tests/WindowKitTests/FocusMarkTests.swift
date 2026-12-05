import AppKit
import XCTest

@testable import WindowKit

@MainActor
private final class Focusable: NSView {
  override var acceptsFirstResponder: Bool { true }
}

/// Where the focus mark sits when the keyboard moves between panes.
@MainActor
final class FocusMarkTests: XCTestCase {
  private var fixture: WindowFixture!
  private var controller: MainWindowController { fixture.controller }

  override func setUp() async throws {
    fixture = try WindowFixture()
  }

  override func tearDown() async throws {
    fixture.cleanUp()
  }

  /// Catches a mark that follows the keyboard only after an event. An applet that takes the
  /// keyboard later on its own, as a slide does once its page loads, moves the responder with no
  /// event after it, and the mark must still move to its pane.
  func testTheMarkFollowsAResponderThatMovesWithNoEvent() throws {
    let first = controller.focusedPane
    let second = try controller.paneArea.split(first, .row, adding: FakeApplet())
    let target = Focusable(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    try XCTUnwrap(controller.paneArea.applet(for: second)).view.addSubview(target)
    controller.paneArea.focus(first)

    XCTAssertEqual(controller.focusedPane, first)
    XCTAssertTrue(controller.window?.makeFirstResponder(target) == true)
    XCTAssertEqual(
      controller.focusedPane, second, "the mark stayed on the pane that lost the keyboard")
  }
}
