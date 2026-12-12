import AppKit
import AppletKit
import PaneModel

/// What the walk looks for in a pane. A file is capable in place only in an applet that takes a
/// file as its source. A URL is capable in any pane of an applet that declares its scheme, since
/// the pane opens it as a new tab and not as its source.
enum OpenWalkKind {
  case file
  case url
}

/// What the walk counts as capable, read from an applet's type, so a catalog test can check every
/// shipped applet against it.
public enum OpenCapability {
  /// Whether a file target is capable in a pane of this type. See `OpenWalkKind`.
  public static func takesFileInPlace(_ type: any Applet.Type) -> Bool {
    type is any SourceReplacing.Type
  }
}

/// Who an open acts for. The user's open may start at their focus. A program's open starts only at
/// the pane it names, and fails when that pane is gone.
public enum OpenCaller: Sendable, Equatable {
  case user
  case program
}

/// The walk that every user open follows: start at the origin pane, then go outward through the
/// pane tree to the nearest pane that can open the target. It reads each pane's applet type and
/// never asks the pane.
///
/// A pane that cannot open the target right now still gets the open, so the walk never moves on
/// because of a pane's current state. It never leaves the origin's window. Fallbacks for a missing
/// origin or a missing destination belong to the caller.
@MainActor
enum OpenWalk {
  /// The origin an open starts from. The given anchor stands while its window is open and still
  /// holds its pane. A user's open otherwise starts at the focused pane of the window that was key
  /// last, and is nil when no window is open.
  ///
  /// A program's open never borrows the user's focus. A program with no live anchor has no origin.
  ///
  /// A pane that closes while an open waits for a question or a type lookup is caught here, so
  /// call it again once the wait is over.
  static func origin(
    for anchor: RouteAnchor?, in windows: WindowSet, caller: OpenCaller
  ) -> RouteAnchor? {
    if let anchor = RoutedOpener.live(anchor),
      windows.controllers.contains(where: { $0 === anchor.controller }),
      anchor.controller.contains(pane: anchor.pane)
    {
      return anchor
    }

    return caller == .user ? windows.launchAnchor() : nil
  }

  /// The pane in the origin's window that opens the target, nearest first. Only panes of the
  /// winning applet are candidates, and a pane inside a group a controller owns never is.
  static func destination(
    appletTypeID: String, kind: OpenWalkKind, from origin: RouteAnchor
  ) -> NodeID? {
    let controller = origin.controller

    // The origin is in the tree, since `origin(for:)` checked. Reading order stands in if it is
    // not.
    let order = controller.paneArea.tree.nearestOrder(from: origin.pane) ?? controller.paneIDs

    return controller.userCandidates(appletTypeID: appletTypeID, in: order).first { pane in
      capable(controller.paneArea.applet(for: pane), kind: kind)
    }
  }

  private static func capable(_ applet: (any Applet)?, kind: OpenWalkKind) -> Bool {
    guard kind == .file else { return true }
    guard let applet else { return false }

    return OpenCapability.takesFileInPlace(type(of: applet))
  }

  /// The pane a program's open lands in. A program never walks, so the only candidate is the pane
  /// it names. That pane takes the open when its applet is the winning type, and a file also needs
  /// an applet that takes a file as its source. A pane the user made is never reached by position.
  static func programDestination(
    appletTypeID: String, kind: OpenWalkKind, from origin: RouteAnchor
  ) -> NodeID? {
    let applet = origin.controller.paneArea.applet(for: origin.pane)

    guard applet?.typeID == appletTypeID else { return nil }
    guard capable(applet, kind: kind) else { return nil }

    return origin.pane
  }

  /// The destination for either caller. The user's open walks outward. A program's open does not.
  static func destination(
    appletTypeID: String, kind: OpenWalkKind, from origin: RouteAnchor, caller: OpenCaller
  ) -> NodeID? {
    switch caller {
    case .user: return destination(appletTypeID: appletTypeID, kind: kind, from: origin)
    case .program: return programDestination(appletTypeID: appletTypeID, kind: kind, from: origin)
    }
  }
}
