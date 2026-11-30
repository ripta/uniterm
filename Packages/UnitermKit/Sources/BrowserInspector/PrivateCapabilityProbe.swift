import Foundation
import WebKit

/// Why a private capability is off, in words a script's error can carry.
public enum PrivateUnavailableReason: Equatable, Sendable, CustomStringConvertible {
  case ingress(String)
  case classMissing(String)
  case selectorProblem(String)
  case recordUnreadable(String)
  case unknownBuild(String)
  case staleRevision(recorded: [String], current: String)
  case noResult
  case notPassed(String)
  case prerequisitesChanged
  case dependsOn(String)

  public var description: String {
    switch self {
    case .ingress(let why): return "the route cannot bound what it brings into the app: \(why)"
    case .classMissing(let name): return "the private class \(name) is missing"
    case .selectorProblem(let why): return why
    case .recordUnreadable(let why): return "no compatibility record: \(why)"
    case .unknownBuild(let build): return "the smoke tests recorded no pass for \(build)"
    case .staleRevision(let recorded, let current):
      return "the record covers adapter revision \(recorded.joined(separator: ", ")) "
        + "and this build ships \(current)"
    case .noResult: return "the record has no result for this capability"
    case .notPassed(let why): return "the record's result is \(why)"
    case .prerequisitesChanged:
      return "the record checked other prerequisites than this build needs"
    case .dependsOn(let name): return "it needs \(name), which is unavailable"
    }
  }
}

public enum PrivateAvailability: Equatable, Sendable {
  case available
  case unavailable(PrivateUnavailableReason)
}

/// What the startup probe found for every private capability. It is a value, computed once.
public struct PrivateCapabilityReport: Equatable, Sendable {
  let results: [PrivateCapability: PrivateAvailability]

  init(results: [PrivateCapability: PrivateAvailability]) { self.results = results }

  /// A report that lists exactly `available`, and gives every other capability no result. A host
  /// that cannot read the compatibility record, such as a test of the applet's commands, supplies
  /// one in place of the probe's.
  public init(available: Set<PrivateCapability>) {
    var results: [PrivateCapability: PrivateAvailability] = [:]

    for capability in available { results[capability] = .available }

    self.init(results: results)
  }

  public func availability(of capability: PrivateCapability) -> PrivateAvailability {
    results[capability] ?? .unavailable(.noResult)
  }

  public func isAvailable(_ capability: PrivateCapability) -> Bool {
    availability(of: capability) == .available
  }

  /// The capabilities that are available.
  public var available: [PrivateCapability] {
    PrivateCapability.allCases.filter(isAvailable)
  }

  /// The names that join the browser's capability set. A capability is listed only when it is
  /// available and a command needs it. `named` says which name a command needs, and a test
  /// supplies its own to stand in for a milestone that adds one.
  public func commandNames(
    named: (PrivateCapability) -> String? = { $0.commandCapabilityName }
  ) -> Set<String> {
    Set(available.compactMap(named))
  }

  /// The report for this process, computed once. Reading it never starts an inspector, creates a
  /// view, or waits on WebKit.
  public static let current: PrivateCapabilityReport = PrivateCapabilityProbe.live().report()
}

/// A token that only the probe mints, and only when the inspector connection is available. The
/// public connection entry takes one, so no caller can open a hidden inspector on a build or a
/// route the probe has not cleared.
public struct InspectorSupport: Sendable {
  fileprivate init() {}
}

/// The structured error a private call returns when its capability is off or the call failed in a
/// way the module can recover from. It names the capability. A native trap inside a private method
/// is outside it, as the boundary's decision states.
public struct PrivateCapabilityError: Error, Equatable, Sendable, CustomStringConvertible {
  public var capability: PrivateCapability
  public var reason: String

  public var description: String { "\(capability.capabilityName) is unavailable: \(reason)" }
}

/// Runs a private call only when its capability is available, and turns a recoverable failure into
/// an error that names the capability.
public struct PrivateCapabilityGate: Sendable {
  let report: PrivateCapabilityReport

  public init(report: PrivateCapabilityReport = .current) { self.report = report }

