import Foundation

/// What the pane must tell the user about something they did not see happen: a chosen file that
/// did not load, a drop the pane refused whole, or a page dialog uniterm dismissed for the user. The
/// pane says it in a banner of its own, beside the warning the status bar keeps as the record.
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

    /// uniterm dismissed a page dialog the user had not answered. A page in fullscreen shared the
    /// dialog's content process, and it could neither answer nor leave while the dialog waited. It
    /// carries the name of the tab whose dialog it was.
    case dialogDismissed(tabName: String)

    /// uniterm rebuilt a tab whose run had ended while its dialog waited, as the user's answer would
    /// have rebuilt it, instead of dismissing the dialog. A page in fullscreen shared the tab's
    /// process, and the rebuild ended that page too. It carries the name of the rebuilt tab.
    case tabRebuilt(tabName: String)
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

  public init(dismissingDialogIn tabName: String) {
    cause = .dialogDismissed(tabName: tabName)
    keptName = nil
  }

  public init(rebuilding tabName: String) {
    cause = .tabRebuilt(tabName: tabName)
    keptName = nil
  }

  /// The notice as the status line words it. The banner and the status bar read the same text.
  public var text: String {
    switch cause {
    case .failed(let fileName, let reason):
      return "\u{201C}\(fileName)\u{201D} could not be opened: \(reason)"

    case .refused(let text):
      return text

    case .dialogDismissed(let tabName):
      return
        "uniterm dismissed the dialog in the tab \u{201C}\(tabName)\u{201D}. A page in fullscreen "
        + "shares that tab's process and cannot answer while the dialog waits."

    case .tabRebuilt(let tabName):
      return
        "uniterm rebuilt the tab \u{201C}\(tabName)\u{201D}, whose run had ended while its dialog waited. "
        + "A page in fullscreen shared that tab's process, and that page ended too."
    }
  }

  /// Whether the banner offers to choose another file, which only a file the user gave the pane
  /// calls for.
  public var offersAnotherFile: Bool {
    switch cause {
    case .failed, .refused: return true
    case .dialogDismissed, .tabRebuilt: return false
    }
  }

  /// The second line of the banner, or nil when the pane kept nothing.
  public var keptLine: String? {
    keptName.map { "Still showing \($0)." }
  }
}
