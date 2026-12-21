import AppKit
import AppletKit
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
/// announces a change as a dialog starts or ends. Every browser pane then checks its page again, and
/// so does every closed page still in fullscreen.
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

  /// Tells every browser pane, and every closed page still in fullscreen, that a dialog started or
  /// ended.
  static func changed() {
    for case let listener as any PageWaitListener in listeners.allObjects {
      listener.pageWaitsChanged()
    }

    FullscreenWatches.pageWaitsChanged()
  }

  /// The tab whose dialog keeps `tab`'s page from answering, or nil when the page answers. A tab
  /// with a dialog of its own answers with itself.
  ///
  /// Two pages share a process when WebKit reports the same id for both. When either id is unknown,
  /// as on a macOS that does not report it, two tabs count as sharing one when they are in one
  /// opener chain, whichever way and however many hops apart. A chain that a closed tab broke counts
  /// as two chains, since `opener` is weak.
  static func tab(keeping tab: BrowserTab) -> BrowserTab? {
    tabs(keeping: tab).first
  }

  /// Every tab whose dialog keeps `tab`'s page from answering, by the rule of `tab(keeping:)`. A tab
  /// with a dialog of its own answers with itself alone.
  static func tabs(keeping tab: BrowserTab) -> [BrowserTab] {
    let waiting = waitingTabs

    guard !waiting.isEmpty else { return [] }

    if waiting.contains(where: { $0 === tab }) { return [tab] }

    guard tab.isMaterialized else { return [] }

    let process = tab.contentProcessID
    let root = tab.openerRoot
    var found: [BrowserTab] = []

    for other in waiting where !found.contains(where: { $0 === other }) {
      let shares: Bool

      if let process, let otherProcess = other.contentProcessID {
        shares = process == otherProcess
      } else {
        shares = other.openerRoot === root
      }

      if shares { found.append(other) }
    }

    return found
  }

  /// Every tab with a dialog that waits in the content process `pid`. A page that no tab holds any
  /// more, such as a closed tab's page in WebKit's fullscreen window, is known by its process alone.
  static func tabs(waitingIn pid: pid_t) -> [BrowserTab] {
    var found: [BrowserTab] = []

    for tab in waitingTabs
    where tab.contentProcessID == pid && !found.contains(where: { $0 === tab }) {
      found.append(tab)
    }

    return found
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
