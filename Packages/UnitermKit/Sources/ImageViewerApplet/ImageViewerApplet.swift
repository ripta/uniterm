import AppKit
import AppletKit
import DirectoryResolution
import HelperHost
import ImageViewerModel
import ImageWire
import SourceAccess
import StatusKit
import Theme
import UniformTypeIdentifiers

/// One image, or the images of one folder, in a tab of an image viewer pane.
///
/// Every load goes through `replace`. The open panel, a drop, the router, and a restore all reach
/// the same path. It finds and opens the source off the main thread, then hands the image's
/// descriptor to the pane's helper. The app never reads image bytes: the helper decodes in its own
/// sandbox and sends pixels the app has checked.
///
/// A file a program sends or shows loads beside the image on screen. The tab swaps at the first
/// decoded frame of a file, or when a folder's scan finds a first image. A file that fails to load
/// leaves the tab's source alone. See `ImageTab+Aside`.
///
/// The tab owns its image, its zoom, its folder place, its animation, its slideshow, its prefetch,
/// and its handles. The pane keeps the list, the selection, the owners, the helper's connection, the
/// bitmap lease, and every report to the host. A tab changes its own state and asks the pane to
/// report it.
///
/// The description holds the source's path and bookmark and the current image's name, never
/// pixels. `savedRecord` reads memory only.
///
/// Stepping, the slideshow, and the prefetch live in extensions beside this file. They share the
/// state below, which is why it is not private.
@MainActor
final class ImageTab: ViewerTab {
  let id: AppletTabID
  let entry: AppletTabEntry

  /// The pane the tab belongs to. It is set before the tab does any work.
  weak var pane: ImageViewerApplet?

  var host: (any AppletHost)? { pane?.host }

  static let untitled = "Image viewer"

  let content: ImageViewerView
  let client: ImageHelperClient

  let bitmapBudget: ImageBitmapBudget
  let lease: ImageBitmapBudget.Lease
  var scanPace: ScanPace
  var slideshowSleep: SlideshowSleep

  /// The results of the commands a controller or a driver ran against this tab. Every tab of a
  /// pane numbers its handles from one counter, so a handle's number names it in the whole pane.
  let remote: ImageViewerRemote

  /// What the last `shown` event delivered for this tab, so an event goes out only when its payload
  /// or its image changes. A driver that attaches gets the current state again.
  var lastEmitted: ShownEmission?

  var record: ImageViewerDescription
  var describesFromRecord: Bool
  var restoreWaitsForStart: Bool
  var closed = false
  var loadOrigin = LoadOrigin.user
  var loading: Task<Void, Never>?

  /// What the current load reads its file from, when it was handed one.
  private(set) var currentSource: SourceFile?

  /// Renews the bookmark of the tab's file once the image is shown.
  private let bookmarkRenewal = BookmarkRenewal()

  /// Set when the last load could not check the tab's path or bookmark, so the pane offers to try
  /// again.
  var lookupUnanswered = false

  var loadGeneration = 0

  /// The file loading beside the one on screen, and the load that waits for it. A later load
  /// supersedes both. See `ImageViewerApplet+Aside`.
  var aside: ImageAside?
  var asideTask: AsideLoad?
  var asideGeneration = 0

  /// The read grant of a program's load that has taken the tab and not yet settled. See
  /// `ImageTab+DrivenLoad`.
  var drivenLoad: ReadGrantWatch?

  /// The generation of the scan that load started, while it is the tab's scan.
  var drivenScan: Int?

  /// True once a driven load's listing ended with its grant, before the folder was listed to the
  /// end. A Reload that lists the folder clears it.
  var listingStopped = false

  /// The display source a driven load left undecoded when its grant ended. Its late answers are
  /// dropped.
  ///
  /// Source numbers never repeat, so it stays set across later loads until that answer arrives. A
  /// later image may open, or show from the cache, while the dropped decode is still in flight.
  var droppedSource: UInt32?

  /// True from the moment the pane opens the shown image in the helper again, as after the helper
  /// lost its source, until the helper answers. The answer replaces the source the image on
  /// screen is bound to.
  var reopeningShown = false

  /// True when the helper lost the shown source while a step was opening another image.
  var shownSourceLost = false
  var resizeCheck: Task<Void, Never>?

  /// True once a hidden tab's image was taken back for another tab. Showing the tab loads it again.
  var backdropReclaimed = false

  /// True when the helper lost the shown source while the tab was hidden. The source opens again
  /// when the tab returns, so a hidden tab never starts a helper for itself.
  var needsReopen = false

  /// True once a load or an aside has opened its source a second time after the helper lost it. A
  /// source lost twice fails, so a helper that keeps crashing never loops.
  var loadReopened = false

  /// What the helper decodes. It is a fact about the pane's helper, so the pane keeps it.
  var types: SupportedImageTypes { pane?.types ?? SupportedImageTypes() }
  var phase = Phase.empty

  var folder: OpenedFolder? {
    didSet {
      guard let folder, let path = record.path else { return }

      // A folder that may hold a link is noted as the empty path when the system named none,
      // which no read scope holds.
      readFolders[path, default: []].insert(folder.realPath ?? "")
    }
  }

  /// The real paths of the folders listed as each source path. The names the tab shows come from
  /// them, and a link left at the path leads a listing anywhere.
  private(set) var readFolders: [String: Set<String>] = [:]

  var openFile: OpenedImageFile?
  var listing = ImageListing(sort: .name)
  var folderNotListed = false
  var notListedNoticePosted = false
  /// Ends the words of a Reload Folder whose listing is still out.
  var reloadWaitOver: (@MainActor () -> Void)?
  var scanTask: Task<Void, Never>? {
    didSet {
      guard scanTask == nil else { return }

      endReloadWait()
      settleDrivenLoad()
      resumeSettleWaiters()
    }
  }
  var scanGeneration = 0
  var reloadBuffer: [ListedImage]?

  /// How many images the scan under way, or the last one, left out for their names.
  var scanLeftOut = 0
  var scannedOrder: (sort: ImageSort, images: [ListedImage])?
  var sortGeneration = 0

  /// The image a restore or a reload wants back when only the scan can find it.
  var landing: WantedImage?

  /// What is on screen, and the bytes the bitmap budget holds for it.
  struct Shot {
    var name: String
    var modified: Double?
    var info: SourceInfo
    var image: CGImage
    var pixels: PixelSize
    var space: OutputSpace
    var bytes: Int

    /// The real path of the descriptor the image was opened from.
    var realPath: String?
  }

  var shot: Shot?

  /// The source the helper last opened for the pane to show.
  var info: SourceInfo?

