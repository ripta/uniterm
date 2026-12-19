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
    fixture = nil
  }

  /// Catches a mark that follows a responder AppKit picks on its own in a window that is not key,
  /// as it does when a restored window first shows. The window gives the marked pane the
  /// keyboard when it becomes key, so a mark that followed would move the keyboard away from the
  /// restored pane. A key window's mark following the keyboard with no event is proven in the
  /// app, by the presenter tests, since a test window never becomes key.
  func testTheMarkStaysPutWhenTheResponderMovesInAWindowThatIsNotKey() throws {
    let first = controller.focusedPane
    let second = try controller.paneArea.split(first, .row, adding: FakeApplet())
    let target = Focusable(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    try XCTUnwrap(controller.paneArea.applet(for: second)).view.addSubview(target)
    controller.paneArea.focus(first)

    XCTAssertEqual(controller.window?.isKeyWindow, false)
    XCTAssertTrue(controller.window?.makeFirstResponder(target) == true)
    XCTAssertEqual(controller.focusedPane, first, "the mark followed a window that takes no keys")
  }
}
