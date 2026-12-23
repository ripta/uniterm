import AppletKit
import BrowserInspector
import Foundation

/// The commands that debug a controller's tab: breakpoints, pauses, evaluation in a paused frame,
/// matched CSS rules, and profiles.
///
/// A pause arrives as a `debugger-paused` event. Every command that changes the debugger answers at
/// once, and what WebKit says afterward arrives as a `debugger` event. An evaluation, a set of
/// matched rules, and a profile answer with a result handle and finish through the existing result
/// commands. A page that stays paused resumes at the host's deadline, and the controller must start
/// debugging again to pause it again.
extension BrowserApplet {
  func watchDebugger(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var watch = true

    if case .bool(let flag)? = command.arguments["enabled"] { watch = flag }

    guard watch else {
      owned.cutDebug(reason: "requested")

      return .immediate(.object(["debugging": .bool(false)]))
    }

    if !owned.directSettings.debugs { try requireInspectorRoom(for: owned, caller: command.caller) }

    try requireIsolatedPageGroup(owned)

    let gate = privateGate
    let timing = services.debugTiming
    let caller = command.caller

    try Self.refusing {
      try owned.enableDebugging(owner: caller, gate: gate, timing: timing)
    }

    return .immediate(.object(["debugging": .bool(true)]))
  }

  func setBreakpoint(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var url: String?
    var regex: String?
    var column: Int?

    if case .string(let text)? = command.arguments["url"] { url = text }
    if case .string(let text)? = command.arguments["url-regex"] { regex = text }
    if case .number(let number)? = command.arguments["column"] { column = Int(number) }

    guard (url == nil) != (regex == nil) else {
      throw AppletCommandError(.badArgument, "give url or url-regex, not both and not neither")
    }

    guard case .number(let line)? = command.arguments["line"] else {
      throw AppletCommandError(.badArgument, "the line is missing")
    }

    let control = try debugging(owned)
    let reference = try Self.debugging {
      try owned.addBreakpoint(
        control, url: url, urlRegex: regex, line: Int(line), column: column)
    }

    return .immediate(.object(["breakpoint": .string(reference)]))
  }

  func removeBreakpoint(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let reference)? = command.arguments["breakpoint"] else {
      throw AppletCommandError(.badArgument, "the breakpoint is missing")
    }

    guard owned.removeBreakpoint(reference) else {
      throw endedRefusal(
        .breakpoint, reference, on: owned.id, "that breakpoint is not held on this tab",
        ended: "that breakpoint")
    }

