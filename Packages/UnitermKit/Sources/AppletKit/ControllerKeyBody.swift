import AppKit

/// A view that shows a body kind which never takes typed text, and so may give a controller the
/// keys that reach it.
///
/// A controller's keys reach it only from a body that adopts this. The terminal, the REPL, and the
/// browser never do, since each takes typed text the host cannot always see. An applet's own
/// proposal decides which of its body kinds adopt. The decision is per body kind, so one applet may
/// adopt for one body and not for another.
@MainActor
public protocol ControllerKeyBody: NSView {
  /// The view whose subtree holds the keyboard while the body takes its keys, or nil while the body
  /// shows something that does not opt in. A message, a standby page, and a hidden view are nil.
  var controllerKeyContent: NSView? { get }
}

/// An applet that can say, before its body exists, whether the body it shows or will show opts in to
/// the controller's keys. A request to hand a group to a controller asks it, so the user reads which
/// panes take keys for the controller before answering. The view that adopts `ControllerKeyBody` is
/// built later and may not exist yet.
@MainActor
public protocol ControllerKeyPassing: Applet {
  /// True when the pane's body kind opts in, whether or not its view is built.
  var bodyPassesControllerKeys: Bool { get }
}
