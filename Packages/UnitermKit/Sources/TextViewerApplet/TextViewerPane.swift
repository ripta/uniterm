import AppKit
import AppletKit
import BrowserApplet
import DirectoryResolution
import DocumentWire
import FileWatching
import Foundation
import HelperHost
import SourceAccess
import StatusKit
@_exported import TextViewerModel
import Theme
import UniformTypeIdentifiers

/// Shows PDF, RTF, Word, and Markdown documents, read-only, one in each tab.
///
/// Each tab owns its document, its view, its find, its sidebar, its watch, and its loads. The pane
/// keeps the list, the selection, the owners, and every report to the host. A tab changes its own
/// state and asks the pane to report it.
///
/// The user's open, the pane's Open button, New Tab, and a drop each add a tab and select it. A
/// program's `open` adds a tab the same way and owns it. A program's `send` and `show-markdown`
/// fill the tab they name and never select it. A file or Markdown a program sends loads beside the
/// document the tab shows, so a failure keeps the tab's content.
///
/// A hidden tab keeps its document. A restored tab reads its file when it is first selected, so a
/// pane restored with several tabs reads one. A hidden tab's page that is still rendering is parked
/// in the window, since a web view outside a window is throttled and its render may never finish.
///
/// The description holds each tab's file path, bookmark, and view anchor, never the file's
/// contents. `describe()` reads memory only.
@MainActor
public final class TextViewerApplet: Applet, SourceReplacing, TabAdding, ViewerTabOwning,
  TabOpenRefusing, TabNavigating
{
  public let typeID = TextViewerDescription.typeID
  public weak var host: (any AppletHost)?
  public let isRunningSomething = false

  public private(set) var title = TextTab.untitled
  public private(set) var segments: [AppletSegment] = []
  public internal(set) var publishedTabs: AppletTabList

  /// Who owns each tab, in a pane a program reaches as a member of its group.
  var tabOwners = ViewerTabOwners()

  /// The grants that can act on the pane now. A tab carries the authority marker while the grant
  /// that owns it can.
  var authority = PaneAuthority.none
  public let openPicker: OpenPicker

  public let directoryResolver: DirectoryResolver

  /// Finds a tab's file again, through the lookup helpers in the app.
  let sources: SourceResolver

  /// Required by the source-replacing contract. The pane never starts a swap, since every open
  /// adds a tab.
  public let sourceSwap = SourceSwap()

  /// The ordered adds of the user's opens.
  public let sourceAdds = SourceAdds()

  public var shownSourceName: String? { selected.shownFileName }

  /// The tabs, in order, and the store that publishes them. Both change together in `splice`.
  let list: ViewerTabs<TextTab>
  var store: AppletTabStore { list.store }
  var tabs: [TextTab] { list.tabs }
  var tabByID: [AppletTabID: TextTab] { list.byID }

  /// The pane's view: the tab bar and the selected tab's view.
  let container = ViewerTabContainerView()

  /// Holds a hidden tab's Markdown page while it renders. See `TextTab.parkWhileRendering`.
  let parkingLayer = ParkingLayer()
  let loadGate = ViewerLoadGate()

  /// The notices already posted to the status bar for each tab's file.
  var notices = TabNotices()

  /// Reaches the status bar for every alert.
  var alerts = AppletAlerts()

  private(set) var closed = false
  private(set) var started = false

  /// The origin the pane started with. A restored tab that loads at its first selection loads with
  /// it, as the first load of restored state.
  var startedOrigin = StartOrigin.user

  /// The remote commands' results, and the waits on them. Each tab holds its own load slots.
  let remote: TextViewerRemote

  /// How a Markdown capture reaches WebKit. A test replaces it.
  var webCapture = WebPageCapture.live

  /// Remote callers receive no events, so the viewer emits none. The outlet exists for the command
  /// hook, and closes with the pane.
  public let events = AppletEventOutlet()

  var palette = ThemePalette.latte
  let settings: DocumentHelperSettings

  /// Draws the PDF pages the pane's Markdown names. Every tab shares it, so its limit on helpers
  /// holds across all of them.
  let pageDrawer: PageDrawer

  /// How the watch merges events. Tests shorten the windows.
  var watchPolicy = WatchPolicy.document {
    didSet { for tab in tabs { tab.watchPolicy = watchPolicy } }
  }

  /// The longest a Markdown page may take to report that it rendered. Tests shorten it.
  var asideRenderBound = Duration.seconds(60) {
    didSet { for tab in tabs { tab.asideRenderBound = asideRenderBound } }
  }

  /// The tabs the user closed, newest first.
  var closedTabs = ClosedViewerTabs<ClosedText>()

  /// Counts the saved changes. See `savedStateRevision`.
  private(set) var revision: UInt64 = 0

  /// How many saved descriptions were built. A test reads it to show a change check builds none.
  private(set) var payloadBuilds = 0

  /// How many undo parts were built. A test reads it to show a save builds none.
  private(set) var undoPartBuilds = 0

  /// What the host was last told, so a report with nothing new tells it nothing.
  private var lastReportedRevision: UInt64 = 0

  /// The width the host's pane badge needs at the trailing edge of the pane's top row.
  private var badgeReserve: CGFloat = 0

  /// An empty pane that starts in `startDirectory`. The directory is explicit, and the applet never
  /// reads it from another pane.
  public convenience init(
    startDirectory: String?, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      startDirectory: startDirectory, settings: .bundled, directories: directories,
      sources: sources, picker: picker)
  }

  /// Restores a pane from its description. The file is found and read when the pane starts, so
  /// restoring touches nothing on disk. A description this build cannot read is refused.
  public convenience init(
    restoring description: AppletDescription, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws {
    try self.init(
      restoring: description, settings: .bundled, directories: directories, sources: sources,
      picker: picker)
  }

  convenience init(
    startDirectory: String?, settings: DocumentHelperSettings,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      settings: settings, directories: directories, sources: sources, picker: picker, selected: 0,
      closed: []
    ) { remote, drawer in
      [
        TextTab(
          startDirectory: startDirectory, settings: settings, pageDrawer: drawer, remote: remote)
      ]
    }
  }

  convenience init(
    restoring description: AppletDescription, settings: DocumentHelperSettings,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws {
    self.init(
      restored: try TextViewerPane(description), settings: settings, directories: directories,
      sources: sources,
      picker: picker)
  }

  /// The restore a launch uses. The value came from the step, which ran off the main thread. Only
  /// the selected tab reads its file when the pane starts.
  convenience init(
    restored pane: TextViewerPane, settings: DocumentHelperSettings,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      settings: settings, directories: directories, sources: sources, picker: picker,
      selected: pane.selected,
      closed: pane.closed
    ) { remote, drawer in
      pane.tabs.map {
        TextTab(restored: $0, settings: settings, pageDrawer: drawer, remote: remote)
      }
    }
  }

  private init(
    settings: DocumentHelperSettings, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker, selected: Int, closed: [TextViewerPane.ClosedTab],
    makeTabs: (TextViewerRemote, PageDrawer) -> [TextTab]
  ) {
    let remote = TextViewerRemote()
    let drawer = PageDrawer(settings: settings)
    let tabs = makeTabs(remote, drawer)

    openPicker = picker
    directoryResolver = directories
    self.sources = sources
    self.settings = settings
    self.remote = remote
    pageDrawer = drawer
    list = ViewerTabs(tabs: tabs, selected: selected)
    closedTabs = ClosedViewerTabs(closed)
    publishedTabs = AppletTabList(following: list.store)

    for tab in tabs { tab.pane = self }

    remote.filesHeld = { [weak self] id in
      guard let self else { return [] }

      return [userFileSource(of: id)].compactMap { $0 } + userFileRealPaths(of: id)
    }

    wireTabBar()
    wireKeyboard()
    container.addSubview(parkingLayer, positioned: .below, relativeTo: nil)
    parkingLayer.pin(to: container)

    let first = tabs[selected]

    container.show(first.content)

    for tab in tabs { publish(tab) }

    _ = store.takeChange()

    container.show(tabs: publishedTabs)
    updateBadgeReserve()

    first.refresh()
  }

  /// The restore pair the app registers.
  public static func restoration(
    directories: DirectoryResolver, sources: SourceResolver, picker: @escaping OpenPicker
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: TextViewerDescription.typeID,
      step: { try TextViewerPane($0) },
      build: {
        TextViewerApplet(
          restored: $0, settings: .bundled, directories: directories, sources: sources,
          picker: picker)
      })
  }

  /// The factory behind the router and the launcher: a pane that starts in `startDirectory` and
  /// opens `file` as its first tab, with no empty tab beside it.
  public static func opening(
    _ source: SourceFile, startDirectory: String, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws -> TextViewerApplet {
    let applet = TextViewerApplet(
      startDirectory: startDirectory, directories: directories, sources: sources, picker: picker)
    applet.replaceSource(reading: source, startDirectory: startDirectory)

    return applet
  }

  /// As above, for a file read by its path.
  public static func opening(
    _ file: URL, startDirectory: String, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws -> TextViewerApplet {
    try opening(
      SourceFile(file), startDirectory: startDirectory, directories: directories, sources: sources,
      picker: picker)
  }

  public var view: NSView { container }

  /// The selected tab's file's folder, else the directory the tab started in, as held. Nothing
  /// checks that either exists.
  public var currentDirectory: String? { selected.currentDirectory }

  public var openPanelContentTypes: [UTType]? { TextFormatRule.openPanelTypes }

  // MARK: The selected tab

  /// The tab on screen.
  var selected: TextTab { list.selected }

  var selectedPosition: Int { list.selectedPosition }

  var content: TextViewerView { selected.content }
  var finder: FindCoordinator { selected.finder }
  var record: TextViewerDescription { selected.record }
  var contents: Contents { selected.contents }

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

  private func wireKeyboard() {
    container.onKeyboardArrived = { [weak self] in self?.selected.keyboardArrived() }
    container.onKeyboardLeft = { [weak self] in
      for tab in self?.tabs ?? [] { tab.keyboardLeft() }
    }
  }

  /// Posts an alert that has no load behind it.
  func deliver(_ level: StatusLevel, _ text: String) {
    alerts.deliver(level, text, from: self, to: host)
  }

  // MARK: Source

  /// Shows `file` in place of what the selected tab shows. The load before it stops. Nothing here
  /// touches the disk, so a missing or unreadable file shows its message in the tab.
  ///
  /// This suits a new pane, a restore, and a retry, where the tab has no file to keep. A file a
  /// program sends goes through `beginAsideLoad`, so a file that cannot be read leaves the document
  /// in place.
  public func replaceSource(with file: URL, startDirectory: String) throws {
    replaceSource(reading: SourceFile(file), startDirectory: startDirectory)
  }

  private func replaceSource(reading source: SourceFile, startDirectory: String) {
    let tab = selected

    tab.supersedeAside()
    tab.replace(with: source, startDirectory: startDirectory)
  }

  /// Loads `file` beside what the selected tab shows. See `SourceReplacing.beginAsideLoad`.
  public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    selected.beginAsideLoad(of: file, startDirectory: startDirectory)
  }

  /// Loads a file a program sent into the selected tab, beside what it shows.
  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad {
    try replaceSource(withSent: file, startDirectory: startDirectory, intoTab: selected.id)
  }

  /// Fills the tab the program named with a file it sent, and leaves every other tab as it was.
  /// The load runs aside in that tab, so a file that fails keeps the tab's document. A send never
  /// selects the tab it fills. The file's Markdown images resolve against no folder, as inline
  /// Markdown does.
  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String, intoTab id: AppletTabID)
    throws -> AsideLoad
  {
    guard let tab = tabByID[id] else { throw UnknownTabError() }

    // The host passes the selected tab's directory. The named tab starts in its own.
    let own = tab.currentDirectory ?? startDirectory

    return warningOnFailure(of: tab.beginSentAsideLoad(of: file, startDirectory: own), for: file)
  }

  // MARK: Applet

  public func start(origin: StartOrigin) {
    started = true
    startedOrigin = origin

    startLoad(of: selected)
  }

  /// Reads a restored tab's file, once, with the origin the pane started with. A tab the user
  /// brought back reads as the user's.
  func startLoad(of tab: TextTab) {
    tab.start(origin: tab.userStartOrigin ?? startedOrigin)
  }

  public func close() {
    closed = true
    sourceSwap.cancel()
    sourceAdds.cancel()
    remote.close()
    events.close()

    container.tabBar.onSelect = nil
    container.tabBar.onClose = nil
    container.tabBar.onMenu = nil
    container.tabBar.onNew = nil
    container.onKeyboardArrived = nil
    container.onKeyboardLeft = nil

    for tab in tabs { tab.shutDown() }
  }

  public func hostBadgeReachDidChange(_ width: CGFloat) {
    badgeReserve = width
    updateBadgeReserve()
  }

  /// The badge sits at the trailing edge of the top row. That row is the tab bar while the bar
  /// shows, and the find bar otherwise.
  func updateBadgeReserve() {
    let barShows = publishedTabs.showsBar

    container.tabBar.trailingReserve = badgeReserve

    for tab in tabs { tab.content.findBar.trailingReserve = barShows ? 0 : badgeReserve }
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority

    for tab in tabs { publish(tab) }

    store.markWholeList()
    finishReport(of: selected)
  }

  public func focus() {
    selected.focus()
  }

  public func apply(_ palette: ThemePalette) {
    self.palette = palette
    container.apply(palette)

    for tab in tabs { tab.apply(palette) }
  }

  // MARK: Saved state

  /// The description a pane saves, with what undo brings back beside it.
  public func describe() -> AppletDescription {
    let saved = savedDescription()

    undoPartBuilds += 1

    let inline = tabs.indices.compactMap { index in
      tabs[index].inlineUndo.map { TextViewerPane.InlineTab(index: index, state: $0) }
    }

    return AppletDescription(
      type: saved.type, version: saved.version, payload: saved.payload,
      undoState: closedTabs.isEmpty && inline.isEmpty
        ? nil
        : AppletUndoState(
          TextViewerPane.UndoState(closedTabs: closedTabs.items, inline: inline)))
  }

  /// The layout file's description, built from each tab's kept record. One pass copies a tree for
  /// each tab and nothing is encoded for a tab that did not change. A pane with one tab writes that
  /// tab's own record at its own version, so an older build reads it. A pane with several writes
  /// the tab list and the selection and nothing else.
  public func savedDescription() -> AppletDescription {
    payloadBuilds += 1

    for tab in tabs { _ = tab.syncSaved() }

    guard tabs.count > 1 else {
      return AppletDescription(
        type: TextViewerDescription.typeID, version: tabs[0].savedRecord.writtenVersion,
        payload: tabs[0].kept)
    }

    return AppletDescription(
      type: TextViewerDescription.typeID, version: TextViewerDescription.tabsVersion,
      payload: ViewerTabsPayload.encode(trees: tabs.map(\.kept), selected: selectedPosition))
  }

  public var savedStateRevision: UInt64? { revision }

  /// Moves the revision. Every write to the tab list, the selection, or a tab's record moves it,
  /// before the report that follows it. An extra move costs one save.
  func savedStateChanged() {
    revision &+= 1
  }

  // MARK: Display

  /// A tab brought its sidebar and its state up to date. The pane posts its notices, refreshes its
  /// entry, and reports.
  func tabDidRefresh(_ tab: TextTab) {
    guard !closed, !tab.closed, tabByID[tab.id] === tab else { return }

    if tab.syncSaved() { savedStateChanged() }

    postNotices(of: tab)
    publish(tab)
    finishReport(of: tab)
  }

  /// Recomputes a tab's entry from its own inputs: its file name and what marks it.
  func publish(_ tab: TextTab) {
    tab.entry.update(
      title: tab.title,
      markers: authority.markers(forTab: tab.id, ownedBy: tabOwners.owner(of: tab.id)))
  }

  /// Reports to the host what the writes of one event changed. The revision moves before the
  /// report, so a save is never lost. The tab report is the store's own journal, drained right
  /// before the call, so it names each tab by ID and a no-op names nothing.
  func finishReport(of tab: TextTab) {
    guard !closed else { return }

    let shown = selected

    if shown.syncSaved() { savedStateChanged() }

    var changed = revision != lastReportedRevision

    lastReportedRevision = revision

    let newTitle = shown.title
    let newSegments = shown.segmentsForState()

    if newTitle != title || newSegments != segments {
      title = newTitle
      segments = newSegments
      changed = true
    }

    if store.hasPendingChange {
      container.show(tabs: publishedTabs)
      updateBadgeReserve()
      changed = true
    }

    guard changed else { return }

    host?.appletDidChange(self)

    let reported = store.takeChange()

    if !reported.isNone { host?.appletTabsDidChange(self, change: reported) }
  }

  /// Delivers each notice about a tab's load once. A hidden tab's notice names its file, and goes
  /// out at once.
  private func postNotices(of tab: TextTab) {
    let fresh = notices.unposted(
      tab.loadNotices, for: tab.id, file: tab.shownFileName, isSelected: tab.id == store.selected)

    for notice in fresh {
      alerts.deliver(notice, origin: tab.loadOrigin, from: self, to: host)
    }
  }

  // MARK: Forwards to the selected tab

  /// True while a document is on screen for the find commands to search.
  var canFind: Bool { !closed && selected.canFind }

  func showFind() { selected.showFind() }

  func stepFind(forward: Bool) { selected.stepFind(forward: forward) }

  func useSelectionForFind() { selected.useSelectionForFind() }

  var canShowContents: Bool { selected.canShowContents }

  func toggleContents() {
    selected.toggleContents()
  }

  var canReload: Bool { !closed && selected.canReload }

  /// Reads the selected tab's file again.
  public func reload() {
    selected.reload()
  }

  var standby: MarkdownView? { selected.standby }
  var aside: TextAside? { selected.aside }

  static var emptyText: String { TextTab.emptyText }
  static var inlineNotRestoredText: String { TextTab.inlineNotRestoredText }

  func show(text: NSAttributedString, contents found: Contents, anchor: TextViewerAnchor?) {
    selected.show(text: text, contents: found, anchor: anchor)
  }

  func fileChanged(_ signature: FileSignature) { selected.fileChanged(signature) }
  func leaveScreen() { selected.leaveScreen() }
  func returnToScreen() { selected.returnToScreen() }

  var messageText: String? { selected.messageText }
  var helperStarts: Int { tabs.reduce(0) { $0 + $1.helperStarts } }
  var activeHelperProcessID: pid_t? { tabs.lazy.compactMap(\.activeHelperProcessID).first }
  var isWatching: Bool { selected.isWatching }
  var isLoading: Bool { selected.isLoading }
  var showsSlide: Bool { selected.showsSlide }
  var textLength: Int? { selected.textLength }
  var loadInFlight: Bool { selected.loadInFlight }
  var sidebarShown: Bool { selected.sidebarShown }
}

