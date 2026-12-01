import Foundation

/// The protocol surface the adapter expects the shipped frontend to register. The frontend exposes
/// each command's parameter names, types, and optionality, its reply field names, and each event's
/// parameter names. It does not expose recursive reply or event types. The adapter checks what is
/// there and validates actual values itself, so a frontend that registers less is unavailable.
public struct InspectorExpectations: Equatable, Sendable {
  public struct Parameter: Equatable, Hashable, Sendable {
    public var name: String
    public var type: String
    public var isOptional: Bool

    public init(_ name: String, _ type: String, optional: Bool = false) {
      self.name = name
      self.type = type
      self.isOptional = optional
    }
  }

  public struct Command: Equatable, Sendable {
    public var name: String
    public var parameters: [Parameter]
    public var reply: [String]

    public init(_ name: String, parameters: [Parameter] = [], reply: [String] = []) {
      self.name = name
      self.parameters = parameters
      self.reply = reply
    }
  }

  public struct Event: Equatable, Sendable {
    public var name: String
    public var parameters: [String]

    public init(_ name: String, parameters: [String] = []) {
      self.name = name
      self.parameters = parameters
    }
  }

  public var commands: [Command]
  public var events: [Event]

  public init(commands: [Command], events: [Event]) {
    self.commands = commands
    self.events = events
  }

  /// What the connection proof and the session's own bookkeeping use. Later features add the
  /// commands and events they send.
  public static let connectionProof = InspectorExpectations(
    commands: [
      Command(
        "Target.sendMessageToTarget",
        parameters: [Parameter("targetId", "string"), Parameter("message", "string")]),
      Command("Console.getLoggingChannels", reply: ["channels"]),
    ],
    events: [
      Event("Target.dispatchMessageFromTarget", parameters: ["targetId", "message"]),
      Event("Target.didCommitProvisionalTarget", parameters: ["oldTargetId", "newTargetId"]),
      Event("Target.targetDestroyed", parameters: ["targetId"]),
      Event("Console.messageAdded", parameters: ["message"]),
    ])

  /// The proof plus the Worker events the bridge reads to learn which dedicated workers the page
  /// owns, and the repeat-count update it counts. A frontend that registers fewer is unavailable
  /// for console watching.
  static let console: InspectorExpectations = {
    var expectations = connectionProof

    expectations.events += [
      Event("Console.messageRepeatCountUpdated", parameters: ["count"]),
      Event("Worker.workerCreated", parameters: ["workerId", "url"]),
      Event("Worker.workerTerminated", parameters: ["workerId"]),
      Event("Worker.dispatchMessageFromWorker", parameters: ["workerId", "message"]),
    ]

    return expectations
  }()

  /// The proof plus the network events the frontend reads or forwards, and the one command that
  /// reads a body. The command is never admitted through `send`. The bridge sends it for a body
  /// transfer only, and the registration check keeps it in step with the shipped frontend.
  static let network: InspectorExpectations = {
    var expectations = connectionProof

    expectations.events += [
      Event(
        NetworkEvents.requestWillBeSent,
        parameters: ["requestId", "frameId", "loaderId", "request", "type"]),
      Event(NetworkEvents.responseReceived, parameters: ["requestId", "response", "type"]),
      Event(NetworkEvents.dataReceived, parameters: ["requestId", "dataLength"]),
      Event(NetworkEvents.loadingFinished, parameters: ["requestId", "metrics"]),
      Event(NetworkEvents.loadingFailed, parameters: ["requestId", "errorText", "canceled"]),
      Event(NetworkEvents.servedFromMemoryCache, parameters: ["requestId", "resource"]),
    ]

    expectations.commands.append(
      Command(
        "Network.getResponseBody", parameters: [Parameter("requestId", "string")],
        reply: ["body", "base64Encoded"]))

    return expectations
  }()

