import AppKit
import AppletKit
import DocumentWire
import FileWatching
import PDFKit
import SourceAccess
import TextViewerModel

/// Why content loading beside the pane's document did not load. The code is what a program's wait
/// reports, and the message is what the status bar says.
struct AsideFailure: LocalizedError, Equatable {
  var message: String
  var code: RemoteFailure

  var errorDescription: String? { message }
}

/// What a finished aside load hands the pane to show. The page of Markdown has rendered already,
/// in a view the pane does not show yet.
enum AsideContent {
  case pdf(PDFDocument)
  case text(NSAttributedString, Contents)
  case markdown(MarkdownView)
}

/// Content that loads beside the document on screen.
///
/// The pane keeps its document, its description, and the program waits on its own loads until the
/// content commits. A PDF commits when it has been read and parsed, a decoded document when the
/// helper's reply has been decoded, and Markdown when a page that nobody sees yet reports that it
/// rendered.
@MainActor
final class TextAside {
  enum Source {
    case file(URL, startDirectory: String, sentByProgram: Bool)
    case inline(String)
  }

  let generation: Int
  let source: Source

  /// The program's `show-markdown` this load belongs to, if any. It stays held until the commit.
  let handle: Int?

  /// Set when the program sent the Markdown with the slide style. Only inline content has it.
  let slide: SlideContent?

  /// The watch on the new file. It starts before the file is read, so a write after the read is
  /// not lost. The pane takes it over at the commit.
  var watcher: FileWatcher?

  /// A change the watch saw before the commit. It applies once the pane shows the file.
  var change: FileSignature?
  var committed = false
  var helper: DocumentHelperJob?

  /// The generation of the document the standby page renders for this load. A message from an
  /// earlier document names another one.
  var renderGeneration: Int?

  /// Ends the load when the page has not reported in time. It ends with the wait.
  var timeout: Task<Void, Never>?

  private var finish: ((Result<Void, any Error>) -> Void)?
  private var ended: Result<Void, any Error>?

  init(generation: Int, source: Source, handle: Int?, slide: SlideContent? = nil) {
    self.generation = generation
    self.source = source
    self.handle = handle
    self.slide = slide
  }

  var file: URL? {
    if case .file(let file, _, _) = source { return file }

    return nil
  }

  /// Ends the wait on the standby page, once. An end that comes before the wait is kept for it.
  func end(_ result: Result<Void, any Error>) {
    guard ended == nil else { return }

    ended = result
    timeout?.cancel()
    timeout = nil

    let finish = finish

    self.finish = nil
    finish?(result)
  }

  func wait(_ finish: @escaping (Result<Void, any Error>) -> Void) {
    if let ended {
      finish(ended)
      return
    }

    self.finish = finish
  }
}

extension TextTab {
  // MARK: Starting

