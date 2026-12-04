import Foundation
import WebKit

/// The platform an inspector proof was recorded on. A proof counts only for the build it names.
public struct InspectorBuild: Equatable, Sendable {
  public var macOSVersion: String
  public var macOSBuild: String
  public var webKitVersion: String
  public var architecture: String

  public static func current() -> InspectorBuild {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    let bundle = Bundle(for: WKWebView.self)
    let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    let full = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"

    return InspectorBuild(
      macOSVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
      macOSBuild: sysctlString("kern.osversion"),
      webKitVersion: "\(short) (\(full))",
      architecture: sysctlString("hw.machine"))
  }

  private static func sysctlString(_ name: String) -> String {
    var size = 0

    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }

    var bytes = [CChar](repeating: 0, count: size)

    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }

    let text = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }

    return String(decoding: text, as: UTF8.self)
  }
}

/// What one successful connection established, for the record. Every field is measured, not
/// assumed.
public struct InspectorProof: Equatable, Sendable {
  public var build: InspectorBuild
  public var generation: UInt64

  /// No inspector window was showing when the session became ready. A fresh frontend has none at all.
  public var connectedWithoutWindow: Bool
  public var targetID: String
  public var hostProcessID: pid_t
  public var frontendProcessID: pid_t
  public var inspectedProcessID: pid_t?

  /// The frontend's content process is neither the app's process nor the inspected page's.
  public var frontendRunsOutsideHost: Bool
  public var registeredCommands: Int
  public var registeredEvents: Int
}
