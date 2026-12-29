import AppKit
import AppletKit
import BrowserApplet
import DirectoryResolution
import DocumentWire
import FileWatching
import HelperHost
import PDFKit
import SourceAccess
import StatusKit
@_exported import TextViewerModel
import Theme
import UniformTypeIdentifiers

/// One document of a text viewer pane: a PDF, RTF, Word, or Markdown file, or Markdown a program
/// sent, shown read-only.
///
/// A tab is a place, not a file. Opening another file into it, as a program's send does, changes
/// what it holds and leaves its identity. The pane keeps the list, the selection, and every report
/// to the host. A tab changes its own state and asks the pane to report it.
///
/// Every load goes through `replace`. The open panel, a drop, the router, and a restore all
/// reach the same path, which finds the file off the main thread. A PDF reads in full off the main
/// thread and parses in the app, as ADR-07 allows when isolation is not possible. RTF and Word
/// parse only in a sandboxed helper that the tab starts for the load and ends with it.
///
/// The record holds the file's path, bookmark, and view anchor, never the file's contents.
///
/// A controller can also show Markdown text in the tab. That inline content is the tab's second
/// source. The layout file records only that inline content was showing. The text rides in the
/// pane's undo-only part, so a reopen within the launch brings it back and a relaunch says it was
/// not restored.
///
/// The tab watches the file it shows and reloads when it changes. A reload runs the same load as
/// an open and swaps in only when that load succeeds, so a file that fails to parse leaves the
/// last good render on screen. A file caught half written can still parse, and the next write
/// reloads again. A reload reads the stored path alone and never follows the bookmark, since
/// an editor's save can move the path away for a moment.
///
/// A file a program sends, and Markdown it sends, loads beside the document on screen. The tab
/// swaps only once the new content has loaded, so content that fails leaves the tab's document and
/// its saved record alone. The standby Markdown page renders the new page while the old one stays
/// in view.
@MainActor
final class TextTab: ViewerTab {
  let id: AppletTabID
  let entry: AppletTabEntry

  /// The pane the tab belongs to. It is set before the tab does any work.
  weak var pane: TextViewerApplet?

  var host: (any AppletHost)? { pane?.host }

  static let untitled = "Text viewer"

  let content: TextViewerView
  let finder: FindCoordinator

  /// The pane's remote results, shared by every tab. Each tab holds its own load slots in it.
  let remote: TextViewerRemote

  /// The contents the shown document carries. The sidebar lists it.
  private(set) var contents = Contents.empty
  private(set) var record: TextViewerDescription
  private var opening: Task<Void, Never>?
  private var openGeneration = 0
  /// Ends the words of a reload that keeps the page, while one is told.
  private var reloadWaitOver: (@MainActor () -> Void)?
  private let paneRedraw = OpeningRedraw()
  private let asideRedraw = OpeningRedraw()

  /// What the current load reads its file from, when it was handed one.
  private(set) var currentSource: SourceFile?

  /// Renews the bookmark of the tab's file once the file is shown.
  private let bookmarkRenewal = BookmarkRenewal()

  /// Set when the last load could not check the tab's path or bookmark, so the pane offers to try
  /// again. It says whether that load would have followed the bookmark to a moved file.
  private var unansweredFollows: Bool?

  /// The content loading beside the document on screen, and the task that returns when it
  /// commits. A later load supersedes the one running. The generation tells a task whether it is
  /// still the current one.
  var aside: TextAside?
  var asideTask: AsideLoad?
  var asideGeneration = 0

  /// The Markdown page that renders the next document while the pane shows the last one. Loads
  /// that follow each other reuse it.
  var standby: MarkdownView?

  /// The longest a Markdown page may take to report that it rendered. A page whose script hangs
  /// never reports, and the load would stay up until the user chose another file. A large
  /// document renders in a few seconds, so the bound is generous. Tests shorten it.
  var asideRenderBound = Duration.seconds(60)

  /// The Markdown a program sent, while it shows.
  private var inline: InlineContent?

  /// True while the tab shows, or waits to show, Markdown a program sent with the slide style.
  var showsSlide: Bool { (inline ?? restoredInline)?.slide != nil }

  /// The notes a restore found in the undo-only part. They show when the tab starts, and until
  /// then a description of the tab still holds them.
  private var restoredInline: InlineContent?
  private var job: DocumentHelperJob?
  private(set) var resolvedNotice: String?
  private(set) var loadOrigin = LoadOrigin.user

  /// True while the tab shows a file a program sent. A tab shows one source at a time, and a
  /// user's open, a drop, or inline content replaces this one.
  private var sentByProgram = false
  private(set) var restoreWaitsForStart: Bool
  private var describesFromRecord: Bool

  /// The watch on the shown file, and the path it follows. The watch is made once a load finds the
  /// file, so it follows the path a restore found through the bookmark.
  private(set) var watcher: FileWatcher?
  private var watchedPath: String?

  /// What the watch last saw of the path. A load that finishes after the file went away must not
  /// clear the Moved or deleted segment.
  private var watchedExists = true
  private var fileGone = false

  /// True while a load that began as a reload has a render to keep. A failure then leaves the render
  /// in place and posts a warning.
  private var keepsRender = false
  private var reloadNotice: String?

  /// A change that arrived while a load ran. The load's end starts one more reload, so a file that
  /// is rewritten without pause is never starved by loads that each get cancelled. The last write
  /// is always the one shown.
  private var reloadQueued = false

  /// Set while the pane's view is off screen, such as a closed window. `isOffScreen` adds the case
  /// of a tab that is not the selected one, which needs no call to be true.
  private var leftScreen = false

  /// True while the tab is not on screen: it is not the selected one, or the pane's view is off
  /// screen. A tab off screen holds its file's content changes until it returns. A deleted file
  /// shows at once. A restored tab nobody selected is off screen from the start.
  var isOffScreen: Bool {
    leftScreen || (pane != nil && !isSelectedTab)
  }

  var isSelectedTab: Bool { pane?.selected === self }

  /// The latest change that arrived while the content was off screen, held for its return.
  private var heldChange: FileSignature?

  /// How the watch merges events. Tests shorten the windows through the pane.
  var watchPolicy = WatchPolicy.document

  /// False from the moment a document shows until its anchor is back in place, so a layout save
  /// in between describes the anchor it restores, not the top of the page.
  private var anchorApplied = true
  private var pendingAnchor: TextViewerAnchor?

  /// A PDF shown with no anchor starts at the top of the document. PDFKit does not put a document
  /// there on its own. Which scroll position it picks depends on whether the view already had a size
  /// when the document arrived, so a restore and a fresh open could differ.
  private var scrollsToTop = false
  private(set) var closed = false
  var palette = ThemePalette.latte
  private var pageObserver: (any NSObjectProtocol)?
  private let links: LinkHandler

  /// The origin of every link question the window asks for this tab. It ends when the tab closes
  /// or shows another document, so an answer never opens a link from a document that is gone.
  private var linkLifetime = LinkLifetime()
  let settings: DocumentHelperSettings

  /// Draws the PDF pages the tab's Markdown names. The page on screen and the one that renders
  /// beside it share it, so its limit on helpers holds across both.
  let pageDrawer: PageDrawer

  /// The message the tab shows now, for tests.
  private(set) var messageText: String?

  /// How many helper processes this tab has started to decode a document. A PDF tab starts none.
  /// The page draws of a Markdown tab count in `pageDrawer`.
  var helperStarts = 0

