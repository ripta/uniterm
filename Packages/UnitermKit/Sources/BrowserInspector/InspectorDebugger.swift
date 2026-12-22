import Foundation
import WebKit

/// The bounds on what a controller may hold in the debugger. Every number is a policy value with
/// no setting.
public enum DebugLimits {
  public static let breakpoints = InspectorLimits.maxBreakpoints
  public static let patternBytes = InspectorLimits.maxBreakpointPatternBytes
  public static let frames = InspectorLimits.maxPausedFrames
  public static let expressionBytes = InspectorLimits.maxExpressionBytes
  public static let evalChars = InspectorLimits.evalStringChars
  public static let profileMilliseconds = InspectorLimits.profileMaxMilliseconds
  public static let profileBytes = NetworkLimits.bodyBytes
  public static let cssRules = InspectorLimits.cssRules
  public static let cssProperties = InspectorLimits.cssProperties
  public static let selectorBytes = InspectorLimits.cssSelectorBytes
}

/// One frame of a pause. A frame's number is valid only for the pause that reported it.
public struct DebugFrame: Equatable, Sendable {
  public var index: Int
  public var function: String
  public var url: String
  public var line: Int
  public var column: Int

  public init(index: Int, function: String, url: String, line: Int, column: Int) {
    self.index = index
    self.function = function
    self.url = url
    self.line = line
    self.column = column
  }
}

/// A pause the controller caused: a breakpoint it set, a pause it asked for, a step, or an
/// exception it asked to stop on. `episode` counts the pauses that follow a resume, and a step
/// keeps its episode.
public struct DebugPause: Equatable, Sendable {
  public var episode: Int
  public var reason: String
  public var breakpoint: Int?
  public var frames: [DebugFrame]
  public var framesCut: Int

  /// The pause was too large to read, so it carries no frames.
  public var oversized: Bool

  public init(
    episode: Int, reason: String, breakpoint: Int?, frames: [DebugFrame], framesCut: Int,
    oversized: Bool
  ) {
    self.episode = episode
    self.reason = reason
    self.breakpoint = breakpoint
    self.frames = frames
    self.framesCut = framesCut
    self.oversized = oversized
  }
}

/// What an evaluation in a paused frame returned. The page's value never leaves it as an object.
public struct DebugValue: Equatable, Sendable {
  public var kind: String
  public var value: String?
  public var size: Int?
}

public struct MatchedRule: Equatable, Sendable {
  public struct Property: Equatable, Sendable {
    public var name: String
    public var value: String
    public var important: Bool
  }

  public var selector: String
  public var origin: String
  public var url: String?
  public var properties: [Property]
  public var propertiesCut: Int
}

public struct MatchedRules: Equatable, Sendable {
  public var rules: [MatchedRule]
  public var rulesCut: Int
}

public enum DebugError: Error, Equatable, Sendable, CustomStringConvertible {
  case notDebugging
  case recovered
  case notPaused
  case staleFrame
  case noFrame
  case tooManyBreakpoints(limit: Int)
  case unknownBreakpoint
  case notReady
  case busy
  case notRunning
  case badSelector
  case noNode
  case noDocument
  case invalid(String)
  case refused(String)

  /// No answer came in time. The page may still run the call.
  case timedOut

  case ended

  public var name: String {
    switch self {
    case .notDebugging: return "not-debugging"
    case .recovered: return "recovered"
    case .notPaused: return "not-paused"
    case .staleFrame: return "stale-frame"
    case .noFrame: return "no-frame"
    case .tooManyBreakpoints: return "too-many-breakpoints"
    case .unknownBreakpoint: return "unknown-breakpoint"
    case .notReady: return "not-ready"
    case .busy: return "busy"
    case .notRunning: return "not-running"
    case .badSelector: return "bad-selector"
    case .noNode: return "no-node"
    case .noDocument: return "no-document"
    case .invalid: return "invalid"
    case .refused: return "refused"
    case .timedOut: return "timed-out"
    case .ended: return "bridge-ended"
    }
  }

