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

/// Shows a map that the user can pan and zoom, in one of three styles, with the pins of a GeoJSON
/// file on it.
///
/// MapKit owns the map and its gestures. The applet keeps the visible region and the style in its
/// description, and `describe()` reads memory only. The region is saved when the map settles, not
/// at every frame.
///
/// Every file load goes through `replaceSource`. The open panel, a drop, the router, and a restore
/// reach the same path, which finds the file and parses it off the main thread. The file's pins are
/// their own layer, so loading another file replaces them and nothing else. The description holds
/// the file's path and bookmark, never its pins.
///
/// A file the user chooses, from the panel or a drop, or a program sends, loads beside the map. The
/// file reads and parses off the main thread, and the pane swaps only once it has parsed. A file
/// that cannot be opened leaves the pins, the edits, and the saved path alone.
@MainActor
public final class MapViewerApplet: Applet, SourceReplacing, ViewerTabOwning, TabOpenRefusing {
  public let typeID = MapViewerDescription.typeID
  public weak var host: (any AppletHost)?
  public let isRunningSomething = false

  /// Where the pane's events go. An attached exec driver is the only sink.
  public let events = AppletEventOutlet()

  public private(set) var title = MapViewerApplet.untitled
  public private(set) var segments: [AppletSegment] = []
  public internal(set) var publishedTabs: AppletTabList

  /// Who owns each tab, in a pane a program reaches as a member of its group.
  var tabOwners = ViewerTabOwners()

  /// The grants that can act on the pane now. The one tab carries the authority marker while any
  /// can.
  var authority = PaneAuthority.none
  public let openPicker: OpenPicker

  public let directoryResolver: DirectoryResolver
  public let sourceSwap = SourceSwap()

  public var shownSourceName: String? {
    guard fileFailure == nil else { return nil }

    return record.path.map { ($0 as NSString).lastPathComponent }
  }

  private static let untitled = "Map"
  /// The bounds on a file the map reads and on a document the user edits. Tests replace it to reach
  /// a bound without building a file that size.
  var limits = GeoJSONLimits()

  let content = MapViewerView()
  let places: PlaceNamer
  private let services: PlaceServices
  var record: MapViewerDescription
  private(set) var closed = false

  /// The pin listings programs hold, one per caller. They end with the grant, with a new control
  /// generation, and when the pane closes or drops its document.
  private(set) lazy var listings = MapPinListings(currentPath: { [weak self] in self?.record.path })
  private var controlGeneration: UInt64?

  private(set) var opening: Task<Void, Never>?
  private var openGeneration = 0

  /// The load of a chosen or sent file beside the shown file. A later one supersedes it.
  private var aside: AsideLoad?
  private var asideGeneration = 0

  /// The lifetime of the discard question the pane has up. A later choice and a close end it.
  private var question: LinkLifetime?

  /// The file the aside load is opening, while it runs. The status bar names it.
  private var openingFile: URL?

  /// True while the pane holds no file, no document, and no load. That is the placeholder tab.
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

  /// Reaches the status bar for every alert.
  var alerts = AppletAlerts()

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

  /// The pane's own undo stack, for pin edits. Cmd-Z reaches it while the map has focus. Each step
  /// keeps a whole document, so the stack is bounded.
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
  private var watcher: FileWatcher?
  private var changedOnDisk = false
  /// Unsaved pins a closed pane carried, waiting for its file to load: the edited bytes, the
  /// file's bytes the edits were made over, and the file's path. They apply only to that file.
  private var unsavedFromUndo: UnsavedPins?

  /// How many times the undo part was built. A test reads it to show a save builds none.
  private(set) var undoPartBuilds = 0

  /// What the patcher can address in the document the last read accepted: the features whose pins
  /// it can change, and the stored ID that alone names a pin. A pin the user selects is named from
  /// it, so the address a program gets is the one a listing gives.
  private(set) var addressIndex = PinAddressIndex.empty

  /// The save in flight. A second Save waits for it, so it cannot read the file between the
  /// first one's write and its record of what it wrote, and see its own write as a conflict.
  private var saving: Task<Bool, Never>?

  /// A question about unsaved edits, while it is open.
  private(set) var asking: Task<Void, Never>?

  /// The change check's read, while it runs. One read runs at a time, so a mount that never answers
  /// parks at most one read per pane.
  private(set) var checkingDisk: Task<Void, Never>?

  /// Set when the file changes again during the check's read. The check then reads once more, so
  /// the newest file on disk is the one the pane compares.
  private var diskChangedDuringCheck = false

  /// How long Save As waits for its start folder to answer before the panel opens in home. Tests
  /// replace it, so no test sleeps.
  var panelWait: PanelWait = DirectoryResolver.twoSeconds

  /// True while Save As waits for its start folder. A second Save As in that time starts nothing.
  private var waitingForSaveFolder = false

