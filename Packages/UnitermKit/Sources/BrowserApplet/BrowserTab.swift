import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import OSLog
import StatusKit
import WebKit

/// One input command of a program, and whose budget a window it opens spends.
///
/// The browser's own gates treat a program's input as the user's. The budget does not, so the
/// command's source is carried from the command to any window the page opens in answer to it. The
/// source is nil when the command named none. The host's gate refuses such a spend, so a caller
/// that forgets its source cannot pass unbudgeted.
///
/// A command spends one turn however many windows it opens, so the input remembers that it paid.
@MainActor
final class ProgramInput {
  let source: ProgramBudgetSource?

  /// When the call gave the page its activation. Activation lasts a few seconds, so a page that asks
  /// for fullscreen long after is answering nothing of this program's.
  let markedAt: Date

  /// True once a window this input opened spent its turn.
  var paid = false

  init(source: ProgramBudgetSource?, at markedAt: Date = Date()) {
    self.source = source
    self.markedAt = markedAt
  }
}

/// Which call runs a controller's script. The route decides whether the page sees a user's
/// activation, so the public one names the program that activation is for.
enum ScriptRoute {
  /// The private evaluate, which gives the page no activation.
  case privateCall(PrivateCapabilityGate)

  /// WebKit's public call, which gives the page activation. The source is nil when the command
  /// named none, and the host's gate then refuses to charge what the page opens.
  case publicCall(activationFor: ProgramBudgetSource?)
}

/// What a tab tells its applet. The applet turns each into a notice, a refresh, or both.
@MainActor
protocol BrowserTabDelegate: AnyObject {
  /// The page, its title, its loading state, or the history changed.
  func tabDidChange(_ tab: BrowserTab)

  /// The tab's saved record changed, and its encoded record is rebuilt. The tab calls it from the
  /// record's setter, before it reports any change of state for the same event.
  func tabRecordDidChange(_ tab: BrowserTab)

  /// A controller's raw session on the tab began, produced a record, or ended.
  func tab(_ tab: BrowserTab, raw notice: RawNotice)

  /// Something the user should hear about, such as a refused navigation or a failed load.
  func tab(_ tab: BrowserTab, notice level: StatusLevel, text: String)

  /// Asks the user a question for the tab. Nothing in the tab waits on it except the one
  /// navigation that raised it.
  func tab(_ tab: BrowserTab, confirm request: AppletConfirmation) async -> Bool

  /// The user pressed a history button on the mouse over the tab's page.
  func tab(_ tab: BrowserTab, historyButton: BrowserWebView.HistoryButton)

  /// The tab put an explanation in its pane. The history records it, and the status bar stays
  /// quiet, since the pane already says it.
  func tab(_ tab: BrowserTab, explained text: String)

  /// The user followed a link to an address that names another app.
  func tab(_ tab: BrowserTab, handOff url: URL)

  /// The user Cmd-clicked a web link, and WebKit delivered it as a navigation. The applet opens it
  /// as a new tab in the same pane.
  func tab(_ tab: BrowserTab, openInNewTab url: URL)

  /// A page asked for a new window. The applet answers with the tab it built from `configuration`,
  /// or nil to refuse. WebKit needs the web view back before this returns. `byUser` is true when
  /// a click on a link, or the user's choice from the context menu, asked for it. `program` is set
  /// when the tab's latest input was a program's and not the user's own, so the applet can spend
  /// the program's budget for the tab.
  func tab(
    _ tab: BrowserTab, openWindowWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, byUser: Bool, program: ProgramInput?
  ) -> BrowserTab?

  /// The page's script called `window.close()` on a window it opened.
  func tabDidRequestClose(_ tab: BrowserTab)

  /// WebKit turned a navigation into a download. The applet holds it from here.
  func tab(_ tab: BrowserTab, download: WKDownload)

  /// The tab holds a download decision for a page that passed the free limit, and wants the
  /// pane to ask.
  func tabNeedsDownloadQuestion(_ tab: BrowserTab)

  /// A page raised an alert, a confirmation, or a prompt. The applet owns the answer.
  ///
  /// Answers whether the applet holds the dialog for an answer. False means the dialog was answered
  /// at once, because the applet held too many.
  func tab(_ tab: BrowserTab, present dialog: PageDialog) -> Bool

  /// The tab's unsent-input mark changed, so what a close would lose changed.
  func tabUnsentInputDidChange(_ tab: BrowserTab)

  /// The tab's content process ended or hung, and the tab dropped its web view. The applet answers
  /// by deciding whether the user sees the stopped message, by ending what the page left waiting,
  /// and by showing the tab's new web view when the tab is the selected one. `hadFocus` is true
  /// when the keyboard was in the old web view. `recovering` is true when the tab is about to load its
  /// page again by itself, as after a hang that a user's reload or navigation ran into.
  func tab(_ tab: BrowserTab, didLoseContentWithFocus hadFocus: Bool, recovering: Bool)

  /// Whether a page dialog of the tab waits for the user. A page that waits on one is not hung.
  func tabHoldsDialog(_ tab: BrowserTab) -> Bool

  /// The window that holds the pane, or nil when the pane is not in one.
  func tabHostWindow(_ tab: BrowserTab) -> NSWindow?

  /// Spends one Opening turn of a program for a page that entered fullscreen. Throws when the host's
  /// gate refuses.
  func tab(_ tab: BrowserTab, chargeFullscreenFor source: ProgramBudgetSource?)
    throws(AppletCommandError)

  /// How long until the program may take an Opening turn, or nil when it may now.
  func tab(_ tab: BrowserTab, secondsUntilFullscreenTurnFor source: ProgramBudgetSource?)
    -> TimeInterval?

  /// A page's request for fullscreen was refused for want of a turn. The host tells the user once
  /// for the stretch and spends nothing.
  func tab(_ tab: BrowserTab, noteFullscreenRefusalFor source: ProgramBudgetSource?)

  /// The page left fullscreen. The applet puts the selected tab's web view back in the pane when it
  /// is not there, and returns the keyboard to it.
  func tabDidLeaveFullscreen(_ tab: BrowserTab)

  /// A page in fullscreen, in any pane, cannot answer or leave while its content process serves
  /// `tab`'s dialogs. The applet dismisses them and tells the user, naming `tab`.
  func tabDismissDialogsForAFullscreenPage(_ tab: BrowserTab)

  /// The gate of the private calls, or nil when the pane is closing.
  func tabPrivateGate(_ tab: BrowserTab) -> PrivateCapabilityGate?

  /// Whether the user is looking at the tab: it is selected in a pane that is attached.
  func tabIsViewed(_ tab: BrowserTab) -> Bool

  /// A document loaded in a tab a controller's script touched, or while one of its injections was
  /// active. The host names the site the run may have registered a worker on.
  func tab(_ tab: BrowserTab, scriptedDocumentLoadedFrom host: String)

  /// A page event the tab saw. The applet buffers it when the tab belongs to a controller.
  func tab(_ tab: BrowserTab, recorded kind: BrowserEventKind, fields: [String: JSONValue])

  /// Asks whether to replace a web view that stopped answering while it holds input that was not
  /// sent. The page may only be busy. False when the user declines or cannot be asked.
  func tab(confirmReplacingUnresponsive tab: BrowserTab) async -> Bool
}

/// An address whose scheme the browser chose, kept with the text that produced it. A failure to
/// connect to it can offer plain HTTP, and Load over HTTP resolves `typed` again.
struct AssumedLoad: Equatable {
  var url: URL
  var typed: String
}

/// Why a reload, a back, or a forward did not go ahead.
enum HistoryMove: Equatable {
  case moved

  /// There was nowhere to go.
  case unavailable

  /// A tab that never loaded has a stored address the rule refuses.
  case refused(SchemeRefusal, address: String)
}

/// One page's web view and what the applet needs to know about it.
///
/// The tab owns every load decision that is about a page: which schemes load, which results of a
/// form post are never reloaded silently, and which load failures are worth reporting. The applet
/// owns what the user sees around it.
@MainActor
final class BrowserTab: NSObject {
  let id: AppletTabID

  /// The tab that started this tab's page group: its own ID, or the group of the tab that opened
  /// it. A pause freezes every page of a group, and a pop-up joins its opener's group when it
  /// opens. The value is kept apart from `opener`, which is weak, so the link holds after a tab
  /// between them closes.
  ///
  /// The record never leaves a group, even where WebKit's own link may have ended, as for a pop-up
  /// whose web view was rebuilt. So it errs toward refusing a pause.
  let pageGroup: AppletTabID

  /// The tab's web view. It is built on first use, so a restored tab nobody has looked at holds no
  /// web view and no content process. A web view whose content process ended or hung is replaced,
  /// so callers read this each time and never keep the value.
  var webView: WKWebView {
    if let current { return current }

    let view = makeWebView()

    current = view
    LiveContentViews.add(view)

    return view
  }

  private(set) var current: WKWebView?

  /// Whether the web view exists. It goes back to false when the content process ends or hangs and
  /// the tab drops the web view.
  var isMaterialized: Bool { current != nil }

  /// How far the tab's first load has come, and what it shows or holds meanwhile.
  private var loadState: LoadState

  /// Whether the user is looking at the message that the page stopped. Only the selected tab of an
  /// attached pane shows it. A stopped tab never reloads on its own: the user's Reload builds a
  /// new web view.
  var isStopped: Bool { loadState.isStopped }

  /// Counts the times the tab lost its content. An answer to a question the user was asked before
  /// that, such as one about opening another app, belongs to a page that is gone.
  private(set) var generation = 0

  private(set) var isClosed = false

  /// What the tab knows about form posts, and the question the gate puts to the user.
  private let gate = ResendGate()

  /// The tab's content blocking policy and the lists its controller holds.
  let blocking: TabBlocking

  /// The bound on a reload or navigation the content process never answers.
  private let hangRecovery: HangRecovery

  let hangPolicy: HangPolicy

  /// Charges a program's fullscreen entries and switches the preference that bounds them.
  let fullscreen: PageFullscreen

  /// The wait for a fullscreen page that does not leave when asked. A closed page's wait moves to
  /// the app's watches, and the tab gets a new one.
  var fullscreenBound: FullscreenBound

  /// Hears that a page's request for fullscreen failed, and that the page handled an input.
  let fullscreenErrors = FullscreenErrorTracker()

  /// Counts the activation on its way to the page.
  let activations = ActivationLedger()