  /// The proof plus the interception and cache commands and events. None of the commands is ever
  /// admitted through `send`. The bridge sends them for its own control operations only.
  static let networkControl: InspectorExpectations = {
    var expectations = connectionProof

    let rule = [
      Parameter("url", "string"), Parameter("stage", "string"),
      Parameter("caseSensitive", "boolean", optional: true),
      Parameter("isRegex", "boolean", optional: true),
    ]

    expectations.commands += [
      Command(ControlProtocol.setCachingDisabled, parameters: [Parameter("disabled", "boolean")]),
      Command(ControlProtocol.addInterception, parameters: rule),
      Command(ControlProtocol.removeInterception, parameters: rule),
      Command(
        ControlProtocol.interceptContinue,
        parameters: [Parameter("requestId", "string"), Parameter("stage", "string")]),
      Command(
        ControlProtocol.interceptWithRequest,
        parameters: [
          Parameter("requestId", "string"), Parameter("url", "string", optional: true),
          Parameter("method", "string", optional: true),
          Parameter("headers", "object", optional: true),
          Parameter("postData", "string", optional: true),
        ]),
      Command(
        ControlProtocol.interceptWithResponse,
        parameters: [
          Parameter("requestId", "string"), Parameter("content", "string"),
          Parameter("base64Encoded", "boolean"), Parameter("mimeType", "string", optional: true),
          Parameter("status", "number", optional: true),
          Parameter("statusText", "string", optional: true),
          Parameter("headers", "object", optional: true),
        ]),
      Command(
        ControlProtocol.interceptRequestWithResponse,
        parameters: [
          Parameter("requestId", "string"), Parameter("content", "string"),
          Parameter("base64Encoded", "boolean"), Parameter("mimeType", "string"),
          Parameter("status", "number"), Parameter("statusText", "string"),
          Parameter("headers", "object"),
        ]),
      Command(
        ControlProtocol.interceptRequestWithError,
        parameters: [Parameter("requestId", "string"), Parameter("errorType", "string")]),
    ]

    expectations.commands.append(
      Command(
        ControlProtocol.setBreakpointsActive, parameters: [Parameter("active", "boolean")]))

    expectations.events += [
      Event(ControlProtocol.requestIntercepted, parameters: ["requestId", "request"]),
      Event(ControlProtocol.responseIntercepted, parameters: ["requestId", "response"]),
    ]

    return expectations
  }()

  /// The proof plus the debugger, profiler, and matched-rules commands and events. None of the
  /// commands is ever admitted through `send`.
  static let debugger: InspectorExpectations = {
    var expectations = connectionProof

    expectations.commands += [
      Command(
        DebugProtocol.setBreakpointByUrl,
        parameters: [
          Parameter("lineNumber", "number"), Parameter("url", "string", optional: true),
          Parameter("urlRegex", "string", optional: true),
          Parameter("columnNumber", "number", optional: true),
        ], reply: ["breakpointId", "locations"]),
      Command(
        DebugProtocol.removeBreakpoint, parameters: [Parameter("breakpointId", "string")]),
      Command(DebugProtocol.pause),
      Command(DebugProtocol.resume),
      Command(DebugProtocol.stepOver),
      Command(DebugProtocol.stepInto),
      Command(DebugProtocol.stepOut),
      Command(
        DebugProtocol.setPauseOnExceptions, parameters: [Parameter("state", "string")]),
      Command(
        DebugProtocol.evaluateOnCallFrame,
        parameters: [
          Parameter("callFrameId", "string"), Parameter("expression", "string"),
          Parameter("objectGroup", "string", optional: true),
          Parameter("includeCommandLineAPI", "boolean", optional: true),
          Parameter("doNotPauseOnExceptionsAndMuteConsole", "boolean", optional: true),
          Parameter("returnByValue", "boolean", optional: true),
          Parameter("generatePreview", "boolean", optional: true),
          Parameter("saveResult", "boolean", optional: true),
          Parameter("emulateUserGesture", "boolean", optional: true),
        ], reply: ["result"]),
      Command(
        DebugProtocol.querySelector,
        parameters: [
          Parameter("nodeId", "number"), Parameter("selector", "string"),
        ], reply: ["nodeId"]),
      Command(
        DebugProtocol.matchedStyles,
        parameters: [
          Parameter("nodeId", "number"), Parameter("includePseudo", "boolean", optional: true),
          Parameter("includeInherited", "boolean", optional: true),
        ], reply: ["matchedCSSRules"]),
      Command(
        DebugProtocol.startTracking,
        parameters: [Parameter("includeSamples", "boolean", optional: true)]),
      Command(DebugProtocol.stopTracking),
      Command(
        "Worker.sendMessageToWorker",
        parameters: [Parameter("workerId", "string"), Parameter("message", "string")]),
      Command(
        ControlProtocol.setBreakpointsActive, parameters: [Parameter("active", "boolean")]),
    ]

    expectations.events += [
      Event(DebugProtocol.paused, parameters: ["callFrames", "reason"]),
      Event(DebugProtocol.resumed),
      Event(DebugProtocol.breakpointResolved, parameters: ["breakpointId", "location"]),
      Event("ScriptProfiler.trackingComplete", parameters: ["timestamp"]),
    ]

    return expectations
  }()

