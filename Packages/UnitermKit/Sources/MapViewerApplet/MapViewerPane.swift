import AppKit
import AppletKit
import AtomicFile
import DirectoryResolution
import Foundation
import GeoData
import PlaceSearch
import SourceAccess
import StatusKit
import Theme
import UniformTypeIdentifiers

/// Shows maps, one GeoJSON file in each tab, and edits their pins.
///
/// Each tab owns its file, its pins, its edits, its undo history, its region, and its map view. The
/// pane keeps the list, the selection, the owners, the driver's events, the closed tabs, and every
/// report to the host. A tab changes its own state and asks the pane to report it.
///
/// The user's open, the pane's Open button, New Tab, and a drop each add a tab and select it. A
/// program's `open` adds a tab the same way and owns it. A program's pin commands and its sends act
/// on the tab they name and never select it. A file a program sends loads beside the pins the tab
/// shows, so a failure keeps the tab's pins.
///
/// A tab that was restored and never selected builds no map view, reads no file, and asks Apple for
/// no place name. It saves back what it was read from. A tab that holds unsaved pins counts as
/// unsaved work wherever it sits, and every close of it asks first.
///
/// The description holds each tab's file path, bookmark, region, and style, never a pin. The pins of
/// a tab with unsaved edits ride in the undo-only part. `describe()` reads memory only.
@MainActor
public final class MapViewerApplet: Applet, SourceReplacing, TabAdding, ViewerTabOwning,
  TabOpenRefusing, TabNavigating
{
  public let typeID = MapViewerDescription.typeID
  public weak var host: (any AppletHost)?
  public let isRunningSomething = false

  public private(set) var title = MapTab.untitled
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

  public var shownSourceName: String? { selected.shownSourceName }

  /// The tabs, in order, and the store that publishes them. Both change together in `splice`.
  let list: ViewerTabs<MapTab>
  var store: AppletTabStore { list.store }
  var tabs: [MapTab] { list.tabs }
  var tabByID: [AppletTabID: MapTab] { list.byID }

  /// The pane's view: the tab bar and the selected tab's map.
  let container = ViewerTabContainerView()

  /// The services every tab names its center and searches places with.
  let services: PlaceServices

  /// Lets a few tabs read their files at once, the selected tab's first.
  let loadGate = ViewerLoadGate()

  /// Whether the pin list shows beside the map of the tab on screen. It lives for the pane and is
  /// not saved.
  var pinListWanted = false

  /// Reaches the status bar for every alert.
  var alerts = AppletAlerts()

  private(set) var closed = false
  private(set) var started = false

  /// The origin the pane started with. A restored tab that loads at its first selection loads with
  /// it, as the first load of restored state.
  var startedOrigin = StartOrigin.user

  /// The driver's events. The tabs emit through it, and it closes with the pane.
  public let events = AppletEventOutlet()

  var palette = ThemePalette.latte

  /// The tabs the user closed, newest first. Each keeps the pins it held that no file does.
  var closedTabs = ClosedViewerTabs<MapClosedRecord>()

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

  private var controlGeneration: UInt64?

  /// The lifetime of the close question that is up. A close of a tab with unsaved pins asks once,
  /// and a second close that arrives meanwhile asks nothing.
  var closeQuestion: LinkLifetime?

  /// How long Save As waits on the folder the panel starts in. Tests shorten it.
  var panelWait: PanelWait = DirectoryResolver.twoSeconds

  /// Asks where Save As writes. Tests replace it.
  var chooseSaveLocation: @MainActor (SavePanelRequest, NSWindow?) async -> URL? =
    MapTab.runSavePanel

  /// Asks what Save does when the file changed on disk since it was read. Tests replace it.
  var resolveConflict: @MainActor (String, NSWindow?) async -> SaveConflictChoice =
    MapTab.runConflictAlert

  /// Asks what Save As does when another program wrote its target after the panel closed. It
  /// never answers revert. Tests replace it.
  var resolveTaken: @MainActor (String, NSWindow?) async -> SaveConflictChoice =
    MapTab.runTakenAlert

  /// Asks what Save does when the file was removed since it was read. There is nothing to revert
  /// to, so it never answers revert. Tests replace it.
  var resolveRemoved: @MainActor (String, NSWindow?) async -> SaveConflictChoice =
    MapTab.runRemovedAlert

  #if DEBUG
    /// A UI test sets this to hold each map write until it lets it go. A pane takes it as it is
    /// built.
    public static var holdWrites: (@Sendable () async -> Void)?

    /// Runs after a held write has returned, so a UI test knows what the write left behind.
    public static var noteHeldWrite: (@Sendable () -> Void)?
  #endif

  private static func fileWriter() -> MapFileWriter {
    #if DEBUG
      if let hold = holdWrites {
        let note = noteHeldWrite

        return { bytes, url, expected, mayReplace in
          await hold()

          let result = await FileReplacement.write(
            bytes, to: url, over: expected, replacingIf: mayReplace)

          note?()
          return result
        }
      }
    #endif

    return { await FileReplacement.write($0, to: $1, over: $2, replacingIf: $3) }
  }

  /// The hooks below reach every tab, now and when one is added. Tests replace them.
  var writeFile: MapFileWriter = MapViewerApplet.fileWriter() {
    didSet { for tab in tabs { tab.writeFile = writeFile } }
  }

  var readOnDisk: MapDiskReader = { _, read in await read() } {
    didSet { for tab in tabs { tab.readOnDisk = readOnDisk } }
  }

  var readLayer: (@Sendable (Data, String) async -> Result<GeoFileLayer, GeoJSONFileError>)? {
    didSet { for tab in tabs { tab.readLayer = readLayer } }
  }

  var readDocument: MapDocumentParser = { _, _, parse in await parse() } {
    didSet { for tab in tabs { tab.readDocument = readDocument } }
  }

  var limits = GeoJSONLimits() {
    didSet { for tab in tabs { tab.limits = limits } }
  }

  /// An empty pane that starts in `startDirectory`. The directory is explicit, and the applet never
  /// reads it from another pane.
  ///
  /// `region` is where the map starts, such as a place the user picked in the launcher. It is the
  /// user's choice, so it is saved with the pane.
  ///
  /// `places` names the map's center for the palette and backs Go to Place. A pane given none asks
  /// no one, shows no name, and offers no search.
  public convenience init(
    startDirectory: String?, region: GeoRegion? = nil, places: PlaceServices = .none,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      places: places, directories: directories, sources: sources, picker: picker, selected: 0,
      closed: []
    ) {
      [MapTab(startDirectory: startDirectory, region: region, places: $0)]
    }
  }

  /// Restores a pane from its description. The region and style come back with no work on the
  /// disk or the network. A description this build cannot read is refused.
  public convenience init(
    restoring description: AppletDescription, places: PlaceServices = .none,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws {
    self.init(
      restored: try MapViewerPane(description), places: places, directories: directories,
      sources: sources,
      picker: picker)
  }

  /// The restore a launch uses. The value came from the step, which ran off the main thread. Only
  /// the selected tab builds its view and reads its file when the pane starts.
  convenience init(
    restored pane: MapViewerPane, places: PlaceServices = .none, directories: DirectoryResolver,
    sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    self.init(
      places: places, directories: directories, sources: sources, picker: picker,
      selected: pane.selected,
      closed: pane.closed
    ) { places in
      pane.tabs.map { MapTab(restored: $0, places: places) }
    }
  }

  private init(
    places: PlaceServices, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker,
    selected: Int, closed: [MapViewerPane.ClosedTab],
    makeTabs: (PlaceServices) -> [MapTab]
  ) {
    let tabs = makeTabs(places)

    openPicker = picker
    directoryResolver = directories
    self.sources = sources
    services = places
    list = ViewerTabs(tabs: tabs, selected: selected)
    closedTabs = ClosedViewerTabs(closed)
    publishedTabs = AppletTabList(following: list.store)

    store.details = { [weak self] id in
      self?.tabByID[id]?.places.name.map { [$0] } ?? []
    }

    for tab in tabs { adopt(tab) }

    wireTabBar()
    wireKeyboard()

    let first = tabs[selected]

    first.returnToScreen()
    container.show(first.content)

    for tab in tabs { publish(tab) }

    _ = store.takeChange()

    container.show(tabs: publishedTabs)
    updateBadgeReserve()

    first.refresh()
  }

  /// The restore pair the app registers.
  public static func restoration(
    places: PlaceServices, directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: MapViewerDescription.typeID,
      step: { try MapViewerPane($0) },
      build: {
        MapViewerApplet(
          restored: $0, places: places, directories: directories, sources: sources, picker: picker)
      })
  }

  /// The factory behind the router and the launcher: a pane that starts in `startDirectory` and
  /// opens `file` as its first tab, with no empty tab beside it.
  public static func opening(
    _ source: SourceFile, startDirectory: String, places: PlaceServices = .none,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) -> MapViewerApplet {
    let applet = MapViewerApplet(
      startDirectory: startDirectory, places: places, directories: directories, sources: sources,
      picker: picker)

    applet.selected.replace(with: source, startDirectory: startDirectory)

    return applet
  }

  /// As above, for a file read by its path.
  public static func opening(
    _ file: URL, startDirectory: String, places: PlaceServices = .none,
    directories: DirectoryResolver, sources: SourceResolver,
    picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) -> MapViewerApplet {
    opening(
      SourceFile(file), startDirectory: startDirectory, places: places, directories: directories,
      sources: sources,
      picker: picker)
  }

  public var view: NSView { container }

  /// The selected tab's file's folder, else the directory the tab started in, as held. Nothing
  /// checks that either exists.
  public var currentDirectory: String? { selected.currentDirectory }

  public var openPanelContentTypes: [UTType]? { [UTType("public.geojson") ?? .json] }

  var window: NSWindow? { container.window }

  // MARK: The selected tab

  /// The tab on screen.
  var selected: MapTab { list.selected }

  var selectedPosition: Int { list.selectedPosition }

  var content: MapViewerView { selected.content }
  var record: MapViewerDescription { selected.record }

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

  // MARK: Source

  /// Shows `file` in place of what the selected tab shows. The load before it stops. Nothing here
  /// touches the disk, so a missing or unreadable file shows its message in the tab.
  ///
  /// This suits a new pane, a restore, and a retry, where the tab has no file to keep. A file a
  /// program sends goes through `beginAsideLoad`, so a file that cannot be read leaves the pins in
  /// place.
  public func replaceSource(with file: URL, startDirectory: String) {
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
  /// The load runs aside in that tab, so a file that fails keeps the tab's pins. A send never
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

  /// Reads a restored tab's file, once, with the origin the pane started with. A tab the user
  /// brought back reads as the user's.
  func startLoad(of tab: MapTab) {
    tab.start(origin: tab.userStartOrigin ?? startedOrigin)
  }

  public func close() {
    closed = true
    sourceSwap.cancel()
    sourceAdds.cancel()
    closeQuestion?.end()
    closeQuestion = nil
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

  /// The badge sits at the trailing edge of the top row, which is the tab bar while the bar shows.
  func updateBadgeReserve() {
    container.tabBar.trailingReserve = badgeReserve
  }

  /// A new generation of control ends every grant, so no listing outlives it.
  public func controlDidChange(_ control: PaneControl) {
    guard control.generation != controlGeneration else { return }

    if controlGeneration != nil {
      for tab in tabs { tab.controlGenerationChanged() }
    }

    controlGeneration = control.generation
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    for tab in tabs {
      tab.listings.end(caller, because: "the caller's grant ended, so the listing ended")
    }

    tabOwners.grantEnded(caller)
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

    var unsaved: [Int: UnsavedPins] = [:]

    for (position, tab) in tabs.enumerated() {
      if let pins = tab.closedRecord.unsaved { unsaved[position] = pins }
    }

    guard
      let part = MapViewerPane.undoPart(closed: closedTabs.items, unsaved: unsaved)
    else { return saved }

    return AppletDescription(
      type: saved.type, version: saved.version, payload: saved.payload,
      undoState: AppletUndoState(part))
  }

  /// The layout file's description, built from each tab's kept record. A pane with one tab writes
  /// that tab's own record at version 1, so an older build reads it. A pane with several writes the
  /// tab list and the selection and nothing else. The undo-only part holds the pins of a tab with
  /// edits, and a layout file never holds it.
  public func savedDescription() -> AppletDescription {
    payloadBuilds += 1

    for tab in tabs { _ = tab.syncSaved() }

    guard tabs.count > 1 else {
      return AppletDescription(
        type: MapViewerDescription.typeID, version: MapViewerDescription.baseVersion,
        payload: tabs[0].kept)
    }

    return AppletDescription(
      type: MapViewerDescription.typeID, version: MapViewerDescription.tabsVersion,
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
  func tabDidRefresh(_ tab: MapTab) {
    guard !closed, !tab.closed, tabByID[tab.id] === tab else { return }

    if tab.syncSaved() { savedStateChanged() }

    publish(tab)
    finishReport(of: tab)
  }

  /// Recomputes a tab's entry from its own inputs: its title and what marks it.
  func publish(_ tab: MapTab) {
    tab.entry.update(
      title: tab.title,
      markers: authority.markers(forTab: tab.id, ownedBy: tabOwners.owner(of: tab.id)))
  }

  /// Reports to the host what the writes of one event changed. The revision moves before the
  /// report, so a save is never lost. The tab report is the store's own journal, drained right
  /// before the call, so it names each tab by ID and a no-op names nothing.
  func finishReport(of tab: MapTab) {
    guard !closed else { return }

    let shown = selected

    if shown.syncSaved() { savedStateChanged() }

    var changed = revision != lastReportedRevision

    lastReportedRevision = revision

    if shown.title != title || shown.segments != segments {
      title = shown.title
      segments = shown.segments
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

  /// Delivers a notice a tab says. A hidden tab's notice names its file, so the status line says
  /// which map it is about.
  func post(_ notice: AppletNotice, origin: LoadOrigin, from tab: MapTab) {
    guard !closed else { return }

    let named: AppletNotice

    if tab.isSelectedTab || tabs.count == 1 {
      named = notice
    } else {
      named =
        tab.record.path.map { notice.naming(file: ($0 as NSString).lastPathComponent) } ?? notice
    }

    alerts.deliver(named, origin: origin, from: self, to: host)
  }

  /// Delivers the outcome of a write the user started, even when the pane has closed. It says a
  /// write failed, or that a stopped one landed.
  ///
  /// This one notice outlives the pane. The write had already started, so the user must learn what
  /// became of the file. Every other notice stays dropped for a closed pane. An open pane delivers
  /// it as any other notice. A closed pane has no tabs on show, and the notice names its file.
  ///
  /// A closed pane delivers it through the route the write took when it began. The pane's window
  /// may have closed too, and taken the pane's host with it.
  func postSaveOutcome(
    _ notice: AppletNotice, from tab: MapTab, through route: (any AppletOutcomeRoute)?
  ) {
    guard closed else {
      post(notice, origin: .user, from: tab)

      return
    }

    alerts.deliver(notice, through: route, from: self, to: host)
  }

  /// Asks the user a yes or no question for a tab, through the host.
  func confirm(_ request: AppletConfirmation, lifetime: LinkLifetime) async -> Bool {
    guard let host else { return false }

    return await host.applet(self, confirm: request, lifetime: lifetime)
  }

  /// Says something that has no load behind it.
  func deliver(_ level: StatusLevel, _ text: String) {
    alerts.deliver(level, text, from: self, to: host)
  }

  // MARK: Forwarders to the selected tab

  var canSave: Bool { selected.canSave }
  var canTryAgain: Bool { !closed && selected.canTryAgain }
  func tryAgain() { selected.tryAgain() }
  var canReload: Bool {
    !closed
      && (selected.canTryAgain || selected.canFollowAgain || selected.hasEndedWatch
        || selected.owesCheck)
  }
  func reload() { selected.reloadCommand() }
  var document: Data? { selected.document }
  var canClearFile: Bool { selected.canClearFile }
  var canFitPins: Bool { selected.canFitPins }
  var canGoToPlace: Bool { selected.canGoToPlace }
  var canGoBack: Bool { selected.canGoBack }
  var canEdit: Bool { selected.canEdit }
  var hasSelectedPin: Bool { selected.hasSelectedPin }
  var isDirty: Bool { selected.isDirty }
  var style: MapStyle { selected.style }
  var savedDocument: Data? { selected.savedDocument }
  var readRefusal: String? { selected.readRefusal }
  var statusNotices: [AppletNotice] { selected.statusNotices }
  var filePinsShown: [GeoPin] { selected.filePinsShown }
  var undoManager: UndoManager { selected.undoManager }
  var editing: Task<Void, Never>? { selected.editing }
  var opening: Task<Void, Never>? { selected.opening }
  var asking: Task<Void, Never>? { selected.asking }
  var checkingDisk: Task<Void, Never>? { selected.checkingDisk }
  var places: PlaceNamer { selected.places }
  var listings: MapPinListings { selected.listings }
  var displayName: String { selected.displayName }
  var fileAccent: ThemeToken { selected.fileAccent }
  var tileFailure: String? { selected.tileFailure }

  func addPin(at coordinate: GeoCoordinate) { selected.addPin(at: coordinate) }
  func addPinAtCenter() { selected.addPinAtCenter() }
  func update(_ old: GeoPin, to new: GeoPin) { selected.update(old, to: new) }
  func remove(_ pin: GeoPin) { selected.remove(pin) }
  func fileChangedOnDisk() { selected.fileChangedOnDisk() }
  func revert() { selected.revert() }
  func apply(_ edit: PinEdit, named action: String) { selected.apply(edit, named: action) }
  func mapClicked(at coordinate: GeoCoordinate) { selected.mapClicked(at: coordinate) }
  func pinSelected(_ annotation: MapPinAnnotation) { selected.pinSelected(annotation) }

  func replaceDocument(
    with next: Data?, registeringUndo: Bool, actionName: String = "", origin: LoadOrigin = .user,
    addsPins: Bool = false
  ) {
    selected.replaceDocument(
      with: next, registeringUndo: registeringUndo, actionName: actionName, origin: origin,
      addsPins: addsPins)
  }

  @discardableResult
  func save() async -> Bool { await selected.save() }

  @discardableResult
  func saveAs() async -> Bool { await selected.saveAs() }

  func clearFile() { selected.clearFile() }
  func fitPins() { selected.fitPins() }
  func showPlaceSearch() { selected.showPlaceSearch() }
  func choose(style: MapStyle) { selected.choose(style: style) }
  func editSelectedPin() { selected.editSelectedPin() }
  func removeSelectedPin() { selected.removeSelectedPin() }
  func goBackToLastReadableMap() { selected.goBackToLastReadableMap() }

  // MARK: Unsaved work

  /// The tabs with pins a close would lose, in tab order, each with its own label.
  public var unsavedWork: [AppletUnsavedWork] {
    tabs.compactMap(\.unsavedWork)
  }

  /// Saves the listed tabs that still hold unsaved pins, in the list's order, and no other tab.
  /// A tab that is saved stays saved when a later one fails or is cancelled.
  public func saveUnsavedWork(_ listed: [AppletUnsavedWork]) async -> Bool {
    var allSaved = true

    for entry in listed {
      guard !closed, !Task.isCancelled else { return false }
      guard let tab = tabByID[entry.tab], tab.hasUnsavedWork else { continue }

      let stops = tab.savesStopped

      guard await saveForClose(tab) else {
        // A tab the user stopped does not keep the later ones from being saved.
        guard tab.savesStopped != stops else { return false }

        allSaved = false
        continue
      }
    }

    return allSaved
  }

  /// Saves one tab's pins for a close or a quit.
  func saveForClose(_ tab: MapTab) async -> Bool {
    await tab.saveForClose(origin: tab.userStartOrigin ?? startedOrigin)
  }

  /// How many closes and quits are settling the pane's unsaved work now. A tab reads it, so one
  /// opened meanwhile is covered too.
  private(set) var settlements = 0

  public func setSettlingUnsavedWork(_ settling: Bool) {
    settlements = max(0, settlements + (settling ? 1 : -1))
  }

  // MARK: Saves under way

  public var savesUnderWay: [AppletUnsavedWork] {
    tabs.compactMap(\.saveUnderWay)
  }

  public func untilSavesEnd() async {
    while !closed, let tab = tabs.first(where: \.isSaving) {
      await tab.untilSaveEnds()
    }
  }

  public func stopSavesUnderWay(of ids: Set<AppletTabID>) {
    for tab in tabs where ids.contains(tab.id) { tab.stopSaves() }
  }

  /// A save started or ended, which changes no tab's title or segments by itself.
  func savesDidChange() {
    guard !closed else { return }

    host?.appletDidChange(self)
  }

  /// Shows the wait for the saves of these tabs, and no other, through the host.
  func awaitSaves(
    of waiting: [MapTab], detail: String, stopTitle: String, lifetime: LinkLifetime
  ) async -> AppletSaveWaitAnswer {
    guard let host else { return .cancel }

    let wait = AppletSaveWait(
      labels: waiting.filter(\.isSaving).map(\.displayName), detail: detail, stopTitle: stopTitle,
      isOver: { !waiting.contains { $0.isSaving && !$0.closed } },
      untilOver: { for tab in waiting { await tab.untilSaveEnds() } })

    return await host.applet(self, awaitSaves: wait, lifetime: lifetime)
  }
}

/// What the restore step hands its build for one tab is `MapRestoreValue`. These are the places the
/// pane's tab list leaves the user's file alone: a tab the user never selected keeps its record.
extension MapViewerApplet: UserFileSourcing {
  public var userFileSource: String? { selected.record.path }

  public func userFileSource(of tab: AppletTabID) -> String? { tabByID[tab]?.record.path }

  public func userFileRealPaths(of tab: AppletTabID) -> [String] {
    guard let tab = tabByID[tab] else { return [] }

    return tab.readTrail.realPaths(of: tab.record.path)
  }

  /// The tab bar a capture draws, so the titles of tabs the caller may not read can be blanked.
  public var captureTabBar: AppletTabBar? { publishedTabs.showsBar ? container.tabBar : nil }
}

extension MapViewerApplet {
  public var programTabOpenRefusal: String {
    ViewerOpen.tabOpenRefusal(
      viewer: "map viewer", empty: "map file", replacing: "send to a tab to replace its file")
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
}
