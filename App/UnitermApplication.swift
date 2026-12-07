import AppKit
import WindowKit

/// The app's `NSApplication`. It hands each event to pick mode's gate before anything else sees
/// it. Local event monitors run inside `sendEvent`, so filtering ahead of `super` keeps every
/// applet's own monitor from acting on a click that only picks.
@MainActor
class UnitermApplication: NSApplication {
  override func sendEvent(_ event: NSEvent) {
    guard let event = PickEventGate.apply(event) else { return }

    super.sendEvent(event)
  }
}
