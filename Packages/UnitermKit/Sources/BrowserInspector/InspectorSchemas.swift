import CoreFoundation
import Foundation

/// A closed, recursive description of one JSON value the frontend may send. The shipped frontend
/// registers reply and event field names and nothing deeper, so the adapter owns the shapes. A
/// field the schema does not name is a violation. So is a wrong type, a missing required field, and
/// a value past the size or depth caps. The check runs before any value reaches a caller.
indirect enum InspectorSchema: Equatable, Sendable {
  struct Field: Equatable, Sendable {
    var schema: InspectorSchema
    var isOptional: Bool

    static func required(_ schema: InspectorSchema) -> Field {
      Field(schema: schema, isOptional: false)
    }

    static func optional(_ schema: InspectorSchema) -> Field {
      Field(schema: schema, isOptional: true)
    }
  }

  case string
  case integer
  case number
  case boolean
  case anyValue
  case array(of: InspectorSchema)
  case object([String: Field])
  case reference(String)
}

struct InspectorValueLimits: Equatable, Sendable {
  var maxDepth = 32
  var maxNodes = 4096
  var maxStringBytes = InspectorLimits.maxForwardedMessageBytes
  var maxArrayCount = 1024

  static let standard = InspectorValueLimits()
}

struct InspectorValueViolation: Error, Equatable, CustomStringConvertible {
  var path: String
  var reason: String

  var description: String { "\(path.isEmpty ? "$" : path): \(reason)" }
}

/// Every reply and event shape the adapter admits, by protocol name.
enum InspectorSchemas {
  typealias Field = InspectorSchema.Field

  /// The shape of a protocol error object. The frontend's own refusals and WebKit's both reach the
  /// host through it, so it stays open to the fields a protocol error may carry and bounded in size.
  static let errorValue = InspectorSchema.anyValue

  static let definitions: [String: InspectorSchema] = [
    "Console.Channel": .object([
      "source": .required(.string), "level": .required(.string),
    ]),
    "Console.CallFrame": .object([
      "functionName": .required(.string), "url": .required(.string),
      "scriptId": .required(.string), "lineNumber": .required(.integer),
      "columnNumber": .required(.integer),
    ]),
    "Console.StackTrace": .object([
      "callFrames": .required(.array(of: .reference("Console.CallFrame"))),
      "topCallFrameIsBoundary": .optional(.boolean), "truncated": .optional(.boolean),
      "parentStackTrace": .optional(.reference("Console.StackTrace")),
    ]),
    "Console.ConsoleMessage": .object([
      "source": .required(.string), "level": .required(.string), "text": .required(.string),
      "type": .optional(.string), "url": .optional(.string), "line": .optional(.integer),
      "column": .optional(.integer), "repeatCount": .optional(.integer),
      "parameters": .optional(.array(of: .reference("Runtime.RemoteObject"))),
      "stackTrace": .optional(.reference("Console.StackTrace")),
      "networkRequestId": .optional(.string), "timestamp": .optional(.number),
    ]),
    "Runtime.RemoteObject": .object([
      "type": .required(.string), "subtype": .optional(.string), "className": .optional(.string),
      "value": .optional(.anyValue), "description": .optional(.string),
      "objectId": .optional(.string), "size": .optional(.integer),
      "classPrototype": .optional(.reference("Runtime.RemoteObject")),
      "preview": .optional(.reference("Runtime.ObjectPreview")),
    ]),
    "Runtime.ObjectPreview": .object([
      "type": .required(.string), "subtype": .optional(.string),
      "description": .optional(.string), "lossless": .required(.boolean),
      "overflow": .optional(.boolean),
      "properties": .optional(.array(of: .reference("Runtime.PropertyPreview"))),
      "entries": .optional(.array(of: .reference("Runtime.EntryPreview"))),
      "size": .optional(.integer),
    ]),
    "Runtime.PropertyPreview": .object([
      "name": .required(.string), "type": .required(.string), "subtype": .optional(.string),
      "value": .optional(.string), "valuePreview": .optional(.reference("Runtime.ObjectPreview")),
      "internal": .optional(.boolean),
    ]),
    "Runtime.EntryPreview": .object([
      "key": .optional(.reference("Runtime.ObjectPreview")),
      "value": .required(.reference("Runtime.ObjectPreview")),
    ]),
  ]

  /// The result object each admitted method returns.
  static let results: [String: InspectorSchema] = [
    "Console.getLoggingChannels": .object([
      "channels": .required(.array(of: .reference("Console.Channel")))
    ])
  ].merging(
    Dictionary(
      uniqueKeysWithValues: ControlProtocol.methods.map { ($0, InspectorSchema.object([:])) })
  ) { first, _ in first }.merging(debugResults) { first, _ in first }