  /// WebKit's fullscreen window while the page is fullscreen, and the pane's window as it was
  /// then. The web view stands in the first and not the second, so the pane's own window is read
  /// from the host and never from the view.
  weak var fullscreenWindow: NSWindow?
  weak var paneWindowAtEntry: NSWindow?

  /// How the tab reads a web view's fullscreen state, and how it asks WebKit's window to leave. A
  /// package test replaces both, since no test puts a page fullscreen.
  var fullscreenStateOf: (WKWebView) -> WKWebView.FullscreenState = { $0.fullscreenState }
  var cancelFullscreenWindow: (NSWindow) -> Void = { $0.cancelOperation(nil) }

  weak var delegate: (any BrowserTabDelegate)?

  /// The tab whose page opened this one. A pop-up tab that closes itself returns the selection to
  /// it while it exists.
  weak var opener: BrowserTab?

  /// The page whose script opened this tab, directly or through the question that let it open
  /// more. The pane places such tabs in the order they were asked for, after the group's last tab.
  /// A tab the user opened by a click is not in a group.
  weak var scriptGroup: BrowserTab?

  /// The IDs of the tabs the pane holds whose script group chain reaches this page. The pane keeps
  /// it as tabs open and close, so it finds the group's end by asking the group, and never walks
  /// every tab.
  var groupMembers: Set<AppletTabID> = []

  /// What the tab publishes to the host: its cleaned title, its markers, and where it sits. The
  /// pane updates it in place, and the tab store is the only writer of its position.
  let entry: AppletTabEntry

  /// How many times the record had been encoded when the pane last moved its revision for it. A
  /// record that encoded more often than that changed without the move.
  var encodesAtRevisionMove = 0

  /// Whether WebKit built this tab's web view for a new window. Only such a tab is closed by
  /// `window.close()`.
  let isPopup: Bool

  /// Whether a script asked for this tab, and not the user's own click or menu choice. Only these
  /// tabs count toward the pane's limit.
  let isScriptOpened: Bool

  /// Whether the tab holds edited form input. It clears on every load and when the fields return
  /// to their defaults.
  var hasUnsentInput: Bool { unsent.isMarked }

  let unsent = UnsentInputTracker()

  /// The one owner of the web view's user-script list.
  let scripts = TabUserScripts()

  /// The documents the tab's frame reporters named. It records only while a controller owns the
  /// tab.
  let frames = BrowserFrameTable()
  private var frameProxy: FrameReportProxy?

  /// The address of the main-frame load in flight, as the last policy decision saw it. WebKit's
  /// own `url` still names the page on screen until a load commits.
  private var pendingMainURL: URL?
  private var dialogSerial = 0

  /// How many dialogs the page has raised since its last load. From the second on, a dialog offers
  /// to stop the rest.
  private var dialogsThisLoad = 0

  /// Whether the user chose to stop the page's dialogs, and whether the user heard that they are
  /// dismissed. Both end at the page's next load.
  private var dialogsStopped = false
  private var warnedAboutDialogs = false

  /// The tabs this page's script tried to open past the pane's limit. It ends at the page's next
  /// load.
  var scriptTabs = ScriptTabHold()

  /// The downloads this page started without a click, and the decisions held for the question
  /// about more. It ends at the page's next load.
  var downloadHold = DownloadHold()

  /// Whether the navigation in progress is the one a click or a load of the user's started.
  private var userNavigation = UserNavigation()

  /// The configuration WebKit gave a pop-up, used once to build its web view.
  private var adopted: WKWebViewConfiguration?

  /// What began the tab's current load. A notice from the tab takes its delivery from it, so a
  /// background tab restored at launch stays as quiet as a restore is. The restore origin ends at
  /// the user's first decision in the tab, such as a click on a link, since what follows is theirs.
  var loadOrigin = LoadOrigin.user

  /// The last committed address and title, as the description stores them.
  ///
  /// Every change goes through this setter, and it acts only on a real change. It rebuilds the
  /// tab's encoded record and tells the delegate, which moves the applet's saved-state revision.
  /// An assignment of an equal value does neither.
  private(set) var record: BrowserDescription.Tab {
    didSet {
      guard record != oldValue else { return }

      encodedRecord = record.encodedTree
      recordEncodes += 1
      delegate?.tabRecordDidChange(self)
    }
  }

  /// Marks the tab as opened by the owner of the pane's group. The mark is part of the record, so
  /// it is saved with the tab and survives every change of control.
  func markOpenedByGroupOwner() {
    guard !record.openedByGroupOwner else { return }

    record.openedByGroupOwner = true
  }

  /// The record's tree, as the layout file holds it. The applet builds its saved description from
  /// these, so a save encodes nothing. It always equals `JSONValue(encoding: record)`.
  private(set) var encodedRecord: JSONValue

  /// How many times this tab encoded its record after it was built. A test reads it to show a
  /// change encodes one tab, and a save encodes none.
  private(set) var recordEncodes = 0

  /// The address the user is looking at, from the web view. Nil before the first commit.
  private(set) var currentURL: URL?

  /// The address of the page that last committed. WebKit moves `url` to a new page before it
  /// commits, so a download that starts from a link needs this one to name where it came from.
  private(set) var committedURL: URL?

  private(set) var pageTitle: String?
  private(set) var isLoading = false
  private(set) var canGoBack = false
  private(set) var canGoForward = false

  /// Whether the address bar should warn about the current page. It is recomputed whenever the
  /// address or WebKit's secure-content flag changes, so it follows a page that loads insecure
  /// content after commit and a navigation to a page with none.
  private(set) var showsSecurityWarning = false

  /// Whether a question about sending a form again is waiting for the user.
  var isAskingToResend: Bool { gate.isAsking }

  /// The address of the load that failed before it committed, until the tab's next load or commit.
  var failedAddress: URL? { failedLoad?.url }

  /// What the tab shows in place of a page it could not load, until the next load or commit.
  var errorPage: LoadErrorPage? { loadState.errorPage }

  /// The load the tab began with an assumed HTTPS scheme, until it commits or another load begins.
  private var assumed: AssumedLoad?

  /// The address and scheme choice of the last load that failed before it committed. Reload tries it
  /// again only while `errorPage` shows. A failure that builds no page keeps the address for the
  /// address bar alone, which shows what the browser tried until the tab's next load.
  private var failedLoad: (url: URL, assumed: AssumedLoad?)?

  /// Whether a question about opening another app is waiting. A tab holds at most one.
  var isAskingToOpenApp = false

  /// The origin of the hand-off the tab is waiting on. It ends when the page the link came from
  /// goes away: the tab stops, closes, or loads another page. The window then ends its question.
  private(set) var handOffLifetime: LinkLifetime?

  /// Starts the lifetime of a new hand-off.
  func beginHandOff() -> LinkLifetime {
    let lifetime = LinkLifetime()

    handOffLifetime = lifetime

    return lifetime
  }

  func endHandOff() {
    handOffLifetime?.end()
    handOffLifetime = nil
  }

  /// The note of a real mouse-up in this tab's web view, taken by the next link decision.
  private var gesture = LinkGesture()

  /// The note that the user asked for a window: a real click on a link, or a choice from the
  /// context menu. The next request for a window takes it, once, within the same bound.
  private var windowGesture = LinkGesture()

  /// The program whose call last gave the page a user's activation, or nil when the user's own
  /// input came after it, or no program has given any. Input, a gesture script, an evaluation or a
  /// raw call that asks for a gesture, and a script run through WebKit's public call each set it.
  ///
  /// A page opens a window or enters fullscreen only in answer to activation, since the browser
  /// turns off windows a script opens with no gesture. So a request while this is set answers the
  /// program's call, and it is the program's open. The user's next mouse button or key other than
  /// Esc clears it, so the user's own window is never counted against a program. Esc gives the
  /// page no activation, so it keeps the mark. A rebuilt web view starts with none.
  private(set) var programInput: ProgramInput?

  /// The last few link decisions, each with the file it named and what it found of a mouse-up. A
  /// click refused as a page's own reads here as a spent note or a late decision.
  private(set) var linkDecisions: [String] = []
  private let clock: @Sendable () -> Date

  /// The history WebKit handed back when a closed tab reopened. It applies at the first load.
  private var restoredState: Data? { loadState.history }

  /// Whether a load began, from the stored address, a restored history, or the user.
  var hasBegunLoading: Bool { loadState.hasBegunLoading }

  private let dataStore: WKWebsiteDataStore
  private let hsts: HSTSStore
  private var observations: [NSKeyValueObservation] = []

  /// The last history record read from a view that had committed a page.
  private var lastReadInteraction: Data?

  /// The address of the last load the tab began from a typed address, for a tab that stops before
  /// any page committed.
  private var lastRequested: URL?

  /// Whether a question about replacing a hung web view is waiting for the user.
  var isAskingToReplace: Bool { hangRecovery.isAskingToReplace }

  /// `encoded` is the record's tree when the caller already holds it, such as one the restore step
  /// built off the main thread. It must equal `JSONValue(encoding: record)`. Without it the tab
  /// encodes the record once.
  init(
    id: AppletTabID, record: BrowserDescription.Tab, encoded: JSONValue? = nil,
    dataStore: WKWebsiteDataStore,
    hsts: HSTSStore, blocking: TabBlocking, clock: @escaping @Sendable () -> Date = Date.init,
    restoredState: Data? = nil, hang: HangPolicy = .live
  ) {
    self.blocking = blocking
    self.id = id
    self.pageGroup = id
    self.entry = AppletTabEntry(id: id, title: "")
    self.record = record
    self.encodedRecord = encoded ?? record.encodedTree
    self.recordEncodes = encoded == nil ? 1 : 0
    self.encodesAtRevisionMove = recordEncodes
    self.dataStore = dataStore
    self.hsts = hsts
    self.hangRecovery = HangRecovery(policy: hang)
    self.hangPolicy = hang
    self.fullscreen = PageFullscreen(clock: clock, schedule: hang.schedule)
    self.fullscreenBound = FullscreenBound(policy: hang)
    self.clock = clock
    self.loadState = .idle(history: restoredState)
    self.isPopup = false
    self.isScriptOpened = false

    super.init()

    hangRecovery.owner = self
    connectFullscreen()
  }