  public var description: String {
    switch self {
    case .tooManyBreakpoints(let limit): return "too-many-breakpoints (at most \(limit))"
    case .invalid(let why), .refused(let why): return "\(name) (\(why))"
    default: return name
    }
  }
}

/// What a debugging control reports that is not a pause.
public enum DebugControlNotice: Equatable, Sendable {
  case resumed(episode: Int)

  /// The host's deadline passed. The page was resumed and controller debugging is off until it is
  /// switched on again.
  case deadline(episode: Int)

  /// The page was resumed by the pane's Resume, or by the frontend's own fallback.
  case recovered(reason: String)

  /// The page target changed while the page was paused.
  case lost

  /// The breakpoints went onto a replacement page target.
  case reapplied(failures: Int)

  case foreignPauses(count: Int)
  case breakpointResolved(breakpoint: Int, line: Int, column: Int)
  case breakpointFailed(breakpoint: Int, reason: String)
  case commandFailed(command: String, reason: String)
}

/// A controller's hold on the debugger of one web view: breakpoints, pauses, evaluation in a paused
/// frame, matched CSS rules, and a profile. It attaches to the view's shared inspector session.
///
/// Every pause the controller did not cause is resumed by the frontend, so a page's own `debugger`
/// statement never pauses it. The host owns the clock. A page that stays paused past `deadline`
/// from the first pause of an episode is resumed and the breakpoints are removed. Controller
/// debugging then stays off until `enable` is called again, so a recurring breakpoint cannot pause
/// the page a second time. `stop` puts back everything this control added and never touches the
/// network state of the same inspector.
@MainActor
public final class DebugControl {
  private struct Spec {
    var url: String?
    var regex: String?
    var line: Int
    var column: Int?
  }

  private let session: InspectorTabSession
  private let gate: PrivateCapabilityGate
  private let clock: any Clock<Duration>
  private let deadline: Duration
  private let timeouts: InspectorConnection.Timeouts
  private let onPause: @MainActor (DebugPause) -> Void
  private let onNotice: @MainActor (DebugControlNotice) -> Void
  private var token = 0
  private var stopped = false
  private var stopping = false
  private var debugging = false
  private var latched = false
  private var breakpoints: [Int: Spec] = [:]
  private var breakpointSerial = 0
  private var chain: Task<Void, Never>?
  private var paused: DebugPause?
  private var timedEpisode: Int?
  private var timer: Task<Void, Never>?
  private var stepPending = false
  private var recoveryWaiter: CheckedContinuation<Bool, Never>?
  private var recoveryTimer: Task<Void, Never>?
  private var recovering = false
  private var recoveryExpected = false
  private var recoveryOutcome: Bool?
  private let onEnd: @MainActor (InspectorWatchEnd) -> Void

  public static func start(
    on view: WKWebView, gate: PrivateCapabilityGate, capability: PrivateCapability = .debugging,
    timeouts: InspectorConnection.Timeouts = InspectorConnection.Timeouts(),
    session: InspectorTabSession? = nil, clock: any Clock<Duration> = ContinuousClock(),
    deadline: Duration = .seconds(30),
    onPause: @escaping @MainActor (DebugPause) -> Void,
    onNotice: @escaping @MainActor (DebugControlNotice) -> Void,
    onEnd: @escaping @MainActor (InspectorWatchEnd) -> Void
  ) async throws -> DebugControl {
    try gate.run(capability) {}

    let session = session ?? InspectorTabSession(view: view, timeouts: timeouts)
    let control = DebugControl(
      session: session, gate: gate, clock: clock, deadline: deadline, timeouts: timeouts,
      onPause: onPause, onNotice: onNotice, onEnd: onEnd)

    control.token = try await session.attach(
      .debugger,
      listener: InspectorTabSession.Listener(
        onEvent: { [weak control] event in control?.receive(event) },
        onLoss: { _, _ in },
        onEnd: { [weak control] end in
          control?.markEnded()
          onEnd(end)
        },
        onDebug: { [weak control] notice in control?.receive(notice) }))

    return control
  }

