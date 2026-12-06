import Foundation

/// What the user gave a pane that the pane did not show: a chosen file that did not load, or a
/// drop the pane refused whole. The pane says it in a banner of its own, beside the warning the
/// status bar keeps as the record.
///
/// A viewer builds it and hands it to the host through `AppletHost.applet(_:loadFailure:)`. The
/// host owns where it shows and how long it stays.
public struct LoadFailureNotice: Equatable, Sendable {
  public enum Cause: Equatable, Sendable {
    /// One file did not load. It carries the file's name, and why in the words the status line
    /// uses.
    case failed(fileName: String, reason: String)

    /// The pane refused a drop before loading any of it, as it does for several files at once. It
    /// carries the whole sentence the status line shows.
    case refused(String)
  }

  public var cause: Cause

  /// The name of the file the pane still shows, or nil when the pane had nothing open.
  public var keptName: String?

  public init(fileName: String, reason: String, keptName: String?) {
    cause = .failed(fileName: fileName, reason: reason)
    self.keptName = keptName
  }

  public init(refusing text: String, keptName: String?) {
    cause = .refused(text)
    self.keptName = keptName
  }

  /// The notice as the status line words it. The banner and the status bar read the same text.
  public var text: String {
    switch cause {
    case .failed(let fileName, let reason):
      return "\u{201C}\(fileName)\u{201D} could not be opened: \(reason)"

    case .refused(let text):
      return text
    }
  }

  /// The second line of the banner, or nil when the pane kept nothing.
  public var keptLine: String? {
    keptName.map { "Still showing \($0)." }
  }
}
