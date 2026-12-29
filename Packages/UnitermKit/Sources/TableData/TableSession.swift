import Foundation
import SourceAccess

/// One pane's table: the load, the rows it holds, and the sort and filter over them.
///
/// The session runs on the main actor and does its work elsewhere. The load parses off the main
/// thread. Sorting and filtering run off it too, on an immutable snapshot, and a newer request
/// cancels an older one. The view reads `snapshot` and `selection`, and the session calls
/// `onChange` after either moves.
///
/// While rows arrive under a sort or filter, the view keeps the last finished result. New rows join
/// it only when a run over the newer snapshot ends, so the rows on screen are never out of order.
@MainActor
public final class TableSession {
  public enum Phase: Equatable {
    case idle
    case loading
    case loaded
    case stoppedAtBudget
    case stoppedLowMemory
    case failed(TableLoadError)
  }

  public private(set) var phase = Phase.idle

  /// What the table shows when another file took its path since it was opened.
  public enum Replacement: Equatable, Sendable {
    /// The rows are of the file that was opened, and the path holds another.
    case showingAsOpened

    /// A later read found another file at the path, and the rows are of that one.
    case showingNew
  }

  public private(set) var replacement: Replacement?
  public private(set) var snapshot = TableSnapshot.empty

  /// Moves when a new read's rows take the place of the old ones. A row number names the same row
  /// only while this holds still.
  public private(set) var rowsRevision = 0
  public private(set) var progress = LoadProgress()

  /// The rows to show.
  public private(set) var selection = RowSelection.all(count: 0) {
    didSet {
      if oldValue != selection { restartSearch() }
    }
  }

  /// The text the find bar searches for. It is apart from the filter. The filter decides which rows
  /// show, and the find query marks cells among the rows that show.
  public private(set) var findQuery = ""

  /// The cells the find query matched among the rows shown. Empty while a search runs.
  public private(set) var matches = SearchMatches.none

  /// The match the user stands on, as an index into `matches`.
  public private(set) var currentMatch: Int?

  /// True while a search runs over the rows shown.
  public private(set) var isSearching = false

  /// Counts the times the current match moved to a new place, so a view can scroll to it once.
  public private(set) var matchRevision = 0

  /// Why the last sort did not run, or nil when it ran or none was asked for. The rows then show in
  /// file order. A sort skipped for `pressure` runs again by itself once the level is normal.
  public private(set) var sortSkipReason: SortSkipReason?

  /// True when the last sort did not get the memory it needed.
  public var sortSkipped: Bool { sortSkipReason != nil }

  /// Why a load ended early, or nil when it has not.
  public enum StopReason: Equatable, Sendable {
    /// The file reached its own budget.
    case budget

    /// The system reported memory pressure.
    case pressure

    /// Every open file together reached the budget's ceiling. The load does not start again by
    /// itself. Opening the file again loads it.
    case ceiling

    /// A load that started again after memory pressure could not check its file, for the reason
    /// given. The rows stay, and nothing reads the file again until `tryAgain()`.
    case unchecked(String)
  }

  public private(set) var stopReason: StopReason?

  /// True while a load that the system's memory pressure stopped waits for the level to return to
  /// normal, and while the load that starts again has not yet passed the rows on screen. The rows
  /// it stopped with stay on screen the whole time. Only the budget's state guard waits.
  public private(set) var isWaitingForMemory = false

  /// Whether the file is being read again while the rows of the stopped read stay on screen.
  public var isReadingAgain: Bool { isRestarting }

  /// Why `tryAgain()` has a read to make, or nil when it has none, as while that read runs.
  public var uncheckedReason: String? {
    guard !isRestarting, case .unchecked(let reason)? = stopReason else { return nil }

    return reason
  }

  /// Whether the session's tab is the one on screen. Its load takes the next place of its file's
  /// drive before the others'. A session starts unselected, so a tab made while another
  /// is selected never competes as selected. The owner sets it where it makes a session and as the
  /// selection moves.
  public var isSelected = false

  /// The sheets of the workbook that is open, in order. Empty for a file that is not a workbook.
  public private(set) var sheets: [String] = []

  /// The sheet the rows come from. A sheet asked for shows here from the start, and the workbook's
  /// answer replaces it once the workbook has been read.
  public private(set) var selectedSheet: String?

