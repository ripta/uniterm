import AppKit
import AppletKit
import SourceAccess
import TableData

/// A file that loads beside the table the pane shows.
///
/// The pane keeps its table, its description, and everything that follows them until the file
/// commits. The new file reads into a session of its own. That session shows at its first rows,
/// and streams the rest. It commits when its load ends completed, or stopped early with rows. A
/// failure, or a stop with no rows, ends the load without a commit.
@MainActor
final class DataAside {
  let file: URL
  let startDirectory: String

  /// The session reading the file. It is nil while the file is being found.
  var session: TableSession?

  /// What the pane saves once this file commits.
  var record: DataViewerDescription?
  var resolvedNotice: String?

  /// True once the new table has taken the screen.
  var isShown = false

  private var result: Result<Void, any Error>?
  private var waiter: CheckedContinuation<Void, any Error>?

  init(file: URL, startDirectory: String) {
    self.file = file
    self.startDirectory = startDirectory
  }

  /// Waits for the load to end. It returns at the commit and throws why the file did not load.
  func wait() async throws {
    try await withCheckedThrowingContinuation { continuation in
      if let result {
        continuation.resume(with: result)
      } else {
        waiter = continuation
      }
    }
  }

  /// Ends the load once. A second end changes nothing.
  func end(_ outcome: Result<Void, any Error>) {
    guard result == nil else { return }

    result = outcome
    waiter?.resume(with: outcome)
    waiter = nil
  }
}

/// What the table on screen carries while a new table covers it. The pane puts it back when the
/// new table leaves.
struct CoveredTable {
  var posted: AppletNotices
  var resolvedNotice: String?
  var loadOrigin: LoadOrigin
  var sortOrigin: LoadOrigin
  var view: TableViewState
}

/// A stop that left no rows, which keeps the old table as a failure does.
struct StoppedBeforeAnyRow: LocalizedError {
  var errorDescription: String? { DataViewerApplet.stoppedBeforeAnyRowText }
}

extension DataViewerApplet {
  // MARK: Starting

  /// Loads `file` beside the table the pane shows. See `SourceReplacing.beginAsideLoad`.
  public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    supersedeAside()

    guard !closed else { return Task { throw CancellationError() } }

    let job = DataAside(file: file, startDirectory: startDirectory)

    aside = job
    refresh()

    let task = Task { @MainActor [weak self] in
      guard let self else { throw CancellationError() }

      do {
        try await self.runAside(job)
      } catch {
        self.leave(job)
        self.resumeDeferredStart()

        throw error
      }
    }

    asideTask = task

