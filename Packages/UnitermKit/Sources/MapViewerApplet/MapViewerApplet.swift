import AppKit
import AppletKit
import AtomicFile
import DirectoryResolution
import FileWatching
import GeoData
import PlaceSearch
import SourceAccess
import StatusKit
import Theme
import UniformTypeIdentifiers

/// Writes a map's bytes to a file, over what the save expects there and nothing else. The last
/// argument is asked just before the file is replaced, on the writing thread.
typealias MapFileWriter =
  @Sendable (Data, URL, FileReplacement.Expected, @escaping @Sendable () -> Bool) async -> Result<
    Void, any Error
  >

/// One map file in a tab of a map viewer pane: its pins, its edits and undo history, its region and
/// style, and its map view.
///
/// MapKit owns the map and its gestures. The tab keeps the visible region and the style in its
/// record, and the record is read from memory only. The region is saved when the map settles, not at
/// every frame.
///
/// The file's pins are their own layer, so loading another file replaces them and nothing else. The
/// record holds the file's path and bookmark, never its pins. A file the user chooses, or a program
/// sends, loads beside what the tab shows. The file reads and parses off the main thread, and the tab
/// swaps only once it has parsed. A file that cannot be opened leaves the pins, the edits, and the
/// saved path alone.
///
/// A tab that was restored and never selected builds no map view. It keeps its record, and its
/// description saves back exactly as it was read. The view is built the first time the tab is on
/// screen, or something asks for the view itself.
///
/// The tab changes its own state and asks the pane to report it. The pane owns the list, the owners,
/// the events, and every report to the host.
@MainActor
final class MapTab: ViewerTab {
  let id: AppletTabID
  let entry: AppletTabEntry

  /// The pane the tab belongs to. It is set before the tab does any work.
  weak var pane: MapViewerApplet?

  var host: (any AppletHost)? { pane?.host }

  private(set) var title = MapTab.untitled
  private(set) var segments: [AppletSegment] = []

  static let untitled = "Map"

  /// The bounds on a file the map reads and on a document the user edits. Tests replace it to reach
  /// a bound without building a file that size.
  var limits = GeoJSONLimits()

  /// The map view, once something needs it. See `content`.
  private(set) var builtContent: MapViewerView?

  let places: PlaceNamer
  private let services: PlaceServices
  var record: MapViewerDescription
  private(set) var closed = false

  /// True while the tab is not the selected one, or the pane's view is off screen. It follows from
  /// the selection, so no call has to say it.
  var isOffScreen: Bool { leftScreen || (pane != nil && !isSelectedTab) }

  var isSelectedTab: Bool { pane?.selected === self }

  /// Set while the pane's view is off screen, as in a closed window.
  private var leftScreen = false

  /// The pin listings programs hold in this tab, one per caller. They end with the grant, with a
  /// new control generation, and when the tab drops its document.
  private(set) lazy var listings = MapPinListings(currentPath: { [weak self] in self?.record.path })

  /// The files the tab's reads opened, which a program is judged by beside the tab's path.
  let readTrail = ReadTrail()

  private(set) var opening: Task<Void, Never>?
  private var openGeneration = 0

  /// The load of a chosen or sent file beside the shown file. A later one supersedes it.
  private var aside: AsideLoad?
  private var asideGeneration = 0

  /// The lifetime of the discard question the tab has up. A later choice and a close end it.
  private var question: LinkLifetime?

  /// The file the aside load is opening, while it runs. The status bar names it.
  private var openingFile: URL?
  private let openingRedraw = OpeningRedraw()

  /// What the current load reads its file from, when it was handed one.
  private(set) var currentSource: SourceFile?

  /// True while the tab holds no file, no document, and no load. That is the placeholder tab.
  var holdsNothing: Bool {
    record.path == nil && document == nil && openingFile == nil && opening == nil
  }
  private var restoreWaitsForStart = false
  private var filePins: [GeoPin] = []
  private var fileNotices: [String] = []

  /// Points and shapes the file holds that the map does not show, and whether the file passed
  /// the point bound. The status bar's segment counts them.
  private var hiddenFromFile = 0
  private var fileTruncated = false

  /// The notices already posted to the status bar for the file shown now.
  private var posted = AppletNotices()

  /// The origin of the load that produced the file notices shown now. Each load, and each edit
  /// that reads pins back, sets its own when it settles. A later user edit never inherits a
  /// restore.
  private var fileNoticeOrigin = LoadOrigin.user

  /// What set the changed-on-disk flag. A restore sets it when the unsaved pins were made over
  /// bytes that differ from the file now. The file watcher sets it when the file changes under
  /// edits.
  private var changedOnDiskOrigin = LoadOrigin.reload

  /// Why the file did not open, while that holds. The failure follows the current load. A new
  /// load or a clear ends it.
  private var fileFailure: String?
  private var resolvedNotice: String?
  private(set) var tileFailure: String?

  /// The file's bytes as the user has edited them. Nil before any file or pin.
  private(set) var document: Data?

  /// The file's bytes as they are on disk, as of the last load or save.
  private(set) var savedDocument: Data?

  /// The tab's own undo stack, for pin edits. Cmd-Z reaches it while the tab's map has focus, since
  /// the view answers with this manager. Each step keeps a whole document, so the stack is bounded.
  ///
  /// Each edit is its own step, since events do not group them. Several edits in one main-thread
  /// turn then undo one at a time.
  let undoManager: UndoManager = {
    let manager = UndoManager()
    manager.levelsOfUndo = 50
    manager.groupsByEvent = false
    return manager
  }()

  /// The reads of the document's pins, while one runs. At most one runs. When it ends on bytes that
  /// changed since, the same task reads the latest bytes once more. No edit waits on it.
  private(set) var editing: Task<Void, Never>?

  /// Counts the document's replacements. A read, a Save, and the last accepted bytes name the
  /// document they belong to by it.
  private var revision = 0

  /// The revision whose pins the map shows. Nil when the pins shown are not the document's.
  private var shownRevision: Int?

  /// Where each edit left the pins, by the revision it made, until a read shows that revision. A
  /// revision with no entry changed the document in a way no edit describes.
  private var movesByRevision: [Int: PinMoves] = [:]

  /// Ends the reads of a document the pane has dropped.
  private var readEpoch = 0

  /// The read that runs now, so a Save of the same bytes awaits it instead of starting another.
  private var inFlight: InFlightRead?

  /// How many points the map shows in the document now, as a range, or nil when unknown. A read
  /// that settles on the latest bytes makes it exact. An edit widens it by what it adds and removes.
  /// A program's edit uses it to tell whether a new pin is past the point bound, so the edit does
  /// not walk a large document again to count.
  private var shownRange: ClosedRange<Int>? = 0...0

  /// The last bytes a read accepted, kept outside the undo stack. Nil stands for a map with no
  /// document. Go Back puts these bytes back.
  private var accepted: AcceptedBytes?

  /// Why the latest read refused the document, while it does. Every new edit is refused until a
  /// read accepts the document again.
  private(set) var readRefusal: String?
  private var refusalCount = 0

  /// What the next read of the latest bytes shows about them.
  private var readOrigin = LoadOrigin.user
  private var announcesTruncation = false

  struct ReadOutcome: Sendable {
    let result: Result<GeoFileLayer, GeoJSONFileError>
    let index: PinAddressIndex
  }

  private struct InFlightRead {
    let revision: Int
    let read: Task<ReadOutcome, Never>
  }

  private struct AcceptedBytes {
    let bytes: Data?
    let revision: Int
  }
  private(set) var watcher: FileWatcher?

  /// Set when the watch saw a change while the tab's first read of the file ran.
  private var changedDuringOpen = false

  /// The comparison of the file with what the map holds, once a watch started after the map took its
  /// bytes is set up. A test waits for it.
  private(set) var armedCheck: Task<Void, Never>?

  /// The latest renewal of the record's bookmark.
  private(set) var bookmarking: Task<Void, Never>?

  /// How a renewal finds the file at the tab's path. A test holds one open.
  lazy var renewalResolver:
    @Sendable (String, Data?) async -> Result<ResolvedSource, SourceAccessError> = {
      [weak self] path, bookmark in
      guard let sources = await self?.pane?.sources else { return .failure(.missing(path: path)) }

      let ask = SourceAsk(isRenewal: true)
      let resolved = await sources.resolve(
        path: path, bookmark: bookmark, followsIntoTrash: false, ask: ask)

      guard case .success(let source) = resolved, source.renewsBookmark else { return resolved }

      return .success(
        ResolvedSource(
          file: source.file, bookmark: await sources.renewedBookmark(of: source, ask: ask),
          movedFrom: nil))
    }

  /// Set when the last load could not check the tab's path or bookmark, so the pane offers to try
  /// again. It says whether that load was to fit the map to its pins.
  private var unansweredFitsPins: Bool?

  private var changedOnDisk = false

  /// True once the tab has found that its file no longer holds what the tab last read or saved:
  /// the file is gone, cannot be read, or holds something else. The tab may hold the only copy of
  /// that map then. So it counts as unsaved even when undo takes every edit back, and no file
  /// replaces it on its own.
  ///
  /// It ends when the file holds those bytes or the tab's pins again, or with a Save, a Save As, or
  /// a Revert.
  private var isKept = false

  /// Why a kept map's file was not read, as the status bar says it. Nil once the file has changed
  /// again and the tab keeps its map over it, since the reason no longer is what is true.
  private var keptReason: String?
  private var keptCount = 0

  /// The load that a change on disk started, while it is the latest one.
  private var diskReload: Int?

  /// True once the file changed while a Revert was reading it, so it is looked at again after.
  private var changedDuringRevert = false

  /// Unsaved pins a closed pane carried, waiting for its file to load: the edited bytes, the
  /// file's bytes the edits were made over, and the file's path. They apply only to that file.
  private var unsavedFromUndo: UnsavedPins?

  /// Counts the times those pins were let go, so a save for a close can tell.
  private var restoredPinsDropped = 0

  /// The origin a tab the user brought back starts with, whatever the pane started with.
  var userStartOrigin: StartOrigin?

  /// What the patcher can address in the document the last read accepted: the features whose pins
  /// it can change, and the stored ID that alone names a pin. A pin the user selects is named from
  /// it, so the address a program gets is the one a listing gives.
  private(set) var addressIndex = PinAddressIndex.empty

  /// The saves under way. A second Save waits for the first, so it cannot read the file between
  /// the first one's write and its record of what it wrote, and see its own write as a conflict.
  private var runs: [MapSaveRun] = []

  /// What the save writes read before they replace a file.
  private let saveGate = MapSaveGate()

  /// Counts the saves the tab started and the ones the user stopped. A wait that spans a save or a
  /// stop sees the count move.
  private(set) var savesStarted = 0
  private(set) var savesStopped = 0

  /// The callers waiting for the tab to have no save under way.
  private var saveWaiters: [CheckedContinuation<Void, Never>] = []

  /// Counts the user's and the programs' edits, undo and redo included. It does not move when a
  /// file loads or a reopened tab takes back its pins.
  private(set) var edits = 0

  /// How many questions about the tab's unsaved edits are up, counting a close of the tab from its
  /// question until it ends. While any is, or while a close or a quit settles the whole pane, a
  /// program's edit is refused and told to try again.
  ///
  /// Each of those questions is asked again after an edit it did not name. Without the refusal, a
  /// program that edited while each one was up would hold the user there for as long as it went on.
  private var settlements = 0

  var holdsProgramEdits: Bool { settlements > 0 || (pane?.settlements ?? 0) > 0 }

  func setSettling(_ settling: Bool) {
    settlements = max(0, settlements + (settling ? 1 : -1))
  }

  /// Asks a question about the tab's unsaved edits, which a program's edit cannot bring back.
  private func confirmSettling(_ request: AppletConfirmation, lifetime: LinkLifetime) async -> Bool
  {
    setSettling(true)

    defer { setSettling(false) }

    return await pane?.confirm(request, lifetime: lifetime) == true
  }

  /// A question about unsaved edits, while it is open.
  private(set) var asking: Task<Void, Never>?

  /// The change check's read, while it runs. One read runs at a time, so a mount that never answers
  /// parks at most one read per pane.
  private(set) var checkingDisk: Task<Void, Never>?

  /// The change check's read of the file, so another file can withdraw it while it waits for its
  /// drive or runs.
  private var diskRead: Task<MapOnDisk, Never>?

  /// The check's lookup of where the file went. It is a task of its own, so another file can
  /// withdraw it while the check goes on to that file.
  private var trashLookup: Task<Result<ResolvedSource, SourceAccessError>, Never>?

  /// Set when the file changes again during the check's read. The check then reads once more, so
  /// the newest file on disk is the one the pane compares.
  private var diskChangedDuringCheck = false

  /// True while Save As waits for its start folder. A second Save As in that time starts nothing.
  private var waitingForSaveFolder: Bool { runs.contains { $0.waitsForFolder } }

  /// Writes a file's bytes to disk, and replaces nothing when the check says so. Tests replace it
  /// to land an edit while a write is in flight.
  var writeFile: MapFileWriter = {
    await FileReplacement.write($0, to: $1, over: $2, replacingIf: $3)
  }

  /// Reads the file for Save's check and the change checks. Tests replace it to hold the read open.
  var readOnDisk: MapDiskReader = { _, read in await read() }

  /// What a Save As finds at the name its panel gave. A test replaces it.
  var seenFile: @Sendable (URL) async -> FileReplacement.Expected = {
    await FileReplacement.seen(at: $0)
  }

  /// True while a check of the file could not be done. It runs at the next watch report, Reload,
  /// keyboard arrival, or save.
  private(set) var owesCheck = false

  /// The user asked for the owed check, so it reads as their own act and says when it cannot.
  private var userAskedForCheck = false

  /// What the bar above the map says of a refused save, and of a check the user asked for. The count
  /// tells one refusal from the next, so VoiceOver hears each once.
  private var saveRefusal: String?
  private var checkRefusal: String?
  private var refusals = 0

  /// What the bar above the map says now.
  var noticeText: String? { checkRefusal ?? saveRefusal }