  /// The helper decoding now, if one is.
  var activeHelperProcessID: pid_t? { job?.processID ?? aside?.helper?.processID }

  /// The files the tab's reads opened, which a program is judged by beside the tab's path.
  let readTrail = ReadTrail()

  /// The files the images of the tab's Markdown documents opened, which a program's capture is
  /// judged by as well. They are kept apart, so an image outside a scope hides only the pixels.
  let imageTrail = ReadTrail()

  /// How many characters the shown RTF or Word document holds.
  private(set) var textLength: Int?

  /// The record the tab saves, as the layout file holds it. A change check copies a tree and
  /// encodes nothing. A tab restored from a file and never loaded keeps the tree it was read from.
  private var keptState: KeptRecord<TextViewerDescription>

  var kept: JSONValue { keptState.tree }

  /// An empty tab that starts in `startDirectory`. The directory is explicit, and the tab never
  /// reads it from another one.
  init(
    id: AppletTabID = .make(), startDirectory: String?, settings: DocumentHelperSettings,
    pageDrawer: PageDrawer, remote: TextViewerRemote
  ) {
    self.id = id
    entry = AppletTabEntry(id: id, title: Self.untitled)
    record = TextViewerDescription(startDirectory: startDirectory)
    restoreWaitsForStart = false
    describesFromRecord = false
    self.settings = settings
    self.pageDrawer = pageDrawer
    self.remote = remote
    keptState = KeptRecord(record)

    content = TextViewerView()
    finder = FindCoordinator(content: content)
    links = LinkHandler()

    wire()
    showMessage(Self.emptyText, offersOpen: true)
  }

  /// A tab built from a saved record. Nothing reads its file until it is first selected. Its view
  /// is built here, but no page, watcher, or helper starts until `start`.
  init(
    id: AppletTabID = .make(), restored value: TextRestoreValue, settings: DocumentHelperSettings,
    pageDrawer: PageDrawer, remote: TextViewerRemote
  ) {
    self.id = id
    entry = AppletTabEntry(
      id: id, title: value.record.path.map { ($0 as NSString).lastPathComponent } ?? Self.untitled)
    record = value.record
    keptState = KeptRecord(record: value.record, tree: value.tree)

    restoredInline = value.inline.map {
      InlineContent(
        restoring: $0.undo, text: $0.text, slide: $0.slide ? SlideContent(images: nil) : nil)
    }
    restoreWaitsForStart = record.path != nil || restoredInline != nil
    describesFromRecord = true
    self.settings = settings
    self.pageDrawer = pageDrawer
    self.remote = remote

    content = TextViewerView()
    finder = FindCoordinator(content: content)
    links = LinkHandler()

    wire()

    if record.path == nil, record.inlineContent, restoredInline == nil {
      showMessage(Self.inlineNotRestoredText, offersOpen: true)
      messageText = Self.inlineNotRestoredText
    } else {
      let waits = record.path != nil || restoredInline != nil

      if waits {
        showOpening()
      } else {
        showMessage(Self.emptyText, offersOpen: true)
      }
    }
  }

  /// What the pane says in place of content it is opening. It names the drive when that is not the
  /// startup disk.
  var openingText: String {
    pane?.sources.reads.openingText(of: record.path) ?? "Opening\u{2026}"
  }

