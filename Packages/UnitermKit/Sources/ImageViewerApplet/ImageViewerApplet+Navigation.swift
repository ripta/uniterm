import AppKit
import AppletKit
import ImageViewerModel
import ImageWire
import SourceAccess

/// Stepping through a folder: the scan, the selection, and the load that follows it.
///
/// The selection is the listing's index. It moves at once on every step, so a held key keeps
/// advancing. The load follows one image at a time: when one finishes, the pane loads whatever is
/// selected then. A held key through large images therefore shows each image as it arrives, and the
/// helper decodes one at a time without ever being respawned.
extension ImageTab {
  // MARK: Scan

  /// Lists the folder in the background. The first batch of a fresh folder selects its first image.
  /// A reload gathers the whole scan before it replaces the listing.
  func startScan(reload: Bool = false, ask: SourceAsk = SourceAsk()) {
    guard let folder else { return }

    endReloadWait()
    scanTask?.cancel()
    scanGeneration += 1
    reloadBuffer = reload ? [] : nil
    scanLeftOut = 0

    let generation = scanGeneration
    let stream = FolderScan.updates(
      of: folder, supporting: types, sort: listing.sort, pace: scanPace, ask: ask)

    scanTask = Task { [weak self] in
      for await update in stream {
        guard let self, generation == self.scanGeneration, !self.closed else { return }

        self.apply(update)
      }

      if let self, generation == self.scanGeneration { self.scanTask = nil }
    }
  }

  private func apply(_ update: ScanUpdate) {
    switch update {
    case .batch(let batch):
      if reloadBuffer != nil {
        reloadBuffer?.append(contentsOf: batch)
        return
      }

      listing.append(batch)

      if landing == nil, listing.index == nil, committedName == nil, loadingName == nil,
        listing.count > 0
      {
        listing.select(0)
        pump()
      }

      refresh()

    case .leftOut(let count):
      scanLeftOut = count

    case .ordered(let sort, let images):
      scannedOrder = (sort, images)

    case .finished:
      let ordered = scannedOrder.flatMap { $0.sort == listing.sort ? $0.images : nil }

      scannedOrder = nil

      if let scanned = reloadBuffer {
        reloadBuffer = nil
        applyReload(scanned, ordered: ordered)
        return
      }

      finishScan(ordered: ordered)

    case .failed(.replaced):
      reloadBuffer = nil
      folderReplaced(stepping: nil)

    case .failed(.access(let error)):
      if reloadBuffer != nil {
        reloadBuffer = nil

        // With no image to keep, a notice would leave the pane saying that it is opening.
        if relistPending || phase == .opening {
          relistFailed(error.localizedDescription)
          return
        }

        stepAfterRelist = nil
        notify(
          .warning, "The folder could not be listed again: \(error.localizedDescription)",
          delivery: .message)
        return
      }

      scanFailed(error)
    }
  }

  private func finishScan(ordered: [ListedImage]?) {
    listing.finish(ordered: ordered)

    if let wanted = landing {
      landing = nil
      land(on: wanted)
    } else if listing.count == 0 {
      showNoImages()
    }

    if listing.count > 0, scanLeftOut > 0 {
      notify(.warning, LeftOutImages.notice(scanLeftOut), delivery: .message)
    }

    refresh()
    maybePrefetch()
  }

  private func scanFailed(_ error: SourceAccessError) {
    var reason: String?

    if case .unchecked(_, let why) = error { reason = why }

    if listing.count == 0 {
      landing = nil

      // A drive that did not answer may answer the next time.
      lookupUnanswered = reason != nil
      phase = .problem(
        PaneMessage(
          text: error.localizedDescription, offersOpen: true,
          offersRetry: reason != nil))
      failRemote(.unreadable, path: record.path)
      refresh()
      return
    }

    folderNotListed = true
    folderUnchecked = reason
    listing.finish()
    postNotListedNotice()
    refresh()
  }

  private func showNoImages() {
    let path = folder?.path ?? record.path ?? ""
    let text =
      scanLeftOut > 0
      ? LeftOutImages.noneListed(folder: path)
      : SourceLoadFailure.noImages(folder: path).localizedDescription

    phase = .problem(PaneMessage(text: text, offersOpen: true, offersRetry: false))
    notify(.warning, text, delivery: .historyOnly)
    failRemote(.noImages, path: record.path)
  }