  /// Loads `file` beside what the tab shows. See `SourceReplacing.beginAsideLoad`.
  func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    startAside(
      .file(file, startDirectory: startDirectory, sentByProgram: false), handle: nil)
  }

  /// Loads a file a program sent beside what the tab shows. Its Markdown images resolve against
  /// no folder, as inline Markdown does. The flag moves to the tab at the commit, so a failed
  /// file never changes how the page on screen resolves its images.
  @discardableResult
  func beginSentAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    startAside(
      .file(file, startDirectory: startDirectory, sentByProgram: true), handle: nil)
  }

  /// Loads Markdown a program sent beside what the tab shows. The handle stays held until the
  /// page has rendered, and a failure fails only that handle.
  func beginInlineAside(_ text: String, slide: SlideContent? = nil)
    throws(AppletCommandError) -> Int
  {
    guard let handle = remote.begin(.load, held: true, tab: id) else {
      throw AppletCommandError(.failed, "the pane could not keep a result for the command")
    }

    startAside(.inline(text), handle: handle, slide: slide)

    return handle
  }

  @discardableResult
  private func startAside(
    _ source: TextAside.Source, handle: Int?, slide: SlideContent? = nil
  )
    -> AsideLoad
  {
    supersedeAside()

    guard !closed else { return Task { throw CancellationError() } }

    let job = TextAside(
      generation: asideGeneration, source: source, handle: handle, slide: slide)

    aside = job
    refresh()

    let task = Task { @MainActor [weak self] in
      guard let self else { throw CancellationError() }

      defer { self.endAside(job) }

      do {
        try await self.runAside(job)
      } catch let failure as AsideFailure {
        self.failAside(job, failure)

        throw failure
      }
    }

    asideTask = task

    return task
  }

  /// Ends the load beside the pane's document, if one runs, so a later load or a closing pane takes
  /// its place. The pane has changed nothing for it. A program's `show-markdown` waiting on it
  /// reads superseded. The standby page stays, since the load that takes its place reuses it.
  func supersedeAside() {
    asideTask?.cancel()
    asideTask = nil
    asideGeneration += 1

    guard let job = aside else { return }

    aside = nil
    release(job)

    if let handle = job.handle { remote.settle(handle, .superseded) }

    job.end(.failure(CancellationError()))
    refresh()
  }

  /// Lets go of what a load that did not commit holds.
  private func release(_ job: TextAside) {
    job.watcher?.stop()
    job.watcher = nil
    job.helper?.cancel()
    job.helper = nil
  }

  /// The load is over without a commit, or after one. Anything it still holds goes.
  private func endAside(_ job: TextAside) {
    guard aside === job else { return }

    aside = nil
    release(job)
    closeStandby()

    if let handle = job.handle { remote.settle(handle, .superseded) }

    refresh()
  }

  private func failAside(_ job: TextAside, _ failure: AsideFailure) {
    guard aside === job, !Task.isCancelled, job.generation == asideGeneration else { return }

    guard case .inline = job.source else { return }

    if let handle = job.handle { remote.settle(handle, .failed(failure.code)) }

    warnThatContentFailed(failure)
  }

  /// Posts the warning for Markdown a program sent that did not show. The pane keeps what it
  /// showed.
  private func warnThatContentFailed(_ failure: AsideFailure) {
    guard let pane else { return }

    host?.applet(
      pane, post: .warning,
      text: "The Markdown a program sent could not be shown: \(failure.message)")
  }

  private func requireCurrent(_ job: TextAside) throws {
    try Task.checkCancellation()

    guard job.generation == asideGeneration, !closed else { throw CancellationError() }
  }

  /// Ends the standby page and its web content process.
  func closeStandby() {
    guard let view = standby else { return }

    standby = nil
    content.removeStandby(view)
  }

  // MARK: Loading

  private func runAside(_ job: TextAside) async throws {
    switch job.source {
    case .inline(let text):
      let document = MarkdownDocument(
        text: Data(text.utf8), folder: nil, isInline: true, slide: job.slide)
      let view = try await renderBeside(document, for: job)

      try requireCurrent(job)
      commit(job, .markdown(view), resolved: nil)

    case .file(let file, _, let sentByProgram):
      try await runFile(job, file, sentByProgram: sentByProgram)
    }
  }

  private func runFile(_ job: TextAside, _ file: URL, sentByProgram: Bool) async throws {
    let resolved: ResolvedSource

    guard let sources = pane?.sources else { throw CancellationError() }

    switch await sources.resolve(path: file.path, bookmark: nil) {
    case .failure(let error):
      try requireCurrent(job)

      throw AsideFailure(
        message: error.errorDescription ?? "The file could not be opened.", code: .unreadable)

    case .success(let found):
      resolved = found
    }

    try requireCurrent(job)

    let watcher = makeWatcher(of: file) { [weak self] signature in
      guard let self else { return }

      if job.committed {
        fileChanged(signature)
      } else {
        job.change = signature
      }
    }

    job.watcher = watcher

    await watcher?.whenArmed()

    try requireCurrent(job)

    let loaded = try await load(job, file: resolved.file, sentByProgram: sentByProgram)

    try requireCurrent(job)
    commit(job, loaded, resolved: resolved)
  }

  private func load(_ job: TextAside, file: URL, sentByProgram: Bool) async throws -> AsideContent {
    let name = file.lastPathComponent
    let format = TextFormatRule.format(of: file)
    let limits = settings.limits
    let path = file.path

    guard let sources = pane?.sources else { throw CancellationError() }

    let source = SourceFile.forReading(
      nil, at: file, through: sources.folders, budget: sources.reads.lookedFiles)

    switch format {
    case .pdf:
      let limit = limits.maxPDFBytes
      let result = try await readInTurn(source, name: name, format: format) { checked, turn in
        PDFLoading.load(checked, path: path, limit: limit, isCancelled: { turn.isCancelled })
      }

      try requireCurrent(job)

      switch result {
      case .success(let loaded):
        return .pdf(loaded.document)

      case .failure(let error):
        let (text, code) = Self.failure(of: error, fileName: name, limits: limits)

        throw AsideFailure(message: text, code: code)
      }

    case .rtf, .word97, .wordXML:
      guard let kind = format.documentKind else {
        throw AsideFailure(message: "The file could not be opened.", code: .unsupported)
      }

      return try await decode(job, file: file, source: source, kind: kind, format: format)

    case .markdown:
      let limit = limits.maxMarkdownBytes
      let images = documentImages(at: [path])
      let result = try await readInTurn(source, name: name, format: format) { checked, turn in
        MarkdownLoading.load(
          checked, path: path, limit: limit, sentByProgram: sentByProgram, images: images,
          isCancelled: { turn.isCancelled })
      }

      try requireCurrent(job)

      switch result {
      case .failure(let error):
        let (text, code) = Self.failure(
          of: error, fileName: name, format: .markdown, limits: limits)

        throw AsideFailure(message: text, code: code)

      case .success(let document):
        return .markdown(try await renderBeside(document, for: job, fileName: name))
      }

    case .unsupported(let description):
      throw AsideFailure(
        message: TextFormatRule.unsupportedMessage(fileName: name, description: description),
        code: .unsupported)
    }
  }

  /// Runs `body` over the file in a turn of its drive. A read that fails throws what the status bar
  /// says.
  private func readInTurn<Value: Sendable>(
    _ source: SourceFile, name: String, format: TextFormat,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value
  ) async throws -> Value {
    try await readInTurn(source, name: name, format: format, body) { $0 }
  }

  /// As above, with `then` run while the drive's place is still held.
  private func readInTurn<Value: Sendable, Kept>(
    _ source: SourceFile, name: String, format: TextFormat,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value,
    then: @MainActor (Value) async throws -> Kept
  ) async throws -> Kept {
    guard let reads = pane?.sources.reads else { throw CancellationError() }

    let trail = readTrail
    let shown = [source.url.path]

    do {
      return try await reads.read(
        source, as: .view, isSelected: { [weak self] in self?.isSelectedTab ?? false },
        waiting: driveWaiting,
        { checked, turn in
          trail.note(checked, for: shown)

          return try body(checked, turn)
        }, then: then)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      let (text, code) = Self.failure(
        ofRead: error, fileName: name, format: format, limits: settings.limits)

      throw AsideFailure(message: text, code: code)
    }
  }

  private func decode(
    _ job: TextAside, file: URL, source: SourceFile, kind: DocumentKind, format: TextFormat
  ) async throws -> AsideContent {
    let name = file.lastPathComponent
    let path = file.path
    let limits = settings.limits
    let limit = limits.fileLimit(for: format)
    let gate = pane?.loadGate

    let opened = try await readInTurn(
      source, name: name, format: format,
      { checked, turn in
        try OpenedDocumentFile.reading(checked, path: path, limit: limit, turn: turn)
      },
      then: { [weak self] file in
        try await gate?.enter { self?.isSelectedTab ?? false }

        return file
      })

    defer { gate?.leave() }

    try requireCurrent(job)

    let current = DocumentHelperJob(settings: settings)

    job.helper = current
    helperStarts += 1

    let outcome = await withTaskCancellationHandler {
      await current.run(kind: kind, file: opened)
    } onCancel: {
      Task { @MainActor in current.cancel() }
    }

    job.helper = nil

    try requireCurrent(job)

    switch outcome {
    case .failure(let end):
      throw AsideFailure(
        message: Self.message(for: end, fileName: name, limits: limits), code: .renderFailed)

    case .success(let reply):
      let decoded = await DocumentReplyDecoder.decode(reply, limits: limits)

      try requireCurrent(job)

      switch decoded {
      case .success(let document):
        return .text(document.text, document.contents)

      case .failure(.overCap(let violation)):
        throw AsideFailure(message: violation.message(fileName: name), code: .tooLarge)

      case .failure(.misbehaved):
        throw AsideFailure(
          message:
            "The document reader sent something uniterm could not trust, so \u{201C}\(name)\u{201D} was not opened.",
          code: .renderFailed)
      }
    }
  }

  // MARK: Standby page

  /// Renders `document` in the standby page and returns it once the page reports it rendered. The
  /// page is not the pane's yet. A load that supersedes this one reuses the same page, so a run of
  /// loads makes one web content process and not one for each.
  private func renderBeside(
    _ document: MarkdownDocument, for job: TextAside, fileName: String? = nil
  ) async throws -> MarkdownView {
    guard let view = await standbyView(for: job) else {
      try requireCurrent(job)

      let subject = fileName.map { "\u{201C}\($0)\u{201D}" } ?? "the content"

      throw AsideFailure(
        message: "The Markdown viewer could not start, so \(subject) was not opened.",
        code: .viewerUnavailable)
    }

    try requireCurrent(job)

    view.show(document: document, anchor: nil)
    job.renderGeneration = view.generation
    parkWhileRendering(view)

    let subject = fileName.map { "\u{201C}\($0)\u{201D}" } ?? "The content"
    let bound = asideRenderBound

    job.timeout = Task { @MainActor [weak job] in
      try? await Task.sleep(for: bound)

      guard !Task.isCancelled, let job else { return }

      job.end(
        .failure(
          AsideFailure(
            message: "\(subject) took longer to render than uniterm allows, so it was not shown.",
            code: .renderFailed)))
    }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        job.wait { continuation.resume(with: $0) }
      }
    } onCancel: {
      Task { @MainActor in job.end(.failure(CancellationError())) }
    }

    try requireCurrent(job)

    return view
  }

  private func standbyView(for job: TextAside) async -> MarkdownView? {
    if let standby { return standby }

    guard case .success(let assets) = MarkdownAssets.shared else { return nil }

    guard
      let made = await MarkdownView.make(
        assets: assets, limits: settings.limits, pageDrawer: pageDrawer,
        reads: pane?.sources.reads ?? .shared)
    else {
      return nil
    }

    guard job.generation == asideGeneration, !closed else {
      made.close()
      return nil
    }

    if let standby {
      made.close()
      return standby
    }

    standby = made
    content.installStandby(made)
    made.apply(palette)

    made.onRendered = { [weak self, weak made] in
      if let made { self?.unpark(made) }

      guard let job = self?.renderingJob(of: made) else { return }

      job.end(.success(()))
    }

    made.onFailed = { [weak self, weak made] reason in
      if let made { self?.unpark(made) }

      guard let job = self?.renderingJob(of: made) else { return }

      let detail = reason.isEmpty ? "" : " \(reason)"

      job.end(
        .failure(
          AsideFailure(message: "The page could not be shown.\(detail)", code: .renderFailed)))
    }

    made.onTerminated = { [weak self, weak made] in
      if let made { self?.unpark(made) }

      guard let job = self?.renderingJob(of: made) else { return }

      job.end(
        .failure(
          AsideFailure(
            message: "The page that shows the document stopped.", code: .processEnded)))
    }

    return made
  }

  /// The load that waits on `view`'s page, when the message is about the document that load put
  /// there.
  private func renderingJob(of view: MarkdownView?) -> TextAside? {
    guard let view, view === standby, let job = aside, job.renderGeneration == view.generation
    else { return nil }

    return job
  }
}