  /// A tab built from the configuration WebKit passed for a new window. WebKit ties the new page
  /// to its opener through that configuration, so `window.opener` works and the website data
  /// store is the opener's, which is the browser's shared one. The web view is built at once,
  /// since WebKit needs it back from the same call. The page loads on its own, so the tab counts
  /// as having begun loading.
  init(
    id: AppletTabID, adopting configuration: WKWebViewConfiguration, opener: BrowserTab,
    openedByUser: Bool, dataStore: WKWebsiteDataStore, hsts: HSTSStore, blocking: TabBlocking,
    clock: @escaping @Sendable () -> Date, hang: HangPolicy = .live
  ) {
    self.blocking = blocking
    self.id = id
    self.pageGroup = opener.pageGroup
    self.entry = AppletTabEntry(id: id, title: "")
    self.record = BrowserDescription.Tab()
    self.encodedRecord = BrowserDescription.Tab().encodedTree
    self.recordEncodes = 1
    self.encodesAtRevisionMove = 1
    self.dataStore = dataStore
    self.hsts = hsts
    self.hangRecovery = HangRecovery(policy: hang)
    self.hangPolicy = hang
    self.fullscreen = PageFullscreen(clock: clock, schedule: hang.schedule)
    self.fullscreenBound = FullscreenBound(policy: hang)
    self.clock = clock
    self.loadState = .loading(error: nil, history: nil)
    self.isPopup = true
    self.isScriptOpened = !openedByUser
    self.adopted = configuration
    self.opener = opener

    super.init()

    hangRecovery.owner = self
    connectFullscreen()

    _ = webView
  }

  private func makeWebView() -> WKWebView {
    let fromScratch = adopted == nil
    let configuration = adopted ?? WKWebViewConfiguration()

    adopted = nil

    // A pop-up's own configuration already carries the opener's store. A pop-up rebuilt after its
    // process ended has no configuration from WebKit, so it takes the browser's store like any tab.
    if fromScratch { configuration.websiteDataStore = dataStore }

    // Every web view has preferences of its own. A pop-up's configuration carries its opener's
    // object, so turning fullscreen off in one would turn it off in the other, and developer
    // extras that an inspector watch left on would stay on in the pop-up.
    let preferences = WKPreferences()

    configuration.preferences = preferences

    // WKWebView on macOS lets a script open a window with no user gesture unless this is false.
    // The browser blocks it, as every other browser does, so a page cannot open tabs on its own.
    preferences.javaScriptCanOpenWindowsAutomatically = false

    // Element fullscreen is off in WebKit until a view asks for it. The bound on a program's use
    // of it is the budget, which switches this off while the page's latest input is a program's
    // and that program has no turn. A new web view starts with it on.
    preferences.isElementFullscreenEnabled = true

    // Each web view gets its own controller. A controller takes one handler of a name in a world,
    // so a pop-up that shared its opener's would raise an exception, and would report into the
    // opener's tab.
    let controller = WKUserContentController()

    configuration.userContentController = controller
    blocking.attach(to: controller)
    scripts.attach(to: controller)
    unsent.install(in: controller, scripts: scripts)
    fullscreenErrors.install(in: controller, scripts: scripts)

    if reportsFrames { installFrameReporter(in: controller) }
    unsent.onChange = { [weak self] in
      guard let self else { return }

      delegate?.tabUnsentInputDidChange(self)
    }

    let view = BrowserWebView(frame: .zero, configuration: configuration)

    view.navigationDelegate = self
    view.uiDelegate = self
    view.allowsBackForwardNavigationGestures = true
    view.setAccessibilityIdentifier("browser-web")
    view.onMouseUp = { [weak self] in self?.noteMouseUp() }
    view.onUserInput = { [weak self] in self?.noteUserInput() }
    view.onActivatingInput = { [weak self] in self?.activations.inputBegan() }
    view.onMenuChoice = { [weak self] in self?.noteUserWindowRequest() }
    view.onRemovedWhileFullscreen = { [weak self] in self?.fullscreenBound.requestToLeave() }
    view.onLeftWindow = { [weak self] in self?.viewLeftItsWindow() }
    view.onDownloadLinkChoice = { [weak self] lookup in self?.downloadLinkedFile(from: lookup) }
    view.onDownloadImageChoice = { [weak self] lookup in self?.downloadImage(from: lookup) }
    view.onHistoryButton = { [weak self] button in
      guard let self else { return }

      delegate?.tab(self, historyButton: button)
    }

    if !pageSettings.isDefault { pageSettings.apply(to: view) }

    applyDirectSettings(to: view)

    observe(view)

    return view
  }

  /// The settings a controller gave this tab's page. A web view built while they hold carries them.
  private(set) var pageSettings = PageSettings.default

  func setPageSettings(_ settings: PageSettings) {
    pageSettings = settings

    if let current { settings.apply(to: current) }
  }

  /// Returns the page to the browser's own user agent, size, and media type. It also restores the
  /// view that is on screen, which a run's end spares when it holds unsent input.
  func resetPageSettings() {
    guard !pageSettings.isDefault else { return }

    setPageSettings(.default)
  }

  /// What a controller set through the direct private calls. Like the page settings, it lives on
  /// the tab and never reaches the saved layout. A web view built while it holds takes it again,
  /// and the run's end drops it before any rebuild.
  var directSettings = DirectSettings()
  var directGate = PrivateCapabilityGate(report: PrivateCapabilityReport(available: []))
  private var resourceObservation: ResourceLoadObservation?

  /// The console watch of the view on screen, and the count that tells a late callback from an old
  /// watch that it is old. Every start, cut, and stop moves the count.
  var consoleHandle: ConsoleWatch?
  var consoleEpoch = 0

  /// What the watch has lost since the controller asked for it. It survives a rebuilt view.
  var consoleLostTotal = 0

  /// The last of the work that opens or closes a watch's inspector, run one piece at a time. A
  /// watch that starts waits for the one before it to close, so it reads the developer extras the
  /// page really had and never the ones the closing watch left on.
  var inspectorChain: Task<Void, Never>?

  /// The hidden inspector the tab's console and network watches share, and the view it belongs
  /// to. A new view gets a new session.
  var inspectorSession: InspectorTabSession?
  weak var inspectorSessionView: WKWebView?

  /// The network watch of the view on screen, with the count that tells a late callback from an old
  /// watch, the controller that asked for it, and what it has lost since.
  var networkHandle: NetworkWatch?
  var networkEpoch = 0
  var networkOwner: AppletCaller?
  var networkLostTotal = 0

  /// The opaque references the watch has handed out, each bound to the run, the view, the page, and
  /// the watch that reported the request.
  var networkReferences = NetworkReferences()

  /// A controller's network control on the view on screen.
  var networkControl = NetworkControlState()

  /// A controller's debugging of the view on screen.
  var debug = DebugState()

  /// A controller's raw protocol hold on the view on screen.
  var raw = RawState()

  /// The body transfer that runs now, if one does. A tab runs one at a time.
  var bodyTransfer: Task<Void, Never>?

  /// When the running body transfer began, and how the latest ones ended, each with the
  /// milliseconds it took. A test prints them beside a body that never finished, so a transfer
  /// still running is told from one that ended without finishing its handle.
  var bodyTransferStarted: ContinuousClock.Instant?
  var bodyTransferTrace: [String] = []

  /// Counts the main-frame documents the tab has committed. A reference to a request of an earlier
  /// document is stale.
  private(set) var navigationGeneration = 0

  /// Starts or stops the report of this tab's resource loads. It is idempotent.
  func watchResourceLoads(_ watch: Bool, gate: PrivateCapabilityGate) throws {
    directGate = gate

    guard watch != directSettings.watchesResourceLoads else { return }

    if watch {
      if let current { try attachResourceObservation(to: current) }
    } else {
      stopResourceObservation()
    }

    directSettings.watchesResourceLoads = watch
  }

  /// Sets or clears the device scale of the tab's web view and of every one it builds later.
  func setDeviceScale(_ scale: Double?, gate: PrivateCapabilityGate) throws {
    directGate = gate

    if let current {
      try DirectWebKit.setDeviceScale(scale, on: current, gate: gate)
    } else if let scale {
      try DirectWebKit.setDeviceScale(scale, on: webView, gate: gate)
    }

    directSettings.deviceScale = scale
  }

  /// Ends everything a controller set through the direct calls, on the view on screen too.
  func endDirectControl() {
    stopResourceObservation()
    cutConsole()
    cutNetwork()
    cutNetworkControl()
    cutDebug()
    cutRaw(reason: "run-ended")

    if directSettings.deviceScale != nil, let current {
      do { try DirectWebKit.setDeviceScale(nil, on: current, gate: directGate) } catch {
        Logger(subsystem: "dev.uniterm.app", category: "browser")
          .error("the device scale did not clear: \(String(describing: error))")
      }
    }

    directSettings = DirectSettings()
  }

  /// Runs a script with a user's activation in the main frame for the program `source` names, and
  /// hands the page's answer to `completion`. The expression is synchronous. The call refuses before
  /// it runs when the capability is off.
  func runGestureScript(
    expression: String, world: ScriptWorld, gate: PrivateCapabilityGate,
    for source: ProgramBudgetSource?,
    completion: @escaping @MainActor (Result<Any?, any Error>) -> Void
  ) throws {
    noteScripted()

    let call = ActivationCall(in: activations)

    try DirectWebKit.evaluate(
      expression, in: world.contentWorld, activation: activation(of: call, for: source),
      on: webView, gate: gate,
      completion: { result in
        call.answered()
        completion(result)
      })
  }

  private func applyDirectSettings(to view: WKWebView) {
    guard !directSettings.isDefault else { return }

    if directSettings.watchesConsole { beginConsole(on: view) }

    if directSettings.watchesNetwork { beginNetwork(on: view) }

    if directSettings.debugs, debug.handle == nil { beginDebug(on: view) }

    if directSettings.watchesRaw, raw.handle == nil { beginRaw(on: view) }

    if directSettings.controlsNetwork, networkControl.handle == nil {
      beginNetworkControl(on: view)
    }

    if directSettings.watchesResourceLoads {
      do { try attachResourceObservation(to: view) } catch {
        Logger(subsystem: "dev.uniterm.app", category: "browser")
          .error("resource load observation did not attach: \(String(describing: error))")
      }
    }

    if let scale = directSettings.deviceScale {
      do { try DirectWebKit.setDeviceScale(scale, on: view, gate: directGate) } catch {
        Logger(subsystem: "dev.uniterm.app", category: "browser")
          .error("the device scale did not apply: \(String(describing: error))")
      }
    }
  }

  private func attachResourceObservation(to view: WKWebView) throws {
    resourceObservation?.stop()

    let built = generation

    resourceObservation = try DirectWebKit.observeResourceLoads(on: view, gate: directGate) {
      [weak self] load in
      guard let self, generation == built else { return }

      recordResourceLoad(load)
    }
  }

  private func stopResourceObservation() {
    resourceObservation?.stop()
    resourceObservation = nil
  }