  /// Says over the map that a read waits for its drive.
  let readWait = ReadWaitNotice()

  /// Reads an edited document's pins back. Nil reads with the shipped reader and the tab's limits.
  /// Tests replace it to refuse chosen bytes.
  var readLayer: (@Sendable (Data, String) async -> Result<GeoFileLayer, GeoJSONFileError>)?

  /// Parses a file the map read, off the main thread. Tests replace it to count reads and to make
  /// a file fail when it is read.
  var readDocument: MapDocumentParser = { _, _, parse in await parse() }

  /// An empty tab that starts in `startDirectory`. The directory is explicit, and the tab never
  /// reads it from another one.
  ///
  /// `region` and `style` are where the map starts, such as a place the user picked in the launcher
  /// or the look of the placeholder this tab replaces. They are the user's choice, so they are saved.
  ///
  /// `places` names the map's center for the palette and backs Go to Place. A tab given none asks
  /// no one, shows no name, and offers no search.
  init(
    id: AppletTabID = .make(), startDirectory: String?, region: GeoRegion? = nil,
    style: MapStyle = .standard, places: PlaceServices = .none
  ) {
    self.id = id
    entry = AppletTabEntry(id: id, title: Self.untitled)
    self.places = PlaceNamer(lookup: places.names)
    services = places
    record = MapViewerDescription(startDirectory: startDirectory, region: region, style: style)
    keptState = KeptRecord(record)

    refresh()
  }

  /// A tab built from a saved record. Nothing reads its file until it is first selected, and no map
  /// view is built until something needs one.
  init(
    id: AppletTabID = .make(), restored value: MapRestoreValue, places: PlaceServices = .none
  ) {
    self.id = id
    entry = AppletTabEntry(id: id, title: Self.title(of: value.record))
    self.places = PlaceNamer(lookup: places.names)
    services = places
    record = value.record
    keptState = KeptRecord(record: value.record, tree: value.tree)
    restoreWaitsForStart = record.path != nil
    unsavedFromUndo = value.unsaved

    refresh()

    if record.path == nil, let unsaved = unsavedFromUndo, unsaved.path == nil {
      unsavedFromUndo = nil
      replaceDocument(with: unsaved.document, registeringUndo: false)
    }
  }

  /// The record the tab saves, as the layout file holds it. A change check copies a tree and
  /// encodes nothing. A tab restored from a file and never loaded keeps the tree it was read from.
  private var keptState: KeptRecord<MapViewerDescription>

  var kept: JSONValue { keptState.tree }

  /// Brings the kept record up to date. True when it changed, so the pane moves its revision.
  func syncSaved() -> Bool {
    keptState.sync(to: record)
  }

  /// The tab's name before it has loaded anything: the file's name from its saved path, else the
  /// plain name of a map.
  private static func title(of record: MapViewerDescription) -> String {
    record.path.map { ($0 as NSString).lastPathComponent } ?? untitled
  }

  // MARK: The view

  /// The tab's map view. It is built on the first ask, and a tab nobody looks at never builds one.
  var content: MapViewerView {
    if let builtContent { return builtContent }

    return build()
  }

  /// Makes the view and brings it up to what the tab holds: the style, the region, the file's pins,
  /// the explanation, the palette, and the undo history. The view's own callbacks go to the tab.
  private func build() -> MapViewerView {
    let view = MapViewerView(readWait: readWait)

    builtContent = view

    view.onRegionSettled = { [weak self] region in self?.regionSettled(region) }
    view.onTilesChanged = { [weak self] failure in self?.tilesChanged(failure) }
    view.onDrop = { [weak self] urls in self?.pane?.handleDrop(urls) ?? false }
    view.onRegionShown = { [weak self] region in self?.regionShown(region) }
    view.onPlacePicked = { [weak self] region in self?.goTo(region) }
    view.onAddPin = { [weak self] coordinate in self?.addPin(at: coordinate) }
    view.onAddPinAtCenter = { [weak self] in self?.addPinAtCenter() }
    view.onMapClicked = { [weak self] coordinate in self?.mapClicked(at: coordinate) }
    view.onPinSelected = { [weak self] pin in self?.pinSelected(pin) }
    view.onUpdatePin = { [weak self] old, new in self?.update(old, to: new) }
    view.onRemovePin = { [weak self] pin in self?.remove(pin) }
    view.ownUndoManager = undoManager
    places.onName = { [weak self] _ in self?.nameChanged() }

    view.apply(pane?.palette ?? .latte)
    view.show(style: record.style)

    if let region = record.region { view.show(region: region) }

    showFilePins()
    view.show(explanation: explanationLines)
    view.onTryAgain = { [weak self] in self?.tryAgain() }
    view.offerTryAgain(canTryAgain)
    view.onReload = { [weak self] in self?.followAgain() }
    view.onNoticeRetry = { [weak self] in self?.tryNoticeAgain() }
    view.show(notice: noticeText, refusal: refusals)
    view.offerReload(canFollowAgain && !canTryAgain)
    view.setAccessibilityValue(accessibilitySummary())

    return view
  }

  /// A region the map shows asks for the place's name, but only while the tab is on screen. A
  /// hidden tab asks Apple for nothing, and asks once it is selected.
  private func regionShown(_ region: GeoRegion) {
    guard !isOffScreen else { return }

    places.regionShown(region)
  }

  private func nameChanged() {
    pane?.store.markChanged(id)
    refresh()
  }

  /// The tab was selected, or the window came back. The name of the place on screen is asked for
  /// now, since a hidden tab asked for none.
  func returnToScreen() {
    leftScreen = false
    watcher?.hurry()

    if let region = builtContent?.currentRegion { places.regionShown(region) }
  }

  /// The tab went off screen. Its place search and pin editor close, since they hang over a view
  /// nobody sees. Its pin selection and its map stay.
  func leaveScreen() {
    leftScreen = true

    guard let builtContent else { return }

    builtContent.closeEditor()
    builtContent.hidePlaceSearch()
  }

  /// The open file's folder, or else the directory the tab started in, as held. Nothing checks that
  /// either exists.
  var currentDirectory: String? {
    if let path = record.path,
      let folder = AppletDirectory.absolute((path as NSString).deletingLastPathComponent)
    {
      return folder
    }

    return AppletDirectory.absolute(record.startDirectory)
  }

  // MARK: Style

  /// The style the tab shows.
  var style: MapStyle { record.style }

  /// Shows the map in `style`. The choice is in the description at once, so a reopen or a
  /// relaunch brings it back.
  func choose(style: MapStyle) {
    guard style != record.style else { return }

    record.style = style
    builtContent?.show(style: style)
    refresh()
  }

  // MARK: Region

  /// Saves a region the tab was told to show. A program's move and the user's go through here
  /// alike. MapKit's own report after a set never reaches it, since only a user gesture lets one
  /// through the map's gate.
  func regionSettled(_ region: GeoRegion) {
    if let stored = record.region, stored.isIndistinguishable(from: region) { return }

    record.region = region
    refresh()
  }

  /// True when the file layer has pins for Zoom to Fit Pins to show.
  var canFitPins: Bool { !filePins.isEmpty }

  /// Shows every pin of the file layer, as a load does, and saves that region with the tab.
  func fitPins() {
    guard let region = GeoRegion.fitting(filePins.map(\.coordinate)) else { return }

    builtContent?.show(region: region)
    regionSettled(region)
  }

  // MARK: Go to place

  /// True when the tab has a place search to offer.
  var canGoToPlace: Bool { services.search != nil }

  /// Shows the place search over the map and puts the keyboard in it.
  func showPlaceSearch() {
    guard let makeSearcher = services.search else { return }

    content.showPlaceSearch(makeSearcher: makeSearcher)
  }

  /// Moves the map to a place the user picked. The move is the user's, so it is saved.
  private func goTo(_ region: GeoRegion) {
    content.show(region: region)
    regionSettled(region)
    content.hidePlaceSearch()
  }

  // MARK: Source

  /// Shows the pins of `source`'s file in place of the file layer's, at once. The pins on the map go
  /// first. The new file is found and parsed off the main thread. A failure is a warning on the
  /// status bar and a segment while it holds, and the tab says it too, whatever the tiles do. The
  /// map then fits the new pins, and that region is saved with the tab.
  ///
  /// This suits a tab that has no file to keep, which is every tab a user's open makes. A file a
  /// program sends goes through `beginAsideLoad`, so a file that cannot be read leaves the pins in
  /// place.
  func replace(with source: SourceFile, startDirectory: String) {
    supersedeAside()
    load(source, startDirectory: startDirectory)
  }

  private func discardQuestion(name: String, opening file: URL) -> AppletConfirmation {
    AppletConfirmation(
      title: "Discard your changes to \u{201C}\(name)\u{201D}?",
      detail:
        "Opening \u{201C}\(file.lastPathComponent)\u{201D} replaces the pins you have not saved.",
      confirmTitle: "Discard and Open", cancelTitle: "Cancel")
  }

  /// True when the file could not be looked at again, so the map offers to try once more.
  var canTryAgain: Bool {
    !closed && opening == nil && fileFailure != nil
      && (unansweredFitsPins != nil || currentSource?.isUnanswered == true)
  }

  /// Asks for the file again, after its drive did not answer. Pins added since are asked about
  /// first, as when another file opens, since the load drops them.
  func tryAgain() {
    guard canTryAgain else { return }

    guard hasUnsavedWork || isSaving else {
      loadAgain()
      return
    }

    let lifetime = beginQuestion()

    asking = Task { [weak self] in
      guard let self else { return }

      defer { asking = nil }

      let discards = await mayDiscard(
        lifetime: lifetime, detail: "Trying again replaces the pins you have not saved.",
        confirmTitle: "Discard and Try Again")

      guard discards else { return }

      loadAgain()
    }
  }

  private func loadAgain() {
    guard canTryAgain, let path = record.path else { return }

    open(
      path: path, bookmark: record.bookmark, fitsPins: unansweredFitsPins ?? true, origin: .user,
      source: currentSource?.retried(atOnce: true), ask: SourceAsk(again: true))
  }

  /// Loads `file` beside the map. The old pins, the document, its edits, and its undo steps stay
  /// until the file has parsed. The discard question is asked then, when the tab has unsaved
  /// work, and a later choice makes its answer do nothing. A failure throws and changes nothing.
  func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    aside?.cancel()
    endQuestion()
    asideGeneration += 1

    guard !closed else { return Task { throw CancellationError() } }

    let generation = asideGeneration

    openingFile = file
    refresh()

    let task = Task { @MainActor [weak self] in
      guard let self else { throw CancellationError() }

      defer { self.endAside(generation) }

      try await self.loadAside(file, startDirectory: startDirectory, generation: generation)
    }

    aside = task