  /// The debugger's replies. An evaluation and the matched rules are the frontend's projections,
  /// so a page's value never crosses as an object.
  static let debugResults: [String: InspectorSchema] = {
    var found: [String: InspectorSchema] = [
      DebugProtocol.setBreakpointByUrl: .object([
        "breakpointId": .required(.string),
        "locations": .required(
          .array(
            of: .object([
              "scriptId": .required(.string), "lineNumber": .required(.integer),
              "columnNumber": .optional(.integer),
            ]))),
      ]),
      DebugProtocol.evaluateOnCallFrame: .object([
        "kind": .required(.string), "value": .optional(.string), "size": .optional(.integer),
      ]),
      DebugProtocol.matchedStyles: .object([
        "rules": .required(
          .array(
            of: .object([
              "selector": .required(.string), "origin": .required(.string),
              "url": .optional(.string),
              "properties": .required(
                .array(
                  of: .object([
                    "name": .required(.string), "value": .required(.string),
                    "important": .required(.boolean),
                  ]))),
              "propertiesCut": .required(.integer),
            ]))),
        "rulesCut": .required(.integer),
      ]),
    ]

    for method in [
      DebugProtocol.removeBreakpoint, DebugProtocol.pause, DebugProtocol.resume,
      DebugProtocol.stepOver, DebugProtocol.stepInto, DebugProtocol.stepOut,
      DebugProtocol.setPauseOnExceptions, DebugProtocol.startTracking, DebugProtocol.stopTracking,
      ControlProtocol.setBreakpointsActive,
    ] {
      found[method] = .object([:])
    }

    return found
  }()

  /// The params object each admitted event carries.
  ///
  /// A network event is the frontend's projection of WebKit's, with fixed fields. WebKit's own
  /// message never reaches the host.
  static let events: [String: InspectorSchema] = [
    "Console.messageAdded": .object(["message": .required(.reference("Console.ConsoleMessage"))]),
    NetworkEvents.requestWillBeSent: .object([
      "id": .required(.string), "url": .required(.string), "method": .required(.string),
      "type": .required(.string), "frame": .optional(.string),
      "headers": .required(.array(of: .array(of: .string))),
      "headerCount": .required(.integer), "headersCut": .required(.boolean),
      "postBytes": .optional(.integer), "redirectStatus": .optional(.integer),
      "redirectLocation": .optional(.string),
    ]),
    NetworkEvents.responseReceived: .object([
      "id": .required(.string), "url": .optional(.string), "status": .required(.integer),
      "statusText": .required(.string), "mime": .required(.string), "source": .required(.string),
      "type": .optional(.string), "headers": .required(.array(of: .array(of: .string))),
      "headerCount": .required(.integer), "headersCut": .required(.boolean),
    ]),
    NetworkEvents.loadingFinished: .object([
      "id": .required(.string), "decoded": .required(.integer), "encoded": .optional(.integer),
      "known": .required(.boolean),
    ]),
    NetworkEvents.loadingFailed: .object([
      "id": .required(.string), "error": .required(.string), "canceled": .required(.boolean),
    ]),
    ControlProtocol.requestIntercepted: .object([
      "id": .required(.string), "stage": .required(.string), "rule": .required(.integer),
      "url": .required(.string), "method": .required(.string),
      "postBytes": .optional(.integer),
    ]),
    ControlProtocol.responseIntercepted: .object([
      "id": .required(.string), "stage": .required(.string), "rule": .required(.integer),
      "url": .required(.string), "status": .required(.integer),
      "statusText": .required(.string), "mime": .required(.string),
    ]),
    NetworkEvents.servedFromMemoryCache: .object([
      "id": .required(.string), "url": .required(.string), "type": .required(.string),
      "frame": .optional(.string), "mime": .required(.string), "status": .optional(.integer),
      "decoded": .required(.integer), "known": .required(.boolean),
    ]),
    DebugProtocol.paused: .object([
      "episode": .required(.integer), "reason": .required(.string),
      "breakpoint": .optional(.integer), "oversized": .optional(.boolean),
      "frames": .required(
        .array(
          of: .object([
            "index": .required(.integer), "function": .required(.string),
            "url": .required(.string), "line": .required(.integer),
            "column": .required(.integer),
          ]))),
      "framesCut": .required(.integer),
    ]),
    DebugProtocol.resumed: .object([
      "episode": .required(.integer), "settled": .optional(.boolean),
    ]),
    DebugProtocol.breakpointResolved: .object([
      "breakpoint": .required(.integer), "line": .required(.integer),
      "column": .required(.integer),
    ]),
  ]

  /// A line for each definition, result, and event, in a fixed order. The adapter revision hashes
  /// it, so a change to any shape moves the revision.
  static var canonical: String {
    var lines: [String] = []

    for name in definitions.keys.sorted() {
      lines.append("definition \(name) \(describe(definitions[name]!))")
    }

    for name in results.keys.sorted() { lines.append("result \(name) \(describe(results[name]!))") }

    for name in events.keys.sorted() { lines.append("event \(name) \(describe(events[name]!))") }

    return lines.joined(separator: "\n")
  }

