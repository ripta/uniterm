import Foundation

/// A file the user chose for a pane that the pane could not load. The pane says it in a banner of
/// its own, beside the warning the status bar keeps as the record.
///
/// A viewer builds it and hands it to the host through `AppletHost.applet(_:loadFailure:)`. The
/// host owns where it shows and how long it stays.
public struct LoadFailureNotice: Equatable, Sendable {
  /// The name of the file that did not load.
  public var fileName: String

  /// Why it did not load, in the words the status line uses.
  public var reason: String

  /// The name of the file the pane still shows, or nil when the pane had nothing open.
  public var keptName: String?

  public init(fileName: String, reason: String, keptName: String?) {
    self.fileName = fileName
    self.reason = reason
    self.keptName = keptName
  }

  /// The failure as the status line words it. The banner and the status bar read the same text.
  public var text: String {
    "\u{201C}\(fileName)\u{201D} could not be opened: \(reason)"
  }

  /// The second line of the banner, or nil when the pane kept nothing.
  public var keptLine: String? {
    keptName.map { "Still showing \($0)." }
  }
}
