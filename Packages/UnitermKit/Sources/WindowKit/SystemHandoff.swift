import AppKit

/// Opens another app for an address, and says which app that would be. The router never calls
/// `NSWorkspace` itself, so a test supplies one that launches nothing.
@MainActor
public protocol SystemHandoff: AnyObject {
  /// The name of the app that would open `url`, or nil when no app handles its scheme.
  func applicationName(toOpen url: URL) -> String?

  /// Opens `url` in its app. False when the system could not.
  func open(_ url: URL) -> Bool
}

/// The system's own hand-off.
@MainActor
public final class WorkspaceHandoff: SystemHandoff {
  public init() {}

  public func applicationName(toOpen url: URL) -> String? {
    guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }

    let name = FileManager.default.displayName(atPath: app.path(percentEncoded: false))

    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
  }

  public func open(_ url: URL) -> Bool {
    NSWorkspace.shared.open(url)
  }
}