  /// Shows that the content is being opened, and draws it once more for an open whose drive a link
  /// may still hide from the words.
  private func showOpening() {
    let words = openingText
    showMessage(words, offersOpen: false)

    guard let reads = pane?.sources.reads else { return }

    paneRedraw.after(openGeneration, in: reads) { [weak self] in
      guard let self, !closed,
        content.body == .message(words, offersOpen: false, offersReload: false)
      else { return }

      showMessage(openingText, offersOpen: false)
    }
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

  var shownFileName: String? {
    record.path.map { ($0 as NSString).lastPathComponent }
  }

  /// The title the tab's entry shows.
  var title: String { shownFileName ?? Self.untitled }

  private func wire() {
    content.onOpen = { [weak self] in self?.pane?.openPanelForNewTab() }
    content.onReload = { [weak self] in self?.reload() }
    content.onTryAgain = { [weak self] in self?.reload() }
    content.onDrop = { [weak self] urls in self?.pane?.handleDrop(urls) ?? false }
    content.onLayout = { [weak self] in self?.applyPendingAnchor() }
    content.textView.delegate = links
    content.pdfView.delegate = links
    content.setSidebar(visible: false)

    content.findBar.onQuery = { [weak self] query in self?.finder.queryChanged(query) }
    content.findBar.onStep = { [weak self] forward in self?.finder.step(forward: forward) }
    content.findBar.onClose = { [weak self] in self?.closeFind() }
    content.sidebar.onSelect = { [weak self] entry in self?.go(to: entry) }

    let builtIn: (BuiltInFindAction) -> Void = { [weak self] action in self?.perform(action) }

    content.textView.onFindAction = builtIn
    content.pdfView.onFindAction = builtIn

    links.onRefused = { [weak self] url in
      self?.pane?.deliver(
        .warning,
        "uniterm opens only http, https, and mailto links. It did not open \(url.absoluteString).")
    }

    links.onOpen = { [weak self] url in
      guard let self, let pane, let host else { return }

      let request = LinkRequest(url: url, lifetime: linkLifetime)

      Task { @MainActor in _ = await host.applet(pane, openLink: request) }
    }

    content.pdfView.onRefusedAction = { [weak self] _ in
      self?.pane?.deliver(
        .warning, "uniterm did not run a link in this PDF that leaves the document.")
    }

    pageObserver = NotificationCenter.default.addObserver(
      forName: .PDFViewPageChanged, object: content.pdfView, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  // MARK: Source

  private func endLinkQuestions() {
    linkLifetime.end()
    linkLifetime = LinkLifetime()
  }

  /// Shows the file of `source` in place of what the tab shows. The load before it stops. Nothing here touches
  /// the disk, so a missing or unreadable file shows its message in the tab. A new tab starts with
  /// the sidebar its tab record holds, which is hidden.
  func replace(with source: SourceFile, startDirectory: String, sentByProgram: Bool = false) {
    let file = source.url

    self.sentByProgram = sentByProgram

    record = TextViewerDescription(
      startDirectory: startDirectory, path: file.path, sidebarShown: record.sidebarShown)
    describesFromRecord = false
    restoreWaitsForStart = false
    restoredInline = nil

    open(path: file.path, bookmark: nil, anchor: nil, origin: .user, source: source)
  }

  /// Starts a load. A reload keeps the render on screen until the new one is ready, and reads the
  /// stored path alone.
  private func open(
    path: String, bookmark: Data?, anchor: TextViewerAnchor?, origin: LoadOrigin,
    reloading: Bool = false, source: SourceFile? = nil, ask: SourceAsk = SourceAsk(),
    followingAgain: Bool = false
  ) {
    startLoad(origin: origin, reading: source)
    record.inlineContent = false

    if !reloading { endLinkQuestions() }

    if !reloading {
      unwatch()
      fileGone = false
    }

    if case .message = content.body {
      keepsRender = false
    } else {
      keepsRender = reloading
    }

    let generation = openGeneration
    let follows = !reloading || followingAgain

    if !keepsRender { showOpening() }

    // The page stays through a reload, so only these words say that it has not finished.
    if keepsRender, origin == .user {
      reloadWaitOver = content.readWait.waitingForAnswer(
        from: pane?.sources.reads.driveName(of: path))
    }

    opening = Task { [weak self] in
      defer { self?.endReloadWait(of: generation) }

      guard let sources = self?.pane?.sources else { return }

      let result = await sources.resolve(
        path: path, bookmark: bookmark, followsBookmark: follows, ask: ask)

      guard let self, generation == self.openGeneration, !self.closed else { return }

      let file: URL

      switch result {
      case .success(let resolved):
        self.record.bookmark = resolved.bookmark
        file = resolved.file

        if let movedFrom = resolved.movedFrom {
          self.record.path = movedFrom
          self.resolvedNotice = "Moved. Found at \(movedFrom)."
        }

        self.bookmarkRenewal.start(resolved, using: sources) { [weak self] renewed in
          guard let self, !self.closed, self.record.bookmark == resolved.bookmark else { return }

          self.record.bookmark = renewed
          self.refresh()
        }

      // The file was handed over open, so a path that has lost it since still has it to show.
      case .failure where source?.isChecked == true:
        file = URL(fileURLWithPath: path, isDirectory: false)

      case .failure(let error):
        self.describesFromRecord = false

        if case .unchecked = error { self.unansweredFollows = follows }

        self.fail(error.errorDescription ?? "The file could not be opened.", .unreadable)
        return
      }

      self.watch(self.record.path ?? path, again: ask.again)
      await self.watcher?.whenArmed()

      guard generation == self.openGeneration, !self.closed else { return }

      let reading = SourceFile.forReading(
        source, at: file, through: sources.folders, asking: ask,
        budget: sources.reads.lookedFiles)
      self.currentSource = reading

      await self.load(file: file, source: reading, anchor: anchor, generation: generation)
      await self.noticeReplaced(source, generation: generation)
    }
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

    fileChanged(signature)
  }

  /// Ends whatever load runs and starts the bookkeeping for the next one. A command that started
  /// the load before is superseded, so a wait on it ends at once.
  ///
  /// `source` is what the new content reads its file from. Every change of content comes through
  /// here, so the tab never asks again for a file it no longer shows.
  private func startLoad(origin: LoadOrigin, reading source: SourceFile?) {
    cancelLoad()
    currentSource = source
    openGeneration += 1
    loadOrigin = origin
    resolvedNotice = nil
    reloadNotice = nil
    reloadQueued = false
    unansweredFollows = nil
    pane?.notices.reset(id)
    remote.supersedeLoad(tab: id)
    inline = nil
  }

  // MARK: Inline content

  /// Shows Markdown text in place of what the pane shows. The path goes, the watch stops, and a
  /// load still running is superseded, so a late file load or reload never replaces the text.
  func showInline(_ text: String, anchor shown: TextViewerAnchor?, slide: SlideContent? = nil) {
    let anchor = slide != nil ? nil : shown

    startLoad(origin: .user, reading: nil)
    endLinkQuestions()
    unwatch()
    fileGone = false
    keepsRender = false
    restoreWaitsForStart = false
    restoredInline = nil
    sentByProgram = false
    describesFromRecord = anchor != nil
    record.path = nil
    record.bookmark = nil
    record.anchor = nil
    record.inlineContent = true
    inline = InlineContent(text: text, slide: slide)

    let document = MarkdownDocument(
      text: Data(text.utf8), folder: nil, isInline: true, slide: slide)
    let generation = openGeneration

    if let view = content.markdownView {
      show(markdown: view, document: document, anchor: anchor)
      return
    }

    showOpening()
    refresh()

    opening = Task { [weak self] in
      guard let self else { return }

      let view = await markdownView(limits: settings.limits)

      guard generation == openGeneration, !closed else {
        if let view, content.markdownView !== view { view.close() }
        return
      }

      guard let view else {
        fail(
          "The Markdown viewer could not start, so the content was not shown.", .viewerUnavailable)
        return
      }

      show(markdown: view, document: document, anchor: anchor)
    }
  }

  /// Markdown a program sent, with the undo-only part that carries it. The part is encoded once,
  /// when the content arrives, so a description of the pane only reads it.
  private struct InlineContent {
    let text: String
    let slide: SlideContent?
    let undo: JSONValue?

    init(text: String, slide: SlideContent? = nil) {
      self.text = text
      self.slide = slide
      undo = try? JSONValue(encoding: InlineUndo(text: text, slide: slide == nil ? nil : true))
    }

    init(restoring undo: JSONValue, text: String, slide: SlideContent?) {
      self.text = text
      self.slide = slide
      self.undo = undo
    }
  }

  /// What the undo-only part holds for inline content: the text, and whether it was sent with the
  /// slide style. The style is absent for a document, so an older build reads the part unchanged.
  /// It never reaches the layout record.
  struct InlineUndo: Codable, Equatable, Sendable {
    var text: String
    var slide: Bool?
  }

  static let inlineNotRestoredText =
    "This pane showed content that a program sent. uniterm does not save that content, so it was not restored."

  /// The inline content an undo part carries, or nil when it holds none or holds more than a tab
  /// may keep.
  nonisolated static func keptInline(in state: JSONValue) -> KeptInline? {
    guard let kept = try? state.decoded(as: InlineUndo.self),
      kept.text.utf8.count <= TextViewerLimits.maxInlineMarkdownBytes
    else { return nil }

    return KeptInline(undo: state, text: kept.text, slide: kept.slide == true)
  }

  /// A remote scroll to a PDF page or an RTF character. It goes through the pane's anchor path,
  /// which waits for a first layout when the pane has none yet. Returns where the view landed, or
  /// the requested place when the pane has not laid out.
  func place(_ target: TextViewerAnchor) -> TextViewerAnchor {
    pendingAnchor = target
    anchorApplied = false
    applyPendingAnchor()

    return pendingAnchor == nil ? (currentAnchor() ?? target) : target
  }

  /// A remote scroll to a contents entry that is not in the Markdown page. Returns where it landed.
  func scroll(toEntry entry: ContentsEntry) -> TextViewerAnchor? {
    go(to: entry)

    return currentAnchor()
  }

  /// True while a load that has not shown its document runs: a file read or decode, or a Markdown
  /// page still rendering. A scroll or find then has nothing settled to act on.
  var loadInFlight: Bool {
    if opening != nil || aside != nil { return true }

    if case .markdown = content.body, let view = content.markdownView, !view.isRendered {
      return true
    }

    return false
  }

  // MARK: Watching

  /// Watches `path`, and keeps a watch of it that runs. With `again`, the user asked for the file,
  /// so a watch that was given up starts over.
  private func watch(_ path: String, again: Bool) {
    if watcher != nil, watchedPath == path, !(again && watcher?.givenUp != nil) { return }

    watcher?.stop()
    watcher = nil
    watchedPath = path
    watchedExists = true
    let url = URL(fileURLWithPath: path, isDirectory: false)

    watcher = makeWatcher(of: url, again: again) { [weak self] signature in
      self?.fileChanged(signature)
    }
  }

  /// A watcher of `url` for this tab. A tab nobody sees asks behind what somebody does see.
  func makeWatcher(
    of url: URL, again: Bool = false, onChange: @escaping @MainActor (FileSignature) -> Void
  ) -> FileWatcher? {
    guard let sources = pane?.sources else { return nil }

    let watcher = FileWatcher(
      url: url, looking: sources.watching, policy: watchPolicy,
      ask: FileAsk(isBackground: isOffScreen, skipsRestartWait: again), onChange: onChange)

    // Only the tab the pane shows recovers by itself.
    watcher.hasKeyboard = { [weak self] in
      self?.isSelectedTab == true && self?.pane?.container.hasKeyboard == true
    }
    watcher.onGiveUp = { [weak self] _ in self?.refresh() }

    return watcher
  }

  /// Why the shown file is no longer watched, or nil while it is.
  var watchGivenUp: String? { record.path == nil ? nil : watcher?.givenUp }

  /// The pane gained the keyboard, or the user selected the tab, so a watch that was ended comes
  /// back.
  func keyboardArrived() {
    watcher?.keyboardArrived()
    aside?.watcher?.keyboardArrived()
  }

  /// The tab was put in the pane without the user choosing it.
  func shownWithoutTheUser() {
    watcher?.shown()
    aside?.watcher?.shown()
  }

  func keyboardLeft() {
    watcher?.keyboardLeft()
    aside?.watcher?.keyboardLeft()
  }

  private func unwatch() {
    watcher?.stop()
    watcher = nil
    watchedPath = nil
    watchedExists = true
    heldChange = nil
  }

  /// The watch saw the path change. A tab that is off screen holds the latest change to its
  /// content for its return. A file that went away shows at once, so the notice names it while the
  /// user looks at another tab.
  func fileChanged(_ signature: FileSignature) {
    guard !closed, record.path != nil else { return }

    watchedExists = signature.exists

    if isOffScreen, signature.exists {
      heldChange = signature
      return
    }

    if !signature.exists { heldChange = nil }

    applyChange(signature)
  }

  private func applyChange(_ signature: FileSignature) {
    guard signature.exists else {
      guard !fileGone else { return }

      fileGone = true
      refresh()

      return
    }

    if opening != nil {
      reloadQueued = true
      return
    }

    reload(origin: .reload, byProgram: false)
  }

  /// The current load is over. A change that came during it starts one more.
  private func settleLoad() {
    defer { resumeSettleWaiters() }

    guard reloadQueued, !closed else { return }

    reloadQueued = false
    reload(origin: .reload, byProgram: false)
  }

  /// A load succeeded, so the pane shows what the file holds. The segment stays when the file went
  /// away while the load ran.
  private func loadSucceeded() {
    keepsRender = false
    reloadNotice = nil
    fileGone = !watchedExists
  }

  private func endReloadWait(of generation: Int? = nil) {
    guard generation == nil || generation == openGeneration else { return }

    reloadWaitOver?()
    reloadWaitOver = nil
  }

  private func cancelLoad() {
    endReloadWait()
    opening?.cancel()
    opening = nil
    bookmarkRenewal.cancel()
    job?.cancel()
    job = nil
  }

  private func load(
    file: URL, source: SourceFile, anchor: TextViewerAnchor?, generation: Int
  ) async {
    let name = file.lastPathComponent
    let path = file.path
    let format = TextFormatRule.format(of: file)
    let limits = settings.limits

    switch format {
    case .pdf:
      let limit = limits.maxPDFBytes
      let result = await readInTurn(source, name: name, format: format, generation: generation) {
        checked, turn in
        PDFLoading.load(checked, path: path, limit: limit, isCancelled: { turn.isCancelled })
      }

      guard let result, generation == openGeneration, !closed else { return }

      switch result {
      case .success(let loaded):
        show(pdf: loaded.document, anchor: anchor)

      case .failure(let error):
        let (text, code) = Self.failure(of: error, fileName: name, limits: limits)

        fail(text, code)
      }

    case .rtf, .word97, .wordXML:
      guard let kind = format.documentKind else { return }

      await loadDocument(
        file: file, source: source, kind: kind, format: format, anchor: anchor,
        generation: generation)

    case .markdown:
      await loadMarkdown(file: file, source: source, anchor: anchor, generation: generation)

    case .unsupported(let description):
      fail(
        TextFormatRule.unsupportedMessage(fileName: name, description: description), .unsupported)
    }
  }

  /// Runs `body` over the file in a turn of its drive. Nil when the read was withdrawn, or after the
  /// pane has said why the file could not be read. The load may be over by the time it returns.
  private func readInTurn<Value: Sendable>(
    _ source: SourceFile, name: String, format: TextFormat, generation: Int,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value
  ) async -> Value? {
    await readInTurn(source, name: name, format: format, generation: generation, body) { $0 }
  }

  /// As above, with `then` run while the drive's place is still held.
  private func readInTurn<Value: Sendable, Kept>(
    _ source: SourceFile, name: String, format: TextFormat, generation: Int,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value,
    then: @MainActor (Value) async throws -> Kept
  ) async -> Kept? {
    guard let reads = pane?.sources.reads else { return nil }

    let trail = readTrail
    let shown = [source.url.path, record.path].compactMap { $0 }

    do {
      let made = try await reads.read(
        source, as: loadOrigin == .reload ? .renewal : .view,
        isSelected: { [weak self] in self?.isSelectedTab ?? false }, waiting: driveWaiting,
        { checked, turn in
          trail.note(checked, for: shown)

          return try body(checked, turn)
        },
        then: { [weak self] value in
          // The drive's part of a reload is over. What is left decodes and draws.
          self?.endReloadWait(of: generation)

          return try await then(value)
        })

      return made
    } catch is CancellationError {
      return nil
    } catch {
      if generation == openGeneration, !closed {
        let (text, code) = Self.failure(
          ofRead: error, fileName: name, format: format, limits: settings.limits)

        fail(text, code)
      }

      return nil
    }
  }

  /// Says over the tab's content that its read waits for a drive.
  var driveWaiting: DriveWaiting {
    { [notice = content.readWait] drive in notice.waiting(for: drive) }
  }

  /// What the pane says, and the code a waiting command gets, for a read that threw.
  static func failure(
    ofRead error: any Error, fileName name: String, format: TextFormat, limits: TextViewerLimits
  ) -> (String, RemoteFailure) {
    switch error {
    case let error as FileReadError:
      return failure(of: error, fileName: name, format: format, limits: limits)

    case let error as LocalCopyError:
      return (error.message(for: "\u{201C}\(name)\u{201D}"), .unreadable)

    default:
      return (error.localizedDescription, .unreadable)
    }
  }

  /// What the pane says, and the code a waiting command gets, for a PDF that did not load.
  static func failure(
    of error: PDFLoadError, fileName name: String, limits: TextViewerLimits
  )
    -> (String, RemoteFailure)
  {
    switch error {
    case .read(let read):
      return failure(of: read, fileName: name, format: .pdf, limits: limits)

    case .notAPDF:
      return ("\u{201C}\(name)\u{201D} is not a PDF that macOS can open.", .unsupported)

    case .locked:
      return (
        "\u{201C}\(name)\u{201D} is password-protected, which the text viewer does not open.",
        .unsupported
      )
    }
  }

  /// What the pane says, and the code a waiting command gets, for a file that could not be read in
  /// full.
  static func failure(
    of error: FileReadError, fileName name: String, format: TextFormat, limits: TextViewerLimits
  ) -> (String, RemoteFailure) {
    switch error {
    case .access(let error):
      return (error.errorDescription ?? "The file could not be opened.", .unreadable)

    case .tooLarge(_, let bytes, _):
      return (limits.tooLargeMessage(fileName: name, bytes: bytes, format: format), .tooLarge)
    }
  }

  private func loadDocument(
    file: URL, source: SourceFile, kind: DocumentKind, format: TextFormat,
    anchor: TextViewerAnchor?, generation: Int
  ) async {
    let name = file.lastPathComponent
    let limits = settings.limits
    let path = file.path
    let limit = limits.fileLimit(for: format)
    let gate = pane?.loadGate

    // The drive's place is held until the gate lets this tab decode, so a drive has no more files
    // opened or copied than its places. The decoder is handed nothing that could keep it waiting.
    let opened = await readInTurn(
      source, name: name, format: format, generation: generation,
      { checked, turn in
        try OpenedDocumentFile.reading(checked, path: path, limit: limit, turn: turn)
      },
      then: { [weak self] file in
        try await gate?.enter { self?.isSelectedTab ?? false }

        return file
      })

    guard let opened else { return }

    defer { gate?.leave() }

    guard generation == openGeneration, !closed else { return }

    let current = DocumentHelperJob(settings: settings)
    job = current
    helperStarts += 1

    let outcome = await current.run(kind: kind, file: opened)

    if job === current { job = nil }

    guard generation == openGeneration, !closed else { return }

    switch outcome {
    case .failure(let end):
      fail(Self.message(for: end, fileName: name, limits: limits), .renderFailed)

    case .success(let reply):
      let decoded = await DocumentReplyDecoder.decode(reply, limits: limits)

      guard generation == openGeneration, !closed else { return }

      switch decoded {
      case .success(let document):
        show(text: document.text, contents: document.contents, anchor: anchor)

      case .failure(.overCap(let violation)):
        fail(violation.message(fileName: name), .tooLarge)

      case .failure(.misbehaved):
        fail(
          "The document reader sent something uniterm could not trust, so \u{201C}\(name)\u{201D} was not opened.",
          .renderFailed)
      }
    }
  }

  private func loadMarkdown(
    file: URL, source: SourceFile, anchor: TextViewerAnchor?, generation: Int
  ) async {
    let name = file.lastPathComponent
    let limits = settings.limits
    let path = file.path
    let limit = limits.maxMarkdownBytes
    let sent = sentByProgram
    let images = documentImages(at: [path, record.path].compactMap { $0 })
    let result = await readInTurn(source, name: name, format: .markdown, generation: generation) {
      checked, turn in
      MarkdownLoading.load(
        checked, path: path, limit: limit, sentByProgram: sent, images: images,
        isCancelled: { turn.isCancelled })
    }

    guard let result, generation == openGeneration, !closed else { return }

    switch result {
    case .failure(let error):
      let (text, code) = Self.failure(of: error, fileName: name, format: .markdown, limits: limits)

      fail(text, code)

    case .success(let document):
      guard let view = await markdownView(limits: limits) else {
        if generation == openGeneration, !closed {
          fail(
            "The Markdown viewer could not start, so \u{201C}\(name)\u{201D} was not opened.",
            .viewerUnavailable)
        }

        return
      }

      guard generation == openGeneration, !closed else {
        if content.markdownView !== view { view.close() }
        return
      }

      show(markdown: view, document: document, anchor: anchor)
    }
  }

  /// Where a document read from the files at `paths` notes the images it opens. They are noted
  /// under the tab's own path too, which is what a capture asks by.
  func documentImages(at paths: [String]) -> DocumentImages {
    DocumentImages(trail: imageTrail, sources: paths)
  }

  /// The pane's Markdown page. It is built when the first Markdown document opens and stays until
  /// the pane shows something else. A pane that never shows Markdown starts no web content process.
  private func markdownView(limits: TextViewerLimits) async -> MarkdownView? {
    if let existing = content.markdownView { return existing }

    guard case .success(let assets) = MarkdownAssets.shared else { return nil }

    return await MarkdownView.make(
      assets: assets, limits: limits, pageDrawer: pageDrawer,
      reads: pane?.sources.reads ?? .shared)
  }

  static func message(for end: DocumentDecodeEnd, fileName name: String, limits: TextViewerLimits)
    -> String
  {
    let quoted = "\u{201C}\(name)\u{201D}"

    switch end {
    case .cancelled:
      return "Opening \(quoted) was cancelled."

    case .declined(_, let text):
      return "\(quoted) could not be read. \(text)"

    case .helper(.crashed):
      return "\(quoted) could not be read. The document reader stopped while reading it."

    case .helper(.unresponsive):
      return "\(quoted) could not be read. The document reader stopped answering."

    case .helper(.overranTimeBound):
      let seconds = Int(limits.decodeTimeBound.components.seconds)

      return "\(quoted) took more than \(seconds) seconds to read, so uniterm stopped."

    case .helper(.overFootprint):
      return
        "\(quoted) needs more memory than the text viewer allows, so uniterm stopped reading it."

    case .helper(.misbehaved):
      return
        "The document reader sent something uniterm could not trust, so \(quoted) was not opened."

    case .helper(.versionMismatch):
      return DocumentProtocol.mismatchText

    case .helper(.unavailable(let text)):
      return text
    }
  }

  // MARK: Showing

  private func show(
    markdown view: MarkdownView, document: MarkdownDocument, anchor asked: TextViewerAnchor?
  ) {
    let anchor = placeToKeep(over: asked)
    opening = nil
    messageText = nil
    textLength = nil
    loadSucceeded()
    content.pdfView.document = nil
    content.textView.textStorage?.setAttributedString(NSAttributedString())
    finder.documentChanged()
    setContents(.empty)

    if content.markdownView !== view {
      attach(view)
      content.install(markdown: view)
      view.apply(palette)
    }

    content.show(.markdown)

    pendingAnchor = nil
    scrollsToTop = false
    anchorApplied = anchor == nil

    if anchor == nil { describesFromRecord = false }

    let start = anchor?.sourceLine.map {
      MarkdownAnchor(line: $0, fraction: anchor?.fraction ?? 0)
    }

    view.show(document: document, anchor: start)
    parkWhileRendering(view)
    refresh()
    settleLoad()
  }

  /// Gives the pane's callbacks to a Markdown page that is about to be the one it shows.
  private func attach(_ view: MarkdownView) {
    view.onRendered = { [weak self] in self?.markdownRendered() }
    view.onFailed = { [weak self] reason in self?.markdownFailed(reason) }
    view.onTerminated = { [weak self] in self?.markdownTerminated() }
    view.onLink = { [weak self] url in self?.links.handle(url) }
    view.onFindAction = { [weak self] action in self?.perform(action) }
  }

  private func markdownRendered() {
    if let view = content.markdownView { unpark(view) }

    anchorApplied = true
    describesFromRecord = false
    setContents(
      ContentsBuilders.markdown(
        content.markdownView?.headings ?? [], cut: content.markdownView?.headingsCut ?? false)
    )
    content.sidebar.isReady = true
    finder.documentReady()
    refresh()

    // The handle ends last, so a command sent on seeing `loaded` finds the contents in place.
    remote.settleLoad(.loaded, tab: id)
  }

  private func markdownFailed(_ reason: String) {
    if let view = content.markdownView { unpark(view) }

    let subject = record.path.map { "\u{201C}\(($0 as NSString).lastPathComponent)\u{201D}" }
    let detail = reason.isEmpty ? "" : " \(reason)"

    fail("\(subject ?? "The content") could not be shown.\(detail)", .renderFailed)
  }

  /// WebKit's content process ended. The pane keeps the last position in its description, says
  /// what happened, and offers Reload.
  private func markdownTerminated() {
    if let view = content.markdownView { unpark(view) }

    if !showsSlide, let anchor = content.markdownView?.anchor {
      record.anchor = .markdown(line: anchor.line, fraction: anchor.fraction)
    }

    describesFromRecord = true
    anchorApplied = true

    let text = "The page for this document stopped. Reload to show it again."

    remote.settleLoad(.failed(.processEnded), tab: id)
    finder.documentChanged()
    setContents(.empty)

    showMessage(text, offersOpen: false, offersReload: true)
    messageText = text
    refresh()
  }

  private func show(pdf document: PDFDocument, anchor asked: TextViewerAnchor?) {
    let anchor = placeToKeep(over: asked)
    content.removeMarkdown()
    opening = nil
    messageText = nil
    textLength = nil
    loadSucceeded()
    content.pdfView.document = document
    content.show(.pdf)
    finder.documentChanged()
    setContents(ContentsBuilders.pdf(document))
    content.sidebar.isReady = true
    pendingAnchor = anchor
    scrollsToTop = anchor == nil
    anchorApplied = anchor == nil

    if anchor == nil { describesFromRecord = false }

    refresh()
    applyPendingAnchor()
    finder.documentReady()
    remote.settleLoad(.loaded, tab: id)
    settleLoad()
  }

  func show(text: NSAttributedString, contents found: Contents, anchor asked: TextViewerAnchor?) {
    let anchor = placeToKeep(over: asked)
    content.removeMarkdown()
    opening = nil
    messageText = nil
    textLength = text.length
    loadSucceeded()
    content.pdfView.document = nil
    content.textView.textStorage?.setAttributedString(text)
    content.show(.text)
    finder.documentChanged()
    setContents(found)
    content.sidebar.isReady = true
    pendingAnchor = anchor
    scrollsToTop = false
    anchorApplied = anchor == nil

    if anchor == nil { describesFromRecord = false }

    refresh()
    applyPendingAnchor()
    finder.documentReady()
    remote.settleLoad(.loaded, tab: id)
    settleLoad()
  }

  /// The content has loaded, so the pane takes it in place of what it showed. This is the only
  /// place an aside load changes the pane, and it runs in the turn that found the content loaded.
  /// What a replace cleared when it began clears here: the description, the watch, the link
  /// questions, and the program waits on the file that goes.
  func commit(_ job: TextAside, _ loaded: AsideContent, resolved: ResolvedSource?) {
    aside = nil
    asideTask = nil
    job.helper = nil
    job.committed = true

    startLoad(origin: .user, reading: nil)
    endLinkQuestions()
    unwatch()
    fileGone = false
    keepsRender = false
    restoreWaitsForStart = false
    restoredInline = nil

    switch job.source {
    case .file(let file, let startDirectory, let sent):
      sentByProgram = sent
      record = TextViewerDescription(
        startDirectory: startDirectory, path: file.path, sidebarShown: record.sidebarShown)
      record.bookmark = resolved?.bookmark
      describesFromRecord = false

      watcher = job.watcher
      watchedPath = file.path
      watchedExists = true
      job.watcher = nil

      if !isOffScreen { watcher?.hurry() }

    case .inline(let text):
      sentByProgram = false
      describesFromRecord = false
      record.path = nil
      record.bookmark = nil
      record.anchor = nil
      record.inlineContent = true
      inline = InlineContent(text: text, slide: job.slide)
    }

    switch loaded {
    case .pdf(let document):
      closeStandby()
      show(pdf: document, anchor: nil)

    case .text(let text, let contents):
      closeStandby()
      show(text: text, contents: contents, anchor: nil)

    case .markdown(let view):
      standby = nil
      showRendered(markdown: view)
    }

    if let handle = job.handle { remote.settle(handle, .loaded) }

    if let change = job.change { fileChanged(change) }
  }

  /// Shows a Markdown page that has rendered already, in place of what the pane showed. The page
  /// it replaces closes.
  private func showRendered(markdown view: MarkdownView) {
    opening = nil
    messageText = nil
    textLength = nil
    loadSucceeded()
    content.pdfView.document = nil
    content.textView.textStorage?.setAttributedString(NSAttributedString())
    finder.documentChanged()
    setContents(.empty)

    attach(view)

    let heldKeyboard = content.promote(standby: view)

    view.apply(palette)
    content.show(.markdown)

    if heldKeyboard { view.focusPage() }

    pendingAnchor = nil
    scrollsToTop = false
    anchorApplied = true
    describesFromRecord = false

    markdownRendered()
  }

  /// Where content that just loaded goes. A reload left the old content up while it waited and read,
  /// so the place to keep is the one on screen as it is replaced, not the one it started from.
  private func placeToKeep(over asked: TextViewerAnchor?) -> TextViewerAnchor? {
    guard keepsRender, anchorApplied, let shown = currentAnchor() else { return asked }

    return shown
  }

  /// Puts a restored anchor in place once the view has a size to lay out in. A pane restored while
  /// off screen waits for its first layout. Until then `describe()` returns the anchor it holds.
  private func applyPendingAnchor() {
    guard pendingAnchor != nil || scrollsToTop, content.bounds.width > 0, content.bounds.height > 0
    else { return }

    // A layout pass inside this method calls it again. Reading the anchor once keeps the outer call
    // on the anchor it started with, however far the inner call got.
    let anchor = pendingAnchor

    switch content.body {
    case .pdf:
      guard let document = content.pdfView.document else { return }

      // The body sits inside stack views, so the document view has a frame only after a layout pass.
      content.layoutSubtreeIfNeeded()
      content.pdfView.layoutDocumentView()

      if let anchor {
        if let index = anchor.page, index < document.pageCount, let page = document.page(at: index)
        {
          let point = CGPoint(x: anchor.x ?? 0, y: anchor.y ?? page.bounds(for: .cropBox).maxY)

          content.pdfView.go(to: PDFDestination(page: page, at: point))
        }
      } else if let documentView = content.pdfView.documentView {
        // The document view is not flipped, so its top is its largest y.
        documentView.scroll(NSPoint(x: 0, y: documentView.bounds.maxY))
      }

    case .text:
      content.layoutSubtreeIfNeeded()
      scrollText(toCharacter: anchor?.characterIndex ?? 0)

    case .markdown, .message:
      return
    }

    pendingAnchor = nil
    scrollsToTop = false
    anchorApplied = true
    describesFromRecord = false
    refresh()
  }

  private func fail(_ text: String, _ code: RemoteFailure = .renderFailed) {
    defer { settleLoad() }

    remote.settleLoad(.failed(code), tab: id)

    if keepsRender {
      keepsRender = false
      opening = nil
      fileGone = !watchedExists

      if !fileGone { reloadNotice = text }

      refresh()
      return
    }

    content.removeMarkdown()
    finder.documentChanged()
    setContents(.empty)
    opening = nil
    describesFromRecord = false
    anchorApplied = true
    pendingAnchor = nil
    scrollsToTop = false
    content.pdfView.document = nil
    content.textView.textStorage?.setAttributedString(NSAttributedString())
    textLength = nil

    showMessage(text, offersOpen: true)
    if unansweredFollows != nil || currentSource?.isUnanswered == true { content.offerTryAgain() }
    messageText = text
    refresh()
  }

  private func showMessage(_ text: String, offersOpen: Bool, offersReload: Bool = false) {
    messageText = nil
    content.pdfView.document = nil
    content.show(.message(text, offersOpen: offersOpen, offersReload: offersReload))
  }

  static let emptyText = "Open a PDF, Markdown, RTF, or Word document, or drop one here."

  // MARK: Anchor

  private func scrollText(toCharacter index: Int) {
    let textView = content.textView

    guard let layout = textView.layoutManager, let container = textView.textContainer,
      textView.textStorage?.length ?? 0 > 0
    else { return }

    let length = textView.textStorage?.length ?? 0
    let location = min(max(index, 0), length - 1)
    // Non-contiguous layout estimates the height of text it has not laid out, and a position taken
    // from an estimate moves when the text above it is laid out. Laying out up to the target first
    // makes the position final.
    layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: location + 1))

    let glyphs = layout.glyphRange(
      forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
    let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)

    textView.scroll(NSPoint(x: 0, y: max(0, rect.minY + textView.textContainerInset.height)))
  }

  private func currentAnchor() -> TextViewerAnchor? {
    switch content.body {
    case .pdf:
      let pdfView = content.pdfView

      guard let destination = pdfView.currentDestination, let page = destination.page,
        let document = pdfView.document
      else { return nil }

      let point = destination.point

      return .pdf(
        page: document.index(for: page), x: Double(point.x), y: Double(point.y))

    case .text:
      let textView = content.textView

      guard let layout = textView.layoutManager, let container = textView.textContainer,
        textView.textStorage?.length ?? 0 > 0
      else { return nil }

      let top = content.scrollView.contentView.bounds.minY
      let point = NSPoint(x: 0, y: max(0, top - textView.textContainerInset.height))
      let index = layout.characterIndex(
        for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)

      return .text(characterIndex: index)

    case .markdown:
      guard let anchor = content.markdownView?.anchor else { return nil }

      return .markdown(line: anchor.line, fraction: anchor.fraction)

    case .message:
      return nil
    }
  }

  // MARK: Find and contents

  /// True while a document is on screen for the find commands to search.
  var canFind: Bool { !closed && finder.canFind }

  func showFind() {
    guard canFind else { return }

    finder.show()
  }

  func stepFind(forward: Bool) {
    finder.step(forward: forward)
  }

  func useSelectionForFind() {
    Task { @MainActor [weak self] in await self?.finder.useSelection() }
  }

  private func closeFind() {
    finder.close()
    content.focusBody()
  }

  private func perform(_ action: BuiltInFindAction) {
    switch action {
    case .show: showFind()
    case .next: stepFind(forward: true)
    case .previous: stepFind(forward: false)
    case .useSelection: useSelectionForFind()
    }
  }

  /// Show Contents is off for a document with no outline, unless the sidebar is already showing,
  /// since the command is also how the sidebar is hidden.
  var canShowContents: Bool {
    guard !closed, finder.canFind else { return false }

    return record.sidebarShown || !contents.isEmpty
  }

  var sidebarShown: Bool { record.sidebarShown }

  func toggleContents() {
    guard canShowContents else { return }

    record.sidebarShown.toggle()
    updateSidebar()
    refresh()
  }

  private func setContents(_ found: Contents) {
    contents = found
    content.sidebar.show(found)
    content.sidebar.isReady = false
    updateSidebar()
  }

  private func updateSidebar() {
    content.setSidebar(visible: record.sidebarShown && finder.canFind)
  }

  private func go(to entry: ContentsEntry) {
    switch entry.target {
    case .pdf(let index, _, let y):
      guard let document = content.pdfView.document, index < document.pageCount,
        let page = document.page(at: index)
      else { return }

      content.pdfView.show(page: page, at: y, clampedToPage: true)

    case .text(let index):
      scrollText(toCharacter: index)

    case .markdown(let heading):
      guard let view = content.markdownView else { return }

      Task { await view.scrollToHeading(heading) }
    }
  }

  // MARK: Tab

  /// Reads a restored tab's file, once. It runs when the pane starts for the selected tab, and
  /// when a hidden restored tab is first selected, so a pane restored with several tabs reads one.
  func start(origin: StartOrigin) {
    guard restoreWaitsForStart else { return }

    if let path = record.path {
      restoreWaitsForStart = false
      open(path: path, bookmark: record.bookmark, anchor: record.anchor, origin: origin.loadOrigin)
    } else if let restored = restoredInline {
      showInline(restored.text, anchor: record.anchor, slide: restored.slide)
    }
  }

  /// Reads the file again and shows it at the position the tab holds. A tab whose web content
  /// process ended comes back this way, with its images fetched afresh.
  func reload() {
    reload(origin: .user, byProgram: false)
  }

  /// A program's Reload, which keeps to a drive's restart wait.
  func reloadForProgram() {
    reload(origin: .user, byProgram: true)
  }

  /// Whether the tab watches its file, for tests.
  var isWatching: Bool { watcher != nil }

  /// Whether a load is running, for tests.
  var isLoading: Bool { opening != nil }

  /// True when the tab has a file to read again.
  var canReload: Bool { !closed && record.path != nil }

  /// The origin of the tab's first read when the user made the tab. A reopened tab sets it, since
  /// Reopen Closed Tab is the user's act whatever origin the pane started with.
  var userStartOrigin: StartOrigin?

  /// True when the tab shows Markdown, or will: the file's name says so, or the content a program
  /// sent is Markdown by definition. It reads the saved record, so it holds before the page view is
  /// built.
  var bodyPassesControllerKeys: Bool {
    if case .markdown = content.body { return true }

    if record.inlineContent { return true }

    guard let path = record.path else { return false }

    return TextFormatRule.format(forFileNamed: (path as NSString).lastPathComponent) == .markdown
  }

  // MARK: Parking

  /// The Markdown pages of this tab that sit in the pane's parking layer while they render.
  private var parked: [MarkdownView] = []

  /// How many pages the tab has in the parking layer now.
  var parkedCount: Int {
    prunedParked()

    return parked.count
  }

  private func prunedParked() {
    guard let layer = pane?.parkingLayer else {
      parked.removeAll()
      return
    }

    parked.removeAll { $0.superview !== layer }
  }

  /// A web view that is not in a window is throttled, and a render that waits on that may never
  /// finish. A hidden tab's view is out of the window, so its page that is rendering moves to the
  /// pane's parking layer, where it is in the window and draws nothing. It returns when it settles.
  func parkWhileRendering(_ view: MarkdownView) {
    prunedParked()

    guard isOffScreen, !view.isRendered, let layer = pane?.parkingLayer,
      !parked.contains(where: { $0 === view })
    else { return }

    view.removeFromSuperview()
    view.isStandby = true
    layer.park(view)
    parked.append(view)
    layer.onParked?(view)
  }

  /// Puts a parked page back in the tab's own view.
  func unpark(_ view: MarkdownView) {
    prunedParked()

    guard let index = parked.firstIndex(where: { $0 === view }) else { return }

    parked.remove(at: index)

    if view === content.markdownView {
      content.install(markdown: view)
      view.isStandby = false
    } else if view === standby {
      content.installStandby(view)
    } else {
      view.removeFromSuperview()
    }
  }

  func unparkAll() {
    prunedParked()

    for view in parked { unpark(view) }
  }

  /// Reads the file again. Inline content has no file, so it shows its text again. That is how the
  /// tab's Reload button recovers a page whose process ended.
  private func reload(origin: LoadOrigin, byProgram: Bool) {
    let anchor = content.markdownView?.anchor.map {
      TextViewerAnchor.markdown(line: $0.line, fraction: $0.fraction)
    }

    guard let path = record.path else {
      if let text = inline?.text {
        showInline(
          text, anchor: anchor ?? currentAnchor() ?? record.anchor, slide: inline?.slide)
      }

      return
    }

    // A file that could not be looked at is asked for again through a helper, at once only for the
    // user. A reload that uniterm starts itself goes by the path.
    let again = origin == .user ? currentSource?.retried(atOnce: !byProgram) : nil

    if origin == .user { watcher?.asked(atOnce: !byProgram) }

    // A first load that could not check its path has yet to look for a moved file.
    open(
      path: path, bookmark: record.bookmark, anchor: anchor ?? currentAnchor() ?? record.anchor,
      origin: origin, reloading: true, source: again,
      ask: SourceAsk(again: origin == .user && !byProgram),
      followingAgain: unansweredFollows == true)
  }

  /// Ends the tab's work and its hold on memory. The tab's page, watcher, helper, and loads go.
  func shutDown() {
    closed = true
    linkLifetime.end()
    remote.closeTab(id)
    unwatch()
    cancelLoad()
    supersedeAside()
    closeStandby()
    finder.documentChanged()
    content.removeMarkdown(parkingKeyboard: false)

    if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }

    pageObserver = nil
    content.pdfView.document = nil
    content.textView.textStorage?.setAttributedString(NSAttributedString())
    pane?.notices.forget(id)
    resumeSettleWaiters()
  }

