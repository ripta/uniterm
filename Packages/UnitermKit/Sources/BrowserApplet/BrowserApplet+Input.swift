import AppKit
import AppletKit
import StatusKit

/// A controller's mouse, scroll, and key input, delivered to the web view of a tab it opened.
///
/// The events are AppKit events handed straight to the web view, so the page sees trusted input
/// with user activation, as it does for the user's own. The tab's gates on downloads, pop-ups, and
/// links to other apps see a synthesized click as the user's, since the view's own mouse-up is what
/// they watch for.
///
/// Input acts as the user's does. A click moves keyboard focus to the tab, and a key press to a tab
/// that does not hold focus focuses it first. A focus move that fails delivers nothing. A tab the
/// user cannot type into, because another tab is selected or no window shows it, is refused with a
/// structured error, and the command does not select it. Select is its own command.
///
/// No key reaches a window key or the menu. Nothing here posts an event to the application, the
/// web view refuses a synthesized key equivalent, and a command key is refused at the boundary.
extension BrowserApplet {
  // MARK: Pointer

  func click(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    let target = try inputTarget(of: command)
    let point = try viewPoint(command, in: target.view)
    var count = 1

    if case .number(let number)? = command.arguments["count"] { count = Int(number) }

    let events = TrustedInput.clickEvents(
      at: target.view.convert(point, to: nil), count: count, windowNumber: target.windowNumber)

    try focus(target, for: command, input: .pointer)
    deliver(events, to: target, for: command)

    return .immediate(.object(["events": .number(Double(events.count))]))
  }

  func scroll(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    let target = try inputTarget(of: command)
    let point = try viewPoint(command, in: target.view)
    var dx = 0.0
    var dy = 0.0

    if case .number(let number)? = command.arguments["delta-x"] { dx = number }

    if case .number(let number)? = command.arguments["delta-y"] { dy = number }

    guard dx != 0 || dy != 0 else {
      throw AppletCommandError(.badArgument, "name a delta-x or a delta-y that is not zero")
    }

    guard
      let events = TrustedInput.scrollEvents(
        atWindowPoint: target.view.convert(point, to: nil), dx: dx, dy: dy)
    else {
      throw AppletCommandError(.failed, "the scroll could not be built")
    }

    try focus(target, for: command, input: .pointer)
    deliver(events, to: target, for: command)

    return .immediate(.object(["events": .number(Double(events.count))]))
  }

  // MARK: Keys

  func pressKey(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let target = try inputTarget(of: command)

    guard case .string(let key)? = command.arguments["key"] else {
      throw AppletCommandError(.badArgument, "the key is missing")
    }

    var names: [String] = []

    if case .array(let values)? = command.arguments["modifiers"] {
      for case .string(let name) in values { names.append(name) }
    }

    let stroke: TrustedInput.Stroke

    do {
      stroke = try TrustedInput.stroke(
        key: key, modifiers: try TrustedInput.modifiers(named: names))
    } catch let refusal as TrustedInput.Refusal {
      throw AppletCommandError(.badArgument, refusal.message)
    } catch {
      throw AppletCommandError(.badArgument, "the key was refused")
    }

    let events = TrustedInput.events(for: stroke, windowNumber: target.windowNumber)

    try focus(target, for: command, input: .keys)
    deliver(events, to: target, for: command)

    return .immediate(.object(["events": .number(Double(events.count))]))
  }

  func typeText(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let target = try inputTarget(of: command)

    guard case .string(let text)? = command.arguments["text"] else {
      throw AppletCommandError(.badArgument, "the text is missing")
    }

    let strokes: [TrustedInput.Stroke]

    do {
      strokes = try TrustedInput.strokes(typing: text)
    } catch let refusal as TrustedInput.Refusal {
      throw AppletCommandError(.badArgument, refusal.message)
    } catch {
      throw AppletCommandError(.badArgument, "the text was refused")
    }

    let events = strokes.flatMap { TrustedInput.events(for: $0, windowNumber: target.windowNumber) }

    try focus(target, for: command, input: .keys)
    deliver(events, to: target, for: command)

    return .immediate(.object(["events": .number(Double(events.count))]))
  }

