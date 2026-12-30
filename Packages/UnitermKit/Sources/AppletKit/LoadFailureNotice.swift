import Foundation

/// What the pane must tell the user about something they did not see happen: a page dialog uniterm
/// dismissed for the user, or a tab it rebuilt. The pane says it in a banner of its own, beside the
/// warning the status bar keeps as the record.
///
/// An applet builds it and hands it to the host through `AppletHost.applet(_:loadFailure:)`. The
/// host owns where it shows and how long it stays.
public struct LoadFailureNotice: Equatable, Sendable {
  public enum Cause: Equatable, Sendable {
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

  public init(dismissingDialogIn tabName: String) {
    cause = .dialogDismissed(tabName: tabName)
  }

  public init(rebuilding tabName: String) {
    cause = .tabRebuilt(tabName: tabName)
  }

  /// The notice as the status line words it. The banner and the status bar read the same text.
  public var text: String {
    switch cause {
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
}
