import AppletKit
import DirectoryResolution
import FileWatching
import Foundation
import LookupPool
import LookupWire
import StatusKit

/// Why something the user asked for was not done. Each attempt makes one of its own, so a second
/// refusal in the same words is told from the first and is announced again.
struct ExplorerNotice: Equatable {
  let text: String
  private let id = UUID()
}

/// A folder the tab left, and the rows that were picked in it, by their row keys.
struct ExplorerPlace: Equatable {
  var path: String
  var picked: Set<[UInt8]>
}

/// One tab of the explorer: its folder, what was listed there, the rows picked in it, the folders it
/// came through, and the requests under way for it. It has no AppKit.
///
/// Every move between folders goes through `move`, which checks no directory first. The listing's own
/// open says that a folder is gone or refused, so a move never falls back to another folder.
///
/// The folder's check, its listing, and its watch run in the lookup helpers. The entries and the
/// real path a program's read scope is checked against come from one open of the folder, and they
/// are taken together. A link in the listing takes its kind when its drive answers, and then moves
/// to its place.
///
/// A folder that could not be checked stays, and says so. Only one that is not there sends a new tab
/// home.
///
/// The folder is listed again when its watch reports a change and when the pane gains focus. One
/// listing runs at a time, and a refresh replaces the rows only once it is complete.
///
/// A watch lost to a crash is set up again at once. One lost because its helper was ended is not,
/// since it could stick the next helper. Only the tab of the focused pane sets it up again by
/// itself, and no more often than every `recoveryRenewal` seconds. The others wait for the user.
@MainActor
final class ExplorerTab: ViewerTab {
  static let historyLimit = 100

  /// The most rows one drag carries. AppKit looks at each file on the main thread as the drag
  /// starts, and this many take it about 0.1 seconds.
  nonisolated static let dragLimit = 500

  /// How long after a look at a drag's files began the drag still waits for its answer. It is the
  /// lister's `dragPatience`.
  var patience: TimeInterval

  /// Why something the user asked for was not done. It stands in the status line until the pick or
  /// the folder changes.
  private(set) var notice: ExplorerNotice?

  /// How long a refresh runs before the pane says that it reads. A folder that changes all the time
  /// is read every few seconds, and a word that came and went each time would only flicker.
  static let slowRefresh = 0.5

  /// How long after a tab set a lost watch up by itself before it may do so again, so a drive that
  /// sticks each time never has helpers ended and started in a loop.
  static let recoveryRenewal = 60.0

  /// Why a folder is listed again.
  enum RefreshReason {
    case event, focus
  }

  let id = AppletTabID.make()

  /// What the host reads of the tab. The applet writes its title and markers.
  let entry: AppletTabEntry

  /// What the tab saves. A tab whose folder does not change saves exactly what it was given.
  var tree: JSONValue

  /// True for a tab opened by the owner of the pane's group. It is held in memory only, since
  /// payload version 1 has no room for it.
  var openedByGroupOwner = false

  /// True while the tab is the selected one of its pane, so its listing waits ahead of the others.
  private var isInFront = false

  private(set) var folder: FileExplorerFolder

  /// The last listing taken, or nil before the folder was first listed.
  private(set) var listing: FolderSnapshot? {
    didSet { listingRevision += 1 }
  }

  /// True once a listing of the folder again has run for `slowRefresh` while `listing` still holds
  /// what the listing before it found. The pane says so, since a listing can wait for as long as a
  /// dead mount does.
  private(set) var isReadingAgain = false

  /// The picked entries, by their row keys. A key may be picked before its row has arrived. It is
  /// dropped once a complete listing does not hold it.
  private(set) var picked: Set<[UInt8]> = []

  /// The folders Back returns to, the latest last.
  private(set) var history: [ExplorerPlace] = []

  /// Moves with each move between folders, so the table tells a new folder from a changed one.
  private(set) var visit = 0

  /// Runs when the folder or what was listed there changes. It gets the path the tab held before.
  var onChange: ((_ oldPath: String) -> Void)?

  /// True for a restored or reopened tab, which keeps a folder that is gone.
  private let keepsMissingFolder: Bool

