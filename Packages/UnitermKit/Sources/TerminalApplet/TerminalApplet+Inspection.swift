import AppletKit

extension TerminalApplet {
  /// The mode is the only value the pane holds beyond its tabs.
  public func inspectionSections() -> [AppletInspectionSection] {
    [
      AppletInspectionSection(
        id: "terminal", heading: "Terminal",
        fields: [.text("mode", "Mode", mode.rawValue)])
    ]
  }

  /// What the tab holds in memory. It reads the tab's stored values and the session's own exit flag.
  /// It starts no session, checks no directory, and reads no process table, so a tab that waits for
  /// its directory stays waiting.
  public func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    guard let tab = tabs.first(where: { $0.id == tab }) else { return [] }

    return [
      AppletInspectionSection(
        id: "terminal", heading: "Terminal",
        fields: [
          .number("pid", "Process ID", tab.processIdentity.map { Int($0.pid) }),
          .number("started", "Process start time", tab.processIdentity?.started),
          .text("osc7", "Directory the shell reported", tab.shellReportedDirectory),
          .text("start-directory", "Directory it started in", tab.startPath),
          .text("remote", "Remote source", Self.remoteLine(tab.remoteSource)),
          .number("exit-code", "Last failed exit code", tab.failedExitCode),
          .flag("waiting", "Waiting for its directory", tab.isWaitingForDirectory),
          .flag("awaiting-run", "Awaiting its first run", tab.awaitingRun),
          .flag("exited", "Session exited", tab.session?.hasExited ?? false),
          .text("owner", "Opened by grant", tabOwners[tab.id]?.grant),
        ])
    ]
  }

  private static func remoteLine(_ source: RemoteSource?) -> String? {
    switch source {
    case .client(let name): return "client: \(name)"
    case .host(let host): return "host: \(host)"
    case nil: return nil
    }
  }
}