  private func recordResourceLoad(_ load: ResourceLoad) {
    var fields = BrowserEventFields.address(load.url)

    fields["method"] = .string(BrowserEventFields.cut(load.method, to: 16).text)
    let kind = ResourceKind(mimeType: load.mimeType)

    fields["type"] = .string(kind.rawValue)
    fields["cached"] = .bool(load.fromCache)
    fields["main"] = .bool(load.isMainFrame)

    if let status = load.status { fields["status"] = .number(Double(status)) }

    if let mime = load.mimeType {
      fields["mime"] = .string(BrowserEventFields.cut(mime, to: BrowserEventLimits.mimeBytes).text)
    }

    if let error = load.error {
      fields["error"] = .string(
        BrowserEventFields.cut(error, to: BrowserEventLimits.failureBytes).text)
    }

    // A load of a document completes before that document's reporter announces it, so the table
    // still names the document it replaces. A frame is named only for what a document loads.
    if kind != .document, let number = load.frameNumber,
      let known = frames.live.first(where: {
        (try? DirectWebKit.frameIdentifier(of: $0.info, gate: directGate)) == number
      })
    {
      fields["frame"] = .string(known.id)
    }

    record(.resourceLoaded, fields)
  }

  func record(_ kind: BrowserEventKind, _ fields: [String: JSONValue] = [:]) {
    delegate?.tab(self, recorded: kind, fields: fields)
  }

  /// Whether the tab's web views carry the frame reporter. A tab the user browses never does. A
  /// tab gets it when a controller first owns it, and keeps it for the rest of its life, since
  /// WebKit removes a user script only together with every other one. A web view built after a
  /// content process loss installs it again, and that is the one place the reporter is installed.
  private(set) var reportsFrames = false

  /// Turns the reporter on. It reports the documents the tab loads from now on, so a document
  /// already on screen is not announced until it loads again.
  func startReportingFrames() {
    guard !reportsFrames else { return }

    reportsFrames = true

    if isMaterialized { installFrameReporter(in: webView.configuration.userContentController) }
  }

  private func installFrameReporter(in controller: WKUserContentController) {
    let proxy = FrameReportProxy(table: frames)

    frames.onMainDocument = { [weak self] token in self?.mainDocumentAnnounced(token) }

    frameProxy = proxy
    FrameReporter.install(in: controller, handler: proxy, scripts: scripts)
    frames.onAppeared = { [weak self] frame in
      guard let self else { return }

      var fields: [String: JSONValue] = [
        "frame": .string(frame.id), "origin": .string(frame.origin), "main": .bool(frame.isMain),
      ]

      if let parent = frame.parent { fields["parent"] = .string(parent) }

      record(.frameAppeared, fields)
    }
  }

  // MARK: Controller script

  /// The main documents a controller's script touched, or that loaded while one of its injections
  /// was active. A document is identified by the token its reporter made. The set outlives the
  /// run, since the run-end marker follows the document and a page restored from the back-forward
  /// cache announces the same token.
  private(set) var scriptedTokens: Set<String> = []

  /// A script touched a document that has no known token, such as one that loaded before a
  /// controller owned the tab. It clears when a new document commits.
  private(set) var scriptedUnidentified = false

  /// Whether a controller's script touched any document of this tab since the tab was last rebuilt,
  /// including one the tab has left, since the back-forward cache can bring it back with its
  /// listeners alive.
  private(set) var scriptedThisRun = false

  /// Whether the document on screen is one a controller's code may still run in.
  var isScripted: Bool {
    scriptedUnidentified || (frames.mainToken.map { scriptedTokens.contains($0) } ?? false)
  }

  /// The most scripted documents a tab remembers. A policy value with no setting.
  private static let scriptedTokenLimit = 256

  /// Notes that a controller's script touched the main document now on screen.
  func noteScripted() {
    scriptedThisRun = true

    guard let token = frames.mainToken else {
      scriptedUnidentified = true
      return
    }

    insertScripted(token)
  }

  /// Notes that this tab's page was opened by a scripted document, so its document counts too.
  func noteOpenedByScriptedPage() {
    inheritsScript = true
  }

  private func insertScripted(_ token: String) {
    scriptedThisRun = true

    if scriptedTokens.count >= Self.scriptedTokenLimit, let drop = scriptedTokens.first {
      scriptedTokens.remove(drop)
    }

    scriptedTokens.insert(token)
    delegate?.tabDidChange(self)
  }

  private func mainDocumentAnnounced(_ token: String) {
    if inheritsScript || !scripts.injections.isEmpty {
      inheritsScript = false
      insertScripted(token)
      noteScriptedHost()
    } else if scriptedUnidentified || !scriptedTokens.isEmpty {
      delegate?.tabDidChange(self)
    }
  }

  /// Tells the applet the site a scripted tab now shows, so a worker the run registers there is
  /// removed at run end.
  private func noteScriptedHost() {
    guard isMaterialized, let host = webView.url?.host(percentEncoded: false) else { return }

    delegate?.tab(self, scriptedDocumentLoadedFrom: host)
  }

  /// Set on a pop-up a scripted page opened. Its first document counts as scripted.
  private var inheritsScript = false

  /// Forgets what was scripted, as when a rebuild ended every document.
  private func clearScripted() {
    scriptedThisRun = false
    scriptedTokens = []
    scriptedUnidentified = false
  }

  /// Runs a controller's script and hands the page's answer to `completion`. The body is wrapped,
  /// so the frame check and the result copy run in the page's own call.
  ///
  /// With `route` private the run goes through the private evaluate, so the page sees no user
  /// activation. With it public the run goes through WebKit's public call, which gives the page
  /// one. The caller allows that only for a controller that also holds browser input, and the call
  /// marks the tab for the program the route names.
  func runScript(
    body: String, arguments: [String: JSONValue], in frame: WKFrameInfo?, world: ScriptWorld,
    route: ScriptRoute, isWanted: @escaping @MainActor () -> Bool = { true },
    completion: @escaping @MainActor (Result<Any, any Error>) -> Void
  ) {
    noteScripted()

    let gate: PrivateCapabilityGate

    switch route {
    case .privateCall(let given):
      gate = given

    case .publicCall(let source):
      markProgramActivation(for: source)

      let call = ActivationCall(in: activations)

      call.began()

      webView.callAsyncJavaScript(
        body, arguments: arguments.mapValues { $0.foundationValue }, in: frame,
        in: world.contentWorld,
        completionHandler: { result in
          call.answered()
          completion(result)
        })

      return
    }

    let view = webView
    let built = generation

    let run = PrivateScriptRun(
      view: view, frame: frame, world: world.contentWorld, gate: gate,
      viewIsCurrent: { [weak self, weak view] in
        guard let self, let view else { return false }

        return !isClosed && generation == built && webView === view
      },
      isWanted: isWanted)

    privateRunsInFlight += 1

    let finished: @MainActor (Result<Any, any Error>) -> Void = { [weak self] result in
      self?.privateRunsInFlight -= 1
      completion(result)
    }

    do {
      try run.start(body: body, arguments: arguments, completion: finished)
    } catch {
      finished(.failure(error))
    }
  }

  /// How many runs started through the private call have not finished. A run ends when its page
  /// answers, its view leaves, or nobody waits for it any more.
  private(set) var privateRunsInFlight = 0

  /// Drops the web view and builds a new one at the page's history, as recovery from a lost content
  /// process does, with no content-process-terminated event, since nothing was lost. The old view
  /// leaves the window before any open dialog hears its answer, so no page code resumes. The tab
  /// loads the current entry anew when the user is looking at it, and otherwise when it is next
  /// shown.
  ///
  /// A tab with a dialog of its own has its process ended first, even when another tab uses it.
  /// Otherwise the page would resume on the dismissed answer. A tab with no dialog has no answer to
  /// resume on. So its process ends only when no other live view uses it, which spares a pop-up's
  /// opener that waits in its own dialog.
  ///
  /// Dropping the view does not stop code that is still running in a spared process. A pop-up that
  /// is busy, or waits inside its opener's dialog, keeps running there. Only a kill would stop it,
  /// and the kill would end the opener's page.
  func rebuildAfterRun() {
    guard !isClosed else { return }

    endProcessForRebuild()
    scripts.removeInjections()
    clearScripted()

    let hadFocus = current.map { Self.holdsFocus($0) } ?? false
    let viewed = delegate?.tabIsViewed(self) == true

    replaceWebView()
    delegate?.tab(self, didLoseContentWithFocus: hadFocus, recovering: viewed)

    if viewed { _ = reload() }
  }

  /// Whether the page on screen came from a form post, which a rebuild never resends.
  var showsPostResult: Bool { gate.cameFromForm }

  /// The user chose a new-tab item from the context menu.
  func noteUserWindowRequest() {
    windowGesture.noteMouseUp(at: clock())
  }

  /// A real left mouse-up reached the web view. A tab's next link decision may count as followed by
  /// the user, once, within the bound.
  func noteMouseUp() {
    gesture.noteMouseUp(at: clock())
  }

  /// The user's own mouse or key input reached the web view, so a window the page opens next is
  /// the user's and not a program's.
  func noteUserInput() {
    activations.reset()

    guard programInput != nil else { return }

    programInput = nil
    fullscreen.inputChanged()
  }

  /// Records that a call of a program is giving the page a user's activation. Every call that does
  /// so goes through this one function, and it requires the command's budget source. A source of
  /// nil is a command that named none, which the host's gate refuses to charge.
  func markProgramActivation(for source: ProgramBudgetSource?) {
    programInput = ProgramInput(source: source, at: clock())
    fullscreen.inputChanged()
  }

  /// The activation `call` gives the page for a program. The mark runs when the call is sent, and the
  /// caller tells `call` how it came out.
  func activation(of call: ActivationCall, for source: ProgramBudgetSource?) -> PageActivation {
    .forProgram(mark: { [weak self] in
      self?.markProgramActivation(for: source)
      call.began()
    })
  }

  /// Hands the events of one input command of a program to the web view, as the user's own would
  /// arrive. A window the page opens in answer is counted against the program.
  func deliver(_ events: [NSEvent], to view: BrowserWebView, for source: ProgramBudgetSource?) {
    markProgramActivation(for: source)

    for event in events { view.deliver(event) }
  }

  var hasLoadedNothing: Bool { !isMaterialized || (webView.url == nil && !isLoading) }

  /// Whether a stop has something to bring back: a page that committed, a history record, or an
  /// address a load began for.
  private var hasPageToRestore: Bool {
    restoredState != nil || record.url != nil || lastRequested != nil
  }

