import Foundation

/// How a private capability reaches WebKit.
enum PrivateRoute: String, Sendable {
  /// A method of an app-owned view or configuration, called directly.
  case direct

  /// A protocol command carried by the hidden inspector frontend.
  case inspector
}

/// One thing the private module can offer, with everything it needs before it may run. A
/// capability is available only when every item here holds on this build and the compatibility
/// record names a passing result for it.
public enum PrivateCapability: String, CaseIterable, Sendable {
  case resourceLoads
  case userGestureScript
  case deviceScale
  case timezone
  case inspectorConnection
  case consoleEvents
  case networkRead
  case networkControl
  case networkThrottle
  case debugging
  case cssRules
  case profiler
  case heapSnapshot
  case rawProtocol

  /// The name in the browser's capability set, once a command needs it. The names are append-only
  /// and fit a script record's key.
  public var capabilityName: String {
    switch self {
    case .resourceLoads: return "browser/resource-loads"
    case .userGestureScript: return "browser/gesture-script"
    case .deviceScale: return "browser/device-scale"
    case .timezone: return "browser/timezone"
    case .inspectorConnection: return "browser/inspector"
    case .consoleEvents: return "browser/console"
    case .networkRead: return "browser/network-read"
    case .networkControl: return "browser/network-control"
    case .networkThrottle: return "browser/network-throttle"
    case .debugging: return "browser/debugger"
    case .cssRules: return "browser/css-rules"
    case .profiler: return "browser/profiler"
    case .heapSnapshot: return "browser/heap-snapshot"
    case .rawProtocol: return "browser/raw-inspector"
    }
  }

  /// The name that joins the capability set, or nil while no command uses the capability. A
  /// milestone that adds a command sets it here, so the set never lists a capability a script
  /// could trust and then fail to run. The four direct capabilities each have one command.
  public var commandCapabilityName: String? {
    switch self {
    case .resourceLoads, .userGestureScript, .deviceScale, .timezone, .consoleEvents, .networkRead,
      .networkControl, .networkThrottle, .debugging, .cssRules, .profiler, .heapSnapshot,
      .rawProtocol:
      return capabilityName
    default: return nil
    }
  }

  var route: PrivateRoute {
    switch self {
    case .resourceLoads, .userGestureScript, .deviceScale, .timezone: return .direct
    default: return .inspector
    }
  }

  /// The selectors that must exist with their tested encodings.
  var selectors: [PrivateSelector] {
    switch self {
    case .resourceLoads:
      return [.setResourceLoadDelegate] + PrivateSelector.resourceLoadInfo
        + PrivateSelector.frameIdentity
    case .userGestureScript: return [.evaluateWithUserGesture]
    case .deviceScale: return [.setOverrideDeviceScaleFactor]
    case .timezone: return [.setTimeZoneOverride, .timeZoneOverride, .initPoolWithConfiguration]
    default:
      return [.inspector, .processIdentifier, .setDeveloperExtras, .developerExtras]
        + PrivateSelector.inspectorSurface
    }
  }

  /// Private classes that must load, by name.
  var classes: [String] {
    switch self {
    case .resourceLoads: return ["_WKResourceLoadInfo"]
    case .timezone: return ["_WKProcessPoolConfiguration"]
    case .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .networkThrottle,
      .debugging, .cssRules, .profiler, .heapSnapshot, .rawProtocol:
      return ["_WKInspector"]
    default: return []
    }
  }

  /// Other capabilities that must be available first. An inspector command needs the connection.
  var requires: [PrivateCapability] {
    switch self {
    case .consoleEvents, .networkRead, .networkControl, .networkThrottle, .debugging, .cssRules,
      .profiler, .heapSnapshot, .rawProtocol:
      return [.inspectorConnection]
    default: return []
    }
  }

  /// The items a record lists as checked for this capability, in a fixed order. A change here
  /// changes the adapter revision, and a record whose list differs no longer counts. The ingress
  /// is not one of them. A smoke driver cannot prove it, and the probe holds it in code through
  /// `PrivateIngress`.
  var prerequisites: [String] {
    var items = classes.map { "class \($0)" }

    items += selectors.map(\.descriptor)
    items += requires.map { "capability \($0.capabilityName)" }

    return items.sorted()
  }
}

/// Which inspector-backed capabilities may carry page data into the app.
///
/// WebKit routes a whole protocol result through the app's own process before the frontend can
/// slice it, so the host cannot bound that ingress. The public script API has the same property.
/// uniterm bounds what it keeps and forwards instead. A capability joins `relayAllowed` only in
/// the milestone that builds its limits, so each one that is not listed stays unavailable. Bulk
/// results stay off for every capability, since no limit on what the host keeps shrinks what
/// WebKit materializes first.
enum PrivateIngress {
  /// The capabilities whose rings, rate limits, and field caps are built. The connection itself
  /// carries only small admitted methods, and console events are bounded by the bridge's rate
  /// limit, the host's field caps, and the applet's ring. Network control carries one small report
  /// for each held request, which the frontend caps at 64 held and 128 in a burst, and it reads no
  /// bulk result. The debugger carries one small report for each pause, with at most 16 frames, and
  /// the frontend consumes every pause the controller did not cause. Matched CSS rules and a profile
  /// are cut by the frontend before they cross. Raw passthrough keeps a result up to 8 MiB and
  /// forwards it in chunks, holds at most four calls and 32 subscriptions, and puts its events in a
  /// lane and a ring of their own, with a limit on each event. WebKit relays a raw result whole
  /// before any of that applies. Throttling and heap snapshots are never listed. This WebKit has no
  /// throttling command, and a heap snapshot has no size bound before it is sent.
  static let relayAllowed: Set<PrivateCapability> = [
    .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging, .cssRules,
    .profiler, .rawProtocol,
  ]

  /// The capabilities that may read a bulk result, such as a response body. Each has explicit size
  /// limits on what it asks WebKit for, what the host keeps, and what it forwards. A capability
  /// joins only in the milestone that builds those limits. WebKit's relay of the result through
  /// the app is not bounded by any of them, so a limit is checked before the request is sent.
  static let bulkAllowed: Set<PrivateCapability> = [.networkRead, .profiler, .rawProtocol]

  static let reason =
    "WebKit routes a full protocol result through the app's process before the frontend can slice "
    + "it, and no limit on what uniterm keeps for this capability is built yet"
}
