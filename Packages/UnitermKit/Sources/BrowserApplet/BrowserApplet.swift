import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import DirectoryResolution
import Preferences
import StatusKit
import Theme
import WebKit

/// Shows web pages in a pane, with tabs, back, forward, and reload buttons, and an address bar.
///
/// WebKit owns the page and its process. The applet owns the tabs, the address bar, the notices,
/// and the description. The description holds each tab's last committed address and title and the
/// selected tab. `describe()` also reads WebKit's history record from each open tab for the
/// undo-only part. That read is synchronous and never reaches the network. The tab bar, the
/// toolbar, and the page follow the selected tab.
///
/// Every load passes `SchemePolicy` first. A typed address, a restored tab, and a page's own
/// navigation each have a source, and the policy is the one place that says what that source may
/// load. A refused address leaves the page where it was.
@MainActor
public final class BrowserApplet: Applet, TabOpening, URLTabOpening, GroupMarkedTabOwning,
  BrowserTabDelegate,
  BrowserDownloadsDelegate, PageWaitListener, TabSelecting
{
  /// The type of the description this applet writes and restores.
  public nonisolated static let descriptionTypeID = BrowserDescription.typeID

  public let typeID = BrowserApplet.descriptionTypeID
  public weak var host: (any AppletHost)?

  public private(set) var title = BrowserApplet.untitled
  public private(set) var segments: [AppletSegment] = []

  /// The tabs the host sees: a read-through view of `store`.
  public let publishedTabs: AppletTabList

  /// The published entry of every tab, in the order of `tabs`. `splice` is its only writer.
  let store: AppletTabStore

  /// Each tab by its ID. `splice` is its only writer.
  private(set) var tabByID: [AppletTabID: BrowserTab] = [:]

  /// How many tabs in the pane a script opened. `splice` keeps it.
  private(set) var scriptOpenedCount = 0

  /// How many tab titles the pane has recomputed for the tab list since it was made.
  private(set) var titleCleanings = 0

  /// How many group members `endOfScriptGroup` has read since the pane was made.
  private(set) var scriptGroupReads = 0

  private static let untitled = "Browser"

  let content = BrowserView()

  /// Every tab, in the order the bar shows them. It is never empty. Only `splice` writes it. The
  /// observer names no old value, so a write never copies the array.
  private(set) var tabs: [BrowserTab] {
    didSet { savedStateChanged() }
  }

  private(set) var selectedIndex: Int {
    didSet {
      savedStateChanged()

      if tabs.indices.contains(selectedIndex) { store.selected = tabs[selectedIndex].id }
    }
  }

  /// The tabs the user closed, newest first. They hold inert data only. A closed tab's web view is
  /// gone, and its history is WebKit's opaque record.
  private var closedTabs: [BrowserDescription.ClosedTab] = []

  let dataStore: WKWebsiteDataStore
  let services: BrowserServices
  var alerts = AppletAlerts()

  /// The pane's downloads. The pane holds them, not the tab.
  let downloads: BrowserDownloads

  /// The JavaScript dialogs the pane's pages raised that the user has not answered.
  let dialogs = PageDialogs()

  /// How a capture reaches WebKit. A test replaces it to stand in for a snapshot that never
  /// completes.
  var webCapture = WebPageCapture.live

  /// The most tabs scripts may have open at once in one pane before the pane asks. WebKit lets a
  /// script that holds a user gesture open as many windows as it asks for, and each is a web view
  /// and a content process. A tab the user asked for, with a real click or a menu choice, neither
  /// counts nor is refused. A policy value with no setting.
  static let popupLimit = 10

  /// Whether a question is up for the user. The window shows a second question after the first, so
  /// a queued one could outlive the tab it asked about. A question that finds another up is refused
  /// instead, the way its own kind already is. The question about more script-opened tabs is the
  /// exception: it keeps its list and asks again once this clears.
  var isQuestionUp = false {
    didSet {
      guard oldValue, !isQuestionUp else { return }

      Task { @MainActor [weak self] in
        self?.askAboutScriptTabs()
        self?.askAboutDownloads()
      }
    }
  }
  private(set) var started = false
  private(set) var closed = false

  /// The typed text the first tab takes at `start`, and nothing after.
  private var pendingSeed: String?

  /// What the host last heard about, so an unchanged refresh stays quiet.
  private var lastReported = Reported()

  /// Counts each change to the unsent-input marks. The window shows them, so a change reports.
  private var unsentGeneration = 0

  /// The tabs controllers opened, by the grant that opened each. A tab a page opened, a tab
  /// reopened with Cmd-Shift-T, and a restored tab never enter it. It empties when the pane's
  /// control moves to a new generation and when a grant ends. After a new generation, the host gives
  /// the tabs the group's owner opened back to that owner while the pane is remote-controlled,
  /// through `handMarkedTabs(to:)`.
  ///
  /// Every writer in the module goes through `setOwner` and `setOwners`, which do the work for the
  /// tabs they name. Assigning the whole table, as a test does, changes the tabs that differ.
  var tabOwners: [AppletTabID: AppletCaller] {
    get { ownerTable }
    set { replaceOwners(newValue) }
  }

  private(set) var ownerTable: [AppletTabID: AppletCaller] = [:]

  /// The tabs each grant owns, so a grant's end finds its tabs without a walk.
  private var tabsByOwner: [AppletCaller: Set<AppletTabID>] = [:]

  /// Tabs a run scripted that its end spared, for unsent input or a post result. Each keeps a marker
  /// while the document on screen is one the run scripted.
  var sparedTabs: Set<AppletTabID> = []

  /// Tabs whose rebuild waits for an open dialog. They show the marker meanwhile.
  var rebuildWaiting: Set<AppletTabID> = []

  /// Pop-ups a scripted page opened while a run lived, by the grant that scripted the page.
  var popupOwners: [AppletTabID: AppletCaller] = [:]

  /// The run-start record of service worker registrations, per grant.
  let workers = ServiceWorkerLedger()

  /// How each run's worker removal ended, newest last. A removal that did not finish in its bound is
  /// recorded as timed out.
  var workerRemovals: [WorkerRemoval] = []

  /// How the record reads and removes registrations. A test replaces it.
  lazy var serviceWorkerData = ServiceWorkerData.live(dataStore)

  /// Called from the task that serializes a result, so a test can see which thread it runs on.
  var onConvert: (@Sendable () -> Void)?

  /// Save Tabs As: the save in flight and the hooks a test replaces.
  var tabSaving = TabSaving()

  /// The results of the scripts controllers ran, under handles. A result finishes outside the event
  /// buffer, so no burst of events can push it out.
  private(set) lazy var results = ResultStore(limits: services.resultLimits)

  public func shareResults(_ budget: ResultBudget) {
    results.share(budget)
  }

  /// The power each handle's result is read under. A handle made by a script is read by browser
  /// script, and a later kind of work names its own.
  var resultPowers: [String: AppletCommandPermission] = [:]

  /// The PDFs and finds still waiting on WebKit, with the tab each runs in. A page process that
  /// ends fails them, since WebKit may never complete a call to it.
  var pendingOutputs: [String: (tab: AppletTabID, command: String)] = [:]

  /// The page events of the tabs controllers opened, and the next-events calls waiting on them.
  private(set) lazy var eventHub = BrowserEventHub(
    limits: services.eventLimits, scheduler: services.waitScheduler)

  /// The handles the last changes of control ended, so a command that names one is told why.
  let endedHandles = EndedHandles()

  /// The raw events of the tabs controllers opened, in rings of their own, and the calls waiting on
  /// them.
  private(set) lazy var rawHub = BrowserRawHub(
    limits: services.rawLimits, scheduler: services.waitScheduler)

  /// The grants that can act on the pane now, as the host last told. A tab carries the authority
  /// marker when its owner is among them.
  var authority = PaneAuthority.none

  /// The generation of the control the pane last heard about.
  var controlGeneration: UInt64?

  /// Where the applet emits events. The browser emits none, and closes the outlet with the pane.
  public let events = AppletEventOutlet()

  /// What the host last heard about. The saved-state revision, the pane's title, its segments,
  /// the unsent marks, the dialog count, and the selection are the whole of it, since the tabs
  /// report themselves through their entries.
  private struct Reported {
    var revision: UInt64?
    var title = ""
    var segments: [AppletSegment] = []
    var unsent = 0
    var dialogs = 0
    var selected: AppletTabID?
    var tabCount = 0
  }

  /// The selected tab.
  var tab: BrowserTab { tabs[selectedIndex] }

  /// A pane that has loaded nothing. `dataStore` holds the pane's cookies and site data. It has no
  /// default, so a construction site that forgets it does not compile, and no pane reaches WebKit's
  /// app-wide store by accident. The host passes the same store and the same `services` to every
  /// pane it builds, new or restored.
  ///
  /// `seed` is text the user could have typed in the address bar. The first tab takes it at `start`
  /// as typed input, so search text searches and an app address asks. Without one the pane starts
  /// at `about:blank`.
  public convenience init(
    dataStore: WKWebsiteDataStore, services: BrowserServices, seed: String? = nil
  ) {
    self.init(
      dataStore: dataStore, services: services,
      tabs: [
        BrowserTab(
          id: .make(), record: BrowserDescription.Tab(),
          dataStore: dataStore, hsts: services.hsts, blocking: services.makeTabBlocking(),
          clock: services.clock, hang: services.hang)
      ],
      selected: 0, closed: [])

    pendingSeed = seed
  }

  /// Restores a pane from its description. Nothing loads until `start`, and then only the selected
  /// tab, and only while the pane is attached. A description this build cannot read is refused.
  public convenience init(
    restoring description: AppletDescription, dataStore: WKWebsiteDataStore,
    services: BrowserServices
  ) throws {
    try self.init(
      restored: BrowserRestoreValue(description), dataStore: dataStore, services: services)
  }

  /// The restore a launch uses. The value came from the step, which ran off the main thread.
  convenience init(
    restored value: BrowserRestoreValue, dataStore: WKWebsiteDataStore, services: BrowserServices
  ) {
    self.init(
      dataStore: dataStore, services: services,
      tabs: zip(zip(value.description.tabs, value.recordTrees), value.tabStates).map {
        pair, state in
        BrowserTab(
          id: .make(), record: pair.0, encoded: pair.1, dataStore: dataStore, hsts: services.hsts,
          blocking: services.makeTabBlocking(), clock: services.clock, restoredState: state,
          hang: services.hang)
      },
      selected: value.description.selected, closed: value.closedTabs)
  }

  /// A pane that opens the tabs a tab file listed, in order, with the file's tab selected. The
  /// records and their trees were built off the main thread by the prepare step, and the file is
  /// not read again. Nothing loads until `start`, and then only the selected tab. Each other tab
  /// loads when it is first selected, as a restored tab does.
  convenience init(
    opening prepared: PreparedTabs, dataStore: WKWebsiteDataStore, services: BrowserServices
  ) {
    self.init(
      dataStore: dataStore, services: services,
      tabs: zip(prepared.tabs, prepared.trees).map { record, tree in
        BrowserTab(
          id: .make(), record: record, encoded: tree, dataStore: dataStore, hsts: services.hsts,
          blocking: services.makeTabBlocking(), clock: services.clock, hang: services.hang)
      },
      selected: prepared.selected, closed: [])
  }

  /// The restore pair the app registers.
  public static func restoration(
    dataStore: WKWebsiteDataStore, services: BrowserServices
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: descriptionTypeID,
      step: { try BrowserRestoreValue($0) },
      build: { BrowserApplet(restored: $0, dataStore: dataStore, services: services) })
  }

  private init(
    dataStore: WKWebsiteDataStore, services: BrowserServices, tabs: [BrowserTab], selected: Int,
    closed: [BrowserDescription.ClosedTab]
  ) {
    self.dataStore = dataStore
    self.services = services
    self.downloads = BrowserDownloads(
      directory: services.downloadsDirectory, files: services.downloadFiles,
      sweeper: services.downloadSweeper, clock: services.clock,
      cancelGrace: services.downloadCancelGrace)
    self.tabs = tabs
    self.selectedIndex = selected
    self.closedTabs = Array(closed.prefix(BrowserDescription.closedTabDepth))

    store = AppletTabStore(entries: tabs.map(\.entry), selected: tabs[selected].id)
    publishedTabs = AppletTabList(following: store)
    tabByID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
    scriptOpenedCount = tabs.filter(\.isScriptOpened).count

    store.details = { _ in [] }

    for tab in tabs { publish(tab) }

    _ = store.takeChange()

    downloads.delegate = self

    wire()
    refresh(.none)
  }

  public var view: NSView { content }

  /// True while a tab holds edited form input or a download is in flight, and nothing else.
  public var isRunningSomething: Bool {
    downloads.isRunning || tabs.contains { $0.hasUnsentInput }
  }

  /// Each tab with edited input by its title, which a page chose and is cleaned, and each download
  /// by its file name.
  public var runningLabels: [String] {
    let labels =
      tabs.filter(\.hasUnsentInput).map(Self.title(of:))
      + downloads.runningNames.map { RunningLabel.clean($0, fallback: DownloadName.fallback) }

    guard labels.count > Self.labelLimit else { return labels }

    return Array(labels.prefix(Self.labelLimit)) + ["and \(labels.count - Self.labelLimit) more"]
  }

  /// The most running things a dialog names. A page can start many downloads.
  private static let labelLimit = 10

  private func wire() {
    for tab in tabs { tab.delegate = self }

    showSelectedTab(replacingEdit: false)

    content.onBack = { [weak self] in self?.goBack() }
    content.onForward = { [weak self] in self?.goForward() }
    content.onReload = { [weak self] in self?.reload() }
    content.onToggleBlocking = { [weak self] in self?.toggleBlocking() }
    content.onSubmit = { [weak self] text in self?.submit(address: text) }
    content.onLoadOverHTTP = { [weak self] in self?.loadOverHTTP() }
    content.onDropFiles = { [weak self] files in
      guard let self else { return }

      host?.applet(self, openFiles: files)
    }
    content.tabBar.onSelect = { [weak self] id in _ = self?.selectTab(id: id) }
    content.tabBar.onClose = { [weak self] id in
      guard let self, tabByID[id] != nil else { return }

      Task { @MainActor [weak self] in _ = await self?.closeTabs(ids: [id]) }
    }
    content.tabBar.onMenu = { [weak self] id in
      guard let self else { return nil }

      return self.host?.applet(self, menuForTab: id)
    }
    content.tabBar.onNew = { [weak self] in self?.openTab() }
    content.dialogView.onAnswer = { [weak self] dialog, answer in
      self?.answer(dialog, with: answer)
    }
    content.dialogView.onStop = { [weak self] dialog in self?.stopDialogs(from: dialog) }
    content.pauseView.onResume = { [weak self] in self?.tab.resumeFromPane() }
    content.pauseView.onStop = { [weak self] in self?.tab.stopFromPane() }
    content.pauseView.onReload = { [weak self] in self?.tab.recoverFromStoppedDebugger() }
    content.pageWaitsOn = { [weak self] view in
      guard let self, let shown = tab(showing: view) else { return nil }

      return pageBlock(of: shown, for: nil)
    }

    PageWaits.listen(self)
  }

  /// Puts the selected tab's page, buttons, warning, and address on screen. The web view reports
  /// no change until it loads something, so the buttons take their state here. Without it a new
  /// pane shows Back and Forward enabled.
  func showSelectedTab(replacingEdit: Bool) {
    let tab = self.tab

    content.show(page: tab.webView)
    content.show(
      canGoBack: tab.canGoBack, canGoForward: tab.canGoForward, isLoading: tab.isLoading)
    content.show(securityWarning: tab.showsSecurityWarning)
    content.show(blockingBypassed: tab.blocking.bypassed)
    content.show(error: tab.errorPage)
    syncPause()
    content.show(address: Self.address(of: tab), replacingEdit: replacingEdit)
  }

  // MARK: Lifecycle

  public func start(origin: StartOrigin) {
    guard !started, !closed else { return }

    started = true

    for tab in tabs { tab.loadOrigin = origin.loadOrigin }

    if let seed = pendingSeed {
      pendingSeed = nil
      commit(address: seed, in: tab, caller: .program)
    }

    loadIfNeverLoaded()
  }

  /// Begins a tab's first load from the address it stores, after the rule for a restored tab. A
  /// refused address leaves the tab blank with an explanation, and keeps the stored address.
  private func loadStored(_ tab: BrowserTab) {
    guard let stored = tab.record.url else {
      tab.loadStored(nil)
      return
    }

    guard let url = URL(string: stored) else {
      tab.refuseStoredAddress(stored, .notAnAddress)
      return
    }

    switch SchemePolicy.decide(url, source: .restored) {
    case .allow:
      tab.loadStored(url)

    case .refuse(let refusal):
      tab.refuseStoredAddress(stored, refusal)
    }
  }

  public func close() {
    closed = true
    endSaves(of: nil)
    events.close()
    eventHub.close()
    rawHub.close()
    forgetResults(all: true)

    for owner in Set(tabOwners.values).union(popupOwners.values) { endWorkers(of: owner) }

    downloads.cancelAll()
    dialogs.dismissAll()
    content.dialogView.hide()
    content.pauseView.hide()

    for tab in tabs {
      tab.close()
      tab.delegate = nil
    }

    content.onBack = {}
    content.onForward = {}
    content.onReload = {}
    content.onToggleBlocking = {}
    content.onSubmit = { _ in }
    content.onLoadOverHTTP = {}
    content.onDropFiles = { _ in }
    content.tabBar.onSelect = nil
    content.tabBar.onClose = nil
    content.tabBar.onMenu = nil
    content.tabBar.onNew = nil
    content.dialogView.onAnswer = { _, _ in }
    content.dialogView.onStop = { _ in }
    content.pauseView.onResume = {}
    content.pauseView.onStop = {}
    content.pauseView.onReload = {}
  }

  public func focus() {
    if tab.hasLoadedNothing {
      content.focusAddress()
    } else {
      content.focusPage()
    }
  }

  public func apply(_ palette: ThemePalette) {
    content.apply(palette)
  }

  /// The saved description with the undo-only part. A pane close and the Pane Inspector call it.
  /// The window's save and change check call `savedDescription()` instead.
  public func describe() -> AppletDescription {
    let saved = savedDescription()

    return AppletDescription(
      type: saved.type, version: saved.version, payload: saved.payload, undoState: undoPart())
  }

  /// The layout file's description, built from each tab's kept encoded record. One pass over the
  /// tabs copies a tree per tab, and nothing is encoded. A page chooses how often its title
  /// changes, and a title change costs the one tab's encode in its record setter.
  public func savedDescription() -> AppletDescription {
    payloadBuilds += 1

    return AppletDescription(
      type: BrowserDescription.typeID,
      version: BrowserDescription.version(
        hasMarkedTab: tabs.contains(where: { $0.record.openedByGroupOwner })),
      payload: .object([
        "tabs": .array(tabs.map(\.encodedRecord)),
        "selected": .number(Double(selectedIndex)),
      ]))
  }

  /// Counts the saved changes. See `savedStateRevision`.
  private(set) var revision: UInt64 = 0

  public var savedStateRevision: UInt64? { revision }

  /// Moves the revision. Every write to the tab list, the selection, or a tab's record moves it.
  /// An extra move costs one save.
  private func savedStateChanged() {
    revision &+= 1
  }

  /// How many saved descriptions were built. A test reads it to show a change check builds none.
  private(set) var payloadBuilds = 0

  /// How many undo parts were built. A test reads it to show a save builds none.
  private(set) var undoPartBuilds = 0

  /// The undo-only part: the closed tabs and each tab's history record as WebKit gave it. The part
  /// never leaves memory, so a pane close converts nothing, and neither does its reopen. Only a
  /// close and the inspector build it, so nothing keeps it between calls.
  private func undoPart() -> AppletUndoState? {
    undoPartBuilds += 1

    let undo = BrowserDescription.UndoState(
      closedTabs: closedTabs, tabStates: tabs.map(\.interactionData))

    return undo.isEmpty ? nil : AppletUndoState(undo)
  }

  // MARK: Navigation

  /// Loads what the user typed, as the address bar's rule reads it. Text that is not an address
  /// searches with the engine Settings names now. A refused address leaves the page visible, posts
  /// one warning, and marks the address as invalid.
  func submit(address: String) {
    commit(address: address, in: tab)
  }

  /// Applies typed text to `target`. Only the tab on screen can have the address bar, so the bar
  /// follows the tab on screen alone. Answers false when the text loaded nothing and started no
  /// app handoff. A program's text, from a controller or a layout seed, never ends in another app.
  @discardableResult
  func commit(address: String, in target: BrowserTab, caller: LinkCaller = .user) -> Bool {
    let onScreen = target === tab

    switch AddressPolicy.resolve(address) {
    case .empty:
      return false

    case .load(let url, let assumed):
      let kept =
        assumed == .https ? AssumedLoad(url: url, typed: address) : nil

      beginTypedLoad(url, assumed: kept, in: target)
      return true

    case .search(let query):
      guard let url = services.searchEngine().searchURL(for: query) else {
        if onScreen { content.markAddress(invalid: true) }

        target.loadOrigin = .user
        post(.warning, SchemeRefusal.notAnAddress.message(for: address), from: target)
        return false
      }

      beginTypedLoad(url, assumed: nil, in: target)
      return true

    case .handoff(let url):
      target.loadOrigin = .user
      handOff(url, from: target, typed: onScreen, caller: caller)
      return true

    case .refused(let refusal):
      if onScreen { content.markAddress(invalid: true) }

      target.loadOrigin = .user
      post(.warning, refusal.message(for: address), from: target)
      return false
    }
  }

  private func beginTypedLoad(_ url: URL, assumed: AssumedLoad?, in target: BrowserTab) {
    target.loadOrigin = .user

    if target === tab {
      content.markAddress(invalid: false)
    }

    target.load(url, assumed: assumed, byUser: true)

    if target === tab { content.focusPage() }
  }

  /// Load over HTTP, offered by the error page. It resolves what the user typed again with the
  /// override, so the same function that chose HTTPS now chooses HTTP. Nothing else reaches it.
  func loadOverHTTP() {
    guard case .offerHTTP(let host, let typed)? = tab.errorPage,
      !services.hsts.contains(host: host)
    else { return }

    guard case .load(let url, _) = AddressPolicy.resolve(typed, overridingToHTTP: true),
      url.scheme?.lowercased() == "http"
    else { return }

    beginTypedLoad(url, assumed: nil, in: tab)
  }

  /// Hands an address the user typed or a link the user clicked to the window, which walks to the
  /// nearest pane that opens it and otherwise opens another app. The tab has already refused a link
  /// that was not a real click. Every guard comes before the hand-off, `mailto:` included: only the
  /// selected tab may ask, and a tab shows one question at a time.
  ///
  /// The window asks before it opens another app, naming the app and the address, except for
  /// `mailto:`, which opens at once since a draft still needs the user to send it. A scheme no app
  /// handles loads nothing, and the window says so. A program's address never opens another app, and
  /// the window refuses it.
  private func handOff(
    _ url: URL, from source: BrowserTab, typed: Bool, caller: LinkCaller = .user
  ) {
    guard !closed else { return }

    let address = AddressDisplay.bounded(url.absoluteString)

    guard source === tab else {
      refuseHandOff(
        "Did not open \(address). Only the page you are looking at can ask to open an app.",
        from: source, typed: false)
      return
    }

    guard !source.isAskingToOpenApp else {
      refuseHandOff(
        "Did not open \(address). A question about opening an app is already waiting.",
        from: source, typed: false)
      return
    }

    guard !isQuestionUp || AppHandoff.opensWithoutAsking(url) else {
      refuseHandOff(
        "Did not open \(address). Another question is already waiting.", from: source, typed: false)
      return
    }

    guard let host else {
      refuseHandOff("Did not open \(address). This pane has no window.", from: source, typed: typed)
      return
    }

    source.isAskingToOpenApp = true

    let generation = source.generation
    let request = LinkRequest(url: url, caller: caller, lifetime: source.beginHandOff())

    Task { @MainActor [weak source] in
      let outcome = await host.applet(self, openLink: request)

      // An answer about a page that stopped meanwhile belongs to a page that is gone. The stop
      // already took the tab's wait away.
      guard let source, source.generation == generation else { return }

      source.isAskingToOpenApp = false

      guard !closed, typed else { return }

      switch outcome {
      case .opened:
        content.markAddress(invalid: false)
        content.show(address: Self.address(of: source), replacingEdit: true)

      case .refused:
        content.markAddress(invalid: true)

      case .cancelled:
        break
      }
    }
  }

  private func refuseHandOff(_ text: String, from source: BrowserTab, typed: Bool) {
    if typed { content.markAddress(invalid: true) }

    post(.warning, text, from: source)
  }

  func goBack() {
    tab.yieldDebuggerToUser()
    goBack(in: tab)
  }

  func goForward() {
    tab.yieldDebuggerToUser()
    goForward(in: tab)
  }

  /// A reload, back, or forward onto the result of a form post reaches the tab's gate, which asks
  /// the user before the form goes again.
  func reload() {
    tab.yieldDebuggerToUser()
    reload(in: tab)
  }

  /// Whether blocking is off in the selected tab.
  var isBlockingBypassed: Bool { tab.blocking.bypassed }

  /// Turns blocking off or on for the selected tab. It changes the policy of the next load. The
  /// page on screen, the other tabs, and the catalog stay as they are, and only this tab's entry
  /// is refreshed.
  func toggleBlocking() {
    let target = tab

    target.blocking.toggle()

    content.show(blockingBypassed: target.blocking.bypassed)
    refresh(.changed(target.id))
  }

  @discardableResult
  func goBack(in target: BrowserTab) -> HistoryMove {
    target.loadOrigin = .user
    return report(target.goBack(), for: target)
  }

  @discardableResult
  func goForward(in target: BrowserTab) -> HistoryMove {
    target.loadOrigin = .user
    return report(target.goForward(), for: target)
  }

  @discardableResult
  func reload(in target: BrowserTab) -> HistoryMove {
    target.loadOrigin = .user
    return report(target.reload(), for: target)
  }

  var canGoBack: Bool { tab.canGoBack }
  var canGoForward: Bool { tab.canGoForward }

  /// Moves the keyboard to the address bar and selects its text.
  func openLocation() {
    content.focusAddress()
  }

  private func report(_ move: HistoryMove, for target: BrowserTab) -> HistoryMove {
    if case .refused(let refusal, let address) = move {
      post(.warning, refusal.message(for: address), from: target)
    }

    return move
  }

  // MARK: Tabs

  public var tabCount: Int { tabs.count }

  public var selectedTabIndex: Int { selectedIndex }

  /// Opens a blank tab right after the selected one, selects it, and puts the keyboard in the
  /// address bar.
  func openTab() {
    openTab(startingIn: nil)
  }

  public var canOpenTab: Bool { !closed }

  /// A browser tab has no directory, so one named by a caller is refused before this runs.
  public var tabsStartInDirectory: Bool { false }

  /// Opens a blank tab as `openTab()` does. The directory is not used. The caller is not recorded,
  /// since a program opens a browser tab through the browser's own command, which names the owner.
  @discardableResult
  public func openTab(
    startingIn directory: ResolvedDirectory?, for caller: AppletCaller?, byGroupOwner: Bool
  ) -> AppletTabID? {
    guard !closed else { return nil }

    let opened = BrowserTab(
      id: .make(), record: BrowserDescription.Tab(), dataStore: dataStore, hsts: services.hsts,
      blocking: services.makeTabBlocking(),
      clock: services.clock, hang: services.hang)
    opened.delegate = self

    let position = min(selectedIndex + 1, tabs.count)

    splice(inserting: [opened], at: position, selecting: position)

    showSelectedTab(replacingEdit: true)
    syncDialog(restoringFocus: false)
    refresh(.inserted(position..<position + 1))
    content.focusAddress()

    return opened.id
  }

  /// Opens a link as a new tab right after the selected one and selects it. The keyboard follows
  /// when the pane held it. The address meets the scheme rule a page's link meets, so a scheme the
  /// browser refuses opens nothing and says why.
  ///
  /// A link the user chose never counts toward the limit on tabs a page opens, since the user
  /// asked for the tab. The tab restores like any tab. The browser's shared website data store is
  /// the tab's, as for every tab.
  @discardableResult
  public func openLink(_ url: URL) -> Bool {
    guard !closed else {
      host?.applet(
        self, post: .warning,
        text: "Did not open \(AddressDisplay.bounded(url.absoluteString)). The pane is closed.")
      return false
    }

    if case .refuse(let refusal) = SchemePolicy.decide(url, source: .page, isMainFrame: true) {
      post(.warning, refusal.message(for: url.absoluteString), from: tab)
      return false
    }

    let opened = BrowserTab(
      id: .make(), record: BrowserDescription.Tab(url: url.absoluteString), dataStore: dataStore,
      hsts: services.hsts, blocking: services.makeTabBlocking(), clock: services.clock,
      hang: services.hang)

    opened.delegate = self
    opened.loadOrigin = .user

    let hadFocus = hasFocus
    let position = min(selectedIndex + 1, tabs.count)

    splice(inserting: [opened], at: position, selecting: position)

    showSelectedTab(replacingEdit: true)
    syncDialog(restoringFocus: false)
    refresh(.inserted(position..<position + 1))

    if started { opened.load(url) }

    if hadFocus { content.focusPage() }

    return true
  }

  /// Selects a tab. The keyboard follows when the pane held it, and when the tab has nothing to
  /// show, since then the address bar is the tab's only use.
  public func selectTab(at index: Int) {
    guard !closed, tabs.indices.contains(index) else { return }

    guard index != selectedIndex else {
      content.tabBar.revealSelected()
      return
    }

    let hadFocus = hasFocus
    selectedIndex = index

    showSelectedTab(replacingEdit: true)
    loadIfNeverLoaded()
    syncDialog(restoringFocus: false)
    refresh(.selection)

    if hadFocus || tab.hasLoadedNothing { focus() }
  }

  @discardableResult
  public func selectTab(id: AppletTabID) -> Bool {
    guard let index = tabByID[id]?.entry.position else { return false }

    selectTab(at: index)
    return true
  }

  /// The position of a tab this pane holds. A tab that closed has none.
  func position(of tab: BrowserTab) -> Int? {
    tabByID[tab.id] === tab ? tab.entry.position : nil
  }

  /// Whether the pane still holds this tab.
  func holds(_ tab: BrowserTab) -> Bool {
    tabByID[tab.id] === tab
  }

  /// The tab with this ID, if the pane holds it.
  func tab(for id: AppletTabID) -> BrowserTab? {
    tabByID[id]
  }

  /// Selects the tab numbered `number`, counting from 1. Number 9 selects the last tab, as the
  /// terminal's tabs do.
  public func selectTab(number: Int) {
    selectTab(at: number == 9 ? tabs.count - 1 : number - 1)
  }

  public func step(by step: Int) {
    guard tabs.count > 1 else { return }

    selectTab(at: (selectedIndex + step + tabs.count) % tabs.count)
  }

  /// A restored tab nobody has looked at loads when it is first selected.
  private func loadIfNeverLoaded() {
    guard started, !closed, !tab.hasBegunLoading, !tab.isStopped else { return }

    loadStored(tab)
  }

  public func closeCurrentTab() async -> TabCloseResult {
    await closeTab(at: selectedIndex)
  }

  public func closeTabs(ids: [AppletTabID]) async -> TabCloseResult {
    await closeTabs(
      ids.compactMap { tabByID[$0] }.sorted { $0.entry.position < $1.entry.position })
  }

  /// Closes a tab. It asks first when the tab holds edited input or a download, whether or not it
  /// is selected, and closing then cancels the download. A tab with nothing to lose closes at
  /// once. The last tab never closes here, since that is a pane close, and the window asks about
  /// what it holds.
  ///
  /// A close that waits for an answer holds the pane's one question. A second request meanwhile is
  /// refused and says so. The tabs are looked up again after the answer, since they may have
  /// closed meanwhile.
  func closeTab(at index: Int) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    guard tabs.indices.contains(index) else { return .declined }

    return await closeTabs([tabs[index]])
  }

  /// Closes `targets` wherever they sit when the close runs, with one question for the set. A
  /// caller that hops before closing resolves the tabs first, since they may shift before the hop
  /// lands. The tabs go from the right, so each records the index a reopen puts it back at.
  private func closeTabs(_ targets: [BrowserTab]) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    let live = targets.filter(holds)

    guard !closed, !live.isEmpty else { return .declined }

    guard live.count < tabs.count else { return .nothingToClose }

    guard !isQuestionUp else {
      alerts.deliver(.info, AppletTabClosing.questionPendingNotice, from: self, to: host)
      return .questionPending
    }

    let reasons = live.compactMap(closeReason(for:))

    if let request = AppletTabClosing.confirmation(for: reasons, closing: live.count) {
      guard let host else { return .declined }

      isQuestionUp = true
      defer { isQuestionUp = false }

      guard await host.applet(self, confirm: request), !closed else { return .declined }
    }

    let remaining = live.filter(holds)

    guard tabs.count > 1, remaining.count < tabs.count else { return .nothingToClose }

    let indexes = Set(remaining.map(\.entry.position)).sorted()

    for index in indexes.reversed() { recordClosed(tabs[index], at: index) }

    removeTabs(at: indexes)

    return .closed
  }

  private func closeReason(for tab: BrowserTab) -> AppletTabCloseReason? {
    closeDetail(for: tab).map { AppletTabCloseReason(tab: tab.id, sentence: $0) }
  }

  /// What a close of `tab` would lose, in words for the question, or nil when it loses nothing.
  private func closeDetail(for tab: BrowserTab) -> String? {
    var sentences: [String] = []

    if tab.hasUnsentInput {
      let label = Self.title(of: tab)

      sentences.append(
        "\u{201C}\(label)\u{201D} has text that was not sent. Closing the tab loses it.")
    }

    let running = downloads.running(for: tab)

    for entry in running.prefix(Self.labelLimit) {
      let name = RunningLabel.clean(entry.name, fallback: DownloadName.fallback)

      sentences.append("\u{201C}\(name)\u{201D} is still downloading. Closing the tab cancels it.")
    }

    if running.count > Self.labelLimit {
      sentences.append("\(running.count - Self.labelLimit) more downloads would be cancelled too.")
    }

    return sentences.isEmpty ? nil : sentences.joined(separator: " ")
  }

  /// Keeps a closed tab for reopening. The stamp is taken now, so it orders the close against
  /// every other close in the window. Only inert data stays: the address, the title, and WebKit's
  /// history record.
  private func recordClosed(_ tab: BrowserTab, at index: Int) {
    guard let host else { return }

    closedTabs.insert(
      BrowserDescription.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: Self.title(of: tab),
        tab: tab.record.forClosedEntry,
        interactionState: tab.liveInteractionData),
      at: 0)

    if closedTabs.count > BrowserDescription.closedTabDepth {
      closedTabs.removeLast(closedTabs.count - BrowserDescription.closedTabDepth)
    }
  }

  /// Removes the tabs at `indexes`, ascending. Their downloads are cancelled and their dialogs
  /// dismissed first, since WebKit must hear an answer to each dialog and a download has no tab to
  /// belong to. Both call back into `refresh`, so they run before the splice. A selected tab that
  /// closes returns the selection to `successor` when it is still open, and otherwise to the next
  /// tab that stays, or the nearest one before it. The tabs leave in one splice, so a close of
  /// many costs one pass, and it never starts a load in a tab that is about to close.
  private func removeTabs(at indexes: [Int], returningTo successor: BrowserTab? = nil) {
    let hadFocus = hasFocus
    let leaving = indexes.map { tabs[$0] }
    let leavingIDs = Set(leaving.map(\.id))
    let wasSelected = leavingIDs.contains(tab.id)

    for tab in leaving {
      downloads.cancel(for: tab)
      dialogs.dismissAll(for: tab)
    }

    var next = selectedIndex

    if wasSelected {
      var candidate = selectedIndex + 1

      while candidate < tabs.count, leavingIDs.contains(tabs[candidate].id) { candidate += 1 }

      if candidate >= tabs.count {
        candidate = selectedIndex - 1

        while candidate >= 0, leavingIDs.contains(tabs[candidate].id) { candidate -= 1 }
      }

      if let successor, holds(successor), !leavingIDs.contains(successor.id) {
        candidate = successor.entry.position
      }

      next = candidate
    }

    let removed = indexes.contains(next) ? 0 : indexes.prefix { $0 < next }.count

    splice(removing: indexes, selecting: next - removed)

    setOwners(nil, for: Array(leavingIDs))
    eventHub.forget(tabs: Array(leavingIDs))
    endedHandles.forget(tabs: leavingIDs)

    for tab in leaving {
      popupOwners[tab.id] = nil
      sparedTabs.remove(tab.id)
      rebuildWaiting.remove(tab.id)
      forgetResults(tab: tab.id)
      tab.close()
      tab.delegate = nil
    }

    showSelectedTab(replacingEdit: wasSelected)

    if wasSelected { loadIfNeverLoaded() }

    syncDialog(restoringFocus: false)
    refresh(.removed(leavingIDs))

    if hadFocus { focus() }
  }

  private func removeTab(at index: Int, returningTo successor: BrowserTab? = nil) {
    removeTabs(at: [index], returningTo: successor)
  }

  public var closedTabStamps: [UInt64] {
    closedTabs.map(\.stamp)
  }

  /// Builds a tab from the closed entry, at its former index clamped to the tab count, and selects
  /// it. The tab comes back with its history, and no step through that history sends a form.
  public func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard !closed, let entry = closedTabs.first(where: { $0.stamp == stamp }) else {
      return .missing
    }

    return .noDirectory(title: entry.title)
  }

  /// A browser tab has no directory, so the one handed in is ignored and nothing was held.
  public func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.first(where: { $0.stamp == stamp }) else {
      return .missing
    }

    let reopened = BrowserTab(
      id: .make(), record: entry.tab.forClosedEntry, dataStore: dataStore, hsts: services.hsts,
      blocking: services.makeTabBlocking(),
      clock: services.clock,
      restoredState: entry.interactionState, hang: services.hang)
    reopened.delegate = self

    closedTabs.removeAll { $0.stamp == stamp }

    let position = min(max(entry.index, 0), tabs.count)

    guard select else {
      splice(
        inserting: [reopened], at: position,
        selecting: position <= selectedIndex ? selectedIndex + 1 : selectedIndex)

      refresh(.inserted(position..<position + 1))
      return .reopened(title: entry.title)
    }

    splice(inserting: [reopened], at: position, selecting: position)

    showSelectedTab(replacingEdit: true)
    syncDialog(restoringFocus: false)

    loadIfNeverLoaded()

    refresh(.inserted(position..<position + 1))
    return .reopened(title: entry.title)
  }

  /// True while the pane's view holds the window's first responder, whether or not the window is
  /// key.
  var hasFocus: Bool {
    guard let responder = content.window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: content)
  }

  // MARK: Tab events

  func tabRecordDidChange(_ changed: BrowserTab) {
    changed.encodesAtRevisionMove = changed.recordEncodes
    savedStateChanged()
  }

  func tabDidChange(_ changed: BrowserTab) {
    if changed === tab {
      content.show(
        canGoBack: changed.canGoBack, canGoForward: changed.canGoForward,
        isLoading: changed.isLoading)

      content.show(securityWarning: changed.showsSecurityWarning)
      content.show(error: changed.errorPage)
      syncPause()
      content.show(address: Self.address(of: changed))

      // A load can move the page to another process, out of reach of a dialog its old one serves.
      syncDialog(restoringFocus: false)
    }

    refresh(.changed(changed.id))
  }

  func tab(_ tab: BrowserTab, notice level: StatusLevel, text: String) {
    post(level, text, from: tab)
  }

  /// Only the selected tab asks. The gate already refuses a repeat nobody asked for, so this is the
  /// second lock: a background tab never raises a question.
  func tab(_ tab: BrowserTab, confirm request: AppletConfirmation) async -> Bool {
    guard !closed, tab === self.tab, let host else { return false }

    guard !isQuestionUp else {
      post(.warning, "Did not send the form again. Another question is already waiting.", from: tab)
      return false
    }

    isQuestionUp = true
    defer { isQuestionUp = false }

    return await host.applet(self, confirm: request)
  }

  func tab(_ tab: BrowserTab, explained text: String) {
    post(.warning, text, from: tab, delivery: .historyOnly)
  }

  func tab(_ tab: BrowserTab, handOff url: URL) {
    handOff(url, from: tab, typed: false)
  }

  func tab(_ tab: BrowserTab, openInNewTab url: URL) {
    guard !closed else { return }

    guard tab === self.tab else {
      post(
        .warning,
        "Did not open \(AddressDisplay.bounded(url.absoluteString)). Only the page you are looking at can open a tab.",
        from: tab)
      return
    }

    openLink(url)
  }

  func tabUnsentInputDidChange(_ tab: BrowserTab) {
    unsentGeneration += 1
    refresh(.none)
  }

  func tabHoldsDialog(_ tab: BrowserTab) -> Bool {
    dialogs.first(for: tab) != nil
  }

  func tabIsViewed(_ tab: BrowserTab) -> Bool {
    !closed && started && tab === self.tab
  }

  func tabHostWindow(_ tab: BrowserTab) -> NSWindow? {
    content.window
  }

  func tabPrivateGate(_ tab: BrowserTab) -> PrivateCapabilityGate? {
    closed ? nil : privateGate
  }

  func tab(_ tab: BrowserTab, chargeFullscreenFor source: ProgramBudgetSource?)
    throws(AppletCommandError)
  {
    guard let host else { throw AppletCommandError(.refused, "uniterm is closing this pane") }

    _ = try host.applet(self, take: .opening, for: source) { true }
  }

  func tab(_ tab: BrowserTab, secondsUntilFullscreenTurnFor source: ProgramBudgetSource?)
    -> TimeInterval?
  {
    guard let host else { return .infinity }

    return host.applet(self, secondsUntilTurn: .opening, for: source)
  }

  func tab(_ tab: BrowserTab, noteFullscreenRefusalFor source: ProgramBudgetSource?) {
    host?.applet(self, noteRefusal: .opening, for: source)
  }

  /// A page that left fullscreen while its tab is the selected one. WebKit puts the web view back
  /// where it was, unless the pane showed another view meanwhile or a dialog pulled it out, so the
  /// pane shows it again when it is missing. The keyboard goes back to the page unless a dialog's
  /// card or the address bar holds it.
  func tabDidLeaveFullscreen(_ tab: BrowserTab) {
    guard !closed, started, tab === self.tab, let view = tab.current else { return }

    if !view.isDescendant(of: content) {
      showSelectedTab(replacingEdit: false)
      syncDialog(restoringFocus: false)
    }

    guard view.fullscreenState == .notInFullscreen, content.dialogView.shown == nil,
      !content.isEditingAddress
    else { return }

    content.focusPage()
  }

  /// A web view that stopped answering holds input that was not sent. Only the tab the user is
  /// looking at asks, and the question names it. Any other tab keeps its view and the user decides
  /// when they come back and reload.
  func tab(confirmReplacingUnresponsive tab: BrowserTab) async -> Bool {
    guard tabIsViewed(tab), !isQuestionUp, let host else { return false }

    let label = Self.title(of: tab)
    let request = AppletConfirmation(
      title: "Replace this page?",
      detail: "\u{201C}\(label)\u{201D} is not answering and holds text that was not sent. "
        + "Replacing it loses that text. The page may only be busy.",
      confirmTitle: "Replace Page", cancelTitle: "Keep Waiting")

    isQuestionUp = true
    defer { isQuestionUp = false }

    return await host.applet(self, confirm: request)
  }

  /// A tab's content process ended or hung. The tab already dropped its web view, took back the
  /// unsent mark, and resolved its own question about sending a form. What is left is the pane's:
  /// the page's dialogs get their one answer, a wait on opening another app ends, and the user
  /// sees the stopped message only for the selected tab of an attached pane. Any other tab goes
  /// back to the not-yet-loaded state and loads when it is next selected or attached. Nothing loads
  /// here.
  ///
  /// A lost process ends every document a run scripted, as a rebuild does. So the tab no longer
  /// counts as spared or as waiting to be rebuilt. A tab that stayed marked would rebuild its new
  /// page when a later dialog there is answered, or show the marker again once a later run
  /// scripts it.
  func tab(_ lost: BrowserTab, didLoseContentWithFocus hadFocus: Bool, recovering: Bool) {
    guard !closed else { return }

    let hadFocus = hadFocus || (lost === tab && content.standInHoldsKeyboard)

    sparedTabs.remove(lost.id)
    rebuildWaiting.remove(lost.id)
    dialogs.dismissAll(for: lost)
    lost.isAskingToOpenApp = false

    let showsStopped = !recovering && lost === tab && started

    if showsStopped { lost.showStopped() }

    if lost === tab {
      showSelectedTab(replacingEdit: false)

      if hadFocus { content.focusPage() }
    }

    syncDialog(restoringFocus: false)
    refresh(.changed(lost.id))
  }

  func tab(_ tab: BrowserTab, raw notice: RawNotice) {
    switch notice {
    case .began(let owner):
      guard let owner = owner ?? tabOwners[tab.id] else { return }

      rawHub.begin(tab: tab.id, owner: owner)

    case .record(let value):
      rawHub.record(value, on: tab.id)

    case .dropped(let reason, let count):
      rawHub.noteDrop(reason, count: count, on: tab.id)

    case .ended(let reason):
      rawHub.end(tab: tab.id, reason: reason)
    }
  }

  func tab(_ tab: BrowserTab, recorded kind: BrowserEventKind, fields: [String: JSONValue]) {
    eventHub.record(kind, fields, on: tab.id)

    if kind == .contentProcessTerminated { failPendingOutputs(on: tab.id) }
  }

  func tab(_ tab: BrowserTab, scriptedDocumentLoadedFrom host: String) {
    guard let owner = tabOwners[tab.id] ?? popupOwners[tab.id] else { return }

    workers.noteScripted(host: host, by: owner)
  }

  func tab(_ tab: BrowserTab, download: WKDownload) {
    guard !closed else {
      download.cancel { _ in }
      return
    }

    downloads.adopt(download, from: tab)
  }

  @discardableResult
  func tab(_ tab: BrowserTab, present dialog: PageDialog) -> Bool {
    guard !closed else {
      dialog.answer(.dismissed)
      return false
    }

    let held = dialogs.hold(dialog)

    syncDialog(restoringFocus: false)
    refresh(.none)

    return held
  }

  /// Answers a dialog the user answered. A tab that waits to be rebuilt is rebuilt instead, so the
  /// old page never resumes on the answer.
  private func answer(_ dialog: PageDialog, with answer: PageDialog.Answer) {
    if let tab = dialog.tab, rebuildWaiting.contains(tab.id) {
      rebuild(tab)
    } else {
      dialogs.settle(dialog, answer)
    }

    syncDialog(restoringFocus: true)
    refresh(.none)
  }

  /// The user chose to stop a page's dialogs. The tab learns first, so a script that continues at
  /// once finds its next dialog dismissed. The dialog on show is answered as Cancel would answer
  /// it, and the page's other waiting dialogs are dismissed too.
  private func stopDialogs(from dialog: PageDialog) {
    if let tab = dialog.tab, rebuildWaiting.contains(tab.id) {
      rebuild(tab)
      syncDialog(restoringFocus: true)
      refresh(.none)
      return
    }

    dialog.tab?.stopDialogs()

    dialogs.settle(dialog, .dismissed)

    if let tab = dialog.tab { dialogs.dismissAll(for: tab) }

    syncDialog(restoringFocus: true)
    refresh(.none)
  }

  /// Shows the selected tab's oldest waiting dialog, or hides the one on show when it is not that
  /// tab's. A pane the user is not typing in keeps the keyboard where it is, so a page cannot take
  /// the focus.
  ///
  /// It also puts the page in reach or out of it, by `PageWaits`, at each call. A keyboard in a page
  /// that can no longer answer moves to the note, and a keyboard on the card or the note goes back
  /// to the page once it answers again. A repeated call finds the keyboard already in place, so
  /// only the first moves it.
  func syncDialog(restoringFocus: Bool) {
    let wanted = closed ? nil : dialogs.first(for: tab)
    let view = content.dialogView
    let hadFocus = hasFocus
    let standInHadFocus = content.standInHoldsKeyboard
    let pageHadFocus = content.pageHoldsKeyboard

    if view.shown === wanted {
      if let wanted { view.show(controllerDrives: drivenByController(wanted)) }
    } else if let wanted {
      view.show(wanted, controllerDrives: drivenByController(wanted))

      if hadFocus { content.window?.makeFirstResponder(view.preferredResponder) }
    } else {
      if standInHadFocus, !closed, content.shows(page: tab.current), !tab.hasLoadedNothing {
        content.focusPage(passingCard: true)
      }

      view.hide()
    }

    guard !closed else { return }

    if content.shows(page: tab.current) {
      switch content.standIn {
      case .card:
        break

      case .note:
        if pageHadFocus || standInHadFocus || restoringFocus { content.focusPage() }

      case .page:
        if standInHadFocus || restoringFocus { focus() }
      }
    } else if restoringFocus {
      focus()
    }

    content.announceStandIn()
  }

  /// A dialog in some pane started or ended, so the page this pane shows may have left reach or come
  /// back into it.
  ///
  /// A tab of this pane that fills the screen has the dialogs it waits on dismissed, since it can
  /// neither answer nor leave while they wait.
  func pageWaitsChanged() {
    guard !closed else { return }

    syncDialog(restoringFocus: false)

    for tab in tabs { tab.dismissOtherTabsDialogsIfItHoldsTheScreen() }
  }

  /// Dismisses `waiting`'s dialogs, since a page in fullscreen shares their process and can neither
  /// answer nor leave while they wait. The pane's banner and the status bar name the tab, so the
  /// user learns of a question they never saw.
  ///
  /// The dismissal is the answer a closed card gives, so a program sees it as any other. A tab that
  /// waits to be rebuilt after a run is rebuilt instead, as the user's own answer would rebuild it,
  /// so the scripted page never resumes on the answer. That rebuild ends the tab's process, and the
  /// fullscreen page that shares it ends with it, so the notice says so.
  func tabDismissDialogsForAFullscreenPage(_ waiting: BrowserTab) {
    guard !closed, dialogs.first(for: waiting) != nil else { return }

    let name = Self.title(of: waiting)
    let notice: LoadFailureNotice

    if rebuildWaiting.contains(waiting.id) {
      rebuild(waiting)
      notice = LoadFailureNotice(rebuilding: name)
    } else {
      dialogs.dismissAll(for: waiting)
      notice = LoadFailureNotice(dismissingDialogIn: name)
    }

    syncDialog(restoringFocus: false)
    refresh(.none)

    host?.applet(self, loadFailure: notice)
    alerts.deliver(
      AppletNotice(.warning, notice.text), origin: waiting.loadOrigin, from: self, to: host)
  }

  /// The tab whose page `view` is, or nil when it is no tab's page or the pane is closed.
  func tab(showing view: NSView) -> BrowserTab? {
    guard !closed else { return nil }

    return tab.current === view ? tab : tabs.first { $0.current === view }
  }

  /// What keeps `tab`'s page from answering, as `caller` may be told it, or nil while it answers.
  /// See `PageWaits`.
  ///
  /// The user, whose caller is nil, hears the title of the tab whose dialog waits, wherever it is.
  /// A program hears it only for a tab of this pane, which it can list already. A tab in another
  /// pane may be one the user opened and the program may not read, so the program hears only that
  /// it is in another pane. A title is cut as a read's reply cuts it.
  func pageBlock(of tab: BrowserTab, for caller: AppletCaller?) -> PageBlock? {
    guard let waiting = PageWaits.tab(keeping: tab) else { return nil }

    if waiting === tab { return .ownDialog }

    guard caller == nil || tabs.contains(where: { $0 === waiting }) else { return .otherPane }

    return .tab(String(Self.title(of: waiting).prefix(Self.replyTitleLimit)))
  }

  func tab(
    _ opener: BrowserTab, openWindowWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, byUser: Bool, program: ProgramInput?
  ) -> BrowserTab? {
    guard !closed, let openerIndex = position(of: opener) else { return nil }

    if let url = action.request.url, !url.absoluteString.isEmpty,
      case .refuse(let refusal) = SchemePolicy.decide(url, source: .page, isMainFrame: true)
    {
      post(.warning, refusal.message(for: url.absoluteString), from: opener)
      return nil
    }

    guard let program, !program.paid else {
      if !byUser, !admitsScriptTab(from: opener, address: action.request.url) { return nil }

      return insertPopup(from: opener, at: openerIndex, adopting: configuration, byUser: byUser)
    }

    // A window the page opens in answer to a program's input is the program's open. It goes
    // through the host's gate as the program's `open-tab` does, and a program with no Opening turn
    // left gets no tab. The input itself has already run, so the refusal reaches the user as the
    // limit line and the program as a tab that never appears. One input command pays once, however
    // many windows it opens, and its later windows still meet the limit on a script's tabs.
    var popup: BrowserTab?

    _ = try? host?.applet(self, take: .opening, for: program.source) {
      guard byUser || admitsScriptTab(from: opener, address: action.request.url) else {
        return false
      }

      popup = insertPopup(from: opener, at: openerIndex, adopting: configuration, byUser: byUser)
      program.paid = true

      return true
    }

    return popup
  }

  private func insertPopup(
    from opener: BrowserTab, at openerIndex: Int, adopting configuration: WKWebViewConfiguration,
    byUser: Bool
  ) -> BrowserTab {
    let popup = BrowserTab(
      id: .make(), adopting: configuration, opener: opener, openedByUser: byUser,
      dataStore: dataStore, hsts: services.hsts, blocking: services.makeTabBlocking(),
      clock: services.clock, hang: services.hang)

    popup.delegate = self
    popup.loadOrigin = .user

    let position = byUser ? openerIndex + 1 : endOfScriptGroup(of: opener) + 1

    if !byUser { popup.scriptGroup = opener }

    let openerIsSelected = opener === tab
    let selecting =
      openerIsSelected ? position : (position <= selectedIndex ? selectedIndex + 1 : selectedIndex)

    splice(inserting: [popup], at: position, selecting: selecting)
    opener.releaseDebuggingForPopup()

    if opener.isScripted, let owner = tabOwners[opener.id] ?? popupOwners[opener.id] {
      popupOwners[popup.id] = owner
      popup.startReportingFrames()
      popup.noteOpenedByScriptedPage()
    }

    // A pop-up from the tab the user is looking at opens selected. One from a background tab opens
    // beside its opener and says so, so a page the user is not looking at cannot move the
    // selection or the keyboard.
    if openerIsSelected {
      let hadFocus = hasFocus

      showSelectedTab(replacingEdit: true)
      syncDialog(restoringFocus: false)
      refresh(.inserted(position..<position + 1))

      if hadFocus { content.focusPage() }
    } else {
      refresh(.inserted(position..<position + 1))
      post(.info, "A page opened a new tab in the background.", from: opener)
    }

    return popup
  }

  /// Whether a script's call for a new window may open one now. A call past the limit is refused
  /// and its address is remembered, because WebKit needs the answer at once. The pane asks the
  /// user about the page, and a yes opens the remembered addresses.
  private func admitsScriptTab(from opener: BrowserTab, address: URL?) -> Bool {
    switch opener.scriptTabs.phase {
    case .granted:
      return true

    case .refused:
      return false

    case .waiting, .asking:
      opener.scriptTabs.remember(address)
      return false

    case .counting:
      guard scriptOpenedCount >= Self.popupLimit else { return true }

      opener.scriptTabs.remember(address)
      opener.scriptTabs.setPhase(.waiting)
      askAboutScriptTabs()
      return false
    }
  }

  /// Asks about the first page that waits, when the pane has no other question up. A page that
  /// finds another question up keeps its list and its place, and this runs again when the pane is
  /// free. Closing the tab or the pane, or a new load of the page, makes a late answer do nothing.
  private func askAboutScriptTabs() {
    guard !closed, !isQuestionUp,
      let page = tabs.first(where: { $0.scriptTabs.phase == .waiting })
    else { return }

    guard let host else {
      page.scriptTabs.setPhase(.refused)
      return
    }

    page.scriptTabs.setPhase(.asking)
    isQuestionUp = true

    let epoch = page.scriptTabs.epoch
    let held = scriptOpenedCount
    let request = AppletConfirmation(
      title: "Let this page open more tabs?",
      detail: """
        \u{201C}\(Self.title(of: page))\u{201D} tried to open more tabs. This pane already holds \
        \(held) tabs that pages opened. Allow the page to open the rest, and any more until it \
        loads again?
        """,
      confirmTitle: "Open Tabs", cancelTitle: "Don\u{2019}t Open")

    Task { @MainActor [weak page] in
      let allowed = await host.applet(self, confirm: request)

      isQuestionUp = false

      guard !closed, let page, holds(page), !page.isClosed,
        page.scriptTabs.epoch == epoch, page.scriptTabs.phase == .asking
      else { return }

      if allowed {
        openHeldTabs(of: page)
      } else {
        refuseHeldTabs(of: page)
      }
    }
  }

  func tabNeedsDownloadQuestion(_ tab: BrowserTab) {
    askAboutDownloads()
  }

  /// Asks about the first page whose download decision waits, when the pane has no other question
  /// up. A page that finds another question up keeps its held decisions and its place, and this
  /// runs again when the pane is free. Closing the tab or the pane resolves its held decisions as
  /// cancelled, so a late answer finds nothing to start.
  private func askAboutDownloads() {
    guard !closed, !isQuestionUp,
      let page = tabs.first(where: { $0.downloadHold.phase == .waiting })
    else { return }

    guard let host else {
      page.refuseDownloads()
      return
    }

    page.downloadHold.setPhase(.asking)
    isQuestionUp = true

    let epoch = page.downloadHold.epoch
    let waiting = page.downloadHold.held
    let named = waiting.first?.name.map { RunningLabel.clean($0, fallback: DownloadName.fallback) }
    let file = named.map { " It started with \u{201C}\($0)\u{201D}." } ?? ""
    let request = AppletConfirmation(
      title: "Let this page download more files?",
      detail: """
        \u{201C}\(Self.title(of: page))\u{201D} started downloads without a click.\(file) \
        Allow it to download, and to start more until it loads again?
        """,
      confirmTitle: "Download", cancelTitle: "Don\u{2019}t Download")

    Task { @MainActor [weak page] in
      let allowed = await host.applet(self, confirm: request)

      isQuestionUp = false

      guard !closed, let page, holds(page), !page.isClosed,
        page.downloadHold.epoch == epoch, page.downloadHold.phase == .asking
      else { return }

      if allowed {
        page.grantDownloads()
        return
      }

      let refused = page.refuseDownloads()

      post(
        .warning,
        "Did not download \(refused) files that a page started without a click. It cannot start more until it loads again.",
        from: page)
    }
  }

  /// The index of the last tab that `page`'s script opened and the pane still holds, or the last one
  /// those tabs opened in turn, or the page's own index when it has none. A new script-opened tab
  /// goes right after it, so a loop reads in the order it asked, a pop-up's own tabs stay beside it,
  /// and a closed or moved tab leaves the rest of the group together.
  private func endOfScriptGroup(of page: BrowserTab) -> Int {
    scriptGroupReads += page.groupMembers.count

    return page.groupMembers.compactMap { tabByID[$0]?.entry.position }.max()
      ?? position(of: page) ?? tabs.count - 1
  }

  /// A yes. The remembered addresses open as ordinary tabs after the page's last script-opened tab,
  /// in order, with no opener and no selection. They join its group. Each address meets the scheme
  /// rule as any page's link does.
  private func openHeldTabs(of page: BrowserTab) {
    let attempts = page.scriptTabs.attempts
    let addresses = page.scriptTabs.takeAddresses()

    page.scriptTabs.setPhase(.granted)

    let position = endOfScriptGroup(of: page) + 1
    var opened: [(tab: BrowserTab, url: URL)] = []

    for url in addresses {
      if case .refuse(let refusal) = SchemePolicy.decide(url, source: .page, isMainFrame: true) {
        post(.warning, refusal.message(for: url.absoluteString), from: page)
        continue
      }

      let held = BrowserTab(
        id: .make(), record: BrowserDescription.Tab(url: url.absoluteString), dataStore: dataStore,
        hsts: services.hsts, blocking: services.makeTabBlocking(), clock: services.clock,
        hang: services.hang)

      held.delegate = self
      held.loadOrigin = .user
      held.scriptGroup = page

      opened.append((held, url))
    }

    if !opened.isEmpty {
      splice(
        inserting: opened.map(\.tab), at: position,
        selecting: position <= selectedIndex ? selectedIndex + opened.count : selectedIndex)
    }

    if started { for (held, url) in opened { held.load(url) } }

    refresh(opened.isEmpty ? .none : .inserted(position..<position + opened.count))

    if attempts > addresses.count {
      post(
        .warning,
        "A page tried to open \(attempts) tabs. The browser kept the first \(addresses.count).",
        from: page)
    }
  }

  /// A no. The list is dropped, the page is refused until its next load, and the user hears once.
  private func refuseHeldTabs(of page: BrowserTab) {
    let attempts = page.scriptTabs.attempts

    page.scriptTabs.takeAddresses()
    page.scriptTabs.setPhase(.refused)

    post(
      .warning,
      "Did not open \(attempts) tabs that a page tried to open. It cannot open more until it loads again.",
      from: page)
  }

  /// A script closed a window it opened. The last tab and the pane never close this way. A tab
  /// that holds input or a download stays open and says why, since a page must not discard what
  /// the user would be asked about. A tab a script closes is not kept for reopening, since a
  /// sign-in pop-up's address can carry a one-time code.
  func tabDidRequestClose(_ source: BrowserTab) {
    guard !closed, source.isPopup, tabs.count > 1,
      let index = position(of: source)
    else { return }

    guard closeDetail(for: source) == nil else {
      post(
        .warning,
        "A page tried to close this tab. It holds input that was not sent, or a download, so it stayed open.",
        from: source)
      return
    }

    removeTab(at: index, returningTo: source.opener)
  }

  // MARK: Downloads

  func downloadsDidChange(_ downloads: BrowserDownloads) {
    refresh(.none)
  }

  func downloads(_ downloads: BrowserDownloads, finished name: String, at url: URL) {
    deliverDownload(.info, DownloadMessage.finished(name))
  }

  func downloads(_ downloads: BrowserDownloads, failed name: String, reason: String) {
    deliverDownload(.warning, DownloadMessage.failed(name, reason: reason))
  }

  /// A download's outcome reaches the user whichever tab is selected, and whichever pane has
  /// focus.
  private func deliverDownload(_ level: StatusLevel, _ text: String) {
    guard !closed else { return }

    alerts.deliver(AppletNotice(level, text), origin: .user, from: self, to: host)
  }

  /// Whether a finished download is there to reveal.
  var hasFinishedDownload: Bool { downloads.latest != nil }

  /// Shows the newest finished download in Finder. A file that was moved or deleted gets a
  /// message instead, and the command stays, so the user hears why.
  func revealLatestDownload() {
    guard !closed, let latest = downloads.latest else { return }

    guard FileManager.default.fileExists(atPath: latest.url.path(percentEncoded: false)) else {
      deliverDownload(.warning, DownloadMessage.moved(latest.name))
      return
    }

    services.reveal.reveal(latest.url)
  }

  func tab(_ tab: BrowserTab, historyButton: BrowserWebView.HistoryButton) {
    guard tab === self.tab else { return }

    switch historyButton {
    case .back: goBack()
    case .forward: goForward()
    }
  }

  /// Delivers a notice with the tab's own load origin. A notice from a tab that is not selected
  /// names the tab, since the user is looking at another page.
  private func post(
    _ level: StatusLevel, _ text: String, from source: BrowserTab,
    delivery: AppletNotice.Delivery = .message
  ) {
    guard !closed else { return }

    let named =
      source === tab
      ? text
      : "In the tab \u{201C}\(Self.title(of: source))\u{201D}: \(text)"

    alerts.deliver(
      AppletNotice(level, named, delivery: delivery), origin: source.loadOrigin, from: self,
      to: host)
  }

  /// What the address bar shows for a tab. A load that failed before it committed shows the address
  /// it tried, so the user can fix it. A tab that has not begun loading shows the address it stores.
  static func address(of tab: BrowserTab) -> String {
    let url =
      tab.failedAddress ?? tab.currentURL ?? (tab.hasBegunLoading ? nil : storedURL(of: tab))

    guard let url, !SecurityIndicator.isBlank(url) else { return "" }

    return url.absoluteString
  }

  static func storedURL(of tab: BrowserTab) -> URL? {
    tab.record.url.flatMap { URL(string: $0) }
  }

  /// The tab's name for the user. A page chose its title, so the name is cleaned here, once, and
  /// the tab bar, the pane title, the notices, and the questions all read the clean one.
  static func title(of tab: BrowserTab) -> String {
    let raw =
      tab.pageTitle ?? tab.record.title ?? tab.currentURL?.host(percentEncoded: false)
      ?? storedURL(of: tab)?.host(percentEncoded: false) ?? untitled

    return RunningLabel.clean(raw, fallback: untitled)
  }

  // MARK: Tab list

  /// The one writer of the tab storage, the entries' positions, the ID map, the script counters,
  /// and the selection. Nothing calls out between the first write and the last, so no reader sees
  /// the storage and the maps disagree. `removing` is ascending, and `at` counts from the tabs that
  /// stay. `selecting` is the selected tab's index after the splice.
  @discardableResult
  private func splice(
    removing indexes: [Int] = [], inserting new: [BrowserTab] = [], at position: Int = 0,
    selecting: Int
  ) -> [BrowserTab] {
    var removed: [BrowserTab] = []

    if indexes.count == 1 {
      removed = [tabs.remove(at: indexes[0])]
    } else if !indexes.isEmpty {
      let dropped = Set(indexes)
      var kept: [BrowserTab] = []

      kept.reserveCapacity(tabs.count - dropped.count)

      for (index, tab) in tabs.enumerated() {
        if dropped.contains(index) {
          removed.append(tab)
        } else {
          kept.append(tab)
        }
      }

      tabs = kept
    }

    if !new.isEmpty { tabs.insert(contentsOf: new, at: position) }

    store.remove(at: indexes)
    store.insert(new.map(\.entry), at: position)

    for tab in removed {
      tabByID[tab.id] = nil

      if tab.isScriptOpened { scriptOpenedCount -= 1 }

      var group = tab.scriptGroup

      while let page = group {
        page.groupMembers.remove(tab.id)
        group = page.scriptGroup
      }
    }

    for tab in new {
      tabByID[tab.id] = tab

      if tab.isScriptOpened { scriptOpenedCount += 1 }

      var group = tab.scriptGroup

      while let page = group {
        page.groupMembers.insert(tab.id)
        group = page.scriptGroup
      }

      publish(tab)
    }

    selectedIndex = selecting

    return removed
  }

  /// Recomputes a tab's entry from its own inputs: the page title, the record, the address, and
  /// what marks it. True when the entry changed.
  @discardableResult
  private func publish(_ tab: BrowserTab) -> Bool {
    titleCleanings += 1

    var markers = AppletMarkerSet()

    if let marker = authority.marker(forTabOwnedBy: ownerTable[tab.id]) { markers.insert(marker) }

    if tab.isPausedByDebugger { markers.insert(AppletMarker(kind: .paused)) }

    if showsRunEnded(tab) {
      markers.insert(AppletMarker(kind: .runEnded, actions: [.rebuildTab]))
    }

    return tab.entry.update(title: Self.title(of: tab), markers: markers)
  }

  // MARK: Owners

  /// Sets or clears the owner of the tabs named. A tab that loses its owner stops reporting
  /// frames and leaves direct control, and a tab that gains one starts reporting. Both event hubs
  /// follow the table. The work is for the tabs named, so a grant's end costs its own tabs.
  func setOwner(_ owner: AppletCaller?, for id: AppletTabID) {
    setOwners(owner, for: [id])
  }

  func setOwners(_ owner: AppletCaller?, for ids: [AppletTabID]) {
    applyOwners(ids.map { ($0, owner) })
  }

  private func replaceOwners(_ table: [AppletTabID: AppletCaller]) {
    var changes: [(AppletTabID, AppletCaller?)] = []

    for (id, owner) in ownerTable where table[id] != owner { changes.append((id, table[id])) }

    for (id, owner) in table where ownerTable[id] == nil { changes.append((id, owner)) }

    applyOwners(changes)
  }

  private func applyOwners(_ changes: [(AppletTabID, AppletCaller?)]) {
    for (id, owner) in changes {
      if let old = ownerTable[id] {
        tabsByOwner[old]?.remove(id)

        if tabsByOwner[old]?.isEmpty == true { tabsByOwner[old] = nil }
      }

      ownerTable[id] = owner

      if let owner {
        tabsByOwner[owner, default: []].insert(id)
        sparedTabs.remove(id)
      }
    }

    eventHub.reconcile(owners: ownerTable)
    rawHub.reconcile(owners: ownerTable)

    for (id, owner) in changes {
      guard let tab = tabByID[id] else { continue }

      let owned = owner != nil

      if owned { tab.startReportingFrames() }

      if !owned { tab.endDirectControl() }

      guard tab.frames.isRecording != owned else { continue }

      tab.frames.isRecording = owned

      if !owned { tab.frames.reset() }
    }
  }

  /// The IDs of the tabs a grant owns.
  func ownedTabs(of owner: AppletCaller) -> [AppletTabID] {
    Array(tabsByOwner[owner] ?? [])
  }

  // MARK: Display

  /// The status bar's word on downloads: one download's name and percent, or a count. The host
  /// shows the segments of the focused pane only.
  private func downloadSegment() -> AppletSegment? {
    let active = downloads.active

    guard let first = active.first else { return nil }

    guard active.count == 1 else {
      return AppletSegment(symbolName: "arrow.down.circle", text: "\(active.count) downloads")
    }

    let name = RunningLabel.clean(first.name, fallback: DownloadName.fallback)
    let shown = name.count > 28 ? String(name.prefix(27)) + "\u{2026}" : name

    guard let fraction = first.fraction else {
      return AppletSegment(symbolName: "arrow.down.circle", text: shown)
    }

    return AppletSegment(
      symbolName: "arrow.down.circle", text: "\(shown) \(Int((fraction * 100).rounded(.down)))%")
  }

  /// Brings the published entries and the host up to date with `change`. The entries of the tabs
  /// `change` names are recomputed, or every entry when it names the whole list. `change` is a
  /// declaration. The host hears what the store journaled, which is exact, and only when something
  /// changed. The host also hears about the pane whenever the saved-state revision moved, whatever
  /// `change` says, so a write that missed its declaration still reaches the next save.
  func refresh(_ change: AppletTabChange) {
    guard !closed else { return }

    if change.isWholeList {
      for tab in tabs { publish(tab) }
    } else {
      for id in change.changed {
        if let named = tabByID[id] { publish(named) }
      }
    }

    verifyDeclaration(change)

    let selectedID = tab.id

    title = tab.entry.title

    segments =
      (tab.isLoading
        ? [AppletSegment(symbolName: "arrow.triangle.2.circlepath", text: "Loading")] : [])
      + (downloadSegment().map { [$0] } ?? [])

    content.show(tabs: publishedTabs)

    let dialogCount = dialogs.pending.count

    let changed =
      revision != lastReported.revision || title != lastReported.title
      || segments != lastReported.segments || unsentGeneration != lastReported.unsent
      || dialogCount != lastReported.dialogs || store.hasPendingChange

    lastReported = Reported(
      revision: revision, title: title, segments: segments, unsent: unsentGeneration,
      dialogs: dialogCount, selected: selectedID, tabCount: tabs.count)

    guard changed else { return }

    host?.appletDidChange(self)

    let reported = store.takeChange()

    verifyDrain(reported, against: change)

    if !reported.isNone { host?.appletTabsDidChange(self, change: reported) }
  }

  /// Checks that cost a constant. A record that changed with no move of the saved-state revision,
  /// and a tab count or selection that changed since the last report with no move, would each skip
  /// a save. Both trip in a debug build and are made good by moving the revision.
  private func verifyDeclaration(_ change: AppletTabChange) {
    for id in change.changed {
      guard let tab = tabByID[id], tab.recordEncodes != tab.encodesAtRevisionMove else { continue }

      assertionFailure("a tab's record changed without moving the saved-state revision")
      tab.encodesAtRevisionMove = tab.recordEncodes
      savedStateChanged()
    }

    if revision == lastReported.revision,
      tabs.count != lastReported.tabCount || tab.id != lastReported.selected
    {
      assertionFailure("the tab list or the selection changed without moving the revision")
      savedStateChanged()
    }
  }

  /// Checks the drained journal against the declaration. A declaration that names a removed tab
  /// the pane still holds, an insert past the tab count, or leaves a changed tab undeclared trips.
  /// A nested refresh may drain inserts and removes before the declaring one runs, so the drain is
  /// not compared with the declaration's removes and inserts.
  private func verifyDrain(_ drained: AppletTabChange, against change: AppletTabChange) {
    guard !change.isWholeList else { return }

    let inserted = change.inserted.allSatisfy { $0.upperBound <= tabs.count }
    let removed = change.removed.allSatisfy { tabByID[$0] == nil }

    if drained.isWholeList || !drained.changed.isSubset(of: change.changed) || !inserted
      || !removed
    {
      assertionFailure("a refresh declared a tab change the tab list does not bear out")
    }
  }
}