  /// WebKit's record of the tab's history and scroll positions, for a tab that is closing or a pane
  /// that is describing itself. A record the tab was given and has not applied yet comes back as it
  /// was. A web view that holds no page reports an empty record, which would replace it, so a tab
  /// with no page has none.
  ///
  /// The read is kept until something changes the history, since a read costs time in step with the
  /// history and a page chooses how often the window asks. A scroll position can be as old as the
  /// last history change. `liveInteractionData` reads past the kept value.
  var interactionData: Data? {
    if let restoredState { return restoredState }

    if let kept = keptInteraction { return kept }

    return readInteraction()
  }

  /// The record read now, for a tab that is closing, where a stale scroll position would be lost.
  var liveInteractionData: Data? {
    if let restoredState { return restoredState }

    return readInteraction()
  }

  /// The last record read, or nil when nothing is kept. The inner nil is a tab with no page. The
  /// Pane Inspector is its user: it describes the applet on every pane change and on a poll, and
  /// each description reads every tab's history. The save and the window's change check no longer
  /// describe the applet.
  private var keptInteraction: Data??

  /// The record from before the load that is on its way, read when no load was. The inner nil is a
  /// tab with no page. It is nil once a page commits, since the history is then another one.
  ///
  /// WebKit's record holds the address of a page on its way. When the load becomes a download, the
  /// record keeps that address until the web view stops loading, about a millisecond later. A tab
  /// stopped or closed in that time would keep the download as its page, and ask the server for it
  /// again. This record stands in for WebKit's during that time. Afterwards WebKit's record is this
  /// one again, byte for byte.
  ///
  /// A same-document step made while the load was on its way is not in it.
  private var recordBeforeLoad: Data??

  /// True from the load on its way becoming a download until the web view stops loading it.
  private var loadBecameDownload = false

  /// Reads the record a load is about to change, unless one is already held. A held one was read
  /// with no load on its way and no page has committed since, so it is still the history. A read
  /// now could hold the address of a load that this one replaces.
  private func keepRecordBeforeLoad() {
    loadBecameDownload = false

    guard recordBeforeLoad == nil else { return }

    recordBeforeLoad = .some(interactionData)
  }

  /// The load on its way became a download, so its address is no page of the tab's.
  private func loadTurnedIntoDownload() {
    guard recordBeforeLoad != nil else { return }

    loadBecameDownload = true
    historyChanged()
  }

  private func readInteraction() -> Data? {
    if loadBecameDownload {
      if isMaterialized, webView.isLoading, let before = recordBeforeLoad { return before }

      loadBecameDownload = false
    }

    var record: Data?

    if isMaterialized, webView.url != nil { record = webView.interactionState as? Data }

    if let record, committedURL != nil { lastReadInteraction = record }

    keptInteraction = .some(record)

    return record
  }

  /// The history changed: a commit, a finish, a step, a same-document navigation, or a load. A
  /// title or a loading toggle is not one.
  private func historyChanged() {
    keptInteraction = nil
  }

  // MARK: Loading

  /// Loads an address that already passed the scheme rule for its source. The caller checks it,
  /// since a refusal is the caller's to present. `assumed` is set when the policy chose HTTPS for
  /// a scheme-less address, which is the one load that can offer plain HTTP when it fails.
  ///
  /// `byUser` is true for an address the user typed. Such a load on a web view that already exists
  /// arms the bound for a content process that never answers.
  func load(_ url: URL, assumed: AssumedLoad? = nil, byUser: Bool = false) {
    if byUser { yieldDebuggerToUser() }

    let existed = isMaterialized
    let held = restoredState

    keepRecordBeforeLoad()
    endHandOff()
    loadState = .loading(error: nil, history: nil)
    gate.resetForLoad()
    lastRequested = url
    historyChanged()
    failedLoad = nil
    self.assumed = assumed
    gate.cancelPending()

    if let held { webView.interactionState = held }

    if byUser { userNavigation.typedLoad() } else { userNavigation.end() }

    webView.load(URLRequest(url: url))

    if byUser, existed { hangRecovery.arm(.typed(url, assumed)) }
  }

  /// Records that the stored address was refused, so selecting the tab again does not try it again.
  /// The pane explains the refusal in place of a page, and the history records it once. The stored
  /// address stays in the description. The refusal never commits a page, so the rule that limits
  /// what a commit stores does not touch it. The user's own load clears the explanation.
  func refuseStoredAddress(_ address: String, _ refusal: SchemeRefusal) {
    let page = LoadErrorPage.refusedStoredAddress(address: address, refusal: refusal)

    loadState = loadState.showing(page)
    failedLoad = nil

    delegate?.tab(self, explained: page.historyText)
    delegate?.tabDidChange(self)
  }

  /// Starts the tab's first load from an address that passed the scheme rule for a restored tab.
  /// A reopened tab brings WebKit's history back instead, so its back and forward steps work. A tab
  /// with a history record and no address, such as a pop-up that opened on a preview, has only the
  /// record to bring back. With neither, there is nothing to load.
  func loadStored(_ url: URL?) {
    guard let state = restoredState else {
      if let url { load(url) }
      return
    }

    loadState = .loading(error: errorPage, history: nil)
    historyChanged()
    webView.interactionState = state

    if gate.restoresFormResult {
      gate.restoresFormResult = false

      loadState = loadState.showing(.formNotSent(address: url?.absoluteString ?? ""))

      delegate?.tabDidChange(self)
    }
  }

  func reload() -> HistoryMove {
    if errorPage != nil, let failed = failedLoad {
      load(failed.url, assumed: failed.assumed, byUser: true)
      return .moved
    }

    guard isMaterialized, webView.url != nil else { return reloadUnloaded() }

    leaveStop()

    gate.intent = .reload

    webView.reload()
    hangRecovery.arm(.restore)
    return .moved
  }

  /// Reload on a tab with no page. The stop stays until the tab knows it will load, so a refused
  /// address or a tab with nothing to bring back keeps its message.
  private func reloadUnloaded() -> HistoryMove {
    if let address = record.url {
      guard let stored = URL(string: address) else {
        return .refused(.notAnAddress, address: address)
      }

      switch SchemePolicy.decide(stored, source: .restored) {
      case .allow:
        leaveStop()
        loadStored(stored)
        return .moved

      case .refuse(let refusal):
        return .refused(refusal, address: address)
      }
    }

    guard restoredState != nil || lastRequested != nil else { return .unavailable }

    leaveStop()
    loadStored(lastRequested)
    return .moved
  }

  private func leaveStop() {
    guard isStopped else { return }

    loadState = loadState.withoutError()
    delegate?.tabDidChange(self)
  }

  func goBack() -> HistoryMove {
    guard isMaterialized, webView.backForwardList.backItem != nil else { return .unavailable }

    gate.intent = .history

    _ = webView.goBack()
    hangRecovery.arm(.restore)
    return .moved
  }

  func goForward() -> HistoryMove {
    guard isMaterialized, webView.backForwardList.forwardItem != nil else { return .unavailable }

    gate.intent = .history

    _ = webView.goForward()
    hangRecovery.arm(.restore)
    return .moved
  }

  /// Stops loading and drops every reference between the web view and this tab. A question the tab
  /// was waiting on is answered no, so the navigation it held ends.
  func close() {
    isClosed = true

    let leftover = current.flatMap { fullscreenLeftover(of: $0) }

    endHandOff()

    hangRecovery.cancel()
    gate.cancelPending()
    blocking.cancelWait()
    resetDownloads()
    loadState = loadState.withoutHistory().withoutError()
    failedLoad = nil
    assumed = nil
    observations = []

    unsent.onChange = nil
    unsent.remove()
    fullscreenErrors.remove()
    fullscreenErrors.onReport = nil
    fullscreenErrors.onActivation = nil
    activations.forget()
    frames.reset()
    frames.onAppeared = nil

    guard isMaterialized else {
      fullscreen.reset()
      fullscreenBound.cancel()
      return
    }

    let view = webView
    let pid = hangPolicy.process.identifier(of: view)

    view.stopLoading()
    detach(view)
    fullscreen.reset()

    if let leftover {
      handOffFullscreen(leftover)
    } else {
      fullscreenBound.cancel()
    }

    if let pid { ClosedProcessWatch.watch(pid: pid, policy: hangPolicy) }
  }

  /// Takes every reference between the web view and this tab away, and the web view off the screen.
  private func detach(_ view: WKWebView) {
    LiveContentViews.remove(view)
    ClosedViews.add(view)
    stopResourceObservation()
    cutConsole()
    cutNetwork()
    cutNetworkControl(reason: "view-replaced")
    cutDebug(reason: "view-replaced")
    cutRaw(reason: "view-replaced")

    view.navigationDelegate = nil
    view.uiDelegate = nil
    (view as? BrowserWebView)?.onHistoryButton = nil
    (view as? BrowserWebView)?.onMouseUp = nil
    (view as? BrowserWebView)?.onUserInput = nil
    (view as? BrowserWebView)?.onMenuChoice = nil
    (view as? BrowserWebView)?.onDownloadLinkChoice = nil
    (view as? BrowserWebView)?.onDownloadImageChoice = nil
    (view as? BrowserWebView)?.onRemovedWhileFullscreen = nil
    (view as? BrowserWebView)?.onLeftWindow = nil
    (view as? BrowserWebView)?.onActivatingInput = nil

    if let browser = view as? BrowserWebView {
      browser.letGo()
    } else {
      view.removeFromSuperview()
    }
  }

  // MARK: Recovery

  /// The content process ended or hung. The tab drops its web view, so the next load builds a new
  /// one from the address and the history record, the way a reopened tab is built. It never asks
  /// the old process, which may never answer.
  ///
  /// What the page left waiting ends here. A question about sending a form again resolves as no.
  /// The unsent mark clears, since the input went with the process. A load after this never sends a
  /// form, since the new view restores history and the gate refuses a repeated post.
  private func replaceWebView() {
    hangRecovery.cancel()

    let state = restoredState ?? currentInteraction()
    let leftover = current.flatMap { fullscreenLeftover(of: $0) }

    gate.cancelPending()
    blocking.reset()
    unsent.clear()
    unsent.remove()
    fullscreenErrors.remove()
    activations.forget()
    frames.reset()

    let old = current

    observations = []

    if let old { detach(old) }

    fullscreen.reset()

    if let leftover {
      handOffFullscreen(leftover)
    } else {
      fullscreenBound.cancel()
    }

    current = nil
    pageTitle = nil
    loadState = .idle(history: state)
    keptInteraction = nil
    recordBeforeLoad = nil
    loadBecameDownload = false
    isLoading = false
    currentURL = nil
    committedURL = nil
    canGoBack = false
    canGoForward = false
    showsSecurityWarning = false
    failedLoad = nil
    assumed = nil
    gate.noteWebViewLost()
    dialogsThisLoad = 0
    dialogsStopped = false
    warnedAboutDialogs = false
    scriptTabs.reset()
    resetDownloads()
    gesture = LinkGesture()
    windowGesture = LinkGesture()
    programInput = nil
    generation &+= 1

    endHandOff()
    historyChanged()
  }

