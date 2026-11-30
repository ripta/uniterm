import AppletKit
import BrowserInspector

/// The commands that reach WebKit through the private module's direct calls. Each one names a tab
/// this controller opened and one capability. Shared dispatch refuses a command whose capability
/// the build lacks before it gets here, and every call checks the same report again.
///
/// Nothing here is saved in the layout. A tab drops what a run set when the run ends, the grant is
/// revoked, the tab leaves the controller, or the tab closes. A pop-up a page opens is another tab
/// that no controller owns, so no command reaches it.
extension BrowserApplet {
  var privateGate: PrivateCapabilityGate {
    PrivateCapabilityGate(report: services.privateCapabilities)
  }

  /// Runs a private call and turns its failure into the command error a script sees.
  static func refusing<Result>(_ body: () throws -> Result) throws(AppletCommandError) -> Result {
    do {
      return try body()
    } catch let error as PrivateCapabilityError {
      throw AppletCommandError(.unsupportedCapability, error.description)
    } catch {
      throw AppletCommandError(.failed, "the private call failed: \(error)")
    }
  }

  func watchResourceLoads(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var watch = true

    if case .bool(let flag)? = command.arguments["enabled"] { watch = flag }

    let gate = privateGate

    try Self.refusing { try owned.watchResourceLoads(watch, gate: gate) }

    return .immediate(.object(["watching": .bool(watch)]))
  }

  func watchConsole(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var watch = true

    if case .bool(let flag)? = command.arguments["enabled"] { watch = flag }

    if watch, !owned.directSettings.watchesConsole {
      let held = tabs.filter {
        tabOwners[$0.id] == command.caller && $0.directSettings.watchesConsole
      }.count

      guard held < BrowserEventLimits.consoleWatchesPerRun else {
        throw AppletCommandError(
          .busy,
          "this controller already watches the console of \(BrowserEventLimits.consoleWatchesPerRun) "
            + "tabs. Stop one first")
      }
    }

    let gate = privateGate

    try Self.refusing { try owned.watchConsole(watch, gate: gate) }

    return .immediate(.object(["watching": .bool(watch)]))
  }

  func setDeviceScale(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .number(let scale)? = command.arguments["scale"], scale.isFinite else {
      throw AppletCommandError(.badArgument, "the scale is missing")
    }

    guard scale == 0 || DirectWebKit.deviceScaleRange.contains(scale) else {
      throw AppletCommandError(
        .badArgument,
        "the scale is 0 to clear it, or from \(DirectWebKit.deviceScaleRange.lowerBound) to "
          + "\(DirectWebKit.deviceScaleRange.upperBound)")
    }

    let gate = privateGate

    try Self.refusing { try owned.setDeviceScale(scale == 0 ? nil : scale, gate: gate) }

    return .immediate(.object(["scale": .number(scale)]))
  }

  /// The timezone capability is off. The process-pool route failed its smoke test, since a pop-up
  /// inherits its opener's zone. The per-target protocol route was not tried.
  ///
  /// The command stays in the schema and refuses, even when a set lists the capability.
  func setTimezone(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    _ = try ownedTab(of: command)

    throw AppletCommandError(
      .unsupportedCapability,
      "the set-timezone command needs the \(PrivateCapability.timezone.capabilityName) capability, "
        + "which this build does not have. The process-pool route failed its smoke test, since a "
        + "pop-up inherits its opener's zone, and the protocol route was not tried")
  }
}
