import AppletKit
import BrowserInspector
import Foundation

/// The commands that hold, change, mock, and fail the requests of a controller's tab, and turn its
/// cache off.
///
/// A rule picks the requests it holds, and each held request becomes a `network-intercepted` event
/// that names it by a reference. An answer carries that reference. Every command answers at once.
/// What WebKit says afterward arrives as a `network-control` event, since a command that changed
/// something cannot wait and fail without saying whether it ran. A request nobody answers continues
/// unmodified at the deadline, and a late answer is refused as expired.
extension BrowserApplet {
  func addInterception(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let url)? = command.arguments["url"], !url.isEmpty else {
      throw AppletCommandError(.badArgument, "the address to hold is missing")
    }

    var stage = InterceptStage.request

    if case .string(let name)? = command.arguments["stage"] {
      guard let named = InterceptStage(rawValue: name) else {
        throw AppletCommandError(.badArgument, "the stage is request or response")
      }

      stage = named
    }

    var regex = false
    var caseSensitive = true

    if case .bool(let flag)? = command.arguments["regex"] { regex = flag }
    if case .bool(let flag)? = command.arguments["case-sensitive"] { caseSensitive = flag }

    if !owned.directSettings.controlsNetwork {
      try requireInspectorRoom(for: owned, caller: command.caller)
    }

    guard owned.controlRuleCount < NetworkControlLimits.rules else {
      throw AppletCommandError(
        .busy,
        "this tab already holds \(NetworkControlLimits.rules) rules. Remove one first")
    }

    let rule = InterceptRule(url: url, stage: stage, regex: regex, caseSensitive: caseSensitive)
    let gate = privateGate
    let timing = services.interceptTiming
    let caller = command.caller
    let reference = try Self.refusing {
      try owned.addControlRule(rule, owner: caller, gate: gate, timing: timing)
    }

    return .immediate(.object(["rule": .string(reference)]))
  }

  func removeInterception(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let reference)? = command.arguments["rule"] else {
      throw AppletCommandError(.badArgument, "the rule is missing")
    }

    guard owned.removeControlRule(reference) else {
      throw endedRefusal(
        .rule, reference, on: owned.id, "that rule is not held on this tab", ended: "that rule")
    }

    return .immediate(.object(["removed": .bool(true)]))
  }

  func continueRequest(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    var edit = InterceptEdit()

    if case .string(let url)? = command.arguments["url"] { edit.url = url }
    if case .string(let method)? = command.arguments["method"] { edit.method = method }
    if case .string(let data)? = command.arguments["post-data"] { edit.postData = data }

    for (name, value) in try Self.pairs(command.arguments["set-headers"]) {
      edit.setHeaders[name] = value
    }

    if case .array(let names)? = command.arguments["remove-headers"] {
      for case .string(let name) in names { edit.removeHeaders.append(name) }
    }

    return try answer(command, edit == InterceptEdit() ? .proceed : .modify(edit))
  }

  func mockResponse(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard case .number(let status)? = command.arguments["status"] else {
      throw AppletCommandError(.badArgument, "the status is missing")
    }

    var body = Data()

    switch (command.arguments["body"], command.arguments["base64"]) {
    case (.some, .some):
      throw AppletCommandError(.badArgument, "give the body as text or as base64, not both")

    case (.string(let text)?, nil):
      body = Data(text.utf8)

    case (nil, .string(let encoded)?):
      guard let data = Data(base64Encoded: encoded) else {
        throw AppletCommandError(.badArgument, "the base64 body does not decode")
      }

      body = data

    default:
      break
    }

    var mock = InterceptMock(status: Int(status), body: body)

    if case .string(let text)? = command.arguments["status-text"] { mock.statusText = text }
    if case .string(let mime)? = command.arguments["mime"] { mock.mime = mime }

    for (name, value) in try Self.pairs(command.arguments["headers"]) { mock.headers[name] = value }

    return try answer(command, .mock(mock))
  }

  func failRequest(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    var failure = InterceptFailure.general

    if case .string(let name)? = command.arguments["error"] {
      guard let named = InterceptFailure(rawValue: name) else {
        throw AppletCommandError(.badArgument, "that error is not one of the four")
      }

      failure = named
    }

    return try answer(command, .fail(failure))
  }

  func setCacheDisabled(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var disabled: Bool?

    if case .bool(let flag)? = command.arguments["disabled"] { disabled = flag }

    if !owned.directSettings.controlsNetwork {
      try requireInspectorRoom(for: owned, caller: command.caller)
    }

    let gate = privateGate
    let timing = services.interceptTiming
    let caller = command.caller

    try Self.refusing {
      try owned.setControlCache(disabled, owner: caller, gate: gate, timing: timing)
    }

    return .immediate(.object(["disabled": disabled.map { .bool($0) } ?? .null]))
  }

  /// This WebKit's inspector protocol has no command that slows the network, so the command stays in
  /// the schema and refuses, even when a test lists the capability.
  func setNetworkThrottle(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    _ = try ownedTab(of: command)

    throw AppletCommandError(
      .unsupportedCapability,
      "the set-network-throttle command needs the "
        + "\(PrivateCapability.networkThrottle.capabilityName) capability, which this build does not "
        + "have. This WebKit's inspector protocol has no command that slows the network")
  }

  // MARK: Plumbing

  private func answer(_ command: ValidatedAppletCommand, _ answer: InterceptAnswer)
    throws(AppletCommandError) -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the \(command.name) command needs a grant")
    }

    guard case .string(let reference)? = command.arguments["intercept"] else {
      throw AppletCommandError(.badArgument, "the intercept is missing")
    }

    do {
      try owned.answerIntercept(reference, caller: caller, with: answer)
    } catch let error as NetworkControlError {
      throw Self.refusal(of: error)
    } catch {
      throw AppletCommandError(.failed, "the answer was not sent: \(error)")
    }

    return .immediate(.object(["answered": .bool(true)]))
  }

  /// The pairs of `[name, value]` a header argument carries.
  private static func pairs(_ value: JSONValue?) throws(AppletCommandError) -> [(String, String)] {
    guard case .array(let items)? = value else { return [] }

    var found: [(String, String)] = []

    for item in items {
      guard case .array(let pair) = item, pair.count == 2, case .string(let name) = pair[0],
        case .string(let text) = pair[1]
      else { throw AppletCommandError(.badArgument, "a header is a pair of a name and a value") }

      found.append((name, text))
    }

    return found
  }

  static func refusal(of error: NetworkControlError) -> AppletCommandError {
    let text = "\(error.description)"

    switch error {
    case .expired, .unknownIntercept, .unknownRule:
      return AppletCommandError(
        .notFound,
        "\(error.name): that request is not held now. Its time ran out, the page moved on, or "
          + "control ended")

    case .answered:
      return AppletCommandError(.notFound, "answered: that request was already answered")

    case .notControlling:
      return AppletCommandError(.notFound, "expired: network control is not running on this tab")

    case .tooManyRules: return AppletCommandError(.busy, text)
    case .wrongStage: return AppletCommandError(.refused, text)
    case .invalid: return AppletCommandError(.badArgument, text)
    }
  }
}