  /// Selects the image nearest `wanted` once the scan has ended and loads it.
  private func land(on wanted: WantedImage) {
    guard
      let at = FolderListing.nearest(
        toName: wanted.name, modified: wanted.modified, in: listing.images, sort: listing.sort)
    else {
      showNoImages()
      return
    }

    listing.select(at)
    pump()
  }

  private func applyReload(_ scanned: [ListedImage], ordered: [ListedImage]?) {
    guard !scanned.isEmpty else {
      let text =
        scanLeftOut > 0
        ? LeftOutImages.noneListed(folder: folder?.path ?? record.path ?? "")
        : "The folder has no images in it now."

      notify(.warning, text, delivery: .message)
      stepAfterRelist = nil
      relistPending = false
      failRemote(.noImages, path: record.path)

      if phase == .opening { showNoImages() }

      refresh()
      return
    }

    let step = stepAfterRelist

    stepAfterRelist = nil
    relistPending = false
    folderLost = false

    if step != nil { uncheckedName = nil }

    // The selection stays on the last thing asked for, also while it is opening or after it could
    // not be checked.
    let asked = step ?? loadingName ?? uncheckedName

    let outcome = ImageListing.reloaded(
      from: ordered ?? scanned, keeping: asked ?? committedName ?? record.current,
      modified: record.currentModified,
      sort: listing.sort, isOrdered: ordered != nil)

    listing = outcome.listing
    listingStopped = false
    prefetchFailed = []
    dropPrefetched()

    let reloaded =
      "Reloaded. \(listing.count.formatted()) \(listing.count == 1 ? "image" : "images")."

    if relisted, let folder {
      notify(
        .info,
        "\u{201C}\(SourceAccessError.name(of: folder.path))\u{201D} was moved or replaced, so it was listed again.",
        delivery: .message)
    } else if scanLeftOut > 0 {
      notify(.warning, "\(reloaded) \(LeftOutImages.notice(scanLeftOut))", delivery: .message)
    } else {
      notify(.info, reloaded, delivery: .message)
    }

    if !outcome.kept || step != nil { pump() }

    refresh()
    reopenLostSource()
    maybePrefetch()
  }

  func cancelNavigation() {
    navTask?.cancel()
    navTask = nil
    navGeneration += 1

    scanTask?.cancel()
    scanTask = nil
    scanGeneration += 1
    reloadBuffer = nil

    prefetchTask?.cancel()
    prefetchTask = nil

    relisting?.cancel()
    relisting = nil
    stepAfterRelist = nil
    relistPending = false
    uncheckedName = nil
    openingWait?.task.cancel()
    openingWait = nil
  }

  // MARK: Stepping

  func canStep(_ step: ListingStep) -> Bool {
    listing.target(for: step) != nil
  }

  /// A step the user made. It stops the slideshow, whether or not there is an image to go to.
  func step(_ step: ListingStep) {
    stopSlideshow()

    guard let target = listing.target(for: step) else { return }

    travelsForward = step.isForward
    uncheckedName = nil
    folderLost = false
    listing.select(target)

    // The folder that was listed is gone. The new listing shows what was asked for last.
    if relistPending {
      stepAfterRelist = listing.current?.name
      refresh()
      return
    }

    withdrawSupersededOpen()
    refresh()
    pump()
    reopenLostSource()
  }

  /// Withdraws the open of an image the selection has left, so a held key piles up no lookups, and
  /// an open that hangs holds back no later step. An image the helper has begun to decode runs on.
  func withdrawSupersededOpen() {
    guard let loading = loadingName, listing.current?.name != loading else { return }

    guard navTask != nil else { return }

    navTask?.cancel()
    navTask = nil
    navGeneration += 1
    loadingName = nil
    nameShownImage()
  }

  /// True while what a step asked for has not been opened.
  var isOpeningStep: Bool { navTask != nil || relistPending }