  /// The name and modification time of the image the display source was opened for.
  var sourceName: String?
  var sourceModified: Double?
  var sourceRealPath: String?

  /// The image the slideshow selected last, so a stop can withdraw its open.
  var slideName: String?

  /// The image whose load last finished, shown or failed. `loadingName` is the one in progress.
  /// The selection may be ahead of both while the user holds a key.
  var committedName: String?
  var loadingName: String?
  var navTask: Task<Void, Never>?
  var navGeneration = 0
  var travelsForward = true

  /// The image a step asked for and could not check. The selection is on it, and the pane keeps the
  /// image it shows. Nothing asks for it again until the user does.
  var uncheckedName: String? {
    didSet { if uncheckedName == nil { content.hideNotice() } }
  }

  /// Set once the pane has listed a moved or replaced folder again on its own, until an image of it
  /// opens. A folder that keeps changing is then reported, not followed without end.
  var relisted = false

  /// Finds the folder again, and the image a step was after when it was gone.
  var relisting: Task<Void, Never>?
  var stepAfterRelist: String?

  /// True from the moment the folder is found gone until it has been listed again. A step then
  /// only says which image the new listing should show.
  var relistPending = false

  /// True while the words the pane shows are about its folder, so Try Again lists it afresh.
  var folderLost = false

  /// Why the folder of a single file could not be checked, when that is why it is not listed.
  var folderUnchecked: String?

  var cache = FitCache<Shot>()

  /// The tiles of a zoomed image, the level they are cut from, and the last viewport that showed
  /// some. A refused zoom goes back to that viewport.
  var tiles = TileCache<TileImage>(capacity: 1)
  var tileLevel: TileLevel?
  var lastGood: ZoomViewport?
  var tileDenied: Set<TileKey> = []

  /// True while a load takes the pane back to fit. The prefetch waits until the load has chosen
  /// its image.
  var leavingZoom = false
  var prefetch: PrefetchJob? {
    didSet { if prefetch == nil { resumeSettleWaiters() } }
  }

  var prefetchTask: Task<Void, Never>? {
    didSet {
      guard prefetchTask == nil else { return }

      prefetchCopy = nil
      resumeSettleWaiters()
    }
  }

  /// The copy that the running prefetch waits for.
  var prefetchCopy: PrefetchCopy?
  var prefetchFailed: Set<String> = []

  /// Copies an image of another drive than the startup disk. Tests replace it to hold a copy.
  var copyImage: @Sendable (OpenedImageFile, LocalCopy.Held, () -> Bool) throws -> OpenedImageFile =
    { file, held, isCancelled in try file.localCopy(held: held, isCancelled: isCancelled) }

  /// Opens the file a prefetch asks for. Tests replace it to hold the open.
  var prefetchOpener:
    @Sendable (OpenedFolder, String) async -> Result<OpenedImageFile, FolderFailure> =
      { folder, name in
        // Nobody waits to see it yet, so it runs behind what a step asks for.
        await SourceLoader.openImage(in: folder, named: name, ask: SourceAsk(isRenewal: true))
      }

  var isPlaying = false
  var slideshowTask: Task<Void, Never>?

  /// How a step's wait is timed before the status bar names the image. Tests release it by hand.
  var openingSleep: SlideshowSleep = ImageTab.realSleep

  /// The image a step waits for, and whether it has waited long enough to be named.
  var openingWait: (name: String, task: Task<Void, Never>, isSlow: Bool)?

  private let openingRedraw = OpeningRedraw()
  static let openingDelay = Duration.milliseconds(500)

  var plan = AnimationPlan(delays: [0])
  var frames: [Int: Frame] = [:]
  var currentFrame = 0
  var waitingFor: Int?
  var playing: Task<Void, Never>?

  /// Set while the pane's view is off screen, as in a closed window. `isOffScreen` adds the case of
  /// a tab that is not the selected one, which needs no call to be true. See `leaveScreen`.
  private var leftScreen = false

  /// True while the tab is not on screen: it is not the selected one, or the pane's view is off
  /// screen. A restored tab nobody selected is off screen from the start, so no gate on running work
  /// depends on a call someone can forget.
  var isOffScreen: Bool { leftScreen || (pane != nil && !isSelectedTab) }

  var isSelectedTab: Bool { pane?.selected === self }

  /// The longer side the animation's frames are decoded at while the pane is zoomed past what a fit
  /// frame shows, or nil while frames are fit size. Frames made for another level are stale.
  var zoomLevel: Int?

  /// True from the moment a zoomed animation is left for another image until the next image is
  /// chosen. The old animation stays on screen and asks for nothing.
  var framesFrozen = false

  /// Frames kept ahead of the one showing. The bitmap budget can cut it to none.
  static let framesAhead = 2

  /// Whether the pane shows more than a fit. A pane that does never prefetches.
  var isZoomedPastFit = false {
    didSet { client.isZoomedPastFit = isZoomedPastFit }
  }

  enum Phase: Equatable {
    case empty
    case opening
    case showing
    case problem(PaneMessage)
  }

  struct Frame {
    var image: CGImage
    var bytes: Int

    /// The decode level of the zoom the frame was made for, or nil for a frame at fit size.
    var zoomLevel: Int?
  }

  /// An empty tab that starts in `startDirectory`. The directory is explicit, and the tab never
  /// reads it from another one.
  init(
    id: AppletTabID = .make(), startDirectory: String?, connection: ImageHelperConnection,
    bitmapBudget: ImageBitmapBudget, lease: ImageBitmapBudget.Lease, numbers: HandleNumbers,
    scanPace: ScanPace = ScanPace(),
    slideshowSleep: @escaping SlideshowSleep = ImageTab.realSleep
  ) {
    self.id = id
    entry = AppletTabEntry(id: id, title: Self.untitled)
    record = ImageViewerDescription(startDirectory: startDirectory)
    restoreWaitsForStart = false
    describesFromRecord = false
    keptState = KeptRecord(record)

    content = ImageViewerView(frame: .zero)
    client = ImageHelperClient(connection: connection)
    remote = ImageViewerRemote(numbers: numbers)
    self.bitmapBudget = bitmapBudget
    self.scanPace = scanPace
    self.slideshowSleep = slideshowSleep
    self.lease = lease

    wire()
    refresh()
  }

