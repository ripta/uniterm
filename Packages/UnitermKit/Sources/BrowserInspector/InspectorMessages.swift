import Foundation

/// A protocol event the frontend forwarded. An event past the forward limit carries its size and
/// no parameters. An event from a dedicated worker names the worker.
public struct InspectorEvent: Equatable, Sendable {
  public var method: String
  public var paramsJSON: String?
  public var oversizedBytes: Int?
  public var worker: String?

  public init(
    method: String, paramsJSON: String?, oversizedBytes: Int?, worker: String? = nil
  ) {
    self.method = method
    self.paramsJSON = paramsJSON
    self.oversizedBytes = oversizedBytes
    self.worker = worker
  }
}

/// A reply the frontend forwarded for one command.
public struct InspectorReply: Equatable, Sendable {
  public var resultJSON: String

  /// A raw result too large to answer inline waits in the frontend under this transfer, with this
  /// many bytes.
  var transfer: Int?
  var transferSize: Int?
}

enum ReplyOutcome: Equatable {
  case result(String)
  case failure(String)
  case oversized(Int)
}

enum FrontendMessage: Equatable {
  case ready(target: String, registrations: InspectorRegistrations)
  case failed(String)
  case reply(requestId: Int, outcome: ReplyOutcome)
  case event(InspectorEvent)
  case targetChanged(old: String?, new: String?)
  case dropped([String: Int], feature: String)
  case worker(id: String, live: Bool)
  case bodyReady(transfer: Int, size: Int, isText: Bool)
  case bodyFailed(transfer: Int, reason: String, size: Int?)
  case bodyChunk(transfer: Int, offset: Int, data: String)
  case controlReset(failures: Int, continued: Int)
  case controlApplied(failures: Int)
  case controlExpired(id: String)
  case controlLost(count: Int)
  case debugNotice(DebugNotice)
  case rawEvent(InspectorEvent)
  case rawReady(requestId: Int, transfer: Int, size: Int)
  case rawFailed(requestId: Int, reason: String, size: Int?)

  static func decode(_ envelope: IngressEnvelope) -> FrontendMessage? {
    let body = envelope.body

    switch envelope.kind {
    case "ready":
      guard let target = body["target"] as? String,
        let registrations = decodeRegistrations(body["registrations"])
      else { return nil }

      return .ready(target: target, registrations: registrations)

    case "failed":
      return .failed(body["reason"] as? String ?? "unknown")

    case "reply":
      guard let requestId = (body["requestId"] as? NSNumber)?.intValue else { return nil }

      if let bytes = (body["oversized"] as? NSNumber)?.intValue {
        return .reply(requestId: requestId, outcome: .oversized(bytes))
      }

      if (body["ok"] as? Bool) == true {
        guard let result = body["result"], let text = InspectorJSON.string(result) else {
          return nil
        }

        return .reply(requestId: requestId, outcome: .result(text))
      }

      let error = body["error"].flatMap(InspectorJSON.string) ?? "{}"

      return .reply(requestId: requestId, outcome: .failure(error))

    case "event":
      guard let method = body["method"] as? String else { return nil }

      let worker = body["worker"] as? String

      if let bytes = (body["oversized"] as? NSNumber)?.intValue {
        return .event(
          InspectorEvent(method: method, paramsJSON: nil, oversizedBytes: bytes, worker: worker))
      }

      let params = body["params"].flatMap { $0 is NSNull ? nil : InspectorJSON.string($0) }

      return .event(
        InspectorEvent(method: method, paramsJSON: params, oversizedBytes: nil, worker: worker))

    case "rawEvent":
      guard case .event(let event)? = decode(IngressEnvelope(kind: "event", body: body)) else {
        return nil
      }

      return .rawEvent(event)

    case "rawReady":
      guard let requestId = (body["requestId"] as? NSNumber)?.intValue,
        let transfer = (body["transfer"] as? NSNumber)?.intValue,
        let size = (body["size"] as? NSNumber)?.intValue, size >= 0
      else { return nil }

      return .rawReady(requestId: requestId, transfer: transfer, size: size)

    case "rawFailed":
      guard let requestId = (body["requestId"] as? NSNumber)?.intValue,
        let reason = body["reason"] as? String, Self.isReason(reason)
      else { return nil }

      return .rawFailed(
        requestId: requestId, reason: reason, size: (body["size"] as? NSNumber)?.intValue)

    case "worker":
      guard let id = body["id"] as? String, let live = body["live"] as? Bool else { return nil }

      return .worker(id: id, live: live)

    case "targetChanged":
      return .targetChanged(old: body["old"] as? String, new: body["new"] as? String)

    case "bodyReady":
      guard let transfer = (body["transfer"] as? NSNumber)?.intValue,
        let size = (body["size"] as? NSNumber)?.intValue, size >= 0,
        let isText = body["text"] as? Bool
      else { return nil }

      return .bodyReady(transfer: transfer, size: size, isText: isText)

    case "bodyFailed":
      guard let transfer = (body["transfer"] as? NSNumber)?.intValue,
        let reason = body["reason"] as? String, Self.isReason(reason)
      else { return nil }

      return .bodyFailed(
        transfer: transfer, reason: reason, size: (body["size"] as? NSNumber)?.intValue)

    case "bodyChunk":
      guard let transfer = (body["transfer"] as? NSNumber)?.intValue,
        let offset = (body["offset"] as? NSNumber)?.intValue, offset >= 0,
        let data = body["data"] as? String
      else { return nil }

      return .bodyChunk(transfer: transfer, offset: offset, data: data)

    case "ctlReset":
      guard let failures = (body["failures"] as? NSNumber)?.intValue, failures >= 0,
        let continued = (body["continued"] as? NSNumber)?.intValue, continued >= 0
      else { return nil }

      return .controlReset(failures: failures, continued: continued)

    case "ctlApplied":
      guard let failures = (body["failures"] as? NSNumber)?.intValue, failures >= 0 else {
        return nil
      }

      return .controlApplied(failures: failures)

    case "ctlExpired":
      guard let id = body["id"] as? String, !id.isEmpty, id.utf8.count <= NetworkLimits.idBytes
      else { return nil }

      return .controlExpired(id: id)

    case "ctlLost":
      guard let count = (body["count"] as? NSNumber)?.intValue, count >= 0 else { return nil }

      return .controlLost(count: count)

    case "dbgNotice":
      guard let kind = body["what"] as? String, Self.isReason(kind) else { return nil }

      let reason = body["reason"] as? String

      if let reason, !Self.isReason(reason) { return nil }

      let failures = (body["failures"] as? NSNumber)?.intValue ?? 0

      guard failures >= 0 else { return nil }

      switch kind {
      case "recovered":
        return .debugNotice(.recovered(reason: reason ?? "host", failures: failures))
      case "lost": return .debugNotice(.lost(reason: reason ?? "target"))
      case "applied": return .debugNotice(.reapplied(failures: failures))
      default: return nil
      }

    case "dropped":
      let named = body["feature"] as? String
      let feature =
        switch named {
        case "network": "network"
        case "control": "control"
        case "raw": "raw"
        default: "console"
        }

      if let counts = body["counts"] as? [String: Any] {
        var parsed: [String: Int] = [:]

        for (reason, value) in counts {
          guard Self.isReason(reason), let count = (value as? NSNumber)?.intValue, count > 0
          else { return nil }

          parsed[reason] = min(count, 10_000_000)
        }

        return .dropped(parsed, feature: feature)
      }

      guard let reason = body["reason"] as? String, Self.isReason(reason) else { return nil }

      return .dropped([reason: 1], feature: feature)

    default:
      return nil
    }
  }

