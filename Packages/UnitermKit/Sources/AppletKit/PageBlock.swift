/// What keeps a page from answering, as much of it as the caller may be told. A page waits while its
/// content process serves a dialog that waits for the user, its own or another tab's. The browser
/// decides it, and a capture's failure carries it, so every caller reads the same words.
public enum PageBlock: Sendable, Equatable {
  /// The page waits in a dialog of its own.
  case ownDialog

  /// The page shares its process with a tab whose dialog waits, named by its title.
  case tab(String)

  /// The page shares its process with a tab in another pane, which this caller may not name.
  case otherPane

  /// Says what keeps the page from answering, as the start of a sentence.
  public var reason: String {
    switch self {
    case .ownDialog: return "the page waits on its own dialog"
    case .tab(let title): return "the page waits on a dialog in the tab \u{201C}\(title)\u{201D}"
    case .otherPane: return "the page waits on a dialog in a tab in another pane"
    }
  }
}
