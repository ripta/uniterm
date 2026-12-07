import AppKit
import XCTest

@testable import WindowKit

/// The overlay that keeps a window from coming forward under a pick click. Each test names the
/// property whose loss would let the click raise or key the window, or leave the overlay behind.
@MainActor
final class PickOverlayTests: XCTestCase {
  private func makeOwner() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
      styleMask: [.titled, .resizable],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in window.close() }

    return window
  }

  /// Catches an overlay that can take the keyboard, activate the app, show in the Window menu, or
  /// stop taking a click. A key or main overlay would resign the key window it covers. A panel
  /// that ignores the mouse would let the click through to the window under it.
  func testAnOverlayCanNeverBecomeKeyAndTakesTheClick() {
    let owner = makeOwner()
    let overlay = PickOverlayWindow(covering: owner)

    addTeardownBlock { @MainActor in overlay.detach() }

    XCTAssertFalse(overlay.canBecomeKey)
    XCTAssertFalse(overlay.canBecomeMain)
    XCTAssertTrue(overlay.styleMask.contains(.nonactivatingPanel))
    XCTAssertTrue(overlay.styleMask.contains(.borderless))
    XCTAssertFalse(overlay.ignoresMouseEvents)
    XCTAssertTrue(overlay.isExcludedFromWindowsMenu)
    XCTAssertFalse(overlay.hidesOnDeactivate)

    let alpha = overlay.backgroundColor.alphaComponent

    XCTAssertGreaterThan(alpha, 0, "a pixel with no alpha lets the click through")
    XCTAssertLessThan(alpha, 0.05, "the overlay is visible")
    XCTAssertTrue(overlay.contentView?.hitTest(NSPoint(x: 10, y: 10)) === overlay.contentView)
  }

  /// Catches an overlay that does not sit with its window. It is a window of its own, since a click
  /// on a child would raise the parent with it. It joins a full-screen window's Space and stays
  /// below the panel's level. That it sits just above its window and takes the click without
  /// raising anything behind it is for the UI test, which has a window server.
  func testAnOverlayIsAWindowOfItsOwnAndStaysBelowThePanel() {
    let owner = makeOwner()

    let overlay = PickOverlayWindow(covering: owner)

    addTeardownBlock { @MainActor in overlay.detach() }

    XCTAssertNil(overlay.parent, "a click on a child window raises its parent")
    XCTAssertEqual(owner.childWindows?.count ?? 0, 0)

    XCTAssertTrue(overlay.collectionBehavior.contains(.fullScreenAuxiliary))
    XCTAssertEqual(overlay.level, owner.level)
    XCTAssertLessThan(overlay.level.rawValue, NSWindow.Level.floating.rawValue)
  }

  /// Catches an overlay that keeps its old size after its window resizes. A child follows a move,
  /// and the overlay takes the new frame on a resize.
  func testAnOverlayFollowsItsWindowsFrame() {
    let owner = makeOwner()
    let overlay = PickOverlayWindow(covering: owner)

    addTeardownBlock { @MainActor in overlay.detach() }

    XCTAssertEqual(overlay.frame, owner.frame)

    owner.setFrame(NSRect(x: 150, y: 120, width: 520, height: 380), display: false)
    overlay.followOwner()

    XCTAssertEqual(overlay.frame, owner.frame)
  }

  /// Catches an overlay left behind. Detaching takes it off its window and off the screen.
  func testDetachingRemovesTheOverlay() {
    let owner = makeOwner()
    let overlay = PickOverlayWindow(covering: owner)

    overlay.detach()

    XCTAssertFalse(overlay.isVisible)
  }

  /// Catches a picker that leaves overlays over windows after pick mode. Starting puts one over each
  /// main window and ending takes them all away. A press that lands on an overlay resolves the
  /// window the overlay covers, so the pick finds the pane under it.
  func testThePickerCoversEachWindowWhilePickingAndResolvesThroughTheOverlay() throws {
    let first = makeOwner()
    let second = makeOwner()
    var resolved: [NSWindow] = []

    var environment = PanePicker.Environment.inert

    environment.windows = { [first, second] }
    environment.resolve = { window, _ in
      resolved.append(window)
      return nil
    }

    let picker = PanePicker(environment: environment)

    picker.start()

    let overlays = NSApp.windows.compactMap { $0 as? PickOverlayWindow }

    XCTAssertEqual(overlays.count, 2)

    let overlay = try XCTUnwrap(overlays.first { $0.owner === first })

    XCTAssertGreaterThan(overlay.windowNumber, 0)

    let press = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
        windowNumber: overlay.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: 1))

    XCTAssertNil(picker.handle(press))
    XCTAssertEqual(resolved, [first], "the pick resolved the overlay, not the window it covers")

    picker.end()

    XCTAssertTrue(overlays.allSatisfy { !$0.isVisible })
  }

  /// Catches an overlay left on screen after the window it covers closes. Its clicks would be
  /// dropped, which swallows clicks on whatever sits behind it.
  func testAnOverlayLeavesTheScreenWhenItsWindowCloses() {
    let owner = makeOwner()
    let overlay = PickOverlayWindow(covering: owner)

    addTeardownBlock { @MainActor in overlay.detach() }

    overlay.ownerIsShowing = { _ in true }
    overlay.followOwner()
    XCTAssertTrue(overlay.isOrderedIn, "the overlay never ordered in, so the test proves nothing")

    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: owner)
    RunLoop.main.run(mode: .default, before: .distantPast)

    XCTAssertFalse(overlay.isOrderedIn, "the overlay stayed over a closed window")
  }

  /// Catches an overlay left on screen after the window it covers minimizes.
  func testAnOverlayLeavesTheScreenWhenItsWindowMinimizes() {
    let owner = makeOwner()
    let overlay = PickOverlayWindow(covering: owner)

    addTeardownBlock { @MainActor in overlay.detach() }

    overlay.ownerIsShowing = { _ in true }
    overlay.followOwner()
    XCTAssertTrue(overlay.isOrderedIn, "the overlay never ordered in, so the test proves nothing")

    overlay.ownerIsShowing = { _ in false }
    NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: owner)
    RunLoop.main.run(mode: .default, before: .distantPast)

    XCTAssertFalse(overlay.isOrderedIn, "the overlay stayed over a minimized window")
  }
}