  private init(
    session: InspectorTabSession, gate: PrivateCapabilityGate, clock: any Clock<Duration>,
    deadline: Duration, timeouts: InspectorConnection.Timeouts,
    onPause: @escaping @MainActor (DebugPause) -> Void,
    onNotice: @escaping @MainActor (DebugControlNotice) -> Void,
    onEnd: @escaping @MainActor (InspectorWatchEnd) -> Void
  ) {
    self.session = session
    self.gate = gate
    self.clock = clock
    self.deadline = deadline
    self.timeouts = timeouts
    self.onPause = onPause
    self.onNotice = onNotice
    self.onEnd = onEnd
  }

  public var isActive: Bool { !stopped && session.isActive(.debugger) }

  /// Whether the controller may debug now. It is off before `enable` and after a recovery.
  public var isDebugging: Bool { debugging && !latched }

  public var isPaused: Bool { paused != nil }

  public var currentPause: DebugPause? { paused }

  public var breakpointCount: Int { breakpoints.count }

  var ingressStats: InspectorIngressStats { session.ingressStats }

  // MARK: Switching on

  /// Turns controller debugging on. Breakpoints and pauses work only while it is on.
  public func enable() throws {
    guard isActive else { throw DebugError.ended }

    try gate.run(.debugging) {}

    latched = false
    debugging = true

    enqueue { [weak self] in
      do {
        try await self?.send(
          ControlProtocol.setBreakpointsActive, ["op": "dbg-on"], activation: .none)
      } catch {
        self?.debugging = false
        self?.onNotice(
          .commandFailed(command: "watch-debugger", reason: Self.reason(of: error)))
      }
    }
  }

  // MARK: Breakpoints

  /// Sets a breakpoint and answers its number at once. WebKit's refusal arrives later as
  /// `breakpointFailed`, and a breakpoint that resolves arrives as `breakpointResolved`.
  public func setBreakpoint(url: String?, urlRegex: String?, line: Int, column: Int?) throws
    -> Int
  {
    try requireDebugging()

    let pattern: String

    switch (url, urlRegex) {
    case (let url?, nil) where !url.isEmpty: pattern = url
    case (nil, let regex?) where !regex.isEmpty: pattern = regex
    default: throw DebugError.invalid("give an address or an address pattern, not both")
    }

    guard pattern.utf8.count <= DebugLimits.patternBytes else {
      throw DebugError.invalid("a pattern is at most \(DebugLimits.patternBytes) bytes")
    }

    guard line >= 0, line <= Int(Int32.max), column.map({ $0 >= 0 && $0 <= Int(Int32.max) }) ?? true
    else { throw DebugError.invalid("a line and a column are not negative") }

    guard breakpoints.count < DebugLimits.breakpoints else {
      throw DebugError.tooManyBreakpoints(limit: DebugLimits.breakpoints)
    }

    breakpointSerial += 1

    let number = breakpointSerial

    breakpoints[number] = Spec(url: url, regex: urlRegex, line: line, column: column)

    var operation: [String: Any] = ["op": "dbg-bp-set", "id": number, "line": line]

    if let url { operation["url"] = url }
    if let urlRegex { operation["urlRegex"] = urlRegex }
    if let column { operation["column"] = column }

    enqueue { [weak self] in
      do {
        let reply = try await self?.send(
          DebugProtocol.setBreakpointByUrl, operation, activation: .none)

        if let locations = Self.locations(in: reply), let first = locations.first,
          self?.breakpoints[number] != nil
        {
          self?.onNotice(
            .breakpointResolved(breakpoint: number, line: first.line, column: first.column))
        }
      } catch {
        self?.breakpoints[number] = nil
        self?.onNotice(.breakpointFailed(breakpoint: number, reason: Self.reason(of: error)))
      }
    }

    return number
  }