  /// A tab built from a saved record. Nothing reads its file until it is first selected.
  init(
    id: AppletTabID = .make(), restored value: ImageRestoreValue,
    connection: ImageHelperConnection, bitmapBudget: ImageBitmapBudget,
    lease: ImageBitmapBudget.Lease, numbers: HandleNumbers,
    scanPace: ScanPace = ScanPace(), slideshowSleep: @escaping SlideshowSleep = ImageTab.realSleep
  ) {
    self.id = id
    entry = AppletTabEntry(id: id, title: value.record.current ?? Self.untitled)
    record = value.record
    restoreWaitsForStart = value.record.path != nil
    describesFromRecord = true
    keptState = KeptRecord(record: value.record, tree: value.tree)

    content = ImageViewerView(frame: .zero)
    client = ImageHelperClient(connection: connection)
    remote = ImageViewerRemote(numbers: numbers)
    self.bitmapBudget = bitmapBudget
    self.scanPace = scanPace
    self.slideshowSleep = slideshowSleep
    self.lease = lease
    listing = ImageListing(sort: value.record.sort)

    wire()
    refresh()
  }

  /// The record the tab saves, as the layout file holds it. A change check copies a tree and
  /// encodes nothing. A tab restored from a file and never loaded keeps the tree it was read from.
  private var keptState: KeptRecord<ImageViewerDescription>

  var kept: JSONValue { keptState.tree }

  /// The record the tab saves now.
  var savedRecord: ImageViewerDescription { record }

  /// Brings the kept record up to date. True when it changed, so the pane moves its revision.
  func syncSaved() -> Bool {
    keptState.sync(to: savedRecord)
  }

  /// The tab's name in the bar and the pane's title. A restored tab nobody selected has no current
  /// image yet, so a file's name comes from its saved path.
  var title: String {
    if let current = record.current { return current }

    guard record.kind != .folder, let path = record.path else { return Self.untitled }

    return (path as NSString).lastPathComponent
  }

  /// The file name the tab shows or loads, for a notice that names its tab.
  var shownFileName: String? {
    record.current ?? record.path.map { ($0 as NSString).lastPathComponent }
  }

  /// The origin of the tab's first read when the user made the tab. A reopened tab sets it, since
  /// Reopen Closed Tab is the user's act whatever origin the pane started with.
  var userStartOrigin: StartOrigin?

  /// True while the tab shows no source and loads none, which is an empty tab a first open fills.
  /// A tab a program's show is filling holds a load before it holds a source, so it is not empty.
  var holdsNothing: Bool { record.path == nil && !loadInFlight }

  /// The open file's folder, a folder source's own path, else the directory the tab started in, as
  /// held. Nothing checks that any of them exists.
  var currentDirectory: String? {
    if let path = record.path,
      let folder = AppletDirectory.absolute(
        record.kind == .folder ? path : (path as NSString).deletingLastPathComponent)
    {
      return folder
    }

    return AppletDirectory.absolute(record.startDirectory)
  }

  var palette = ThemePalette.latte

  private func wire() {
    content.onOpen = { [weak self] in self?.pane?.openPanelForNewTab() }
    content.onRetry = { [weak self] in self?.retry(atUsersWord: true) }
    content.onDrop = { [weak self] urls in self?.pane?.handleDrop(urls) ?? false }
    content.onGeometryChange = { [weak self] in self?.geometryChanged() }
    content.onKey = { [weak self] key in self?.handle(key: key) ?? false }
    content.onViewportChange = { [weak self] _ in self?.viewportChanged() }
    content.onPinchBegin = { [weak self] in self?.stopSlideshow() }
    client.onEvent = { [weak self] event in self?.handle(event) }
  }

  var shownPixels: PixelSize? { shot?.pixels }
  var shownSpace: OutputSpace? { shot?.space }

  // MARK: Source

  /// Shows the file of `source`, or its first image when it is a folder, in place of what the tab
  /// shows.
  /// A playing slideshow or animation stops. Nothing here touches the disk, so a missing or
  /// unreadable source shows its message in the tab.
  func replace(with source: SourceFile, startDirectory: String) {
    let file = source.url

    supersedeAside()

    record = ImageViewerDescription(
      startDirectory: startDirectory, path: file.path, sort: record.sort)
    describesFromRecord = false
    restoreWaitsForStart = false

    begin(path: file.path, bookmark: nil, wanted: nil, origin: .user, source: source)
  }

  /// Opens a source by path, as the user named it or a restore stored it.
  func begin(
    path: String, bookmark: Data?, wanted: WantedImage?, origin: LoadOrigin,
    source: SourceFile? = nil, ask: SourceAsk = SourceAsk()
  ) {
    let storedKind = record.kind
    let sort = record.sort
    let supported = types

    guard let sources = pane?.sources else { return }

    startLoading(wanted: wanted, origin: origin, reading: source) {
      await SourceLoader.load(
        path: path, bookmark: bookmark, storedKind: storedKind, wanted: wanted, sort: sort,
        types: supported, source: source, sources: sources, ask: ask)
    }
  }

  /// Asks again for a file that could not be looked at again, through a helper, and at once when
  /// the user asked. False when that is not why the tab shows none.
  func tryAgain(atOnce: Bool) -> Bool {
    guard let path = record.path else { return false }

    let source = currentSource?.retried(atOnce: atOnce)

    guard source != nil || lookupUnanswered else { return false }

    begin(
      path: path, bookmark: record.bookmark,
      wanted: record.current.map { WantedImage(name: $0, modified: record.currentModified) },
      origin: .user, source: source, ask: SourceAsk(again: atOnce))

    return true
  }

  /// The one place a source loads in place: a restore, a retry, and a new pane's first file. The
  /// pane shows nothing of what it showed while it loads. A load that was running is replaced, and
  /// so is every command still waiting on it. A file the pane swaps to while it shows another loads
  /// aside instead.
  func startLoading(
    wanted: WantedImage?, origin: LoadOrigin, reading source: SourceFile?,
    load: @escaping @Sendable () async -> Result<LoadedSource, SourceLoadFailure>
  ) {
    resetForLoad(wanted: wanted, origin: origin, keeping: nil, reading: source)

    let generation = loadGeneration

    loading = Task { [weak self] in
      let result = await load()

      guard let self, generation == self.loadGeneration, !self.closed else { return }

      self.loading = nil
      self.finishLoading(result, wanted: wanted)
    }
  }

  /// Drops what the pane shows and every command still waiting on it, so a new source can load.
  /// `handle` is the one command whose wait carries over to the new source. `source` is what the
  /// new source reads its file from. Every change of source comes through here, so the tab never
  /// asks again for a file it no longer shows.
  func resetForLoad(
    wanted: WantedImage?, origin: LoadOrigin, keeping handle: Int?, reading source: SourceFile?
  ) {
    exitZoom()
    loading?.cancel()
    bookmarkRenewal.cancel()
    currentSource = source
    lookupUnanswered = false
    loadGeneration += 1
    loadOrigin = origin
    drivenLoad = nil
    drivenScan = nil
    listingStopped = false
    stopSlideshow()
    clearImage()
    backdropReclaimed = false
    cancelNavigation()

    folder = nil
    openFile = nil
    listing = ImageListing(sort: record.sort)
    folderNotListed = false
    folderUnchecked = nil
    relisted = false
    folderLost = false
    shownSourceLost = false
    notListedNoticePosted = false
    committedName = nil
    prefetchFailed = []
    landing = wanted
    phase = .opening
    remote.supersedeAll(except: handle)
    lastEmitted = nil
    refresh()
  }