  /// Where Home goes.
  private let home: ResolvedDirectory

  private let lister: FolderLister
  private let scheduler: any WatchScheduler

  private var closed = false

  /// The requests that run now. A test waits for them through `settle`.
  private var pendingCheck: Task<Void, Never>?
  private var moveCheck: (@Sendable (Bool) -> Void)?
  private var pendingListing: Task<Void, Never>?
  private var pendingFocus: Task<Void, Never>?

  /// The placing of links under way. One runs at a time.
  private var pendingPlacing: Task<Void, Never>?

  /// How much the links had answered when the rows shown were placed.
  private var placedLinks = 0

  /// Moves whenever `listing` is replaced, so rows placed from an older one are told apart.
  private var listingRevision = 0

  /// Withdraws the listing that `pendingListing` reads.
  private var cancelListing: (() -> Void)?

  /// Moves the listing that `pendingListing` reads within the line it waits in.
  private var moveListing: ((Bool) -> Void)?
  private var skipListingWait: (() -> Void)?

  /// True from the start of a listing until it ends.
  private var isListing = false

  /// Moves with each listing, so a snapshot of one that was replaced is told apart and dropped.
  private var listingGeneration = 0

  /// True while the listing that runs is the first of its visit, so its rows show as they arrive.
  private var isFirstListing = false

  /// True when the folder is to be listed once more after the listing that runs.
  private var listsAgain = false

  /// Says that the refresh that runs is slow, once `slowRefresh` has passed.
  private var slowNote: (any ScheduledWork)?

  /// The watch of the folder of this visit. A refresh keeps it.
  private var watch: LookupWatchHandle?

  /// Moves with each watch made, so an event of one that was replaced is told apart and dropped.
  private var watchGeneration = 0

  /// True while the watch was lost with its helper and nothing has set it up since.
  private var watchIsLost = false

  /// Set from an automatic recovery until another may be made.
  private var recoveryWait: (any ScheduledWork)?

  /// True while the listing that runs was started to recover a lost watch, with nobody asking.
  private var isRecovering = false

  /// Whether this is the selected tab of the pane the user is in.
  var isFocused: () -> Bool = { false }

  /// What the links of this visit's folder lead to. A refresh keeps it.
  private var links: FolderLinks?

  /// True while the listing's view holds its rows back, for a press or a drag.
  private var isHeld = false

  /// A refresh that found the folder elsewhere while the rows were held. Its rows and its real path
  /// are taken together at the release, so a read scope is never judged on a folder other than the
  /// one whose rows show.
  private var heldRefresh: (snapshot: FolderSnapshot, generation: Int)?

  init(
    folder: FileExplorerFolder, tree: JSONValue? = nil, keepsMissingFolder: Bool,
    home: ResolvedDirectory, lister: FolderLister, scheduler: any WatchScheduler
  ) {
    entry = AppletTabEntry(id: id, title: folder.title)
    self.tree = tree ?? FileExplorerDescription.tree(folder: folder.path)
    self.folder = folder
    self.keepsMissingFolder = keepsMissingFolder
    self.home = home
    self.lister = lister
    self.scheduler = scheduler
    patience = lister.dragPatience
  }

  /// True while the folder is being checked, or while its listing has shown nothing yet.
  var isWaiting: Bool {
    switch folder.state {
    case .checking: true
    case .shown: listing.map { $0.state == .reading && $0.entries.isEmpty } ?? false
    case .requested: false
    }
  }

  func start() {
    switch folder.state {
    case .requested: checkFolder()
    case .shown: list()
    case .checking: break
    }
  }

  private func checkFolder() {
    folder.check()
    onChange?(folder.path)

    let generation = folder.generation
    let requested = folder.path
    let lister = lister
    let place = FolderCheckPlace(first: isInFront)

    moveCheck = place.setFirst
    pendingCheck = Task { [weak self] in
      let found = await lister.check(requested, place: place)

      self?.checked(found, generation: generation)
    }
  }