    return task
  }

  /// Ends the load beside the pane's table, if one runs, so a later load or a closing pane takes
  /// its place. A new table that already took the screen leaves it at once, and the table it
  /// covered shows again until the next one has rows.
  func supersedeAside() {
    asideTask?.cancel()
    asideTask = nil

    guard let job = aside else { return }

    job.end(.failure(CancellationError()))
    leave(job)
  }

  private func requireCurrent(_ job: DataAside) throws {
    try Task.checkCancellation()

    guard job === aside, !closed else { throw CancellationError() }
  }

  // MARK: Loading

  private func runAside(_ job: DataAside) async throws {
    let found = await SourceResolver.resolve(path: job.file.path, bookmark: nil)

    try requireCurrent(job)

    let resolved: ResolvedSource

    switch found {
    case .failure(let error): throw TableLoadError(error)
    case .success(let source): resolved = source
    }

    var record = DataViewerDescription(startDirectory: job.startDirectory, path: job.file.path)

    record.bookmark = resolved.bookmark

    if let movedFrom = resolved.movedFrom {
      record.path = movedFrom
      job.resolvedNotice = "Moved. Found at \(movedFrom)."
    }

    job.record = record

    let session = TableSession(
      budget: budget, pageTarget: pageTarget, pairedWith: primary, loader: sessionLoader)

    job.session = session
    session.onChange = { [weak self] in self?.asideDidChange(job) }

    try await withTaskCancellationHandler {
      session.load(.file(resolved.file, sheet: nil))

      try await job.wait()
    } onCancel: {
      Task { @MainActor in job.end(.failure(CancellationError())) }
    }
  }

  /// Follows the new session. It takes the screen at its first rows and commits when its load ends.
  private func asideDidChange(_ job: DataAside) {
    guard job === aside, let session = job.session, !closed else { return }

    switch session.phase {
    case .idle:
      return

    case .loading:
      if !job.isShown, session.snapshot.rowCount > 0 {
        takeScreen(job)
      } else if job.isShown {
        refresh()
      }

    case .loaded:
      commit(job)

    case .stoppedAtBudget, .stoppedLowMemory:
      if session.snapshot.rowCount > 0 {
        commit(job)
      } else {
        leave(job)
        job.end(.failure(StoppedBeforeAnyRow()))
        resumeDeferredStart()
      }

    case .failed(let error):
      leave(job)
      job.end(.failure(error))
      resumeDeferredStart()
    }
  }

  // MARK: Taking the screen

  /// Shows the new table over the pane's own. The title, the listing, the read scope, and the
  /// current directory follow it. The saved description stays on the old file.
  private func takeScreen(_ job: DataAside) {
    guard let session = job.session else { return }

    job.isShown = true
    closePopovers()

    covered = CoveredTable(
      posted: posted, resolvedNotice: resolvedNotice, loadOrigin: loadOrigin,
      sortOrigin: sortOrigin, view: content.use(session))

    shownRecord = job.record
    posted.reset()
    resolvedNotice = job.resolvedNotice
    loadOrigin = .user
    sortOrigin = .user

    refresh()
  }

  /// The load ended with rows. The new file replaces the pane's file, the old session closes, and
  /// the description follows.
  private func commit(_ job: DataAside) {
    guard job === aside, let session = job.session, let record = job.record else { return }

    if !job.isShown { takeScreen(job) }

    let old = primary

    old.onChange = nil
    old.close()

    primary = session
    session.onChange = { [weak self] in self?.primaryDidChange() }

    deferredStart = nil
    self.record = record
    self.record.sheet = session.selectedSheet
    describesFromRecord = false
    restoreWaitsForStart = false
    shownRecord = nil
    covered = nil
    aside = nil
    asideTask = nil

    refresh()
    job.end(.success(()))
  }

  /// Runs the start that waited for a chosen file, when that file left the pane on its old one.
  private func resumeDeferredStart() {
    guard aside == nil, !closed, let origin = deferredStart else { return }

    deferredStart = nil
    start(origin: origin)
  }

  /// A change in the pane's own session. It matters to the screen only while that session is on it.
  func primaryDidChange() {
    guard aside?.isShown != true else { return }

    refresh()
  }

  /// Ends the new table without a commit. It closes and gives its lease back, and the table it
  /// covered shows again with its sort, filter, scroll, and the notices already posted for it.
  func leave(_ job: DataAside) {
    guard job === aside else { return }

    aside = nil

    let dropped = job.isShown && job.session?.query.isEmpty == false
    let name = job.file.lastPathComponent

    job.session?.onChange = nil
    job.session?.close()

    if job.isShown, let covered {
      closePopovers()

      _ = content.use(primary, restoring: covered.view)

      posted = covered.posted
      resolvedNotice = covered.resolvedNotice
      loadOrigin = covered.loadOrigin
      sortOrigin = covered.sortOrigin
      self.covered = nil
      shownRecord = nil
    }

    refresh()

    guard dropped, !closed else { return }

    let back = fileName.map { " \u{201C}\($0)\u{201D} is back." } ?? ""

    alerts.deliver(
      .warning,
      "The rows of \u{201C}\(name)\u{201D} that you sorted or filtered were dropped.\(back)",
      from: self, to: host)
  }
}