  /// The sort and filter the user asked for. A restored query shows here from the start, and takes
  /// effect once the load ends.
  public private(set) var query = TableQuery()

  /// The columns that hold numbers, by the rule of `NumericColumns`. Decided off the main thread
  /// once the first rows arrive, and again when the load ends. Empty until the first decision.
  public private(set) var numericColumns = IndexSet()

  public var onChange: (() -> Void)?

  /// Reads a source and reports what it finds, off the main thread. The session reads files
  /// through `TableSession.readFile`. A test hands another to hold a load open at a chosen point.
  public typealias Loader =
    @MainActor @Sendable (TableRead, @escaping @Sendable (LoadEvent) -> Void) async -> Void

  public static let readFile: Loader = { read, emit in
    await TableLoader.load(read, emit: emit)
  }

  package var loader: Loader

  private let budget: TableBudget
  private let pageTarget: Int

  /// Opens the table's file again, and gives its reads their turns.
  private let sources: SourceResolver

  /// The files the session's reads opened. It outlives a new load, since the sheet list and the
  /// rows of an earlier read can stay.
  private let readTrail = ReadTrail()

  /// The real paths of the files the session's rows may come from, read as `path` or as the
  /// session's own path.
  public func realPaths(readAs path: String?) -> [String] {
    var own: String?

    if case .file(let url, _)? = source { own = url.path }

    return readTrail.realPaths(of: path) + readTrail.realPaths(of: own)
  }

  /// Told when a read must wait for a place on its file's drive.
  public var waiting: DriveWaiting?

  /// What the table's file is read from. A file that was handed over open is read from it once.
  private var reading: SourceFile?

  /// The file that was handed over open, whose path may hold another by the time it is read.
  private var handed: SourceFile?

  /// What the next look at the file is told.
  private var ask = SourceAsk()

  /// True when the file could not be looked at again, so the read is worth asking for once more.
  public var isUnanswered: Bool { reading?.isUnanswered == true }
  private var lease: TableBudget.Lease
  private var loadTask: Task<Void, Never>?

  /// Counts the reads the session started, so a read that was replaced stops being heard. A pressure
  /// restart starts a read without resetting the table, so this moves apart from `generation`.
  private var readGeneration = 0

  /// The lease of the rows on screen while a restarted read has not passed them. It keeps charging
  /// them until the new rows replace them.
  private var retiredLease: TableBudget.Lease?
  private var isRestarting = false
  private var pressureObservation: TableBudget.PressureObservation?
  private var evaluation: Task<Void, Never>?
  private var evaluationIsStale = false
  private var restoredQueryWaits = false
  private var generation = 0
  private var source: TableSource?

  /// The file the rows were last read from.
  private var readIdentity: FileIdentity?

  /// What a restarted read said of its file, held until its rows replace the ones on screen.
  private var restartRead: FileIdentity?
  private var searchTask: Task<Void, Never>?
  private var searchSequence = 0
  private var revealOnCompletion = false
  private var numericTask: Task<Void, Never>?
  private var numericStarted = false

  /// Where the next search puts the current match, as a row of the file and a column. The cell
  /// itself when it still matches. Otherwise the first match after it.
  private var searchAnchor = (row: 0, column: 0)

  /// The rows `matches` was found in, to turn a match back into a row of the file.
  private var matchSelection = RowSelection.all(count: 0)

  /// The least time between two sorts or filters of a growing table.
  private static let evaluationInterval = Duration.milliseconds(250)

  public init(
    budget: TableBudget = .shared, sources: SourceResolver,
    pageTarget: Int = TableLoader.defaultPageTarget,
    loader: @escaping Loader = TableSession.readFile
  ) {
    self.budget = budget
    self.sources = sources
    self.pageTarget = pageTarget
    self.loader = loader
    lease = budget.makeLease()

    if budget.policy == .stateGuard {
      pressureObservation = budget.observePressure { [weak self] _ in
        Task { @MainActor in self?.pressureDidChange() }
      }
    }
  }

  isolated deinit {
    loadTask?.cancel()
    evaluation?.cancel()
    searchTask?.cancel()
    numericTask?.cancel()
  }