  /// Asks where Save As writes, given a suggested name and a start folder. Tests replace it.
  var chooseSaveLocation: @MainActor (String, String?, NSWindow?) async -> URL? =
    MapViewerApplet.runSavePanel

  /// Asks what Save does when the file changed on disk since it was read. Tests replace it.
  var resolveConflict: @MainActor (String, NSWindow?) async -> SaveConflictChoice =
    MapViewerApplet.runConflictAlert

  /// Writes a file's bytes to disk. Tests replace it to land an edit while a write is in flight.
  var writeFile: @Sendable (Data, URL) async -> Result<Void, any Error> =
    FileReplacement.write

  /// Reads the file for Save's check and the change check. Tests replace it to hold the read open.
  var readOnDisk: @Sendable (String) async -> (url: URL, bytes: Data?) =
    MapViewerApplet.readSavedFile

  /// Reads an edited document's pins back. Nil reads with the shipped reader and the pane's limits.
  /// Tests replace it to refuse chosen bytes.
  var readLayer: (@Sendable (Data, String) async -> Result<GeoFileLayer, GeoJSONFileError>)?

  /// Reads a file's bytes and pins, off the main thread. Tests replace it to count reads and to
  /// make a file fail when it is read.
  var readDocument:
    @Sendable (URL, GeoJSONLimits) async -> Result<
      (layer: GeoFileLayer, bytes: Data), GeoJSONFileError
    > = { await GeoJSONFileReader.readDocument($0, limits: $1) }

