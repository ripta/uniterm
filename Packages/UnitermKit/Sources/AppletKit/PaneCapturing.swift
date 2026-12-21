import AppKit
import SourceAccess

/// What a screenshot shows of an applet.
public enum CaptureTarget: Sendable, Equatable {
  /// The selected tab's content alone, without the applet's tab bar, toolbar, find bar, or
  /// sidebar.
  case tab

  /// The whole applet view, with the applet's own chrome. The host's gutter, focus border,
  /// badges, and exec strip are siblings of the applet view, so neither target holds them.
  case pane

  /// The whole document of a page, past what the viewport shows. Only an applet whose content
  /// scrolls as one page offers it, and says so through `capturesFullPage`.
  case fullPage
}

/// Where the pane is on screen when the capture starts, as the host sees it. An applet captures
/// only the states its own check proved, and refuses the rest with a reason.
public enum CaptureViewState: Sendable, Equatable {
  /// The pane's window is on screen and not minimized. It may be behind another window.
  case showing

  /// The pane's window is minimized to the Dock.
  case minimized

  /// The pane is in no window, or it or an ancestor is hidden.
  case hidden
}

/// Who asks for a capture. A user's command has no grant. A program's call names its grant and the
/// tab it acts for. A program that runs in no tab of the applet, such as an external one, has no
/// source tab, and its tab scope is then only the tabs it opened.
public struct CaptureCaller: Sendable, Equatable {
  public let identity: AppletCaller?

  /// The tab the caller acts for, when it is a program that runs in one of the applet's tabs.
  public let sourceTab: AppletTabID?

  /// What the caller may read of the user's files, which is the scope the viewers' replies and
  /// events use. The user holds no scope, since the user's own capture shows the user's own files.
  /// A program built with none reads nothing, so a caller that forgets to pass one sees no file.
  public let access: ReadAccess?

  public init(
    identity: AppletCaller? = nil, sourceTab: AppletTabID? = nil, access: ReadAccess? = nil
  ) {
    self.identity = identity
    self.sourceTab = sourceTab
    self.access = access
  }

  /// The read scope a capture checks a user's file against, or nil for the user's own command,
  /// which checks none.
  public var readAccess: ReadAccess? {
    identity == nil ? nil : (access ?? ReadAccess.none)
  }

  /// The user's own command.
  public static let user = CaptureCaller()
}

public struct CaptureRequest: Sendable, Equatable {
  public var target: CaptureTarget
  public var caller: CaptureCaller

  /// The tab to capture. Nil names the selected tab, as the user's command does. A tab the applet
  /// does not have is refused with `unknownTab`. A tab it has that is not the selected one is
  /// refused with `unselectedTab`, by an applet that can capture only the selected tab.
  public var tab: AppletTabID?

  public var state: CaptureViewState

  /// Pixels per point. The host passes the window's backing scale.
  public var scale: CGFloat

  public init(
    target: CaptureTarget, caller: CaptureCaller = .user, tab: AppletTabID? = nil,
    state: CaptureViewState = .showing, scale: CGFloat = 2
  ) {
    self.target = target
    self.caller = caller
    self.tab = tab
    self.state = state
    self.scale = scale
  }
}

/// A finished capture. The image is immutable, so it may cross to the thread that encodes it.
public struct CapturedImage: @unchecked Sendable {
  public let image: CGImage

  /// Pixels per point. The PNG records `72 * scale` dots per inch, so it pastes at its on-screen
  /// size.
  public let scale: CGFloat

  /// True when the image holds less than the target's content, because the content passed the pixel
  /// limit. The host tells the user, so a cut image never passes for a plain success.
  public let isClamped: Bool

  public init(image: CGImage, scale: CGFloat, isClamped: Bool = false) {
    self.image = image
    self.scale = scale
    self.isClamped = isClamped
  }
}

/// Why a capture produced no image.
///
/// The raw values are published names that programs switch on. They are append-only. A reason that
/// needs another name gets a new case beside the old one, and `CaptureReason.allCases` is pinned
/// by a test.
public enum CaptureReason: String, Sendable, CaseIterable {
  /// The request names a tab of the applet that is not the selected one, and the applet can
  /// capture only the selected tab.
  case unselectedTab = "unselected-tab"

  /// The pane is hidden or in no window.
  case paneHidden = "pane-hidden"

  /// The pane's window is minimized.
  case windowMinimized = "window-minimized"

  /// The pane has nothing to draw, such as a view of no size.
  case noContent = "no-content"

  /// The image would pass the pixel area limit.
  case tooLarge = "too-large"