  /// Puts the saved image back to the one on screen.
  private func nameShownImage() {
    guard let held = shot else { return }

    record.current = held.name
    record.currentModified = held.modified
  }

  func handle(key: ImageKey) -> Bool {
    guard listing.count > 0 else { return false }

    switch key {
    case .right:
      if isZoomedPastFit { return panImage(by: key) }
      step(.next)

    case .left:
      if isZoomedPastFit { return panImage(by: key) }
      step(.previous)

    case .up, .down:
      return panImage(by: key)

    case .home:
      step(.first)

    case .end:
      step(.last)

    case .space:
      step(.next)

    case .shiftSpace:
      step(.previous)
    }

    return true
  }

  /// Loads the selection when the pane is not busy loading another image.
  func pump() {
    guard !closed, !relistPending, loadingName == nil, let target = listing.current,
      target.name != committedName, target.name != uncheckedName
    else { return }

    beginLoad(of: target, bypassCache: false)
  }

  /// Starts showing `image`. A decode the pane already holds for it is used as it is. A decode in
  /// flight for it becomes the shown image when it arrives. Otherwise the file is opened off the
  /// main thread and handed to the helper.
  func beginLoad(of image: ListedImage, bypassCache: Bool, ask: SourceAsk = SourceAsk()) {
    exitZoom()
    uncheckedName = nil
    folderLost = false
    navGeneration += 1
    navTask?.cancel()
    navTask = nil

    let generation = navGeneration

    if !bypassCache {
      if let entry = cache.take(name: image.name, modified: image.modified) {
        if client.select(source: entry.value.info.source) {
          display(entry)
          return
        }

        bitmapBudget.giveBack(entry.value.bytes, lease: lease)
      }

      // A prefetch the helper has is promoted. One whose copy is under way is waited for. One that
      // still waits runs behind everything else its drive is asked for, so it is withdrawn and asked
      // for again as the step's own.
      if var job = prefetch, job.name == image.name, job.modified == image.modified,
        job.source != nil
      {
        job.promoted = true
        prefetch = job
        loadingName = image.name
        record.current = image.name
        record.currentModified = image.modified
        refresh()
        return
      }

      if let copy = takeOverPrefetchCopy(of: image) {
        loadingName = image.name
        record.current = image.name
        record.currentModified = image.modified
        refresh()
        showTakenOver(copy, of: image.name)
        return
      }
    }

    cancelPrefetchOpening()

    loadingName = image.name
    record.current = image.name
    record.currentModified = image.modified
    refresh()

    guard let folder else {
      if let file = openFile { show(file: file) }
      return
    }

    navTask = Task { [weak self] in
      let result = await SourceLoader.openImage(in: folder, named: image.name, ask: ask)

      guard let self, generation == self.navGeneration, !self.closed else { return }

      self.navTask = nil

      switch result {
      case .success(let file):
        self.relisted = false
        self.show(file: file)

      case .failure(.replaced): self.folderReplaced(stepping: image.name)

      case .failure(.access(.unchecked(_, let reason))):
        self.stepUnchecked(image, reason: reason)

      case .failure(.access): self.targetVanished(image)
      }
    }
  }

  /// Shows a decode the pane already holds. The image on screen becomes the previous one.
  func display(_ entry: FitCache<Shot>.Entry) {
    let next = entry.value

    navTask?.cancel()
    navTask = nil
    stopAnimating()
    dropFrames()
    framesFrozen = false
    retireShown(keeping: next.name)

    // The file of an image that left the screen is not held on to.
    if openFile?.name != next.name { openFile = nil }

    shot = next
    info = next.info
    sourceName = next.name
    sourceModified = next.modified
    record.current = next.name
    record.currentModified = next.modified
    plan = AnimationPlan(delays: next.info.frameDelays)
    currentFrame = 0
    committedName = next.name
    loadingName = nil
    phase = .showing

    content.show(
      image: next.image,
      native: PixelSize(width: Int(next.info.width), height: Int(next.info.height)),
      actualScale: next.info.actualScale, hdr: next.space.isHDR)
    frames[0] = Frame(image: next.image, bytes: 0)
    refresh()

    if plan.isAnimated { startAnimating() }

    shownSettled()
  }