  static func describe(_ schema: InspectorSchema) -> String {
    switch schema {
    case .string: return "string"
    case .integer: return "integer"
    case .number: return "number"
    case .boolean: return "boolean"
    case .anyValue: return "any"
    case .reference(let name): return "ref(\(name))"
    case .array(let element): return "[\(describe(element))]"
    case .object(let fields):
      let parts = fields.keys.sorted().map { name -> String in
        let field = fields[name]!

        return "\(name)\(field.isOptional ? "?" : ""):\(describe(field.schema))"
      }

      return "{\(parts.joined(separator: ","))}"
    }
  }

  /// Validates `value` against `schema`. Throws the first violation.
  static func validate(
    _ value: Any, against schema: InspectorSchema, limits: InspectorValueLimits = .standard
  ) throws {
    var walk = Walk(limits: limits)

    try walk.check(value, schema, path: "", depth: 0)
  }

  /// The same structural caps with no shape, for a value no schema describes.
  static func validateBounded(_ value: Any, limits: InspectorValueLimits = .standard) throws {
    try validate(value, against: .anyValue, limits: limits)
  }

  private struct Walk {
    var limits: InspectorValueLimits
    var nodes = 0

    init(limits: InspectorValueLimits) { self.limits = limits }

    mutating func check(_ value: Any, _ schema: InspectorSchema, path: String, depth: Int) throws {
      nodes += 1

      if nodes > limits.maxNodes {
        throw InspectorValueViolation(path: path, reason: "more than \(limits.maxNodes) values")
      }

      if depth > limits.maxDepth {
        throw InspectorValueViolation(path: path, reason: "deeper than \(limits.maxDepth)")
      }

      switch schema {
      case .reference(let name):
        guard let target = definitions[name] else {
          throw InspectorValueViolation(path: path, reason: "no definition \(name)")
        }

        try check(value, target, path: path, depth: depth)

      case .string:
        guard let text = value as? String, !(value is NSNumber) else {
          throw InspectorValueViolation(path: path, reason: "not a string")
        }

        try checkString(text, path: path)

      case .boolean:
        guard Self.isBoolean(value) else {
          throw InspectorValueViolation(path: path, reason: "not a boolean")
        }

      case .integer:
        guard let number = Self.number(value), number.isFinite, number == number.rounded(),
          abs(number) <= 9_007_199_254_740_992
        else { throw InspectorValueViolation(path: path, reason: "not an integer") }

      case .number:
        guard let number = Self.number(value), number.isFinite else {
          throw InspectorValueViolation(path: path, reason: "not a number")
        }

      case .array(let element):
        guard let items = value as? [Any] else {
          throw InspectorValueViolation(path: path, reason: "not an array")
        }

        if items.count > limits.maxArrayCount {
          throw InspectorValueViolation(path: path, reason: "\(items.count) items")
        }

        for (index, item) in items.enumerated() {
          try check(item, element, path: "\(path)[\(index)]", depth: depth + 1)
        }

      case .object(let fields):
        guard let object = value as? [String: Any] else {
          throw InspectorValueViolation(path: path, reason: "not an object")
        }

        for key in object.keys where fields[key] == nil {
          throw InspectorValueViolation(path: "\(path).\(key)", reason: "unknown field")
        }

        for (key, field) in fields {
          guard let member = object[key] else {
            if field.isOptional { continue }

            throw InspectorValueViolation(path: "\(path).\(key)", reason: "missing field")
          }

          try check(member, field.schema, path: "\(path).\(key)", depth: depth + 1)
        }

      case .anyValue:
        try checkAny(value, path: path, depth: depth)
      }
    }

    mutating func checkAny(_ value: Any, path: String, depth: Int) throws {
      if depth > limits.maxDepth {
        throw InspectorValueViolation(path: path, reason: "deeper than \(limits.maxDepth)")
      }

      if value is NSNull { return }

      if let text = value as? String, !(value is NSNumber) {
        return try checkString(text, path: path)
      }

      if value is NSNumber { return }

      if let items = value as? [Any] {
        if items.count > limits.maxArrayCount {
          throw InspectorValueViolation(path: path, reason: "\(items.count) items")
        }

        for (index, item) in items.enumerated() {
          nodes += 1

          if nodes > limits.maxNodes {
            throw InspectorValueViolation(path: path, reason: "more than \(limits.maxNodes) values")
          }

          try checkAny(item, path: "\(path)[\(index)]", depth: depth + 1)
        }

        return
      }

      if let object = value as? [String: Any] {
        for (key, member) in object {
          nodes += 1

          if nodes > limits.maxNodes {
            throw InspectorValueViolation(path: path, reason: "more than \(limits.maxNodes) values")
          }

          try checkAny(member, path: "\(path).\(key)", depth: depth + 1)
        }

        return
      }

      throw InspectorValueViolation(path: path, reason: "not a JSON value")
    }

    func checkString(_ text: String, path: String) throws {
      if text.utf8.count > limits.maxStringBytes {
        throw InspectorValueViolation(path: path, reason: "a string of \(text.utf8.count) bytes")
      }
    }

    static func isBoolean(_ value: Any) -> Bool {
      guard let number = value as? NSNumber else { return false }

      return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func number(_ value: Any) -> Double? {
      guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
        return nil
      }

      return number.doubleValue
    }
  }
}