  // MARK: Target

  /// Whether a command sends pointer input or keys.
  enum InputKind {
    case pointer
    case keys
  }

  @MainActor
  struct InputTarget {
    let tab: BrowserTab
    let view: BrowserWebView
    let window: NSWindow
    var windowNumber: Int { window.windowNumber }
  }

  /// The tab's web view, when the user could type into it: the tab is this controller's, it is the
  /// selected tab, and a window shows it. Any other tab has no view on screen, so input has
  /// nowhere to go, and the command says so and leaves the selection alone.
  private func inputTarget(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> InputTarget
  {
    let owned = try ownedTab(of: command)

    guard owned === tab else {
      throw AppletCommandError(
        .failed, "the tab is not selected, so the user could not type into it. Select it first")
    }

    guard let view = owned.webView as? BrowserWebView, let window = view.window else {
      throw AppletCommandError(.failed, "no window shows the tab, so input has nowhere to go")
    }

    return InputTarget(tab: owned, view: view, window: window)
  }

  /// A point of the web view, in its own coordinates from the top-left corner. A point outside the
  /// view is refused, as a click there would land on something else.
  private func viewPoint(_ command: ValidatedAppletCommand, in view: NSView)
    throws(AppletCommandError) -> NSPoint
  {
    guard case .number(let x)? = command.arguments["x"],
      case .number(let y)? = command.arguments["y"],
      x.isFinite, y.isFinite
    else {
      throw AppletCommandError(.badArgument, "x and y name a point of the page")
    }

    guard x >= 0, y >= 0, x < view.bounds.width, y < view.bounds.height else {
      throw AppletCommandError(
        .badArgument,
        "the point is outside the page, which is \(Int(view.bounds.width)) by "
          + "\(Int(view.bounds.height)) points")
    }

    let point = NSPoint(x: x, y: y)

    return view.isFlipped ? point : NSPoint(x: x, y: view.bounds.height - y)
  }

  /// Gives the keyboard to the tab's view as the user's click on it would. A view that holds it
  /// already stays, and costs the program nothing. Any other move goes through the host's gate,
  /// which refuses it when the program's keyboard budget is spent and takes a turn once the move
  /// has happened. A move AppKit refuses, as when another view will not resign, is an error and
  /// takes none.
  ///
  /// A page whose process serves a waiting dialog never takes the keyboard. A click or a scroll goes
  /// to it as the user's does, which also leaves the keyboard on what stands in for the page, and
  /// WebKit treats both alike. A key press or typed text is refused before anything is sent, since
  /// the user's keys land on the stand-in and reach no page. The refusal says what the page waits
  /// on, as much as the program may be told.
  private func focus(
    _ target: InputTarget, for command: ValidatedAppletCommand, input: InputKind
  ) throws(AppletCommandError) {
    if let block = pageBlock(of: target.tab, for: command.caller) {
      guard input == .pointer else {
        throw AppletCommandError(
          .failed,
          block.reason + ", so nothing was sent. Answer "
            + (block == .ownDialog ? "the" : "that") + " dialog first")
      }

      return
    }

    if holdsKeyboard(target.view, in: target.window) { return }

    let moved = try host?.applet(self, take: .keyboard, for: command.budget) {
      target.window.makeFirstResponder(target.view)
    }

    guard moved == true else {
      throw AppletCommandError(
        .failed, "the tab could not take keyboard focus, so nothing was sent")
    }
  }

  /// True when the window's first responder is the view or a view inside it.
  func holdsKeyboard(_ view: NSView, in window: NSWindow) -> Bool {
    guard let held = window.firstResponder else { return false }

    if held === view { return true }

    return (held as? NSView)?.isDescendant(of: view) ?? false
  }

  private func deliver(
    _ events: [NSEvent], to target: InputTarget, for command: ValidatedAppletCommand
  ) {
    target.tab.deliver(events, to: target.view, for: command.budget)
  }
}
