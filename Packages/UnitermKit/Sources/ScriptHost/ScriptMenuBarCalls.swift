import Foundation
import ProcessInspection
import ScriptWire
import StatusKit

extension ScriptHost {
  /// Gives the host the part of the app that owns the status items. The host calls it once, before
  /// any controller runs. `clock`, `timer`, and `nextTurn` are for tests.
  public func installMenuBar(
    presenter: any MenuBarPresenting,
    clock: @escaping () -> TimeInterval = { SystemStatusClock().now },
    timer: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      MenuBarIcons.liveTimer,
    nextTurn: @escaping (@escaping @MainActor () -> Void) -> Void = MenuBarIcons.liveNextTurn
  ) {
    menuBar?.removeAll()

    let icons = MenuBarIcons(presenter: presenter, clock: clock, timer: timer, nextTurn: nextTurn)

    icons.onHidden = { [weak self] id in
      guard let self, let name = controllerName(id) else { return }

      onMenuBarIconHidden?(name)
    }

    icons.onChoose = { [weak self] id, command, value in
      self?.recordMenuBarEvent(connection: id, command: command, value: value)
    }

    icons.onRevoke = { [weak self] id in
      guard let self, liveRun(id) != nil else { return }

      revokeControllers([id])
    }

    menuBar = icons
  }

  func setMenuBarIcon(
    symbol: String, tint: String?, on connection: ScriptConnection
  ) throws -> ScriptValue {
    let icons = try requireMenuBar()
    let caller = try requireCaller(connection)

    var named: MenuBarTint?

    if let tint {
      guard let found = MenuBarTint(rawValue: tint) else {
        throw ScriptCallError.badArgument(
          "the tint :\(tint) is not one uniterm names. The tints are \(MenuBarTint.spellings)")
      }

      named = found
    }

    let outcome = try icons.set(
      icon: connection.id, source: budgetSource(for: connection, caller: caller).key,
      state: MenuBarIconState(symbol: symbol, tint: named),
      label: controllerNameParts(connection.id) ?? "a controller")

    if isStopped(connection.id) { noteMenuBarStop(of: connection.id, stopped: true) }

    return .record(["outcome": .string(outcome.rawValue)])
  }

  /// Sets the script's part of its drop-down, and spends no turns. A layout that breaks a rule
  /// refuses the call and leaves the drop-down as it was.
  func setMenuBarMenu(layout: String, on connection: ScriptConnection) throws -> ScriptValue {
    let icons = try requireMenuBar()

    _ = try requireCaller(connection)

    guard let commands = commandRuns[connection.id]?.menuBarCommands else {
      throw ScriptCallError.refused("This run holds no :menu-bar permission.")
    }

    let rows = try MenuBarLayout.parse(
      json: layout, commands: commands, hasSymbol: { icons.hasSymbol($0) })

    icons.setMenu(run: connection.id, rows: rows)

    return .record(["outcome": .string("replaced")])
  }

  /// Tells the icons what the stop watch saw of a run, with whether the run has a terminal.
  func noteMenuBarStop(of id: UInt64, stopped: Bool) {
    guard let menuBar, let run = liveRun(id) else { return }

    let hasTerminal = ProcessInspection.hasControllingTerminal(pid: run.pid) ?? false

    menuBar.noteStop(run: id, stopped: stopped, hasTerminal: hasTerminal)
  }

  func removeMenuBarIcon(on connection: ScriptConnection) throws -> ScriptValue {
    let outcome = try requireMenuBar().remove(icon: connection.id)

    return .record(["outcome": .string(outcome.rawValue)])
  }

  private func requireMenuBar() throws -> MenuBarIcons {
    guard let menuBar else {
      throw ScriptCallError.refused("uniterm has no menu bar to show an icon in")
    }

    return menuBar
  }
}
