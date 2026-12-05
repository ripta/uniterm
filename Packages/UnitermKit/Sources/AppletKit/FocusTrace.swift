import AppKit
import os

/// Logs the steps that move the keyboard between panes, so a pane that never takes the keyboard
/// leaves a record of who held it and when. The UI tests' kept log collects this category.
///
/// A line names a responder by its type and its accessibility identifier. It never names what a
/// pane shows.
public enum FocusTrace {
  private static let logger = Logger(subsystem: "dev.uniterm.app", category: "focus")

  public static func log(_ message: String) {
    logger.log("\(message, privacy: .public)")
  }

  /// The responder's type and accessibility identifier, or `nil` when there is none. A window
  /// that is its own first responder reads as its class, which says nothing inside it holds the
  /// keyboard.
  @MainActor
  public static func describe(_ responder: NSResponder?) -> String {
    guard let responder else { return "nil" }

    let name = String(describing: type(of: responder))
    let identifier = (responder as? NSView)?.accessibilityIdentifier() ?? ""

    return identifier.isEmpty ? name : "\(name)#\(identifier)"
  }

  /// The window's key state and its first responder, for one line of the log.
  @MainActor
  public static func describe(window: NSWindow?) -> String {
    guard let window else { return "window=nil" }

    return "key=\(window.isKeyWindow) responder=\(describe(window.firstResponder))"
  }
}
