import AppKit
import Foundation
import PaneModel
import ScriptHost

/// The window side of `uniterm open`. The host calls it only for a request the user allowed, so
/// nothing here asks again.
///
/// A path stays a string until this point, and the URL is built without asking the file system, so
/// the first look at a path is the router's own, after the approval.
@MainActor
public final class ScriptFileOpener: ScriptFileOpening {
  private let windows: WindowSet
  private let coordinator: LaunchOpenCoordinator

  public init(windows: WindowSet, coordinator: LaunchOpenCoordinator) {
    self.windows = windows
    self.coordinator = coordinator
  }

  /// A command in a terminal session anchors to that session's pane. A command in none anchors to
  /// the focused pane of the most recently key window, which the coordinator falls back to.
  ///
  /// An open under a standing allowance past the coordinator's bound is busy before it spends a
  /// turn, and nothing is queued. An open the user just allowed is queued past the bound, since it
  /// waited on the user's own answer.
  public func open(
    _ paths: [String], from caller: ScriptCaller?, approval: ScriptOpenApproval
  ) throws(ScriptCallError) {
    if case .standingAllowance = approval, !admitsOpen { throw .busy(Self.busyText) }

    let urls = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }

    let admitted: ProgramOpenApproval

    switch approval {
    case .namedRequest:
      admitted = .namedRequest

    case .standingAllowance(let budget):
      admitted = .standingGrant(try windows.payTurn(.opening, for: budget))
    }

    coordinator.receiveProgramOpen(urls, approval: admitted) { [weak windows] in
      guard let caller, let window = caller.window, let pane = caller.pane,
        let controller = windows?.controller(forScriptWindow: window),
        controller.contains(pane: pane)
      else { return nil }

      return RouteAnchor(controller: controller, pane: pane)
    }
  }

  /// The text a busy open gets. It matches the refusal of a question past the bound.
  static let busyText = "Too many requests wait for you in uniterm. Try again later."

  public var admitsOpen: Bool { coordinator.admitsProgramOpen }

  public func label(of caller: ScriptCaller) -> String? {
    guard let window = caller.window, let pane = caller.pane,
      let controller = windows.controller(forScriptWindow: window),
      let applet = controller.paneArea.applet(for: pane)
    else { return nil }

    return applet.title
  }
}