  /// The tab went off screen. Content changes of its file are held from here on. A deleted file
  /// shows at once, and alerts go out at once.
  func leaveScreen() {
    leftScreen = true

    if let view = content.markdownView { parkWhileRendering(view) }

    if let standby { parkWhileRendering(standby) }
  }

  /// The tab is back on screen. The latest held file change applies now.
  func returnToScreen() {
    leftScreen = false
    unparkAll()
    watcher?.hurry()
    aside?.watcher?.hurry()

    if let held = heldChange {
      heldChange = nil
      applyChange(held)
    }
  }

  func focus() {
    content.focusBody()
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    content.apply(palette)
    standby?.apply(palette)
  }

  /// What undo carries for the tab's inline content, or nil when it shows none.
  var inlineUndo: JSONValue? { (inline ?? restoredInline)?.undo }

  /// The inline text the tab shows or waits to show, for a closed tab's record.
  var inlineText: String? { (inline ?? restoredInline)?.text }

  /// The record the tab saves now: its file, with the live anchor once it is applied.
  var savedRecord: TextViewerDescription {
    var description = record

    if !describesFromRecord, anchorApplied, let anchor = currentAnchor() {
      description.anchor = anchor
    }

    return description
  }

  /// Brings the kept record up to date. True when it changed, so the pane moves its revision.
  func syncSaved() -> Bool {
    keptState.sync(to: savedRecord)
  }