  public func removeBreakpoint(_ number: Int) throws {
    guard isActive else { throw DebugError.ended }
    guard breakpoints.removeValue(forKey: number) != nil else {
      throw DebugError.unknownBreakpoint
    }

    enqueue { [weak self] in
      do {
        try await self?.send(
          DebugProtocol.removeBreakpoint, ["op": "dbg-bp-remove", "id": number], activation: .none)
      } catch {
        self?.onNotice(.commandFailed(command: "remove-breakpoint", reason: Self.reason(of: error)))
      }
    }
  }

  // MARK: Pausing

  public func pause() throws {
    try requireDebugging()

    enqueue { [weak self] in
      await self?.run("pause", DebugProtocol.pause, ["op": "dbg-pause"])
    }
  }

  /// Resumes a paused page. A pause that follows starts a new episode with a new deadline.
  public func resume() throws {
    try requireDebugging()

    guard paused != nil else { throw DebugError.notPaused }

    cancelTimer()

    enqueue { [weak self] in
      await self?.run("resume", DebugProtocol.resume, ["op": "dbg-resume"])
    }
  }

  /// Steps a paused page. The deadline of the episode keeps running.
  public func step(_ step: DebugStep) throws {
    try requireDebugging()

    guard paused != nil else { throw DebugError.notPaused }

    stepPending = true

    enqueue { [weak self] in
      await self?.run("step", step.method, ["op": "dbg-step", "kind": step.rawValue])
    }
  }

  public func setPauseOnExceptions(_ state: DebugExceptions) throws {
    try requireDebugging()

    enqueue { [weak self] in
      await self?.run(
        "set-pause-on-exceptions", DebugProtocol.setPauseOnExceptions,
        ["op": "dbg-exceptions", "state": state.rawValue])
    }
  }

  // MARK: Evaluating

  /// Evaluates `expression` in a frame of the current pause. The page's value comes back as a
  /// string, a number, or a tag, never as an object. With a program's `activation` the page sees
  /// user activation, and the mark runs when the evaluation is sent, after the ones queued before it.
  public func evaluate(frame: Int, expression: String, activation: PageActivation) async throws
    -> DebugValue
  {
    try requireDebugging()

    guard let pause = paused else { throw DebugError.notPaused }

    guard frame >= 0, frame < pause.frames.count else { throw DebugError.noFrame }

    guard !expression.isEmpty, expression.utf8.count <= DebugLimits.expressionBytes else {
      throw DebugError.invalid("an expression is 1 to \(DebugLimits.expressionBytes) bytes")
    }

    let reply: InspectorReply

    do {
      reply = try await ordered {
        try await self.send(
          DebugProtocol.evaluateOnCallFrame,
          [
            "op": "dbg-eval", "frame": frame, "expression": expression,
            "gesture": activation.isForProgram, "episode": pause.episode,
          ], activation: activation)
      }
    } catch { throw Self.debugError(error) }

    guard let object = Self.object(reply), let kind = object["kind"] as? String else {
      throw DebugError.refused("the evaluation reply was not usable")
    }

    return DebugValue(
      kind: kind, value: object["value"] as? String,
      size: (object["size"] as? NSNumber)?.intValue)
  }

  // MARK: Matched rules

