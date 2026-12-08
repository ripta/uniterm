import AppKit

/// The view of a pick overlay. It takes every click over its window and shows the pick pointer.
@MainActor
private final class PickOverlayView: NSView {
  override var mouseDownCanMoveWindow: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? { self }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .crosshair)
  }
}

/// A transparent window that sits just above one main window while pick mode runs.
///
/// The window server raises a window under a mouse-down before the app sees the event, so dropping
/// the click in the app is too late to keep a window that is not in front from coming forward. A
/// click that lands on this window raises only this window, which can never become key or main and
/// never activates the app. It is a window of its own and not a child of the one it covers, since a
/// click on a child raises its parent with it. It follows the window's frame and order, and it
/// joins the window's Space. It holds the crosshair pointer over every pixel, so no terminal or web
/// view can take the pointer back.
///
/// Its pixels are nearly clear, not clear. The window server lets a click through a pixel with no
/// alpha at all.
@MainActor
final class PickOverlayWindow: NSPanel {
  /// What each pixel of the overlay holds. It is too faint to see and enough to take a click.
  static let faintAlpha: CGFloat = 0.01

  private(set) weak var owner: NSWindow?

  /// Whether the overlay is ordered in over its window. A test reads it.
  private(set) var isOrderedIn = false

  /// Whether the window the overlay covers can be seen. A test replaces it, since a test window is
  /// not on a screen.
  var ownerIsShowing: @MainActor (NSWindow) -> Bool = { $0.isVisible && !$0.isMiniaturized }
  private var observers: [NSObjectProtocol] = []

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init(covering owner: NSWindow) {
    self.owner = owner

    super.init(
      contentRect: owner.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)

    isReleasedWhenClosed = false
    isOpaque = false
    hasShadow = false
    backgroundColor = NSColor.black.withAlphaComponent(Self.faintAlpha)
    ignoresMouseEvents = false
    isExcludedFromWindowsMenu = true
    hidesOnDeactivate = false
    canHide = false
    animationBehavior = .none
    level = owner.level
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    setAccessibilityElement(false)

    let view = PickOverlayView(frame: NSRect(origin: .zero, size: owner.frame.size))

    view.setAccessibilityElement(false)
    contentView = view

    followOwner()

    for name in [
      NSWindow.didResizeNotification, NSWindow.didMoveNotification,
      NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
      NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
    ] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: owner, queue: .main) {
          [weak self] _ in
          MainActor.assumeIsolated { self?.followOwner() }
        })
    }

    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: owner, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.leave() }
      })
  }

  /// Takes the owner's frame and sits just above it, or leaves the screen when the owner cannot be
  /// seen, since a window that is not there takes no clicks. The overlay is ordered again each time the
  /// owner moves, resizes, or changes key or main status, so it stays with the owner through the
  /// changes pick mode can see.
  func followOwner() {
    guard let owner else { return }

    if frame != owner.frame { setFrame(owner.frame, display: false) }

    guard ownerIsShowing(owner) else {
      leave()
      return
    }

    order(.above, relativeTo: owner.windowNumber)
    isOrderedIn = true
  }

  private func leave() {
    orderOut(nil)
    isOrderedIn = false
  }

  /// Takes the overlay off its window and off the screen.
  func detach() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }

    observers = []
    leave()
  }
}
