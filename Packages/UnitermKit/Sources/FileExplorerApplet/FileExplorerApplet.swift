import AppKit
import AppletKit
import DirectoryResolution
import FileWatching
import Theme

/// A pane that lists folders, one in each tab.
///
/// Each tab holds its own folder, listing, pick, and history, and a view of its own, made the first
/// time the tab is selected and kept until it closes. Every tab is listed and watched, shown or
/// not, and lists its folder again when the folder changes or the pane gains focus.
///
/// Nothing here reads the disk. Folders are checked and listed by the lookup helpers. A new pane or
/// tab whose folder is gone starts in the home folder, as a terminal does. A restored or reopened tab
/// keeps the folder and says it cannot be found. A folder that could not be checked stays in either,
/// and says so.
@MainActor
public final class FileExplorerApplet: Applet {
  public let typeID = FileExplorerDescription.typeID
  public let isRunningSomething = false
  public weak var host: (any AppletHost)?
  public internal(set) var publishedTabs: AppletTabList

  /// The adds of routed folders. A folder starts in itself, so none waits on a `stat`.
  public let sourceAdds = SourceAdds(startDirectory: { $0.path })

  /// The pane's view: the tab bar and the selected tab's view.
  let container = ViewerTabContainerView()

  public var view: NSView { container }

  /// The tabs, in order, and the store that publishes them. Both change together in `splice`.
  let list: ViewerTabs<ExplorerTab>
  var store: AppletTabStore { list.store }
  var tabs: [ExplorerTab] { list.tabs }

  /// The selected tab.
  var tab: ExplorerTab { list.selected }

  /// The selected tab's folder.
  var folder: FileExplorerFolder { tab.folder }

  /// The selected tab's view.
  var explorer: FileExplorerView { view(of: tab) }

  private var views: [AppletTabID: FileExplorerView] = [:]

  /// The tabs the user closed, newest first.
  var closedTabs: ClosedViewerTabs<JSONValue>

  /// The program that opened each tab, for those a program owns.
  var tabOwners: [AppletTabID: AppletCaller] = [:]

  /// The generation of the control the owners were recorded under.
  var controlGeneration: UInt64?

  var authority = PaneAuthority.none
  private(set) var closed = false
  private(set) var started = false

  private let home: ResolvedDirectory
  private let lister: FolderLister
  private let scheduler: any WatchScheduler
  private let times: ExplorerTimes
  private let subscribe: TimeChangeObserver.Subscribe

  private var palette = ThemePalette.latte

  /// The width the host's pane badge needs at the trailing edge of the pane's top row.
  private var badgeReserve: CGFloat = 0

  /// Counts the saved changes. See `savedStateRevision`.
  private var revision: UInt64 = 0

  /// Ends the question about a large open when the pane closes.
  private let questions = LinkLifetime()

  /// The question that waits for the user's answer, if one does. A test waits for it.
  private var pendingQuestion: Task<Void, Never>?

  /// The look at whether the keyboard has left the pane. A test waits for it.
  private var pendingFocusCheck: Task<Void, Never>?

  /// Whether a window is the key one. A test supplies its own, since its windows are never key.
  var windowIsKey: (NSWindow) -> Bool = { $0.isKeyWindow }

  /// A pane in `start`. A resolved directory shows at once, a held one is checked when the pane
  /// starts, and none shows the home folder.
  public convenience init(
    start: StartDirectory? = nil, home: ResolvedDirectory, lister: FolderLister
  ) {
    self.init(
      start: start, home: home, lister: lister, times: .system,
      subscribe: TimeChangeObserver.system)
  }

  /// A pane for a routed folder. The folder is listed with no check before it, so one that is gone
  /// or cannot be read says so and never gives way to home.
  public convenience init(
    showing folder: String, home: ResolvedDirectory, lister: FolderLister
  ) {
    let directory = FileExplorerFolder(path: folder, state: .shown)
    let scheduler = DispatchWatchScheduler()

    self.init(
      tabs: [
        ExplorerTab(
          folder: directory, keepsMissingFolder: false, home: home, lister: lister,
          scheduler: scheduler)
      ], selected: 0, closed: [], home: home, lister: lister, scheduler: scheduler,
      times: .system, subscribe: TimeChangeObserver.system)
  }

