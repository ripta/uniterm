import Foundation

/// The protocol commands and events of the debugger, the profiler, and the matched CSS rules. No
/// command here is admitted through `send`. The bridge sends each one for a dedicated operation,
/// after it checks the operation's own arguments, and the registration check keeps the set in step
/// with the shipped frontend. The frontend consumes every `Debugger` event, so it never sees a
/// pause, and the host receives only the projections the bridge builds.
enum DebugProtocol {
  static let setBreakpointByUrl = "Debugger.setBreakpointByUrl"
  static let removeBreakpoint = "Debugger.removeBreakpoint"
  static let pause = "Debugger.pause"
  static let resume = "Debugger.resume"
  static let stepOver = "Debugger.stepOver"
  static let stepInto = "Debugger.stepInto"
  static let stepOut = "Debugger.stepOut"
  static let setPauseOnExceptions = "Debugger.setPauseOnExceptions"
  static let evaluateOnCallFrame = "Debugger.evaluateOnCallFrame"
  static let matchedStyles = "CSS.getMatchedStylesForNode"
  static let startTracking = "ScriptProfiler.startTracking"
  static let stopTracking = "ScriptProfiler.stopTracking"
  static let querySelector = "DOM.querySelector"

  static let paused = "Debugger.paused"
  static let resumed = "Debugger.resumed"
  static let breakpointResolved = "Debugger.breakpointResolved"

  /// The commands a host operation may name, each answered under that command's schema.
  static let methods = [
    setBreakpointByUrl, removeBreakpoint, pause, resume, stepOver, stepInto, stepOut,
    setPauseOnExceptions, evaluateOnCallFrame, matchedStyles, startTracking, stopTracking,
    ControlProtocol.setBreakpointsActive,
  ]

  /// What the host sees. Each is a fixed projection the frontend built.
  static let events = [paused, resumed, breakpointResolved]

  /// What the frontend consumes without forwarding, because a controller never reads it raw.
  static let profilerEvents = [
    "ScriptProfiler.trackingStart", "ScriptProfiler.trackingUpdate",
    "ScriptProfiler.trackingComplete",
  ]
}

/// A step the controller asks for.
public enum DebugStep: String, CaseIterable, Equatable, Sendable {
  case over
  case into
  case out

  var method: String {
    switch self {
    case .over: return DebugProtocol.stepOver
    case .into: return DebugProtocol.stepInto
    case .out: return DebugProtocol.stepOut
    }
  }
}

/// When a pause on an exception happens.
public enum DebugExceptions: String, CaseIterable, Equatable, Sendable {
  case none
  case uncaught
  case all
}