  /// How a cell stands in the find: part of a match, the match the user stands on, or neither. The
  /// row is a position among the rows shown.
  public func matchState(row: Int, column: Int) -> MatchState {
    guard matches.contains(row: row, column: column) else { return .none }

    if let currentMatch, matches.position(at: currentMatch) == (row, column) { return .current }

    return .match
  }

  public enum MatchState: Sendable {
    case none
    case match
    case current
  }

  /// Rows the query shows.
  public var visibleCount: Int { selection.count }

  /// True when a budget or memory stop left no rows. The columns may be known by then, such as a
  /// workbook whose first page of rows was refused. A table with nothing in it would only look empty.
  public var stoppedBeforeAnyRow: Bool {
    (phase == .stoppedAtBudget || phase == .stoppedLowMemory) && snapshot.rowCount == 0
  }

  /// Replaces whatever the session holds with the source. The previous load stops. A restored query
  /// waits for the load to end, and an absent column in it is dropped then.
  public func load(
    _ source: TableSource, restoring restored: TableQuery? = nil,
    asking ask: SourceAsk = SourceAsk()
  ) {
    reset()
    self.ask = ask

    switch source {
    case .file(_, let sheet):
      self.source = source
      selectedSheet = sheet

    case .opened(let file, let url, let sheet):
      self.source = .file(url, sheet: sheet)
      reading = file
      handed = file
      selectedSheet = sheet

    case .embeddedJSON:
      self.source = source
    }

    query = restored ?? TableQuery()
    restoredQueryWaits = restored != nil
    phase = .loading

    startRead(isResume: false)

    onChange?()
  }

  /// Starts the next read, which takes its turn on the file's drive. The read stops being heard once
  /// the session resets or starts another read.
  private func startRead(isResume: Bool) {
    readGeneration += 1

    guard let content = nextContent() else { return }

    run(
      TableRead(
        content: content, lease: lease, pageTarget: pageTarget,
        kind: isResume ? .resumedTableLoad : .tableLoad, sources: sources, trail: readTrail,
        isSelected: { [weak self] in self?.isSelected ?? false }, waiting: waiting))
  }

  /// What the next read reads. A file that was read already is opened again by the helper of its
  /// drive, so no read goes by the path.
  private func nextContent() -> TableRead.Content? {
    switch source {
    case .file(let url, let sheet):
      let next = SourceFile.forReading(
        reading, at: url, through: sources.folders, asking: ask,
        budget: sources.reads.lookedFiles)
      let checksPath = next === handed

      reading = next
      ask = SourceAsk()

      return .file(url, sheet: sheet, from: next, checksPath: checksPath)

    case .embeddedJSON(let name, let bytes):
      return .embeddedJSON(name: name, bytes: bytes)

    case .opened, nil:
      return nil
    }
  }

  private func run(_ request: TableRead) {
    let started = readGeneration
    let read = loader
    let (stream, continuation) = AsyncStream.makeStream(of: LoadEvent.self)

    loadTask = Task { [weak self] in
      let producer = Task {
        await read(request, { continuation.yield($0) })
        continuation.finish()
      }

      await withTaskCancellationHandler {
        for await event in stream {
          // A replaced read's events are still taken out of the stream, which the read holds on to
          // for as long as it is stuck.
          guard let self, self.readGeneration == started else { continue }
          self.receive(event)
        }
      } onCancel: {
        producer.cancel()
      }
    }
  }

  /// A level change under the state guard. Back at normal, a load that pressure stopped starts
  /// again, and a sort that pressure skipped runs again.
  private func pressureDidChange() {
    guard budget.level == .normal else { return }

    if isWaitingForMemory, !isRestarting { restartLoad() }

    if sortSkipReason == .pressure, query.sort != nil {
      evaluation?.cancel()
      evaluation = nil
      evaluationIsStale = false
      startEvaluation()
    }
  }

  /// Reads the file again from the top. The rows the stopped load held stay on screen until the new
  /// read has more of them, so the pane never shows less than it did.
  private func restartLoad() {
    guard source != nil else { return }

    loadTask?.cancel()
    loadTask = nil

    retiredLease = lease
    lease = budget.makeLease()
    isRestarting = true

    startRead(isResume: true)
  }