  /// An empty pane that starts in `startDirectory`. The directory is explicit, and the applet never
  /// reads it from another pane.
  ///
  /// `region` is where the map starts, such as a place the user picked in the launcher. It is the
  /// user's choice, so it is saved with the pane.
  ///
  /// `places` names the map's center for the palette and backs Go to Place. A pane given none asks
  /// no one, shows no name, and offers no search.
  public init(
    startDirectory: String?, region: GeoRegion? = nil, places: PlaceServices = .none,
    directories: DirectoryResolver, picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    openPicker = picker
    directoryResolver = directories
    self.places = PlaceNamer(lookup: places.names)
    services = places
    record = MapViewerDescription(startDirectory: startDirectory)
    publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: Self.untitled))

    wire()

    if let region {
      record.region = region
      content.show(region: region)
    }

    refresh()
  }

  /// Restores a pane from its description. The region and style come back with no work on the
  /// disk or the network. A description this build cannot read is refused.
  public convenience init(
    restoring description: AppletDescription, places: PlaceServices = .none,
    directories: DirectoryResolver, picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) throws {
    self.init(
      restored: try MapRestoreValue(description), places: places, directories: directories,
      picker: picker)
  }

  /// The restore a launch uses. The value came from the step, which ran off the main thread.
  init(
    restored value: MapRestoreValue, places: PlaceServices = .none,
    directories: DirectoryResolver, picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) {
    openPicker = picker
    directoryResolver = directories
    self.places = PlaceNamer(lookup: places.names)
    services = places
    record = value.record
    restoreWaitsForStart = record.path != nil
    unsavedFromUndo = value.unsaved
    publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: Self.untitled))

    wire()
    content.show(style: record.style)

    if let region = record.region {
      content.show(region: region)
    }

    refresh()

    if record.path == nil, let unsaved = unsavedFromUndo, unsaved.path == nil {
      unsavedFromUndo = nil
      replaceDocument(with: unsaved.document, registeringUndo: false)
    }
  }

  /// The restore pair the app registers.
  public static func restoration(
    places: PlaceServices, directories: DirectoryResolver, picker: @escaping OpenPicker
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: MapViewerDescription.typeID,
      step: { try MapRestoreValue($0) },
      build: {
        MapViewerApplet(restored: $0, places: places, directories: directories, picker: picker)
      })
  }

  /// The factory behind the router and the launcher: a pane that starts in `startDirectory` and
  /// opens `file`.
  public static func opening(
    _ file: URL, startDirectory: String, places: PlaceServices = .none,
    directories: DirectoryResolver, picker: @escaping OpenPicker = SystemOpenPanel.pick
  ) -> MapViewerApplet {
    let applet = MapViewerApplet(
      startDirectory: startDirectory, places: places, directories: directories, picker: picker)
    applet.replaceSource(with: file, startDirectory: startDirectory)

    return applet
  }

  public var view: NSView { content }

  /// The open file's folder, or else the directory the pane started in, as held. Nothing checks that
  /// either exists.
  public var currentDirectory: String? {
    if let path = record.path,
      let folder = AppletDirectory.absolute((path as NSString).deletingLastPathComponent)
    {
      return folder
    }

    return AppletDirectory.absolute(record.startDirectory)
  }

  private func wire() {
    content.onRegionSettled = { [weak self] region in self?.regionSettled(region) }
    content.onTilesChanged = { [weak self] failure in self?.tilesChanged(failure) }
    content.onDrop = { [weak self] urls in self?.handleDrop(urls) ?? false }
    content.onRegionShown = { [weak self] region in self?.places.regionShown(region) }
    places.onName = { [weak self] _ in self?.refresh() }
    content.onPlacePicked = { [weak self] region in self?.goTo(region) }
    content.onAddPin = { [weak self] coordinate in self?.addPin(at: coordinate) }
    content.onAddPinAtCenter = { [weak self] in self?.addPinAtCenter() }
    content.onMapClicked = { [weak self] coordinate in self?.mapClicked(at: coordinate) }
    content.onPinSelected = { [weak self] pin in self?.pinSelected(pin) }
    content.onUpdatePin = { [weak self] old, new in self?.update(old, to: new) }
    content.onRemovePin = { [weak self] pin in self?.remove(pin) }
    content.ownUndoManager = undoManager
  }

  // MARK: Style

  /// The style the pane shows.
  public var style: MapStyle { record.style }

  /// Shows the map in `style`. The choice is in the description at once, so a reopen or a
  /// relaunch brings it back.
  func choose(style: MapStyle) {
    guard style != record.style else { return }

    record.style = style
    content.show(style: style)
    refresh()
    host?.appletDidChange(self)
  }

  // MARK: Region

  /// Saves a region the pane was told to show. A program's move and the user's go through here
  /// alike. MapKit's own report after a set never reaches it, since only a user gesture lets one
  /// through the map's gate.
  func regionSettled(_ region: GeoRegion) {
    if let stored = record.region, stored.isIndistinguishable(from: region) { return }

    record.region = region
    refresh()
    host?.appletDidChange(self)
  }

  /// True when the file layer has pins for Zoom to Fit Pins to show.
  var canFitPins: Bool { !filePins.isEmpty }

  /// Shows every pin of the file layer, as a load does, and saves that region with the pane.
  func fitPins() {
    guard let region = GeoRegion.fitting(filePins.map(\.coordinate)) else { return }

    content.show(region: region)
    regionSettled(region)
  }

  // MARK: Go to place

  /// True when the pane has a place search to offer.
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

  /// Shows the pins of `file` in place of the file layer's, at once. The pins on the map go
  /// first. The new file is found and parsed off the main thread. A failure is a warning on the
  /// status bar and a segment while it holds. When the map has no tiles and no command pins to
  /// show, the pane says it instead, and the history keeps one entry. The map then fits the new
  /// pins, and that region is saved with the pane.
  ///
  /// This suits a pane that has no file to keep. A file the user chooses or a program sends goes
  /// through `beginAsideLoad`, so a file that cannot be read leaves the pins in place.
  public func replaceSource(with file: URL, startDirectory: String) {
    supersedeAside()

    guard isDirty else {
      load(file, startDirectory: startDirectory)
      return
    }

    let name = displayName

    asking = Task { [weak self] in
      guard let self else { return }

      defer { asking = nil }

      let request = discardQuestion(name: name, opening: file)

      guard await host?.applet(self, confirm: request) == true, !closed else { return }

      load(file, startDirectory: startDirectory)
    }
  }

  private func discardQuestion(name: String, opening file: URL) -> AppletConfirmation {
    AppletConfirmation(
      title: "Discard your changes to \u{201C}\(name)\u{201D}?",
      detail:
        "Opening \u{201C}\(file.lastPathComponent)\u{201D} replaces the pins you have not saved.",
      confirmTitle: "Discard and Open", cancelTitle: "Cancel")
  }

  /// Loads `file` beside the map. The old pins, the document, its edits, and its undo steps stay
  /// until the file has parsed. The discard question is asked then, when the pane has unsaved
  /// edits, and a later choice makes its answer do nothing. A failure throws and changes nothing.
  public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    aside?.cancel()
    endQuestion()
    asideGeneration += 1

    guard !closed else { return Task { throw CancellationError() } }

    let generation = asideGeneration

    openingFile = file
    refresh()
    host?.appletDidChange(self)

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
    host?.appletDidChange(self)
  }

  private func requireCurrentAside(_ generation: Int) throws {
    try Task.checkCancellation()

    guard generation == asideGeneration, !closed else { throw CancellationError() }
  }

  private func loadAside(_ file: URL, startDirectory: String, generation: Int) async throws {
    let source: ResolvedSource

    switch await SourceResolver.resolve(path: file.path, bookmark: nil) {
    case .failure(let error): throw error
    case .success(let found): source = found
    }

    try requireCurrentAside(generation)

    let read: (layer: GeoFileLayer, bytes: Data)

    switch await readDocument(source.file, limits) {
    case .failure(let error): throw error
    case .success(let parsed): read = parsed
    }

    let index = await Self.addressIndex(of: read.bytes)

    try requireCurrentAside(generation)

    if isDirty {
      let confirmed =
        await host?.applet(
          self, confirm: discardQuestion(name: displayName, opening: file),
          lifetime: beginQuestion()) == true

      try requireCurrentAside(generation)

      guard confirmed else { throw CancellationError() }
    }

    commitAside(
      file, startDirectory: startDirectory, source: source, read: read, index: index)
  }

  private func commitAside(
    _ file: URL, startDirectory: String, source: ResolvedSource,
    read: (layer: GeoFileLayer, bytes: Data), index: PinAddressIndex
  ) {
    dropUnsavedFromUndo()
    opening?.cancel()
    opening = nil
    openGeneration += 1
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

    adopt(read, index: index, from: source, path: file.path, fitsPins: true, origin: .user)
  }

  private func load(_ file: URL, startDirectory: String) {
    dropUnsavedFromUndo()
    record.startDirectory = startDirectory
    record.path = file.path
    record.bookmark = nil
    restoreWaitsForStart = false

    open(path: file.path, bookmark: nil, fitsPins: true, origin: .user)
  }

  private func open(path: String, bookmark: Data?, fitsPins: Bool, origin: LoadOrigin) {
    opening?.cancel()
    openGeneration += 1
    resetFileState()
    forgetDocument()

    let generation = openGeneration
    let limits = self.limits
    let read = readDocument

    opening = Task { [weak self] in
      let resolved = await SourceResolver.resolve(path: path, bookmark: bookmark)

      guard let self, generation == self.openGeneration, !self.closed else { return }

      switch resolved {
      case .failure(let error):
        self.dropUnsavedFromUndo()
        self.finishOpen(failure: error.errorDescription, origin: origin)

      case .success(let source):
        self.record.bookmark = source.bookmark

        if source.movedFrom != nil {
          self.record.path = source.file.path
          self.resolvedNotice = "Moved. Found at \(source.file.path)."
        }

        let result = await read(source.file, limits)

        guard generation == self.openGeneration, !self.closed else { return }

        switch result {
        case .failure(let error):
          self.dropUnsavedFromUndo()
          self.finishOpen(failure: error.errorDescription, origin: origin)

        case .success(let read):
          let index = await Self.addressIndex(of: read.bytes)

          guard generation == self.openGeneration, !self.closed else { return }

          self.adopt(
            read, index: index, from: source, path: path, fitsPins: fitsPins,
            origin: origin)
        }
      }
    }

    refresh()
    host?.appletDidChange(self)
  }

  /// Forgets the file layer's pins, notices, and counts, as a load that replaces them starts by
  /// doing.
  private func resetFileState() {
    resolvedNotice = nil
    fileFailure = nil
    fileNotices = []
    hiddenFromFile = 0
    fileTruncated = false
    posted.reset()
    filePins = []
    content.removePins(layer: .file)
  }

  /// Takes a parsed file as the document and shows its pins.
  private func adopt(
    _ read: (layer: GeoFileLayer, bytes: Data), index: PinAddressIndex, from source: ResolvedSource,
    path: String, fitsPins: Bool, origin: LoadOrigin
  ) {
    document = read.bytes
    savedDocument = read.bytes
    revision += 1
    accepted = AcceptedBytes(bytes: read.bytes, revision: revision)
    addressIndex = index
    watch(source.file)
    finishOpen(layer: read.layer, fitsPins: fitsPins, origin: origin)

    // The edits were made over the file as it was at close. Save compares with those bytes, so a
    // file changed since then asks before it is overwritten.
    if let unsaved = unsavedFromUndo, unsaved.path == path {
      unsavedFromUndo = nil
      savedDocument = unsaved.base ?? read.bytes
      changedOnDisk = savedDocument != read.bytes
      changedOnDiskOrigin = origin
      replaceDocument(with: unsaved.document, registeringUndo: false, origin: origin)
    } else {
      dropUnsavedFromUndo()
    }
  }

  private func finishOpen(failure: String?, origin: LoadOrigin) {
    opening = nil
    fileNoticeOrigin = origin
    fileFailure = failure ?? "The file could not be opened."
    refresh()
    host?.appletDidChange(self)
  }

  private func finishOpen(layer: GeoFileLayer, fitsPins: Bool, origin: LoadOrigin) {
    opening = nil
    fileNoticeOrigin = origin
    filePins = layer.pins
    shownRange = layer.pins.count...layer.pins.count
    fileNotices = layer.notices(limit: limits.maxPoints)
    count(layer)

    if layer.pins.isEmpty && layer.skippedShapes == 0 && layer.invalidCoordinates == 0 {
      fileNotices.append("The file has no points to show.")
    }

    let accent = fileAccent

    record.fileAccent = accent.rawValue
    showFilePins()

    if fitsPins, let region = GeoRegion.fitting(layer.pins.map(\.coordinate)) {
      record.region = region
      content.show(region: region)
    }

    refresh()
    host?.appletDidChange(self)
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
        AppletNotice(.warning, fileFailure, delivery: paneIsEmpty ? .historyOnly : .message),
        at: 0)
    }

    if let resolvedNotice { notices.append(AppletNotice(.info, resolvedNotice)) }

    if changedOnDisk { notices.append(AppletNotice(.warning, Self.changedOnDiskNotice)) }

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
      alerts.deliver(.warning, failure, from: self, to: host)
    }

    tileFailure = failure
    refresh()
    host?.appletDidChange(self)
  }

  /// True when the file failed and nothing else is on the map: its tiles do not load and no pin
  /// shows. The pane has room to explain itself then.
  private var paneIsEmpty: Bool {
    fileFailure != nil && tileFailure != nil && filePins.isEmpty
  }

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
    guard isDirty else {
      clearFileNow()
      return
    }

    let name = displayName
    let lifetime = beginQuestion()

    asking = Task { [weak self] in
      guard let self else { return }

      defer { asking = nil }

      let request = AppletConfirmation(
        title: "Discard your changes to \u{201C}\(name)\u{201D}?",
        detail: "Clearing the file's pins also drops the pins you have not saved.",
        confirmTitle: "Discard and Clear", cancelTitle: "Cancel")

      guard await host?.applet(self, confirm: request, lifetime: lifetime) == true, !closed else {
        return
      }

      clearFileNow()
    }
  }

  private func clearFileNow() {
    supersedeAside()
    dropUnsavedFromUndo()
    opening?.cancel()
    opening = nil
    openGeneration += 1
    restoreWaitsForStart = false
    resolvedNotice = nil
    fileFailure = nil
    fileNotices = []
    hiddenFromFile = 0
    fileTruncated = false
    filePins = []
    record.path = nil
    record.bookmark = nil
    content.removePins(layer: .file)
    forgetDocument()

    refresh()
    host?.appletDidChange(self)
  }

  /// A drop of one file replaces the file layer. Several files are refused with a message, and the
  /// pane keeps what it showed.
  func handleDrop(_ urls: [URL]) -> Bool {
    guard let file = urls.first else { return false }

    guard urls.count == 1 else {
      let refusal = "Drop one file at a time. The map shows one file in a pane."

      alerts.deliver(.warning, refusal, from: self, to: host)
      raiseRefusedDropBanner(refusal)

      return false
    }

    replaceSource(withDropped: file)

    return true
  }

  // MARK: Applet

  public func start(origin: StartOrigin) {
    guard restoreWaitsForStart, let path = record.path else { return }

    restoreWaitsForStart = false
    open(path: path, bookmark: record.bookmark, fitsPins: false, origin: origin.loadOrigin)
  }

  public func close() {
    closed = true
    listings.endAll(because: "the pane closed")
    endQuestion()
    sourceSwap.cancel()
    aside?.cancel()
    openingFile = nil
    events.close()
    opening?.cancel()
    opening = nil
    editing?.cancel()
    editing = nil
    watcher?.stop()
    watcher = nil
    content.closeEditor()
    undoManager.removeAllActions()
    content.onRegionSettled = nil
    content.onTilesChanged = nil
    content.onMapClicked = nil
    content.onPinSelected = nil
    content.onDrop = nil
    content.onRegionShown = nil
    content.onPlacePicked = nil
    content.hidePlaceSearch()
    places.cancel()
    content.stopObserving()
    content.mapView.delegate = nil
  }

  /// A new generation of control ends every grant, so no listing outlives it.
  public func controlDidChange(_ control: PaneControl) {
    guard control.generation != controlGeneration else { return }

    if controlGeneration != nil {
      listings.endAll(because: "the pane's control changed, so the listing ended")
    }

    controlGeneration = control.generation
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    listings.end(caller, because: "the caller's grant ended, so the listing ended")
    tabOwners.grantEnded(caller)
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    publishedTabs = AppletTabList(
      first: authority.applyingOneTabMarker(to: publishedTabs.first))
    host?.appletTabsDidChange(self, change: .all)
  }

  public func focus() {
    content.window?.makeFirstResponder(content.mapView)
  }

  public func apply(_ palette: ThemePalette) {
    content.apply(palette)
  }

  public func describe() -> AppletDescription {
    let description = savedDescription()

    guard let undo = undoOnlyPart() else { return description }

    return AppletDescription(
      type: description.type, version: description.version, payload: description.payload,
      undoState: AppletUndoState(undo))
  }

  /// The description a layout file holds. A dirty pane's edited document and its base are the undo
  /// part, and the window's save and change check never need them, so this builds neither.
  public func savedDescription() -> AppletDescription {
    // The payload always encodes. The fields are plain values, so a failure is a programming error.
    // A release build falls back to an empty payload, which restores as a default map.
    if let description = try? record.appletDescription() { return description }

    assertionFailure("the map viewer description failed to encode")

    return AppletDescription(
      type: MapViewerDescription.typeID, version: MapViewerDescription.currentVersion,
      payload: .object([:]))
  }

  // MARK: Display

  func refresh() {
    guard !closed else { return }

    var newSegments = [AppletSegment(symbolName: "map", text: Self.name(of: record.style))]

    if let openingFile { newSegments.append(.opening(openingFile)) }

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

    if tileFailure != nil {
      newSegments.append(
        AppletSegment(symbolName: "wifi.exclamationmark", text: "Map not loading", style: .warning))
    }

    segments = newSegments

    // The pane says only what stands in for the map's content: a failure when nothing else is
    // on the map, or the wait while a file opens. Every other notice goes to the status bar once,
    // and stays in its history.
    var lines: [String] = []

    if paneIsEmpty, let fileFailure { lines.append(fileFailure) }

    if opening != nil { lines.append("Opening\u{2026}") }

    content.show(explanation: lines)

    for notice in posted.unposted(statusNotices) {
      alerts.deliver(notice, origin: origin(of: notice), from: self, to: host)
    }
    content.setAccessibilityValue(accessibilitySummary())

    let newTitle = displayName + (isDirty ? " \u{2014} Edited" : "")
    let tab = authority.applyingOneTabMarker(
      to: AppletTab(
        id: publishedTabs.first.id, title: newTitle, details: places.name.map { [$0] } ?? []))

    title = newTitle

    if tab != publishedTabs.first {
      publishedTabs = AppletTabList(first: tab)
      host?.appletTabsDidChange(self, change: .all)
    }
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
struct UnsavedPins: Equatable, Sendable {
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

extension MapViewerApplet {
  nonisolated static let unsavedKey = "unsavedDocument"

  /// True when the pins differ from the file on disk, or a pane with no file holds pins.
  var isDirty: Bool { document != nil && document != savedDocument }

  /// The file's name, or what an unsaved map is called.
  var displayName: String {
    if let path = record.path { return (path as NSString).lastPathComponent }

    return document == nil ? "Map" : "Untitled"
  }

  public var unsavedWork: AppletUnsavedWork? {
    isDirty ? AppletUnsavedWork(label: displayName) : nil
  }

  public func saveUnsavedWork() async -> Bool {
    await save()
  }

  /// Why the pane takes no edit now, or nil when it does.
  enum EditBlock: Equatable {
    /// A file opens or reloads, which leaves the document unsettled. So does a restored pane that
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

  var hasSelectedPin: Bool { content.selectedFilePin != nil }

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
      addsPins: outcome.added > 0)

    shownRange = before.map {
      max(0, $0.lowerBound - outcome.removed)...($0.upperBound + outcome.added)
    }

    return .success(EditOutcome(patch: outcome, changedDocument: true))
  }

  /// The user's edit. A refusal beeps when the pane or the pin has moved on, and says why.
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
      alerts.deliver(.warning, Self.pastTheBound(limit), from: self, to: host)

    case .failure(.patch(let error)):
      if case .notFound = error { NSSound.beep() }

      showFilePins()
      alerts.deliver(
        .warning, error.errorDescription ?? error.localizedDescription, from: self, to: host)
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
  func replaceDocument(
    with next: Data?, registeringUndo: Bool, actionName: String = "", origin: LoadOrigin = .user,
    addsPins: Bool = false
  ) {
    let previous = document

    if registeringUndo {
      let opensGroup = !undoManager.isUndoing && !undoManager.isRedoing

      if opensGroup { undoManager.beginUndoGrouping() }

      undoManager.registerUndo(withTarget: self) { applet in
        applet.replaceDocument(with: previous, registeringUndo: true, actionName: actionName)
      }
      undoManager.setActionName(actionName)

      if opensGroup { undoManager.endUndoGrouping() }
    }

    document = next
    shownRange = nil
    revision += 1
    readOrigin = origin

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

    if epoch == readEpoch { editing = nil }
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

      readRefusal = nil
      fileNoticeOrigin = readOrigin
      filePins = layer.pins
      shownRange = layer.pins.count...layer.pins.count
      fileNotices = layer.notices(limit: limits.maxPoints)
      count(layer)
      addressIndex = outcome.index
      showFilePins()

      if announcesTruncation, layer.truncated {
        alerts.deliver(.warning, Self.pastTheLimit(limits.maxPoints), from: self, to: host)
      }

      announcesTruncation = false
    }

    refresh()
    host?.appletDidChange(self)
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
    host?.appletDidChange(self)
  }

  /// Drops the document and its undo stack, as when another file loads.
  private func forgetDocument() {
    listings.endAll(because: "the map's file changed, so the listing ended")
    editing?.cancel()
    editing = nil
    inFlight = nil
    readEpoch += 1
    revision += 1
    document = nil
    shownRange = 0...0
    savedDocument = nil
    accepted = nil
    readRefusal = nil
    announcesTruncation = false
    changedOnDisk = false
    watcher?.stop()
    watcher = nil
    undoManager.removeAllActions()
  }

  // MARK: Saving

  var canSave: Bool { isDirty || (document != nil && record.path == nil) }

  /// Writes the edits to the file. A pane with no file asks where. A file changed on disk since
  /// the map read it asks before it is overwritten. Returns true when the edits are on disk.
  @discardableResult
  func save() async -> Bool {
    if let saving { return await saving.value }

    let task = Task { await performSave() }
    saving = task
    defer { saving = nil }

    return await task.value
  }

  private func performSave() async -> Bool {
    guard let path = record.path else { return await saveAs() }

    guard let document else { return true }

    let revision = revision

    guard await readAccepts(document, revision: revision) else { return false }

    let generation = openGeneration
    let (url, onDisk) = await readOnDisk(path)

    // The read lasts as long as the file's mount takes to answer. Opening another file, clearing
    // the file, and closing the pane each ask the user to discard the edits first. So a change
    // here means the user gave the edits up, and Save neither asks nor writes.
    guard generation == openGeneration, path == record.path, !closed else { return false }

    if onDisk != savedDocument {
      switch await resolveConflict(displayName, content.window) {
      case .overwrite: break
      case .saveAs: return await saveAs()
      case .revert:
        revert()
        return false
      case .cancel: return false
      }
    }

    return await write(document, to: url, recordingFor: path)
  }

  /// Writes the pins to a new file the user names, and makes it the pane's file.
  @discardableResult
  func saveAs() async -> Bool {
    let suggested = record.path == nil ? "Pins.geojson" : displayName

    guard !waitingForSaveFolder else { return false }

    waitingForSaveFolder = true

    let start = await directoryResolver.panelStart(for: currentDirectory, wait: panelWait)

    waitingForSaveFolder = false

    guard !closed else { return false }

    let folder: String

    switch start {
    case .folder(let directory):
      folder = directory.path

    case .home(let home, let didNotAnswer):
      folder = home.path

      if let didNotAnswer {
        alerts.deliver(
          .info, OpenPanelRequest.didNotAnswerNotice(didNotAnswer), from: self, to: host)
      }
    }

    guard let url = await chooseSaveLocation(suggested, folder, content.window) else {
      return false
    }

    let captured = document
    let revision = revision
    let bytes = captured ?? GeoJSONPatcher.emptyDocument

    guard await readAccepts(captured, revision: revision) else { return false }
    guard await write(bytes, to: url, recordingFor: nil) else { return false }

    record.path = url.path
    record.bookmark = nil
    record.startDirectory = url.deletingLastPathComponent().path

    // An edit that landed during the write stays in the document, so the map stays unsaved.
    if captured == nil, document == nil { document = bytes }

    savedDocument = bytes
    watch(url)
    refresh()
    host?.appletDidChange(self)

    return true
  }

  /// Whether a read accepts the snapshot `bytes` of revision `revision`. Save writes nothing a read
  /// has not accepted. A read of exactly these bytes may be running, and this waits for it off the
  /// main thread. With none running, it reads the snapshot on its own, and never waits on a read
  /// of other bytes, so a stream of edits cannot hold Save back. A refusal is reported, and it
  /// stops the write.
  private func readAccepts(_ bytes: Data?, revision: Int) async -> Bool {
    guard let bytes else { return true }

    if accepted?.revision == revision || accepted?.bytes == bytes { return true }

    let read: Task<ReadOutcome, Never>

    if let inFlight, inFlight.revision == revision {
      read = inFlight.read
    } else {
      read = startRead(of: bytes, revision: revision)
    }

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
        host?.appletDidChange(self)
      }

      alerts.deliver(
        .warning, "Nothing was saved, since the map cannot read these edits: \(reason)", from: self,
        to: host)

      return false
    }
  }

  /// Writes `bytes` to `url`. They become what the map last saved when the pane still shows `path`,
  /// the pane's own path the save started from. That path may be a link, and `url` its resolved
  /// target, so the two are never compared. Save As passes nil, since it records its bytes once the
  /// pane takes the new file.
  private func write(_ bytes: Data, to url: URL, recordingFor path: String?) async -> Bool {
    switch await writeFile(bytes, url) {
    case .success:
      if let path, path == record.path { savedDocument = bytes }

      changedOnDisk = false
      refresh()
      host?.appletDidChange(self)
      host?.appletTabsDidChange(self, change: .all)

      return true

    case .failure(let error):
      alerts.deliver(
        .error,
        "\u{201C}\(url.lastPathComponent)\u{201D} could not be saved: \(error.localizedDescription)",
        from: self, to: host)

      return false
    }
  }

  /// Resolves the file's links and reads its bytes, for a check against what the map last saved or
  /// read.
  ///
  /// It runs on a dispatch queue, not on Swift's cooperative pool. A network mount may never
  /// answer, and a read parked on it would otherwise hold one of the pool's few threads.
  nonisolated static func readSavedFile(at path: String) async -> (url: URL, bytes: Data?) {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()

        continuation.resume(returning: (url, try? Data(contentsOf: url)))
      }
    }
  }

  /// Drops the edits and reads the file as it is on disk.
  func revert() {
    guard let path = record.path else { return }

    open(path: path, bookmark: record.bookmark, fitsPins: false, origin: .reload)
  }

  // MARK: The file on disk

  private func watch(_ url: URL) {
    watcher?.stop()
    watcher = FileWatcher(url: url, policy: .fileOnly) { [weak self] _ in
      self?.fileChangedOnDisk()
    }
  }

  /// The file on disk changed. A pane with no edits reads it again. A pane with edits keeps them
  /// and says so, and Save asks before it overwrites the change. A change that only repeats what
  /// the map last saved or read, as its own save does, is not a change.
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
      let (_, onDisk) = await readOnDisk(path)

      // Another file opened, the file was cleared, or the pane closed while the read ran. The
      // bytes describe a file the pane no longer shows.
      guard generation == openGeneration, path == record.path, !closed else { continue }

      applyDiskChange(onDisk, at: path)
    } while diskChangedDuringCheck
  }

  private func applyDiskChange(_ onDisk: Data?, at path: String) {
    guard onDisk != savedDocument else { return }

    if isDirty {
      changedOnDisk = true
      changedOnDiskOrigin = .reload
      refresh()
    } else {
      open(path: path, bookmark: record.bookmark, fitsPins: false, origin: .reload)
    }
  }

  // MARK: Restore

  /// The undo-only part of a dirty pane's description: the edited bytes, and for a pane with a
  /// file, the bytes the edits were made over and the file's path.
  static func undoState(document: Data, base: Data?, path: String?) -> JSONValue {
    var fields: [String: JSONValue] = [unsavedKey: .string(document.base64EncodedString())]

    if let base { fields[unsavedBaseKey] = .string(base.base64EncodedString()) }

    if let path { fields[unsavedPathKey] = .string(path) }

    return .object(fields)
  }

  /// The undo-only part of the description, or nil when there is nothing for undo to bring back.
  /// It holds the unsaved pins of a dirty pane. A stored part from a build that also kept command
  /// layers is read for its pins and its other fields are ignored.
  func undoOnlyPart() -> JSONValue? {
    undoPartBuilds += 1

    guard isDirty, let document else { return nil }

    return Self.undoState(document: document, base: savedDocument, path: record.path)
  }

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
    alerts.deliver(
      .error,
      "The pins left unsaved when this pane closed could not be restored, since their file did not open.",
      from: self, to: host)
  }

  /// Shows the file layer's pins as the last read gave them. A pin dragged off its place, or one
  /// a refused edit moved, goes back to where the file holds it.
  func showFilePins() {
    let editable = addressIndex.editable

    content.replacePins(layer: .file, pins: filePins, defaultAccent: fileAccent) { pin in
      pin.id.split(separator: ":").first.flatMap { Int($0) }.map(editable.contains) ?? false
    }
  }

  // MARK: Panels

  static let runSavePanel: @MainActor (String, String?, NSWindow?) async -> URL? = {
    name, directory, window in
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    panel.allowedContentTypes = [UTType("public.geojson") ?? .json]
    panel.canCreateDirectories = true

    if let directory { panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true) }

    let response: NSApplication.ModalResponse

    if let window, window.isVisible {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = panel.runModal()
    }

    return response == .OK ? panel.url : nil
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

    let response: NSApplication.ModalResponse

    if let window, window.isVisible {
      response = await alert.beginSheetModal(for: window)
    } else {
      response = alert.runModal()
    }

    switch response {
    case .alertFirstButtonReturn: return .saveAs
    case .alertThirdButtonReturn: return .overwrite
    case NSApplication.ModalResponse(
      rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
      return .revert
    default: return .cancel
    }
  }
}