  convenience init(
    start: StartDirectory?, home: ResolvedDirectory, lister: FolderLister,
    times: ExplorerTimes, subscribe: @escaping TimeChangeObserver.Subscribe,
    scheduler: any WatchScheduler = DispatchWatchScheduler()
  ) {
    let folder: FileExplorerFolder

    switch start {
    case .resolved(let directory):
      folder = FileExplorerFolder(path: directory.path, state: .shown)

    case .held(let path):
      folder = FileExplorerFolder(path: path, state: .requested)

    case nil:
      folder = FileExplorerFolder(path: home.path, state: .shown)
    }

    self.init(
      tabs: [
        ExplorerTab(
          folder: folder, keepsMissingFolder: false, home: home, lister: lister,
          scheduler: scheduler)
      ], selected: 0, closed: [], home: home, lister: lister, scheduler: scheduler,
      times: times, subscribe: subscribe)
  }

  /// A pane as its saved description held it. Each folder is checked when the pane starts.
  convenience init(
    restoring restore: FileExplorerDescription.Restore, home: ResolvedDirectory,
    lister: FolderLister, scheduler: any WatchScheduler = DispatchWatchScheduler()
  ) {
    let tabs = zip(restore.folders, restore.trees).map { path, tree in
      ExplorerTab(
        folder: FileExplorerFolder(path: path, state: .requested), tree: tree,
        keepsMissingFolder: true, home: home, lister: lister, scheduler: scheduler)
    }

    self.init(
      tabs: tabs, selected: restore.selected, closed: restore.closed, home: home,
      lister: lister, scheduler: scheduler, times: .system, subscribe: TimeChangeObserver.system)
  }

  private init(
    tabs: [ExplorerTab], selected: Int, closed: [FileExplorerDescription.ClosedTab],
    home: ResolvedDirectory, lister: FolderLister, scheduler: any WatchScheduler,
    times: ExplorerTimes, subscribe: @escaping TimeChangeObserver.Subscribe
  ) {
    self.home = home
    self.lister = lister
    self.scheduler = scheduler
    self.times = times
    self.subscribe = subscribe
    list = ViewerTabs(tabs: tabs, selected: selected)
    closedTabs = ClosedViewerTabs(closed)
    publishedTabs = AppletTabList(following: list.store)

    for tab in tabs { wire(tab) }

    wireTabBar()
    retitle()
    _ = store.takeChange()
    container.show(tabs: publishedTabs)
    showSelected(takingKeyboard: false)
  }

  public var title: String { folder.title }

  public var segments: [AppletSegment] { [] }

  /// The folder as typed, so a link keeps its own path.
  public var currentDirectory: String? { AppletDirectory.absolute(folder.path) }

  public func start(origin: StartOrigin) {
    guard !started else { return }

    started = true
    startInOrder(tabs)
  }

  /// Starts the selected tab first, so its requests are ahead of the others'.
  private func startInOrder(_ new: [ExplorerTab]) {
    let selected = tab

    for tab in new where tab === selected { tab.start() }

    for tab in new where tab !== selected { tab.start() }
  }

  // MARK: Tabs

  func makeTab(
    folder: FileExplorerFolder, tree: JSONValue? = nil, keepsMissingFolder: Bool
  ) -> ExplorerTab {
    let tab = ExplorerTab(
      folder: folder, tree: tree, keepsMissingFolder: keepsMissingFolder, home: home,
      lister: lister, scheduler: scheduler)
    wire(tab)

    return tab
  }

  private func wire(_ tab: ExplorerTab) {
    tab.onChange = { [weak self, weak tab] old in
      if let tab { self?.tabDidChange(tab, from: old) }
    }
    tab.isFocused = { [weak self, weak tab] in
      guard let self, let tab else { return false }

      return self.tab === tab && isPaneFocused
    }
  }

  /// True while the user is in the pane: it holds the keyboard, and its window is key.
  private var isPaneFocused: Bool {
    hasFocus && container.window.map(windowIsKey) == true
  }

  /// Judged on the main actor's next turn, so a move of the keyboard inside the pane is not a loss.
  private func focusMayHaveLeft() {
    guard !closed, pendingFocusCheck == nil else { return }

    pendingFocusCheck = Task { [weak self] in
      guard let self else { return }

      pendingFocusCheck = nil

      if !closed, !isPaneFocused {
        for tab in tabs { tab.focusLeft() }
      }
    }
  }

