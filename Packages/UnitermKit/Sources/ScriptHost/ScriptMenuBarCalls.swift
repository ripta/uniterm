import Foundation
import ScriptWire
import StatusKit

extension ScriptHost {
  /// Gives the host the part of the app that owns the status items. The host calls it once, before
  /// any controller runs. `clock` and `timer` are for tests.
  public func installMenuBar(
    presenter: any MenuBarPresenting,
    clock: @escaping () -> TimeInterval = { SystemStatusClock().now },
    timer: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      MenuBarIcons.liveTimer
  ) {
    menuBar?.removeAll()

    let icons = MenuBarIcons(presenter: presenter, clock: clock, timer: timer)

    icons.onHidden = { [weak self] id in
      guard let self, let name = controllerName(id) else { return }

      onMenuBarIconHidden?(name)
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
      label: controllerName(connection.id) ?? "a controller")

    return .record(["outcome": .string(outcome.rawValue)])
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