  /// The CSS rules that match the first element the selector finds. The reply is cut to a fixed
  /// number of rules and properties.
  public func matchedStyles(selector: String) async throws -> MatchedRules {
    guard isActive else { throw DebugError.ended }

    guard !selector.isEmpty, selector.utf8.count <= DebugLimits.selectorBytes else {
      throw DebugError.invalid("a selector is 1 to \(DebugLimits.selectorBytes) bytes")
    }

    let reply: InspectorReply

    do {
      reply = try await ordered {
        try await self.send(
          DebugProtocol.matchedStyles, ["op": "dbg-css", "selector": selector], activation: .none)
      }
    } catch { throw Self.debugError(error) }

    guard let object = Self.object(reply), let list = object["rules"] as? [[String: Any]] else {
      throw DebugError.refused("the matched rules were not usable")
    }

    let rules = list.compactMap { entry -> MatchedRule? in
      guard let selector = entry["selector"] as? String, let origin = entry["origin"] as? String
      else { return nil }

      let properties = (entry["properties"] as? [[String: Any]] ?? []).compactMap {
        item -> MatchedRule.Property? in
        guard let name = item["name"] as? String, let value = item["value"] as? String else {
          return nil
        }

        return MatchedRule.Property(
          name: name, value: value, important: (item["important"] as? Bool) ?? false)
      }

      return MatchedRule(
        selector: selector, origin: origin, url: entry["url"] as? String, properties: properties,
        propertiesCut: (entry["propertiesCut"] as? NSNumber)?.intValue ?? 0)
    }

    return MatchedRules(rules: rules, rulesCut: (object["rulesCut"] as? NSNumber)?.intValue ?? 0)
  }

  // MARK: Profiling

  /// Profiles the page for `milliseconds` and returns the compact result. `started` runs once the
  /// frontend has accepted the profile.
  public func profile(milliseconds: Int, started: @escaping @MainActor () -> Void) async throws
    -> NetworkBody
  {
    guard isActive, let connection = session.live else { throw DebugError.ended }

    guard (1...DebugLimits.profileMilliseconds).contains(milliseconds) else {
      throw DebugError.invalid("a profile is 1 to \(DebugLimits.profileMilliseconds) ms")
    }

    do {
      return try await connection.fetchProfile(durationMs: milliseconds, started: started)
    } catch let failure as NetworkBodyError {
      throw failure
    } catch {
      throw NetworkBodyError.bridgeEnded
    }
  }

  /// Ends a running profile early. Its result still arrives through `profile`.
  public func stopProfile() async throws {
    guard isActive, let connection = session.live else { throw DebugError.ended }

    guard await connection.stopProfile() else { throw DebugError.notRunning }
  }

  // MARK: Recovery

  /// Resumes the page, removes the bridge's breakpoints, gives the exception setting back, and
  /// turns controller debugging off until `enable` is called again. Returns whether the frontend
  /// confirmed. An unconfirmed recovery ends the control, since the page may still be paused.
  @discardableResult
  public func recover(reason: String) async -> Bool {
    guard !stopped, !recovering else { return false }

    recovering = true

    defer { recovering = false }

    latched = true
    debugging = false
    breakpoints = [:]

    cancelTimer()

    let hadPause = paused != nil

    paused = nil
    recoveryOutcome = nil
    recoveryExpected = true

    defer { recoveryExpected = false }

    guard let connection = session.live, await connection.requestDebugRecovery() else {
      if hadPause { onEnd(.cleanupFailed) }

      return false
    }

    var confirmed = recoveryOutcome

    if confirmed == nil {
      confirmed = await withCheckedContinuation { (waiter: CheckedContinuation<Bool, Never>) in
        recoveryWaiter = waiter

        let clock = clock
        let limit = timeouts.cleanup

        recoveryTimer = Task { @MainActor [weak self] in
          try? await clock.sleep(for: limit)

          self?.finishRecovery(false)
        }
      }
    }

    recoveryTimer?.cancel()
    recoveryTimer = nil

    if confirmed == true {
      onNotice(.recovered(reason: reason))
    } else {
      onEnd(.cleanupFailed)
    }

    return confirmed == true
  }

  /// Ends the control. Every breakpoint is removed, a paused page resumes, and the exception setting
  /// and the frontend's breakpoint setting go back. Whatever the host had queued is dropped first.
  public func stop() async {
    guard !stopping else { return }

    stopping = true

    markEnded()

    if let connection = session.live { _ = await connection.resetControl(scope: .debug) }

    await session.detach(.debugger, token: token)
  }

  fileprivate func markEnded() {
    stopped = true
    paused = nil
    debugging = false
    breakpoints = [:]

    cancelTimer()
    finishRecovery(false)
  }

  // MARK: Receiving