    return .immediate(.object(["removed": .bool(true)]))
  }

  func pauseDebugger(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let control = try debugging(try ownedTab(of: command))

    try Self.debugging { try control.pause() }

    return .immediate(.object(["pausing": .bool(true)]))
  }

  func resumeDebugger(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let control = try debugging(try ownedTab(of: command))

    try Self.debugging { try control.resume() }

    return .immediate(.object(["resumed": .bool(true)]))
  }

  func stepDebugger(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let control = try debugging(try ownedTab(of: command))

    guard case .string(let name)? = command.arguments["kind"], let step = DebugStep(rawValue: name)
    else { throw AppletCommandError(.badArgument, "the step is over, into, or out") }

    try Self.debugging { try control.step(step) }

    return .immediate(.object(["stepping": .bool(true)]))
  }

  func setPauseOnExceptions(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let control = try debugging(try ownedTab(of: command))

    guard case .string(let name)? = command.arguments["state"],
      let state = DebugExceptions(rawValue: name)
    else { throw AppletCommandError(.badArgument, "the state is none, uncaught, or all") }

    try Self.debugging { try control.setPauseOnExceptions(state) }

    return .immediate(.object(["state": .string(state.rawValue)]))
  }

  func evaluateOnFrame(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let expression)? = command.arguments["expression"],
      case .number(let frame)? = command.arguments["frame"], let caller = command.caller
    else { throw AppletCommandError(.badArgument, "the frame and the expression are required") }

    var gesture = false

    if case .bool(let flag)? = command.arguments["gesture"] { gesture = flag }

    if gesture, !command.permissions.contains(.browserInput) {
      throw AppletCommandError(
        .permissionMissing,
        "evaluating with a user gesture needs browser input as well as browser debug, since the "
          + "page sees your activation")
    }

    if !command.permissions.contains(.browserScript) {
      throw AppletCommandError(
        .permissionMissing,
        "evaluating in a frame runs page code as you, so it needs browser-script as well as "
          + "browser debug")
    }

    let control = try debugging(owned)
    let handle = try results.reserve(owner: caller, tab: owned.id, kind: command.callerKind)

    resultPowers[handle] = .browserDebug

    owned.noteScripted()

    let tab = owned.id
    let call = ActivationCall(in: owned.activations)
    let activation =
      gesture ? owned.activation(of: call, for: command.budget) : PageActivation.none

    Task { @MainActor [weak self] in
      do {
        let value = try await control.evaluate(
          frame: Int(frame), expression: expression, activation: activation)

        call.answered()
        self?.finishDebugResult(handle, on: tab, kind: "evaluation", value: Self.json(of: value))
      } catch {
        call.failed(error)
        self?.failDebugResult(handle, on: tab, kind: "evaluation", error: error)
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  func getMatchedStyles(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let selector)? = command.arguments["selector"], let caller = command.caller
    else { throw AppletCommandError(.badArgument, "the selector is missing") }

    if !owned.directSettings.debugs { try requireInspectorRoom(for: owned, caller: caller) }

    let handle = try results.reserve(owner: caller, tab: owned.id, kind: command.callerKind)

    resultPowers[handle] = .browserDebug

    let tab = owned.id
    let gate = privateGate
    let timing = services.debugTiming

    do {
      try Self.refusing {
        try owned.withDebug(
          owner: caller, gate: gate, timing: timing, capability: .cssRules,
          onDrop: { [weak self] reason in
            self?.failQueuedDebugResult(handle, on: tab, kind: "rules", reason: reason)
          }
        ) {
          [weak self] control in
          Task { @MainActor in
            do {
              let rules = try await control.matchedStyles(selector: selector)

              self?.finishDebugResult(handle, on: tab, kind: "rules", value: Self.json(of: rules))
            } catch {
              self?.failDebugResult(handle, on: tab, kind: "rules", error: error)
            }
          }
        }
      }
    } catch {
      results.fail(handle, with: .object(["kind": .string("unsupported"), "message": .string("")]))
      throw error
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  func startProfile(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .number(let duration)? = command.arguments["duration-ms"],
      let caller = command.caller
    else { throw AppletCommandError(.badArgument, "the duration is missing") }

    guard !owned.debug.profiling else {
      throw AppletCommandError(.busy, "busy: this tab is already being profiled")
    }

    if !owned.directSettings.debugs { try requireInspectorRoom(for: owned, caller: caller) }

    let handle = try results.reserve(
      owner: caller, tab: owned.id, kind: command.callerKind, holding: 2 * DebugLimits.profileBytes)

    resultPowers[handle] = .browserDebug

    let tab = owned.id
    let gate = privateGate
    let timing = services.debugTiming

    owned.debug.profiling = true

    do {
      try Self.refusing {
        try owned.withDebug(
          owner: caller, gate: gate, timing: timing, capability: .profiler,
          onDrop: { [weak self] reason in
            self?.failQueuedDebugResult(handle, on: tab, kind: "profile", reason: reason)
          }
        ) {
          [weak self, weak owned] control in
          Task { @MainActor in
            do {
              let body = try await control.profile(milliseconds: Int(duration)) {}

              owned?.debug.profiling = false

              self?.finishProfile(handle, on: tab, body: body)
            } catch {
              owned?.debug.profiling = false

              self?.failDebugResult(handle, on: tab, kind: "profile", error: error)
            }
          }
        }
      }
    } catch {
      owned.debug.profiling = false

      results.fail(handle, with: .object(["kind": .string("unsupported"), "message": .string("")]))
      throw error
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  func stopProfile(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard owned.debug.profiling, let control = owned.runningDebug else {
      throw AppletCommandError(.notFound, "not-running: no profile is running on this tab")
    }

    Task { @MainActor in try? await control.stopProfile() }

    return .immediate(.object(["stopping": .bool(true)]))
  }

  /// A heap snapshot has no size bound before it is sent, and WebKit relays the whole result
  /// through the app. The command stays in the schema and refuses, naming the capability.
  func takeHeapSnapshot(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    _ = try ownedTab(of: command)

    throw AppletCommandError(
      .unsupportedCapability,
      "the take-heap-snapshot command needs the "
        + "\(PrivateCapability.heapSnapshot.capabilityName) capability, which this build does not "
        + "have. A heap snapshot has no size bound before WebKit sends it, so uniterm never asks "
        + "for one")
  }

  // MARK: Plumbing

  /// The running control, which must be debugging. A controller that has not started debugging, or
  /// whose debugger has not finished starting, is told which.
  private func debugging(_ tab: BrowserTab) throws(AppletCommandError) -> DebugControl {
    guard let control = tab.runningDebug else {
      throw AppletCommandError(
        .notFound,
        "not-debugging: start the debugger with watch-debugger, and wait for its ready event")
    }

    return control
  }

  private func finishDebugResult(
    _ handle: String, on tab: AppletTabID, kind: String, value: JSONValue
  ) {
    guard !closed, results.holds(handle) else { return }

    guard let data = try? JSONEncoder().encode(value) else {
      results.fail(
        handle,
        with: .object(["kind": .string("invalid"), "message": .string("the result did not encode")])
      )

      tabByID[tab]?.recordDebugResult(
        handle, kind: kind, size: nil, reason: "invalid")

      return
    }

    let size = results.complete(handle, with: data)

    tabByID[tab]?.recordDebugResult(handle, kind: kind, size: size)
  }

  private func finishProfile(_ handle: String, on tab: AppletTabID, body: NetworkBody) {
    guard !closed, results.holds(handle) else { return }

    results.shrinkReservation(of: handle, to: body.data.count)

    let size = results.complete(handle, with: body.data)

    tabByID[tab]?.recordDebugResult(handle, kind: "profile", size: size)
  }

  private func failDebugResult(_ handle: String, on tab: AppletTabID, kind: String, error: Error) {
    guard !closed, results.holds(handle) else { return }

    let name: String
    let message: String

    if let failure = error as? NetworkBodyError {
      name = failure.name
      message = Self.debugMessage(of: failure)
    } else if let failure = error as? DebugError {
      name = failure.name
      message = failure.description
    } else {
      name = "failed"
      message = "the debugger did not answer"
    }

    results.fail(handle, with: .object(["kind": .string(name), "message": .string(message)]))

    tabByID[tab]?.recordDebugResult(handle, kind: kind, size: nil, reason: name)
  }

  private static func debugMessage(of failure: NetworkBodyError) -> String {
    switch failure {
    case .tooLarge(let size, _):
      return
        "the profile is \(size) bytes, and the most that is kept is \(DebugLimits.profileBytes)"

    case .busy: return "another profile, or a body, is being read on this tab"
    case .timedOut: return "the profile did not arrive in time"
    case .bridgeEnded: return "the debugger ended before the profile arrived"
    default: return "the profile could not be read"
    }
  }

  private static func json(of value: DebugValue) -> JSONValue {
    var fields: [String: JSONValue] = ["kind": .string(value.kind)]

    if let text = value.value { fields["value"] = .string(text) }
    if let size = value.size { fields["size"] = .number(Double(size)) }

    return .object(fields)
  }

  private static func json(of rules: MatchedRules) -> JSONValue {
    .object([
      "rules": .array(
        rules.rules.map { rule in
          var fields: [String: JSONValue] = [
            "selector": .string(rule.selector), "origin": .string(rule.origin),
            "properties-cut": .number(Double(rule.propertiesCut)),
            "properties": .array(
              rule.properties.map {
                .object([
                  "name": .string($0.name), "value": .string($0.value),
                  "important": .bool($0.important),
                ])
              }),
          ]

          if let url = rule.url { fields["url"] = .string(url) }

          return .object(fields)
        }),
      "rules-cut": .number(Double(rules.rulesCut)),
    ])
  }

  /// Runs a debugger call and turns its refusal into the command error a script sees.
  static func debugging<Result>(_ body: () throws -> Result) throws(AppletCommandError) -> Result {
    do {
      return try body()
    } catch let error as DebugError {
      throw debugRefusal(of: error)
    } catch let error as PrivateCapabilityError {
      throw AppletCommandError(.unsupportedCapability, error.description)
    } catch {
      throw AppletCommandError(.failed, "the debugger call failed: \(error)")
    }
  }

  static func debugRefusal(of error: DebugError) -> AppletCommandError {
    let text = error.description

    switch error {
    case .notDebugging, .recovered, .notPaused, .noFrame, .staleFrame, .notReady, .notRunning,
      .unknownBreakpoint, .ended:
      return AppletCommandError(.notFound, text)

    case .busy, .tooManyBreakpoints: return AppletCommandError(.busy, text)
    case .invalid, .badSelector: return AppletCommandError(.badArgument, text)
    case .noNode, .noDocument, .refused: return AppletCommandError(.refused, text)
    case .timedOut: return AppletCommandError(.failed, text)
    }
  }
}

extension BrowserApplet {
  /// Shows the pause card over the selected tab's page while a controller has it paused, and the
  /// stopped card when its debugger could not confirm a resume. A tab in the background shows a
  /// marker in the tab bar instead.
  func syncPause() {
    let view = content.pauseView

    guard !closed else {
      view.hide()

      return
    }

    let tab = self.tab

    if let pause = tab.debug.pause {
      if view.mode != .paused(pause) { view.show(pause) }
    } else if tab.debug.stopped != nil {
      if view.mode != .stopped { view.showStopped() }
    } else if view.mode != .hidden {
      view.hide()
    }
  }
}

extension BrowserApplet {
  /// A pause freezes every page of the pause's page group, which a pop-up shares with the page that
  /// opened it. A pop-up belongs to no controller, so a controller may not pause a page that has
  /// one, or one that is itself one. Measured on this build: a pause of an opener stopped its
  /// pop-up's timers, and left a view of the same process pool and a view of another pool running.
  func requireIsolatedPageGroup(_ tab: BrowserTab) throws(AppletCommandError) {
    let related = tabs.contains { $0 !== tab && $0.pageGroup == tab.pageGroup }

    guard !related else {
      throw AppletCommandError(
        .refused,
        "shared-page-group: a pause would stop a pop-up or the page that opened this tab, which no "
          + "controller owns")
    }
  }
}

extension BrowserApplet {
  /// A call that waited for the debugger to start, whose wait ended without the debugger. Its handle
  /// fails with the reason the debugger stopped, so a script waiting on it is told.
  func failQueuedDebugResult(_ handle: String, on tab: AppletTabID, kind: String, reason: String) {
    guard !closed, results.holds(handle) else { return }

    results.fail(
      handle,
      with: .object([
        "kind": .string(reason),
        "message": .string("the debugger ended before the call could run: \(reason)"),
      ]))

    if let owned = tabByID[tab] {
      owned.debug.profiling = false
      owned.recordDebugResult(handle, kind: kind, size: nil, reason: reason)
    }
  }
}