/// The layer under the pane's views where a hidden tab's Markdown page renders. It is in the
/// window, so WebKit does not throttle the page, and it draws and answers nothing.
@MainActor
final class ParkingLayer: NSView {
  override var isFlipped: Bool { true }

  /// How many pages are parked now.
  var count: Int { subviews.count }

  override init(frame: NSRect) {
    super.init(frame: frame)

    translatesAutoresizingMaskIntoConstraints = false
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func pin(to container: NSView) {
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: container.leadingAnchor),
      trailingAnchor.constraint(equalTo: container.trailingAnchor),
      topAnchor.constraint(equalTo: container.topAnchor),
      bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
  }

  /// Called once a tab has counted a page as parked, so a test reads the parked state at the
  /// moment it exists and never polls for it.
  var onParked: ((MarkdownView) -> Void)?

  func park(_ view: MarkdownView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    addSubview(view)

    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: leadingAnchor),
      view.trailingAnchor.constraint(equalTo: trailingAnchor),
      view.topAnchor.constraint(equalTo: topAnchor),
      view.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
}

/// Inline Markdown that an undo reopen carries back. The undo part is kept as it is, so the reopened
/// tab describes itself from it without an encode.
struct KeptInline: Sendable {
  let undo: JSONValue
  let text: String
  let slide: Bool
}