  private func finishLoading(
    _ result: Result<LoadedSource, SourceLoadFailure>, wanted: WantedImage?
  ) {
    describesFromRecord = false

    switch result {
    case .failure(let failure):
      landing = nil
      var offersRetry = false

      // A drive that did not answer may answer the next time.
      if case .unchecked = failure { offersRetry = true }

      lookupUnanswered = offersRetry

      phase = .problem(
        PaneMessage(
          text: failure.localizedDescription, offersOpen: true, offersRetry: offersRetry))
      notify(.warning, failure.localizedDescription, delivery: .historyOnly)
      failRemote(failure.remoteCode, path: record.path)
      refresh()

    case .success(let loaded):
      adopt(loaded, image: loaded.image, decoded: nil)
    }
  }

  private func renewBookmark(of source: ResolvedSource) {
    guard let sources = pane?.sources else { return }

    bookmarkRenewal.start(source, using: sources) { [weak self] renewed in
      guard let self, !closed, record.bookmark == source.bookmark else { return }

      record.bookmark = renewed
      refresh()
    }
  }

  /// Takes a source that has loaded. The image, when it is known now, shows at once: from `decoded`
  /// when an aside load already decoded it, and through the helper otherwise.
  func adopt(_ loaded: LoadedSource, image: OpenedImageFile?, decoded: Shot?) {
    record.bookmark = loaded.resolved.bookmark
    record.kind = loaded.kind
    renewBookmark(of: loaded.resolved)

    if let movedFrom = loaded.resolved.movedFrom {
      record.path = movedFrom
      notify(.info, "Moved. Found at \(movedFrom).", delivery: .message)
    }

    folder = loaded.folder
    folderNotListed = loaded.folderNotListed
    folderUnchecked = loaded.folderUnchecked
    listing = ImageListing(sort: record.sort)

    // Nothing watches an image's file, so the pane says once that its path holds another now.
    if loaded.replacedSinceOpen, let name = image?.name {
      notify(
        .info,
        "\u{201C}\(name)\u{201D} was replaced by another file as it opened. This is the image as it was.",
        delivery: .message)
    }

    if let file = image {
      landing = nil
      listing.seed(ListedImage(name: file.name, modified: file.modified))

      if let decoded, reserve(decoded.bytes) {
        if client.select(source: decoded.info.source) {
          openFile = file
          sourceRealPath = file.realPath

          display(FitCache<Shot>.Entry(name: file.name, modified: file.modified, value: decoded))
        } else {
          bitmapBudget.giveBack(decoded.bytes, lease: lease)
          show(file: file)
        }
      } else {
        show(file: file)
      }
    }

    if loaded.folderNotListed {
      listing.finish()
      postNotListedNotice()
    } else {
      startScan()

      // A driver's open is watched before its source loads, so its listing is noted here.
      if drivenLoad != nil { drivenScan = scanGeneration }
    }

    refresh()
  }

  func postNotListedNotice() {
    guard !notListedNoticePosted else { return }

    notListedNoticePosted = true

    let name = record.current.map { "\u{201C}\($0)\u{201D}" } ?? "this image"

    let why =
      folderUnchecked.map { "It could not be checked. \($0)" }
      ?? "macOS may be protecting the folder."

    notify(
      .warning,
      "The folder of \(name) could not be listed, so only this image is shown. \(why)",
      delivery: .message)
  }

  /// Starts showing `file`, copied first when its drive asks for that. What the pane showed stays on
  /// screen until the new image arrives.
  func show(file: OpenedImageFile) {
    guard needsCopy(file) else {
      decode(file)
      return
    }

    record.current = file.name
    record.currentModified = file.modified
    loadingName = file.name

    if phase != .showing { phase = .opening }

    readToShow(file)
    refresh()
  }

  /// Hands `file` to the helper as the image it decodes. A file of another drive than the startup
  /// disk comes through `readable` first. The helper then holds no file that a dead drive can hold,
  /// except where the disk had no room for a copy.
  func decode(_ file: OpenedImageFile) {
    shownSourceLost = false
    openFile = file
    sourceName = file.name
    sourceModified = file.modified
    sourceRealPath = file.realPath
    record.current = file.name
    record.currentModified = file.modified
    loadingName = file.name
    info = nil
    loadReopened = false
    needsReopen = false

    stopAnimating()
    dropFrames()
    framesFrozen = false

    if phase != .showing { phase = .opening }

    refresh()
    client.open(file, role: .display)
  }

  /// Opens the shown image again, as after a helper crash. `atUsersWord` is false when the tab
  /// does so on its own.
  func retry(atUsersWord: Bool) {
    if atUsersWord, folderLost {
      startOver()
      return
    }

    // The relist under way shows an image when it ends.
    if relistPending { return }

    if tryAgain(atOnce: atUsersWord) { return }

    if let current = listing.current, folder != nil || openFile != nil {
      beginLoad(of: current, bypassCache: true, ask: SourceAsk(again: atUsersWord))
      return
    }

    if let path = record.path {
      begin(
        path: path, bookmark: record.bookmark,
        wanted: record.current.map { WantedImage(name: $0, modified: record.currentModified) },
        origin: .user)
    }
  }

  // MARK: Helper events

