import AppKit
import AppletKit
import SourceAccess
import TableData

/// A file that loads beside the table a tab shows.
///
/// The tab keeps its table, its description, and everything that follows them until the file
/// commits. The new file reads into a session of its own. That session shows at its first rows,
/// and streams the rest. It commits when its load ends completed, or stopped early with rows. A
/// failure, or a stop with no rows, ends the load without a commit.
@MainActor
final class DataAside {
  let file: URL
  let startDirectory: String

  /// The session reading the file. It is nil while the file is being found.
  var session: TableSession?

  /// What the tab saves once this file commits.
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

/// What the table on screen carries while a new table covers it. The tab puts it back when the new
/// table leaves.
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

  /// Loads `file` beside the table the selected tab shows. See `SourceReplacing.beginAsideLoad`.
  public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    beginAsideLoad(in: selected, of: file, startDirectory: startDirectory)
  }

  /// Loads `file` beside the table `tab` shows, and leaves the selection where it was.
  func beginAsideLoad(in tab: DataTab, of file: URL, startDirectory: String) -> AsideLoad {
    supersedeAside(tab)

    guard !closed, !tab.closed else { return Task { throw CancellationError() } }

    let job = DataAside(file: file, startDirectory: startDirectory)

    tab.aside = job
    refresh(tab)

    let task = Task { @MainActor [weak self, weak tab] in
      guard let self, let tab else { throw CancellationError() }

      do {
        try await self.runAside(job, in: tab)
      } catch {
        self.leave(job, in: tab)
        self.resumeDeferredStart(of: tab)

        throw error
      }
    }

    tab.asideTask = task

    return task
  }

  /// Ends the load beside the tab's table, if one runs, so a later load or a closing tab takes
  /// its place. A new table that already took the screen leaves it at once, and the table it
  /// covered shows again until the next one has rows.
  func supersedeAside(_ tab: DataTab) {
    tab.asideTask?.cancel()
    tab.asideTask = nil

    guard let job = tab.aside else { return }

    job.end(.failure(CancellationError()))
    leave(job, in: tab)
  }

  private func requireCurrent(_ job: DataAside, in tab: DataTab) throws {
    try Task.checkCancellation()

    guard job === tab.aside, !closed, !tab.closed else { throw CancellationError() }
  }

  // MARK: Loading

  private func runAside(_ job: DataAside, in tab: DataTab) async throws {
    let found = await sources.resolve(path: job.file.path, bookmark: nil)

    try requireCurrent(job, in: tab)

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
      budget: budget, sources: sources, pageTarget: pageTarget, loader: sessionLoader)

    job.session = session
    session.waiting = tab.driveWaiting
    session.isSelected = tab.id == store.selected
    session.onChange = { [weak self, weak tab, weak job] in
      guard let self, let tab, let job else { return }

      asideDidChange(job, in: tab)
    }

    try await withTaskCancellationHandler {
      session.load(.file(resolved.file, sheet: nil))

      try await job.wait()
    } onCancel: {
      Task { @MainActor in job.end(.failure(CancellationError())) }
    }
  }

  /// Follows the new session. It takes the screen at its first rows and commits when its load ends.
  private func asideDidChange(_ job: DataAside, in tab: DataTab) {
    guard job === tab.aside, let session = job.session, !closed, !tab.closed else { return }

    switch session.phase {
    case .idle:
      return

    case .loading:
      if !job.isShown, session.snapshot.rowCount > 0 {
        takeScreen(job, in: tab)
      } else if job.isShown {
        refresh(tab)
      }

    case .loaded:
      commit(job, in: tab)

    case .stoppedAtBudget, .stoppedLowMemory:
      if session.snapshot.rowCount > 0 {
        commit(job, in: tab)
      } else {
        end(job, in: tab, failing: StoppedBeforeAnyRow())
      }

    case .failed(let error):
      end(job, in: tab, failing: error)
    }
  }

  /// Ends a load that failed by itself, then runs a restore that waited for it. The tab lets go of
  /// the load's task first. The restore cancels a load the tab still holds, and a cancelled load
  /// posts no warning for its file.
  private func end(_ job: DataAside, in tab: DataTab, failing error: any Error) {
    leave(job, in: tab)
    job.end(.failure(error))
    tab.asideTask = nil
    resumeDeferredStart(of: tab)
  }

  // MARK: Taking the screen

  /// Shows the new table over the tab's own. The title, the listing, the read scope, and the
  /// current directory follow it. The saved description stays on the old file.
  private func takeScreen(_ job: DataAside, in tab: DataTab) {
    guard let session = job.session else { return }

    job.isShown = true
    tab.closePopovers()

    let state = tab.view?.use(session) ?? TableViewState(scroll: .zero, widths: [:])

    tab.covered = CoveredTable(
      posted: notices.posted(for: tab.id), resolvedNotice: tab.resolvedNotice,
      loadOrigin: tab.loadOrigin, sortOrigin: tab.sortOrigin, view: state)

    tab.shownRecord = job.record
    notices.reset(tab.id)
    tab.resolvedNotice = job.resolvedNotice
    tab.loadOrigin = .user
    tab.sortOrigin = .user

    refresh(tab)
  }

  /// The load ended with rows. The new file replaces the tab's file, the old session closes, and
  /// the description follows.
  private func commit(_ job: DataAside, in tab: DataTab) {
    guard job === tab.aside, let session = job.session, let record = job.record else { return }

    if !job.isShown { takeScreen(job, in: tab) }

    let old = tab.primary

    old.onChange = nil
    old.close()
    tab.endReadingAgain()

    tab.bookmarkRenewal.cancel()
    tab.lookupUnanswered = false
    tab.show(session, reading: nil)
    wire(tab)

    tab.deferredStart = nil
    tab.record = record
    tab.record.sheet = session.selectedSheet
    tab.describesFromRecord = false
    tab.restoreWaitsForStart = false
    tab.shownRecord = nil
    tab.covered = nil
    tab.aside = nil
    tab.asideTask = nil

    refresh(tab)
    job.end(.success(()))
  }

  /// Runs the start that waited for a file loading aside, when that file left the tab on its old
  /// one.
  private func resumeDeferredStart(of tab: DataTab) {
    guard tab.aside == nil, !closed, !tab.closed, let origin = tab.deferredStart else { return }

    tab.deferredStart = nil
    startLoad(of: tab, origin: origin)
  }

  /// Ends the new table without a commit. It closes and gives its lease back, and the table it
  /// covered shows again with its sort, filter, scroll, and the notices already posted for it.
  func leave(_ job: DataAside, in tab: DataTab) {
    guard job === tab.aside else { return }

    tab.aside = nil

    let dropped = job.isShown && job.session?.query.isEmpty == false
    let name = job.file.lastPathComponent

    job.session?.onChange = nil
    job.session?.close()

    if job.isShown, let covered = tab.covered {
      tab.closePopovers()

      _ = tab.view?.use(tab.primary, restoring: covered.view)

      notices.restore(covered.posted, for: tab.id)
      tab.resolvedNotice = covered.resolvedNotice
      tab.loadOrigin = covered.loadOrigin
      tab.sortOrigin = covered.sortOrigin
      tab.covered = nil
      tab.shownRecord = nil
    }

    refresh(tab)

    guard dropped, !closed else { return }

    let back = tab.fileName.map { " \u{201C}\($0)\u{201D} is back." } ?? ""

    alerts.deliver(
      .warning,
      "The rows of \u{201C}\(name)\u{201D} that you sorted or filtered were dropped.\(back)",
      from: self, to: host)
  }
}
