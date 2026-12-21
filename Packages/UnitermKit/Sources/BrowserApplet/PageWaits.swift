import AppKit
import WebKit

/// Which pages cannot answer because their content process waits on a page dialog.
///
/// While a page waits in an alert, a confirmation, or a prompt, the content process that runs it
/// answers nothing else until the user does. An accessibility query that reaches a web view of that
/// process never returns, and neither does a snapshot of the whole app. So a page whose process
/// serves a waiting dialog leaves the accessibility tree and never takes the keyboard. A page under
/// its own dialog is one case of that, and so is a pop-up whose opener waits in another tab.
///
/// The live dialog lists are held weakly, and which tabs wait is read from their pending dialogs at
/// each call. Nothing here keeps a copy of dialog state, so nothing can go stale. Each list
/// announces a change as a dialog starts or ends, and every browser pane then checks its page again.
@MainActor
enum PageWaits {
  private static let lists = NSHashTable<PageDialogs>.weakObjects()
  private static let listeners = NSHashTable<AnyObject>.weakObjects()

  static func add(_ list: PageDialogs) {
    lists.add(list)
  }

  static func listen(_ listener: any PageWaitListener) {
    listeners.add(listener)
  }

  /// Every tab, in any pane, with a dialog that waits for the user.
  static var waitingTabs: [BrowserTab] {
    lists.allObjects.flatMap { $0.pending.compactMap(\.tab) }
  }

  /// Tells every browser pane that a dialog started or ended.
  static func changed() {
    for case let listener as any PageWaitListener in listeners.allObjects {
      listener.pageWaitsChanged()
    }
  }

  /// The tab whose dialog keeps `tab`'s page from answering, or nil when the page answers. A tab
  /// with a dialog of its own answers with itself.
  ///
  /// Two pages share a process when WebKit reports the same id for both. When either id is unknown,
  /// as on a macOS that does not report it, two tabs count as sharing one when they are in one
  /// opener chain, whichever way and however many hops apart. A chain that a closed tab broke counts
  /// as two chains, since `opener` is weak.
  static func tab(keeping tab: BrowserTab) -> BrowserTab? {
    let waiting = waitingTabs

    guard !waiting.isEmpty else { return nil }

    if waiting.contains(where: { $0 === tab }) { return tab }

    guard tab.isMaterialized else { return nil }

    let process = tab.contentProcessID
    let root = tab.openerRoot

    return waiting.first { other in
      if let process, let otherProcess = other.contentProcessID { return process == otherProcess }

      return other.openerRoot === root
    }
  }
}

/// What keeps a page from answering, as much of it as the caller may be told. See
/// `BrowserApplet.pageBlock(of:for:)`.
enum PageBlock: Equatable {
  /// The page waits in a dialog of its own.
  case ownDialog

  /// The page shares its process with a tab whose dialog waits, named by its title.
  case tab(String)

  /// The page shares its process with a tab in another pane, which this caller may not name.
  case otherPane

  /// Says what keeps the page from answering, as the start of a sentence.
  var reason: String {
    switch self {
    case .ownDialog: return "the page waits on its own dialog"
    case .tab(let title): return "the page waits on a dialog in the tab \u{201C}\(title)\u{201D}"
    case .otherPane: return "the page waits on a dialog in a tab in another pane"
    }
  }
}

/// A browser pane that checks its page again when a dialog in any pane starts or ends.
@MainActor
protocol PageWaitListener: AnyObject {
  func pageWaitsChanged()
}

extension BrowserTab {
  /// The id of the content process that runs the tab's page, or nil when the tab has no web view,
  /// the view has no process yet, or this macOS does not report it.
  var contentProcessID: pid_t? {
    current.flatMap { hangPolicy.process.identifier(of: $0) }
  }

  /// The first tab of the opener chain this tab is in.
  var openerRoot: BrowserTab {
    var root = self

    while let up = root.opener { root = up }

    return root
  }
}