  private func handle(_ event: HelperEvent) {
    guard !closed else { return }

    defer {
      resumeAsideDecode()
      resumeSettleWaiters()
    }

    switch event {
    case .types(let identifiers):
      pane?.updateTypes(identifiers)

    case .opened(let opened):
      info = opened

      if reopeningShown {
        reopeningShown = false
        shot?.info = opened
      }

      plan = AnimationPlan(delays: opened.frameDelays)
      currentFrame = 0
      reapPrefetch()
      requestStill()
      refresh()

    case .prefetchOpened(let opened):
      prefetchOpened(opened)

    case .prefetchDropped(let request):
      prefetchDropped(request)

    case .prefetchOpenFailed(let source, let text):
      prefetchOpenFailed(source, text)

    case .asideOpened(let opened):
      asideOpened(opened)

    case .asideOpenFailed(let source, let kind, let text):
      asideOpenFailed(source, kind, text)

    case .asideDropped(let request):
      asideDropped(request)

    case .image(let request, let header, let pixels):
      received(request, header, pixels)

    case .failed(let request, let kind, let text):
      failed(request, kind, text)

    case .refused(let request, let text):
      if request.kind == .aside {
        asideRefused(request, text)
      } else if request.kind == .prefetch {
        prefetchLost(text)
      } else if request.kind == .tile {
        zoomRefused(text)
      } else if isZoomedFrame(request) {
        zoomedFrameLost(request, text)
      } else if request.kind == .still {
        problem(text, offersRetry: true)
      } else {
        stopAnimating()
      }

    case .sent(let request):
      requestSent(request)

    case .sourcesLost:
      sourcesLost()

    case .ended(let reason, let lost):
      if endAsideOnHelperEnd(reason, lost: lost) {
        reopenShownSource()
        break
      } else if lost?.kind == .aside {
        // The aside's own timer ended the load before the helper's end arrived. The loss is still
        // the aside's, so the outcome matches the other order.
        reopenShownSource()
      } else if lost?.kind == .prefetch, !(prefetch?.promoted ?? false) {
        helperLostDuringPrefetch()
      } else if let lost, lost.kind == .tile || isZoomedFrame(lost), phase == .showing, shot != nil
      {
        zoomEnded(reason)
      } else {
        ended(reason)
      }
    }
  }

  private var imageName: String { record.current ?? title }

  private func ended(_ reason: HelperEnd) {
    if let failing = loadingName ?? sourceName { committedName = failing }

    clearImage()
    stopAnimating()

    problem(
      Self.endedText(reason, name: imageName), offersRetry: reason.offersRetry,
      code: Self.endedCode(reason))
  }

  /// What the pane says when the helper ended while it decoded the image named `name`.
  static func endedText(_ reason: HelperEnd, name: String) -> String {
    let name = "\u{201C}\(name)\u{201D}"

    switch reason {
    case .crashed:
      return "The image decoder stopped while showing \(name). A damaged file can cause this."

    case .unresponsive:
      return "The image decoder stopped responding while showing \(name)."

    case .overranTimeBound:
      return "\(name) took longer to decode than uniterm allows, so it is past the limit."

    case .overFootprint:
      return
        "\(name) needs more memory than uniterm lets an image decoder use, so it is past the limit."

    case .misbehaved:
      return "The image decoder sent something uniterm refused while showing \(name)."

    case .versionMismatch:
      return ImageProtocol.mismatchText

    case .unavailable(let reason):
      return reason
    }
  }

  static func endedCode(_ reason: HelperEnd) -> ImageRemoteFailure {
    switch reason {
    case .overranTimeBound, .overFootprint: return .limit
    default: return .decoderFailed
    }
  }

  private func failed(_ request: DecodeRequest?, _ kind: FailureKind, _ text: String) {
    // A failed open of a dropped source never arrives, since the connection delivers one only for
    // the source the tab shows.
    if let request, request.source == droppedSource {
      droppedSource = nil
      return
    }

    if let request, request.kind == .aside {
      asideDecodeFailed(request, kind, text)
      return
    }

    if let request, request.kind == .prefetch {
      prefetchLost(text)
      return
    }

    if let request, request.kind == .tile, kind != .staleSource {
      zoomRefused(text)
      return
    }

    if let request, isZoomedFrame(request), kind != .staleSource {
      zoomedFrameLost(request, text)
      return
    }

    switch kind {
    case .staleSource:
      guard let request, request.source == info?.source else { return }

      // An image that was loading is asked for again. Otherwise the one on screen is.
      if loadingName != nil, let current = listing.current {
        beginLoad(of: current, bypassCache: true)
      } else {
        loadShownAgain()
      }

    case .noSource:
      problem(text, offersRetry: true)

    case .unsupportedFormat, .unreadable, .limit:
      if let request, request.kind == .frame {
        stopAnimating()
        return
      }

      let code: ImageRemoteFailure

      switch kind {
      case .unsupportedFormat: code = .unsupported
      case .limit: code = .limit
      default: code = .unreadable
      }

      problem(text, offersRetry: false, code: code)
    }
  }

  /// Shows `text` in place of the image. The load in progress, if any, is finished.
  func problem(
    _ text: String, offersRetry: Bool, code: ImageRemoteFailure = .decoderFailed
  ) {
    if let loadingName { committedName = loadingName }

    loadingName = nil
    phase = .problem(PaneMessage(text: text, offersOpen: true, offersRetry: offersRetry))
    notify(.warning, text, delivery: .historyOnly)
    failRemote(code, path: sourceRealPath)
    refresh()
    pump()
  }

  // MARK: Decoding

  private func requestedLongerSide(for info: SourceInfo) -> Int {
    let native = PixelSize(width: Int(info.width), height: Int(info.height))
    let displayed = content.displayedPixels(for: native, actualScale: info.actualScale)

    guard displayed.longer > 0 else { return min(native.longer, 2048) }

    return FitMath.requestedLongerSide(displayed: displayed, native: native)
  }

  func fitLongerSide(of info: SourceInfo) -> Int {
    requestedLongerSide(for: info)
  }

  private func requestStill() {
    guard let info else { return }

    client.decode(maxPixel: requestedLongerSide(for: info), frame: currentFrame, kind: .still)
  }

  private func received(_ request: DecodeRequest, _ header: ImageHeader, _ pixels: Data) {
    if request.source == droppedSource {
      droppedSource = nil
      return
    }

    if request.kind == .aside {
      asideArrived(request, header, pixels)
      return
    }

    if request.kind == .prefetch {
      prefetchArrived(request, header, pixels)
      return
    }

    if request.kind == .tile {
      tileArrived(request, header, pixels)
      return
    }

    guard let info, request.source == info.source else { return }

    let native = PixelSize(width: Int(info.width), height: Int(info.height))

    guard let image = BitmapFactory.makeImage(header, pixels: pixels) else {
      problem("The image could not be shown.", offersRetry: false)
      return
    }

    let size = PixelSize(width: Int(header.width), height: Int(header.height))

    if request.kind == .frame {
      store(frame: Int(header.frame), request: request, image: image, bytes: pixels.count)
      return
    }

    let sameImage = shot?.name == sourceName

    // A sharper backdrop for a zoomed animation must not replace the zoomed frame on screen.
    let keepsZoomedFrames = sameImage && plan.isAnimated && zoomLevel != nil

    if !keepsZoomedFrames { dropFrames() }

    retireShown(keeping: sourceName)

    guard reserve(pixels.count) else {
      problem(
        "There is not enough memory to show \u{201C}\(imageName)\u{201D} right now. Close an image pane and retry.",
        offersRetry: true, code: .limit)
      return
    }

    if !keepsZoomedFrames { currentFrame = Int(header.frame) }

    shot = Shot(
      name: sourceName ?? imageName, modified: sourceModified, info: info, image: image,
      pixels: size, space: header.space, bytes: pixels.count, realPath: sourceRealPath)
    committedName = sourceName
    loadingName = nil
    phase = .showing

    if !keepsZoomedFrames {
      content.show(
        image: image, native: native, actualScale: info.actualScale, hdr: header.space.isHDR,
        keepingZoom: sameImage)
      frames[currentFrame] = Frame(image: image, bytes: 0)
    }

    refresh()

    if plan.isAnimated {
      startAnimating()
      fillWindow()
    }

    shownSettled()
    viewportChanged()
  }

