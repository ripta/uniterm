import Foundation

/// Why closing one tab asks first, in a sentence that names the tab. An applet builds one for each
/// tab that would lose something. Unsaved work joins here when an applet can report it per tab.
public struct AppletTabCloseReason: Sendable, Equatable {
  public let tab: AppletTabID
  public let sentence: String

  public init(tab: AppletTabID, sentence: String) {
    self.tab = tab
    self.sentence = sentence
  }
}

/// What every applet shares about closing a set of tabs.
public enum AppletTabClosing {
  /// What an applet tells the user when a close finds its one question already up.
  public static let questionPendingNotice =
    "A question about closing a tab is already open. Answer it first."

  /// The most reasons one question lists. The rest are counted.
  public static let listedReasonLimit = 8

  /// The one question for closing `count` tabs, or nil when no tab would lose anything. Every
  /// reason is listed in tab order, and a close of one tab keeps the wording of a single close.
  public static func confirmation(for reasons: [AppletTabCloseReason], closing count: Int)
    -> AppletConfirmation?
  {
    guard !reasons.isEmpty else { return nil }

    var sentences = reasons.prefix(listedReasonLimit).map(\.sentence)

    if reasons.count > listedReasonLimit {
      sentences.append("\(reasons.count - listedReasonLimit) more tabs would lose work too.")
    }

    return AppletConfirmation(
      title: count == 1 ? "Close this tab?" : "Close \(count) tabs?",
      detail: sentences.joined(separator: " "),
      confirmTitle: count == 1 ? "Close Tab" : "Close Tabs",
      cancelTitle: "Cancel", namesItsAsker: true)
  }

  /// The tabs of `all` that a close of `ids` removes, as indexes in descending order. Closing from
  /// the right keeps each tab's recorded index right for reopening, and leaves the selection where
  /// the close button leaves it.
  public static func closingIndexes<Tab>(
    of ids: [AppletTabID], among all: [Tab], id: (Tab) -> AppletTabID
  ) -> [Int] {
    let wanted = Set(ids)
    return all.indices.filter { wanted.contains(id(all[$0])) }.reversed()
  }
}