    return task
  }

  /// Starts the lifetime of the pane's one discard question. A question already up ends first, so
  /// the window takes its sheet down and an answer to it never reaches a choice that replaced it.
  private func beginQuestion() -> LinkLifetime {
    endQuestion()

    let lifetime = LinkLifetime()

    question = lifetime

    return lifetime
  }

  private func endQuestion() {
    question?.end()
    question = nil
  }

  private func supersedeAside() {
    aside?.cancel()
    endQuestion()
    asideGeneration += 1

    guard openingFile != nil else { return }

    openingFile = nil
    refresh()
  }

  private func endAside(_ generation: Int) {
    guard generation == asideGeneration, openingFile != nil else { return }

    openingFile = nil
    refresh()
  }

  private func requireCurrentAside(_ generation: Int) throws {
    try Task.checkCancellation()

    guard generation == asideGeneration, !closed else { throw CancellationError() }
  }

  /// A save under way is waited for before the file is read, so a file the save writes is never
  /// read half done, and the discard question asks only about what the save left unsaved. A save or
  /// an edit that lands while the load waits starts the load again.
  private func loadAside(_ file: URL, startDirectory: String, generation: Int) async throws {
    if isSaving {
      let waited = await waitOutSaves(lifetime: beginQuestion())

      try requireCurrentAside(generation)

      guard waited else { throw CancellationError() }
    }

    let saves = savesStarted
    let source: ResolvedSource

    guard let sources = pane?.sources else { throw CancellationError() }

    let found = await sources.resolve(path: file.path, bookmark: nil)

    // A lookup of a replaced load was withdrawn, and its answer says nothing of the file.
    try requireCurrentAside(generation)

    switch found {
    case .failure(let error): throw error
    case .success(let resolved): source = resolved
    }

    let read: (layer: GeoFileLayer, bytes: Data)

    let gated = await readMap(
      SourceFile(source.file, rereading: sources.folders, budget: sources.reads.lookedFiles),
      at: source.file, as: .view, isCurrent: { generation == self.asideGeneration })

    switch gated {
    case nil: throw CancellationError()
    case .failure(let error)?: throw error
    case .success(let parsed)?: read = parsed
    }

    let index = await Self.addressIndex(of: read.bytes)

    try requireCurrentAside(generation)

    var stale = savesStarted != saves

    if !stale, hasUnsavedWork {
      let asked = edits
      let confirmed = await confirmSettling(
        discardQuestion(name: displayName, opening: file), lifetime: beginQuestion())

      try requireCurrentAside(generation)

      guard confirmed else { throw CancellationError() }

      stale = savesStarted != saves || edits != asked
    }

    if stale {
      try await loadAside(file, startDirectory: startDirectory, generation: generation)

      return
    }

    commitAside(
      file, startDirectory: startDirectory, source: source, read: read, index: index)
  }

  private func commitAside(
    _ file: URL, startDirectory: String, source: ResolvedSource,
    read: (layer: GeoFileLayer, bytes: Data), index: PinAddressIndex
  ) {
    // The user was asked about any pins a closed tab carried, so they go in silence.
    unsavedFromUndo = nil
    opening?.cancel()
    opening = nil
    openGeneration += 1
    withdrawFileLookups()
    resetFileState()
    forgetDocument()

    record.startDirectory = startDirectory
    record.path = file.path
    record.bookmark = source.bookmark
    restoreWaitsForStart = false

    if source.movedFrom != nil {
      record.path = source.file.path
      resolvedNotice = "Moved. Found at \(source.file.path)."
    }

    openingFile = nil

    adopt(read, index: index, from: source, fitsPins: true, origin: .user)

    // The read came before the watch.
    checkOnceArmed()
  }

  private func load(_ source: SourceFile, startDirectory: String) {
    let file = source.url

    dropUnsavedFromUndo()
    record.startDirectory = startDirectory
    record.path = file.path
    record.bookmark = nil
    restoreWaitsForStart = false

    open(path: file.path, bookmark: nil, fitsPins: true, origin: .user, source: source)
  }

  private func open(
    path: String, bookmark: Data?, fitsPins: Bool, origin: LoadOrigin, source: SourceFile? = nil,
    ask: SourceAsk = SourceAsk()
  ) {
    opening?.cancel()
    openGeneration += 1
    withdrawFileLookups()
    resetFileState()
    forgetDocument()
    currentSource = source
    changedDuringOpen = false

    let generation = openGeneration

    opening = Task { [weak self] in
      guard let sources = self?.pane?.sources else { return }

      var resolved = await sources.resolve(
        path: path, bookmark: bookmark, followsIntoTrash: false, ask: ask)

      // The file was handed over open, so a path that has lost it since still has it to show.
      if case .failure(let error) = resolved, source?.isChecked == true {
        var kept: Data?

        if case .unchecked = error { kept = bookmark }

        resolved = .success(
          ResolvedSource(
            file: URL(fileURLWithPath: path, isDirectory: false), bookmark: kept, movedFrom: nil))
      }

      guard let self, generation == self.openGeneration, !self.closed else { return }

      switch resolved {
      case .failure(let error):
        if case .unchecked = error { self.unansweredFitsPins = fitsPins }

        let file = URL(fileURLWithPath: path, isDirectory: false)

        self.failOpen(error.errorDescription, at: file, origin: origin)

      case .success(let found):
        self.follow(found)

        // A file that was let go is looked at again first. What that finds says whether the source
        // still has a file to give, or whether the file is opened anew.
        await source?.lookAhead()

        guard generation == self.openGeneration, !self.closed else { return }

        let reading = SourceFile.forReading(
          source, at: found.file, through: sources.folders, asking: ask,
          budget: sources.reads.lookedFiles)
        self.currentSource = reading

        // The watch comes first, so no change after the read is lost.
        self.watch(found.file, skippingRestartWait: ask.again)
        await self.watcher?.whenArmed()

        guard generation == self.openGeneration, !self.closed else { return }

        let gated = await self.readMap(
          reading, at: found.file, as: origin == .reload ? .renewal : .view,
          isCurrent: { generation == self.openGeneration })

        guard let result = gated, generation == self.openGeneration, !self.closed else { return }

        switch result {
        case .failure(let error):
          if reading.isUnanswered { self.unansweredFitsPins = fitsPins }

          self.failOpen(error.errorDescription, at: found.file, origin: origin)

        case .success(let read):
          let index = await Self.addressIndex(of: read.bytes)

          guard generation == self.openGeneration, !self.closed else { return }

          self.adopt(read, index: index, from: found, fitsPins: fitsPins, origin: origin)
          await self.noticeReplaced(source, generation: generation)
        }
      }
    }

    refresh()
  }

  /// The watch sees changes from when it was armed, and a file handed over was opened before that.
  /// So the path is compared with it once, and another file there is a change like any other.
  private func noticeReplaced(_ source: SourceFile?, generation: Int) async {
    guard let read = source?.identity, generation == openGeneration, !closed, let watcher else {
      return
    }

    // Nil when no look could check the path. The watch then delivers what its first look finds.
    let signature = await watcher.signature()

    guard generation == openGeneration, !closed, let signature,
      !signature.isFile(device: read.device, inode: read.inode)
    else { return }

    fileChangedOnDisk()
  }

  /// Reads the map file that `source` gives, in turn on its drive, and parses it once the pane's
  /// gate lets this tab. The gate bounds how many documents are parsed at once, so a drop of many
  /// large files never builds them all together. A read of a silent drive holds no slot of it.
  ///
  /// A tab may close, or its load may be replaced, while it waits. `isCurrent` is asked once the
  /// bytes are here, so a stale load parses nothing. The result is nil then.
  private func readMap(
    _ source: SourceFile, at file: URL, as kind: ReadKind, isCurrent: () -> Bool,
    onRead: (@MainActor () -> Void)? = nil
  ) async -> MapDocumentRead? {
    guard let reads = pane?.sources.reads else { return nil }

    let gate = pane?.loadGate
    let limits = self.limits
    let path = file.path
    let held = ReadBytes()
    var holdsSlot = false

    defer { if holdsSlot { gate?.leave() } }

    let trail = readTrail
    let shown = [path, source.url.path]

    let found: Result<Data, GeoJSONFileError>

    do {
      let read = try await withTaskCancellationHandler {
        try await reads.read(
          source, as: kind, isSelected: { [weak self] in self?.isSelectedTab ?? false },
          waiting: driveWaiting,
          { checked, turn in
            trail.note(checked, for: shown)

            return RegularFile.readAll(
              checked, path: path, limit: limits.maxBytes, into: held,
              isCancelled: { turn.isCancelled })
          },
          then: { read in
            // The drive's part is over. What is left waits for a slot and parses.
            onRead?()

            if case .success = read {
              try await gate?.enter(isSelected: { [weak self] in self?.isSelectedTab ?? false })
              holdsSlot = true
            }

            return read
          })
      } onCancel: {
        held.drop()
      }

      found = read.mapError(GeoJSONFileError.init)
    } catch is CancellationError {
      return nil
    } catch let error as SourceAccessError {
      found = .failure(.access(error))
    } catch let error as SourceUncheckedError {
      found = .failure(.access(.unchecked(path: path, reason: error.reason)))
    } catch {
      found = .failure(.unchecked(error.localizedDescription))
    }

    guard !closed, !Task.isCancelled, isCurrent() else { return nil }

    return await readDocument(file, limits) {
      await GeoJSONFileReader.document(found, path: path, limits: limits)
    }
  }

  /// Says over the map that a read waits for its drive.
  private var driveWaiting: DriveWaiting {
    { [notice = readWait] drive in notice.waiting(for: drive) }
  }

  /// Withdraws the lookups made for the file the tab showed, since a stuck one keeps its helper and
  /// a place there.
  private func withdrawFileLookups() {
    diskRead?.cancel()
    armedCheck?.cancel()
    trashLookup?.cancel()
    bookmarking?.cancel()
  }

  /// Forgets the file layer's pins, notices, and counts, as a load that replaces them starts by
  /// doing.
  private func resetFileState() {
    owesCheck = false
    forgetRefusals()
    resolvedNotice = nil
    fileFailure = nil
    unansweredFitsPins = nil
    fileNotices = []
    hiddenFromFile = 0
    fileTruncated = false
    posted.reset()
    filePins = []
    shownRevision = nil
    builtContent?.removePins(layer: .file)
  }

  /// Takes a parsed file as the document and shows its pins.
  private func adopt(
    _ read: (layer: GeoFileLayer, bytes: Data), index: PinAddressIndex, from source: ResolvedSource,
    fitsPins: Bool, origin: LoadOrigin
  ) {
    document = read.bytes
    savedDocument = read.bytes
    revision += 1
    accepted = AcceptedBytes(bytes: read.bytes, revision: revision)
    addressIndex = index

    if watcher?.url != source.file { watch(source.file) }

    finishOpen(layer: read.layer, fitsPins: fitsPins, origin: origin)

    if changedDuringOpen {
      changedDuringOpen = false
      fileChangedOnDisk()
    }

    // The edits were made over the file as it was at close. Save compares with those bytes, so a
    // file changed since then asks before it is overwritten.
    if let unsaved = unsavedFromUndo, unsaved.path == record.path {
      unsavedFromUndo = nil

      // The file holds exactly the pins the tab was closed with, as when a write landed after the
      // close. They are saved.
      guard unsaved.document != read.bytes else { return }

      // A file changed since the close no longer holds what the pins were edited from, so the map
      // is a kept one.
      savedDocument = unsaved.base ?? read.bytes
      changedOnDisk = savedDocument != read.bytes
      isKept = changedOnDisk
      changedOnDiskOrigin = origin
      replaceDocument(with: unsaved.document, registeringUndo: false, origin: origin)
    } else {
      dropUnsavedFromUndo()
    }
  }

  private func finishOpen(failure: String?, origin: LoadOrigin) {
    // A file that did not read is not watched.
    unwatch()
    opening = nil
    fileNoticeOrigin = origin
    fileFailure = failure ?? "The file could not be opened."
    refresh()
  }

  /// Settles a load whose file did not read. Pins a closed tab carried become the map, kept,
  /// since nothing else may hold them. `url` is where the file was looked for, and is watched.
  private func failOpen(_ reason: String?, at url: URL, origin: LoadOrigin) {
    guard let unsaved = unsavedFromUndo, unsaved.path == record.path else {
      dropUnsavedFromUndo()
      finishOpen(failure: reason, origin: origin)

      return
    }

    unsavedFromUndo = nil
    opening = nil
    fileNoticeOrigin = origin
    savedDocument = unsaved.base

    // Go Back returns here when a read refuses the pins. No map at all would hold nothing to ask
    // about at a close.
    accepted = AcceptedBytes(
      bytes: unsaved.base ?? GeoJSONPatcher.emptyDocument, revision: revision)
    isKept = true
    changedOnDisk = true
    changedOnDiskOrigin = origin
    keptReason = keptNotice(reason)
    keptCount += 1
    watch(url)
    replaceDocument(with: unsaved.document, registeringUndo: false, origin: origin)
  }

  private func keptNotice(_ reason: String?) -> String {
    "\u{201C}\(displayName)\u{201D} was not read again, so the map is kept as unsaved. "
      + (reason ?? "The file could not be opened.")
  }

  private func finishOpen(layer: GeoFileLayer, fitsPins: Bool, origin: LoadOrigin) {
    opening = nil
    fileNoticeOrigin = origin
    filePins = layer.pins
    shownRevision = revision
    movesByRevision.removeAll()
    shownRange = layer.pins.count...layer.pins.count
    fileNotices = layer.notices(limit: limits.maxPoints)
    count(layer)

    if layer.pins.isEmpty && layer.skippedShapes == 0 && layer.invalidCoordinates == 0 {
      fileNotices.append("The file has no points to show.")
    }

    let accent = fileAccent

    record.fileAccent = accent.rawValue
    showFilePins(moving: nil)

    if fitsPins, let region = GeoRegion.fitting(layer.pins.map(\.coordinate)) {
      record.region = region
      builtContent?.show(region: region)
    }

    refresh()
  }

  static let changedOnDiskNotice =
    "The file changed on disk. Saving asks before it overwrites the change."

  /// The origin of a notice. The changed-on-disk notice follows what set the flag. Every other
  /// notice comes from the load or edit that produced the file notices.
  private func origin(of notice: AppletNotice) -> LoadOrigin {
    notice.key == Self.changedOnDiskNotice ? changedOnDiskOrigin : fileNoticeOrigin
  }

  /// The notices about the file shown now. What a read left out is a warning. A file that did not
  /// open is a warning too. A file found at a new path is info. They go to the status bar, except
  /// a failure that leaves the pane empty. The pane says that one, so it goes to the history only.
  var statusNotices: [AppletNotice] {
    var notices = fileNotices.map { AppletNotice(.warning, $0) }

    if let fileFailure {
      notices.insert(
        AppletNotice(.warning, fileFailure, delivery: paneSaysFailure ? .historyOnly : .message),
        at: 0)
    }

    if let resolvedNotice { notices.append(AppletNotice(.info, resolvedNotice)) }

    // The box under the map says it and offers Reload.
    if let watchGivenUp {
      notices.append(AppletNotice(.warning, watchGivenUp, delivery: .historyOnly))
    }

    // A kept map's notice says why the file was not read, which covers the change.
    if let keptReason {
      notices.append(AppletNotice(.warning, keptReason, key: "kept-map-\(keptCount)"))
    } else if changedOnDisk {
      notices.append(AppletNotice(.warning, Self.changedOnDiskNotice))
    }

    if let readRefusal {
      notices.append(
        AppletNotice(
          .warning,
          "The map cannot read the pins as edited, so edits and Save are off. "
            + "Choose Go Back to the Last Readable Map in the Map menu to continue. "
            + "The reader said: \(readRefusal)",
          key: "read-refusal-\(refusalCount)"))
    }

    return notices
  }

  /// Keeps why the map's tiles fail to load, for a segment while they do. MapKit can report one
  /// outage many times, so only the first report of an outage goes to the status bar. The next
  /// successful load ends the outage.
  private func tilesChanged(_ failure: String?) {
    guard failure != tileFailure else { return }

    if let failure, tileFailure == nil {
      post(AppletNotice(.warning, failure))
    }

    tileFailure = failure
    refresh()
  }

  /// True when the file failed and nothing else is on the map: its tiles do not load and no pin
  /// shows. The status bar then keeps the failure in its history only, since the tab says it.
  private var paneIsEmpty: Bool {
    fileFailure != nil && tileFailure != nil && filePins.isEmpty
  }

  /// True when the pane says why the file failed. It does for an empty pane, and wherever it offers
  /// Try Again, since a map with nothing on it reads as an empty file.
  private var paneSaysFailure: Bool { paneIsEmpty || canTryAgain }

  /// Keeps what a read of the file left out, for the status bar's segment.
  private func count(_ layer: GeoFileLayer) {
    hiddenFromFile = layer.skippedShapes + layer.invalidCoordinates
    fileTruncated = layer.truncated
  }

  /// The file layer's default accent: the stored one while it names an accent, else the first of
  /// the fixed order. The layer keeps it for the pane's life, even after a clear.
  var fileAccent: ThemeToken {
    PinAccents.validated(record.fileAccent) ?? PinAccents.layerDefault(at: 0)
  }

  /// The pins the file layer shows now.
  var filePinsShown: [GeoPin] { filePins }

  /// True when the file layer holds pins or names a file, which is when Clear File Pins has work.
  var canClearFile: Bool { record.path != nil || !filePins.isEmpty || fileFailure != nil }

  /// Removes the file layer's pins and forgets the file, so a relaunch does not bring them back.
  /// The layer keeps its default accent. Unsaved edits are asked about first, since the clear
  /// cannot be undone.
  func clearFile() {
    guard hasUnsavedWork || isSaving else {
      clearFileNow()
      return
    }

    let lifetime = beginQuestion()

    asking = Task { [weak self] in
      guard let self else { return }

      defer { asking = nil }

      let discards = await mayDiscard(
        lifetime: lifetime,
        detail: "Clearing the file's pins also drops the pins you have not saved.",
        confirmTitle: "Discard and Clear")

      guard discards else { return }

      clearFileNow()
    }
  }

  /// Waits for any save under way, then asks to discard the edits it left. True when they may go.
  private func mayDiscard(
    lifetime: LinkLifetime, detail: String, confirmTitle: String
  ) async -> Bool {
    while true {
      guard await waitOutSaves(lifetime: lifetime) else { return false }
      guard hasUnsavedWork else { return true }

      let asked = edits
      let request = AppletConfirmation(
        title: "Discard your changes to \u{201C}\(displayName)\u{201D}?",
        detail: detail, confirmTitle: confirmTitle, cancelTitle: "Cancel")

      guard await confirmSettling(request, lifetime: lifetime), !closed else { return false }

      if asked == edits, !isSaving { return true }
    }
  }

  private func clearFileNow() {
    supersedeAside()
    withdrawFileLookups()
    unsavedFromUndo = nil
    opening?.cancel()
    opening = nil
    openGeneration += 1
    restoreWaitsForStart = false
    owesCheck = false
    forgetRefusals()
    resolvedNotice = nil
    fileFailure = nil
    unansweredFitsPins = nil
    fileNotices = []
    hiddenFromFile = 0
    fileTruncated = false
    filePins = []
    shownRevision = nil
    record.path = nil
    record.bookmark = nil
    builtContent?.removePins(layer: .file)
    forgetDocument()

    refresh()
  }

  // MARK: Lifecycle

  /// Reads a restored tab's file, once. The pane calls it for the tab it shows, and again when the
  /// tab is first selected, with the origin the pane started with.
  func start(origin: StartOrigin) {
    guard restoreWaitsForStart, let path = record.path else { return }

    restoreWaitsForStart = false
    open(path: path, bookmark: record.bookmark, fitsPins: false, origin: origin.loadOrigin)
  }

  /// Ends the tab's work and its hold on memory. Its loads, its watcher, its listings, and its undo
  /// history go. A closed tab asks nothing and reports nothing, except that a write already under
  /// way still says when it fails, and a stopped one that landed says so.
  func shutDown() {
    closed = true

    // Nobody sees the map of a closed tab, so its saves say nothing over it from now on.
    for run in runs { run.endWait() }

    defer {
      resumeSettleWaiters()
      resumeSaveWaiters()
    }

    listings.endAll(because: "the tab closed")
    withdrawFileLookups()
    checkingDisk?.cancel()
    endQuestion()
    aside?.cancel()
    openingFile = nil
    opening?.cancel()
    opening = nil
    editing?.cancel()
    editing = nil
    unwatch()

    for run in runs { run.read?.cancel() }

    guard let view = builtContent else {
      undoManager.removeAllActions()
      places.cancel()

      return
    }

    view.closeEditor()
    undoManager.removeAllActions()
    view.onRegionSettled = nil
    view.onTilesChanged = nil
    view.onMapClicked = nil
    view.onPinSelected = nil
    view.onDrop = nil
    view.onRegionShown = nil
    view.onPlacePicked = nil
    view.hidePlaceSearch()
    places.cancel()
    view.stopObserving()
    view.mapView.delegate = nil
  }

  /// The callers waiting for the tab to have no load and no read in flight.
  private var settleWaiters: [CheckedContinuation<Void, Never>] = []

  /// True while the tab opens a file, holds one beside the shown file, or reads the document's pins
  /// back.
  var isBusy: Bool { opening != nil || openingFile != nil || editing != nil }

  /// Returns once the tab has no load and no read in flight. A tab already at rest returns at once,
  /// and a tab that closes releases its waiters. Callers wait on this instead of polling.
  func untilSettled() async {
    guard isBusy, !closed else { return }

    await withCheckedContinuation { settleWaiters.append($0) }
  }

  func resumeSettleWaiters() {
    guard !isBusy || closed else { return }

    let waiting = settleWaiters

    settleWaiters = []

    for waiter in waiting { waiter.resume() }
  }

  /// Starts a restored tab's read when it has not started, and returns once the pins the tab holds
  /// are the file's and its own edits. Save and the close question need the pins, so a tab brought
  /// back with unsaved pins reads before it saves them.
  func loadForSave(origin: StartOrigin) async {
    start(origin: origin)

    // The load settles before the edits it restores begin their read, so a wake can find work again.
    while isBusy, !closed { await untilSettled() }
  }

  /// A new generation of control ends every grant, so no listing outlives it.
  func controlGenerationChanged() {
    listings.endAll(because: "the pane's control changed, so the listing ended")
  }

  func focus() {
    content.window?.makeFirstResponder(content.mapView)
  }

  func apply(_ palette: ThemePalette) {
    builtContent?.apply(palette)
  }

  // MARK: Display

  /// What the tab's body says in place of the map's content: the wait while a file opens, or why the
  /// file did not open when nothing else is on the map. Every other notice goes to the status bar
  /// once, and stays in its history.
  var explanationLines: [String] {
    var lines: [String] = []

    if paneSaysFailure, let fileFailure { lines.append(fileFailure) }

    if opening != nil {
      lines.append(pane?.sources.reads.openingText(of: record.path) ?? "Opening\u{2026}")
    }

    if let watchGivenUp { lines.append(watchGivenUp) }

    return lines
  }

  /// Draws the words once more for an open whose drive a link may still hide from them.
  private func redrawOpeningWords() {
    var opens: [String] = []

    if opening != nil, let path = record.path { opens.append(path) }

    if let openingFile { opens.append(openingFile.path) }

    guard !opens.isEmpty, let reads = pane?.sources.reads else { return openingRedraw.end() }

    openingRedraw.after(opens, in: reads) { [weak self] in self?.refresh() }
  }

  func refresh() {
    guard !closed else { return }

    // The bar of a refused save is about edits, and goes with them.
    if !isDirty { saveRefusal = nil }

    redrawOpeningWords()

    var newSegments = [AppletSegment(symbolName: "map", text: Self.name(of: record.style))]

    if let openingFile {
      let drive = pane?.sources.reads.driveName(of: openingFile.path)

      newSegments.append(.opening(openingFile, drive: drive))
    }

    if isDirty {
      newSegments.append(AppletSegment(symbolName: "pencil", text: "Edited"))
    }

    if !filePins.isEmpty {
      newSegments.append(
        AppletSegment(
          symbolName: "mappin",
          text: filePins.count == 1 ? "1 pin" : "\(filePins.count.formatted()) pins"))
    }

    if fileTruncated {
      newSegments.append(
        AppletSegment(symbolName: "eye.slash", text: "Some points hidden", style: .warning))
    } else if hiddenFromFile > 0 {
      newSegments.append(
        AppletSegment(symbolName: "eye.slash", text: "\(hiddenFromFile.formatted()) hidden"))
    }

    if changedOnDisk {
      newSegments.append(
        AppletSegment(
          symbolName: "exclamationmark.triangle", text: "Changed on disk", style: .warning))
    }

    if readRefusal != nil {
      newSegments.append(
        AppletSegment(
          symbolName: "exclamationmark.triangle", text: "Edits not readable", style: .warning))
    }

    if fileFailure != nil {
      newSegments.append(
        AppletSegment(
          symbolName: "exclamationmark.triangle", text: "File not opened", style: .warning))
    }

    if watchGivenUp != nil {
      newSegments.append(
        AppletSegment(
          symbolName: "exclamationmark.triangle", text: "Not following changes", style: .warning))
    }

    if tileFailure != nil {
      newSegments.append(
        AppletSegment(symbolName: "wifi.exclamationmark", text: "Map not loading", style: .warning))
    }

    segments = newSegments

    builtContent?.show(explanation: explanationLines)
    builtContent?.offerTryAgain(canTryAgain)
    builtContent?.offerReload(canFollowAgain && !canTryAgain)
    builtContent?.show(notice: noticeText, refusal: refusals)

    for notice in posted.unposted(statusNotices) {
      pane?.post(notice, origin: origin(of: notice), from: self)
    }

    builtContent?.setAccessibilityValue(accessibilitySummary())

    title = displayName + (isDirty ? " \u{2014} Edited" : "")

    pane?.tabDidRefresh(self)
    resumeSettleWaiters()
  }

  private static func name(of style: MapStyle) -> String {
    switch style {
    case .standard: return "Standard"
    case .satellite: return "Satellite"
    case .hybrid: return "Hybrid"
    }
  }

  /// The style and the center of the saved region, to two places. A UI test and an assistive tool
  /// read it, since the map view itself says little.
  private func accessibilitySummary() -> String {
    var text = record.style.rawValue

    if let center = record.region?.center {
      text += String(format: " %.2f,%.2f", center.latitude, center.longitude)
    }

    if !filePins.isEmpty { text += " pins=\(filePins.count)" }

    if isDirty { text += " edited" }

    return text
  }
}