/// What a text viewer's restore step hands its build for one tab: the decoded record, the tree it
/// was read from, and the inline content an undo reopen carries.
struct TextRestoreValue: Sendable {
  let record: TextViewerDescription
  let tree: JSONValue
  let inline: KeptInline?
}

/// What a closed tab keeps for Reopen Closed Tab: its record, and the inline Markdown it showed.
/// Nothing from a file is kept.
struct ClosedText: Codable, Equatable, Sendable {
  var record: TextViewerDescription
  var inline: JSONValue?
}

/// A text viewer pane as its saved description holds it: the tabs in order and the selected one.
///
/// A pane with one tab is that tab's record itself, at version 1 or 2, so an older build reads it. A
/// pane with several tabs is version 3, an object that holds only `tabs` and `selected`. Each entry
/// of `tabs` has the shape of a version 1 or 2 record. One entry that fails the checks refuses the
/// whole payload, since dropping it would lose a file the user opened.
///
/// The restore step builds this off the main thread. Each entry keeps the tree it was read from, so
/// a tab that is never selected saves exactly what it was given.
struct TextViewerPane: Sendable {
  var tabs: [TextRestoreValue]
  var selected: Int
  var closed: [ClosedTab]

  typealias ClosedTab = ClosedViewerTab<ClosedText>