  private func receive(_ event: InspectorEvent) {
    guard !stopped, let json = event.paramsJSON, let data = json.data(using: .utf8),
      let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return }

    func whole(_ key: String) -> Int? { (params[key] as? NSNumber)?.intValue }

    switch event.method {
    case DebugProtocol.paused:
      guard let episode = whole("episode"), let reason = params["reason"] as? String else {
        return
      }

      let frames = (params["frames"] as? [[String: Any]] ?? []).prefix(DebugLimits.frames)
        .compactMap { item -> DebugFrame? in
          guard let index = (item["index"] as? NSNumber)?.intValue,
            let function = item["function"] as? String, let url = item["url"] as? String,
            let line = (item["line"] as? NSNumber)?.intValue,
            let column = (item["column"] as? NSNumber)?.intValue
          else { return nil }

          return DebugFrame(
            index: index,
            function: ConsoleDecoder.cut(function, to: InspectorLimits.pausedFunctionBytes).text,
            url: ConsoleDecoder.cut(url, to: NetworkLimits.urlBytes).text, line: line,
            column: column)
        }

      let pause = DebugPause(
        episode: episode, reason: ConsoleDecoder.cut(reason, to: 32).text,
        breakpoint: whole("breakpoint"), frames: Array(frames),
        framesCut: whole("framesCut") ?? 0, oversized: (params["oversized"] as? Bool) ?? false)

      paused = pause

      stepPending = false

      if timedEpisode != episode { startTimer(for: episode) }

      onPause(pause)

    case DebugProtocol.resumed:
      guard let episode = whole("episode") else { return }

      paused = nil

      if (params["settled"] as? Bool) == true || !stepPending {
        stepPending = false

        cancelTimer()
      }

      onNotice(.resumed(episode: episode))

    case DebugProtocol.breakpointResolved:
      guard let number = whole("breakpoint"), let line = whole("line"),
        let column = whole("column"), breakpoints[number] != nil
      else { return }

      onNotice(.breakpointResolved(breakpoint: number, line: line, column: column))

    default:
      break
    }
  }

  private func receive(_ notice: DebugNotice) {
    guard !stopped else { return }

    switch notice {
    case .recovered(let reason, let failures):
      if recoveryExpected {
        if recoveryWaiter != nil {
          finishRecovery(failures == 0)
        } else {
          recoveryOutcome = failures == 0
        }

        return
      }

      guard reason == "fallback" else { return }

      latched = true
      debugging = false
      breakpoints = [:]
      paused = nil

      cancelTimer()

      if failures == 0 {
        onNotice(.recovered(reason: "fallback"))
      } else {
        onEnd(.cleanupFailed)
      }

    case .lost:
      paused = nil

      cancelTimer()

      onNotice(.lost)

    case .reapplied(let failures):
      onNotice(.reapplied(failures: failures))

    case .foreignPauses(let count):
      onNotice(.foreignPauses(count: count))
    }
  }

  private func finishRecovery(_ confirmed: Bool) {
    guard let waiter = recoveryWaiter else { return }

    recoveryWaiter = nil
    waiter.resume(returning: confirmed)
  }

  // MARK: The deadline

  /// Starts the 30-second timer of an episode. The first pause of an episode starts it, a step does
  /// not restart it, and a pause after the controller's own resume starts a new one.
  ///
  /// The sleep's end is read here, at the pause. The timer's task starts on a later turn of the
  /// main actor, and a sleep that read the clock there would count from that turn instead.
  private func startTimer(for episode: Int) {
    cancelTimer()

    timedEpisode = episode

    let wake = clock.sleeper(after: deadline)

    timer = Task { @MainActor [weak self] in
      try? await wake()

      guard !Task.isCancelled, let self, timedEpisode == episode, !stopped else { return }

      timedEpisode = nil

      onNotice(.deadline(episode: episode))

      Task { @MainActor [weak self] in await self?.recover(reason: "deadline") }
    }
  }

  private func cancelTimer() {
    timer?.cancel()
    timer = nil
    timedEpisode = nil
    stepPending = false
  }

  // MARK: Plumbing

  private func requireDebugging() throws {
    guard isActive else { throw DebugError.ended }

    if latched { throw DebugError.recovered }

    guard debugging else { throw DebugError.notDebugging }
  }

  @discardableResult
  private func send(
    _ method: String, _ operation: [String: Any], activation: PageActivation
  ) async throws -> InspectorReply {
    guard let connection = session.live else { throw InspectorError.notReady }

    return try await connection.debugOperation(
      method: method, operation: operation, activation: activation)
  }

  private func run(_ command: String, _ method: String, _ operation: [String: Any]) async {
    do {
      try await send(method, operation, activation: .none)
    } catch {
      onNotice(.commandFailed(command: command, reason: Self.reason(of: error)))
    }
  }

  private func enqueue(_ work: @escaping @MainActor () async -> Void) {
    let prior = chain

    chain = Task { @MainActor [weak self] in
      await prior?.value

      guard self?.stopped == false else { return }

      await work()
    }
  }

  /// Runs `work` after what is queued, and returns its result.
  private func ordered<T: Sendable>(_ work: @escaping @MainActor () async throws -> T)
    async throws -> T
  {
    let prior = chain

    let task = Task { @MainActor () throws -> T in
      await prior?.value

      guard !self.stopped else { throw DebugError.ended }

      return try await work()
    }

    chain = Task { @MainActor in _ = try? await task.value }

    return try await task.value
  }

  private static func object(_ reply: InspectorReply?) -> [String: Any]? {
    guard let reply, let data = reply.resultJSON.data(using: .utf8) else { return nil }

    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private static func locations(in reply: InspectorReply?) -> [(line: Int, column: Int)]? {
    guard let list = object(reply)?["locations"] as? [[String: Any]] else { return nil }

    return list.compactMap { item in
      guard let line = (item["lineNumber"] as? NSNumber)?.intValue else { return nil }

      return (line, (item["columnNumber"] as? NSNumber)?.intValue ?? 0)
    }
  }

  static func reason(of error: Error) -> String {
    if case InspectorError.controlRefused(let why) = error { return why }

    if case InspectorError.protocolError = error { return "refused" }

    if case InspectorError.timedOut = error { return "timed-out" }

    return "failed"
  }

  static func debugError(_ error: Error) -> DebugError {
    if let known = error as? DebugError { return known }

    if case InspectorError.controlRefused(let why) = error {
      switch why {
      case "not-debugging": return .notDebugging
      case "recovered": return .recovered
      case "not-paused": return .notPaused
      case "stale-frame": return .staleFrame
      case "no-frame": return .noFrame
      case "busy": return .busy
      case "not-ready": return .notReady
      case "not-running": return .notRunning
      case "too-many-breakpoints": return .tooManyBreakpoints(limit: DebugLimits.breakpoints)
      default: return .invalid(why)
      }
    }

    if case InspectorError.protocolError(let message) = error {
      for (needle, mapped) in [
        ("bad-selector", DebugError.badSelector), ("no-node", .noNode),
        ("no-document", .noDocument), ("bridge-ended", .ended), ("target", .ended),
        ("busy", .busy),
      ] where message.contains(needle) { return mapped }

      return .refused("the inspector refused the call")
    }

    switch error {
    case InspectorError.timedOut: return .timedOut
    case InspectorError.tooManyPending: return .busy

    case InspectorError.methodRefused, InspectorError.targetRefused, InspectorError.commandTooLarge:
      return .refused("the inspector refused the call")

    default: return .ended
    }
  }
}

extension Clock where Duration == Swift.Duration {
  /// A sleep until `duration` past now. The end instant is read at this call, not when the sleep
  /// starts.
  fileprivate func sleeper(after duration: Duration) -> @Sendable () async throws -> Void {
    let end = now.advanced(by: duration)

    return { try await self.sleep(until: end, tolerance: nil) }
  }
}