  /// The next image could not be checked, which says nothing about whether it is there. The pane
  /// keeps the image it shows, and the selection stays on the one that was asked for, so the user
  /// can step on, step back, or try again.
  func stepUnchecked(_ image: ListedImage, reason: String) {
    let text = "\u{201C}\(image.name)\u{201D} could not be checked. \(reason)"

    loadingName = nil
    holdImage(with: text, selected: image.name, offersRetry: true)
  }

  /// Keeps the image on screen with words about what could not be shown in its place, or shows the
  /// words alone when there is none. A command waiting for the step ends as failed.
  func holdImage(
    with text: String, selected name: String?, offersRetry: Bool,
    code: ImageRemoteFailure = .unreadable
  ) {
    stopSlideshow()

    // Set first, so nothing asks for it again on its own.
    uncheckedName = name
    failRemote(code, path: nil)

    guard shot != nil, phase == .showing else {
      problem(text, offersRetry: offersRetry, code: code)
      return
    }

    nameShownImage()
    content.showNotice(text, offersRetry: offersRetry)
    notify(.warning, text, delivery: .historyOnly)

    if framesFrozen {
      framesFrozen = false
      startAnimating()
    }

    refresh()
    reopenLostSource()
  }

  /// The folder that was listed is no longer at its path, so nothing more is opened by that path.
  /// The pane finds it once and lists what it finds. A program's folder is not looked for, since
  /// the program may read only what it named.
  func folderReplaced(stepping name: String?, ask: SourceAsk = SourceAsk()) {
    loadingName = nil

    guard let folder, record.path != nil else { return }

    // A second report of a change that is being followed adds nothing. The user's own ask starts
    // over.
    guard relisting == nil || ask.again else { return }

    let asked = name ?? stepAfterRelist ?? listing.current?.name

    guard !folder.isScoped, !relisted else {
      relistPending = false
      stepAfterRelist = nil
      folderLost = !folder.isScoped
      holdImage(
        with: "\u{201C}\(SourceAccessError.name(of: folder.path))\u{201D} was moved or replaced, "
          + "so no other image of it can be shown.",
        selected: asked, offersRetry: !folder.isScoped)
      return
    }

    relisted = true
    relistPending = true
    stepAfterRelist = asked
    uncheckedName = nil
    nameShownImage()
    relist(ask: ask)
    refresh()
  }

  /// The user's own ask after the folder could not be shown, which starts from the beginning.
  func startOver() {
    let asked = uncheckedName ?? stepAfterRelist

    folderLost = false
    relisted = false
    folderReplaced(stepping: asked, ask: SourceAsk(again: true))
  }

  /// Lists what is at the folder's path. When nothing is, the source's bookmark says where it went,
  /// and it is never followed into a Trash.
  private func relist(ask: SourceAsk) {
    guard let sources = pane?.sources, let path = record.path else { return }

    let bookmark = record.bookmark
    let isFile = record.kind == .file
    let was = folder?.folder.identity
    let generation = loadGeneration

    func folderOf(_ source: String) -> String {
      isFile ? (source as NSString).deletingLastPathComponent : source
    }

    relisting?.cancel()
    relisting = Task { [weak self] in
      var folderPath = folderOf(path)
      var opened = await sources.folders.open(folderPath, ask)
      var moved: ResolvedSource?

      switch opened {
      case .success(let found) where found.isFolder: break
      case .failure(.unchecked): break

      case .success, .failure:
        switch await sources.resolve(
          path: path, bookmark: bookmark, followsIntoTrash: false, ask: ask)
        {
        case .success(let found) where found.movedFrom != nil:
          moved = found
          folderPath = folderOf(found.file.path)
          opened = await sources.folders.open(folderPath, ask)

        case .success: break
        case .failure(let error): opened = .failure(error)
        }
      }

      guard let self, !Task.isCancelled, generation == self.loadGeneration, !self.closed else {
        return
      }

      self.relisting = nil

      switch opened {
      case .success(let found) where found.isFolder:
        if let moved {
          self.record.path = moved.file.path
          self.record.bookmark = moved.bookmark
        } else if isFile, found.identity != was {
          // The bookmark is of a file in the folder that was there before.
          self.record.bookmark = nil
        }

        self.folder = OpenedFolder(
          SourceFolder(path: folderPath, identity: found.identity), access: sources.folders,
          realPath: found.realPath)
        self.dropPrefetched()
        self.startScan(reload: true, ask: ask)

      case .success:
        self.relistFailed("It is gone.")

      case .failure(let error):
        self.relistFailed(error.localizedDescription)
      }

      self.refresh()
    }
  }

