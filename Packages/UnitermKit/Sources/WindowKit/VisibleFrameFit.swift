import AppKit

/// Keeps a window where its buttons stay reachable. A window whose content grows can end up taller
/// than the screen, or partly outside it.
@MainActor
enum VisibleFrameFit {
  /// The frame a window may take on a screen. It is never taller than the visible area and never
  /// outside it, so no button sits where a pointer cannot reach.
  nonisolated static func fitted(_ frame: NSRect, in visible: NSRect) -> NSRect {
    var fitted = frame

    fitted.size.height = min(frame.height, visible.height)
    fitted.size.width = min(frame.width, visible.width)
    fitted.origin.x = min(max(frame.minX, visible.minX), visible.maxX - fitted.width)
    fitted.origin.y = min(max(frame.minY, visible.minY), visible.maxY - fitted.height)

    return fitted
  }

  /// Moves and shrinks the window to its screen's visible area when it sticks out of it.
  static func fit(_ window: NSWindow) {
    guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }

    let frame = fitted(window.frame, in: visible)

    if frame != window.frame { window.setFrame(frame, display: true) }
  }
}