  private func view(of tab: ExplorerTab) -> FileExplorerView {
    if let view = views[tab.id] { return view }

    let view = FileExplorerView(times: times, subscribe: subscribe)
    view.waitingView.onStartInHome = { [weak tab] in tab?.goHome() }
    view.onBack = { [weak tab] in tab?.goBack() }
    view.onEnclosing = { [weak tab] in tab?.goToEnclosing() }
    view.onHome = { [weak tab] in tab?.goHome() }
    view.onReload = { [weak tab] in tab?.reload() }
    view.pathBar.onGo = { [weak tab] path in tab?.go(to: path) }
    view.listing.onPick = { [weak tab] names in tab?.pick(names) }
    view.listing.onOpen = { [weak self, weak tab] in
      if let tab { self?.openPicked(in: tab) }
    }
    view.onTakeFocus = { [weak tab] in tab?.refreshForFocus() }
    view.onLoseFocus = { [weak self] in self?.focusMayHaveLeft() }
    view.listing.onHoldChange = { [weak tab] held in tab?.setHeld(held) }
    view.listing.pathForDrag = { [weak tab] entry in tab?.dragPath(of: entry) }
    view.listing.refusesDrag = { [weak tab] entries in tab?.refuseDrag(of: entries) }
    view.apply(palette)
    views[tab.id] = view

    return view
  }

  private func wireTabBar() {
    container.tabBar.onSelect = { [weak self] id in _ = self?.selectTab(id: id) }
    container.tabBar.onClose = { [weak self] id in
      Task { @MainActor [weak self] in _ = await self?.closeTabs(ids: [id]) }
    }
    container.tabBar.onMenu = { [weak self] id in
      guard let self else { return nil }

      return host?.applet(self, menuForTab: id)
    }
    container.tabBar.onNew = { [weak self] in _ = self?.openTab(startingIn: nil) }
  }

  /// Changes the tab list, then brings what follows the list up to date. `removing` is ascending,
  /// and `at` counts from the tabs that stay. The caller shows the selected tab and reports.
  private func splice(
    removing indexes: [Int] = [], inserting new: [ExplorerTab] = [], at position: Int = 0,
    selecting next: ExplorerTab
  ) {
    if next !== tab { tab.setInFront(false) }

    list.splice(removing: indexes, inserting: new, at: position, selecting: next)
    tabOwners = tabOwners.filter { list.byID[$0.key] != nil }
    revision &+= 1
    retitle()
    container.show(tabs: publishedTabs)
  }

  /// Adds `new` at `position`, and starts them when the pane has started. It selects `next`, or
  /// keeps the selection for nil.
  func insert(
    _ new: [ExplorerTab], at position: Int, selecting next: ExplorerTab?, takingKeyboard: Bool
  ) {
    let previous = tab

    splice(inserting: new, at: position, selecting: next ?? previous)

    if tab !== previous { showSelected(takingKeyboard: takingKeyboard) }

    if started { startInOrder(new) }

    report()
  }

  private func showSelected(takingKeyboard: Bool) {
    let tab = tab
    let view = view(of: tab)

    tab.setInFront(true)
    container.show(view)
    updateBadgeReserve()
    container.layoutSubtreeIfNeeded()
    view.show(tab, takingKeyboard: takingKeyboard)

    if takingKeyboard { tab.refreshForFocus() }
  }