  private func checked(_ found: FolderCheck, generation: Int) {
    guard !closed, folder.generation == generation else { return }

    switch found {
    case .folder:
      show(folder.path)

    case .notFolder:
      guard keepsMissingFolder else {
        show(home.path)
        return
      }

      stay(.failed(ENOENT))

    case .unchecked(let reason):
      stay(.unchecked(reason))

    case .withdrawn:
      break
    }
  }

  /// Keeps the folder with the message of a listing that failed, so the tab is listed again at the
  /// next focus. That finds a folder whose volume has been mounted since.
  private func stay(_ state: FolderSnapshot.State) {
    folder.show(folder.path)
    startVisit()
    listing = FolderSnapshot(state: state, realPath: nil, entries: [])
    onChange?(folder.path)
  }

  /// The listed entries that are picked, in the listing's order.
  var pickedEntries: [FolderEntry] {
    guard folder.state == .shown, let listing, !picked.isEmpty else { return [] }

    return listing.entries.filter { picked.contains($0.rowKey) }
  }

  func pick(_ names: Set<[UInt8]>) {
    picked = names

    if notice != nil { say(nil) }
  }

  func say(_ text: String?) {
    notice = text.map { ExplorerNotice(text: $0) }
    onChange?(folder.path)
  }

  /// Says which entries were left behind by `action`, and why: a repaired name could be another
  /// file's, and a link whose drive has not answered may lead to a folder or a file.
  func sayLeftOut(_ entries: [FolderEntry], from action: String) {
    guard !entries.isEmpty else { return }

    let badNames = entries.filter { !$0.hasExactName }
    let unknown = entries.filter { $0.hasExactName && $0.kind == .link }
    var lines: [String] = []

    func names(_ entries: [FolderEntry]) -> String {
      StatusText.bounded(
        entries.map(\.name).joined(separator: ", "),
        maximumBytes: DirectoryWaitingView.maximumFolderBytes)
    }

    if !badNames.isEmpty {
      let why = badNames.count == 1 ? "the name has" : "the names have"

      lines.append("\(action), since \(why) invalid characters: \(names(badNames))")
    }

    if !unknown.isEmpty {
      let what = unknown.count == 1 ? "the link leads" : "the links lead"

      lines.append(
        "\(action), since it is not yet known where \(what): \(names(unknown))")
    }

    say(lines.joined(separator: ". "))
  }

  func setInFront(_ inFront: Bool) {
    isInFront = inFront
    moveCheck?(inFront)
    moveListing?(inFront)
  }

  /// The path a drag of `entry` carries, under the folder's real path. The typed path may hold a
  /// link that another program points elsewhere before the taker moves the file, so with no real
  /// path nothing travels. Nor does an entry whose name is not its own, which could name another
  /// file.
  func dragPath(of entry: FolderEntry) -> String? {
    guard entry.hasExactName, folder.state == .shown, let realPath = folder.realPath else {
      return nil
    }

    return FolderPath.appending(entry.name, to: realPath)
  }

  /// Why a drag of `entries` may not start, or nil when it may. A drag goes whole or not at all,
  /// and the status line says why one did not go.
  ///
  /// The files are looked at here, once the pointer has moved, so a press that is no drag starts
  /// nothing. A drag refused for what is already known looks at none. The main thread waits for
  /// them to answer, never longer than `patience`.
  func refuseDrag(of entries: [FolderEntry]) -> DragRefusal? {
    if notice != nil { say(nil) }

    guard let cause = dragRefusalCause(of: entries) else { return nil }

    let refusal = DragRefusal(cause: cause, dragged: entries)
    say(refusal.statusText)

    return refusal
  }

  private func dragRefusalCause(of entries: [FolderEntry]) -> DragRefusal.Cause? {
    let name = bounded(folder.title)

    guard entries.count <= Self.dragLimit else { return .tooMany }

    guard let realPath = folder.realPath, let path = LookupPath(realPath) else {
      return .unknownPath(folder: name)
    }

    guard entries.allSatisfy(\.hasExactName) else { return .names }

    let names = entries.map { Data($0.nameBytes) }

    /// The name to blame, and how many of the drag's rows share the blame with it.
    func blamed(_ asked: DragCheck.Asked) -> (what: String, others: Int) {
      guard case .rows(let rows) = asked, let first = rows.first else { return (name, 0) }

      return (bounded(entries[first].name), rows.count - 1)
    }

    switch lister.checkDrag(folder: path, names: names, patience: patience) {
    case .answered:
      return nil

    case .late(let asked):
      let (what, others) = blamed(asked)

      return .noAnswer(what: what, others: others)

    case .unchecked(.placesTaken, _):
      return .noPlace

    case .unchecked(let reason, let asked):
      return .notChecked(reason, what: blamed(asked).what)
    }
  }

