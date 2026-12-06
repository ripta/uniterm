import Foundation
import WebKit

/// The bounds on what a controller may hold and send. Every number is a policy value with no
/// setting.
public enum NetworkControlLimits {
  public static let rules = InspectorLimits.maxInterceptRules
  public static let patternBytes = InspectorLimits.maxInterceptPatternBytes
  public static let held = InspectorLimits.maxHeldIntercepts
  public static let mockBodyBytes = InspectorLimits.maxMockBodyBytes
  public static let postDataBytes = InspectorLimits.maxPostDataBytes
  public static let editedHeaders = InspectorLimits.maxEditedHeaders
}

public enum InterceptStage: String, Equatable, Sendable {
  case request
  case response
}

/// A rule that picks the requests a controller wants to answer. The plain form matches the whole
/// address of a request. With `regex` set the pattern is a regular expression, and it matches
/// anywhere in the address unless the pattern anchors itself.
public struct InterceptRule: Equatable, Sendable {
  public var url: String
  public var stage: InterceptStage
  public var regex: Bool
  public var caseSensitive: Bool

  public init(
    url: String, stage: InterceptStage, regex: Bool = false, caseSensitive: Bool = true
  ) {
    self.url = url
    self.stage = stage
    self.regex = regex
    self.caseSensitive = caseSensitive
  }
}

/// One request the frontend holds for the controller to answer. It carries what the request or the
/// response says about itself, and never a header or a body.
public struct NetworkIntercept: Equatable, Sendable {
  public var number: Int
  public var stage: InterceptStage
  public var rule: Int
  public var url: String
  public var method: String?
  public var postBytes: Int?
  public var status: Int?
  public var statusText: String?
  public var mime: String?
}

/// What a controller may change on a request before it goes out. A header edit applies on top of the
/// request's own headers.
public struct InterceptEdit: Equatable, Sendable {
  public var url: String?
  public var method: String?
  public var postData: String?
  public var setHeaders: [String: String]
  public var removeHeaders: [String]

  public init(
    url: String? = nil, method: String? = nil, postData: String? = nil,
    setHeaders: [String: String] = [:], removeHeaders: [String] = []
  ) {
    self.url = url
    self.method = method
    self.postData = postData
    self.setHeaders = setHeaders
    self.removeHeaders = removeHeaders
  }
}

/// A reply the controller writes in place of the server's.
public struct InterceptMock: Equatable, Sendable {
  public var status: Int
  public var statusText: String
  public var mime: String
  public var headers: [String: String]
  public var body: Data

  public init(
    status: Int, statusText: String = "", mime: String = "text/plain",
    headers: [String: String] = [:], body: Data = Data()
  ) {
    self.status = status
    self.statusText = statusText
    self.mime = mime
    self.headers = headers
    self.body = body
  }
}

/// The error a failed request reports to its page.
public enum InterceptFailure: String, CaseIterable, Equatable, Sendable {
  case general
  case accessControl = "access-control"
  case cancellation
  case timeout

  var wire: String {
    switch self {
    case .general: return "General"
    case .accessControl: return "AccessControl"
    case .cancellation: return "Cancellation"
    case .timeout: return "Timeout"
    }
  }
}

public enum InterceptAnswer: Equatable, Sendable {
  case proceed
  case modify(InterceptEdit)
  case mock(InterceptMock)
  case fail(InterceptFailure)
}

public enum NetworkControlError: Error, Equatable, Sendable, CustomStringConvertible {
  case notControlling
  case tooManyRules(limit: Int)
  case unknownRule
  case unknownIntercept
  case expired
  case answered
  case wrongStage(String)
  case invalid(String)

  public var name: String {
    switch self {
    case .notControlling: return "not-controlling"
    case .tooManyRules: return "too-many-rules"
    case .unknownRule: return "unknown-rule"
    case .unknownIntercept: return "unknown-intercept"
    case .expired: return "expired"
    case .answered: return "answered"
    case .wrongStage: return "wrong-stage"
    case .invalid: return "invalid"
    }
  }

