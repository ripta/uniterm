import AppletKit
import BrowserInspector
import Foundation

/// The commands that watch a controller tab's network and read a response body.
///
/// A body never rides in an event. A controller reads a body by the reference an event gave it, and
/// gets a result handle at once. The body itself is bounded before it is asked for, on the host and
/// again in the frontend, and a request WebKit no longer holds is never made again. The bytes land in
/// the result store under the run's budget, and the existing read and discard commands read them.
extension BrowserApplet {
  func watchNetwork(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var watch = true

    if case .bool(let flag)? = command.arguments["enabled"] { watch = flag }

    if watch, !owned.directSettings.watchesNetwork {
      try requireInspectorRoom(for: owned, caller: command.caller)
    }

    let gate = privateGate
    let caller = command.caller

    try Self.refusing { try owned.watchNetwork(watch, owner: caller, gate: gate) }

    return .immediate(.object(["watching": .bool(watch)]))
  }

  func getResponseBody(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the \(command.name) command needs a grant")
    }

    guard case .string(let reference)? = command.arguments["request"] else {
      throw AppletCommandError(.badArgument, "the request is missing")
    }

    let target: BrowserTab.NetworkTarget

    switch owned.networkTarget(for: reference, caller: caller) {
    case .success(let found): target = found
    case .failure(let failure): throw Self.refusal(of: failure)
    }

    if let refusal = target.state.refusal { throw Self.refusal(of: refusal) }

    guard owned.bodyTransfer == nil else { throw Self.refusal(of: .busy) }

    let size = target.state.size ?? 0

    let handle = try results.reserve(
      owner: caller, tab: owned.id, kind: command.callerKind, holding: 2 * size)

    resultPowers[handle] = .browserNetworkRead

    let tab = owned.id

    owned.startBodyTransfer(target) { [weak self] outcome in
      self?.finishBody(handle, on: tab, request: reference, outcome: outcome)
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  private func finishBody(
    _ handle: String, on tab: AppletTabID, request: String,
    outcome: Result<NetworkBody, NetworkBodyError>
  ) {
    guard !closed, results.holds(handle) else { return }

    switch outcome {
    case .success(let body):
      results.shrinkReservation(of: handle, to: body.data.count)

      let size = results.complete(handle, with: body.data)

      recordBody(handle, on: tab, request: request, size: size, text: body.isText)

    case .failure(let failure):
      results.fail(handle, with: Self.bodyFailure(failure))
      recordBody(handle, on: tab, request: request, size: nil, text: false, reason: failure.name)
    }
  }

  private func recordBody(
    _ handle: String, on tab: AppletTabID, request: String, size: Int?, text: Bool,
    reason: String? = nil
  ) {
    var fields: [String: JSONValue] = [
      "handle": .string(handle), "request": .string(request),
      "size": .number(Double(size ?? 0)), "text": .bool(text), "error": .bool(size == nil),
    ]

    if let reason {
      fields["reason"] = .string(reason)
    } else if size == nil {
      fields["reason"] = .string("too-large")
    }

    eventHub.record(.bodyFinished, fields, on: tab)
  }

  /// The error a handle holds for a body that did not arrive. The names are fixed.
  nonisolated static func bodyFailure(_ failure: NetworkBodyError) -> JSONValue {
    .object(["kind": .string(failure.name), "message": .string(message(of: failure))])
  }

  private nonisolated static func message(of failure: NetworkBodyError) -> String {
    switch failure {
    case .tooLarge(let size, let limit):
      return "the body is \(size) bytes, and the most that is read is \(limit)"
    case .sizeUnknown: return "the size of the body is not known, so it is not read"
    case .notFinished: return "the response has not finished"
    case .failedLoad: return "the load failed, so it has no body"
    case .expired: return "WebKit no longer holds this body, or the page it belongs to is gone"
    case .busy: return "another body is being read on this tab"
    case .unsupported: return "a body of this request cannot be read"
    case .notWatching: return "the network is not watched on this tab"
    case .bridgeEnded: return "the inspector ended before the body arrived"
    case .timedOut: return "the body did not arrive in time"
    case .invalid(let why): return "the inspector's answer was not usable: \(why)"
    }
  }

  /// The command error for a body that is refused before it is asked for.
  static func refusal(of failure: NetworkBodyError) -> AppletCommandError {
    let text = message(of: failure)

    switch failure {
    case .busy: return AppletCommandError(.busy, "\(failure.name): \(text)")
    case .expired: return AppletCommandError(.notFound, "\(failure.name): \(text)")
    case .notWatching: return AppletCommandError(.refused, "\(failure.name): \(text)")
    default: return AppletCommandError(.refused, "\(failure.name): \(text)")
    }
  }
}
