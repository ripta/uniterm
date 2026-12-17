import AppletKit

/// The route a pane's applet takes for an outcome that may outlive the pane's window. The pane's
/// own window shows it while that window is open. After that, the window set shows it. See
/// `WindowSet.deliverOrphaned`.
@MainActor
final class PaneOutcomeRoute: AppletOutcomeRoute {
  private weak var host: PaneStatusHost?
  private let set: WindowSet

  init(host: PaneStatusHost, set: WindowSet) {
    self.host = host
    self.set = set
  }

  func deliver(_ notice: AppletNotice) {
    if host?.deliverToOpenWindow(notice) == true { return }

    set.deliverOrphaned(notice)
  }
}