  /// The system could not make a bitmap to draw into.
  case renderFailed = "render-failed"

  /// The applet's content for this target is drawn by something the applet's check did not prove,
  /// such as a web view.
  case unsupportedContent = "unsupported-content"

  /// The capture did not finish within its time bound.
  case timedOut = "timed-out"

  /// The user cancelled the pending capture.
  case cancelled = "cancelled"

  /// The page's content process waits for the answer to a dialog, the page's own or another tab's
  /// that shares the process. WebKit's snapshot of a page in that state does not finish until the
  /// dialog is answered. The failure's `block` says which.
  case pageBlocked = "page-blocked"

  /// The map's tiles failed to load, so the image would show a map with its base missing.
  case tilesUnavailable = "tiles-unavailable"

  /// The image would show a tab outside the caller's tab scope: the tabs it opened plus the tab it
  /// acts for.
  case outsideTabScope = "outside-tab-scope"

  /// The request names a tab that the applet does not have, such as one that closed or one of
  /// another pane.
  case unknownTab = "unknown-tab"

  /// The image would show a file of the user's that the caller's read scope does not hold.
  case outsideReadScope = "outside-read-scope"
}

extension CaptureReason {
  /// True for a reason that is decided from the request and the pane's state before anything is
  /// drawn: the caller's scope, the tab, or a state the applet did not prove. A program's refusal
  /// shows nothing to the user. A reason that comes from a capture that ran, such as a time-out or
  /// a bitmap fault, is a failure, and the user is told of it.
  public var isRefusal: Bool {
    switch self {
    case .unselectedTab, .paneHidden, .windowMinimized, .unsupportedContent, .outsideTabScope,
      .unknownTab, .outsideReadScope:
      return true

    case .noContent, .tooLarge, .renderFailed, .timedOut, .cancelled, .pageBlocked,
      .tilesUnavailable:
      return false
    }
  }
}

public struct CaptureFailure: Error, Sendable, Equatable {
  public let reason: CaptureReason

  /// What keeps the page from answering, as the caller may be told it, for `pageBlocked` alone.
  /// Every other reason has none.
  public let block: PageBlock?

  /// What keeps the page from answering, as the user may be told it. It differs from `block` only
  /// for a program's capture, when the waiting tab is one the program may not name. The notice the
  /// user reads of a program's failure names what the user may read, and the program's own reply
  /// names what the program may.
  public let userBlock: PageBlock?

  /// A failure for `reason`. A page that is blocked with nothing more said waits on its own dialog.
  public init(_ reason: CaptureReason) {
    self.reason = reason
    self.block = reason == .pageBlocked ? .ownDialog : nil
    self.userBlock = block
  }

  /// A page that cannot answer, which the caller's message names as `block` says and the user's as
  /// `user` says. The applet decides both at once, so the two never describe different moments. A
  /// failure with no `user` tells the user what it tells the caller.
  public init(pageBlocked block: PageBlock, user: PageBlock? = nil) {
    self.reason = .pageBlocked
    self.block = block
    self.userBlock = user ?? block
  }

  /// What the user reads after the pane's name, ending in a full stop.
  public var message: String {
    switch reason {
    case .unselectedTab: return "that tab is not the selected one."
    case .paneHidden: return "the pane is hidden."
    case .windowMinimized: return "the window is minimized."
    case .noContent: return "the pane has nothing to show yet."
    case .tooLarge: return "the image would be too large."
    case .renderFailed: return "the image could not be drawn."
    case .unsupportedContent: return "the pane's content cannot be captured that way."
    case .timedOut: return "it did not finish in time."
    case .cancelled: return "it was cancelled."
    case .pageBlocked: return Self.message(for: block ?? .ownDialog)
    case .tilesUnavailable: return "the map could not load its tiles."
    case .outsideTabScope: return "the image would show a tab the caller does not own."
    case .unknownTab: return "the pane has no such tab."
    case .outsideReadScope: return "the image would show a file the caller may not read."
    }
  }

  /// What the user reads of the failure after the pane's name. It is `message` for every failure
  /// but a blocked page that the caller may hear less of than the user.
  public var userMessage: String {
    guard reason == .pageBlocked, let userBlock else { return message }

    return Self.message(for: userBlock)
  }

  /// A page under its own dialog keeps the words it always had. A page that waits on another tab's
  /// dialog is sent to that tab, since nothing on the page itself can be answered.
  private static func message(for block: PageBlock) -> String {
    switch block {
    case .ownDialog: return "the page is waiting for an answer to its dialog."
    case .tab, .otherPane: return block.reason + ". Answer it there."
    }
  }
}