// MARK: - Editing

/// Unsaved pins a closed pane carried in its description's undo-only part.
struct UnsavedPins: Codable, Equatable, Sendable {
  let document: Data
  let base: Data?
  let path: String?
}

/// What Save does when the file changed on disk after the map read it.
enum SaveConflictChoice: Equatable {
  /// Write the edits over the change on disk.
  case overwrite

  /// Write the edits to a new file instead.
  case saveAs

  /// Drop the edits and show the file as it is on disk.
  case revert

  case cancel
}

extension MapTab {
  nonisolated static let unsavedKey = "unsavedDocument"

  /// True when the pins differ from the file on disk, when a tab with no file holds pins, or when
  /// the map is a kept one.
  var isDirty: Bool { document != nil && (document != savedDocument || isKept) }

  /// The file's name, or what an unsaved map is called.
  var displayName: String {
    if let path = record.path { return (path as NSString).lastPathComponent }

    return document == nil ? "Map" : "Untitled"
  }

  /// True when closing the tab would lose pins. A reopened tab holds the pins it was closed with
  /// until its file is read, and they are unsaved work in the meantime, so the question about a
  /// close lists the tab without reading its file.
  var hasUnsavedWork: Bool { isDirty || unsavedFromUndo != nil }

  /// What the tab holds that a close would lose, as a close question lists it.
  var unsavedWork: AppletUnsavedWork? {
    hasUnsavedWork ? AppletUnsavedWork(label: displayName, tab: id, edit: edits) : nil
  }

  /// The tab's save under way, as a wait lists it.
  var saveUnderWay: AppletUnsavedWork? {
    isSaving ? AppletUnsavedWork(label: displayName, tab: id, edit: edits) : nil
  }

  /// Why the tab takes no edit now, or nil when it does.
  enum EditBlock: Equatable {
    /// A file opens or reloads, which leaves the document unsettled. So does a restored tab that
    /// has not started, since its first read drops whatever the document holds.
    case opening

    /// The reader refuses the document. It takes no further edit until Go Back or an undo brings
    /// back one it accepts. A read of an earlier edit never makes an edit wait.
    case unreadable
  }

  var editBlock: EditBlock? {
    if opening != nil || restoreWaitsForStart { return .opening }

    return readRefusal == nil ? nil : .unreadable
  }

  /// True when the pane takes an edit now.
  var canEdit: Bool { editBlock == nil }

  /// True when Go Back to the Last Readable Map has work: the latest read refused the document.
  var canGoBack: Bool { readRefusal != nil }

  // MARK: Edits

  func addPin(at coordinate: GeoCoordinate) {
    let pin = GeoPin(
      id: "", coordinate: coordinate, label: GeoFileLayerBuilder.coordinateText(coordinate))

    apply(.add(pin), named: "Add Pin")
  }

  /// Adds a pin at the center of the map, for the pin list's Add Pin.
  func addPinAtCenter() {
    let center = content.mapView.centerCoordinate

    addPin(at: GeoCoordinate(latitude: center.latitude, longitude: center.longitude))
  }

  func update(_ old: GeoPin, to new: GeoPin) {
    guard old != new else { return }

    apply(
      .update(old: old, new: new), named: old.coordinate != new.coordinate ? "Move Pin" : "Edit Pin"
    )
  }

  func remove(_ pin: GeoPin) {
    apply(.remove(pin), named: "Remove Pin")
  }

  /// Removes the pin selected on the map.
  func removeSelectedPin() {
    guard let pin = content.selectedFilePin?.pin else { return }

    remove(pin)
  }

  /// Opens the editor for the pin selected on the map.
  func editSelectedPin() {
    guard let pin = content.selectedFilePin else { return }

    content.showEditor(for: pin)
  }

  var hasSelectedPin: Bool { builtContent?.selectedFilePin != nil }

  /// Why an edit left the document as it was.
  enum EditRefusal: Error, Equatable {
    case blocked(EditBlock)
    case pastTheBound(Int)
    case patch(PinEditError)
  }

  /// The edit the pane made, or the nothing it made when the edit changed no byte.
  struct EditOutcome: Equatable {
    let patch: GeoJSONPatcher.Outcome

    /// False when the edit changed nothing, so no undo step and no unsaved mark came of it.
    let changedDocument: Bool
  }

  /// Patches the current bytes at once, for the user's edit and a program's alike.
  ///
  /// Four cases leave the document as it is. The pane takes no edit now. The edit names a pin the
  /// file no longer holds that way. The result would pass the byte bound. The edit changes no
  /// byte, which registers no undo step.
  func applyEdit(_ edit: PinEdit, named action: String) -> Result<EditOutcome, EditRefusal> {
    applyEdit(edit) { _ in action }
  }

