import Foundation

/// Why a raw call or a raw read failed. The name is what a script sees.
public enum RawError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The call was refused before anything was sent. The name says why.
  case refused(String)

  /// Four raw calls are in flight already, or another transfer holds the one body slot.
  case busy

  /// A typed body or profile took the transfer slot while this result waited for it.
  case preempted

  /// The result is past the limit. The size is what the frontend measured after WebKit's relay.
  case tooLarge(size: Int)

  /// The reply failed the check, or the frontend could not use it. The session goes on.
  case invalidReply(String)

  /// WebKit answered with a protocol error.
  case protocolError(String)

  /// The bridge ended, or the page target changed, before the answer came.
  case ended

  case timedOut

  public var name: String {
    switch self {
    case .refused(let reason): return reason
    case .busy: return "busy"
    case .preempted: return "preempted"
    case .tooLarge: return "too-large"
    case .invalidReply: return "invalid-reply"
    case .protocolError: return "protocol-error"
    case .ended: return "bridge-ended"
    case .timedOut: return "timed-out"
    }
  }

  public var description: String {
    switch self {
    case .refused(let reason): return "the raw call is refused: \(reason)"
    case .busy: return "busy: four raw calls are in flight, or a transfer holds the result slot"
    case .preempted: return "preempted: a body or profile read took the result slot"
    case .tooLarge(let size):
      return
        "too-large: the result is \(size) bytes after WebKit's relay, and the most that is kept is "
        + "\(InspectorRawAdmission.maxResultBytes)"
    case .invalidReply(let why): return "invalid-reply: \(why)"
    case .protocolError(let message): return "protocol-error: \(message)"
    case .ended: return "bridge-ended: the inspector ended before the answer came"
    case .timedOut: return "timed-out: the inspector did not answer in time"
    }
  }
}

extension InspectorConnection {
  /// A raw call's reply that fails the host's bounded check. The call fails alone. Anything the
  /// frontend sends that is not a reply to a pending raw call keeps its usual check.
  func rawReplyProblem(in envelope: IngressEnvelope, for session: Session) -> (Int, String)? {
    guard envelope.kind == "reply",
      let requestId = (envelope.body["requestId"] as? NSNumber)?.intValue,
      let pending = session.pending[requestId], pending.raw
    else { return nil }

    do {
      if (envelope.body["ok"] as? Bool) == true {
        guard let result = envelope.body["result"] else { return (requestId, "no result") }

        try InspectorSchemas.validateBounded(result)
      } else if let error = envelope.body["error"] {
        try InspectorSchemas.validateBounded(error)
      }

      return nil
    } catch {
      return (requestId, "\(error)")
    }
  }

  /// Sends one raw protocol command to the tab's page target, or to one live dedicated worker, and
  /// returns the reply's JSON. A reply past the inline size waits in the frontend, and the host
  /// pulls it in chunks.
  ///
  /// The table and the parameter rules run here first, and the frontend runs them again. A call
  /// that fails, fails alone: the session, and every other call, goes on.
  func rawSend(
    method: String, paramsJSON: String, worker: String?, activation: PageActivation, script: Bool,
    reserve: (@MainActor (Int) -> Bool)? = nil
  ) async throws -> Data {
    let session: Session

    do { session = try admittedSession() } catch { throw Self.rawError(error) }

    guard let data = paramsJSON.data(using: .utf8),
      let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw RawError.refused("bad-parameters") }

    do {
      try InspectorRawAdmission.check(
        method: method, params: params, worker: worker != nil, gesture: activation.isForProgram,
        script: script)
    } catch { throw RawError.refused(error.name) }

    if let why = rawDrift[method] { throw RawError.refused(RawFailure.drifted(why).name) }

    if let worker, !session.liveWorkers.contains(worker) {
      throw RawError.refused("worker-refused")
    }

    guard session.rawInFlight < InspectorRawAdmission.maxInFlight else { throw RawError.busy }

    let transfer = session.nextTransfer

    session.nextTransfer += 1
    session.rawInFlight += 1
    session.controlUsed = true

    defer { session.rawInFlight -= 1 }

    var operation: [String: Any] = [
      "op": "raw-send", "method": method, "params": params, "transfer": transfer,
      "gesture": activation.isForProgram, "script": script,
    ]

    if let worker { operation["worker"] = worker }

    let reply: InspectorReply

    do {
      reply = try await transmit(
        session, method: method, operation: operation, raw: true, activation: activation)
    } catch { throw Self.rawError(error) }

    guard let size = reply.transferSize, let id = reply.transfer else {
      return Data(reply.resultJSON.utf8)
    }

    if let reserve, !reserve(size) {
      if session.admitting {
        _ = try? await session.client.deliver(["op": "body-release", "transfer": id])
      }

      throw RawError.refused("run-budget")
    }

    return try await pullRaw(session, transfer: id, size: size)
  }

  private func pullRaw(_ session: Session, transfer id: Int, size: Int) async throws -> Data {
    guard session.admitting, session.body == nil else {
      if session.admitting {
        _ = try? await session.client.deliver(["op": "body-release", "transfer": id])
      }

      throw RawError.busy
    }

    let transfer = BodyTransfer(id: id)

    transfer.isRaw = true
    session.body = transfer

    do {
      let body = try await drain(
        session, transfer, size: size, isText: true, limit: InspectorRawAdmission.maxResultBytes)

      await release(session, transfer)

      return body.data
    } catch {
      await release(session, transfer)

      throw Self.rawError(error)
    }
  }

  /// Replaces the raw subscriptions. A name the rules refuse fails the call and changes none.
  func rawSubscribe(to events: [String]) async throws {
    let session: Session

    do { session = try admittedSession() } catch { throw Self.rawError(error) }

    guard events.count <= InspectorRawAdmission.maxSubscriptions else {
      throw RawError.refused("too-many-subscriptions")
    }

    for event in events where !InspectorRawAdmission.admits(event: event) {
      throw RawError.refused("event-refused")
    }

    session.controlUsed = true

    let answer: [String: Any]

    do {
      answer = try await session.client.deliver(["op": "raw-subscribe", "events": events])
    } catch { throw Self.rawError(error) }

    guard (answer["ok"] as? Bool) == true else {
      let reason = (answer["error"] as? String) ?? "refused"

      throw RawError.refused(reason.hasPrefix("raw:") ? String(reason.dropFirst(4)) : reason)
    }
  }

  static func rawError(_ error: Error) -> RawError {
    if let raw = error as? RawError { return raw }

    if let network = error as? NetworkBodyError {
      switch network {
      case .tooLarge(let size, _): return .tooLarge(size: size)
      case .busy: return .preempted
      case .timedOut: return .timedOut
      case .bridgeEnded: return .ended
      default: return .invalidReply("the result could not be read")
      }
    }

    guard let inspector = error as? InspectorError else {
      return error is CancellationError ? .ended : .protocolError("\(error)")
    }

    switch inspector {
    case .rawRefused(let reason): return .refused(reason)
    case .rawFailed(let reason, let size):
      switch reason {
      case "too-large": return .tooLarge(size: size ?? 0)
      case "busy": return .busy
      case "preempted": return .preempted
      case "bridge-ended", "target": return .ended
      default: return .invalidReply(reason)
      }
    case .invalidReply(let why): return .invalidReply(why)
    case .controlRefused("busy"), .tooManyPending: return .busy
    case .timedOut: return .timedOut
    case .bridgeEnded, .notReady, .targetNeedsValidation, .targetNotValidated: return .ended
    case .protocolError(let message): return .protocolError(message)
    default: return .protocolError(inspector.description)
    }
  }
}
