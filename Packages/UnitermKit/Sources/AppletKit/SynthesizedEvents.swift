import AppKit

/// The events a program's input command builds, kept apart from the events the system delivers.
///
/// A program's key press goes to one web view and nowhere else. The window's key route and every
/// view's key equivalent handling sit on the path of an event the system delivers, and uniterm never
/// posts a synthesized event there. WebKit does: it sends a key the page left unhandled back through
/// the application. So the application asks this registry first and drops a key it holds. A window or
/// a view that sees a key equivalent asks it too, so no route can carry a synthesized Cmd-W or Cmd-T
/// to a window or the app menu even if one were ever handed over.
///
/// The registry holds events weakly, by identity. A delivered event leaves it when AppKit lets go.
@MainActor
public enum SynthesizedEvents {
  private static let events = NSHashTable<NSEvent>(options: [
    .weakMemory, .objectPointerPersonality,
  ])

  /// Marks an event as built by a program's input command.
  public static func mark(_ event: NSEvent) {
    events.add(event)
  }

  /// True when the event was built by a program's input command.
  public static func contains(_ event: NSEvent) -> Bool {
    events.contains(event)
  }
}
