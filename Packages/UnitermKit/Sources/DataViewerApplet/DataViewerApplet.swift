import AppKit
import AppletKit
import DirectoryResolution
import SourceAccess
import StatusKit
import TableData
import Theme

/// Shows each file of a pane as a table in a tab, with a sort and a filter.
///
/// A new pane, a restore, and a retry load in place through `replaceSource`. The file is found off
/// the main thread and handed to the session, which reads it, also off the main thread. The
/// applet shows what the selected tab's session holds.
///
/// The pane-local Open, Cmd-T, and a drop each add a tab for the file and select it. A program's
/// `send` fills the tab it names through `beginAsideLoad`. The tab keeps its table and its saved
/// description while a second session reads the new file. The new table shows at its first rows
/// and streams the rest, and the old session stays in memory until the load ends. The saved
/// description follows the new file only when the load ends completed, or stopped early with rows.
/// A load that fails, or stops with no rows, closes the new session and puts the old table back
/// with its sort, filter, and scroll.
///
/// A tab that loaded keeps its rows while it is hidden. A restored tab reads its file the first
/// time it is selected. The description holds each tab's file path and bookmark, never its rows.
/// `describe()` reads memory only.
@MainActor
public final class DataViewerApplet: Applet, SourceReplacing, ViewerTabOwning, TabOpenRefusing,
  TabNavigating
{
  public let typeID = DataViewerDescription.typeID
  public weak var host: (any AppletHost)?
  public let isRunningSomething = false

  public private(set) var title = DataViewerApplet.untitled
  public private(set) var segments: [AppletSegment] = []
  public internal(set) var publishedTabs: AppletTabList

  /// Who owns each tab, in a pane a program reaches as a member of its group.
  var tabOwners = ViewerTabOwners()

  /// The grants that can act on the pane now. A tab carries the authority marker while the grant
  /// that owns it can.
  private(set) var authority = PaneAuthority.none
  public let openPicker: OpenPicker

  public let directoryResolver: DirectoryResolver

  /// Finds a tab's file again, through the lookup helpers in the app.
  let sources: SourceResolver

  /// Required by the source-replacing contract. The pane never starts a swap, since every open
  /// adds a tab.
  public let sourceSwap = SourceSwap()

  /// The ordered adds of the user's opens.
  public let sourceAdds = SourceAdds()

  public var shownSourceName: String? { selected.fileName }

  static let untitled = DataTab.untitled

  /// The tabs, in order, and the store that publishes them. Both change together in `splice`.
  let list: ViewerTabs<DataTab>
  var store: AppletTabStore { list.store }
  var tabs: [DataTab] { list.tabs }
  var tabByID: [AppletTabID: DataTab] { list.byID }

  /// The pane's view: the tab bar and the selected tab's view.
  let container = ViewerTabContainerView()

  /// The notices already posted to the status bar for each tab's file.
  var notices = TabNotices()

  /// Reaches the status bar for every alert.
  var alerts = AppletAlerts()

  var closed = false
  private(set) var started = false

  /// The origin the pane started with. A restored tab that loads at its first selection loads with
  /// it, as the first load of restored state.
  var startedOrigin = StartOrigin.user
  let budget: TableBudget
  let pageTarget: Int

  /// The tabs the user closed, newest first.
  var closedTabs = ClosedViewerTabs<DataViewerDescription>()

  /// Counts the saved changes. See `savedStateRevision`.
  private(set) var revision: UInt64 = 0

  /// How many saved descriptions were built. A test reads it to show a change check builds none.
  private(set) var payloadBuilds = 0

  /// How many undo parts were built. A test reads it to show a save builds none.
  private(set) var undoPartBuilds = 0

  /// What the host was last told, so a report with nothing new tells it nothing.
  private var lastReportedRevision: UInt64 = 0

  /// Reads every file a session loads. A test holds a load open at a chosen point through it.
  var sessionLoader: TableSession.Loader = TableSession.readFile {
    didSet {
      for tab in tabs { tab.primary.loader = sessionLoader }
    }
  }

  /// Where a value popover's Copy writes. The system pasteboard in the app, and a private named
  /// one in tests, since the system clipboard may hold the user's secrets.
  private let pasteboard: NSPasteboard
  var palette = ThemePalette.latte

  /// An empty pane that starts in `startDirectory`. The directory is explicit, and the applet never
  /// reads it from another pane.
  public convenience init(
    startDirectory: String?, budget: TableBudget = .shared,
    pageTarget: Int = TableLoader.defaultPageTarget,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick,
    pasteboard: NSPasteboard = .general
  ) {
    self.init(
      first: DataTab(
        record: DataViewerDescription(startDirectory: startDirectory),
        session: TableSession(budget: budget, sources: sources, pageTarget: pageTarget)),
      budget: budget, pageTarget: pageTarget, directories: directories, sources: sources,
      picker: picker,
      pasteboard: pasteboard)
  }

  /// Restores a pane from its description. The file is found and read when the pane starts, so
  /// restoring touches nothing on disk. A description this build cannot read is refused.
  public convenience init(
    restoring description: AppletDescription, budget: TableBudget = .shared,
    pageTarget: Int = TableLoader.defaultPageTarget,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick,
    pasteboard: NSPasteboard = .general
  ) throws {
    self.init(
      restored: try DataViewerPane(description), budget: budget, pageTarget: pageTarget,
      directories: directories, sources: sources, picker: picker, pasteboard: pasteboard)
  }

  /// Restores a pane of one tab from its record.
  public convenience init(
    restored record: DataViewerDescription, budget: TableBudget = .shared,
    pageTarget: Int = TableLoader.defaultPageTarget,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick,
    pasteboard: NSPasteboard = .general
  ) {
    self.init(
      restored: DataViewerPane(
        tabs: [
          DataViewerPane.Entry(
            record: record, tree: (try? JSONValue(encoding: record)) ?? .object([:]))
        ],
        selected: 0),
      budget: budget, pageTarget: pageTarget, directories: directories, sources: sources,
      picker: picker,
      pasteboard: pasteboard)
  }

  /// The restore a launch uses. The pane came from the step, which ran off the main thread. Only
  /// the selected tab gets a view, and no tab reads its file before the pane starts.
  convenience init(
    restored pane: DataViewerPane, budget: TableBudget = .shared,
    pageTarget: Int = TableLoader.defaultPageTarget,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick,
    pasteboard: NSPasteboard = .general
  ) {
    self.init(
      tabs: pane.tabs.map {
        DataTab(
          restoring: $0,
          session: TableSession(budget: budget, sources: sources, pageTarget: pageTarget))
      },
      selected: pane.selected, closed: pane.closed, budget: budget, pageTarget: pageTarget,
      directories: directories, sources: sources, picker: picker, pasteboard: pasteboard)
  }

  private convenience init(
    first: DataTab, budget: TableBudget, pageTarget: Int, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker, pasteboard: NSPasteboard
  ) {
    self.init(
      tabs: [first], selected: 0, closed: [], budget: budget, pageTarget: pageTarget,
      directories: directories, sources: sources, picker: picker, pasteboard: pasteboard)
  }

  private init(
    tabs: [DataTab], selected: Int, closed: [DataViewerPane.ClosedTab], budget: TableBudget,
    pageTarget: Int, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker,
    pasteboard: NSPasteboard
  ) {
    openPicker = picker
    directoryResolver = directories
    self.sources = sources
    self.pasteboard = pasteboard
    self.budget = budget
    self.pageTarget = pageTarget
    list = ViewerTabs(tabs: tabs, selected: selected)
    closedTabs = ClosedViewerTabs(closed)
    publishedTabs = AppletTabList(following: list.store)

    for tab in tabs { tab.primary.loader = sessionLoader }

    for tab in tabs { wire(tab) }

    syncSelection()

    wireTabBar()

    let first = tabs[selected]

    container.show(ensureView(first))

    for tab in tabs { publish(tab) }

    _ = store.takeChange()

    container.show(tabs: publishedTabs)

    refresh(first)
  }

  /// The restore pair the app registers.
  public static func restoration(
    directories: DirectoryResolver, sources: SourceResolver, picker: @escaping OpenPicker
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: DataViewerDescription.typeID,
      step: { try DataViewerPane($0) },
      build: {
        DataViewerApplet(restored: $0, directories: directories, sources: sources, picker: picker)
      })
  }

  /// The factory behind the router and the launcher: a pane that starts in `startDirectory` and
  /// opens `file` as its first tab, with no empty tab beside it.
  public static func opening(
    _ source: SourceFile, startDirectory: String, budget: TableBudget = .shared,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick,
    pasteboard: NSPasteboard = .general
  ) throws -> DataViewerApplet {
    let applet = DataViewerApplet(
      startDirectory: startDirectory, budget: budget, directories: directories, sources: sources,
      picker: picker,
      pasteboard: pasteboard)
    applet.replaceSource(reading: source, startDirectory: startDirectory)

    return applet
  }

  /// As above, for a file read by its path.
  public static func opening(
    _ file: URL, startDirectory: String, budget: TableBudget = .shared,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick,
    pasteboard: NSPasteboard = .general
  ) throws -> DataViewerApplet {
    try opening(
      SourceFile(file), startDirectory: startDirectory, budget: budget, directories: directories,
      sources: sources,
      picker: picker, pasteboard: pasteboard)
  }

  public var view: NSView { container }

  /// The selected tab's file's folder, else the directory the tab started in, as held. Nothing
  /// checks that either exists.
  public var currentDirectory: String? {
    Self.directory(of: selected)
  }

  static func directory(of tab: DataTab) -> String? {
    if let path = tab.displayed.path,
      let folder = AppletDirectory.absolute((path as NSString).deletingLastPathComponent)
    {
      return folder
    }

    return AppletDirectory.absolute(tab.displayed.startDirectory)
  }

  // MARK: The selected tab

  /// The tab on screen.
  var selected: DataTab { list.selected }

  var selectedPosition: Int { list.selectedPosition }

  /// The selected tab's view.
  var content: DataViewerView { ensureView(selected) }

  /// The selected tab's table on screen.
  var session: TableSession { selected.session }
  var primary: TableSession { selected.primary }
  var record: DataViewerDescription { selected.record }
  var displayed: DataViewerDescription { selected.displayed }
  var aside: DataAside? { selected.aside }
  var covered: CoveredTable? { selected.covered }
  var shownRecord: DataViewerDescription? { selected.shownRecord }
  var valuePopover: ValuePopover? { selected.valuePopover }
  var loadOrigin: LoadOrigin { selected.loadOrigin }
  var sortOrigin: LoadOrigin { selected.sortOrigin }
  var resolvedNotice: String? { selected.resolvedNotice }
  var fileName: String? { selected.fileName }

  /// The notices about what loaded in the selected tab.
  var loadNotices: [AppletNotice] { notices(of: selected) }

  /// A tab's view, built the first time it is needed.
  func ensureView(_ tab: DataTab) -> DataViewerView {
    if let view = tab.view { return view }

    let view = DataViewerView(session: tab.session, readWait: tab.readWait)

    tab.view = view
    wire(view, for: tab)
    view.apply(palette)

    return view
  }

  func wire(_ tab: DataTab) {
    tab.primary.waiting = tab.driveWaiting
    tab.primary.onChange = { [weak self, weak tab] in
      guard let self, let tab else { return }

      if !tab.primary.isReadingAgain { tab.endReadingAgain() }

      primaryDidChange(tab)
    }
  }

  private func wireTabBar() {
    container.tabBar.onSelect = { [weak self] id in _ = self?.selectTab(id: id) }
    container.tabBar.onClose = { [weak self] id in
      guard let self, tabByID[id] != nil else { return }

      Task { @MainActor [weak self] in _ = await self?.closeTabs(ids: [id]) }
    }
    container.tabBar.onMenu = { [weak self] id in
      guard let self else { return nil }

      return host?.applet(self, menuForTab: id)
    }
    container.tabBar.onNew = { [weak self] in self?.openPanelForNewTab() }
  }

  private func wire(_ view: DataViewerView, for tab: DataTab) {
    view.onSort = { [weak tab] column in
      tab?.sortOrigin = .user
      tab?.session.cycleSort(column)
    }
    view.onFilter = { [weak tab] text in tab?.session.setFilter(text) }
    view.onFind = { [weak tab] text in tab?.session.setFind(text) }
    view.onStep = { [weak tab] forward in tab?.session.stepMatch(forward: forward) }
    view.onOpen = { [weak self] in self?.openPanelForNewTab() }
    view.onTryAgain = { [weak self, weak tab] in
      if let tab { self?.tryAgain(tab) }
    }
    view.onDrop = { [weak self] urls in self?.handleDrop(urls) ?? false }
    view.onExpand = { [weak self, weak tab] request in
      guard let self, let tab else { return }

      expand(request, in: tab)
    }
    view.onShowValue = { [weak self, weak tab] request in
      guard let self, let tab else { return }

      showValue(request, in: tab)
    }
    view.onSheet = { [weak self, weak tab] name in
      guard let self, let tab else { return }

      selectSheet(name, in: tab)
    }
  }

  /// Shows another sheet of the open workbook. The choice is in the description at once, so a
  /// reopen or a relaunch brings the same sheet back. A table that has not committed yet keeps it
  /// for its own description.
  private func selectSheet(_ name: String, in tab: DataTab) {
    if tab.shownRecord != nil {
      tab.shownRecord?.sheet = name
    } else {
      tab.record.sheet = name
      tab.describesFromRecord = false
    }

    // A sheet is a load of its own. The old sheet's notices are spent, and the file was found
    // once already.
    notices.reset(tab.id)
    tab.resolvedNotice = nil
    tab.loadOrigin = .user
    tab.sortOrigin = .user
    tab.session.selectSheet(name)
  }

  // MARK: Find

  /// True when the pane shows a table, which is what the find commands need.
  var hasTable: Bool { selected.view?.body == .table }

  /// Opens the find bar and puts the keyboard in it.
  func showFind() {
    content.showFind()
  }

  /// Steps to the next or the previous match. With no query to step through, it opens the find bar
  /// instead, as Find Next does in other macOS apps.
  func stepFind(forward: Bool) {
    guard !session.findQuery.isEmpty else {
      content.showFind()
      return
    }

    session.stepMatch(forward: forward)
  }

  func focusFilter() {
    content.focusFilter()
  }

  private func findDisplay(of tab: DataTab) -> FindDisplay {
    let session = tab.session
    let query = session.findQuery

    guard !query.isEmpty else { return FindDisplay() }

    let matches = session.matches
    var status: String

    if session.isSearching {
      status = "Searching\u{2026}"
    } else if matches.isEmpty {
      status = "No matches"
    } else {
      let position = (session.currentMatch ?? 0) + 1
      let more = matches.isTruncated ? "+" : ""
      let noun = matches.count == 1 && !matches.isTruncated ? "match" : "matches"
      status = "\(position.formatted()) of \(matches.count.formatted())\(more) \(noun)"
    }

    let loaded = DataViewerNotices.rowCount(session.snapshot.rowCount)
    let visible = session.visibleCount.formatted()
    let cut = session.phase == .stoppedAtBudget || session.phase == .stoppedLowMemory
    let filtered = session.visibleCount != session.snapshot.rowCount

    switch (cut, filtered) {
    case (true, true): status += " in \(visible) of the first \(loaded)"
    case (true, false): status += " in the first \(loaded)"
    case (false, true): status += " in \(visible) of \(loaded)"
    case (false, false): break
    }

    return FindDisplay(query: query, status: status)
  }

  private func revealCurrentMatch(of tab: DataTab, in view: DataViewerView) {
    let session = tab.session

    guard session.matchRevision != tab.revealedRevision else { return }

    tab.revealedRevision = session.matchRevision

    if let current = session.currentMatch {
      let place = session.matches.position(at: current)
      view.reveal(row: place.row, column: place.column)
    }
  }

  // MARK: Nested

  /// Opens a nested cell as a table in a popover over the cell, within this pane.
  private func expand(_ request: NestedRequest, in tab: DataTab) {
    tab.closePopovers()

    let table = NestedTable(
      bytes: request.bytes, title: request.title, budget: budget, sources: sources,
      palette: palette,
      pageTarget: pageTarget, pasteboard: pasteboard)
    table.onNotice = { [weak self] notice in
      guard let self else { return }

      alerts.deliver(notice, origin: .user, from: self, to: host)
    }

    tab.nested = table
    table.present(relativeTo: request.rect, of: request.anchor)
  }

  /// Shows a cell's whole value in a popover over the cell.
  private func showValue(_ request: ValueRequest, in tab: DataTab) {
    tab.closePopovers()

    let popover = ValuePopover(request, palette: palette, pasteboard: pasteboard)
    tab.valuePopover = popover
    popover.present(relativeTo: request.rect, of: request.anchor)
  }

  /// Closes the selected tab's nested table and value popover, whichever is open. A tab shows one
  /// at a time.
  func closePopovers() {
    selected.closePopovers()
  }

  // MARK: Source

  /// Shows `file` in place of what the selected tab shows, at once. The load before it stops, and
  /// the new file starts with no sort and no filter. Nothing here touches the disk, so a missing or
  /// unreadable file shows its message in the tab.
  ///
  /// This suits a new pane, a restore, and a retry, where the tab has no file to keep. A file a
  /// program sends goes through `beginAsideLoad`, so a file that cannot be read leaves the table in
  /// place.
  public func replaceSource(with file: URL, startDirectory: String) throws {
    replaceSource(reading: SourceFile(file), startDirectory: startDirectory)
  }

  private func replaceSource(reading source: SourceFile, startDirectory: String) {
    let file = source.url
    let tab = selected

    supersedeAside(tab)

    tab.record = DataViewerDescription(startDirectory: startDirectory, path: file.path)
    tab.describesFromRecord = false
    tab.restoreWaitsForStart = false

    open(
      tab, path: file.path, bookmark: nil, restoring: nil, sheet: nil, origin: .user,
      source: source)
  }

  func open(
    _ tab: DataTab, path: String, bookmark: Data?, restoring query: TableQuery?, sheet: String?,
    origin: LoadOrigin, source: SourceFile? = nil, ask: SourceAsk = SourceAsk()
  ) {
    supersedeAside(tab)
    tab.opening?.cancel()
    tab.bookmarkRenewal.cancel()
    tab.openGeneration += 1
    tab.loadOrigin = origin
    tab.sortOrigin = origin
    tab.resolvedNotice = nil
    notices.reset(tab.id)
    tab.closePopovers()

    let generation = tab.openGeneration

    tab.show(tab.primary, reading: source)
    tab.lookupUnanswered = false
    tab.primary.close()
    refresh(tab)

    tab.opening = Task { [weak self, weak tab] in
      guard let sources = self?.sources else { return }

      let result = await sources.resolve(path: path, bookmark: bookmark, ask: ask)

      guard let self, let tab, generation == tab.openGeneration, !closed, !tab.closed else {
        return
      }

      tab.opening = nil
      tab.describesFromRecord = false

      switch result {
      case .success(let resolved):
        tab.record.bookmark = resolved.bookmark

        if let movedFrom = resolved.movedFrom {
          tab.record.path = movedFrom
          tab.resolvedNotice = "Moved. Found at \(movedFrom)."
        }

        tab.bookmarkRenewal.start(resolved, using: sources) { [weak self, weak tab] renewed in
          guard let self, let tab, !tab.closed, tab.record.bookmark == resolved.bookmark else {
            return
          }

          tab.record.bookmark = renewed
          refresh(tab)
        }

        tab.primary.load(
          source.map { .opened($0, resolved.file, sheet: sheet) }
            ?? .file(resolved.file, sheet: sheet), restoring: query, asking: ask)

      // The file was handed over open, so a path that has lost it since still has it to show.
      case .failure(let error):
        guard let source, source.isChecked else {
          if case .unchecked = error { tab.lookupUnanswered = true }

          tab.primary.fail(TableLoadError(error), restoring: query)
          return
        }

        tab.primary.load(
          .opened(source, URL(fileURLWithPath: path, isDirectory: false), sheet: sheet),
          restoring: query, asking: ask)
      }
    }
  }

  /// Asks for the selected tab's file again, after its drive did not answer.
  func tryAgain() {
    tryAgain(selected)
  }

  var canTryAgain: Bool { !closed && selected.canTryAgain }

  private func tryAgain(_ tab: DataTab) {
    guard !closed, tab.canTryAgain else { return }

    // A table that kept its rows reads the file again in place.
    if tab.primary.uncheckedReason != nil {
      tab.primary.tryAgain()
      tab.saysReadingAgain(from: tab.record.path.flatMap { sources.reads.driveName(of: $0) })
      return
    }

    // What the user has now, read before the open clears it. It is the saved view while the load
    // that failed had yet to restore it, and a sheet the user had just picked has none.
    let now = tab.savedRecord

    guard let path = now.path else { return }

    open(
      tab, path: path, bookmark: now.bookmark, restoring: now.query, sheet: now.sheet,
      origin: .user, source: tab.source?.retried(atOnce: true), ask: SourceAsk(again: true))
  }

  // MARK: Applet

  public func start(origin: StartOrigin) {
    started = true
    startedOrigin = origin

    startLoad(of: selected, origin: origin)
  }

  /// Reads a restored tab's file, once. A file a program sent into the tab before the start is the
  /// latest content, and it wins. The restore waits for that load to end, and runs only if the send
  /// leaves the tab on its old file.
  func startLoad(of tab: DataTab, origin: StartOrigin) {
    guard tab.restoreWaitsForStart, let path = tab.record.path else { return }

    let origin = tab.userStartOrigin ?? origin

    guard tab.aside == nil else {
      tab.deferredStart = origin
      return
    }

    tab.restoreWaitsForStart = false
    open(
      tab, path: path, bookmark: tab.record.bookmark, restoring: tab.record.query,
      sheet: tab.record.sheet, origin: origin.loadOrigin)
  }

  public func close() {
    closed = true
    sourceSwap.cancel()
    sourceAdds.cancel()

    container.tabBar.onSelect = nil
    container.tabBar.onClose = nil
    container.tabBar.onMenu = nil
    container.tabBar.onNew = nil

    for tab in tabs { shutDown(tab) }
  }

  /// Ends a tab's work and its hold on memory. The tab's rows go with its session.
  func shutDown(_ tab: DataTab) {
    tab.closed = true
    tab.closePopovers()
    tab.opening?.cancel()
    tab.opening = nil
    tab.bookmarkRenewal.cancel()
    supersedeAside(tab)
    tab.endReadingAgain()
    tab.primary.onChange = nil
    tab.primary.close()
    notices.forget(tab.id)
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority

    for tab in tabs { publish(tab) }

    store.markWholeList()
    finishReport(of: selected)
  }

  public func focus() {
    content.focusBody()
  }

  public func hostBadgeReachDidChange(_ width: CGFloat) {
    container.tabBar.trailingReserve = width
  }

  public func apply(_ palette: ThemePalette) {
    self.palette = palette
    container.apply(palette)

    for tab in tabs {
      tab.view?.apply(palette)
      tab.nested?.apply(palette)
      tab.valuePopover?.apply(palette)
    }
  }

  /// The description a pane saves, with what undo brings back beside it.
  public func describe() -> AppletDescription {
    let saved = savedDescription()

    undoPartBuilds += 1

    return AppletDescription(
      type: saved.type, version: saved.version, payload: saved.payload,
      undoState: closedTabs.isEmpty
        ? nil : AppletUndoState(DataViewerPane.UndoState(closedTabs: closedTabs.items)))
  }

  /// The layout file's description, built from each tab's kept record. One pass copies a tree for
  /// each tab and nothing is encoded. A pane with one tab writes the record itself, so an older
  /// build reads it. A pane with several writes the tab list and the selection and nothing else.
  public func savedDescription() -> AppletDescription {
    payloadBuilds += 1

    guard tabs.count > 1 else {
      return AppletDescription(
        type: DataViewerDescription.typeID, version: DataViewerDescription.singleTabVersion,
        payload: tabs[0].kept)
    }

    return AppletDescription(
      type: DataViewerDescription.typeID, version: DataViewerDescription.currentVersion,
      payload: ViewerTabsPayload.encode(trees: tabs.map(\.kept), selected: selectedPosition))
  }

  public var savedStateRevision: UInt64? { revision }

  /// Moves the revision. Every write to the tab list, the selection, or a tab's record moves it,
  /// before the report that follows it. An extra move costs one save.
  func savedStateChanged() {
    revision &+= 1
  }

  // MARK: Display

  /// A change in the tab's own session. It matters to the screen only while that session is on it.
  func primaryDidChange(_ tab: DataTab) {
    guard tab.aside?.isShown != true else { return }

    refresh(tab)
  }

  /// Draws the words once more for an open whose drive a link may still hide from them.
  private func redrawOpeningWords(of tab: DataTab) {
    var opens: [String] = []

    if tab.session.phase == .idle || tab.session.phase == .loading, let path = tab.displayed.path {
      opens.append(path)
    }

    if let aside = tab.aside, !aside.isShown { opens.append(aside.file.path) }

    guard !opens.isEmpty else { return tab.openingRedraw.end() }

    tab.openingRedraw.after(opens, in: sources.reads) { [weak self, weak tab] in
      if let tab { self?.refresh(tab) }
    }
  }

  /// Brings the tab's view, its notices, its published entry, and the host up to date. Only the
  /// selected tab's view changes, so a hidden tab's load costs its notices and its entry.
  func refresh(_ tab: DataTab) {
    guard !closed, !tab.closed, tabByID[tab.id] === tab else { return }

    let session = tab.session

    redrawOpeningWords(of: tab)

    if session.phase == .loaded || session.phase == .stoppedAtBudget
      || session.phase == .stoppedLowMemory
    {
      if tab.shownRecord != nil {
        tab.shownRecord?.sheet = session.selectedSheet
      } else {
        tab.record.sheet = session.selectedSheet
      }
    }

    if tab.syncSaved() { savedStateChanged() }

    if tab.id == store.selected, let view = tab.view {
      let query =
        tab.describesFromRecord && tab.shownRecord == nil ? tab.record.query : session.query

      view.fileName = tab.fileName
      view.show(
        body(of: tab), filter: query.filter, sort: query.sort, find: findDisplay(of: tab),
        sheets: SheetDisplay(names: session.sheets, selected: session.selectedSheet))
      if tab.canTryAgain { view.offerTryAgain() }
      view.showNotice(uncheckedNotice(of: session), offersTryAgain: tab.canTryAgain)
      revealCurrentMatch(of: tab, in: view)
    }

    postNotices(of: tab)
    publish(tab)
    finishReport(of: tab)
  }

  /// Recomputes a tab's entry from its own inputs: its file name and what marks it.
  func publish(_ tab: DataTab) {
    tab.entry.update(
      title: tab.fileName ?? Self.untitled,
      markers: authority.markers(forTab: tab.id, ownedBy: tabOwners.owner(of: tab.id)))
  }

  /// Reports to the host what the writes of one event changed. The revision moves before the
  /// report, so a save is never lost. The tab report is the store's own journal, drained
  /// right before the call, so it names each tab by ID and a no-op names nothing.
  func finishReport(of tab: DataTab) {
    guard !closed else { return }

    var changed = revision != lastReportedRevision

    lastReportedRevision = revision

    let shown = selected
    let newTitle = shown.fileName ?? Self.untitled
    let newSegments = segmentsForState(of: shown)

    if newTitle != title || newSegments != segments {
      title = newTitle
      segments = newSegments
      changed = true
    }

    if store.hasPendingChange {
      container.show(tabs: publishedTabs)
      changed = true
    }

    guard changed else { return }

    host?.appletDidChange(self)

    let reported = store.takeChange()

    if !reported.isNone { host?.appletTabsDidChange(self, change: reported) }
  }

  /// What a table says whose rows stayed because its file could not be checked, or nil.
  private func uncheckedNotice(of session: TableSession) -> String? {
    guard case .unchecked(let reason)? = session.stopReason else { return nil }

    return Self.uncheckedText(
      reason, shown: session.snapshot.rowCount,
      of: session.sheets.isEmpty ? "the file" : "the sheet")
  }

  private func body(of tab: DataTab) -> DataViewerBody {
    let session = tab.session
    let title = tab.fileName ?? Self.untitled

    if let failure = failure(of: tab) {
      return .message(failure)
    }

    if !session.snapshot.columns.isEmpty, !session.stoppedBeforeAnyRow {
      return .table
    }

    let drive = tab.displayed.path.flatMap { sources.reads.driveName(of: $0) }
    let on = drive.map { " on \($0)" } ?? ""
    let opening = "Opening \(tab.fileName ?? "the file")\(on)\u{2026}"

    switch session.phase {
    case .idle:
      return tab.displayed.path == nil
        ? .message("Open a CSV, JSON, or .xlsx file, or drop one here.")
        : .loading(opening, fraction: nil)

    case .loading:
      return .loading(opening, fraction: session.progress.fraction)

    case .loaded:
      if let sheet = session.selectedSheet, session.sheets.count > 1 {
        return .message("The sheet \u{201C}\(sheet)\u{201D} has no rows.")
      }

      let count = session.snapshot.rowCount

      if count > 0 {
        return .message(
          "\u{201C}\(title)\u{201D} has \(count.formatted()) \(count == 1 ? "row" : "rows") and no columns."
        )
      }

      return .message("\u{201C}\(title)\u{201D} has no rows.")

    case .stoppedAtBudget, .stoppedLowMemory:
      let count = session.snapshot.rowCount

      // Rows with no columns have no table to put the line above.
      if let text = uncheckedNotice(of: session) { return .message(text) }

      if count > 0 {
        return .message(
          "Loading stopped because memory is in short supply. The first \(count.formatted()) \(count == 1 ? "row" : "rows") of \u{201C}\(title)\u{201D} \(count == 1 ? "has" : "have") no columns."
        )
      }

      return .message(
        session.isWaitingForMemory ? Self.waitingForMemoryText : Self.stoppedBeforeAnyRowText)

    case .failed:
      return .message("")
    }
  }

  nonisolated static let waitingForMemoryText =
    "The system is short of memory, so no rows are shown yet. The file loads by itself once memory recovers."

  nonisolated static let stoppedBeforeAnyRowText =
    "Loading stopped because memory is in short supply, so no rows are shown."

  nonisolated static func uncheckedText(_ reason: String, shown: Int, of whole: String) -> String {
    "Loading stopped because the file could not be checked. \(reason) Showing the first \(DataViewerNotices.rowCount(shown)) of \(whole). \(DataViewerNotices.coverage(shown))"
  }

  /// The level of a load that fails. A viewer holds no edits, so a failed load loses no user
  /// work. It leaves the requested content unshown, which is a warning.
  static let failureLevel = StatusLevel.warning

  private func failure(of tab: DataTab) -> String? {
    if case .failed(let error) = tab.session.phase {
      return error.errorDescription ?? "The file could not be opened."
    }

    return nil
  }

  /// Delivers each notice about a tab's load once. While a table fills the pane, the status bar
  /// carries them, and its history keeps them. When the load leaves the pane empty, the pane
  /// explains itself, and the notice goes to the history only. A hidden tab's notice names its
  /// file.
  private func postNotices(of tab: DataTab) {
    let fresh = notices.unposted(
      notices(of: tab), for: tab.id, file: tab.fileName, isSelected: tab.id == store.selected)

    for notice in fresh {
      alerts.deliver(notice, origin: origin(of: notice, in: tab), from: self, to: host)
    }
  }

  /// The origin of a notice. A skipped sort follows the sort now in effect. Every other notice
  /// follows the load.
  private func origin(of notice: AppletNotice, in tab: DataTab) -> LoadOrigin {
    notice.key == DataViewerNotices.sortSkippedKey ? tab.sortOrigin : tab.loadOrigin
  }

  /// Rows not loaded or not sorted are warnings. A file found at a new path is info.
  private func notices(of tab: DataTab) -> [AppletNotice] {
    let session = tab.session
    var lines: [String] = []
    let loaded = DataViewerNotices.rowCount(session.snapshot.rowCount)
    let cover = DataViewerNotices.coverage(session.snapshot.rowCount)
    let whole = session.sheets.isEmpty ? "the file" : "the sheet"

    if session.snapshot.rowCount > 0 {
      switch session.phase {
      case .stoppedAtBudget:
        lines.append("Showing the first \(loaded) of \(whole). \(cover)")

      case .stoppedLowMemory:
        switch session.stopReason {
        case .unchecked(let reason)?:
          lines.append(
            Self.uncheckedText(reason, shown: session.snapshot.rowCount, of: whole))

        case .ceiling?:
          lines.append(
            "Loading stopped because the open files together reached the memory limit. Showing the first \(loaded) of \(whole). \(cover) Open the file again to load it."
          )

        case .pressure? where session.isWaitingForMemory:
          lines.append(
            "Loading stopped because the system is short of memory. Showing the first \(loaded) of \(whole). \(cover) It loads on by itself once memory recovers."
          )

        default:
          lines.append(
            "Loading stopped because memory is low. Showing the first \(loaded) of \(whole). \(cover)"
          )
        }

      default:
        break
      }
    }

    var found = lines.map { AppletNotice(.warning, $0) }

    found += DataViewerNotices.notices(
      sortSkipped: session.sortSkipReason, truncatedRows: session.progress.truncatedRows,
      settled: session.phase != .idle && session.phase != .loading)

    if let failure = failure(of: tab) {
      found.append(AppletNotice(Self.failureLevel, failure, delivery: .historyOnly))
    }

    if session.stoppedBeforeAnyRow {
      found.append(
        AppletNotice(
          Self.failureLevel,
          session.isWaitingForMemory ? Self.waitingForMemoryText : Self.stoppedBeforeAnyRowText,
          delivery: .historyOnly))
    }

    if let resolvedNotice = tab.resolvedNotice {
      found.append(AppletNotice(.info, resolvedNotice))
    }

    if let replacement = session.replacement, let name = tab.fileName {
      let shown =
        replacement == .showingNew
        ? "This table shows the new file." : "This table shows the file as it was opened."

      found.append(
        AppletNotice(.info, "\u{201C}\(name)\u{201D} was replaced by another file. \(shown)"))
    }

    return found
  }

  private func segmentsForState(of tab: DataTab) -> [AppletSegment] {
    let base = tableSegments(of: tab)

    guard let aside = tab.aside, !aside.isShown else { return base }

    return base + [.opening(aside.file, drive: sources.reads.driveName(of: aside.file.path))]
  }

  private func tableSegments(of tab: DataTab) -> [AppletSegment] {
    let session = tab.session
    let loaded = session.snapshot.rowCount
    let visible = session.visibleCount
    let filtered = !session.query.isEmpty && visible != loaded

    switch session.phase {
    case .idle, .failed:
      return []

    case .loading:
      let percent = session.progress.fraction.map { " \(Int($0 * 100))%" } ?? ""
      return [
        AppletSegment(
          symbolName: "tablecells",
          text: "Loading\(percent), \(DataViewerNotices.rowCount(loaded))")
      ]

    case .loaded:
      return [
        AppletSegment(
          symbolName: "tablecells",
          text: filtered
            ? "\(visible.formatted()) of \(DataViewerNotices.rowCount(loaded))"
            : DataViewerNotices.rowCount(loaded))
      ] + cutSegments(of: tab)

    case .stoppedAtBudget, .stoppedLowMemory:
      if session.stoppedBeforeAnyRow {
        return [
          AppletSegment(
            symbolName: "tablecells", text: "Stopped for memory, no rows loaded", style: .warning)
        ]
      }

      return [
        AppletSegment(
          symbolName: "tablecells",
          text: filtered
            ? "\(visible.formatted()) of the first \(DataViewerNotices.rowCount(loaded))"
            : "The first \(DataViewerNotices.rowCount(loaded))",
          style: .warning)
      ] + cutSegments(of: tab)
    }
  }

  /// Segments that stay while the pane shows rows the notices said were changed: cells cut to
  /// size, or rows left in file order because sorting would not fit.
  private func cutSegments(of tab: DataTab) -> [AppletSegment] {
    let session = tab.session
    var segments: [AppletSegment] = []
    let cut = session.progress.truncatedRows

    if cut > 0 {
      segments.append(
        AppletSegment(
          symbolName: "scissors", text: cut == 1 ? "1 row cut" : "\(cut.formatted()) rows cut",
          style: .warning))
    }

    if session.sortSkipped {
      segments.append(
        AppletSegment(symbolName: "arrow.up.arrow.down", text: "Unsorted", style: .warning))
    }

    return segments
  }
}