  public var description: String {
    switch self {
    case .tooManyRules(let limit): return "too-many-rules (at most \(limit))"
    case .wrongStage(let why), .invalid(let why): return "\(name) (\(why))"
    default: return name
    }
  }
}

/// What a control watch reports that is not an interception.
public enum NetworkControlNotice: Equatable, Sendable {
  /// The host's deadline passed. The request continued unmodified, and a late answer fails.
  case expired(number: Int)

  /// Interceptions the frontend continued by itself or lost with a page target.
  case lost(reason: String, count: Int)

  /// WebKit holds the rule now. A request that goes out before this report may pass unheld, since a
  /// rule applies only once WebKit has it.
  case ruleReady(rule: Int)

  /// WebKit or the frontend refused a rule, so the rule is gone.
  case ruleFailed(rule: Int, reason: String)

  /// An answer the host accepted did not reach the request, because WebKit no longer held it.
  case answerFailed(number: Int, reason: String)

  case cacheFailed(reason: String)

  /// WebKit holds the cache setting now. `nil` is the frontend's own setting handed back.
  case cacheReady(disabled: Bool?)

  /// The rules and the cache setting went onto a replacement page target.
  case reapplied(failures: Int)
}

/// A controller's hold on the network of one web view: interception rules, the requests they hold,
/// and the cache setting. It attaches to the view's shared inspector session.
///
/// A request a rule picks waits in the frontend for an answer. The host owns the clock. A request
/// that nobody answers within `deadline` continues unmodified, and a later answer is refused as
/// expired. `stop` removes every rule, continues every held request unchanged, and returns the cache
/// setting to the frontend's own, and no request is replayed. Nothing here writes the frontend's
/// settings or its stored overrides.
@MainActor
public final class NetworkControl {
  private enum State {
    case held
    case answered
    case expired
    case lost
  }

  private struct Entry {
    var id: String
    var stage: InterceptStage
    var state: State
    var timer: Task<Void, Never>?
  }

  /// The frontend's number for an answered or expired interception stays for a late call only this
  /// long. The oldest is forgotten first, and its late answer is refused as unknown.
  var finishedKept = 256

  /// How many interceptions the control remembers, held or finished.
  var rememberedCount: Int { entries.count }

  private let session: InspectorTabSession
  private let clock: any Clock<Duration>
  private let deadline: Duration
  private let onIntercept: @MainActor (NetworkIntercept) -> Void
  private let onNotice: @MainActor (NetworkControlNotice) -> Void
  private var token = 0
  private var stopped = false
  private var stopping = false
  private var rules: [Int: InterceptRule] = [:]
  private var ruleSerial = 0
  private var entries: [Int: Entry] = [:]
  private var heldByID: [String: Int] = [:]
  private var serial = 0
  private var chain: Task<Void, Never>?

  public static func start(
    on view: WKWebView, gate: PrivateCapabilityGate,
    timeouts: InspectorConnection.Timeouts = InspectorConnection.Timeouts(),
    session: InspectorTabSession? = nil, clock: any Clock<Duration> = ContinuousClock(),
    deadline: Duration = .seconds(30),
    onIntercept: @escaping @MainActor (NetworkIntercept) -> Void,
    onNotice: @escaping @MainActor (NetworkControlNotice) -> Void,
    onEnd: @escaping @MainActor (InspectorWatchEnd) -> Void
  ) async throws -> NetworkControl {
    try gate.run(.networkControl) {}

    let session = session ?? InspectorTabSession(view: view, timeouts: timeouts)
    let control = NetworkControl(
      session: session, clock: clock, deadline: deadline, onIntercept: onIntercept,
      onNotice: onNotice)

    control.token = try await session.attach(
      .networkControl,
      listener: InspectorTabSession.Listener(
        onEvent: { [weak control] event in control?.receive(event) },
        onLoss: { [weak control] reason, count in
          control?.onNotice(.lost(reason: reason, count: count))
        },
        onEnd: { [weak control] end in
          control?.markEnded()
          onEnd(end)
        },
        onControl: { [weak control] notice in control?.receive(notice) }))

    return control
  }

