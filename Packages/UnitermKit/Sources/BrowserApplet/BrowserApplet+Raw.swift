import AppletKit
import BrowserInspector
import Foundation

/// The commands that carry the admitted raw inspector protocol of a controller's tab.
///
/// A raw command goes through the table of `InspectorRawAdmission`, which refuses every method whose
/// effect uniterm cannot confine to the tab or take back. `send-raw` answers at once with a result
/// handle, since it may change the page. The reply is read with `read-result` under browser
/// inspector raw, and a record in the raw ring says when it is ready. Raw events arrive in a ring of
/// their own, read by `next-raw-events`, so raw traffic never takes room from the typed events.
extension BrowserApplet {
  func watchRaw(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var watch = true

    if case .bool(let flag)? = command.arguments["enabled"] { watch = flag }

    guard watch else {
      owned.cutRaw(reason: "requested")

      return .immediate(.object(["watching": .bool(false)]))
    }

    if !owned.watchesRaw { try requireInspectorRoom(for: owned, caller: command.caller) }

    let gate = privateGate
    let caller = command.caller

    try Self.refusing { try owned.enableRaw(owner: caller, gate: gate) }

    return .immediate(.object(["watching": .bool(true)]))
  }

  func rawSubscribe(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .array(let list)? = command.arguments["events"] else {
      throw AppletCommandError(.badArgument, "the events are missing")
    }

    var names: [String] = []

    for item in list {
      guard case .string(let name) = item, InspectorRawAdmission.admits(event: name) else {
        throw AppletCommandError(
          .refused,
          "event-refused: raw subscriptions never name a target or worker wrapper, an inspector or "
            + "tracking event, or an interception event")
      }

      names.append(name)
    }

    guard names.count <= rawHub.limits.subscriptions else {
      throw AppletCommandError(
        .busy, "too-many-subscriptions: at most \(rawHub.limits.subscriptions) at once")
    }

    let control = try rawControl(owned)

    owned.subscribeRaw(control, to: names)

    return .immediate(.object(["subscribing": .number(Double(names.count))]))
  }

  func sendRaw(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let method)? = command.arguments["method"], let caller = command.caller
    else { throw AppletCommandError(.badArgument, "the method is missing") }

    var params: JSONValue = .object([:])
    var worker: String?

    if let given = command.arguments["params"] { params = given }
    if case .string(let id)? = command.arguments["worker"] { worker = id }

    guard case .object(let fields) = params else {
      throw AppletCommandError(.badArgument, "the params are an object")
    }

    guard let data = try? JSONEncoder().encode(params),
      let paramsJSON = String(data: data, encoding: .utf8)
    else { throw AppletCommandError(.badArgument, "the params do not encode") }

    let holdsInput = command.permissions.contains(.browserInput)
    let script = command.permissions.contains(.browserScript)

    do {
      try InspectorRawAdmission.check(
        method: method, params: Self.object(of: fields), worker: worker != nil, gesture: holdsInput,
        script: script)
    } catch {
      throw Self.rawRefusal(of: error)
    }

    let control = try rawControl(owned)

    if let drifted = control.drift(of: method) { throw Self.rawRefusal(of: drifted) }

    let handle = try results.reserve(
      owner: caller, tab: owned.id, kind: command.callerKind, holding: Self.rawReservation)

    resultPowers[handle] = .browserInspectorRaw

    if InspectorRawAdmission.changesPage(method) { owned.noteScripted() }

    let tab = owned.id

    let asksForGesture = fields["emulateUserGesture"] == .bool(true)
    let call = ActivationCall(in: owned.activations)
    let activation =
      asksForGesture && holdsInput ? owned.activation(of: call, for: command.budget) : .none

    Task { @MainActor [weak self] in
      do {
        let bytes = try await control.send(
          method: method, paramsJSON: paramsJSON, worker: worker, activation: activation,
          script: script,
          reserve: { [weak self] size in
            self?.results.growReservation(of: handle, to: 2 * size) ?? false
          })

        call.answered()
        self?.finishRawResult(handle, on: tab, bytes: bytes)
      } catch {
        call.failed(error)
        self?.failRawResult(handle, on: tab, error: error)
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  func nextRawEvents(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var cursor: UInt64?
    var generation: Int?
    var timeout = 0

    if case .number(let number)? = command.arguments["cursor"] { cursor = UInt64(number) }
    if case .number(let number)? = command.arguments["generation"] { generation = Int(number) }
    if case .number(let number)? = command.arguments["timeout-ms"] { timeout = Int(number) }

    return try rawHub.read(tab: owned.id, cursor: cursor, generation: generation, timeout: timeout)
  }

  // MARK: Plumbing

  /// What a call holds back from its run's budget until its result's size is known. A result that
  /// goes through the transfer raises it to twice its size.
  static let rawReservation = 64 * 1024

  private func rawControl(_ tab: BrowserTab) throws(AppletCommandError) -> RawControl {
    guard let control = tab.runningRaw else {
      let change = rawHub.lastChangeOfControl(tab.id).map { " with the change of control \($0)" }
      let why =
        rawHub.lastEnded(tab.id).map {
          " (the last session ended: \($0)\(change ?? ""))"
        } ?? ""

      throw AppletCommandError(
        .notFound,
        "not-watching: start the raw feature with watch-raw, and wait for its ready record\(why)")
    }

    return control
  }

  private static func object(of fields: [String: JSONValue]) -> [String: Any] {
    guard let data = try? JSONEncoder().encode(JSONValue.object(fields)),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [:] }

    return object
  }

  static func rawRefusal(of error: any Error) -> AppletCommandError {
    guard let failure = error as? RawFailure else {
      return AppletCommandError(.failed, "the raw call failed: \(error)")
    }

    switch failure {
    case .needsBrowserInput, .needsBrowserScript:
      return AppletCommandError(.permissionMissing, "\(failure.name): \(failure)")
    case .badParameters: return AppletCommandError(.badArgument, "\(failure.name): \(failure)")
    default: return AppletCommandError(.refused, "\(failure.name): \(failure)")
    }
  }

  private func finishRawResult(_ handle: String, on tab: AppletTabID, bytes: Data) {
    guard !closed, results.holds(handle) else { return }

    results.shrinkReservation(of: handle, to: bytes.count)

    let size = results.complete(handle, with: bytes)

    tabByID[tab]?.recordRawResult(
      handle, size: size, reason: size == nil ? "run-budget" : nil)
  }

  private func failRawResult(_ handle: String, on tab: AppletTabID, error: Error) {
    guard !closed, results.holds(handle) else { return }

    let raw = error as? RawError
    let name = raw?.name ?? "failed"
    var fields: [String: JSONValue] = [
      "kind": .string(name),
      "message": .string(raw?.description ?? "the raw call failed"),
    ]

    if case .tooLarge(let size)? = raw { fields["size"] = .number(Double(size)) }

    results.fail(handle, with: .object(fields))

    tabByID[tab]?.recordRawResult(handle, size: nil, reason: name)
  }
}
