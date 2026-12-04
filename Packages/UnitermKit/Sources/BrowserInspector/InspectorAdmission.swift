import Foundation

/// The protocol commands and events of request interception and cache control. No command here is
/// admitted through `send`. The bridge sends each one for a dedicated operation, after it checks
/// the operation's own arguments, and the registration check keeps the set in step with the
/// shipped frontend.
enum ControlProtocol {
  static let setCachingDisabled = "Network.setResourceCachingDisabled"
  static let addInterception = "Network.addInterception"
  static let removeInterception = "Network.removeInterception"
  static let interceptContinue = "Network.interceptContinue"
  static let interceptWithRequest = "Network.interceptWithRequest"
  static let interceptWithResponse = "Network.interceptWithResponse"
  static let interceptRequestWithResponse = "Network.interceptRequestWithResponse"
  static let interceptRequestWithError = "Network.interceptRequestWithError"

  /// Sent by the bridge itself to keep a page's debugger statement from pausing it.
  static let setBreakpointsActive = "Debugger.setBreakpointsActive"

  static let requestIntercepted = "Network.requestIntercepted"
  static let responseIntercepted = "Network.responseIntercepted"

  static let methods = [
    setCachingDisabled, addInterception, removeInterception, interceptContinue,
    interceptWithRequest, interceptWithResponse, interceptRequestWithResponse,
    interceptRequestWithError,
  ]

  /// What the host sees for an interception. Each is a fixed projection the frontend built.
  static let events = [requestIntercepted, responseIntercepted]
}

/// The protocol methods and events the connection lets through.
///
/// A result comes back to the app only after WebKit has routed all of it through the app's own
/// process. No flag on a command bounds that. `Runtime.evaluate`, `Network.getResponseBody`, and
/// `Page.getResourceContent` can return as much as the page holds, so none of them is admitted.
/// A method joins `established` only when its result is bounded by what it is. A stateful method
/// also needs a verified reset on session end.
///
/// The shipped frontend enables its own domains when it connects, Console among them. A command
/// that switches a domain on or off would change the user's inspector, so none is admitted.
public struct InspectorAdmission: Equatable, Sendable {
  let methods: Set<String>?
  let events: Set<String>?

  /// What the connection admits. `Console.getLoggingChannels` returns a short fixed list.
  /// Console messages and uncaught errors arrive as `Console.messageAdded`, since the frontend
  /// enables Console itself. A repeat-count update names no message, so the bridge counts it as a
  /// drop and forwards nothing. The Worker events never reach the host as events. The bridge reads
  /// them to learn which dedicated workers are live.
  ///
  /// The network events are projections the frontend builds, with fixed fields and caps. The
  /// frontend reads the data event for sizes and never forwards it. No Network command is
  /// admitted here. A body is read through the bridge's own transfer, which checks its size before
  /// it sends.
  public static let established = InspectorAdmission(
    methods: ["Console.getLoggingChannels"],
    events: Set(
      ["Console.messageAdded"] + NetworkEvents.all + ControlProtocol.events + DebugProtocol.events))

  /// Any well-formed method and event, for the tests that measure what WebKit does with a large
  /// result. A caller outside this module cannot build it.
  static let measurement = InspectorAdmission(methods: nil, events: nil)

  func admits(method: String) -> Bool {
    guard Self.isWellFormed(method), !method.hasPrefix("Target.") else { return false }

    return methods?.contains(method) ?? true
  }

  func admits(event: String) -> Bool {
    guard Self.isWellFormed(event) else { return false }

    return events?.contains(event) ?? true
  }

  /// A `Domain.name` pair with a capitalized domain and a lowercase first letter in the name.
  static func isWellFormed(_ name: String) -> Bool {
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)

    guard parts.count == 2, let domain = parts.first, let leaf = parts.last,
      let first = domain.first, first.isUppercase, domain.allSatisfy({ $0.isLetter }),
      let leafFirst = leaf.first, leafFirst.isLowercase, leaf.allSatisfy({ $0.isLetter })
    else { return false }

    return true
  }
}