  /// Reads the file again for a table that kept its rows because the file could not be checked.
  /// The user asked, so the look does not wait out a helper that kept stopping.
  public func tryAgain() {
    guard uncheckedReason != nil else { return }

    ask = SourceAsk(again: true)
    reading = reading?.retried(atOnce: true) ?? reading
    restartLoad()
    onChange?()
  }

  /// Takes the restarted read's rows in place of the stopped ones.
  private func adoptRestart() {
    guard isRestarting else { return }

    isRestarting = false
    rowsRevision += 1
    isWaitingForMemory = false
    retiredLease = nil
    stopReason = nil
    phase = .loading

    // Said with the change that shows the new rows.
    if let restartRead { _ = note(restartRead) }
    restartRead = nil
  }

  /// Puts the stopped rows' lease back after a restarted read did not pass them, and waits again.
  private func abandonRestart() {
    isRestarting = false
    restartRead = nil

    if let retiredLease {
      lease = retiredLease
      self.retiredLease = nil
    }
  }

  /// Shows a failure in place of rows, as for a file that could not be found.
  public func fail(_ error: TableLoadError, restoring restored: TableQuery? = nil) {
    reset()

    query = restored ?? TableQuery()
    phase = .failed(error)
    onChange?()
  }

  /// Shows another sheet of the open workbook. The new sheet starts with no sort and no filter,
  /// since its columns are not the old sheet's. The picker keeps its list while the sheet loads.
  public func selectSheet(_ name: String) {
    guard name != selectedSheet, sheets.contains(name), case .file(let url, _)? = source else {
      return
    }

    let listed = sheets
    let read = readIdentity
    let replaced = replacement

    load(.file(url, sheet: name))

    sheets = listed
    readIdentity = read
    replacement = replaced
    onChange?()
  }

  public func setSort(_ sort: SortSpec?) {
    restoredQueryWaits = false
    query.sort = sort
    queryDidChange()
  }

  /// A click on a column header sorts by it ascending. A second click sorts descending, and a third
  /// clears the sort.
  public func cycleSort(_ column: ColumnIdentity) {
    guard let current = query.sort, current.column == column else {
      setSort(SortSpec(column: column, ascending: true))
      return
    }

    setSort(current.ascending ? SortSpec(column: column, ascending: false) : nil)
  }

  public func setFilter(_ filter: String) {
    restoredQueryWaits = false
    query.filter = filter
    queryDidChange()
  }

  /// Sets the text to find among the rows shown. A newer text cancels the search of an older one.
  /// Typing more of the word, or deleting some, keeps the place. Any other text starts from the
  /// first match.
  public func setFind(_ text: String) {
    guard text != findQuery else { return }

    let lowered = text.lowercased()
    let before = findQuery.lowercased()
    let sameWord =
      !before.isEmpty && !lowered.isEmpty
      && (lowered.hasPrefix(before) || before.hasPrefix(lowered))

    findQuery = text
    restartSearch(keepingPlace: sameWord, reveal: !text.isEmpty)
    onChange?()
  }

  /// Moves to the next or the previous match, and wraps around at the ends. Nothing moves while a
  /// search runs or when nothing matched.
  public func stepMatch(forward: Bool) {
    guard !matches.isEmpty else { return }

    if let current = currentMatch {
      currentMatch = (current + (forward ? 1 : matches.count - 1)) % matches.count
    } else {
      currentMatch = forward ? 0 : matches.count - 1
    }

    matchRevision += 1
    onChange?()
  }

  /// Stops the load, gives the budget back, and drops the rows.
  public func close() {
    reset()
    phase = .idle
    query = TableQuery()
  }