  /// Like `applyEdit(_:named:)`, for an edit whose undo step is named by what it did.
  func applyEdit(_ edit: PinEdit, naming name: (GeoJSONPatcher.Outcome) -> String) -> Result<
    EditOutcome, EditRefusal
  > {
    if let block = editBlock { return .failure(.blocked(block)) }

    let current = document ?? GeoJSONPatcher.emptyDocument
    let outcome: GeoJSONPatcher.Outcome

    do {
      outcome = try GeoJSONPatcher.perform(
        edit, on: current, shownLimit: limits.maxPoints, knownShown: shownRange)
    } catch let error as PinEditError {
      return .failure(.patch(error))
    } catch {
      return .failure(.patch(.unreadable(JSONSpanError(offset: 0, reason: "\(error)"))))
    }

    guard outcome.data.count <= limits.maxBytes else {
      return .failure(.pastTheBound(limits.maxBytes))
    }

    guard outcome.data != current else {
      return .success(EditOutcome(patch: outcome, changedDocument: false))
    }

    let before = shownRange

    replaceDocument(
      with: outcome.data, registeringUndo: true, actionName: name(outcome),
      addsPins: outcome.added > 0, moves: outcome.moves)

    shownRange = before.map {
      max(0, $0.lowerBound - outcome.removed)...($0.upperBound + outcome.added)
    }

    return .success(EditOutcome(patch: outcome, changedDocument: true))
  }

  func post(_ notice: AppletNotice, origin: LoadOrigin = .user) {
    pane?.post(notice, origin: origin, from: self)
  }

  /// What a close keeps of the tab for Reopen: its record, and the pins it holds that its file does
  /// not. A tab that has not read its file yet keeps the pins it was brought back with.
  var closedRecord: MapClosedRecord {
    guard isDirty, let document else {
      return MapClosedRecord(record: record, unsaved: unsavedFromUndo)
    }

    return MapClosedRecord(
      record: record,
      unsaved: UnsavedPins(document: document, base: savedDocument, path: record.path))
  }

  /// Says something that has no load behind it. The pane delivers it and names the file when this
  /// tab is hidden, so the status line says which map it is about.
  func alert(_ level: StatusLevel, _ text: String) {
    pane?.post(AppletNotice(level, text), origin: .user, from: self)
  }

  /// The user's edit. A refusal beeps when the tab or the pin has moved on, and says why.
  func apply(_ edit: PinEdit, named action: String) {
    switch applyEdit(edit, named: action) {
    case .success:
      return

    case .failure(.blocked):
      NSSound.beep()
      showFilePins()

    case .failure(.pastTheBound(let limit)):
      NSSound.beep()
      showFilePins()
      alert(.warning, Self.pastTheBound(limit))

    case .failure(.patch(let error)):
      if case .notFound = error { NSSound.beep() }

      showFilePins()
      alert(.warning, error.errorDescription ?? error.localizedDescription)
    }
  }

  static func pastTheLimit(_ limit: Int) -> String {
    "The pin is in the file, past the map's \(limit.formatted())-point limit, so it does not show."
  }

  static func pastTheBound(_ limit: Int) -> String {
    let cap = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)