  /// The history record of the page the tab has now. A view that has not committed a page reports a
  /// small record of its own, measured at 186 bytes against 719 for two pages, and a stop must
  /// never replace the history with it. Such a view stands in with the last record read from a view
  /// that did commit one.
  private func currentInteraction() -> Data? {
    guard isMaterialized else { return nil }

    guard committedURL != nil else { return lastReadInteraction }

    return readInteraction() ?? lastReadInteraction
  }

  /// Shows the message that the page stopped, when there is a page to bring back. A tab with
  /// nothing to restore stays blank, since the user lost no page.
  func showStopped() {
    guard hasPageToRestore else { return }

    let page = LoadErrorPage.contentStopped(
      address: record.url ?? lastRequested?.absoluteString ?? "", fromForm: gate.restoresFormResult)

    loadState = .stopped(page, history: restoredState)

    delegate?.tab(self, explained: page.historyText)
    delegate?.tabDidChange(self)
  }

  /// A tab the user is looking at loads again at once, as the user asked. Any other tab drops its
  /// hung view and waits to be selected or attached, since a reload there would wake a tab nobody
  /// is looking at.
  func replaceHung(_ replay: HangRecovery.Replay?) {
    endHungProcess()

    guard delegate?.tabIsViewed(self) == true else {
      lose(recovering: false)
      return
    }

    lose(recovering: true)

    switch replay {
    case .typed(let url, let assumed):
      load(url, assumed: assumed)

    case .restore, nil:
      _ = reload()
    }
  }

  /// The user chose to replace a fullscreen page that does not leave, and its process is ended. The
  /// tab loads the page again when the user is looking at it, and otherwise when it is next shown.
  func replaceFullscreenPage() {
    let viewed = delegate?.tabIsViewed(self) == true

    lose(recovering: viewed)

    if viewed { _ = reload() }
  }

  /// Ends the content process of the hung view before the tab builds another. A new view for the
  /// same site could otherwise land in the process that still spins. A tab that shares the process
  /// hears it end, and recovers as it does from any content process that stops.
  private func endHungProcess() {
    guard let view = current, let identity = hangPolicy.process.identity(of: view) else { return }

    hangPolicy.process.kill(identity)
  }

  /// Ends the process of the view a rebuild drops, by the rule in `rebuildAfterRun`. It runs before
  /// the view is replaced, so a process nobody else uses still ends before a fullscreen page is
  /// handed off, in the order that handoff was built for.
  private func endProcessForRebuild() {
    guard let view = current, let identity = hangPolicy.process.identity(of: view) else { return }

    if delegate?.tabHoldsDialog(self) == true {
      hangPolicy.process.kill(identity)
    } else {
      hangPolicy.process.killUnused(identity, besides: view)
    }
  }

  /// Replaces the web view, then tells the applet. `hadFocus` is read before the old view leaves.
  private func lose(recovering: Bool) {
    record(.contentProcessTerminated)

    let hadFocus = current.map { Self.holdsFocus($0) } ?? false

    replaceWebView()
    delegate?.tab(self, didLoseContentWithFocus: hadFocus, recovering: recovering)
  }

  private static func holdsFocus(_ view: NSView) -> Bool {
    guard let responder = view.window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: view)
  }

  // MARK: Observation

  private func observe(_ webView: WKWebView) {
    observations = [
      webView.observe(\.title) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.titleChanged() }
      },
      webView.observe(\.isLoading) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.stateChanged() }
      },
      webView.observe(\.canGoBack) { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.historyChanged()
          self?.stateChanged()
        }
      },
      webView.observe(\.canGoForward) { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.historyChanged()
          self?.stateChanged()
        }
      },
      webView.observe(\.url) { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.historyChanged()
          self?.stateChanged()
        }
      },
      webView.observe(\.hasOnlySecureContent) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.stateChanged() }
      },
      webView.observe(\.fullscreenState) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.fullscreenStateChanged() }
      },
    ]
  }

  private func titleChanged() {
    let title = webView.title.flatMap { $0.isEmpty ? nil : $0 }
    pageTitle = title

    if webView.url != nil, BrowserDescription.storableURL(webView.url) != nil {
      record.title = BrowserDescription.boundedTitle(title)
    }

    delegate?.tabDidChange(self)
  }

  private func stateChanged() {
    currentURL = webView.url
    isLoading = webView.isLoading
    canGoBack = webView.canGoBack
    canGoForward = webView.canGoForward
    showsSecurityWarning = SecurityIndicator.warns(
      url: webView.url, hasOnlySecureContent: webView.hasOnlySecureContent)

    delegate?.tabDidChange(self)
  }

  private func committed() {
    scriptedUnidentified = false

    if scriptedThisRun || !scripts.injections.isEmpty { noteScriptedHost() }

    userNavigation.end()
    recordBeforeLoad = nil
    loadBecameDownload = false
    historyChanged()
    loadState = loadState.withoutError()
    failedLoad = nil
    assumed = nil
    dialogsThisLoad = 0
    dialogsStopped = false
    warnedAboutDialogs = false
    scriptTabs.reset()
    resetDownloads()
    committedURL = webView.url
    unsent.clear()
    gate.noteCommit(item: webView.backForwardList.currentItem)

    guard let stored = BrowserDescription.storableURL(webView.url) else { return }

    var next = record
    next.url = stored
    next.title = BrowserDescription.boundedTitle(webView.title)
    record = next
  }

  /// Every failed load is an event, including one the user's own action cancelled, since a script
  /// waiting on the load must hear that it ended.
  private func recordFailure(_ error: any Error, for url: URL?) {
    let failure = error as NSError
    let failing = failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL
    var fields = BrowserEventFields.address(
      (failing ?? url ?? pendingMainURL)?.absoluteString ?? "")

    fields["code"] = .number(Double(failure.code))
    fields["message"] = .string(
      BrowserEventFields.cut(failure.localizedDescription, to: BrowserEventLimits.failureBytes).text
    )

    record(.navigationFailed, fields)
  }

  /// `isProvisional` is true for a load that failed before the page committed. Only those can put
  /// an error page in the pane. A failure after commit leaves the page that did load.
  private func report(_ error: any Error, for url: URL?, isProvisional: Bool = false) {
    let failure = error as NSError

    if failure.domain == NSURLErrorDomain, failure.code == NSURLErrorCancelled { return }

    let failing = (failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL)

    // Any interruption that no decision of this tab ended is a failure the user has not heard about.
    if failure.domain == "WebKitErrorDomain", failure.code == 102,
      gate.consumeCancelled(matching: failing?.absoluteString)
    {
      return
    }

    if isProvisional, let failing, let page = loadErrorPage(for: failure, failing: failing) {
      loadState = loadState.showing(page)
      failedLoad = (failing, assumed)

      delegate?.tab(self, explained: page.historyText)
      delegate?.tabDidChange(self)
      return
    }

    let address = AddressDisplay.bounded(
      failing?.absoluteString ?? url?.absoluteString ?? "the page")

    delegate?.tab(
      self, notice: .warning, text: "Could not load \(address). \(failure.localizedDescription)")

    if isProvisional, let failing {
      failedLoad = (failing, assumed)
      delegate?.tabDidChange(self)
    }
  }

  /// The page for a failed HTTPS load. A certificate failure always gets one, and never an action.
  /// A connection failure gets the offer only for the address whose HTTPS the browser assumed,
  /// and never for a host under HSTS.
  private func loadErrorPage(for error: NSError, failing: URL) -> LoadErrorPage? {
    guard failing.scheme?.lowercased() == "https",
      let host = failing.host(percentEncoded: false)
    else { return nil }

    switch LoadFailure(error).kind {
    case .certificate:
      return .certificate(host: host, reason: error.localizedDescription)

    case .unreachable:
      guard let assumed, isSameServer(failing, assumed.url), !hsts.contains(host: host) else {
        return nil
      }

      return .offerHTTP(host: host, typed: assumed.typed)

    case .other:
      return nil
    }
  }

  /// Whether two HTTPS addresses name the same host and port. A redirect to another host is not
  /// the address the user typed, so it never earns the offer.
  private func isSameServer(_ a: URL, _ b: URL) -> Bool {
    a.host(percentEncoded: false)?.lowercased() == b.host(percentEncoded: false)?.lowercased()
      && (a.port ?? 443) == (b.port ?? 443)
  }
}

