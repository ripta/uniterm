import AppKit
import AppletKit
import HelperHost
import ImageViewerModel
import ImageWire
import SourceAccess

/// Why a file loading beside the pane's image did not load. The code is what a program's wait
/// reports, and the message is what the status bar says.
struct AsideFailure: LocalizedError, Equatable {
  var code: ImageRemoteFailure
  var message: String

  /// The real path of the image that failed, which a program's reply is redacted against.
  var path: String?

  /// True when the load stopped because the read grant of the program that asked for it ended.
  var grantEnded = false

  var errorDescription: String? { message }

  /// The load stopped because the program's read grant ended. The program learns of the end from
  /// the grant's own notice, so its handle reads as any unreadable path does, with no path to show.
  static let endedWithGrant = AsideFailure(
    code: .unreadable,
    message: "The driver's read grant ended before it loaded.",
    path: nil, grantEnded: true)
}

/// A file that loads beside the image on screen.
///
/// The pane keeps its image, its description, and every command waiting on it until the file
/// commits. A single file commits at its first decoded frame, which the helper decodes from a
/// source of its own. A folder commits once its scan finds a first image, and its first member then
/// shows through the pane's usual load.
@MainActor
final class ImageAside {
  let generation: Int

  /// The file or folder being opened, as the status bar names it and the description will save it.
  let file: URL
  let startDirectory: String?

  /// The program's `show` this load belongs to, if any. It is held until the commit.
  let handle: Int?

  /// The read grant the program's `show` was made under, when it can end before the commit.
  let grant: ReadGrantWatch?

  /// True once the grant ended while the load ran, so the load stops as ended, not superseded.
  var grantEnded = false

  var loaded: LoadedSource?
  var image: OpenedImageFile?

  /// True once the load opened its source a second time after the helper lost the first.
  var reopened = false
  var source: UInt32?
  var info: SourceInfo?
  var request: UInt32?

  /// Ends the wait on the helper. It is set while the load waits on the helper, and ends it once.
  private var finish: ((Result<Void, any Error>) -> Void)?

  /// Ends the load when the helper has said nothing for too long. It is cancelled with the wait.
  var timeout: Task<Void, Never>?

  init(
    generation: Int, file: URL, startDirectory: String?, handle: Int?,
    grant: ReadGrantWatch? = nil
  ) {
    self.generation = generation
    self.file = file
    self.startDirectory = startDirectory
    self.handle = handle
    self.grant = grant
  }

  var isWaitingOnHelper: Bool { finish != nil }

  func wait(_ finish: @escaping (Result<Void, any Error>) -> Void) {
    self.finish = finish
  }

  func end(_ result: Result<Void, any Error>) {
    let finish = finish

    self.finish = nil
    timeout?.cancel()
    timeout = nil
    finish?(result)
  }
}

extension ImageTab {
  // MARK: Starting

  /// Loads `file` beside what the tab shows. See `SourceReplacing.beginAsideLoad`.
  func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    let sort = record.sort
    let supported = types
    let sources = pane?.sources