  private func bounded(_ name: String) -> String {
    StatusText.bounded(name, maximumBytes: DirectoryWaitingView.maximumFolderBytes)
  }

  var canGoBack: Bool { !history.isEmpty }

  /// Where the folder stands, or nil when its path does not say. See `FolderPath.standing`.
  var standing: FolderPath? {
    FolderPath.standing(at: folder.path, realPath: folder.realPath)
  }

  var enclosingPath: String? { standing?.enclosing }

  func enter(_ entry: FolderEntry) {
    guard entry.hasExactName else {
      sayLeftOut([entry], from: "Not opened")
      return
    }

    move(to: FolderPath.appending(entry.name, to: folder.path), picking: [], records: true)
  }

  func goToEnclosing() {
    if let enclosingPath { go(to: enclosingPath) }
  }

  /// Goes to a folder of the path bar. One that holds the current folder has the way back to it
  /// picked.
  func go(to path: String) {
    let child = standing?.child(of: path)

    move(to: path, picking: child.map { [Array($0.utf8)] } ?? [], records: true)
  }

  func goHome() {
    move(to: home.path, picking: [], records: true)
  }

  func goBack() {
    guard !closed, let place = history.popLast() else { return }

    move(to: place.path, picking: place.picked, records: false)
  }

  private func move(to path: String, picking names: Set<[UInt8]>, records: Bool) {
    // A check that has not answered gives way even to the folder it asks about, and so does a
    // listing that failed.
    guard !closed, !(hasListing && FolderPath.same(path, folder.path)) else { return }

    if records { recordPlace() }

    pendingCheck?.cancel()
    userAsked()

    // Back to the folder that shows would do nothing, as after a folder that never listed.
    while let last = history.last, FolderPath.same(last.path, path) { history.removeLast() }

    picked = names
    notice = nil
    visit += 1
    show(path)
  }

  /// True while the folder shows and its listing has not failed.
  private var hasListing: Bool {
    guard folder.state == .shown else { return false }

    switch listing?.state {
    case .failed, .unchecked: return false
    default: return true
    }
  }

  /// Lists the folder at the user's word. After a failure it is listed from nothing, and it stays
  /// the folder of the tab whatever that finds.
  func reload() {
    guard !closed, folder.state == .shown else { return }

    userAsked()

    if hasListing {
      refresh(.event)
    } else {
      list()
    }

    // The listing that answers this may be one that already waits, so it is told either way.
    skipListingWait?()
  }

  /// Keeps the folder for Back, but only one that showed rows or listed to the end. Back from a
  /// folder that could not be read goes to the last one that could.
  private func recordPlace() {
    guard folder.state == .shown, let listing,
      listing.state == .complete || !listing.entries.isEmpty
    else { return }

    history.append(ExplorerPlace(path: folder.path, picked: picked))

    if history.count > Self.historyLimit { history.removeFirst() }
  }

  private func show(_ path: String) {
    let old = folder.path

    folder.show(path)
    list(replacing: old)
  }

  /// Lists the folder from nothing, under a watch of its own. The entries show as they arrive.
  private func list(replacing old: String? = nil) {
    startVisit()
    listing = FolderSnapshot(state: .reading, realPath: nil, entries: [])
    isReadingAgain = false
    onChange?(old ?? folder.path)
    read(showingAsItArrives: true)
  }