  /// Reserves `bytes` in the bitmap budget. The images a pane keeps beside the one on screen give
  /// way first, so a pane can always show the image the user asked for.
  ///
  /// Only a tab on screen then takes the backdrop of the tab that was selected longest ago, in
  /// this pane or another. That tab keeps its record and loads its image again when it is
  /// selected. A hidden tab never takes another hidden tab's image.
  func reserve(_ bytes: Int) -> Bool {
    if bitmapBudget.reserve(bytes, lease: lease) { return true }

    releaseCache()

    if bitmapBudget.reserve(bytes, lease: lease) { return true }

    guard !isOffScreen else { return false }

    while bitmapBudget.hidden.releaseOldest() {
      if bitmapBudget.reserve(bytes, lease: lease) { return true }
    }

    return false
  }

  /// A hidden tab's image, taken back to make room for a tab that is on screen. The tab keeps its
  /// record, its listing, and its place, and loads the image again when it returns. Until then it
  /// says it is opening.
  func reclaimBackdrop() {
    guard !closed, isOffScreen, shot != nil || !cache.isEmpty else { return }

    backdropReclaimed = true
    clearImage()
    content.show(
      message: PaneMessage(text: openingText, offersOpen: false, offersRetry: false))
  }

  /// What the pane says in place of an image it is opening. It names the drive when that is not the
  /// startup disk.
  private var openingText: String {
    pane?.sources.reads.openingText(of: openingPath) ?? "Opening\u{2026}"
  }

  private var openingPath: String? {
    guard record.kind == .folder, let folder = record.path, let current = record.current else {
      return record.path
    }

    return (folder as NSString).appendingPathComponent(current)
  }

  /// Draws the words once more for an open whose drive a link may still hide from them.
  private func redrawOpeningWords() {
    var opens: [String] = []

    if phase == .opening, let openingPath { opens.append(openingPath) }

    if let aside { opens.append(aside.file.path) }

    guard !opens.isEmpty, let reads = pane?.sources.reads else { return openingRedraw.end() }

    openingRedraw.after(opens, in: reads) { [weak self] in self?.refresh() }
  }

  /// Puts what the pane shows aside. A different image becomes the previous one, which the cache
  /// keeps. The same image, decoded again at another size, gives its bytes back.
  func retireShown(keeping next: String?) {
    guard let old = shot else { return }

    shot = nil

    if old.name == next {
      bitmapBudget.giveBack(old.bytes, lease: lease)
      return
    }

    let entry = FitCache<Shot>.Entry(name: old.name, modified: old.modified, value: old)

    if let evicted = cache.keepPrevious(entry) {
      bitmapBudget.giveBack(evicted.value.bytes, lease: lease)
    }
  }

  func releaseCache() {
    for entry in cache.removeAll() {
      bitmapBudget.giveBack(entry.value.bytes, lease: lease)
    }
  }

  /// Releases the bitmap the budget holds for the image on screen, and the frames behind it.
  func clearImage() {
    framesFrozen = false
    resizeCheck?.cancel()
    stopAnimating()
    dropFrames()
    releaseCache()
    prefetchTask?.cancel()
    prefetchTask = nil
    prefetch = nil

    if let old = shot { bitmapBudget.giveBack(old.bytes, lease: lease) }

    resetZoomState()
    shot = nil
    info = nil
    sourceName = nil
    sourceModified = nil
    sourceRealPath = nil
    loadingName = nil
    plan = AnimationPlan(delays: [0])
    content.show(message: PaneMessage(text: "", offersOpen: false, offersRetry: false))
    syncHiddenBackdrop()
  }

  func dropFrames() {
    for frame in frames.values {
      bitmapBudget.giveBack(frame.bytes, lease: lease)
    }

    frames = [:]
    waitingFor = nil
  }

  // MARK: Resize

  func geometryChanged() {
    if shot != nil { viewportChanged() }

    guard phase == .showing, shot != nil, loadingName == nil else { return }

    resizeCheck?.cancel()
    resizeCheck = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(120))

      guard !Task.isCancelled, let self else { return }