    return "That edit would make the map larger than the \(cap) it reads, so it was not made."
  }

  /// Makes `next` the document and reads its pins off the main thread. Undo puts back the document
  /// as it was, and redo puts back `next`, through this same path.
  ///
  /// A read that refuses the new document takes nothing back. The map keeps the last bytes a read
  /// accepted, outside the undo stack, and Go Back returns to them.
  ///
  /// `moves` says where an edit left each pin, so the selected pin stays selected at its new place.
  /// Undo and redo walk the same moves backwards and forwards. With no moves, nothing says which
  /// pin is which in `next`, and the read that shows it selects none.
  func replaceDocument(
    with next: Data?, registeringUndo: Bool, actionName: String = "", origin: LoadOrigin = .user,
    addsPins: Bool = false, moves: PinMoves? = nil
  ) {
    let previous = document

    if registeringUndo {
      let opensGroup = !undoManager.isUndoing && !undoManager.isRedoing

      if opensGroup { undoManager.beginUndoGrouping() }

      undoManager.registerUndo(withTarget: self) { applet in
        applet.replaceDocument(
          with: previous, registeringUndo: true, actionName: actionName, moves: moves?.inverse)
      }
      undoManager.setActionName(actionName)

      if opensGroup { undoManager.endUndoGrouping() }
    }

    document = next
    shownRange = nil
    revision += 1
    movesByRevision[revision] = moves
    readOrigin = origin

    if registeringUndo { edits += 1 }

    if addsPins { announcesTruncation = true }

    scheduleRead()
    refresh()
  }

  /// Starts the one task that reads the document's pins, unless it already runs. It reads the
  /// newest bytes each time round, so a burst of edits costs one read.
  private func scheduleRead() {
    guard editing == nil else { return }

    let epoch = readEpoch

    editing = Task { [weak self] in
      await self?.readUntilCurrent(epoch: epoch)
    }
  }

  private func readUntilCurrent(epoch: Int) async {
    while !closed, epoch == readEpoch {
      let revision = revision
      let bytes = document ?? GeoJSONPatcher.emptyDocument
      let read = startRead(of: bytes, revision: revision)

      inFlight = InFlightRead(revision: revision, read: read)

      let outcome = await read.value

      guard !closed, epoch == readEpoch else { return }

      inFlight = nil
      finishRead(outcome, of: bytes, revision: revision)

      if revision == self.revision { break }
    }

    if epoch == readEpoch {
      editing = nil
      resumeSettleWaiters()
    }
  }

  /// Reads `bytes` off the main thread, and finds which features the patcher can change.
  private func startRead(of bytes: Data, revision: Int) -> Task<ReadOutcome, Never> {
    let path = record.path ?? "Untitled"
    let reader = readLayer
    let limits = self.limits

    return Task { await Self.readBack(bytes, path: path, limits: limits, using: reader) }
  }

  @concurrent
  private static func readBack(
    _ bytes: Data, path: String, limits: GeoJSONLimits,
    using reader: (@Sendable (Data, String) async -> Result<GeoFileLayer, GeoJSONFileError>)?
  ) async -> ReadOutcome {
    let result: Result<GeoFileLayer, GeoJSONFileError>

    if let reader {
      result = await reader(bytes, path)
    } else {
      result = await GeoJSONFileReader.layer(of: bytes, path: path, limits: limits)
    }

    guard case .success = result else { return ReadOutcome(result: result, index: .empty) }

    return ReadOutcome(result: result, index: GeoJSONPatcher.addressIndex(in: bytes))
  }

  @concurrent
  static func addressIndex(of bytes: Data) async -> PinAddressIndex {
    GeoJSONPatcher.addressIndex(in: bytes)
  }

  /// Takes a read's verdict. Only a read of the latest bytes redraws the map or refuses the
  /// document, since a read of older bytes describes a document the pane has moved past. Bytes a
  /// read accepts are kept as the last readable ones when they are newer than those kept.
  private func finishRead(_ outcome: ReadOutcome, of bytes: Data, revision: Int) {
    let isLatest = revision == self.revision

    switch outcome.result {
    case .failure(let error):
      if isLatest {
        refuse(error.errorDescription ?? "the file could not be read back")
      }

    case .success(let layer):
      keepAccepted(bytes, revision: revision)

      guard isLatest else { return }

      let moves = movesSinceShown(to: revision)

      readRefusal = nil
      fileNoticeOrigin = readOrigin
      filePins = layer.pins
      shownRevision = revision
      movesByRevision.removeAll()
      shownRange = layer.pins.count...layer.pins.count
      fileNotices = layer.notices(limit: limits.maxPoints)
      count(layer)
      addressIndex = outcome.index
      showFilePins(moving: moves)

      if announcesTruncation, layer.truncated {
        alert(.warning, Self.pastTheLimit(limits.maxPoints))
      }

      announcesTruncation = false
    }

    refresh()
  }

  /// Where the edits since the pins the map shows left each pin, up to `revision`. Nil when one of
  /// those revisions has no moves, or the map shows no pins of the document.
  private func movesSinceShown(to revision: Int) -> PinMoves? {
    guard let shown = shownRevision, shown <= revision else { return nil }

    var moves = PinMoves.none

    for step in (shown + 1)..<(revision + 1) {
      guard let next = movesByRevision[step] else { return nil }

      moves = moves.then(next)
    }

    return moves
  }

  private func keepAccepted(_ bytes: Data, revision: Int) {
    guard revision > (accepted?.revision ?? -1) else { return }

    accepted = AcceptedBytes(bytes: bytes, revision: revision)
  }

  private func refuse(_ reason: String) {
    guard readRefusal != reason else { return }

    if readRefusal == nil { refusalCount += 1 }

    readRefusal = reason
  }

  /// Puts back the last bytes a read accepted, as one undo step. They count as accepted, so edits
  /// open again at once, and the read that follows draws them.
  func goBackToLastReadableMap() {
    guard canGoBack else { return }

    let target = accepted?.bytes
    replaceDocument(
      with: target, registeringUndo: true, actionName: "Go Back to the Last Readable Map")

    readRefusal = nil
    accepted = AcceptedBytes(bytes: target, revision: revision)
    refresh()
  }

  /// Drops the document and its undo stack, as when another file loads. What the document was read
  /// from goes with it, so the tab never asks again for a file it no longer shows.
  private func forgetDocument() {
    currentSource = nil
    saveGate.fileChanged()
    listings.endAll(because: "the map's file changed, so the listing ended")
    editing?.cancel()
    editing = nil
    inFlight = nil
    readEpoch += 1
    revision += 1
    shownRevision = nil
    movesByRevision.removeAll()
    document = nil
    shownRange = 0...0
    savedDocument = nil
    accepted = nil
    readRefusal = nil
    announcesTruncation = false
    changedOnDisk = false
    isKept = false
    keptReason = nil
    unwatch()
    undoManager.removeAllActions()
  }

  // MARK: Saving

  var canSave: Bool { isDirty || (document != nil && record.path == nil) }

  var isSaving: Bool { !runs.isEmpty }

  /// The work of each save under way. A test takes it before a stop, to wait for a write that
  /// ends after its save did.
  var saveWork: [Task<Void, Never>] { runs.compactMap(\.work) }

  /// Writes the edits to the file. A pane with no file asks where. A file changed on disk since
  /// the map read it asks before it is overwritten, and asks again for as long as it keeps
  /// changing, since an answer covers only the file the question was about. A file removed since
  /// then asks before it is written again. Returns true when the edits are on disk.
  @discardableResult
  func save() async -> Bool {
    watcher?.asked(atOnce: true)

    if let running = runningSave { return await running.value() }

    return await runSave(isSaveAs: false) { await $0.performSave($1) }
  }

  /// Writes the pins to a new file the user names, and makes it the pane's file.
  @discardableResult
  func saveAs() async -> Bool {
    await runSave(isSaveAs: true) { await $0.performSaveAs($1) }
  }

  /// Saves for a close or a quit. A tab that holds pins it was brought back with reads its file
  /// first, so the pins are the ones it saves. The save is under way from the read on.
  func saveForClose(origin: StartOrigin) async -> Bool {
    if let running = runningSave { return await running.value() }

    return await runSave(isSaveAs: false) { tab, run in
      let dropped = tab.restoredPinsDropped
      let route = tab.pane?.host?.outcomeRoute()

      await tab.loadForSave(origin: origin)

      // A tab that closed during the read wrote nothing. A quit that went on as if it had saved
      // would lose the pins its closed record carries.
      guard !tab.closed else {
        guard tab.hasUnsavedWork else { return true }

        // A save the user stopped is one they were already asked about.
        if !run.ticket.isStopped { tab.reportClosedUnsaved(through: route) }

        return false
      }

      guard !run.ticket.isStopped, dropped == tab.restoredPinsDropped else { return false }

      return await tab.performSave(run)
    }
  }

  private var runningSave: MapSaveRun? { runs.first { !$0.isSaveAs } }

  /// Starts a save. It runs up to its first wait before this waits for it, so it counts as under
  /// way for whoever looks next.
  private func runSave(
    isSaveAs: Bool, _ body: @escaping @MainActor (MapTab, MapSaveRun) async -> Bool
  ) async -> Bool {
    let run = MapSaveRun(gate: saveGate, isSaveAs: isSaveAs)

    runs.append(run)
    savesStarted += 1
    pane?.savesDidChange()

    run.work = Task.immediate { [self] in
      let saved = await body(self, run)

      finish(run, saved: saved)
    }

    return await run.value()
  }

  private func finish(_ run: MapSaveRun, saved: Bool) {
    guard let index = runs.firstIndex(where: { $0 === run }) else { return }

    runs.remove(at: index)
    run.end(saved)
    resumeSaveWaiters()
    pane?.savesDidChange()

    if saved, saveRefusal != nil {
      saveRefusal = nil
      refresh()
    }

    if owesCheck { fileChangedOnDisk() }
  }

  /// A Save As gave the tab another file, so a save of the old one can write nothing. It ends here,
  /// since a later Save would otherwise join it and write nothing either.
  private func endSavesLeftBehind(by saveAs: MapSaveRun) {
    let left = runs.filter { $0 !== saveAs && !$0.isSaveAs }

    guard !left.isEmpty else { return }

    runs.removeAll { run in left.contains { $0 === run } }

    for run in left {
      run.overtakenBy = displayName
      run.ticket.stop()
      run.read?.cancel()
      run.work?.cancel()

      // Pins a closed tab carried that still wait for their file are not on disk.
      run.end(!hasUnsavedWork)
    }

    resumeSaveWaiters()
    pane?.savesDidChange()
  }

  /// Stops every save the tab has under way, and ends each at once. None of them replaces the file
  /// from now on, and one already replacing it may still land.
  func stopSaves() {
    guard isSaving else { return }

    let stopping = runs

    runs = []
    savesStopped += 1

    for run in stopping {
      run.ticket.stop()
      run.read?.cancel()
      run.work?.cancel()
      run.end(false)
    }

    resumeSaveWaiters()
    pane?.savesDidChange()
  }

  /// Returns once the tab has no save under way, or has closed.
  func untilSaveEnds() async {
    guard isSaving, !closed else { return }

    await withCheckedContinuation { saveWaiters.append($0) }
  }

  private func resumeSaveWaiters() {
    guard !isSaving || closed else { return }

    let waiting = saveWaiters

    saveWaiters = []

    for waiter in waiting { waiter.resume() }
  }

  /// Waits for the saves under way, offering to stop them, ahead of a question about discarding the
  /// edits. False when the user cancelled, or the question moved on.
  private func waitOutSaves(lifetime: LinkLifetime) async -> Bool {
    while isSaving {
      guard !closed, let pane else { return false }

      let answer = await pane.awaitSaves(
        of: [self],
        detail: "Stop Saving cancels the write before it replaces the file. Your edits then stay "
          + "unsaved.",
        stopTitle: "Stop Saving", lifetime: lifetime)

      switch answer {
      case .ended, .changed: break
      case .stop: stopSaves()
      case .cancel: return false
      }
    }

    return !closed && !lifetime.hasEnded
  }

  private func performSave(_ run: MapSaveRun) async -> Bool {
    run.ticket.restart()

    guard let path = record.path else { return await performSaveAs(run) }

    // Pins a closed tab carried that are not the map yet are not on disk.
    guard let document else { return unsavedFromUndo == nil }

    let revision = revision

    guard await readAccepts(document, revision: revision) else { return false }
    guard !run.ticket.isStopped else { return false }

    let generation = openGeneration

    // Each turn reads the file, asks about it when it is not what the map last saved or cannot be
    // read, and writes over exactly what it read. A write that finds something else there takes
    // another turn.
    //
    // A refused write is owed to the user until a question about it is answered. A tab that closes
    // first has nowhere left to ask, and says it instead.
    var refused: RefusedWrite?

    while true {
      sayWait(on: path, for: run)

      let answer = await readBeforeSave(path, for: run)
      let target: (url: URL, expected: FileReplacement.Expected)?
      var onDisk: Data?

      switch answer {
      case .bytes(let bytes, let url):
        target = (url, .bytes(bytes))
        onDisk = bytes
      case .missing, .unreadable:
        target = await Self.unreadTarget(at: path)
      case .unchecked, .withdrawn:
        target = nil
      }

      let name = (target?.url ?? URL(fileURLWithPath: path, isDirectory: false)).lastPathComponent

      // A stopped save ends here in silence, as does one whose tab closed with nothing refused. A
      // tab that moved to another file meanwhile, or read its own again, is not written, and it
      // says so.
      guard !run.ticket.isStopped else { return false }
      guard !closed else {
        reportUnasked(refused)
        return false
      }

      guard generation == openGeneration, path == record.path else {
        alert(.warning, Self.notSaved(name))
        return false
      }

      // A file that could not be checked may hold a change nobody has seen, so nothing is asked
      // and nothing is written.
      guard let (url, expected) = target else {
        if case .unchecked(let reason) = answer { refuseSave(name, because: reason) }

        return false
      }

      // The file could be checked, so whatever stops this save now speaks for itself.
      if saveRefusal != nil {
        saveRefusal = nil
        refresh()
      }

      // A file that is there and does not read may be one the map never read, which has no saved
      // bytes to differ from.
      var isUnread = false
      var isFolder = false

      if case .unreadable(let stamp) = expected {
        isUnread = true
        isFolder = stamp.isFolder
      }

      // No answer lets a write take a folder's place, so nothing is asked. The write says why.
      if isFolder {
        isKept = true
        refresh()
      } else if onDisk != savedDocument || isUnread {
        // Some drives report no change, so a save may be what finds it.
        if onDisk != document {
          isKept = true
          refresh()
        }

        guard let pane else { return false }

        pane.select(self)

        // Nothing at the name is a removed file, with nothing to revert to. A file that is there
        // and cannot be read is a changed one.
        let resolve = expected == .nothing ? pane.resolveRemoved : pane.resolveConflict
        let choice = await prompting(run) { await resolve(self.displayName, pane.window) }

        guard !run.ticket.isStopped else { return false }

        if closed, let refused {
          reportUnasked(refused)
          return false
        }

        refused = nil

        switch choice {
        case .overwrite: break
        case .saveAs: return await performSaveAs(run)
        case .revert:
          revert()
          return false
        case .cancel: return false
        }
      }

      switch await write(document, to: url, over: expected, recordingFor: path, run: run) {
      case .saved: return true
      case .failed: return false
      case .targetChanged(let write): refused = write
      }
    }
  }

  /// The read a save makes before it writes. A stop or a close withdraws it.
  private func readBeforeSave(_ path: String, for run: MapSaveRun) async -> MapOnDisk {
    let reading = Task.immediate { [weak self] in
      await self?.readDisk(path, as: .beforeSave) ?? .withdrawn
    }

    run.read = reading
    defer { run.read = nil }

    return await reading.value
  }

  /// Where a save writes when the read gave no bytes, and what it may replace there. No bytes stand
  /// for a missing file and for one that cannot be read, so the file is looked at again to tell
  /// them apart. The links are followed off Swift's threads, since the drive may stop answering.
  private static func unreadTarget(at path: String) async
    -> (url: URL, expected: FileReplacement.Expected)
  {
    let url: URL = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          returning: URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath())
      }
    }

    guard case .file(let stamp) = await FileReplacement.seen(at: url) else {
      return (url, .nothing)
    }

    return (url, .unreadable(stamp))
  }

  /// A closed tab's save goes on with no words, since nothing is left to show them.
  private func sayWait(on path: String, for run: MapSaveRun) {
    if !closed { run.waits { waitingOnDrive(path) } }
  }

  private func performSaveAs(_ run: MapSaveRun) async -> Bool {
    guard let pane else { return false }

    let suggested = record.path == nil ? "Pins.geojson" : displayName

    guard !waitingForSaveFolder else { return false }

    run.waitsForFolder = true

    let start = await pane.directoryResolver.panelStart(for: currentDirectory, wait: pane.panelWait)

    guard !run.ticket.isStopped else { return false }

    run.waitsForFolder = false

    guard !closed else { return false }

    let folder: String

    switch start {
    case .folder(let directory):
      folder = directory.path

    case .home(let home, let why):
      folder = home.path

      if let notice = OpenPanelRequest.notice(for: why) {
        post(AppletNotice(.info, notice))
      }
    }

    pane.select(self)

    let request = SavePanelRequest(
      suggestedName: suggested, folder: folder, message: "Save \u{201C}\(displayName)\u{201D}",
      contentTypes: [UTType("public.geojson") ?? .json])

    let chosen = await prompting(run) { await pane.chooseSaveLocation(request, pane.window) }

    guard !run.ticket.isStopped, let url = chosen else { return false }

    // The panel's Replace question covered the file that is there now, and no later one.
    sayWait(on: url.path, for: run)

    var expected = await seenFile(url)

    guard !run.ticket.isStopped else { return false }

    let captured = document
    let revision = revision
    let bytes = captured ?? GeoJSONPatcher.emptyDocument

    guard await readAccepts(captured, revision: revision, for: run) else { return false }
    guard !run.ticket.isStopped else { return false }

    writing: while true {
      let refused: RefusedWrite

      switch await write(bytes, to: url, over: expected, recordingFor: nil, run: run) {
      case .saved: break writing
      case .failed: return false
      case .targetChanged(let write): refused = write
      }

      sayWait(on: url.path, for: run)
      expected = await seenFile(url)

      guard !run.ticket.isStopped else { return false }
      guard !closed else {
        reportUnasked(refused)
        return false
      }

      guard run.ticket.isCurrent else {
        alert(.warning, Self.notSaved(url.lastPathComponent))
        return false
      }

      // A file that has gone again leaves nothing to ask about.
      guard expected != .nothing else { continue }

      pane.select(self)

      let choice = await prompting(run) {
        await pane.resolveTaken(url.lastPathComponent, pane.window)
      }

      guard !run.ticket.isStopped else { return false }
      guard !closed else {
        reportUnasked(refused)
        return false
      }

      switch choice {
      case .overwrite: continue
      case .saveAs: return await performSaveAs(run)
      case .cancel, .revert: return false
      }
    }

    // The file is saved. A tab that closed during the write keeps the file it closed with, as its
    // pane's reopen does, and starts no watch. So does one that moved to another file after the
    // write passed its check.
    guard !closed, run.ticket.isCurrent else { return true }

    // What still looks for the file the tab showed is let go of. The new file is looked at by the
    // check that follows its watch.
    withdrawFileLookups()
    record.path = url.path
    record.bookmark = nil
    record.startDirectory = url.deletingLastPathComponent().path
    saveGate.fileChanged()

    // An edit that landed during the write stays in the document, so the map stays unsaved.
    if captured == nil, document == nil { document = bytes }

    savedDocument = bytes
    isKept = false
    keptReason = nil
    tookSavedFile()
    forgetRefusals()
    watch(url)
    checkOnceArmed()
    renewBookmark()
    refresh()
    endSavesLeftBehind(by: run)

    return true
  }

  /// The tab's file is now the one a save wrote, so nothing is left to say about the file that did
  /// not read, or to ask it for again.
  private func tookSavedFile() {
    fileFailure = nil
    currentSource = nil
  }

  /// Runs a question or panel of the save's own, with the host told around it, so a wait for this
  /// save stays out of its way.
  private func prompting<Answer>(
    _ run: MapSaveRun, _ ask: () async -> Answer
  ) async -> Answer {
    run.endWait()

    guard let pane, let host = pane.host else { return await ask() }

    host.applet(pane, savePrompting: true)

    defer { host.applet(pane, savePrompting: false) }

    return await ask()
  }

  /// The bar says what happened and what to do. The status line, which is cut off where the window
  /// is narrow, says only the main fact.
  private func refuseSave(_ name: String, because reason: String) {
    saveRefusal =
      "\u{201C}\(name)\u{201D} was not saved, because the file could not be checked. \(reason) Your "
      + "edits are kept. Try Again, or use Save As to write them to another file."
    checkRefusal = nil
    refusals += 1

    alert(.warning, "\u{201C}\(name)\u{201D} was not saved, because it could not be checked.")
    refresh()
  }

  private func refuseCheck(because reason: String) {
    checkRefusal =
      "\u{201C}\(displayName)\u{201D} could not be checked, so the map is as it was. \(reason)"
    refusals += 1
    refresh()
  }

  private func forgetRefusals() {
    saveRefusal = nil
    checkRefusal = nil
    userAskedForCheck = false
  }

  /// The bar's Try Again asks for what the bar says was refused.
  func tryNoticeAgain() {
    if checkRefusal != nil {
      checkForUser()
    } else if saveRefusal != nil {
      Task { [weak self] in _ = await self?.save() }
    }
  }

  private static func notSaved(_ name: String) -> String {
    "\u{201C}\(name)\u{201D} was not saved, since the map now shows another file or read it again."
  }

  /// Whether a read accepts the snapshot `bytes` of revision `revision`. Save writes nothing a read
  /// has not accepted. A read of exactly these bytes may be running, and this waits for it off the
  /// main thread. With none running, it reads the snapshot on its own, and never waits on a read
  /// of other bytes, so a stream of edits cannot hold Save back. A refusal is reported, and it
  /// stops the write.
  private func readAccepts(
    _ bytes: Data?, revision: Int, for run: MapSaveRun? = nil
  ) async -> Bool {
    guard let bytes else { return true }

    if accepted?.revision == revision || accepted?.bytes == bytes { return true }

    let read: Task<ReadOutcome, Never>

    if let inFlight, inFlight.revision == revision {
      read = inFlight.read
    } else {
      read = startRead(of: bytes, revision: revision)
    }

    // This read is of the map's own bytes, and waits on no drive.
    run?.endWait()

    let outcome = await read.value

    guard !closed else { return false }

    switch outcome.result {
    case .success:
      keepAccepted(bytes, revision: revision)
      return true

    case .failure(let error):
      let reason = error.errorDescription ?? "the file could not be read back"

      if revision == self.revision {
        refuse(reason)
        refresh()
      }

      alert(.warning, "Nothing was saved, since the map cannot read these edits: \(reason)")

      return false
    }
  }

  /// Writes `bytes` to `url`. They become what the map last saved when the pane still shows `path`,
  /// the pane's own path the save started from. That path may be a link, and `url` its resolved
  /// target, so the two are never compared. Save As passes nil, since it records its bytes once the
  /// pane takes the new file.
  ///
  /// The route is taken before the write, since the pane, its window, and its host may all be gone
  /// by the time it ends.
  private func write(
    _ bytes: Data, to url: URL, over expected: FileReplacement.Expected,
    recordingFor path: String?, run: MapSaveRun
  ) async -> WriteEnd {
    let route = pane?.host?.outcomeRoute()
    let ticket = run.ticket
    let name = url.lastPathComponent

    sayWait(on: url.path, for: run)

    let written = await writeFile(bytes, url, expected, { ticket.mayReplace() })

    switch written {
    case .success:
      // A save that a Save As left behind, or a write for a file the tab has since moved off, says
      // nothing of the file the tab shows now.
      let isShown = run.overtakenBy == nil && (path.map { $0 == record.path } ?? ticket.isCurrent)

      if isShown, path != nil {
        savedDocument = bytes
        isKept = false
        keptReason = nil
        tookSavedFile()

        // A file that did not read is not watched yet.
        if watcher == nil {
          watch(url)
          checkOnceArmed()
        }

        renewBookmark()
      }

      if isShown { changedOnDisk = false }

      refresh()

      // The save was ended after the write passed its check, so the user must hear the file changed.
      if let other = run.overtakenBy {
        report(
          AppletNotice(
            .warning,
            "\u{201C}\(name)\u{201D} was written too. A save of it was already replacing the file "
              + "when the map was saved as \u{201C}\(other)\u{201D}."),
          through: route)
      } else if ticket.isStopped {
        report(
          AppletNotice(
            .warning,
            "\u{201C}\(name)\u{201D} was saved after all. Stop Saving came once the file was "
              + "already being replaced."),
          through: route)
      }

      return .saved

    case .failure(let error):
      // A stopped save reports no failure, whatever ended its write.
      guard !ticket.isStopped else { return .failed }

      // The caller asks about what is there now.
      if error is FileReplacement.TargetChanged {
        return .targetChanged(RefusedWrite(name: name, route: route))
      }

      let notice =
        error is FileReplacement.Declined
        ? AppletNotice(.warning, Self.notSaved(name))
        : AppletNotice(
          .error, "\u{201C}\(name)\u{201D} could not be saved: " + error.localizedDescription)

      report(notice, through: route)

      return .failed
    }
  }

  /// How one write of a save ended.
  private enum WriteEnd {
    case saved
    case failed

    /// Something other than what the save expected was at the target, so nothing was replaced.
    case targetChanged(RefusedWrite)
  }

  /// A write refused for what it found at its target, and the route that still reaches the user.
  private struct RefusedWrite {
    var name: String
    var route: (any AppletOutcomeRoute)?
  }

  /// Says that a refused write left its file alone, when the tab that would ask about it has gone.
  private func reportUnasked(_ refused: RefusedWrite?) {
    guard let refused else { return }

    report(
      AppletNotice(
        .warning,
        "\u{201C}\(refused.name)\u{201D} was not saved, since another program wrote to the file. "
          + "It was left as it is."),
      through: refused.route)
  }

  /// Says why a save for a close wrote nothing. A tab the pane closed is in no list of closed
  /// tabs, so nothing is said of bringing it back.
  private func reportClosedUnsaved(through route: (any AppletOutcomeRoute)?) {
    report(
      AppletNotice(
        .warning,
        "\u{201C}\(displayName)\u{201D} was not saved, since it closed while its file was being read."
      ),
      through: route)
  }

  private func report(_ notice: AppletNotice, through route: (any AppletOutcomeRoute)?) {
    if let pane {
      pane.postSaveOutcome(notice, from: self, through: route)
    } else {
      route?.deliver(notice)
    }
  }

  /// What the file at `path` holds now, by a read that takes its turn on the drive.
  func readDisk(_ path: String, as kind: ReadKind) async -> MapOnDisk {
    // A read that somebody waits for says so, through its lookup too. A renewal says nothing, and a
    // save's own wait covers the read before it.
    let over = kind == .renewal || kind == .beforeSave ? nil : waitingOnDrive(path)
    defer { over?() }

    return await readOnDisk(path) { [weak self] in
      await self?.diskRead(path, as: kind) ?? .withdrawn
    }
  }

  /// Says over the map that the drive of `path` has yet to answer. Call the result once it has.
  private func waitingOnDrive(_ path: String) -> @MainActor () -> Void {
    readWait.waitingForAnswer(from: pane?.sources.reads.driveName(of: path))
  }

  /// Reads the file whole, however large it has grown, since a save compares every byte.
  private func diskRead(_ path: String, as kind: ReadKind) async -> MapOnDisk {
    guard let sources = pane?.sources else { return .withdrawn }

    let source = SourceFile(
      URL(fileURLWithPath: path, isDirectory: false), rereading: sources.folders,
      asking: SourceAsk(again: kind != .renewal, isRenewal: kind == .renewal),
      budget: sources.reads.lookedFiles)
    let held = ReadBytes()

    do {
      return try await withTaskCancellationHandler {
        try await sources.reads.read(
          source, as: kind, waiting: kind == .renewal ? nil : driveWaiting
        ) { checked, turn in
          MapOnDisk.read(
            checked, path: path, into: held, isCancelled: { turn.isCancelled })
        }
      } onCancel: {
        held.drop()
      }
    } catch is CancellationError {
      return .withdrawn
    } catch {
      return Task.isCancelled ? .withdrawn : MapOnDisk(noFile: error)
    }
  }

  /// Drops the edits and reads the file as it is on disk.
  ///
  /// The file is read before anything goes. One that is gone or cannot be read leaves the pins,
  /// the edits, and the undo history, and the tab says why. A write under way is declined either
  /// way, since the user asked for the file as it is.
  func revert() {
    guard let path = record.path else { return }

    watcher?.asked(atOnce: true)

    guard document != nil else {
      open(path: path, bookmark: record.bookmark, fitsPins: false, origin: .reload)
      return
    }

    saveGate.fileChanged()
    readAgain(
      path, as: .view, keep: { $0.keepEdits(because: $1, unchecked: $2) },
      commit: { $0.commitReread($1) })
  }

  private func keepEdits(because reason: String?, unchecked: String?) {
    opening = nil

    // A file that could not be checked says nothing of itself, so the map is as saved as it was.
    if unchecked != nil { owesCheck = true } else { isKept = true }

    alert(
      .warning,
      "\u{201C}\(displayName)\u{201D} was not read again, so your edits are kept. "
        + (reason ?? "The file could not be opened."))
    refresh()
  }

  private struct Reread {
    let path: String
    let source: ResolvedSource
    let read: (layer: GeoFileLayer, bytes: Data)
    let index: PinAddressIndex
  }

  /// Reads the tab's file again while the map it holds stays.
  ///
  /// This method drops nothing itself. The document, the pins, and the undo history are all still
  /// there while the file is read, and after a read that fails.
  ///
  /// `commit` takes a file that read, and only it replaces the map. `keep` takes why the file did
  /// not read, and the reason alone when it could not be checked.
  ///
  /// A read of rank `view` is the user's own, and is asked at once.
  ///
  /// Neither runs once another load has started, or once the tab shows another file.
  private func readAgain(
    _ path: String, as kind: ReadKind,
    keep: @escaping @MainActor (MapTab, _ failure: String?, _ unchecked: String?) -> Void,
    commit: @escaping @MainActor (MapTab, Reread) -> Void
  ) {
    opening?.cancel()
    openGeneration += 1
    changedDuringRevert = false

    let generation = openGeneration
    let bookmark = record.bookmark
    let ask = SourceAsk(again: kind == .view, isRenewal: kind == .renewal)
    let over = kind == .view ? waitingOnDrive(path) : nil

    opening = Task { [weak self] in
      defer { over?() }

      guard let sources = self?.pane?.sources else { return }

      let resolved = await sources.resolve(
        path: path, bookmark: bookmark, followsIntoTrash: false, ask: ask)

      guard let self, generation == self.openGeneration, !self.closed else { return }

      var failure: String?
      var unchecked: String?
      var reread: Reread?

      switch resolved {
      case .failure(let error):
        failure = error.errorDescription

        if case .unchecked(_, let reason) = error { unchecked = reason }

      case .success(let source):
        let reading = SourceFile(
          source.file, rereading: sources.folders, asking: ask, budget: sources.reads.lookedFiles)
        let gated = await self.readMap(
          reading, at: source.file, as: kind, isCurrent: { generation == self.openGeneration },
          onRead: over)

        guard let result = gated, generation == self.openGeneration, !self.closed else { return }

        switch result {
        case .failure(let error):
          failure = error.errorDescription
          unchecked = error.uncheckedReason

        case .success(let read):
          let index = await Self.addressIndex(of: read.bytes)

          guard generation == self.openGeneration, !self.closed else { return }

          reread = Reread(path: path, source: source, read: read, index: index)
        }
      }

      // A Save As that finished during the read gave the tab another file.
      guard path == self.record.path else {
        self.opening = nil
        self.refresh()
        return
      }

      let changed = self.changedDuringRevert
      let owed = self.owesCheck

      if let reread { commit(self, reread) } else { keep(self, failure, unchecked) }

      // What was read may be older than what is there now. A commit forgets a check that came to
      // be owed while the file was read, so that one runs now.
      if changed || (owed && !self.owesCheck) { self.fileChangedOnDisk() }
    }

    refresh()
  }

  /// Replaces the map with the file as it was just read, the undo history included.
  private func commitReread(_ reread: Reread) {
    openGeneration += 1
    resetFileState()

    // The watch has been up since before the read, so it stays.
    let watching = watcher
    watcher = nil
    forgetDocument()
    watcher = watching

    follow(reread.source)
    adopt(
      reread.read, index: reread.index, from: reread.source, fitsPins: false, origin: .reload)

    // A watch that starts here came after the read.
    if watcher !== watching { checkOnceArmed() }
  }

  /// Takes the bookmark a read resolved, and the file's new path when the bookmark found it moved.
  private func follow(_ source: ResolvedSource) {
    bookmarking?.cancel()
    record.bookmark = source.bookmark

    if source.renewsBookmark { renewBookmark() }

    guard source.movedFrom != nil else { return }

    // Pins a closed tab carried go with their file, under whatever name it has now.
    if let unsaved = unsavedFromUndo, unsaved.path == record.path {
      unsavedFromUndo = UnsavedPins(
        document: unsaved.document, base: unsaved.base, path: source.file.path)
    }

    record.path = source.file.path
    resolvedNotice = "Moved. Found at \(source.file.path)."
  }

  // MARK: The file on disk

  private func watch(_ url: URL, skippingRestartWait: Bool = false) {
    unwatch()

    guard let sources = pane?.sources else { return }

    let watcher = FileWatcher(
      url: url, looking: sources.watching, policy: .map,
      ask: FileAsk(isBackground: isOffScreen, skipsRestartWait: skippingRestartWait)
    ) { [weak self] _ in
      self?.watchReported()
    }

    // Only the tab the pane shows recovers by itself.
    watcher.hasKeyboard = { [weak self] in
      self?.isSelectedTab == true && self?.pane?.container.hasKeyboard == true
    }
    watcher.onGiveUp = { [weak self] _ in self?.refresh() }
    self.watcher = watcher
  }

  private func unwatch() {
    watcher?.stop()
    watcher = nil
  }

  private func watchReported() {
    // The first read has no document to compare with yet.
    if opening != nil, document == nil {
      changedDuringOpen = true
    } else {
      fileChangedOnDisk()
    }
  }

  /// Compares the file with what the map holds once the watch is set up, for bytes the map took
  /// before it was.
  private func checkOnceArmed() {
    guard let watcher, let path = record.path else { return }

    armedCheck?.cancel()
    armedCheck = Task { [weak self] in
      await watcher.whenArmed()

      guard let self, self.watcher === watcher, !closed, !Task.isCancelled else { return }

      let answer = await readDisk(path, as: .renewal)

      guard self.watcher === watcher, !closed else { return }

      let onDisk: Data?

      switch answer {
      case .bytes(let bytes, _): onDisk = bytes
      case .missing, .unreadable: onDisk = nil
      case .withdrawn: return
      case .unchecked:
        owesCheck = true
        return
      }

      // A kept map is checked also when its file is as it was, which takes back what it said.
      guard onDisk != savedDocument || isKept else {
        owesCheck = false
        forgetCheckRefusal()
        return
      }

      fileChangedOnDisk()
    }
  }

  /// Why the shown file is no longer watched, or nil while it is.
  var watchGivenUp: String? { record.path == nil ? nil : watcher?.givenUp }

  /// True when the watch was given up, so the map offers Reload.
  var canFollowAgain: Bool { !closed && opening == nil && watchGivenUp != nil }

  /// True while uniterm's end of a helper leaves the file unwatched. Reload asks for the watch, so
  /// a map with nothing to save still has a way to ask.
  var hasEndedWatch: Bool { !closed && record.path != nil && watcher?.isEnded == true }

  /// The user's Reload of a file whose watch was given up. The map keeps its pins and edits, watches
  /// the file again, and treats what it finds there as any change.
  func followAgain() {
    guard canFollowAgain, let url = watcher?.url else { return }

    watch(url, skippingRestartWait: true)
    checkOnceArmed()
    refresh()

    if owesCheck { checkForUser() }
  }

  /// The View menu's Reload.
  func reloadCommand() {
    if canTryAgain {
      tryAgain()
    } else if canFollowAgain {
      followAgain()
    } else {
      watcher?.asked(atOnce: true)

      if owesCheck { checkForUser() }
    }
  }

  /// Runs the owed check as the user's own act. A check already under way reads again, so it does
  /// not leave them waiting at the rank of one nobody asked for.
  private func checkForUser() {
    userAskedForCheck = true

    if checkingDisk == nil {
      fileChangedOnDisk()
    } else {
      diskChangedDuringCheck = true
      diskRead?.cancel()
    }
  }

  /// The pane gained the keyboard, or the user selected the tab, so a watch that was ended comes
  /// back.
  func keyboardArrived() {
    watcher?.keyboardArrived()

    if owesCheck { fileChangedOnDisk() }
  }

  /// The tab was put in the pane without the user choosing it.
  func shownWithoutTheUser() {
    watcher?.shown()
  }

  func keyboardLeft() {
    watcher?.keyboardLeft()
  }

  /// The file on disk changed. A pane with no edits reads it again. A pane with edits keeps them
  /// and says so, and Save asks before it overwrites the change. A kept map is kept the same way.
  /// A change that only repeats what the map last saved or read, as its own save does, is not a
  /// change.
  ///
  /// The read runs off the main thread, since the file's mount may never answer. A change during
  /// the read asks for one more read instead of a second one beside it.
  func fileChangedOnDisk() {
    guard !closed, record.path != nil else { return }

    guard checkingDisk == nil else {
      diskChangedDuringCheck = true
      return
    }

    checkingDisk = Task { [weak self] in
      await self?.checkDisk()
      self?.checkingDisk = nil
    }
  }

  private func checkDisk() async {
    repeat {
      diskChangedDuringCheck = false

      guard !closed, let path = record.path else { return }

      let generation = openGeneration
      let asked = userAskedForCheck
      userAskedForCheck = false

      let answer = await readForCheck(path, as: asked ? .view : .renewal)
      let onDisk: Data?
      var trashed: SourceAccessError?

      switch answer {
      case .bytes(let bytes, _): onDisk = bytes
      case .missing, .unreadable: onDisk = nil

      // A change reported since asks for a read of its own.
      case .withdrawn: continue

      // Nothing is concluded. The check stays owed, unless the tab has moved on, which has the
      // file it shows now read instead.
      case .unchecked(let reason):
        if generation == openGeneration, path == record.path, !closed {
          owesCheck = true

          if asked { refuseCheck(because: reason) }
        } else {
          userAskedForCheck = userAskedForCheck || asked
          diskChangedDuringCheck = true
        }

        continue
      }

      // Only the bookmark says where a file that left its path went.
      if onDisk == nil, let bookmark = record.bookmark, let sources = pane?.sources,
        generation == openGeneration, !closed
      {
        let lookup = Task {
          await sources.resolve(path: path, bookmark: bookmark, followsIntoTrash: false)
        }

        trashLookup = lookup

        if case .failure(let error) = await lookup.value, case .trashed = error { trashed = error }
      }

      // Another file opened, the file was cleared, or the pane closed while the read ran. The
      // bytes describe a file the pane no longer shows.
      // A load that finished during the read may have taken older content than the change this
      // check was for, so an overtaken read looks again.
      guard generation == openGeneration, path == record.path, !closed else {
        userAskedForCheck = userAskedForCheck || asked
        diskChangedDuringCheck = true
        continue
      }

      owesCheck = false

      if let trashed, document != nil {
        keepTrashedMap(because: trashed.errorDescription)
      } else {
        applyDiskChange(onDisk, at: path, asked: asked)
      }

      // A read that the check started clears the bar when it commits, or says why it did not.
      if opening == nil { forgetCheckRefusal() }

      // The bookmark follows the file that holds the map, which a save or an editor replaces.
      if let onDisk, onDisk == document || onDisk == savedDocument { renewBookmark() }
    } while diskChangedDuringCheck
  }

  private func forgetCheckRefusal() {
    guard checkRefusal != nil else { return }

    checkRefusal = nil
    refresh()
  }

  private func readForCheck(_ path: String, as kind: ReadKind) async -> MapOnDisk {
    let reading = Task.immediate { [weak self] in
      await self?.readDisk(path, as: kind) ?? .withdrawn
    }

    diskRead = reading
    defer { diskRead = nil }

    return await reading.value
  }

  /// Names the file now at the tab's path in the record's bookmark, so a later move of that file
  /// is known. A replaced file leaves the old bookmark naming nothing.
  private func renewBookmark() {
    guard let path = record.path else { return }

    let stored = record.bookmark

    let resolve = renewalResolver

    // A renewal that ends late describes a file an earlier look found.
    bookmarking?.cancel()
    bookmarking = Task { [weak self] in
      let resolved = await resolve(path, stored)

      guard !Task.isCancelled, case .success(let source) = resolved, source.movedFrom == nil,
        let self, !self.closed,
        path == self.record.path, source.bookmark != self.record.bookmark
      else { return }

      self.record.bookmark = source.bookmark
      self.refresh()
    }
  }

  /// A file in the Trash counts as removed, whatever the tab holds. Nothing is read from there.
  private func keepTrashedMap(because reason: String?) {
    if opening != nil, diskReload == openGeneration { cancelReload() }

    keepMap(because: reason)
  }

  private func applyDiskChange(_ onDisk: Data?, at path: String, asked: Bool = false) {
    let reloading = opening != nil && diskReload == openGeneration

    // A read that is not a change's own is a Revert. No change starts a read over it, which would
    // drop what the user asked for, and the file is looked at again once it ends.
    let reverting = opening != nil && !reloading && document != nil

    if reverting { changedDuringRevert = true }

    // A file that holds exactly the tab's pins is saved, as when a write lands after the tab read
    // the file without it, or when a removed file comes back as it was. A reload still running has
    // nothing left to bring.
    if let onDisk, onDisk == document {
      if reloading { cancelReload() }

      guard onDisk != savedDocument || isKept || reloading else { return }

      savedDocument = onDisk
      changedOnDisk = false
      isKept = false
      keptReason = nil
      refresh()

      return
    }

    if onDisk == savedDocument {
      if reloading { cancelReload() }

      // The file a kept map was read from is back under the edits made to it.
      let isBack = onDisk != nil && isKept

      if isBack {
        changedOnDisk = false
        isKept = false
        keptReason = nil
      }

      if isBack || reloading { refresh() }

      return
    }

    if document != savedDocument {
      if reloading { cancelReload() }

      noteUnreadChange()
    } else if isSaving {
      // A read started now would end the save. The check runs again once the save has.
      userAskedForCheck = userAskedForCheck || asked
      recheckAfterSaves()
    } else if !reverting {
      reload(path, asked: asked)
    }
  }

  /// Reads a changed file again. The map stays until the new one has been read.
  private func reload(_ path: String, asked: Bool) {
    guard document != nil else {
      open(path: path, bookmark: record.bookmark, fitsPins: false, origin: .reload)
      return
    }

    let saves = savesStarted

    readAgain(
      path, as: asked ? .view : .renewal,
      keep: { $0.keepMap(because: $1, unchecked: $2, asked: asked, since: saves) },
      commit: { $0.commitReload($1, since: saves) })
    diskReload = openGeneration
  }

  private func cancelReload() {
    opening?.cancel()
    opening = nil
    openGeneration += 1
  }

  /// True when a save ran while the file was read, so what was read may be the file before it.
  private func reloadOvertaken(since saves: Int) -> Bool {
    guard isSaving || savesStarted != saves else { return false }

    opening = nil
    refresh()
    recheckAfterSaves()

    return true
  }

  private func recheckAfterSaves() {
    Task { [weak self] in
      await self?.untilSaveEnds()
      self?.fileChangedOnDisk()
    }
  }

  /// Says the file changed and the tab did not take it, since it holds edits or a kept map. That
  /// is what is true now, and an earlier reason a kept map's file was not read no longer is.
  private func noteUnreadChange() {
    isKept = true
    changedOnDisk = true
    changedOnDiskOrigin = .reload
    keptReason = nil
    refresh()
  }

  private func commitReload(_ reread: Reread, since saves: Int) {
    guard !reloadOvertaken(since: saves) else { return }

    // A kept map may be the only copy, so no file replaces it. Only Revert does.
    if isKept {
      keepMap(over: reread)
      return
    }

    // An undo or a redo made during the read stays, as one made before it would. Every other edit
    // waits for the read.
    guard document == savedDocument else {
      opening = nil
      noteUnreadChange()
      return
    }

    commitReread(reread)
  }

  /// Settles a kept map against a file that reads. Its own bytes there mean it is saved. So does
  /// the file it was edited from, which leaves only the edits unsaved. Anything else is a change
  /// the tab does not take.
  private func keepMap(over reread: Reread) {
    opening = nil
    forgetCheckRefusal()

    // A bookmark may have found the file under a new name. The tab goes on with it there.
    follow(reread.source)

    if reread.source.movedFrom != nil {
      watch(reread.source.file)
      checkOnceArmed()
    }

    let bytes = reread.read.bytes

    if bytes == document || bytes == savedDocument {
      applyDiskChange(bytes, at: reread.path)
    } else {
      noteUnreadChange()
    }
  }

  /// Keeps the pins and the undo history when the changed file cannot be read, since the tab may
  /// hold the only copy of the map.
  private func keepMap(
    because reason: String?, unchecked: String?, asked: Bool, since saves: Int
  ) {
    guard !reloadOvertaken(since: saves) else { return }

    opening = nil

    guard let unchecked else {
      keepMap(because: reason)
      return
    }

    // Nothing is concluded of the file, so the map stays as saved as it was, and the check is owed.
    owesCheck = true

    if asked { refuseCheck(because: unchecked) } else { refresh() }
  }

  /// Keeps the map as unsaved, and says why its file was not read.
  private func keepMap(because reason: String?) {
    changedOnDisk = true
    changedOnDiskOrigin = .reload
    fileNoticeOrigin = .reload

    let notice = keptNotice(reason)

    isKept = true

    // A later change that fails the same way says nothing more.
    if notice != keptReason {
      keptReason = notice
      keptCount += 1
    }

    refresh()
  }

  // MARK: Restore

  /// The keys of the undo-only part a one-tab pane's description held before tabs. A stored part
  /// from a build that also kept command layers is read for its pins and its other fields are
  /// ignored.
  nonisolated static let unsavedBaseKey = "unsavedBase"
  nonisolated static let unsavedPathKey = "unsavedPath"

  nonisolated static func unsavedPins(in description: AppletDescription) -> UnsavedPins? {
    guard case .object(let fields)? = description.undoState?.value(as: JSONValue.self),
      case .string(let encoded)? = fields[unsavedKey],
      let document = Data(base64Encoded: encoded)
    else { return nil }

    var base: Data?
    var path: String?

    if case .string(let text)? = fields[unsavedBaseKey] { base = Data(base64Encoded: text) }

    if case .string(let text)? = fields[unsavedPathKey] { path = text }

    return UnsavedPins(document: document, base: base, path: path)
  }

  /// Lets go of a closed pane's unsaved pins that can no longer apply, and says so.
  func dropUnsavedFromUndo() {
    guard unsavedFromUndo != nil else { return }

    unsavedFromUndo = nil
    restoredPinsDropped += 1
    post(
      AppletNotice(
        .error,
        "The pins left unsaved when this tab closed could not be restored, since their file did not open."
      ))
  }

  /// Shows the file layer's pins as the last read gave them. A pin dragged off its place, or one
  /// a refused edit moved, goes back to where the file holds it. A tab with no view yet has none to
  /// show them on, and shows them when it builds one.
  ///
  /// `moves` says where the pins went since the map last showed them. The same pins shown again
  /// have not moved. Nil says nothing is known, as when another file's pins replace them.
  func showFilePins(moving moves: PinMoves? = PinMoves.none) {
    guard let view = builtContent else { return }

    let editable = addressIndex.editable

    view.replacePins(layer: .file, pins: filePins, defaultAccent: fileAccent, moves: moves) { pin in
      pin.id.split(separator: ":").first.flatMap { Int($0) }.map(editable.contains) ?? false
    }
  }

  // MARK: Panels

  /// Asks where Save As writes, through the system's panel.
  static let runSavePanel: @MainActor (SavePanelRequest, NSWindow?) async -> URL? = {
    request, window in
    await SystemSavePanel.pick(request, over: window)?.url
  }

  static let runConflictAlert: @MainActor (String, NSWindow?) async -> SaveConflictChoice = {
    name, window in
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "\u{201C}\(name)\u{201D} changed on disk."
    alert.informativeText =
      "Another program changed the file after the map read it. Saving now replaces that change."
    alert.addButton(withTitle: "Save As\u{2026}")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Overwrite")
    alert.addButton(withTitle: "Revert")
    alert.window.setAccessibilityIdentifier("map-save-conflict")

    switch await MapTab.answer(to: alert, over: window) {
    case .alertFirstButtonReturn: return .saveAs
    case .alertThirdButtonReturn: return .overwrite
    case NSApplication.ModalResponse(
      rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
      return .revert
    default: return .cancel
    }
  }

  static let runTakenAlert: @MainActor (String, NSWindow?) async -> SaveConflictChoice = {
    name, window in
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Another program wrote \u{201C}\(name)\u{201D}."
    alert.informativeText =
      "It did so after you chose where to save. Replacing the file discards that work."
    alert.addButton(withTitle: "Save As\u{2026}")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Replace")
    alert.window.setAccessibilityIdentifier("map-save-taken")

    switch await MapTab.answer(to: alert, over: window) {
    case .alertFirstButtonReturn: return .saveAs
    case .alertThirdButtonReturn: return .overwrite
    default: return .cancel
    }
  }

  static let runRemovedAlert: @MainActor (String, NSWindow?) async -> SaveConflictChoice = {
    name, window in
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "\u{201C}\(name)\u{201D} is no longer on disk."
    alert.informativeText =
      "Another program removed or moved the file after the map read it. Saving writes it again."
    alert.addButton(withTitle: "Save As\u{2026}")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Save")
    alert.window.setAccessibilityIdentifier("map-save-removed")

    switch await MapTab.answer(to: alert, over: window) {
    case .alertFirstButtonReturn: return .saveAs
    case .alertThirdButtonReturn: return .overwrite
    default: return .cancel
    }
  }

  /// Runs a save's question, as a sheet on a window that is on screen. A stopped save cancels its
  /// task, and the question it waits on ends with it, answered as Cancel.
  private static func answer(to alert: NSAlert, over window: NSWindow?) async
    -> NSApplication.ModalResponse
  {
    guard !Task.isCancelled else { return .alertSecondButtonReturn }

    return await withTaskCancellationHandler {
      if let window, window.isVisible {
        return await alert.beginSheetModal(for: window)
      }

      return alert.runModal()
    } onCancel: {
      Task { @MainActor in
        if let parent = alert.window.sheetParent {
          parent.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
        } else if NSApp.modalWindow === alert.window {
          NSApp.abortModal()
        }
      }
    }
  }
}