  private init(
    session: InspectorTabSession, clock: any Clock<Duration>, deadline: Duration,
    onIntercept: @escaping @MainActor (NetworkIntercept) -> Void,
    onNotice: @escaping @MainActor (NetworkControlNotice) -> Void
  ) {
    self.session = session
    self.clock = clock
    self.deadline = deadline
    self.onIntercept = onIntercept
    self.onNotice = onNotice
  }

  public var isActive: Bool { !stopped && session.isActive(.networkControl) }

  public var ruleCount: Int { rules.count }

  /// The held interceptions that wait for an answer.
  public var heldCount: Int { entries.values.filter { $0.state == .held }.count }

  var ingressStats: InspectorIngressStats { session.ingressStats }

  // MARK: Rules

  /// Adds a rule and answers its number at once. The frontend's own refusal, such as a pattern it
  /// cannot compile or a rule the user already holds, arrives later as `ruleFailed`, and the rule is
  /// gone.
  public func addRule(_ rule: InterceptRule) throws -> Int {
    guard isActive else { throw NetworkControlError.notControlling }

    guard !rule.url.isEmpty, rule.url.utf8.count <= InspectorLimits.maxInterceptPatternBytes else {
      throw NetworkControlError.invalid(
        "a pattern is 1 to \(InspectorLimits.maxInterceptPatternBytes) bytes")
    }

    guard rules.count < InspectorLimits.maxInterceptRules else {
      throw NetworkControlError.tooManyRules(limit: InspectorLimits.maxInterceptRules)
    }

    ruleSerial += 1

    let number = ruleSerial

    rules[number] = rule

    let operation: [String: Any] = [
      "op": "ctl-rule",
      "rule": [
        "id": number, "url": rule.url, "stage": rule.stage.rawValue, "regex": rule.regex,
        "caseSensitive": rule.caseSensitive,
      ],
    ]

    enqueue { [weak self] in
      do {
        try await self?.send(ControlProtocol.addInterception, operation)

        if self?.rules[number] != nil { self?.onNotice(.ruleReady(rule: number)) }
      } catch {
        self?.rules[number] = nil
        self?.onNotice(.ruleFailed(rule: number, reason: Self.reason(of: error)))
      }
    }

    return number
  }

  public func removeRule(_ number: Int) throws {
    guard isActive else { throw NetworkControlError.notControlling }
    guard rules.removeValue(forKey: number) != nil else { throw NetworkControlError.unknownRule }

    enqueue { [weak self] in
      do {
        try await self?.send(
          ControlProtocol.removeInterception, ["op": "ctl-rule-remove", "rule": number])
      } catch {
        self?.onNotice(.ruleFailed(rule: number, reason: Self.reason(of: error)))
      }
    }
  }

  // MARK: Answers

  /// Answers one held interception, and returns at once. WebKit's outcome arrives as an
  /// `answerFailed` notice when the request is already gone.
  public func answer(_ number: Int, with answer: InterceptAnswer) throws {
    guard isActive else { throw NetworkControlError.notControlling }
    guard let entry = entries[number] else { throw NetworkControlError.unknownIntercept }

    switch entry.state {
    case .held: break
    case .answered: throw NetworkControlError.answered
    case .expired, .lost: throw NetworkControlError.expired
    }

    let (method, operation) = try Self.build(answer, for: entry)

    entry.timer?.cancel()
    entries[number]?.state = .answered
    entries[number]?.timer = nil
    heldByID[entry.id] = nil

    prune()

    let held = entry.id

    enqueue { [weak self] in
      do {
        try await self?.send(method, operation)
      } catch {
        // A refusal by the frontend leaves the request held there, and the host has already
        // given the answer up. The request continues, so it never waits for a timer nobody owns.
        if case InspectorError.controlRefused(let why) = error, why != "expired" {
          try? await self?.send(
            ControlProtocol.interceptContinue,
            ["op": "ctl-answer", "id": held, "action": "continue"])
        }

        self?.onNotice(.answerFailed(number: number, reason: Self.reason(of: error)))
      }
    }
  }

