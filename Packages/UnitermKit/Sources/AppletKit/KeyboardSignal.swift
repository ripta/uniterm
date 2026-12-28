import AppKit

/// Says when the keyboard may have come to a view or left it, for a pane that does something when
/// its user arrives. It listens to the view's own window, so a view with no window hears nothing.
///
/// The view calls `viewDidMoveToWindow` from its own, and keeps the signal for as long as it lives.
@MainActor
public final class KeyboardSignal: NSObject {
  /// The window became key while the keyboard is in the view.
  public var onWindowKey: (() -> Void)?

  /// The window's keyboard moved. `isInside` says whether it is in the view now, which is not yet
  /// settled: a move inside the view can pass through the window.
  public var onResponderMoved: ((_ isInside: Bool) -> Void)?

  /// The keyboard may have left: it moved, the window stopped being key, or the view left it.
  public var onMayHaveLeft: (() -> Void)?

  private weak var view: NSView?
  private var responderWatch: NSKeyValueObservation?

  public init(view: NSView) {
    self.view = view
  }

  /// Whether the window's keyboard is in the view.
  public var holdsKeyboard: Bool {
    guard let view, let responder = view.window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: view)
  }

  public func viewDidMoveToWindow() {
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    responderWatch = nil

    guard let window = view?.window else {
      onMayHaveLeft?()
      return
    }

    center.addObserver(
      self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification,
      object: window)
    center.addObserver(
      self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification,
      object: window)
    responderWatch = window.observe(\.firstResponder) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.responderMoved() }
    }
  }

  private func responderMoved() {
    onResponderMoved?(holdsKeyboard)
    onMayHaveLeft?()
  }

  @objc private func windowResignedKey() {
    onMayHaveLeft?()
  }

  @objc private func windowBecameKey() {
    if holdsKeyboard { onWindowKey?() }
  }
}