  // MARK: Display

  /// Brings the tab's sidebar, its notices, and its entry up to date, and tells the pane.
  func refresh() {
    guard !closed else { return }

    updateSidebar()
    pane?.tabDidRefresh(self)
    resumeSettleWaiters()
  }

  /// The callers waiting for the tab to have no load in flight.
  private var settleWaiters: [CheckedContinuation<Void, Never>] = []

  /// Returns once the tab has no load in flight: its file is read, its Markdown has rendered, and
  /// any content loading beside it has committed or failed. A tab already at rest returns at once,
  /// and a tab that closes releases its waiters. Callers wait on this instead of polling.
  func untilSettled() async {
    guard loadInFlight, !closed else { return }

    await withCheckedContinuation { settleWaiters.append($0) }
  }

  private func resumeSettleWaiters() {
    guard !loadInFlight || closed else { return }

    let waiting = settleWaiters

    settleWaiters = []

    for waiter in waiting { waiter.resume() }
  }

  /// True while the tab shows no file and no content, which is an empty tab a first open fills.
  var holdsNothing: Bool { record.path == nil && !record.inlineContent }

  /// The notices about what loaded in the tab, in the order they post.
  var loadNotices: [AppletNotice] {
    var notices: [AppletNotice] = []

    if let messageText {
      notices.append(AppletNotice(.warning, messageText, delivery: .historyOnly))
    }

    if let resolvedNotice {
      notices.append(AppletNotice(.info, resolvedNotice))
    }

    if let reloadNotice {
      notices.append(AppletNotice(.warning, reloadNotice))
    }

    if let watchGivenUp {
      notices.append(
        AppletNotice(
          .warning, "\(watchGivenUp) Choose Reload in the View menu to follow changes again."))
    }

    // The segment stays until the returned file has loaded. The reload that loads it starts the
    // notices over, so a refresh before it ends would call a file that is back moved or deleted.
    if fileGone, !watchedExists {
      let name = shownFileName ?? Self.untitled

      notices.append(
        AppletNotice(
          .warning,
          "\u{201C}\(name)\u{201D} was moved or deleted. The pane keeps the last version it read."
        ))
    }

    return notices
  }