  /// The frontend's name for a held request, so a test can send the frontend an operation the host
  /// would have refused.
  func heldRequestID(of number: Int) -> String? { entries[number]?.id }

  /// Turns the cache off or on for the page, or hands it back to the frontend with nil.
  public func setCacheDisabled(_ disabled: Bool?) throws {
    guard isActive else { throw NetworkControlError.notControlling }

    let operation: [String: Any] = [
      "op": "ctl-cache", "disabled": disabled.map { $0 as Any } ?? NSNull(),
    ]

    enqueue { [weak self] in
      do {
        try await self?.send(ControlProtocol.setCachingDisabled, operation)

        self?.onNotice(.cacheReady(disabled: disabled))
      } catch {
        self?.onNotice(.cacheFailed(reason: Self.reason(of: error)))
      }
    }
  }

  /// Ends control. Every rule is removed, every held request continues unmodified, and the cache
  /// returns to the frontend's own setting. Whatever the host had queued is dropped first.
  public func stop() async {
    guard !stopping else { return }

    stopping = true

    markEnded()

    if let connection = session.live { _ = await connection.resetControl(scope: .network) }

    await session.detach(.networkControl, token: token)
  }

  /// Forgets every rule and every held request, and cancels their timers. Nothing is sent. The
  /// frontend's own reset puts WebKit back.
  fileprivate func markEnded() {
    stopped = true

    for (number, entry) in entries {
      entry.timer?.cancel()
      entries[number]?.timer = nil

      if entry.state == .held { entries[number]?.state = .lost }
    }

    heldByID = [:]
    rules = [:]
  }

  // MARK: Receiving

  private func receive(_ event: InspectorEvent) {
    guard !stopped, let intercept = Intercepts.decode(event, number: serial + 1) else { return }

    // WebKit holds a removed rule's requests until the removal lands there, and the host gave the
    // rule up when it was removed. No program may answer for a rule it no longer holds, so the
    // request goes on as if the rule were already gone.
    guard rules[intercept.value.rule] != nil else {
      let operation: [String: Any] = ["op": "ctl-answer", "id": intercept.id, "action": "continue"]

      enqueue { [weak self] in
        try? await self?.send(ControlProtocol.interceptContinue, operation)
      }

      return
    }

    serial += 1

    let number = serial

    if let previous = heldByID[intercept.id] {
      entries[previous]?.timer?.cancel()
      entries[previous]?.state = .lost
    }

    var held = intercept.value

    held.number = number

    let timer = Task { @MainActor [weak self, clock, deadline] in
      try? await clock.sleep(for: deadline)

      guard !Task.isCancelled else { return }

      self?.expire(number)
    }

    entries[number] = Entry(id: intercept.id, stage: held.stage, state: .held, timer: timer)
    heldByID[intercept.id] = number

    prune()

    onIntercept(held)
  }

  private func receive(_ notice: ControlNotice) {
    guard !stopped else { return }

    switch notice {
    case .expired(let id):
      guard let number = heldByID[id], entries[number]?.state == .held else { return }

      entries[number]?.timer?.cancel()
      entries[number]?.state = .expired
      heldByID[id] = nil

      prune()

      onNotice(.expired(number: number))

    case .lost(let count):
      for (number, entry) in entries where entry.state == .held {
        entry.timer?.cancel()
        entries[number]?.state = .lost
        entries[number]?.timer = nil
      }

      heldByID = [:]

      prune()

      onNotice(.lost(reason: "target", count: count))

    case .applied(let failures):
      onNotice(.reapplied(failures: failures))
    }
  }