  /// Runs the search again over the rows shown. A change of rows keeps the place. A change of query
  /// keeps it only for the same word. The view scrolls to the current match only when `reveal` is
  /// true, so a reload of rows never moves a view the user scrolled.
  private func restartSearch(keepingPlace: Bool = true, reveal: Bool = false) {
    searchTask?.cancel()
    searchTask = nil
    searchSequence += 1

    if keepingPlace {
      if let current = currentMatch, current < matches.count {
        let place = matches.position(at: current)

        if place.row < matchSelection.count {
          searchAnchor = (matchSelection.row(at: place.row), place.column)
        }
      }
    } else {
      searchAnchor = (0, 0)
    }

    revealOnCompletion = revealOnCompletion || reveal

    matches = .none
    currentMatch = nil

    guard !findQuery.isEmpty else {
      isSearching = false
      return
    }

    isSearching = true

    let snapshot = snapshot
    let selection = selection
    let text = findQuery
    let sequence = searchSequence
    let anchor = searchAnchor

    searchTask = Task { [weak self] in
      let outcome = await Self.search(snapshot, selection, text, anchor)

      guard let self, !Task.isCancelled, self.searchSequence == sequence, let outcome else {
        return
      }

      self.searchTask = nil
      self.isSearching = false
      self.matches = outcome.matches
      self.matchSelection = selection

      if !outcome.matches.isEmpty {
        self.currentMatch = outcome.start
      }

      if self.revealOnCompletion {
        self.revealOnCompletion = false
        self.matchRevision += 1
      }

      self.onChange?()
    }
  }

  @concurrent
  private static func search(
    _ snapshot: TableSnapshot, _ selection: RowSelection, _ text: String,
    _ anchor: (row: Int, column: Int)
  ) async -> (matches: SearchMatches, start: Int)? {
    guard
      let found = TableSearchEngine.run(
        snapshot, selection: selection, query: text, isCancelled: { Task.isCancelled })
    else { return nil }

    return (
      found,
      TableSearchEngine.startIndex(
        in: found, selection: selection, row: anchor.row, column: anchor.column)
    )
  }

  private func reset() {
    generation += 1
    rowsRevision += 1
    findQuery = ""
    readGeneration += 1
    loadTask?.cancel()
    loadTask = nil
    evaluation?.cancel()
    evaluation = nil
    evaluationIsStale = false
    numericTask?.cancel()
    numericTask = nil
    numericStarted = false
    numericColumns = IndexSet()

    let next = budget.makeLease()

    lease.release()
    retiredLease?.release()
    retiredLease = nil
    lease = next

    isRestarting = false
    isWaitingForMemory = false
    stopReason = nil

    snapshot = .empty
    progress = LoadProgress()
    sheets = []
    selectedSheet = nil
    source = nil
    reading = nil
    handed = nil
    readIdentity = nil
    restartRead = nil
    replacement = nil
    selection = .all(count: 0)
    sortSkipReason = nil

    revealOnCompletion = false
    matchSelection = .all(count: 0)
    restartSearch(keepingPlace: false)
  }

  /// Records which file the rows are of. True when that changes what the table says of it.
  private func note(_ identity: FileIdentity) -> Bool {
    let before = replacement

    if let readIdentity, readIdentity != identity { replacement = .showingNew }

    readIdentity = identity

    return replacement != before
  }

  private func receive(_ event: LoadEvent) {
    switch event {
    case .read(let identity):
      // The rows on screen are still the stopped read's, and may never be replaced.
      if isRestarting {
        restartRead = identity
      } else if note(identity) {
        onChange?()
      }

    // Only a handed file's first read asks, so no other read's rows are on screen by now.
    case .pathReplaced:
      if replacement == nil {
        replacement = .showingAsOpened
        onChange?()
      }

    case .snapshot(let next, let latest):
      if isRestarting {
        guard next.rowCount > snapshot.rowCount else { return }

        adoptRestart()
      }

      snapshot = next
      progress = latest
      adoptWorkbook(latest, clearsWithoutSheets: false)

      if !numericStarted, next.rowCount > 0 { decideNumericColumns() }

      snapshotDidChange()

    case .finished(let final, let end, let finalProgress):
      if isRestarting {
        if end == .cancelled { return }

        // A file that could not be checked says nothing of the rows held, so they stay. No return
        // to normal asks again, since only the user knows when the drive is back. With no rows to
        // keep, the failure shows in their place.
        if case .failed(.unchecked(_, let reason)) = end, snapshot.rowCount > 0 {
          abandonRestart()
          isWaitingForMemory = false
          stopReason = .unchecked(reason)
          onChange?()
          return
        }

        if end == .stoppedLowMemory, final.rowCount <= snapshot.rowCount {
          abandonRestart()
          isWaitingForMemory = budget.policy == .stateGuard
          stopReason = .pressure
          onChange?()

          if budget.level == .normal { restartLoad() }

          return
        }

        adoptRestart()
      }

      progress = finalProgress
      adoptWorkbook(finalProgress, clearsWithoutSheets: end == .completed || end.isStoppedEarly)

      switch end {
      case .completed:
        phase = .loaded
        stopReason = nil
        snapshot = final

      case .stoppedAtBudget:
        phase = .stoppedAtBudget
        stopReason = .budget
        snapshot = final

      case .stoppedAtCeiling:
        phase = .stoppedAtBudget
        stopReason = .ceiling
        snapshot = final

      case .stoppedLowMemory:
        phase = .stoppedLowMemory
        stopReason = .pressure
        isWaitingForMemory = budget.policy == .stateGuard
        snapshot = final

      case .failed(let error):
        phase = .failed(error)
        snapshot = .empty

      case .cancelled:
        return
      }

      if case .failed = phase {
        // A failed load keeps the stored query, so a save does not lose it.
      } else {
        applyRestoredQuery()
        decideNumericColumns()
      }

      snapshotDidChange()

      if isWaitingForMemory, budget.level == .normal { restartLoad() }
    }
  }