  func segmentsForState() -> [AppletSegment] {
    var segments = bodySegments()

    if fileGone {
      segments.append(
        AppletSegment(
          symbolName: "exclamationmark.triangle", text: "Moved or deleted", style: .warning))
    }

    if watchGivenUp != nil {
      segments.append(
        AppletSegment(
          symbolName: "exclamationmark.triangle", text: "Not following changes", style: .warning))
    }

    if let file = aside?.file {
      segments.append(.opening(file, drive: pane?.sources.reads.driveName(of: file.path)))

      if let reads = pane?.sources.reads {
        asideRedraw.after(file.path, in: reads) { [weak self] in self?.refresh() }
      }
    } else {
      asideRedraw.end()
    }

    return segments
  }

  private func bodySegments() -> [AppletSegment] {
    switch content.body {
    case .pdf:
      guard let document = content.pdfView.document else { return [] }

      let page = content.pdfView.currentPage.map { document.index(for: $0) + 1 } ?? 1

      return [
        AppletSegment(
          symbolName: "doc.richtext", text: "Page \(page) of \(document.pageCount.formatted())")
      ]

    case .text:
      guard let textLength else { return [] }

      return [
        AppletSegment(
          symbolName: "doc.text", text: "\(textLength.formatted()) characters")
      ]

    case .markdown:
      guard let view = content.markdownView, view.isRendered else { return [] }

      return [
        AppletSegment(symbolName: "text.alignleft", text: "\(view.lineCount.formatted()) lines")
      ]

    case .message:
      return []
    }
  }
}