  /// The host's deadline. The request continues unmodified, and the answer that comes later is
  /// refused.
  private func expire(_ number: Int) {
    guard !stopped, let entry = entries[number], entry.state == .held else { return }

    entries[number]?.state = .expired
    entries[number]?.timer = nil

    if heldByID[entry.id] == number { heldByID[entry.id] = nil }

    let operation: [String: Any] = ["op": "ctl-answer", "id": entry.id, "action": "continue"]

    enqueue { [weak self] in
      do {
        try await self?.send(ControlProtocol.interceptContinue, operation)
      } catch {
        // The frontend's own fallback or a lost target already released it.
      }
    }

    prune()

    onNotice(.expired(number: number))
  }

  // MARK: Plumbing

  private func send(_ method: String, _ operation: [String: Any]) async throws {
    guard let connection = session.live else { throw InspectorError.notReady }

    try await connection.controlOperation(method: method, operation: operation)
  }

  private func enqueue(_ work: @escaping @MainActor () async -> Void) {
    let prior = chain

    chain = Task { @MainActor [weak self] in
      await prior?.value

      guard self?.stopped == false else { return }

      await work()
    }
  }

  private func prune() {
    let finished = entries.filter { $0.value.state != .held }.keys.sorted()

    guard finished.count > finishedKept else { return }

    for number in finished.prefix(finished.count - finishedKept) { entries[number] = nil }
  }

  private static func reason(of error: Error) -> String {
    if case InspectorError.controlRefused(let why) = error { return why }

    if case InspectorError.protocolError = error { return "refused" }

    if case InspectorError.timedOut = error { return "timed-out" }

    return "failed"
  }

  // MARK: Building answers

  private static func build(_ answer: InterceptAnswer, for entry: Entry) throws
    -> (String, [String: Any])
  {
    var operation: [String: Any] = ["op": "ctl-answer", "id": entry.id]

    switch answer {
    case .proceed:
      operation["action"] = "continue"

      return (ControlProtocol.interceptContinue, operation)

    case .modify(let edit):
      guard entry.stage == .request else {
        throw NetworkControlError.wrongStage("a response cannot be changed, only replaced")
      }

      try validate(edit)

      operation["action"] = "modify"

      if let url = edit.url { operation["url"] = url }
      if let method = edit.method { operation["method"] = method }
      if let postData = edit.postData { operation["postData"] = postData }
      if !edit.setHeaders.isEmpty { operation["setHeaders"] = edit.setHeaders }
      if !edit.removeHeaders.isEmpty { operation["removeHeaders"] = edit.removeHeaders }

      return (ControlProtocol.interceptWithRequest, operation)

    case .mock(let mock):
      try validate(mock)

      operation["action"] = "mock"
      operation["base64"] = true
      operation["content"] = mock.body.base64EncodedString()
      operation["status"] = mock.status
      operation["statusText"] = mock.statusText
      operation["mime"] = mock.mime
      operation["headers"] = mock.headers

      let method =
        entry.stage == .request
        ? ControlProtocol.interceptRequestWithResponse : ControlProtocol.interceptWithResponse

      return (method, operation)

    case .fail(let failure):
      guard entry.stage == .request else {
        throw NetworkControlError.wrongStage("a response cannot be failed, only replaced")
      }

      operation["action"] = "fail"
      operation["errorType"] = failure.wire

      return (ControlProtocol.interceptRequestWithError, operation)
    }
  }