public typealias CaptureResult = Result<CapturedImage, CaptureFailure>

/// An applet that can capture its own content as an image. It is optional, and the host finds it
/// with `as?`. An applet that does not adopt it has no screenshot command.
///
/// The capture starts on the main thread and may finish later on it, as WebKit's snapshot does.
/// The applet calls `completion` once. The host drops a second call and any call after the time
/// bound or a cancel.
///
/// A capture never reads the screen, so it needs no Screen Recording permission. An applet draws
/// its own views, and a view that draws through another layer, such as a web view or a Metal
/// surface, is captured by a route the applet proved.
@MainActor
public protocol PaneCapturing: Applet {
  /// True when the applet takes the `fullPage` target. It decides whether the host offers the two
  /// full page commands for the pane.
  var capturesFullPage: Bool { get }

  func capture(_ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void)
}

extension PaneCapturing {
  public var capturesFullPage: Bool { false }
}

extension CaptureRequest {
  /// The refusal for a request the applet's tabs and the pane's state rule out, or nil when the
  /// applet may go on. An applet whose check proved only a showing pane calls it first. A full page
  /// request that the applet does not take is refused as unsupported content. A named tab that is
  /// not among `tabs` is refused as unknown, and one that is among them but not selected is refused
  /// as unselected.
  @MainActor
  public func refusal(tabs: AppletTabList, takesFullPage: Bool = false) -> CaptureFailure? {
    if target == .fullPage, !takesFullPage { return CaptureFailure(.unsupportedContent) }

    if let tab {
      if !tabs.contains(tab) { return CaptureFailure(.unknownTab) }
      if tab != tabs.selected { return CaptureFailure(.unselectedTab) }
    }

    switch state {
    case .showing: return nil
    case .minimized: return CaptureFailure(.windowMinimized)
    case .hidden: return CaptureFailure(.paneHidden)
    }
  }
}

/// An applet that knows who owns its tabs, and so which of them a program's capture may show. The
/// applet owns the rule, since only it knows its tabs' owners. A capture applies it before it draws.
@MainActor
public protocol TabScoping: Applet {
  /// The tabs a program may capture: the tabs it owns, plus the tab it acts for. An applet that
  /// counts as one tab, such as the REPL, answers that tab for every caller.
  func tabScope(of caller: CaptureCaller) -> Set<AppletTabID>
}

extension CaptureRequest {
  /// The refusal for a program's request that would show a tab outside `scope`, or nil. `shown` is
  /// every tab the image holds the content or the title of. A user's request has no scope.
  public func scopeRefusal(shown: [AppletTabID], scope: Set<AppletTabID>) -> CaptureFailure? {
    guard caller.identity != nil else { return nil }

    return shown.allSatisfy(scope.contains) ? nil : CaptureFailure(.outsideTabScope)
  }
}

extension UserFileSourcing {
  /// The refusal for a program whose read scope does not hold the file of the tab the request
  /// shows, or nil. A tab capture shows the tab it names, or the selected one. A pane capture shows
  /// the selected tab's content, and its bar's titles are blanked by `titlesToBlank`. The user's
  /// own capture and a pane that shows no file of the user's are never refused. It asks the
  /// predicate the viewers' replies ask, so a capture and a reply agree on what a caller may see.
  public func readRefusal(for request: CaptureRequest) -> CaptureFailure? {
    guard let access = request.caller.readAccess else { return nil }

    let shown = request.tab ?? publishedTabs.selected

    return mayShow(access, tab: shown) ? nil : CaptureFailure(.outsideReadScope)
  }

  /// Draws `render` with the tab bar's titles blank for every tab the request's caller may not
  /// read. Every capture of an applet that adopts `UserFileSourcing` wraps the render of its view
  /// in it, so the image never carries a name the program's read scope withholds.
  public func renderingCapture<T>(_ request: CaptureRequest, _ render: () -> T) -> T {
    guard let bar = captureTabBar else { return render() }

    return bar.rendering(blankingTitlesOf: titlesToBlank(for: request), render)
  }

  /// The tabs whose titles a capture of this request must draw blank: every tab whose file the
  /// program's read scope does not hold. Empty for the user's own capture.
  public func titlesToBlank(for request: CaptureRequest) -> Set<AppletTabID> {
    guard let access = request.caller.readAccess else { return [] }

    return Set(publishedTabs.all.map(\.id).filter { !mayShow(access, tab: $0) })
  }
}