  /// Drops the watch and the links of the visit before, and makes them for this visit. The listing
  /// starts the watch and asks the links.
  private func startVisit() {
    watch?.stop()
    links?.stop()
    placedLinks = 0

    let visit = visit

    links = lister.makeLinks { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.linksAnswered(in: visit) }
      }
    }

    watchIsLost = false
    watch = makeWatch()
  }

  private func makeWatch() -> LookupWatchHandle {
    watchGeneration += 1

    let generation = watchGeneration

    return lister.makeWatch { [weak self] event in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.watchReported(event, generation: generation) }
      }
    }
  }

  private func linksAnswered(in reported: Int) {
    if reported == visit { placeLinks() }
  }

  /// Moves each link that has answered to its place among the rows that show. A large folder takes
  /// long to sort, so the rows are placed off the main thread and taken back when done.
  private func placeLinks() {
    guard !closed, pendingPlacing == nil, let links, links.version != placedLinks,
      let rows = listing?.entries
    else { return }

    let lister = lister
    let revision = listingRevision

    pendingPlacing = Task { [weak self] in
      let placed = await lister.place(rows, with: links)

      self?.take(placed, revision: revision)
    }
  }

  private func take(_ placed: PlacedRows, revision: Int) {
    pendingPlacing = nil

    guard !closed else { return }

    // Rows that were replaced meanwhile drop what was placed, and are placed afresh if they need it.
    if revision == listingRevision {
      placedLinks = placed.linksVersion

      if let rows = placed.rows, var shown = listing {
        shown.entries = rows
        listing = shown
        onChange?(folder.path)
      }
    }

    placeLinks()
  }

  private func watchReported(_ event: LookupWatchEvent, generation: Int) {
    guard !closed, generation == watchGeneration else { return }

    switch event {
    // Only the watch of a name says `unwatched`, and listing again says why.
    case .changed, .lost(.crashed), .lost(.unwatched):
      refresh(.event)

    case .lost(.ended):
      watchIsLost = true
      recoverIfDue()

    case .lost(.crashedAgain):
      giveUpWatch()
    }
  }

  /// Sets a lost watch up again, when this tab may do so by itself.
  private func recoverIfDue() {
    guard !closed, watchIsLost, recoveryWait == nil, folder.state == .shown, listing != nil,
      isFocused()
    else { return }

    watchIsLost = false
    recoveryWait = scheduler.schedule(after: Self.recoveryRenewal) { [weak self] in
      self?.recoveryWait = nil
      self?.recoverIfDue()
    }

    read(showingAsItArrives: false)
    isRecovering = true
  }

  /// The pane lost the keyboard. A listing that nobody asked for is withdrawn, so the pane lets go
  /// of its drive, and the watch waits for the user as an unfocused pane's does.
  func focusLeft() {
    guard !closed, isRecovering else { return }

    endListing()
    watch?.stop()
    watch = makeWatch()
    watchIsLost = true
    onChange?(folder.path)
  }

  /// The watch's helper kept crashing, so the folder is left unwatched until the user asks.
  private func giveUpWatch() {
    guard folder.state == .shown, listing != nil else { return }

    endListing()
    listing = FolderSnapshot(state: .unchecked(.watchKeptStopping), realPath: nil, entries: [])
    folder.setRealPath(nil)
    onChange?(folder.path)
  }

  /// Drops the listing that runs, if one does, and keeps what was last taken.
  private func endListing() {
    stopListing()
    listingGeneration += 1
    isListing = false
    isRecovering = false
    isReadingAgain = false
    listsAgain = false
  }

  /// The user asked for the folder, so a lost watch is no longer held back.
  private func userAsked() {
    watchIsLost = false
    isRecovering = false
    recoveryWait?.cancel()
    recoveryWait = nil
    watch?.renew()
  }

  /// Lists the folder again, and keeps its rows until the new listing is complete.
  ///
  /// It never cancels a listing that runs. One more follows it instead, so a folder that changes
  /// all the time still shows each listing. A focus during the first listing of a visit asks for no
  /// more, since that listing is as fresh as the focus.
  func refresh(_ reason: RefreshReason) {
    guard !closed, folder.state == .shown, listing != nil else { return }

    guard !isListing else {
      if reason == .event || !isFirstListing { listsAgain = true }
      return
    }

    read(showingAsItArrives: false)
  }

  /// Lists the folder again because the pane gained focus. One gain can be told twice, as when
  /// `focus()` moves the keyboard and the view reports that too, so the request waits for the main
  /// actor's next turn and counts once.
  func refreshForFocus() {
    guard !closed, pendingFocus == nil else { return }

    pendingFocus = Task { [weak self] in
      self?.pendingFocus = nil
      self?.userAsked()
      self?.refresh(.focus)
    }
  }

  /// Reads the folder. A read that is not shown as it arrives replaces the listing whole, so what
  /// is on screen stays until the new one is complete.
  private func read(showingAsItArrives: Bool) {
    stopListing()
    listingGeneration += 1
    isListing = true
    isFirstListing = showingAsItArrives
    isRecovering = false
    listsAgain = false

    let generation = listingGeneration

    // A refresh that follows a slow one goes on saying so.
    if !showingAsItArrives, !isReadingAgain {
      slowNote = scheduler.schedule(after: Self.slowRefresh) { [weak self] in
        self?.noteSlowRefresh(generation: generation)
      }
    }

    let request = lister.list(folder.path, first: isInFront, watch: watch, links: links)

    cancelListing = request.cancel
    moveListing = request.setFirst
    skipListingWait = request.skipRestartWait
    pendingListing = Task { [weak self] in
      for await snapshot in request.snapshots {
        guard showingAsItArrives || snapshot.state != .reading else { continue }

        self?.take(snapshot, generation: generation)
      }
    }
  }

  private func noteSlowRefresh(generation: Int) {
    guard !closed, listingGeneration == generation, isListing else { return }

    isReadingAgain = true
    onChange?(folder.path)
  }

  /// Takes what the listing's view says of the hold on its rows.
  func setHeld(_ rowsHeld: Bool) {
    isHeld = rowsHeld

    guard !rowsHeld, let held = heldRefresh else { return }

    heldRefresh = nil
    take(held.snapshot, generation: held.generation)
  }

  private func stopListing() {
    heldRefresh = nil
    slowNote?.cancel()
    cancelListing?()
    pendingListing?.cancel()
  }

  private func take(_ snapshot: FolderSnapshot, generation: Int) {
    guard !closed, listingGeneration == generation else { return }

    // The listing still counts as running, so what is reported meanwhile asks for one more.
    if isHeld, !isFirstListing, let realPath = snapshot.realPath, realPath != folder.realPath {
      slowNote?.cancel()
      heldRefresh = (snapshot, generation)
      return
    }

    // A listing that follows a recovery is one nobody asked for too, unless the user asked meanwhile.
    let followsRecovery = isRecovering && snapshot.state != .reading

    if snapshot.state != .reading {
      slowNote?.cancel()
      isListing = false
      isRecovering = false

      if !listsAgain { isReadingAgain = false }
    }

    if snapshot.state == .complete { picked = picked.filter(snapshot.names.contains) }

    var taken = snapshot
    taken.names = []

    listing = taken
    placedLinks = snapshot.linksVersion
    folder.setRealPath(snapshot.realPath)
    onChange?(folder.path)

    // A link can have answered since the snapshot was made.
    placeLinks()

    if !isListing, listsAgain {
      read(showingAsItArrives: false)
      isRecovering = followsRecovery
    }
  }

  /// Ends the watch and withdraws every lookup. A call already in the kernel cannot be ended, and
  /// its answer is dropped.
  func close() {
    closed = true
    watch?.stop()
    watch = nil
    recoveryWait?.cancel()
    recoveryWait = nil
    links?.stop()
    links = nil
    pendingCheck?.cancel()
    stopListing()
    pendingFocus?.cancel()
    pendingFocus = nil
  }

  /// Waits until no request runs. Tests use it. The app never waits.
  func settle() async {
    while true {
      lister.settle()

      // What a watch reported is handed over through the main queue, so it is taken in first.
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }

      let check = pendingCheck
      let listing = pendingListing
      let focus = pendingFocus

      await check?.value
      await listing?.value
      await focus?.value
      await pendingPlacing?.value

      if check == pendingCheck, listing == pendingListing, pendingFocus == nil,
        pendingPlacing == nil
      {
        return
      }
    }
  }
}