extension MapTab {
  /// The file the tab shows and where it looks. Pins are never published, since their number is
  /// not bounded. The count of the file's pins is.
  var inspectionFields: [AppletInspectionField] {
    [
      .text("path", "File", record.path),
      .encoded("region", "Stored region", record.region),
      .text("style", "Stored style", "\(record.style)"),
      .text("file-failure", "File failure", fileFailure),
      .text("tile-failure", "Tile failure", tileFailure),
      .number("file-pins", "Pins from the file", filePins.count),
      .text("file-notice-origin", "File notice origin", "\(fileNoticeOrigin)"),
    ]
  }
}

/// What a map viewer tab's restore step hands its build: the decoded record, the tree it was read
/// from, and the unsaved pins an undo reopen carries. The pins' document is decoded from base64 in
/// the step.
struct MapRestoreValue: Sendable {
  let record: MapViewerDescription
  let tree: JSONValue
  var unsaved: UnsavedPins?

  /// A one-tab description, with the unsaved pins its undo-only part held before tabs.
  init(_ description: AppletDescription) throws {
    record = try MapViewerDescription.decode(description)
    tree = description.payload
    unsaved = MapTab.unsavedPins(in: description)
  }

  init(record: MapViewerDescription, tree: JSONValue, unsaved: UnsavedPins? = nil) {
    self.record = record
    self.tree = tree
    self.unsaved = unsaved
  }
}