extension DataViewerApplet {
  public var programTabOpenRefusal: String {
    "A program cannot add a tab to the data viewer. The data viewer has no open command. "
      + "Use send to fill a tab it already holds."
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    tabOwners.set(caller, for: publishedTabs.first.id)
    publish(tabs[0])
    finishReport(of: tabs[0])
  }

  public func handOverTabs(to caller: AppletCaller) {
    tabOwners.handOver(publishedTabs.all.map(\.id), to: caller)

    for tab in tabs { publish(tab) }

    finishReport(of: selected)
  }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners.owner(of: tab)
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    for id in tabOwners.grantEnded(caller) {
      if let tab = tabByID[id] { publish(tab) }
    }

    finishReport(of: selected)
  }
}

extension DataViewerApplet: UserFileSourcing {
  /// The file of the tab a caller asks about. A hidden tab answers its own file, so a caller's
  /// read scope is checked against the file it would learn about.
  public func userFileSource(of tab: AppletTabID) -> String? { tabByID[tab]?.displayed.path }

  public var userFileSource: String? { selected.displayed.path }

  public func userFileRealPaths(of tab: AppletTabID) -> [String] {
    guard let tab = tabByID[tab] else { return [] }

    return tab.session.realPaths(readAs: tab.displayed.path)
  }

  public var captureTabBar: AppletTabBar? { publishedTabs.showsBar ? container.tabBar : nil }
}
