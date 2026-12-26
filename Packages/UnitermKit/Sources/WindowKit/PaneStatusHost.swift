import AppKit
import AppletKit
import PaneModel
import StatusKit

/// The host an applet holds. It is bound to one pane when the applet takes the pane, and it posts
/// for that pane only.
///
/// The pane ID is a stable identity. It does not depend on the pane still being in the tree, so a
/// message from an applet that outlives its pane keeps the ID it had. The `applet` argument of each
/// call is ignored for identity, so an applet cannot post as another pane.
///
/// The window owns the host's lifetime. It holds each one weakly bound to its applet and drops the
/// entries of applets that are gone.
@MainActor
final class PaneStatusHost: AppletHost {
  let pane: NodeID
  private weak var window: MainWindowController?
  private weak var bound: (any Applet)?
  private var lastTitle: String

  init(pane: NodeID, applet: any Applet, window: MainWindowController) {
    self.pane = pane
    self.window = window
    bound = applet
    lastTitle = applet.title
  }

  /// The pane's source. A title that would read as the host on the bar, which a program in a
  /// terminal can set, is replaced by the pane's kind.
  private var source: StatusSource {
    if let bound { lastTitle = bound.title }

    guard StatusSource.readsAsHost(lastTitle) else {
      return .pane(id: pane.rawValue, name: lastTitle)
    }

    let kind = bound.flatMap { applet in
      window?.appletTypes.first { $0.typeID == applet.typeID }?.displayName ?? applet.typeID
    }

    return .pane(id: pane.rawValue, name: kind ?? "Pane")
  }

  func applet(
    _ applet: any Applet, send delivery: StatusDelivery, level: StatusLevel, text: String
  ) -> StatusRecordID? {
    window?.statusCenter.deliver(delivery, level: level, source: source, text: text)
  }

  /// The route holds this host weakly and the window set strongly. The set outlives every window,
  /// so the route still reaches the user once the window and this host are gone.
  func outcomeRoute() -> (any AppletOutcomeRoute)? {
    guard let set = window?.windowSet else { return nil }

    return PaneOutcomeRoute(host: self, set: set)
  }

  /// Delivers an outcome as the pane's own notice, while the pane's window is still open. False
  /// once the window has closed. A closing window may still exist for a turn, but the set no longer
  /// holds it, and its bar is gone from the screen.
  func deliverToOpenWindow(_ notice: AppletNotice) -> Bool {
    guard let window, window.windowSet?.holds(window) == true else { return false }

    window.statusCenter.deliver(
      AppletAlerts.delivery(of: notice, origin: .user), level: notice.level, source: source,
      text: notice.text)

    return true
  }

  func appletDidExit(_ applet: any Applet) {
    window?.appletDidExit(applet)
  }

  func appletDidChange(_ applet: any Applet) {
    window?.appletDidChange(applet)
  }

  func appletTabsDidChange(_ applet: any Applet, change: AppletTabChange) {
    window?.appletTabsDidChange(applet, change: change)
  }

  func applet(_ applet: any Applet, confirm request: AppletConfirmation, lifetime: LinkLifetime?)
    async -> Bool
  {
    guard let window else { return false }

    return await window.applet(applet, confirm: request, lifetime: lifetime)
  }

  func applet(
    _ applet: any Applet, askUnsaved question: AppletUnsavedQuestion, lifetime: LinkLifetime
  ) async -> AppletUnsavedAnswer {
    guard let window else { return .cancel }

    return await window.applet(applet, askUnsaved: question, lifetime: lifetime)
  }

  func applet(_ applet: any Applet, awaitSaves wait: AppletSaveWait, lifetime: LinkLifetime) async
    -> AppletSaveWaitAnswer
  {
    guard let window else { return .cancel }

    return await window.applet(applet, awaitSaves: wait, lifetime: lifetime)
  }

  func applet(_ applet: any Applet, savePrompting: Bool) {
    window?.applet(applet, savePrompting: savePrompting)
  }

  func applet(
    _ applet: any Applet, askPermission request: AppletPermissionRequest, lifetime: LinkLifetime?
  ) async -> AppletPermissionAnswer {
    guard let window else { return .deny }

    return await window.applet(applet, askPermission: request, lifetime: lifetime)
  }

  func applet(
    _ applet: any Applet, take kind: ProgramBudgetKind, for source: ProgramBudgetSource?,
    move: () -> Bool
  ) throws(AppletCommandError) -> Bool {
    guard let set = window?.windowSet else {
      throw AppletCommandError(.refused, "uniterm is closing this window")
    }

    return try set.takeTurn(kind, for: source, move: move)
  }

  func applet(
    _ applet: any Applet, secondsUntilTurn kind: ProgramBudgetKind, for source: ProgramBudgetSource?
  ) -> TimeInterval? {
    guard let set = window?.windowSet else { return .infinity }

    return set.secondsUntilTurn(kind, for: source)
  }

  func applet(
    _ applet: any Applet, noteRefusal kind: ProgramBudgetKind, for source: ProgramBudgetSource?
  ) {
    window?.windowSet?.noteRefusal(kind, for: source)
  }

  func issueCloseStamp() -> UInt64 {
    window?.issueCloseStamp() ?? 0
  }

  func applet(
    _ applet: any Applet, sessionStarted tab: AppletTabID, pid: pid_t, started: Int,
    generation: UInt64
  ) {
    window?.applet(
      applet, in: pane, sessionStarted: tab, pid: pid, started: started, generation: generation)
  }

  func applet(_ applet: any Applet, sessionEnded tab: AppletTabID, pid: pid_t, started: Int) {
    window?.applet(applet, in: pane, sessionEnded: tab, pid: pid, started: started)
  }

  func applet(_ applet: any Applet, menuForTab tab: AppletTabID) -> NSMenu? {
    window?.tabMenu(for: pane, tab: tab)
  }

  func applet(_ applet: any Applet, loadFailure notice: LoadFailureNotice?) {
    window?.applet(applet, in: pane, loadFailure: notice)
  }

  func applet(_ applet: any Applet, open file: URL) {
    window?.applet(applet, in: pane, open: file)
  }

  func applet(_ applet: any Applet, openShown shown: ShownPath) async {
    await window?.applet(applet, in: pane, openShown: shown)
  }

  func applet(_ applet: any Applet, openFiles files: [URL]) {
    window?.applet(applet, in: pane, openFiles: files)
  }

  func applet(_ applet: any Applet, openInPane files: [URL]) -> Task<Void, Never>? {
    window?.openInPane(files, of: pane)
  }

  func applet(_ applet: any Applet, openLink request: LinkRequest) async -> LinkOpenOutcome {
    guard let window else { return .refused }

    return await window.applet(applet, in: pane, openLink: request)
  }
}