    return startAside(file: file, startDirectory: startDirectory, handle: nil, grant: nil) {
      guard let sources else { return .failure(.access(.missing(path: file.path))) }

      return await SourceLoader.load(
        path: file.path, bookmark: nil, storedKind: nil, wanted: nil, sort: sort, types: supported,
        sources: sources)
    }
  }

  /// Loads a source the host already opened inside a controller's read scope, beside what the pane
  /// shows. The pane never sees the path the controller wrote, so it names the source by the
  /// opened descriptor's real path. The folder's members open through the scope again, so nothing
  /// outside it opens.
  ///
  /// The handle stays held until the file commits. A failure fails only that handle, and a warning
  /// tells the user why the pane still shows what it did.
  ///
  /// A show made under a read grant that can end stops when the grant ends before the commit. The
  /// pane has changed nothing for it, so it keeps what it showed. After the commit the tab watches
  /// the load until it settles. See `ImageTab+DrivenLoad`.
  func beginShow(
    opened: OpenedPath, scope: ReadScope, realPath: String, handle: Int,
    grant: ReadGrantWatch? = nil
  ) {
    let sort = record.sort
    let supported = types
    let file = URL(fileURLWithPath: realPath, isDirectory: opened.kind == .folder)

    guard let sources = pane?.sources else { return }

    let load = startAside(
      file: file, startDirectory: record.startDirectory, handle: handle, grant: grant
    ) {
      await SourceLoader.load(
        opened: opened, scope: scope, realPath: realPath, sort: sort, types: supported,
        sources: sources)
    }

    Task { @MainActor [weak self] in
      do {
        try await load.value
      } catch is CancellationError {
        return
      } catch let failure as AsideFailure where failure.grantEnded {
        // Ending the grant cancels the load, so the user is told why it stopped either way.
        self?.pane?.warnThatLoadFailed(file, failure)
      } catch {
        // A later load can supersede this one after its failure was decided and before this task
        // ran. The failure then belongs to a load nobody waits on.
        if !load.isCancelled { self?.pane?.warnThatLoadFailed(file, error) }
      }
    }
  }

  private func startAside(
    file: URL, startDirectory: String?, handle: Int?, grant: ReadGrantWatch?,
    load: @escaping @Sendable () async -> Result<LoadedSource, SourceLoadFailure>
  ) -> AsideLoad {
    supersedeAside()

    guard !closed else { return Task { throw CancellationError() } }

    let job = ImageAside(
      generation: asideGeneration, file: file, startDirectory: startDirectory, handle: handle,
      grant: grant)

    aside = job
    refresh()

    let task = Task { @MainActor [weak self] in
      guard let self else { throw CancellationError() }

      defer { self.endAside(job) }

      do {
        try await self.runAside(job, load: load)
      } catch let failure as AsideFailure {
        self.failHandle(of: job, failure)

        throw failure
      } catch is CancellationError where job.grantEnded {
        self.failHandle(of: job, .endedWithGrant)

        throw AsideFailure.endedWithGrant
      }
    }

    asideTask = task

    grant?.onEnd { [weak self, weak job] in
      guard let self, let job else { return }

      self.stopForEndedGrant(job)
    }

    return task
  }

  /// Stops a load whose program's read grant ended, as a later load would supersede it, except that
  /// its handle fails. The pane has changed nothing for it. Its scan, its open, or its wait on the
  /// helper ends, and nothing it finds afterwards commits.
  private func stopForEndedGrant(_ job: ImageAside) {
    guard aside === job, !job.grantEnded else { return }

    job.grantEnded = true
    aside = nil
    asideTask?.cancel()
    asideTask = nil
    asideGeneration += 1

    failHandle(of: job, .endedWithGrant)
    job.end(.failure(CancellationError()))
    refresh()
  }

  /// Ends the load beside the pane's image, if one runs, so a later load or a closing pane takes
  /// its place. The pane has changed nothing for it. A program's `show` waiting on it reads
  /// superseded.
  func supersedeAside() {
    asideTask?.cancel()
    asideTask = nil
    asideGeneration += 1

    guard let job = aside else { return }

    aside = nil

    if let handle = job.handle { remote.settle(handle, .superseded) }

    job.end(.failure(CancellationError()))
    refresh()
  }

  private func endAside(_ job: ImageAside) {
    guard aside === job else { return }

    aside = nil

    if let handle = job.handle { remote.settle(handle, .superseded) }

    refresh()
  }

  private func failHandle(of job: ImageAside, _ failure: AsideFailure) {
    guard let handle = job.handle else { return }

    remote.settle(handle, .failed(failure.code, source: job.file.path, path: failure.path))
  }

  private func requireCurrent(_ job: ImageAside) throws {
    if let grant = job.grant, !grant.isLive {
      stopForEndedGrant(job)

      throw CancellationError()
    }

    try Task.checkCancellation()

    guard job.generation == asideGeneration, !closed else { throw CancellationError() }
  }

  // MARK: Loading

  private func runAside(
    _ job: ImageAside, load: @Sendable () async -> Result<LoadedSource, SourceLoadFailure>
  ) async throws {
    let result = await load()

    try requireCurrent(job)

    let loaded: LoadedSource

    switch result {
    case .failure(let failure):
      throw AsideFailure(
        code: failure.remoteCode, message: failure.localizedDescription, path: job.file.path)

    case .success(let found):
      loaded = found
    }

    job.loaded = loaded

    switch loaded.kind {
    case .file:
      guard let image = loaded.image else {
        throw AsideFailure(
          code: .notAnImage,
          message: SourceLoadFailure.notAnImage(name: job.file.lastPathComponent)
            .localizedDescription,
          path: job.file.path)
      }

      job.image = image

      do {
        job.image = try await readable(image, as: .view)
      } catch let failure as ImageReadFailure {
        throw AsideFailure(code: failure.code, message: failure.text, path: image.realPath)
      }

      try requireCurrent(job)
      try await decodeAside(job)

    case .folder:
      let first = try await firstImage(of: loaded, job)

      try requireCurrent(job)
      commitAside(job, loaded, image: first, decoded: nil)
    }
  }

  /// Opens the first image of a folder, once its scan has listed one. Its order is the first
  /// batch's, as the pane's own scan selects.
  private func firstImage(of loaded: LoadedSource, _ job: ImageAside) async throws
    -> OpenedImageFile
  {
    guard let folder = loaded.folder else {
      throw AsideFailure(
        code: .unreadable, message: "The folder could not be opened.", path: job.file.path)
    }

    let sort = record.sort
    let stream = FolderScan.updates(of: folder, supporting: types, sort: sort, pace: scanPace)
    var first: ListedImage?
    var leftOut = 0

    scan: for await update in stream {
      try requireCurrent(job)

      switch update {
      case .batch(let batch):
        if let image = FolderListing.sorted(batch, by: sort).first {
          first = image
          break scan
        }

      case .failed(let failure):
        throw AsideFailure(
          code: .unreadable, message: Self.text(of: failure, at: folder.path), path: job.file.path)

      case .leftOut(let count):
        leftOut = count

      case .ordered, .finished:
        break
      }
    }

    try requireCurrent(job)

    guard let first else {
      throw AsideFailure(
        code: .noImages,
        message: leftOut > 0
          ? LeftOutImages.noneListed(folder: folder.path)
          : SourceLoadFailure.noImages(folder: folder.path).localizedDescription,
        path: job.file.path)
    }

    switch await SourceLoader.openImage(in: folder, named: first.name) {
    case .success(let file):
      return file

    case .failure(let failure):
      throw AsideFailure(
        code: .unreadable, message: Self.text(of: failure, at: folder.path), path: job.file.path)
    }
  }

  private static func text(of failure: FolderFailure, at folder: String) -> String {
    switch failure {
    case .replaced:
      return
        "\u{201C}\(SourceAccessError.name(of: folder))\u{201D} was moved or replaced as it opened."

    case .access(let error):
      return error.localizedDescription
    }
  }

  /// Opens the file in the helper beside the shown source and decodes it at fit size. The helper
  /// events end the wait: the first decoded frame commits, and any failure throws.
  private func decodeAside(_ job: ImageAside) async throws {
    guard let image = job.image else { return }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        guard !Task.isCancelled, job.generation == asideGeneration, !closed else {
          continuation.resume(throwing: CancellationError())
          return
        }

        job.wait { continuation.resume(with: $0) }

        guard let source = client.open(image, role: .aside) else {
          job.end(
            .failure(
              AsideFailure(
                code: .decoderFailed, message: "The image decoder could not start.",
                path: image.realPath)))
          return
        }

        job.source = source
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.abortAside(job) }
    }
  }

  /// Gives a load waiting on the helper the time a decode has, from the moment its decode reaches
  /// the helper. The wait behind other tabs' requests is not counted, since the queue serves a
  /// hidden tab's request after the selected tab's, and the helper's liveness check ends a decode
  /// that runs past the bound.
  ///
  /// The load's own timer and the helper's check can end the load in either order. The pane
  /// handles the helper's end the same way after the timer won, so the outcome never depends on
  /// which came first.
  func armTimeout(of job: ImageAside) {
    let bound = client.timeBound * 2

    job.timeout = Task { @MainActor [weak self, weak job] in
      try? await Task.sleep(for: bound)

      guard !Task.isCancelled, let self, let job else { return }

      let name = job.image?.name ?? job.file.lastPathComponent

      self.failAside(
        job, code: .limit,
        "\u{201C}\(name)\u{201D} took longer to open than uniterm allows, so it is past the limit.")
    }
  }

  private func abortAside(_ job: ImageAside) {
    job.end(.failure(CancellationError()))
  }

  // MARK: Helper events

  func asideOpened(_ opened: SourceInfo) {
    guard let job = aside, job.isWaitingOnHelper, job.source == opened.source, job.info == nil
    else { return }

    job.info = opened
    askForAsideDecode(of: opened, for: job)
  }

  /// The load keeps the request's number from before the request goes. Its send and its refusal are
  /// told during the call, and a load with no number would ask again from inside them.
  private func askForAsideDecode(of info: SourceInfo, for job: ImageAside) {
    var number: UInt32?
    let taken = client.decodeAside(info, maxPixel: fitLongerSide(of: info)) {
      number = $0
      job.request = $0
    }

    if taken == nil, job.request == number { job.request = nil }
  }

  /// A request left the queue for the helper. An aside load's time bound starts here.
  func requestSent(_ request: DecodeRequest) {
    guard request.kind == .aside, let job = aside, job.isWaitingOnHelper, job.request == request.id
    else { return }

    job.timeout?.cancel()
    armTimeout(of: job)
  }

  /// The helper ended, or dropped the sources this tab opened, and the loss was not the tab's own.
  /// A load that was opening its source opens it once more. An aside does the same, so a crash
  /// another tab caused never fails this tab's file. The image on screen opens again when the tab
  /// is on screen, and when it returns otherwise, so a hidden tab never starts a helper itself.
  func sourcesLost() {
    if let job = aside, job.isWaitingOnHelper, let image = job.image {
      job.info = nil
      job.request = nil
      job.timeout?.cancel()
      job.timeout = nil

      guard !job.reopened else {
        failAside(
          job, code: .decoderFailed,
          "The image decoder dropped \u{201C}\(image.name)\u{201D} before it was decoded.")
        return
      }

      job.reopened = true

      guard let source = client.open(image, role: .aside) else {
        failAside(job, code: .decoderFailed, "The image decoder could not start.")
        return
      }

      job.source = source
    }

    if let job = prefetch, job.promoted {
      prefetchTask?.cancel()
      prefetchTask = nil
      abandon(job)
      return
    }

    if prefetch != nil {
      prefetchTask?.cancel()
      prefetchTask = nil
      prefetch = nil
    }

    // A step is opening its own image, so the one on screen is not asked for again unless the step
    // ends without one.
    if navTask != nil, phase == .showing, shot != nil {
      shownSourceLost = true
      return
    }

    // An image still being opened or copied is handed to the helper once it is ready.
    if loadingName != nil, navTask == nil, let file = openFile {
      guard !loadReopened else {
        problem(
          "The image decoder dropped \u{201C}\(file.name)\u{201D} before it was decoded.",
          offersRetry: true)
        return
      }

      loadReopened = true

      if client.open(file, role: .display) == nil {
        problem("The image decoder could not start.", offersRetry: true)
      }

      return
    }

    guard phase == .showing, shot != nil else { return }

    if isOffScreen {
      needsReopen = true
    } else {
      reopenShownSource()
    }
  }

  func asideOpenFailed(_ source: UInt32, _ kind: FailureKind, _ text: String) {
    guard let job = aside, job.source == source else { return }

    failAside(job, code: Self.code(of: kind), text)
  }

  /// A decode that waited was replaced by one of the pane's own. It is asked for again when the
  /// helper next answers.
  func asideDropped(_ request: UInt32) {
    guard let job = aside, job.request == request else { return }

    job.request = nil
  }

  func resumeAsideDecode() {
    guard let job = aside, job.isWaitingOnHelper, let info = job.info else { return }

    guard client.holds(source: info.source) else {
      let name = job.image?.name ?? job.file.lastPathComponent

      failAside(
        job, code: .decoderFailed,
        "The image decoder dropped \u{201C}\(name)\u{201D} before it was decoded.")
      return
    }

    guard job.request == nil else { return }

    askForAsideDecode(of: info, for: job)
  }

  func asideDecodeFailed(_ request: DecodeRequest, _ kind: FailureKind, _ text: String) {
    guard let job = aside, job.request == request.id else { return }

    failAside(job, code: Self.code(of: kind), text)
  }

  func asideRefused(_ request: DecodeRequest, _ text: String) {
    guard let job = aside, job.request == request.id else { return }

    failAside(job, code: .limit, text)
  }

  func asideArrived(_ request: DecodeRequest, _ header: ImageHeader, _ pixels: Data) {
    guard let job = aside, job.isWaitingOnHelper, job.request == request.id,
      let info = job.info, let loaded = job.loaded, let image = job.image
    else { return }

    guard asideTask?.isCancelled != true, job.generation == asideGeneration else { return }

    guard job.grant?.isLive != false else { return stopForEndedGrant(job) }

    guard let bitmap = BitmapFactory.makeImage(header, pixels: pixels) else {
      failAside(job, code: .decoderFailed, "The image could not be shown.")
      return
    }

    let decoded = Shot(
      name: image.name, modified: image.modified, info: info, image: bitmap,
      pixels: PixelSize(width: Int(header.width), height: Int(header.height)), space: header.space,
      bytes: pixels.count, realPath: image.realPath)

    commitAside(job, loaded, image: image, decoded: decoded)
  }

  /// The helper ended. A load waiting on it fails, with the helper's reason. Returns true when
  /// the loss was the aside load's own, so the image on screen is not told it failed. That holds
  /// when no request of the pane's was in flight, or the one in flight was the aside decode.
  func endAsideOnHelperEnd(_ reason: HelperEnd, lost: DecodeRequest?) -> Bool {
    guard let job = aside, job.isWaitingOnHelper else { return false }

    let name = job.image?.name ?? job.file.lastPathComponent

    failAside(job, code: Self.endedCode(reason), Self.endedText(reason, name: name))

    return lost == nil || lost?.kind == .aside
  }

  func failAside(_ job: ImageAside, code: ImageRemoteFailure, _ text: String) {
    guard aside === job else { return }

    job.end(.failure(AsideFailure(code: code, message: text, path: job.image?.realPath)))
  }

  private static func code(of kind: FailureKind) -> ImageRemoteFailure {
    switch kind {
    case .unsupportedFormat: return .unsupported
    case .limit: return .limit
    case .staleSource, .noSource: return .decoderFailed
    case .unreadable: return .unreadable
    }
  }

  // MARK: Committing

  /// The file has loaded, so the pane takes it in place of what it showed. This is the only place
  /// an aside load changes the pane, and it runs in the turn that found the file loaded.
  private func commitAside(
    _ job: ImageAside, _ loaded: LoadedSource, image: OpenedImageFile, decoded: Shot?
  ) {
    aside = nil

    record = ImageViewerDescription(
      startDirectory: job.startDirectory, path: job.file.path, sort: record.sort)
    describesFromRecord = false
    restoreWaitsForStart = false

    resetForLoad(wanted: nil, origin: .user, keeping: job.handle, reading: nil)

    if let handle = job.handle { remote.release(handle) }

    adopt(loaded, image: image, decoded: decoded)
    watchDrivenLoad(job.grant)
    job.end(.success(()))
  }
}

