import Foundation

/// A protocol event the frontend forwarded. An event past the forward limit carries its size and
/// no parameters.
public struct InspectorEvent: Equatable, Sendable {
  public var method: String
  public var paramsJSON: String?
  public var oversizedBytes: Int?
}

/// A reply the frontend forwarded for one command.
public struct InspectorReply: Equatable, Sendable {
  public var resultJSON: String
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
  case dropped(String)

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

      if let bytes = (body["oversized"] as? NSNumber)?.intValue {
        return .event(InspectorEvent(method: method, paramsJSON: nil, oversizedBytes: bytes))
      }

      let params = body["params"].flatMap { $0 is NSNull ? nil : InspectorJSON.string($0) }

      return .event(InspectorEvent(method: method, paramsJSON: params, oversizedBytes: nil))

    case "targetChanged":
      return .targetChanged(old: body["old"] as? String, new: body["new"] as? String)

    case "dropped":
      return .dropped(body["reason"] as? String ?? "unknown")

    default:
      return nil
    }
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

    return InspectorRegistrations(commands: commands, events: events, registryError: nil)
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