  /// The inline Markdown of one open tab, by position, as undo carries it.
  struct InlineTab: Codable, Equatable, Sendable {
    var index: Int
    var state: JSONValue
  }

  /// The undo-only part of a description. It lives in memory with the window's undo state, and a
  /// layout file never holds it.
  struct UndoState: Codable, Equatable, Sendable {
    var closedTabs: [ClosedTab]
    var inline: [InlineTab]
  }

  init(_ description: AppletDescription) throws {
    guard description.type == TextViewerDescription.typeID else {
      throw AppletRestoreError.wrongType(
        expected: TextViewerDescription.typeID, found: description.type)
    }

    guard description.version <= TextViewerDescription.currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: TextViewerDescription.currentVersion)
    }

    let undo = description.undoState?.value(as: UndoState.self)
    let kept = Dictionary(
      (undo?.inline ?? []).map { ($0.index, $0.state) }, uniquingKeysWith: { first, _ in first })

    closed = ClosedViewerTabs(undo?.closedTabs ?? []).items

    switch description.version {
    case TextViewerDescription.baseVersion, TextViewerDescription.inlineVersion:
      tabs = [try Self.entry(description.payload, inline: kept[0])]
      selected = 0

    case TextViewerDescription.tabsVersion:
      let envelope = try ViewerTabsPayload.decode(description.payload, viewer: "text viewer")

      tabs = try envelope.trees.indices.map {
        try Self.entry(envelope.trees[$0], inline: kept[$0])
      }
      selected = envelope.selected

    default:
      throw AppletRestoreError.corrupt("text viewer description has version \(description.version)")
    }
  }

  private static func entry(_ tree: JSONValue, inline state: JSONValue?) throws -> TextRestoreValue
  {
    let record = try TextViewerDescription.decode(entry: tree)

    return TextRestoreValue(
      record: record, tree: tree,
      inline: record.path == nil && record.inlineContent
        ? state.flatMap { TextTab.keptInline(in: $0) } : nil)
  }
}