  /// The folder could not be listed again, which the user's Try Again can ask once more.
  private func relistFailed(_ why: String) {
    let asked = stepAfterRelist ?? listing.current?.name

    relistPending = false
    stepAfterRelist = nil
    folderLost = true
    holdImage(
      with: "The folder could not be listed again. \(why)", selected: asked, offersRetry: true)
  }

  /// A file was deleted since the scan. It is skipped with a warning, and the pane goes on to the
  /// next image in the direction of travel. When no image is left to try, the selection returns to
  /// the image on screen, and a playing slideshow stops with the reason.
  private func targetVanished(_ image: ListedImage) {
    notify(
      .warning, "\u{201C}\(image.name)\u{201D} is no longer in the folder, so it was skipped.",
      delivery: .message)

    loadingName = nil

    let more = listing.remove(
      named: image.name, forward: travelsForward, wrapping: isPlaying && listing.isComplete)

    if more, let next = listing.current, next.name != committedName {
      beginLoad(of: next, bypassCache: false)
      return
    }

    if let committedName { listing.select(name: committedName) }

    if let committedName, let held = shot, held.name == committedName {
      record.current = held.name
      record.currentModified = held.modified
    }

    if isPlaying && listing.isComplete {
      stopSlideshow()
      notify(
        .warning, "The slideshow stopped because the rest of the images were deleted.",
        delivery: .message)
    }

    if framesFrozen {
      framesFrozen = false
      startAnimating()
    }

    refresh()
    reopenLostSource()
  }

  /// What follows an image finishing: a selection that moved on while it loaded, then the prefetch.
  func shownSettled() {
    pump()
    maybePrefetch()
    geometryChanged()
  }

  // MARK: Commands

  func setSort(_ sort: ImageSort) {
    guard sort != record.sort else { return }

    record.sort = sort
    sortGeneration += 1
    listing.noteSort(sort)
    dropPrefetched()
    refresh()

    guard listing.isComplete else { return }

    let images = listing.images
    let generation = sortGeneration

    Task { [weak self] in
      let ordered = await FolderListing.sortedOffMain(images, by: sort)

      guard let self, generation == self.sortGeneration, !self.closed else { return }

      self.listing.apply(ordered: ordered)
      self.refresh()
      self.maybePrefetch()
    }
  }

  /// Lists the folder again. The current image stays, or the pane lands on the one nearest it.
  func reloadFolder() {
    guard let path = record.path, phase != .empty else { return }

    if folderLost || relistPending {
      startOver()
      return
    }

    if tryAgain(atOnce: true) { return }

    // The user's own ask, so it waits for no new helper and follows a changed folder afresh.
    let unchecked = uncheckedName

    relisted = false
    uncheckedName = nil

    if folder == nil || folderNotListed {
      begin(
        path: path, bookmark: record.bookmark,
        wanted: record.current.map { WantedImage(name: $0, modified: record.currentModified) },
        origin: .user, ask: SourceAsk(again: true))
      return
    }

    // A step that could not be checked is tried again, as the button beside its words does.
    if let current = listing.current, current.name == unchecked {
      beginLoad(of: current, bypassCache: true, ask: SourceAsk(again: true))
    }

    startScan(reload: true, ask: SourceAsk(again: true))

    // The image stays through a reload, so only these words say that it has not finished.
    reloadWaitOver = content.readWait.waitingForAnswer(
      from: pane?.sources.reads.driveName(of: path))
  }

  func endReloadWait() {
    reloadWaitOver?()
    reloadWaitOver = nil
  }

  var hasSource: Bool { record.path != nil && phase != .empty }
}