/// Answers the link clicks of the text view and the PDF view. Only the safe schemes open, and the
/// window decides where they go.
@MainActor
final class LinkHandler: NSObject, NSTextViewDelegate, @preconcurrency PDFViewDelegate {
  var onRefused: ((URL) -> Void)?

  /// Gives an openable link to the pane's host. The pane sets it as it wires itself.
  var onOpen: ((URL) -> Void)?

  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    handle(LinkPolicy.url(from: link))

    return true
  }

  func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
    handle(url)
  }

  func handle(_ url: URL?) {
    guard let url else { return }

    guard LinkPolicy.isOpenable(url) else {
      onRefused?(url)
      return
    }

    onOpen?(url)
  }
}

extension TextTab {
  /// The file the tab shows and its position in it, as the tab stores them. The live scroll
  /// position is a read of the view and stays out. The stored anchor is what the layout saves.
  func inspectionSection() -> AppletInspectionSection {
    AppletInspectionSection(
      id: "text-viewer", heading: "Text viewer",
      fields: [
        .text("path", "File", record.path),
        .encoded("anchor", "Stored position", record.anchor),
        .encoded("pending-anchor", "Position waiting to apply", pendingAnchor),
        .flag("anchor-applied", "Position applied", anchorApplied),
        .text("watched-path", "Watched path", watchedPath),
        .flag("file-gone", "File moved or deleted", fileGone),
        .text("load-origin", "Load origin", "\(loadOrigin)"),
      ])
  }
}