  /// What one session expects, whichever features attach to it. A session installs its bridge once,
  /// so it checks every feature's registrations when it connects.
  static let inspector: InspectorExpectations = {
    var expectations = console

    for event in network.events where !expectations.events.contains(event) {
      expectations.events.append(event)
    }

    expectations.commands += network.commands.filter { !expectations.commands.contains($0) }

    for event in networkControl.events where !expectations.events.contains(event) {
      expectations.events.append(event)
    }

    expectations.commands += networkControl.commands.filter { !expectations.commands.contains($0) }

    for event in debugger.events where !expectations.events.contains(event) {
      expectations.events.append(event)
    }

    expectations.commands += debugger.commands.filter { !expectations.commands.contains($0) }

    return expectations
  }()

  /// The proof plus `Runtime.evaluate`, which the tests that measure large results send.
  static let measurement: InspectorExpectations = {
    var expectations = connectionProof

    expectations.commands.append(
      Command(
        "Runtime.evaluate",
        parameters: [
          Parameter("expression", "string"),
          Parameter("objectGroup", "string", optional: true),
          Parameter("returnByValue", "boolean", optional: true),
        ], reply: ["result", "wasThrown"]))

    return expectations
  }()
}

/// What the frontend reported for one command, or nil when it registers none for the page target.
struct RegisteredCommand: Equatable {
  var parameters: [InspectorExpectations.Parameter]
  var reply: [String]
}

struct RegisteredEvent: Equatable {
  var parameters: [String]
}

struct InspectorRegistrations: Equatable {
  var commands: [String: RegisteredCommand?]
  var events: [String: RegisteredEvent?]
  var registryError: String?

  /// The live signature of each raw command the table admits, or nil when it is not registered for
  /// the page target.
  var raw: [String: String?] = [:]

  /// Each way the frontend's registrations fall short of `expectations`. An empty list means the
  /// connection may report ready.
  func mismatches(against expectations: InspectorExpectations) -> [String] {
    if let registryError { return ["registry: \(registryError)"] }

    var found: [String] = []

    for expected in expectations.commands {
      guard case .some(.some(let registered)) = commands[expected.name] else {
        found.append("command \(expected.name) is not registered for the page target")
        continue
      }

      for parameter in expected.parameters {
        guard let actual = registered.parameters.first(where: { $0.name == parameter.name }) else {
          found.append("\(expected.name) lacks parameter \(parameter.name)")
          continue
        }

        if actual.type != parameter.type {
          found.append(
            "\(expected.name).\(parameter.name) is \(actual.type), expected \(parameter.type)")
        }

        if actual.isOptional != parameter.isOptional {
          found.append(
            "\(expected.name).\(parameter.name) optionality is \(actual.isOptional), expected \(parameter.isOptional)"
          )
        }
      }

      let known = Set(expected.parameters.map(\.name))

      for extra in registered.parameters where !known.contains(extra.name) && !extra.isOptional {
        found.append("\(expected.name) requires unexpected parameter \(extra.name)")
      }

      for field in expected.reply where !registered.reply.contains(field) {
        found.append("\(expected.name) reply lacks \(field)")
      }
    }

    for expected in expectations.events {
      guard case .some(.some(let registered)) = events[expected.name] else {
        found.append("event \(expected.name) is not registered for the page target")
        continue
      }

      for field in expected.parameters where !registered.parameters.contains(field) {
        found.append("\(expected.name) lacks field \(field)")
      }
    }

    return found
  }
}
