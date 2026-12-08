import AppKit
import OSLog
import WindowKit

/// The app's `NSApplication`. It hands each event to pick mode's gate before anything else sees
/// it. Local event monitors run inside `sendEvent`, so filtering ahead of `super` keeps every
/// applet's own monitor from acting on a click that only picks.
@MainActor
class UnitermApplication: NSApplication {
  /// Whether a quit already waits for the layout read. The delegate answers it. A second
  /// `terminate(_:)` while a `terminateLater` is pending ended the process at once in a UI run,
  /// without asking the delegate and without the launch finishing. Every route to quit passes
  /// through `terminate(_:)`, so one guard here covers the Quit menu item and a quit Apple event.
  var holdsQuit: @MainActor () -> Bool = { false }

  private let logger = Logger(subsystem: "dev.uniterm.app", category: "app")

  override func terminate(_ sender: Any?) {
    if holdsQuit() {
      logger.log("A repeat quit during the layout read was dropped")
      return
    }

    super.terminate(sender)
  }

  override func sendEvent(_ event: NSEvent) {
    guard let event = PickEventGate.apply(event) else { return }

    super.sendEvent(event)
  }
}
