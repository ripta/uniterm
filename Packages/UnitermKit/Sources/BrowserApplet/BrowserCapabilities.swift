import AppletKit
import BrowserInspector

/// The capabilities this build of the browser implements, by name. Each name is namespaced by applet
/// type and named for a feature, never for a permission. Names are append-only. A name never
/// changes meaning, a dropped feature leaves the set, and a rename adds one name and drops the
/// other.
///
/// The set lists only what this build can do now, since a script that trusts the reply sends the
/// command next. Each milestone that builds a feature adds its names. Every name must fit a script
/// record's key, which holds at most 32 printable ASCII bytes, and the whole set stays inside the
/// most fields a record holds.
public enum BrowserCapabilities {
  /// The set the browser reports. A name joins it in the milestone whose command makes it work.
  public static let shipped = AppletCapabilitySet([
    "browser/events", "browser/frames", "browser/run-script", "browser/inject-script",
    "browser/dialogs", "browser/pdf", "browser/find", "browser/page-settings",
    "browser/cookie-store", "browser/pointer-input", "browser/key-input", "browser/save-tabs",
  ])

  /// The set a running app reports: the shipped names plus each private capability that is
  /// available on this build and has a command. The startup probe decides, from local names, type
  /// encodings, and the bundled compatibility record. It never starts an inspector or waits on
  /// WebKit, so reading it costs milliseconds and it never changes while the app runs. A command
  /// that declares a private capability outside this set is refused as `unsupported-capability`.
  public static let live = set(adding: PrivateCapabilityReport.current)

  /// The shipped set with the names a probe report adds.
  public static func set(adding report: PrivateCapabilityReport) -> AppletCapabilitySet {
    AppletCapabilitySet(shipped.names.union(report.commandNames()))
  }
}