      self.sharpenIfNeeded()
    }
  }

  private func sharpenIfNeeded() {
    guard let held = shot, phase == .showing, loadingName == nil else { return }

    let native = PixelSize(width: Int(held.info.width), height: Int(held.info.height))
    let displayed = content.displayedPixels(for: native, actualScale: held.info.actualScale)

    guard FitMath.needsSharperDecode(held: held.pixels, displayed: displayed, native: native) else {
      return
    }

    guard client.source?.source == held.info.source, info?.source == held.info.source else {
      loadShownAgain()
      return
    }

    requestStill()
  }

  // MARK: Animation

  var isAnimating: Bool { playing != nil }

  /// The animation frame on screen.
  var frameIndex: Int { currentFrame }

  func startAnimating() {
    guard plan.isAnimated, !isOffScreen, !closed, playing == nil else { return }

    fillWindow()
    scheduleNextFrame()
  }

  func stopAnimating() {
    playing?.cancel()
    playing = nil
  }

  private func scheduleNextFrame() {
    playing?.cancel()

    let delay = plan.delay(of: currentFrame)

    playing = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(Int(delay)))

      guard !Task.isCancelled, let self else { return }

      self.advance()
    }
  }

  private func advance() {
    let next = plan.next(after: currentFrame)

    guard let frame = frames[next], frame.zoomLevel == zoomLevel else {
      waitingFor = next
      fillWindow()
      return
    }

    showFrame(next, frame)
  }

  private func showFrame(_ index: Int, _ frame: Frame) {
    currentFrame = index
    waitingFor = nil
    content.swap(image: frame.image, zoomed: frame.zoomLevel != nil)

    let keep = Set(plan.window(from: index, ahead: Self.framesAhead))

    for held in frames.keys where !keep.contains(held) {
      if let dropped = frames.removeValue(forKey: held) {
        bitmapBudget.giveBack(dropped.bytes, lease: lease)
      }
    }

    fillWindow()
    scheduleNextFrame()
  }

  /// The longer side a frame is decoded at now: the zoom's level, or the fit size.
  func frameSide(for info: SourceInfo) -> Int {
    zoomLevel ?? fitLongerSide(of: info)
  }

  /// True for a frame request made for a zoom. Only a zoom asks for frames larger than the fit
  /// size, so the size tells it from a fit request, whatever the zoom has become since.
  func isZoomedFrame(_ request: DecodeRequest) -> Bool {
    guard request.kind == .frame, let info, request.source == info.source else { return false }

    return request.maxPixel > fitLongerSide(of: info)
  }

  /// A limit or a failure hit a zoomed frame. The zoom it was made for is refused like a tile. A
  /// request for a level the pane has already left says nothing about the current one, so it is
  /// dropped and the window is asked for again.
  func zoomedFrameLost(_ request: DecodeRequest, _ text: String) {
    if request.maxPixel == zoomLevel {
      zoomRefused(text)
    } else {
      fillWindow()
    }
  }

  func holdsCurrentFrame(_ index: Int) -> Bool {
    frames[index].map { $0.zoomLevel == zoomLevel } ?? false
  }

  /// The frames a zoom needs: the window ahead of the frame on screen, or that one frame alone in a
  /// pane off screen, which asks for nothing more.
  private var framesWanted: [Int] {
    isOffScreen ? [currentFrame] : plan.window(from: currentFrame, ahead: Self.framesAhead)
  }

  /// True when every frame the zoom needs is held at its level.
  var zoomedFramesHeld: Bool {
    framesWanted.allSatisfy(holdsCurrentFrame)
  }

  /// Asks for the first frame of the window that is not held at the current size. Frame requests
  /// yield to a still. A frame already in flight or waiting is not asked for twice. A pane off screen
  /// asks only for the one frame a program's zoom waits on.
  func fillWindow() {
    guard let info, !framesFrozen, !isOffScreen || (zoomLevel != nil && awaitsProgramZoom) else {
      return
    }

    let side = frameSide(for: info)

    // A request waiting for the current size keeps its place, since a newer one would replace it.
    // Requests for a size the pane has left still run to the end and are replaced when they wait.
    guard client.pendingFrame?.maxPixel != side else { return }

    let outstanding = client.outstandingFrames

    for wanted in framesWanted where !holdsCurrentFrame(wanted) {
      if outstanding.contains(where: { $0.frame == wanted && $0.maxPixel == side }) { continue }

      client.decode(maxPixel: side, frame: wanted, kind: .frame)
      return
    }
  }

  private func store(frame index: Int, request: DecodeRequest, image: CGImage, bytes: Int) {
    guard plan.isAnimated, plan.window(from: currentFrame, ahead: Self.framesAhead).contains(index),
      let info
    else { return }

    defer { observeRemote() }

    guard request.maxPixel == frameSide(for: info) else {
      fillWindow()
      return
    }

    if let old = frames.removeValue(forKey: index) {
      bitmapBudget.giveBack(old.bytes, lease: lease)
    }

    guard bitmapBudget.reserve(bytes, lease: lease) else {
      if zoomLevel != nil {
        zoomRefused("There is not enough memory to keep the animation's frames at this zoom.")
        return
      }

      stopAnimating()
      notify(
        .warning, "The animation paused because there is not enough memory to keep its frames.",
        delivery: .message)
      return
    }

    let frame = Frame(image: image, bytes: bytes, zoomLevel: zoomLevel)
    frames[index] = frame

    if zoomLevel != nil, zoomedFramesHeld { lastGood = content.viewport }

    if waitingFor == index, playing != nil {
      showFrame(index, frame)
      return
    }

    // A pane off screen decodes a zoomed frame only to answer a program's zoom, and never draws it.
    if index == currentFrame, !isOffScreen || frame.zoomLevel == nil {
      content.swap(image: image, zoomed: frame.zoomLevel != nil)
    }

    fillWindow()
  }

  // MARK: Lifecycle

  func start(origin: StartOrigin) {
    guard restoreWaitsForStart, let path = record.path else { return }

    restoreWaitsForStart = false
    begin(
      path: path, bookmark: record.bookmark,
      wanted: record.current.map { WantedImage(name: $0, modified: record.currentModified) },
      origin: origin.loadOrigin)
  }

  /// Ends the tab's work and its hold on memory. Its helper client, its loads, its bitmaps, and its
  /// handles go.
  func shutDown() {
    closed = true
    bitmapBudget.hidden.unregister(self)
    remote.close()
    supersedeAside()
    loading?.cancel()
    bookmarkRenewal.cancel()
    resizeCheck?.cancel()
    scanTask?.cancel()
    cancelNavigation()
    stopSlideshow()
    stopAnimating()
    clearImage()
    client.shutdown()
    folder = nil
    openFile = nil
    pane?.notices.forget(id)
    resumeSettleWaiters()
  }

  /// The tab went off screen. An animation and the slideshow pause, and the slideshow remembers
  /// that it was playing. Alerts still go out at once. The tab keeps its one backdrop and gives
  /// back its neighbors, its frames, and its tiles.
  func leaveScreen() {
    leftScreen = true
    stopAnimating()
    pauseSlideshowTimer()
    abandonPrefetchOpening()
    dropPrefetched()
    content.cancelPinch()
    releaseZoomOffScreen()
    releaseCache()

    for index in Array(frames.keys) where index != currentFrame {
      if let frame = frames.removeValue(forKey: index) {
        bitmapBudget.giveBack(frame.bytes, lease: lease)
      }
    }

    hiddenStamp = bitmapBudget.hidden.stamp()
    syncHiddenBackdrop()
  }

  /// When the tab was last selected, in the order the budget reclaims by.
  private var hiddenStamp = 0

  /// A tab that is off screen and holds a backdrop is on the budget's list of backdrops to take
  /// back. Every change to what the tab holds, or to whether it is on screen, brings the list up
  /// to date, so the list never depends on which path got the tab there.
  func syncHiddenBackdrop() {
    guard !closed, isOffScreen, shot != nil || !cache.isEmpty else {
      bitmapBudget.hidden.unregister(self)
      return
    }

    bitmapBudget.hidden.register(self, stamp: hiddenStamp) { [weak self] in
      self?.reclaimBackdrop()
    }
  }

  /// The tab is back on screen. It undoes what `leaveScreen` did. A tab whose backdrop was taken
  /// for another tab loads its image again.
  func returnToScreen() {
    leftScreen = false
    syncHiddenBackdrop()

    if backdropReclaimed {
      backdropReclaimed = false
      retry(atUsersWord: false)
      return
    }

    if needsReopen {
      needsReopen = false
      reopenShownSource()
    }

    restoreZoomOnScreen()

    if phase == .showing, plan.isAnimated { startAnimating() }

    resumeSlideshowTimer()
    maybePrefetch()
    resumeAsideDecode()
  }

  func focus() {
    content.window?.makeFirstResponder(content)
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    content.apply(palette)
  }

  // MARK: Settling

  /// The callers waiting for the tab to have no load in flight.
  private var settleWaiters: [CheckedContinuation<Void, Never>] = []

  /// True while the tab loads its source, steps, or holds a file beside the one it shows.
  var loadInFlight: Bool {
    loading != nil || loadingName != nil || aside != nil || phase == .opening
  }

  /// Returns once the tab has no load in flight. A tab already at rest returns at once, and a tab
  /// that closes releases its waiters. Callers wait on this instead of polling.
  func untilSettled() async {
    guard loadInFlight, !closed else { return }

    await withCheckedContinuation { settleWaiters.append($0) }
  }

  /// The callers waiting for the tab to have no work of its own anywhere.
  private var quietWaiters: [CheckedContinuation<Void, Never>] = []

  /// True when the tab has no load, no aside, no folder scan, no prefetch, and no request waiting
  /// or in flight at the helper.
  var isQuiet: Bool {
    !loadInFlight && !client.hasRequestOutstanding && prefetch == nil && prefetchTask == nil
      && scanTask == nil
  }

  /// Returns once the tab is quiet. Every event that ends some work of the tab checks the waiters,
  /// so a caller never polls. A tab that closes releases its waiters.
  func untilQuiet() async {
    guard !isQuiet, !closed else { return }

    await withCheckedContinuation { quietWaiters.append($0) }
  }

  func resumeSettleWaiters() {
    if !loadInFlight || closed {
      let waiting = settleWaiters

      settleWaiters = []

      for waiter in waiting { waiter.resume() }
    }

    if isQuiet || closed {
      let waiting = quietWaiters

      quietWaiters = []

      for waiter in waiting { waiter.resume() }
    }
  }

  // MARK: Display

  /// The image a step was after that the pane does not show yet.
  private var awaitedName: String? {
    guard phase == .showing else { return nil }

    if let loadingName { return loadingName == committedName ? nil : loadingName }

    return relistPending ? stepAfterRelist : nil
  }

  /// Times the wait for a step's image, so the status bar names one that takes long enough to read
  /// as a key press that did nothing.
  private func timeOpeningWait() {
    let name = awaitedName

    guard name != openingWait?.name else { return }

    openingWait?.task.cancel()
    openingWait = nil

    guard let name else { return }

    let sleep = openingSleep
    let task = Task { [weak self] in
      do {
        try await sleep(Self.openingDelay)
      } catch {
        return
      }

      guard let self, !Task.isCancelled, openingWait?.name == name else { return }

      openingWait?.isSlow = true

      // A slideshow goes on by itself, so it announces nothing.
      if !isPlaying, !isOffScreen {
        let drive = folder.flatMap {
          pane?.sources.reads.driveName(
            of: ($0.path as NSString).appendingPathComponent(name),
            heldOn: $0.folder.identity.device)
        }

        content.announce("Opening \(name)" + (drive.map { " on \($0)" } ?? ""))
      }

      refresh()
    }

    openingWait = (name, task, false)
  }

  /// Says a notice about the tab's load. The pane delivers it, and names the file when the tab is
  /// hidden.
  func notify(_ level: StatusLevel, _ text: String, delivery: AppletNotice.Delivery) {
    pane?.post(AppletNotice(level, text, delivery: delivery), from: self)
  }

  func refresh() {
    guard !closed else { return }

    timeOpeningWait()
    redrawOpeningWords()

    defer {
      syncHiddenBackdrop()
      observeRemote()
      settleDrivenLoad()
      resumeSettleWaiters()
    }

    switch phase {
    case .empty:
      content.show(
        message: PaneMessage(
          text: "Open an image or a folder, or drop one here.", offersOpen: true, offersRetry: false
        ))

    case .opening:
      content.show(
        message: PaneMessage(text: openingText, offersOpen: false, offersRetry: false))

    case .problem(let message):
      content.show(message: message)

    case .showing:
      break
    }

    pane?.tabDidRefresh(self)
  }

  /// `device` is that of the open folder that holds `file`, where it is in one.
  private func openingSegment(_ file: URL, heldOn device: UInt64? = nil) -> AppletSegment {
    .opening(file, drive: pane?.sources.reads.driveName(of: file.path, heldOn: device))
  }

  func segmentsForState() -> [AppletSegment] {
    var segments: [AppletSegment] = []

    if phase == .showing, let held = shot {
      segments.append(
        AppletSegment(
          symbolName: "photo",
          text: "\(held.info.width.formatted()) \u{00D7} \(held.info.height.formatted())"))

      if plan.isAnimated {
        segments.append(
          AppletSegment(symbolName: "play.rectangle", text: "\(plan.frameCount) frames"))
      }

      if let viewport = content.viewport, !viewport.isFit {
        let percent = Int((viewport.scale / viewport.actualScale * 100).rounded())

        segments.append(
          AppletSegment(symbolName: "magnifyingglass", text: "\(percent.formatted())%"))
      }

      if listing.count > 1, let index = listing.index {
        let more = listing.isComplete ? "" : "+"

        segments.append(
          AppletSegment(
            symbolName: "folder",
            text: "\((index + 1).formatted()) of \(listing.count.formatted())\(more)"))
      }
    }

    if isPlaying {
      segments.append(AppletSegment(symbolName: "play.fill", text: "Slideshow"))
    }

    if let openingWait, openingWait.isSlow, let folder {
      // Each part's kind is given, since the drive may not answer a look at it.
      let file = URL(fileURLWithPath: folder.path, isDirectory: true)
        .appendingPathComponent(openingWait.name, isDirectory: false)

      segments.append(openingSegment(file, heldOn: folder.folder.identity.device))
    }

    if let aside { segments.append(openingSegment(aside.file)) }

    if folderNotListed {
      segments.append(
        AppletSegment(
          symbolName: "folder.badge.questionmark", text: "Folder not listed", style: .warning))
    }

    if listingStopped {
      segments.append(
        AppletSegment(
          symbolName: "folder.badge.questionmark", text: "Folder not fully listed",
          style: .warning))
    }

    return segments
  }
}