extension ImageTab {
  /// Opens the shown image in the helper again, after the helper lost the source the pane decodes
  /// from. The bitmap on screen stays, and its zoom with it. Only the source is replaced, so a
  /// resize, a zoom tile, or an animation frame can ask for pixels again. When the file the pane
  /// opened is not the one on screen, the image loads again from its folder.
  func reopenShownSource() {
    guard !closed, phase == .showing, let held = shot, loadingName == nil else { return }

    guard let file = openFile, file.name == held.name else {
      loadShownAgain()
      return
    }

    reopeningShown = true

    if client.open(file, role: .display) == nil { reopeningShown = false }
  }

  /// Opens the shown image again after a step that lost its source ended without another image.
  func reopenLostSource() {
    guard shownSourceLost, navTask == nil, loadingName == nil else { return }

    shownSourceLost = false
    reopenShownSource()
  }

  /// Loads the image on screen again from its folder. The selection may have moved on from it, to a
  /// step that could not be checked, so the selection stays, and so do the words about it.
  func loadShownAgain() {
    guard !closed, phase == .showing, let held = shot else { return }

    // A step under way takes the image's place, and a folder being listed again, or lost, opens
    // nothing by name. Should the image still be shown afterwards, it is asked for then.
    guard loadingName == nil, !relistPending, !folderLost else {
      shownSourceLost = true
      return
    }

    if let current = listing.current, current.name == held.name {
      beginLoad(of: current, bypassCache: true)
      return
    }

    guard let folder else { return }

    // Stays set until the file is shown, so a step that withdraws this open asks again.
    shownSourceLost = true
    exitZoom()
    cancelPrefetchOpening()
    navGeneration += 1
    loadingName = held.name
    refresh()

    let generation = navGeneration

    navTask = Task { [weak self] in
      let result = await SourceLoader.openImage(in: folder, named: held.name)

      guard let self, generation == self.navGeneration, !self.closed else { return }

      self.navTask = nil

      switch result {
      case .success(let file):
        self.relisted = false
        self.show(file: file)

      case .failure(.replaced):
        // With no new list to come, nothing could open it, and asking again would not end.
        self.shownSourceLost = !folder.isScoped && !self.relisted
        self.folderReplaced(stepping: nil)

      case .failure(.access(let error)):
        self.shownSourceLost = false
        self.loadingName = nil
        self.notify(
          .warning,
          "\u{201C}\(held.name)\u{201D} could not be opened again. \(error.localizedDescription)",
          delivery: .message)
        self.refresh()
      }
    }
  }
}
