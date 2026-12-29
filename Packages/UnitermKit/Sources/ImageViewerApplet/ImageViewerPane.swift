import AppKit
import AppletKit
import DirectoryResolution
import Foundation
import ImageViewerModel
import SourceAccess
import StatusKit
import Theme
import UniformTypeIdentifiers

/// Shows images and the images of folders, one in each tab.
///
/// Each tab owns its image, its zoom, its folder place, its slideshow, its prefetch, and its
/// handles. The pane keeps the list, the selection, the owners, one decode helper that every tab
/// shares, and every report to the host. A tab changes its own state and asks the pane to report it.
///
/// The user's open, the pane's Open button, New Tab, and a drop each add a tab and select it. A
/// program's `open` adds a tab the same way and owns it. A program's `show` and `send` fill the tab
/// they name and never select it. A file a program sends loads beside the image the tab shows, so a
/// failure keeps the tab's image.
///
/// A hidden tab keeps its image until the memory budget takes it back for a tab on screen, the
/// least recently selected first. It loads the image again when it is selected. A restored tab reads
/// its file when it is first selected, so a pane restored with several tabs reads one.
///
/// The description holds each tab's source path, bookmark, and current image name, never pixels.
/// `describe()` reads memory only.
@MainActor
public final class ImageViewerApplet: Applet, SourceReplacing, TabAdding, ViewerTabOwning,
  TabOpenRefusing, TabNavigating
{
  public let typeID = ImageViewerDescription.typeID
  public weak var host: (any AppletHost)?
  public let isRunningSomething = false

  public private(set) var title = ImageTab.untitled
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
  let list: ViewerTabs<ImageTab>
  var store: AppletTabStore { list.store }
  var tabs: [ImageTab] { list.tabs }
  var tabByID: [AppletTabID: ImageTab] { list.byID }

  /// The pane's view: the tab bar and the selected tab's view.
  let container = ViewerTabContainerView()

  /// The one helper connection every tab decodes through.
  let connection: ImageHelperConnection
  let bitmapBudget: ImageBitmapBudget

  /// The one lease every tab of the pane reserves under. The budget sees the pane, not each tab,
  /// and the pane gives the lease back when it closes.
  let lease: ImageBitmapBudget.Lease
  let numbers: HandleNumbers
  let scanPace: ScanPace
  let slideshowSleep: SlideshowSleep

  /// The notices already posted to the status bar for each tab's file.
  var notices = TabNotices()

  /// Reaches the status bar for every alert.
  var alerts = AppletAlerts()

  /// What the helper decodes. It is a fact about the pane's helper, so the pane keeps it.
  private(set) var types = SupportedImageTypes()

  private(set) var closed = false
  private(set) var started = false

  /// The origin the pane started with. A restored tab that loads at its first selection loads with
  /// it, as the first load of restored state.
  var startedOrigin = StartOrigin.user

  /// Replaces how every tab waits on a handle. Tests hand it a scheduler they fire by hand.
  var waitScheduler: ImageWaitScheduler = ImageViewerRemote.realScheduler {
    didSet { for tab in tabs { tab.remote.scheduler = waitScheduler } }
  }

  /// The driver's events. The tabs emit through it, and it closes with the pane.
  public let events = AppletEventOutlet()

  var palette = ThemePalette.latte

  /// The tabs the user closed, newest first.
  var closedTabs = ClosedViewerTabs<ImageViewerDescription>()

  /// Counts the saved changes. See `savedStateRevision`.
  private(set) var revision: UInt64 = 0

  /// How many saved descriptions were built. A test reads it to show a change check builds none.
  private(set) var payloadBuilds = 0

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
      startDirectory: startDirectory, settings: HelperSettings(location: .bundledImageDecoder),
      helperBudget: .shared, bitmapBudget: .shared, directories: directories, sources: sources,
      picker: picker)
  }

  /// Restores a pane from its description. The source is found and opened when the pane starts, so
  /// restoring touches nothing on disk. A description this build cannot read is refused.
  public convenience init(
    restoring description: AppletDescription, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws {
    try self.init(
      restoring: description, settings: HelperSettings(location: .bundledImageDecoder),
      helperBudget: .shared, bitmapBudget: .shared, directories: directories, sources: sources,
      picker: picker)
  }

  convenience init(
    startDirectory: String?, settings: HelperSettings, helperBudget: ImageHelperBudget,
    bitmapBudget: ImageBitmapBudget, scanPace: ScanPace = ScanPace(),
    slideshowSleep: @escaping SlideshowSleep = ImageTab.realSleep,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      settings: settings, helperBudget: helperBudget, bitmapBudget: bitmapBudget,
      scanPace: scanPace, slideshowSleep: slideshowSleep, directories: directories,
      sources: sources,
      picker: picker, selected: 0, closed: []
    ) { connection, numbers, lease in
      [
        ImageTab(
          startDirectory: startDirectory, connection: connection, bitmapBudget: bitmapBudget,
          lease: lease, numbers: numbers, scanPace: scanPace, slideshowSleep: slideshowSleep)
      ]
    }
  }

  convenience init(
    restoring description: AppletDescription, settings: HelperSettings,
    helperBudget: ImageHelperBudget, bitmapBudget: ImageBitmapBudget,
    scanPace: ScanPace = ScanPace(),
    slideshowSleep: @escaping SlideshowSleep = ImageTab.realSleep,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws {
    self.init(
      restored: try ImageViewerPane(description), settings: settings, helperBudget: helperBudget,
      bitmapBudget: bitmapBudget, scanPace: scanPace, slideshowSleep: slideshowSleep,
      directories: directories, sources: sources, picker: picker)
  }

  /// The restore a launch uses. The value came from the step, which ran off the main thread. Only
  /// the selected tab reads its file when the pane starts.
  convenience init(
    restored pane: ImageViewerPane,
    settings: HelperSettings = .init(location: .bundledImageDecoder),
    helperBudget: ImageHelperBudget = .shared, bitmapBudget: ImageBitmapBudget = .shared,
    scanPace: ScanPace = ScanPace(),
    slideshowSleep: @escaping SlideshowSleep = ImageTab.realSleep,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      settings: settings, helperBudget: helperBudget, bitmapBudget: bitmapBudget,
      scanPace: scanPace, slideshowSleep: slideshowSleep, directories: directories,
      sources: sources,
      picker: picker, selected: pane.selected, closed: pane.closed
    ) { connection, numbers, lease in
      pane.tabs.map {
        ImageTab(
          restored: $0, connection: connection, bitmapBudget: bitmapBudget, lease: lease,
          numbers: numbers, scanPace: scanPace, slideshowSleep: slideshowSleep)
      }
    }
  }

  private init(
    settings: HelperSettings, helperBudget: ImageHelperBudget, bitmapBudget: ImageBitmapBudget,
    scanPace: ScanPace, slideshowSleep: @escaping SlideshowSleep, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker, selected: Int, closed: [ImageViewerPane.ClosedTab],
    makeTabs: (ImageHelperConnection, HandleNumbers, ImageBitmapBudget.Lease) -> [ImageTab]
  ) {
    let connection = ImageHelperConnection(settings: settings, budget: helperBudget)
    let numbers = HandleNumbers()
    let lease = bitmapBudget.makeLease()
    let tabs = makeTabs(connection, numbers, lease)

    openPicker = picker
    directoryResolver = directories
    self.sources = sources
    self.connection = connection
    self.bitmapBudget = bitmapBudget
    self.lease = lease
    self.numbers = numbers
    self.scanPace = scanPace
    self.slideshowSleep = slideshowSleep
    list = ViewerTabs(tabs: tabs, selected: selected)
    closedTabs = ClosedViewerTabs(closed)
    publishedTabs = AppletTabList(following: list.store)

    for tab in tabs { adopt(tab) }

    container.onLayout = { [weak self] in self?.sizeHiddenTabs() }

    wireTabBar()

    events.onAttached = { [weak self] in
      guard let tab = self?.selected else { return }

      tab.lastEmitted = nil
      tab.observeRemote()
    }

    let first = tabs[selected]

    first.client.select()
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
      typeID: ImageViewerDescription.typeID,
      step: { try ImageViewerPane($0) },
      build: {
        ImageViewerApplet(restored: $0, directories: directories, sources: sources, picker: picker)
      })
  }

  /// The factory behind the router and the launcher: a pane that starts in `startDirectory` and
  /// opens `file` as its first tab, with no empty tab beside it.
  public static func opening(
    _ source: SourceFile, startDirectory: String, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws -> ImageViewerApplet {
    let applet = ImageViewerApplet(
      startDirectory: startDirectory, directories: directories, sources: sources, picker: picker)
    applet.selected.replace(with: source, startDirectory: startDirectory)

    return applet
  }

  /// As above, for a file read by its path.
  public static func opening(
    _ file: URL, startDirectory: String, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws -> ImageViewerApplet {
    try opening(
      SourceFile(file), startDirectory: startDirectory, directories: directories, sources: sources,
      picker: picker)
  }

  public var view: NSView { container }

  /// The selected tab's file's folder, else the directory the tab started in, as held. Nothing
  /// checks that either exists.
  public var currentDirectory: String? { selected.currentDirectory }

  public var openPanelContentTypes: [UTType]? { types.openPanelTypes }

  // MARK: The selected tab

  /// The tab on screen.
  var selected: ImageTab { list.selected }

  var selectedPosition: Int { list.selectedPosition }

  var content: ImageViewerView { selected.content }
  var record: ImageViewerDescription { selected.record }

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

  /// Takes what the helper says it decodes. Every tab hears it, and the answer does not change.
  func updateTypes(_ identifiers: [String]) {
    types.update(helperTypes: identifiers)
  }

  // MARK: Source

  /// Shows `file` in place of what the selected tab shows. The load before it stops. Nothing here
  /// touches the disk, so a missing or unreadable file shows its message in the tab.
  ///
  /// This suits a new pane, a restore, and a retry, where the tab has no file to keep. A file a
  /// program sends goes through `beginAsideLoad`, so a file that cannot be read leaves the image
  /// in place.
  public func replaceSource(with file: URL, startDirectory: String) throws {
    selected.replace(with: SourceFile(file), startDirectory: startDirectory)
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
  /// The load runs aside in that tab, so a file that fails keeps the tab's image. A send never
  /// selects the tab it fills.
  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String, intoTab id: AppletTabID)
    throws -> AsideLoad
  {
    guard let tab = tabByID[id] else { throw UnknownTabError() }

    // The host passes the selected tab's directory. The named tab starts in its own.
    let own = tab.currentDirectory ?? startDirectory

    return warningOnFailure(of: tab.beginAsideLoad(of: file, startDirectory: own), for: file)
  }

  // MARK: Applet

  public func start(origin: StartOrigin) {
    started = true
    startedOrigin = origin

    startLoad(of: selected)
  }

  /// Reads a restored tab's source, once, with the origin the pane started with. A tab the user
  /// brought back reads as the user's.
  func startLoad(of tab: ImageTab) {
    tab.start(origin: tab.userStartOrigin ?? startedOrigin)
  }

  /// The window ends a driver's attachment between this and `close`, which ends its read grant. A
  /// pane the user closes is no grant end, so each tab lets its driven load go first and says
  /// nothing of a listing that `close` stops anyway.
  public func paneWillClose() {
    for tab in tabs { tab.releaseDrivenLoad() }
  }

  public func close() {
    closed = true
    sourceSwap.cancel()
    sourceAdds.cancel()
    events.close()

    container.tabBar.onSelect = nil
    container.tabBar.onClose = nil
    container.tabBar.onMenu = nil
    container.tabBar.onNew = nil

    for tab in tabs { tab.shutDown() }

    bitmapBudget.release(lease)
    connection.shutdownProcess()
  }

  public func hostBadgeReachDidChange(_ width: CGFloat) {
    badgeReserve = width
    updateBadgeReserve()
  }

  /// The badge sits at the trailing edge of the top row, which is the tab bar while the bar shows.
  func updateBadgeReserve() {
    container.tabBar.trailingReserve = badgeReserve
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

    return AppletDescription(
      type: saved.type, version: saved.version, payload: saved.payload,
      undoState: closedTabs.isEmpty
        ? nil : AppletUndoState(ImageViewerPane.UndoState(closedTabs: closedTabs.items)))
  }

  /// The layout file's description, built from each tab's kept record. A pane with one tab writes
  /// that tab's own record at version 1, so an older build reads it. A pane with several writes the
  /// tab list and the selection and nothing else.
  public func savedDescription() -> AppletDescription {
    payloadBuilds += 1

    for tab in tabs { _ = tab.syncSaved() }

    guard tabs.count > 1 else {
      return AppletDescription(
        type: ImageViewerDescription.typeID, version: ImageViewerDescription.baseVersion,
        payload: tabs[0].kept)
    }

    return AppletDescription(
      type: ImageViewerDescription.typeID, version: ImageViewerDescription.tabsVersion,
      payload: ViewerTabsPayload.encode(trees: tabs.map(\.kept), selected: selectedPosition))
  }

  public var savedStateRevision: UInt64? { revision }

  /// Moves the revision. Every write to the tab list, the selection, or a tab's record moves it,
  /// before the report that follows it. An extra move costs one save.
  func savedStateChanged() {
    revision &+= 1
  }

  // MARK: Display

  /// A tab brought its state up to date. The pane refreshes its entry and reports.
  func tabDidRefresh(_ tab: ImageTab) {
    guard !closed, !tab.closed, tabByID[tab.id] === tab else { return }

    if tab.syncSaved() { savedStateChanged() }

    publish(tab)
    finishReport(of: tab)
  }

  /// Recomputes a tab's entry from its own inputs: its image name and what marks it.
  func publish(_ tab: ImageTab) {
    tab.entry.update(
      title: tab.title,
      markers: authority.markers(forTab: tab.id, ownedBy: tabOwners.owner(of: tab.id)))
  }

  /// Reports to the host what the writes of one event changed. The revision moves before the
  /// report, so a save is never lost. The tab report is the store's own journal, drained right
  /// before the call, so it names each tab by ID and a no-op names nothing.
  func finishReport(of tab: ImageTab) {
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

  /// Delivers a notice a tab says about its load. A hidden tab's notice names its file, so the
  /// status line says which image it is about.
  func post(_ notice: AppletNotice, from tab: ImageTab) {
    guard !closed else { return }

    let named: AppletNotice

    if tab.isSelectedTab || tabs.count == 1 {
      named = notice
    } else {
      named = tab.shownFileName.map { notice.naming(file: $0) } ?? notice
    }

    alerts.deliver(named, origin: tab.loadOrigin, from: self, to: host)
  }

  // MARK: The helper

  /// How many decode requests reached the pane's helper.
  var helperStarts: Int { connection.decodesSent }
}

/// What the restore step hands its build for one tab: the decoded record, and the tree it was read
/// from. A tab that is never selected saves exactly what it was given.
struct ImageRestoreValue: Sendable {
  let record: ImageViewerDescription
  let tree: JSONValue
}

/// An image viewer pane as its saved description holds it: the tabs in order and the selected one.
///
/// A pane with one tab is that tab's record itself at version 1, so an older build reads it. A pane
/// with several tabs is version 2, an object that holds only `tabs` and `selected`. Each entry of
/// `tabs` has the shape of a version 1 record. One entry that fails the checks refuses the whole
/// payload, since dropping it would lose a source the user opened.
///
/// The restore step builds this off the main thread. Each entry keeps the tree it was read from, so
/// a tab that is never selected saves exactly what it was given.
struct ImageViewerPane: Sendable {
  var tabs: [ImageRestoreValue]
  var selected: Int
  var closed: [ClosedTab]

  typealias ClosedTab = ClosedViewerTab<ImageViewerDescription>

  /// The undo-only part of a description. It lives in memory with the window's undo state, and a
  /// layout file never holds it.
  struct UndoState: Codable, Equatable, Sendable {
    var closedTabs: [ClosedTab]
  }

  init(_ description: AppletDescription) throws {
    guard description.type == ImageViewerDescription.typeID else {
      throw AppletRestoreError.wrongType(
        expected: ImageViewerDescription.typeID, found: description.type)
    }

    guard description.version <= ImageViewerDescription.currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: ImageViewerDescription.currentVersion)
    }

    let undo = description.undoState?.value(as: UndoState.self)

    closed = ClosedViewerTabs(undo?.closedTabs ?? []).items

    switch description.version {
    case ImageViewerDescription.baseVersion:
      tabs = [try Self.entry(description.payload)]
      selected = 0

    case ImageViewerDescription.tabsVersion:
      let envelope = try ViewerTabsPayload.decode(description.payload, viewer: "image viewer")

      tabs = try envelope.trees.map { try Self.entry($0) }
      selected = envelope.selected

    default:
      throw AppletRestoreError.corrupt(
        "image viewer description has version \(description.version)")
    }
  }

  private static func entry(_ tree: JSONValue) throws -> ImageRestoreValue {
    ImageRestoreValue(record: try ImageViewerDescription.decode(entry: tree), tree: tree)
  }
}

extension ImageViewerApplet: UserFileSourcing {
  public var userFileSource: String? { selected.record.path }

  public func userFileSource(of tab: AppletTabID) -> String? { tabByID[tab]?.record.path }

  public func userFileRealPaths(of tab: AppletTabID) -> [String] {
    guard let tab = tabByID[tab], let path = tab.record.path else { return [] }

    return Array(tab.readFolders[path] ?? [])
  }

  /// The tab bar a capture draws, so the titles of tabs the caller may not read can be blanked.
  public var captureTabBar: AppletTabBar? { publishedTabs.showsBar ? container.tabBar : nil }
}

extension ImageViewerApplet {
  public var programTabOpenRefusal: String {
    ViewerOpen.tabOpenRefusal(
      viewer: "image viewer", empty: "file", replacing: "show to change a tab's image")
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    tabOwners.set(caller, for: publishedTabs.first.id)
  }

  public func handOverTabs(to caller: AppletCaller) {
    tabOwners.handOver(publishedTabs.all.map(\.id), to: caller)
  }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners.owner(of: tab)
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    tabOwners.grantEnded(caller)
  }
}