extension BrowserTab: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    hangRecovery.sawLife()

    guard let url = navigationAction.request.url else {
      decisionHandler(.cancel)
      return
    }

    let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

    if isMainFrame {
      pendingMainURL = url
      keepRecordBeforeLoad()
    }

    // WebKit reports a script's click as a followed link, so only a real mouse-up seen in the view
    // makes a link the user's. Every link decision takes the note, whatever it loads, so a click
    // on one link cannot be spent on another. A link in a subframe is never the user's, since the
    // page chose that frame.
    let verdict =
      navigationAction.navigationType == .linkActivated ? gesture.take(at: clock()) : nil
    let followedByUser = verdict?.counts == true && navigationAction.sourceFrame.isMainFrame

    if let verdict {
      linkDecisions = Array((linkDecisions + ["\(url.lastPathComponent) \(verdict)"]).suffix(8))
    }

    if followedByUser {
      loadOrigin = .user
      windowGesture.noteMouseUp(at: clock())
    }

    // A Cmd-click that WebKit delivers as a navigation, not as a new window, opens a tab in this
    // pane. The real mouse-up gate has already decided the click is the user's, so a page's own
    // script click carrying the modifier never opens one.
    if followedByUser, isMainFrame, navigationAction.targetFrame != nil,
      navigationAction.modifierFlags.contains(.command), Self.isWebAddress(url)
    {
      _ = windowGesture.consume(at: clock())

      gate.cancelledAddress = url.absoluteString
      decisionHandler(.cancel)
      delegate?.tab(self, openInNewTab: url)
      return
    }

    let byUserAction = userNavigation.decideAction(
      followedByUser: followedByUser, isMainFrame: isMainFrame,
      isRedirectLike: navigationAction.navigationType == .other)

    if navigationAction.shouldPerformDownload {
      switch SchemePolicy.decideDownload(url) {
      case .allow:
        // WebKit reports the navigation a download replaced as an interrupted load. The download
        // has its own outcome, so the load stays quiet.
        decideDownload(url, name: url.lastPathComponent, byUser: byUserAction) { allowed in
          decisionHandler(allowed ? .download : .cancel)
        }

      case .refuse(let refusal):
        cancel(url, notice: refusal.message(for: url.absoluteString), decisionHandler)
      }

      return
    }

    switch SchemePolicy.decide(url, source: .page, isMainFrame: isMainFrame) {
    case .allow:
      break

    case .refuse(let refusal):
      if navigationAction.navigationType == .linkActivated,
        case .unsupported(let scheme) = refusal, AppHandoff.mayHandOff(scheme: scheme)
      {
        gate.cancelledAddress = url.absoluteString
        decisionHandler(.cancel)

        if followedByUser {
          delegate?.tab(self, handOff: url)
        } else {
          delegate?.tab(self, notice: .warning, text: Self.unattendedHandOff(url))
        }

        return
      }

      cancel(url, notice: refusal.message(for: url.absoluteString), decisionHandler)
      return
    }

    // A reload, a swipe, a menu Reload, and a history step can each land on a form post. WebKit
    // reports the reload and the resubmit with their own types, and a history step as a step with
    // the post's method. One gate here covers every path that would send the form again. A form's
    // first submission, and a redirect it follows, are not these types.
    let intent = gate.takeIntent(isMainFrame: isMainFrame)

    let staysInDocument = isMainFrame && Self.staysInDocument(navigationAction, from: webView.url)
    let replacesDocument =
      isMainFrame && navigationAction.targetFrame != nil && !staysInDocument

    // A frame, a window, or a step within the document leaves the page where it is, with whatever
    // activation it holds, so only a load that replaces the page may turn fullscreen on for itself.
    let decide: @MainActor @Sendable (WKNavigationActionPolicy) -> Void = { [weak self] policy in
      guard policy == .allow, replacesDocument, let self else {
        decisionHandler(policy)
        return
      }

      fullscreen.loadStarting { decisionHandler(.allow) }
    }

    if isMainFrame, ResendGate.repeatsPost(navigationAction) {
      resendOrRefuse(url, navigationAction, intent: intent, decide)
      return
    }

    if isMainFrame {
      gate.lastMainFrameMethod = navigationAction.request.httpMethod ?? "GET"
    }

    guard isMainFrame, Self.isWebAddress(url), !staysInDocument else {
      if isMainFrame, !staysInDocument { blocking.noteNavigation() }

      decide(.allow)
      return
    }

    allowAfterRulesAreReady(url, decide)
  }

  /// Whether a main-frame navigation only moves within the document on screen, such as a link to a
  /// fragment. No new document replaces the page, so the rule lists have nothing to prepare for.
  /// A reload is never one, and neither is a load of a different address.
  static func staysInDocument(_ action: WKNavigationAction, from current: URL?) -> Bool {
    guard action.navigationType != .reload, let current,
      let target = action.request.url, target.fragment != nil,
      (action.request.httpMethod ?? "GET") == "GET"
    else { return false }

    return Self.withoutFragment(target) == Self.withoutFragment(current)
  }

  nonisolated private static func withoutFragment(_ url: URL) -> URL? {
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)

    parts?.fragment = nil

    return parts?.url
  }

  /// Allows a main-frame load of a web address once the rule lists are prepared. A tab with
  /// blocking off, and a catalog that is ready, answer at once. Any other load waits, bounded, and
  /// a failure or timeout shows why and leaves the page where it was. Nothing is sent meanwhile.
  private func allowAfterRulesAreReady(
    _ url: URL,
    _ decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    blocking.gate { [weak self] outcome in
      guard let self else {
        decisionHandler(.cancel)
        return
      }

      switch outcome {
      case .proceed:
        blocking.noteNavigation()
        decisionHandler(.allow)

      case .superseded:
        decisionHandler(.cancel)

      case .failed(let reason):
        cancel(
          url,
          notice: "Did not load \(AddressDisplay.bounded(url.absoluteString)). \(reason) "
            + "Load it again to retry, open Window > Content Blocking Lists to see why, "
            + "or turn blocking off in this tab.",
          decisionHandler)
      }
    }
  }

  /// A response the browser cannot show, or one the server marks as an attachment, becomes a
  /// download. That holds for a frame too, since a subframe's attachment has nowhere to show.
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
  ) {
    hangRecovery.sawLife()

    guard let url = navigationResponse.response.url else {
      decisionHandler(.allow)
      return
    }

    if navigationResponse.isForMainFrame {
      hsts.noteResponse(
        from: url,
        header: (navigationResponse.response as? HTTPURLResponse)?
          .value(forHTTPHeaderField: "Strict-Transport-Security"))
    }

    let disposition = (navigationResponse.response as? HTTPURLResponse)?
      .value(forHTTPHeaderField: "Content-Disposition")?
      .trimmingCharacters(in: .whitespaces).lowercased()
    let isAttachment = disposition?.hasPrefix("attachment") ?? false

    let byUser = userNavigation.response(isMainFrame: navigationResponse.isForMainFrame)

    guard navigationResponse.canShowMIMEType, !isAttachment else {
      switch SchemePolicy.decideDownload(url) {
      case .allow:
        decideDownload(url, name: navigationResponse.response.suggestedFilename, byUser: byUser) {
          allowed in
          decisionHandler(allowed ? .download : .cancel)
        }

      case .refuse(let refusal):
        gate.cancelledAddress = url.absoluteString
        delegate?.tab(self, notice: .warning, text: refusal.message(for: url.absoluteString))
        decisionHandler(.cancel)
      }

      return
    }

    if navigationResponse.isForMainFrame {
      blocking.beforeResponse(on: webView.configuration.userContentController)
    }

    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    loadTurnedIntoDownload()
    adopt(download)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    loadTurnedIntoDownload()
    adopt(download)
  }

  /// Decides a download the policy allows. A download of the user's own click or load starts at
  /// once. The first few that a page starts by itself start as well. The next one waits for the
  /// pane's question, and a refused page has its downloads cancelled at the decision, where
  /// cancelling is safe.
  private func decideDownload(
    _ url: URL, name: String?, byUser: Bool, resolve: @escaping @MainActor (Bool) -> Void
  ) {
    let answer: @MainActor (Bool) -> Void = { [weak self] allowed in
      self?.gate.cancelledAddress = url.absoluteString
      resolve(allowed)
    }

    if byUser {
      answer(true)
      return
    }

    switch downloadHold.phase {
    case .granted:
      answer(true)

    case .refused:
      answer(false)

    case .waiting, .asking:
      holdDownload(DownloadHold.Held(name: name, resolve: answer))

    case .counting:
      guard !downloadHold.countStart() else {
        answer(true)
        return
      }

      guard delegate != nil else {
        answer(false)
        return
      }

      holdDownload(DownloadHold.Held(name: name, resolve: answer))
      downloadHold.setPhase(.waiting)
      delegate?.tabNeedsDownloadQuestion(self)
    }
  }

  private func holdDownload(_ decision: DownloadHold.Held) {
    if !downloadHold.hold(decision) { decision.resolve(false) }
  }

  /// The user let the page download until its next load. Every held decision starts its download.
  func grantDownloads() {
    downloadHold.setPhase(.granted)

    for decision in downloadHold.takeHeld() { decision.resolve(true) }
  }

  /// The user refused. Every held decision is cancelled, and the page's further downloads are
  /// cancelled until its next load. Returns how many were held.
  @discardableResult
  func refuseDownloads() -> Int {
    downloadHold.setPhase(.refused)

    let held = downloadHold.takeHeld()

    for decision in held { decision.resolve(false) }

    return held.count
  }

  /// Cancels every held decision and forgets the page's count. A close, a loss of the web view, or
  /// a new load ends what the page asked for, so nothing waits on a handler that has no page.
  private func resetDownloads() {
    let held = downloadHold.takeHeld()

    downloadHold.reset()

    for decision in held { decision.resolve(false) }
  }

  /// Downloads the link the user chose from the context menu. Choosing the item is the user's own
  /// act, so the download starts at once, without the free limit that a page's own downloads meet.
  /// WebKit's menu action for this item starts a download that no delegate hook sees, so the
  /// browser starts the download itself and adopts it.
  func downloadLinkedFile(from lookup: Task<URL?, Never>) {
    download(from: lookup, missing: "No link was found where you clicked.")
  }

  /// Downloads the image the user chose from the context menu, on the same terms as a linked file.
  func downloadImage(from lookup: Task<URL?, Never>) {
    download(from: lookup, missing: "No image was found where you clicked.")
  }

  private func download(from lookup: Task<URL?, Never>, missing: String) {
    Task { [weak self] in
      let found = await lookup.value

      guard let self, !isClosed else { return }

      guard let url = found else {
        delegate?.tab(self, notice: .warning, text: missing)
        return
      }

      switch SchemePolicy.decideDownload(url) {
      case .allow:
        webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
          self?.adopt(download)
        }

      case .refuse(let refusal):
        delegate?.tab(self, notice: .warning, text: refusal.message(for: url.absoluteString))
      }
    }
  }

  /// A download no pane holds would run with nobody to name it, so a tab with no delegate ends it.
  private func adopt(_ download: WKDownload) {
    guard let delegate else {
      download.cancel { _ in }
      return
    }

    delegate.tab(self, download: download)
  }

  /// Whether the entry the navigation lands on is one this tab saw a form post produce. WebKit
  /// has already made the target the current entry when the gate runs, so the entry's identity
  /// answers. A tab restored or reopened from history has seen none, so its post results never
  /// qualify, whatever address a seen post had.
  private func landsOnSeenPost() -> Bool {
    guard isMaterialized, let item = webView.backForwardList.currentItem else { return false }

    return gate.isPostResult(item)
  }

  /// The one place a form can be sent again. The user is asked, and the navigation waits for the
  /// answer. Only a repeat the applet's own Reload, Back, or Forward started can ask, and only
  /// onto a post this tab saw a form produce. Every other repeat is refused with no question. That
  /// covers a page's script, a swipe, which cannot be told from a script, a background tab, and a
  /// restored tab. A second repeat while one question is open is cancelled, not queued.
  private func resendOrRefuse(
    _ url: URL, _ action: WKNavigationAction, intent asked: ResendGate.Intent?,
    _ decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    let address = AddressDisplay.bounded(url.absoluteString)

    guard ResendGate.intent(asked, covers: action), landsOnSeenPost(), let delegate else {
      cancel(
        url,
        notice:
          "Did not load \(address). The page came from a form, and loading it again would send the form again.",
        decisionHandler)
      return
    }

    guard !gate.isAsking else {
      gate.cancelledAddress = url.absoluteString
      decisionHandler(.cancel)
      return
    }

    let pending = PendingResend(decisionHandler)

    gate.hold(pending)

    let request = AppletConfirmation(
      title: "Send the form again?",
      detail: "\u{201C}\(address)\u{201D} came from a form. Loading it again sends the form to "
        + "the site a second time, which can repeat what the first one did.",
      confirmTitle: "Send Again", cancelTitle: "Cancel")

    Task { @MainActor [weak self, weak delegate] in
      var allowed = false

      if let self, let delegate {
        allowed = await delegate.tab(self, confirm: request)
      }

      guard let self else {
        pending.resolve(.cancel)
        return
      }

      gate.release(pending)

      if allowed, !pending.isResolved {
        allowAfterRulesAreReady(url) { pending.resolve($0) }
      } else {
        if !pending.isResolved { gate.cancelledAddress = url.absoluteString }

        pending.resolve(.cancel)
      }
    }
  }

  private func cancel(
    _ url: URL, notice text: String,
    _ decisionHandler: @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    gate.cancelledAddress = url.absoluteString
    delegate?.tab(self, notice: .warning, text: text)
    decisionHandler(.cancel)
  }

  private static func isWebAddress(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }

    return scheme == "http" || scheme == "https"
  }

  private static func unattendedHandOff(_ url: URL) -> String {
    "Did not open \(AddressDisplay.bounded(url.absoluteString)). A page can open another app only "
      + "from a click on its link, and this was not one."
  }

  /// A new load began, so an earlier error page no longer describes the pane. A failure of this
  /// load builds its own page when it earns one. Without this, a failed Back or a failed page
  /// navigation that builds none would leave the old offer over the pane.
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    hangRecovery.sawLife()
    fullscreen.loadNamed(navigation)

    userNavigation.started()
    endHandOff()
    record(
      .navigationStarted,
      BrowserEventFields.address((pendingMainURL ?? webView.url)?.absoluteString ?? ""))

    let hadFailedAddress = failedLoad != nil

    failedLoad = nil

    guard let page = errorPage else {
      if hadFailedAddress { delegate?.tabDidChange(self) }
      return
    }

    if case .formNotSent = page { return }

    loadState = loadState.withoutError()
    delegate?.tabDidChange(self)
  }

  func webView(
    _ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    hangRecovery.sawLife()
    fullscreen.loadRedirected(navigation)
    record(.serverRedirect, BrowserEventFields.address(pendingMainURL?.absoluteString ?? ""))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    hangRecovery.sawLife()

    gate.intent = nil
    navigationGeneration += 1
    fullscreen.documentChanged()
    blocking.didCommit(on: webView.configuration.userContentController)
    committed()
    stateChanged()
    record(.navigationCommitted, BrowserEventFields.address(webView.url?.absoluteString ?? ""))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    hangRecovery.sawLife()
    fullscreen.loadEnded(navigation)
    historyChanged()
    record(.navigationFinished, BrowserEventFields.address(webView.url?.absoluteString ?? ""))
  }

  /// A page's content process ended, by a crash or because the system reclaimed its memory. The tab
  /// handles its own web view and nothing else's, since a pop-up that shares its opener's process
  /// gets its own call.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === current, !isClosed else { return }

    lose(recovering: false)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    hangRecovery.sawLife()
    fullscreen.loadEnded(navigation)

    userNavigation.end()

    gate.intent = nil
    blocking.didFailProvisional(on: webView.configuration.userContentController)
    recordFailure(error, for: nil)
    report(error, for: nil, isProvisional: true)
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
  ) {
    hangRecovery.sawLife()
    fullscreen.loadEnded(navigation)

    userNavigation.end()

    gate.intent = nil
    recordFailure(error, for: webView.url)
    report(error, for: webView.url)
  }
}