extension MapViewerApplet: UserFileSourcing {
  public var userFileSource: String? { record.path }

  public func userFileSource(of tab: AppletTabID) -> String? { record.path }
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

extension MapViewerApplet {
  /// The file the pane shows and where it looks. Pins are never published, since their number is
  /// not bounded. The count of the file's pins is.
  public func inspectionSections() -> [AppletInspectionSection] {
    [
      AppletInspectionSection(
        id: "map-viewer", heading: "Map viewer",
        fields: [
          .text("path", "File", record.path),
          .encoded("region", "Stored region", record.region),
          .text("style", "Stored style", "\(record.style)"),
          .text("file-failure", "File failure", fileFailure),
          .text("tile-failure", "Tile failure", tileFailure),
          .number("file-pins", "Pins from the file", filePins.count),
          .text("file-notice-origin", "File notice origin", "\(fileNoticeOrigin)"),
        ])
    ]
  }
}

/// What a map viewer's restore step hands its build: the decoded record, and the unsaved pins an
/// undo reopen carries. The pins' document is decoded from base64 in the step.
struct MapRestoreValue: Sendable {
  let record: MapViewerDescription
  let unsaved: UnsavedPins?

  init(_ description: AppletDescription) throws {
    record = try MapViewerDescription.decode(description)
    unsaved = MapViewerApplet.unsavedPins(in: description)
  }
}