  public func run<Result>(_ capability: PrivateCapability, _ body: () throws -> Result) throws
    -> Result
  {
    if case .unavailable(let reason) = report.availability(of: capability) {
      throw PrivateCapabilityError(capability: capability, reason: reason.description)
    }

    do {
      return try body()
    } catch let error as InspectorError {
      throw PrivateCapabilityError(capability: capability, reason: error.description)
    }
  }
}

/// Decides which private capabilities this build may use. It does lookups only. It creates no web
/// view, starts no inspector, and waits on nothing, so it runs in milliseconds at startup and in
/// the unit tests.
struct PrivateCapabilityProbe {
  var build: WebKitCompatibilityRecord.Tuple
  var revision: String
  var record: Result<WebKitCompatibilityRecord, WebKitCompatibilityRecord.Failure>
  var relayAllowed: Set<PrivateCapability>
  var classNamed: (String) -> AnyClass?

  static func live() -> PrivateCapabilityProbe {
    // WebKit loads its classes lazily. Naming one loads the framework before the lookups run.
    _ = WKWebView.self

    return PrivateCapabilityProbe(
      build: .current(), revision: AdapterRevision.current,
      record: WebKitCompatibilityRecord.bundled(),
      relayAllowed: PrivateIngress.relayAllowed, classNamed: { NSClassFromString($0) })
  }

  func report() -> PrivateCapabilityReport {
    var results: [PrivateCapability: PrivateAvailability] = [:]

    for capability in PrivateCapability.allCases {
      results[capability] = availability(of: capability)
    }

    for capability in PrivateCapability.allCases {
      for needed in capability.requires where results[needed] != .available {
        if results[capability] == .available {
          results[capability] = .unavailable(.dependsOn(needed.capabilityName))
        }
      }
    }

    return PrivateCapabilityReport(results: results)
  }

  /// The token for the hidden inspector, or nil while the connection is unavailable.
  func inspectorSupport() -> InspectorSupport? {
    report().isAvailable(.inspectorConnection) ? InspectorSupport() : nil
  }

  private func availability(of capability: PrivateCapability) -> PrivateAvailability {
    if capability.route == .inspector, !relayAllowed.contains(capability) {
      return .unavailable(.ingress(PrivateIngress.reason))
    }

    if let problem = localProblem(of: capability) { return .unavailable(problem) }

    switch record {
    case .failure(let failure):
      return .unavailable(.recordUnreadable(failure.description))

    case .success(let record):
      return recordedAvailability(of: capability, in: record)
    }
  }

  /// Checks that each private class loads and each selector has its tested encoding.
  private func localProblem(of capability: PrivateCapability) -> PrivateUnavailableReason? {
    for name in capability.classes where classNamed(name) == nil { return .classMissing(name) }

    for selector in capability.selectors {
      guard let owner = classNamed(selector.owner) else { return .classMissing(selector.owner) }

      do { try PrivateWebKit.check(selector, in: owner) } catch let error as InspectorError {
        return .selectorProblem(error.description)
      } catch { return .selectorProblem(String(describing: error)) }
    }

    return nil
  }

  private func recordedAvailability(
    of capability: PrivateCapability, in record: WebKitCompatibilityRecord
  ) -> PrivateAvailability {
    let sameBuild = record.entries.filter { $0.matchesBuild(build) }

    guard !sameBuild.isEmpty else {
      return .unavailable(
        .unknownBuild("\(build.macOSBuild), WebKit \(build.webKitVersion), \(build.architecture)"))
    }

    guard let entry = sameBuild.first(where: { $0.adapterRevision == revision }) else {
      return .unavailable(
        .staleRevision(recorded: sameBuild.map(\.adapterRevision), current: revision))
    }

    guard let result = entry.capabilities[capability.capabilityName] else {
      return .unavailable(.noResult)
    }

    guard result.outcome == .pass else {
      return .unavailable(.notPassed("\(result.outcome.rawValue): \(result.detail)"))
    }

    guard result.prerequisites == capability.prerequisites else {
      return .unavailable(.prerequisitesChanged)
    }

    return .available
  }
}