  /// True while the pane's view holds the window's first responder.
  var hasFocus: Bool {
    guard let responder = container.window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: container)
  }

  public func selectTab(id: AppletTabID) -> Bool {
    guard let tab = list.byID[id] else { return false }

    select(tab)

    return true
  }

  private func select(_ next: ExplorerTab) {
    guard !closed else { return }

    guard next !== tab else {
      container.tabBar.revealSelected()
      return
    }

    // Read before the swap, since taking the view out drops the keyboard.
    let hadFocus = hasFocus

    splice(selecting: next)
    showSelected(takingKeyboard: hadFocus)
    report()
  }

  public func closeCurrentTab() async -> TabCloseResult {
    await closeTabs(ids: [store.selected])
  }

  /// Closes the tabs with these IDs. Nothing is asked, since a tab holds no edits and Reopen brings
  /// it back. Closing every tab is a pane close, which the host owns.
  public func closeTabs(ids: [AppletTabID]) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    let leaving = Set(ids.filter { list.byID[$0] != nil })

    guard !closed, !leaving.isEmpty else { return .declined }

    guard leaving.count < tabs.count else { return .nothingToClose }

    let indexes = tabs.indices.filter { leaving.contains(tabs[$0].id) }

    for index in indexes.reversed() { recordClosed(tabs[index], at: index) }

    let hadFocus = hasFocus
    let removed = indexes.map { tabs[$0] }
    let selectedLeaves = leaving.contains(store.selected)

    splice(removing: indexes, selecting: list.successor(leaving: leaving))

    for tab in removed {
      tab.close()
      views[tab.id] = nil
    }

    if selectedLeaves { showSelected(takingKeyboard: hadFocus) } else { updateBadgeReserve() }

    report()

    return .closed
  }

  private func recordClosed(_ tab: ExplorerTab, at index: Int) {
    guard let host else { return }

    closedTabs.record(
      FileExplorerDescription.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: tab.entry.title, record: tab.tree))
  }

  public var closedTabStamps: [UInt64] { closedTabs.stamps }

  public func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard !closed else { return .missing }

    return closedTabs.beginReopen(stamp: stamp)
  }

  /// Brings the tab back at its former place, with a new ID and no owner. Its folder is checked
  /// by a lookup helper, and one that is gone stays and says so.
  public func reopenTab(stamp: UInt64, startingIn directory: ResolvedDirectory?, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.entry(stamp: stamp),
      let path = try? FileExplorerDescription.folder(of: entry.record)
    else { return .missing }

    closedTabs.remove(stamp: stamp)

    let tab = makeTab(
      folder: FileExplorerFolder(path: path, state: .requested), tree: entry.record,
      keepsMissingFolder: true)

    insert(
      [tab], at: min(max(entry.index, 0), tabs.count), selecting: select ? tab : nil,
      takingKeyboard: hasFocus)

    return .reopened(title: entry.title)
  }

  // MARK: Opening

  /// Opens what is picked in `source`. One folder alone is entered, since a routed folder would
  /// leave the tab, for a terminal or for a tab of its own. Otherwise each folder opens in a tab of
  /// its own, and the files go to the host, which finds the pane for each and asks before a large
  /// batch. A large number of folders is asked about here first.
  func openPicked(in source: ExplorerTab) {
    guard !closed, source === tab, pendingQuestion == nil else { return }

    let all = source.pickedEntries

    if all.count == 1, let only = all.first, only.isFolder {
      source.enter(only)
      return
    }

    // A repaired name could be another file's, so it is opened by neither. A link whose drive has
    // not answered may lead to a folder or a file, so it is opened as neither.
    let picked = all.filter { $0.hasExactName && $0.kind != .link }
    let leftOut = all.filter { !$0.hasExactName || $0.kind == .link }

    let folders = picked.filter(\.isFolder).map {
      FolderPath.appending($0.name, to: source.folder.path)
    }
    let files = picked.filter { !$0.isFolder }.map {
      // Told that it is no directory, the URL reads nothing from disk as it is made.
      URL(
        fileURLWithPath: FolderPath.appending($0.name, to: source.folder.path), isDirectory: false)
    }

    guard folders.count > BatchOpen.confirmationThreshold, let host else {
      open(folders: folders, files: files, after: source, leftOut: leftOut)
      return
    }

    let question = Self.question(folders: folders.count, files: files.count)

    pendingQuestion = Task { [weak self, weak source] in
      guard let self else { return }

      let confirmed = await host.applet(self, confirm: question, lifetime: questions)

      pendingQuestion = nil

      if confirmed, !closed {
        open(folders: folders, files: files, after: source, leftOut: leftOut)
      }
    }
  }

  /// The question before many folders open. It counts the files in unless there are more than the
  /// threshold, where the host asks about those it can open and about none when it can open too few.
  static func question(folders: Int, files: Int) -> AppletConfirmation {
    let tabs = "\(folders) folders open in new tabs."
    var title = "Open \(folders) folders?"
    var detail = tabs

    // A file no applet claims does not open, so the question promises only the try.
    if files > 0 {
      let named = files == 1 ? "the file" : "the \(files) files"
      detail = "\(tabs) uniterm then tries to open \(named) as usual."
    }

    if (1...BatchOpen.confirmationThreshold).contains(files) {
      title = "Open \(folders + files) items?"
    }

    return AppletConfirmation(
      title: title, detail: detail, confirmTitle: "Open", cancelTitle: "Cancel")
  }

  /// Opens a tab for each folder after `source`, the last one selected, then hands the files to the
  /// host. The folders were just listed as folders, so none is checked, and one that has gone since
  /// stays and says so.
  private func open(
    folders: [String], files: [URL], after source: ExplorerTab?, leftOut: [FolderEntry]
  ) {
    if !folders.isEmpty {
      let new = folders.map {
        makeTab(folder: FileExplorerFolder(path: $0, state: .shown), keepsMissingFolder: false)
      }
      let place = source.flatMap { list.byID[$0.id] } ?? tab

      insert(new, at: place.entry.position + 1, selecting: new.last, takingKeyboard: hasFocus)
    }

    if files.count == 1 {
      host?.applet(self, open: files[0])
    } else if !files.isEmpty {
      host?.applet(self, openFiles: files)
    }

    // Said by the tab that shows now, which a new folder's tab may be.
    tab.sayLeftOut(leftOut, from: "Not opened")
  }

  // MARK: Reporting

  private func tabDidChange(_ changed: ExplorerTab, from old: String) {
    guard !closed, list.byID[changed.id] === changed else { return }

    if changed.folder.path != old {
      changed.tree = FileExplorerDescription.tree(folder: changed.folder.path)
      revision &+= 1
      retitle()
    }

    // A hidden tab draws when it is selected.
    if changed === tab { explorer.show(changed) }

    report()
  }

  /// Brings every tab's entry up to date. A title depends on the other tabs' folders.
  func retitle() {
    let titles = FolderTabTitles.titles(for: tabs.map(\.folder.path))

    for (tab, title) in zip(tabs, titles) {
      let markers = authority.markers(forTab: tab.id, ownedBy: tabOwners[tab.id])

      tab.entry.update(title: title, markers: markers)
    }
  }

  /// Tells the host what changed. The revision moves before this, so a save is never lost.
  func report() {
    guard !closed else { return }

    if store.hasPendingChange {
      container.show(tabs: publishedTabs)
      updateBadgeReserve()
    }

    host?.appletDidChange(self)

    let change = store.takeChange()

    if !change.isNone { host?.appletTabsDidChange(self, change: change) }
  }

  /// Waits for what the tabs read now, and for an open question. Tests use it. The app never waits.
  func settle() async {
    await pendingQuestion?.value
    await pendingFocusCheck?.value

    for tab in tabs { await tab.settle() }
  }

  // MARK: Applet

  public func focus() {
    explorer.takeKeyboard()
    tab.refreshForFocus()
  }

  public func willQuit() {}

  public func close() {
    started = true
    closed = true
    questions.end()
    sourceAdds.cancel()

    container.tabBar.onSelect = nil
    container.tabBar.onClose = nil
    container.tabBar.onMenu = nil
    container.tabBar.onNew = nil

    for tab in tabs { tab.close() }

    for view in views.values { view.listing.closeRefusal() }
  }

  /// The description a pane saves, with the closed tabs that undo brings back beside it.
  public func describe() -> AppletDescription {
    FileExplorerDescription.description(
      trees: tabs.map(\.tree), selected: list.selectedPosition, closed: closedTabs.items)
  }

  public func savedDescription() -> AppletDescription {
    FileExplorerDescription.description(trees: tabs.map(\.tree), selected: list.selectedPosition)
  }

  public var savedStateRevision: UInt64? { revision }

  public func apply(_ palette: ThemePalette) {
    self.palette = palette
    container.apply(palette)

    for view in views.values { view.apply(palette) }
  }

  public func hostBadgeReachDidChange(_ width: CGFloat) {
    badgeReserve = width
    updateBadgeReserve()
  }

  /// The badge sits at the trailing edge of the top row. That row is the tab bar while the bar
  /// shows, and the path bar otherwise.
  private func updateBadgeReserve() {
    let barShows = publishedTabs.showsBar

    container.tabBar.trailingReserve = badgeReserve

    for view in views.values { view.pathBar.trailingReserve = barShows ? 0 : badgeReserve }
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    retitle()
    store.markWholeList()
    report()
  }
}

extension FileExplorerApplet: UserFileSourcing {
  /// The real path of the folder that was listed, or a path no scope holds while that is not known.
  public var userFileSource: String? { folder.userFileSource }

  public func userFileSource(of tab: AppletTabID) -> String? {
    list.byID[tab]?.folder.userFileSource ?? UnreadableTabSource.path
  }

  /// The folder's own name. A published title may show the folders above it, which would tell a
  /// program of another tab with the same name.
  public func programTitle(of tab: AppletTabID) -> String? {
    list.byID[tab]?.folder.title ?? ""
  }
}