extension BrowserTab: WKUIDelegate {
  /// Camera and microphone are denied. This is the backstop. The app has no usage strings, so WebKit
  /// hides the native API, and `MediaCaptureScript` answers a page's request. With usage strings,
  /// WebKit asks macOS before this method, so it cannot keep a system prompt away.
  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
  ) {
    hangRecovery.sawLife()

    decisionHandler(.deny)
  }

  /// A page's own window, or a link that opens one, becomes a tab built from WebKit's
  /// configuration. The browser turns off `javaScriptCanOpenWindowsAutomatically`, so a script with
  /// no user gesture never reaches this method. The applet may still refuse, as for a scheme the
  /// browser does not load, or when scripts have opened too many tabs. A window the user asked
  /// for, with a real click or a menu choice, passes `byUser` and is never refused for the limit.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    hangRecovery.sawLife()

    let byUser = windowGesture.consume(at: clock())

    if byUser { loadOrigin = .user }

    return delegate?.tab(
      self, openWindowWith: configuration, for: navigationAction, byUser: byUser,
      program: programInput
    )?.webView
  }

  func webViewDidClose(_ webView: WKWebView) {
    hangRecovery.sawLife()

    delegate?.tabDidRequestClose(self)
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable () -> Void
  ) {
    present(.alert, message, frame) { _ in completionHandler() }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    present(.confirm, message, frame) { completionHandler($0 == .accepted) }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    present(.prompt(defaultText: defaultText ?? ""), prompt, frame) { answer in
      if case .text(let text) = answer {
        completionHandler(text)
      } else {
        completionHandler(nil)
      }
    }
  }

  /// The user chose to stop this page's dialogs. Every later dialog is dismissed until the page
  /// loads again.
  func stopDialogs() {
    dialogsStopped = true
  }

  /// Hands a dialog to the applet, which owns its answer. Once the user has stopped the page's
  /// dialogs, the rest are dismissed and the user hears so once. A tab with no applet dismisses
  /// at once, since WebKit must hear back from every dialog exactly once.
  private func present(
    _ kind: PageDialog.Kind, _ message: String, _ frame: WKFrameInfo,
    completion: @escaping @MainActor (PageDialog.Answer) -> Void
  ) {
    hangRecovery.sawLife()

    let dialog = PageDialog(
      kind: kind, message: message,
      source: frame.request.url?.host(percentEncoded: false) ?? "", tab: self,
      offersToStop: dialogsThisLoad >= 1, completion: completion)

    guard let delegate else {
      dialog.answer(.dismissed)
      return
    }

    dialogSerial += 1

    let eventID = "d\(dialogSerial)"

    dialog.eventID = eventID

    guard !dialogsStopped else {
      dialog.answer(.dismissed)
      recordDialog(dialog, id: eventID, answered: true)

      if !warnedAboutDialogs {
        warnedAboutDialogs = true
        delegate.tab(
          self, notice: .warning,
          text:
            "You stopped dialogs from this page. The browser dismisses them until it loads again.")
      }

      return
    }

    dialogsThisLoad += 1

    let held = delegate.tab(self, present: dialog)

    recordDialog(dialog, id: eventID, answered: !held)
  }

  /// Tells a controller that a dialog opened. A dialog the browser dismissed at once, over the
  /// held limit or after the user stopped the page's dialogs, says so, and answering it is an
  /// error.
  private func recordDialog(_ dialog: PageDialog, id: String, answered: Bool) {
    let cut = BrowserEventFields.cut(dialog.message, to: BrowserEventLimits.messageBytes)

    record(
      .dialogOpened,
      [
        "dialog": .string(id), "type": .string(dialog.kind.eventName),
        "message": .string(cut.text), "message-truncated": .bool(cut.wasCut),
        "answered": .bool(answered),
      ])
  }
}

extension BrowserTab: HangRecoveryOwner {
  var watchedView: WKWebView? { current }

  var holdsDialog: Bool { delegate?.tabHoldsDialog(self) == true || isPausedByDebugger }

  var servesWaitingDialog: Bool { PageWaits.tab(keeping: self) != nil }

  var canAsk: Bool { delegate != nil }

  func askToReplace() async -> Bool {
    guard let delegate else { return false }

    return await delegate.tab(confirmReplacingUnresponsive: self)
  }
}

extension BrowserTab {
  /// What the tab holds in memory, for the Pane Inspector. It reads stored properties only. It never
  /// touches `webView`, whose getter builds the view, so a restored tab nobody looked at stays
  /// without a web view and a content process.
  var inspectionFields: [AppletInspectionField] {
    let state: String

    switch loadState {
    case .idle: state = "idle"
    case .stopped: state = "stopped"
    case .loading: state = "loading"
    }

    return [
      .text("url", "Current address", currentURL?.absoluteString),
      .text("committed-url", "Committed address", committedURL?.absoluteString),
      .flag("security-warning", "Security warning", showsSecurityWarning),
      .text("load-state", "Load state", state),
      .number("history-bytes", "Stored history bytes", loadState.history?.count),
      .flag("loading", "Loading now", isLoading),
      .text("load-origin", "Load origin", "\(loadOrigin)"),
      AppletInspectionField("error-page", "Error page", errorPage.map(\.inspectionValue) ?? .none),
      .flag("materialized", "Web view built", isMaterialized),
      .number("generation", "Content generation", generation),
    ]
  }
}

extension LoadErrorPage {
  /// The page as a record of its kind and the values it carries.
  fileprivate var inspectionValue: AppletInspectionField.Value {
    switch self {
    case .offerHTTP(let host, let typed):
      return .json(
        .object([
          "kind": .string("offer-http"), "host": .string(host), "typed": .string(typed),
        ]))

    case .certificate(let host, let reason):
      return .json(
        .object(["kind": .string("certificate"), "host": .string(host), "reason": .string(reason)]))

    case .refusedStoredAddress(let address, let refusal):
      return .json(
        .object([
          "kind": .string("refused-stored-address"), "address": .string(address),
          "refusal": .string("\(refusal)"),
        ]))

    case .contentStopped(let address, let fromForm):
      return .json(
        .object([
          "kind": .string("content-stopped"), "address": .string(address),
          "fromForm": .bool(fromForm),
        ]))

    case .formNotSent(let address):
      return .json(.object(["kind": .string("form-not-sent"), "address": .string(address)]))
    }
  }
}