  /// A header name is a token and a value is one line, so an edit cannot split a request or a
  /// response into two.
  static func validHeader(_ name: String, _ value: String?) -> Bool {
    guard !name.isEmpty, name.utf8.count <= NetworkLimits.headerNameBytes,
      name.utf8.allSatisfy({ Self.tokenBytes.contains($0) })
    else { return false }

    guard let value else { return true }

    return value.utf8.count <= NetworkLimits.headerValueBytes
      && value.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F || $0 == 0x09 }
  }

  private static let tokenBytes: Set<UInt8> = Set(
    "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)

  private static func validate(_ edit: InterceptEdit) throws {
    if edit == InterceptEdit() {
      throw NetworkControlError.invalid("the edit changes nothing")
    }

    if let url = edit.url, url.isEmpty || url.utf8.count > NetworkLimits.urlBytes {
      throw NetworkControlError.invalid("the address is 1 to \(NetworkLimits.urlBytes) bytes")
    }

    if let method = edit.method,
      method.isEmpty || method.utf8.count > NetworkLimits.methodBytes
        || !method.utf8.allSatisfy({ tokenBytes.contains($0) })
    {
      throw NetworkControlError.invalid("the method is a token of at most 16 bytes")
    }

    if let postData = edit.postData, postData.utf8.count > InspectorLimits.maxPostDataBytes {
      throw NetworkControlError.invalid(
        "the post data is at most \(InspectorLimits.maxPostDataBytes) bytes")
    }

    guard edit.setHeaders.count + edit.removeHeaders.count <= InspectorLimits.maxEditedHeaders
    else {
      throw NetworkControlError.invalid(
        "at most \(InspectorLimits.maxEditedHeaders) header edits")
    }

    for (name, value) in edit.setHeaders where !validHeader(name, value) {
      throw NetworkControlError.invalid("the header \(name.prefix(32)) is not valid")
    }

    for name in edit.removeHeaders where !validHeader(name, nil) {
      throw NetworkControlError.invalid("the header \(name.prefix(32)) is not valid")
    }
  }

  private static func validate(_ mock: InterceptMock) throws {
    guard (100...599).contains(mock.status) else {
      throw NetworkControlError.invalid("the status is 100 to 599")
    }

    guard mock.body.count <= InspectorLimits.maxMockBodyBytes else {
      throw NetworkControlError.invalid(
        "the body is at most \(InspectorLimits.maxMockBodyBytes) bytes")
    }

    guard mock.statusText.utf8.count <= NetworkLimits.statusTextBytes,
      mock.statusText.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }),
      mock.mime.utf8.count <= NetworkLimits.mimeBytes,
      mock.mime.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F })
    else { throw NetworkControlError.invalid("the status text or type is not one line") }

    guard mock.headers.count <= InspectorLimits.maxEditedHeaders else {
      throw NetworkControlError.invalid(
        "at most \(InspectorLimits.maxEditedHeaders) headers")
    }

    for (name, value) in mock.headers where !validHeader(name, value) {
      throw NetworkControlError.invalid("the header \(name.prefix(32)) is not valid")
    }
  }
}

enum Intercepts {
  struct Decoded {
    var value: NetworkIntercept
    var id: String
  }

  /// A report the frontend built, cut again where the host first decodes it.
  static func decode(_ event: InspectorEvent, number: Int) -> Decoded? {
    guard
      event.method == ControlProtocol.requestIntercepted
        || event.method == ControlProtocol.responseIntercepted,
      let json = event.paramsJSON, let data = json.data(using: .utf8),
      let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let id = params["id"] as? String, !id.isEmpty, id.utf8.count <= NetworkLimits.idBytes,
      let stageName = params["stage"] as? String, let stage = InterceptStage(rawValue: stageName),
      let rule = (params["rule"] as? NSNumber)?.intValue, rule > 0,
      let url = params["url"] as? String
    else { return nil }

    func text(_ key: String, _ limit: Int) -> String? {
      guard let value = params[key] as? String else { return nil }

      return ConsoleDecoder.cut(value, to: limit).text
    }

    func whole(_ key: String) -> Int? {
      guard let value = (params[key] as? NSNumber)?.intValue else { return nil }

      return min(max(value, 0), 1 << 53)
    }

    let intercept = NetworkIntercept(
      number: number, stage: stage, rule: rule,
      url: ConsoleDecoder.cut(url, to: NetworkLimits.urlBytes).text,
      method: text("method", NetworkLimits.methodBytes), postBytes: whole("postBytes"),
      status: whole("status"), statusText: text("statusText", NetworkLimits.statusTextBytes),
      mime: text("mime", NetworkLimits.mimeBytes))

    return Decoded(value: intercept, id: id)
  }
}