  /// A drop reason is a short lowercase word the frontend chose, and a script sees it.
  private static func isReason(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= 24 && text.allSatisfy { $0.isLowercase || $0 == "-" }
  }

  private static func decodeRegistrations(_ value: Any?) -> InspectorRegistrations? {
    guard let object = value as? [String: Any] else { return nil }

    if let error = object["registryError"] as? String {
      return InspectorRegistrations(commands: [:], events: [:], registryError: error)
    }

    var commands: [String: RegisteredCommand?] = [:]
    var events: [String: RegisteredEvent?] = [:]

    for (name, raw) in (object["commands"] as? [String: Any]) ?? [:] {
      guard let entry = raw as? [String: Any] else {
        commands[name] = .some(nil)

        continue
      }

      let parameters = (entry["parameters"] as? [[String: Any]] ?? []).compactMap {
        item -> InspectorExpectations.Parameter? in
        guard let name = item["name"] as? String, let type = item["type"] as? String else {
          return nil
        }

        return .init(name, type, optional: (item["optional"] as? Bool) ?? false)
      }

      commands[name] = .some(
        RegisteredCommand(parameters: parameters, reply: entry["reply"] as? [String] ?? []))
    }

    for (name, raw) in (object["events"] as? [String: Any]) ?? [:] {
      guard let entry = raw as? [String: Any] else {
        events[name] = .some(nil)

        continue
      }

      events[name] = .some(RegisteredEvent(parameters: entry["parameters"] as? [String] ?? []))
    }

    var raw: [String: String?] = [:]

    for (name, value) in (object["raw"] as? [String: Any]) ?? [:] {
      raw[name] = .some(value as? String)
    }

    return InspectorRegistrations(
      commands: commands, events: events, registryError: nil, raw: raw)
  }
}

enum InspectorJSON {
  static func string(_ value: Any) -> String? {
    guard JSONSerialization.isValidJSONObject(value) || value is String || value is NSNumber
    else { return nil }

    let options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys]

    guard let data = try? JSONSerialization.data(withJSONObject: value, options: options) else {
      return nil
    }

    return String(decoding: data, as: UTF8.self)
  }
}