  /// Takes the workbook's sheet list and the sheet it chose. A finished load of a file with no
  /// sheets clears them, so a restored sheet name does not outlive a file that is not a workbook.
  private func adoptWorkbook(_ latest: LoadProgress, clearsWithoutSheets: Bool) {
    if !latest.sheets.isEmpty {
      sheets = latest.sheets
      selectedSheet = latest.selectedSheet
    } else if clearsWithoutSheets {
      sheets = []
      selectedSheet = nil
    }
  }

  /// Scans the snapshot for numeric columns off the main thread. A newer scan replaces an older
  /// one, and a reset drops it.
  private func decideNumericColumns() {
    numericStarted = true
    numericTask?.cancel()

    let snapshot = snapshot
    let started = generation

    numericTask = Task { [weak self] in
      let found = await Self.numeric(snapshot)

      guard let self, let found, !Task.isCancelled, self.generation == started else { return }

      self.numericTask = nil

      guard found != self.numericColumns else { return }

      self.numericColumns = found
      self.onChange?()
    }
  }

  @concurrent
  private static func numeric(_ snapshot: TableSnapshot) async -> IndexSet? {
    NumericColumns.find(in: snapshot, isCancelled: { Task.isCancelled })
  }

  /// Drops a stored sort whose column the file does not have, and lets the query take effect.
  private func applyRestoredQuery() {
    restoredQueryWaits = false

    if let sort = query.sort, !snapshot.columns.contains(where: { $0.identity == sort.column }) {
      query.sort = nil
    }
  }

  private func snapshotDidChange() {
    if query.isEmpty || restoredQueryWaits {
      selection = .all(count: snapshot.rowCount)
      sortSkipReason = nil
      onChange?()
      return
    }

    if evaluation == nil {
      startEvaluation()
    } else {
      evaluationIsStale = true
    }

    onChange?()
  }

  private func queryDidChange() {
    evaluation?.cancel()
    evaluation = nil
    evaluationIsStale = false

    if query.isEmpty {
      selection = .all(count: snapshot.rowCount)
      sortSkipReason = nil
      onChange?()
      return
    }

    startEvaluation()
    onChange?()
  }

  private func startEvaluation() {
    let snapshot = snapshot
    let query = query
    let started = generation
    let lease = lease

    evaluation = Task { [weak self] in
      let outcome = await Self.evaluate(snapshot, query, lease)

      guard let self, !Task.isCancelled, self.generation == started else { return }

      if case .done(let result, let skipped) = outcome {
        self.selection = result
        self.sortSkipReason = skipped
      }

      self.evaluation = nil

      let isStale = self.evaluationIsStale
      self.evaluationIsStale = false

      // Said before any wait, so a view never draws one result and reads rows from another.
      self.onChange?()

      if isStale {
        try? await Task.sleep(for: Self.evaluationInterval)

        if self.evaluation == nil, !Task.isCancelled, self.generation == started {
          self.startEvaluation()
        }
      }
    }
  }

  @concurrent
  private static func evaluate(
    _ snapshot: TableSnapshot, _ query: TableQuery, _ lease: TableBudget.Lease
  ) async -> QueryOutcome {
    TableQueryEngine.run(
      snapshot, query: query, isCancelled: { Task.isCancelled }, memory: SortMemory(lease: lease))
  }
}
