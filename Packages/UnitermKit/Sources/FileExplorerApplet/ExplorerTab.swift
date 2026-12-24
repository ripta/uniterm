import AppletKit
import DirectoryResolution
import FileWatching
import Foundation
import StatusKit

/// Why something the user asked for was not done. Each attempt makes one of its own, so a second
/// refusal in the same words is told from the first and is announced again.
struct ExplorerNotice: Equatable {
  let text: String
  private let id = UUID()
}

/// A folder the tab left, and the names that were picked in it.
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
/// The folder's check, its listing, and its watch all run off the main thread. The entries and the
/// real path a program's read scope is checked against come from one open of the folder, and they
/// are taken together.
///
/// The folder is listed again when its watch reports a change and when the pane gains focus. One
/// listing runs at a time, and a refresh replaces the rows only once it is complete.
@MainActor
final class ExplorerTab: ViewerTab {
  static let historyLimit = 100

  /// The most rows one drag carries. AppKit looks at each file on the main thread as the drag
  /// starts, and this many take it about 0.1 seconds.
  static let dragLimit = 500

  /// How long after a look at a drag's files began the drag still waits for its answer.
  var patience: TimeInterval = 0.5

  /// Asks the disk about one path of a drag. See `DragCheck`.
  var reachProbe = DragCheck.system

  /// Where a look at a drag's files takes its place. Every tab of the app shares one.
  var dragSlots = DragCheckSlots.app

  /// The last look at what a drag would carry.
  private var dragCheck: DragCheck?

  /// Why something the user asked for was not done. It stands in the status line until the pick or
  /// the folder changes.
  private(set) var notice: ExplorerNotice?

  /// How long a refresh runs before the pane says that it reads. A folder that changes all the time
  /// is read every few seconds, and a word that came and went each time would only flicker.
  static let slowRefresh = 0.5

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
  private(set) var listing: FolderSnapshot?

  /// True once a listing of the folder again has run for `slowRefresh` while `listing` still holds
  /// what the listing before it found. The pane says so, since a listing can wait for as long as a
  /// dead mount does.
  private(set) var isReadingAgain = false

  /// The picked entries, by the bytes of their names. A name may be picked before its row has
  /// arrived. It is dropped once a complete listing does not hold it.
  private(set) var picked: Set<[UInt8]> = []

  /// The folders Back returns to, the latest last.
  private(set) var history: [ExplorerPlace] = []

  /// Moves with each move between folders, so the table tells a new folder from a changed one.
  private(set) var visit = 0

  /// Runs when the folder or what was listed there changes. It gets the path the tab held before.
  var onChange: ((_ oldPath: String) -> Void)?

  /// True for a restored or reopened tab, which keeps a folder that is gone.
  private let keepsMissingFolder: Bool

  private let directories: DirectoryResolver
  private let lister: FolderLister
  private let scheduler: any WatchScheduler

  private var closed = false

  /// The requests that run now. A test waits for them through `settle`.
  private var pendingCheck: Task<Void, Never>?
  private var pendingListing: Task<Void, Never>?
  private var pendingFocus: Task<Void, Never>?

  /// Withdraws the listing that `pendingListing` reads.
  private var cancelListing: (() -> Void)?

  /// Moves the listing that `pendingListing` reads within the line it waits in.
  private var moveListing: ((Bool) -> Void)?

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
  private var watch: FolderWatcher?

  /// True while the listing's view holds its rows back, for a press or a drag.
  private var isHeld = false

  /// A refresh that found the folder elsewhere while the rows were held. Its rows and its real path
  /// are taken together at the release, so a read scope is never judged on a folder other than the
  /// one whose rows show.
  private var heldRefresh: (snapshot: FolderSnapshot, generation: Int)?

  init(
    folder: FileExplorerFolder, tree: JSONValue? = nil, keepsMissingFolder: Bool,
    directories: DirectoryResolver, lister: FolderLister, scheduler: any WatchScheduler
  ) {
    entry = AppletTabEntry(id: id, title: folder.title)
    self.tree = tree ?? FileExplorerDescription.tree(folder: folder.path)
    self.folder = folder
    self.keepsMissingFolder = keepsMissingFolder
    self.directories = directories
    self.lister = lister
    self.scheduler = scheduler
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
    let directories = directories
    let keepsMissingFolder = keepsMissingFolder

    pendingCheck = Task { [weak self] in
      let found = await directories.checkUnlessCancelled(requested)

      self?.checked(found ?? (keepsMissingFolder ? nil : directories.home), generation: generation)
    }
  }

  private func checked(_ found: ResolvedDirectory?, generation: Int) {
    guard !closed, folder.generation == generation else { return }

    guard let found else {
      // Shown as a listing that failed, the tab is listed again at the next focus. That finds a
      // folder whose volume has been mounted since.
      folder.show(folder.path)
      startWatch()
      listing = FolderSnapshot(state: .failed(ENOENT), realPath: nil, entries: [])
      onChange?(folder.path)
      return
    }

    show(found.path)
  }

  /// The listed entries that are picked, in the listing's order.
  var pickedEntries: [FolderEntry] {
    guard folder.state == .shown, let listing, !picked.isEmpty else { return [] }

    return listing.entries.filter { picked.contains(Array($0.name.utf8)) }
  }

  func pick(_ names: Set<[UInt8]>) {
    picked = names

    if notice != nil { say(nil) }
  }

  func say(_ text: String?) {
    notice = text.map { ExplorerNotice(text: $0) }
    onChange?(folder.path)
  }

  /// Says which entries were left behind by `action`, since a repaired name could be another file's.
  func sayLeftOut(_ entries: [FolderEntry], from action: String) {
    guard !entries.isEmpty else { return }

    let names = StatusText.bounded(
      entries.map(\.name).joined(separator: ", "),
      maximumBytes: DirectoryWaitingView.maximumFolderBytes)
    let why = entries.count == 1 ? "the name is" : "the names are"

    say("\(action), since \(why) not valid UTF-8: \(names)")
  }

  func setInFront(_ inFront: Bool) {
    isInFront = inFront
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

  /// True when a drag of `entries` may start. It says why one may not, and names the rows one
  /// leaves behind, so a drag never carries part of a pick without a word.
  ///
  /// The files are looked at here, once the pointer has moved, so a press that is no drag starts
  /// nothing. The main thread waits for them to answer, never longer than `patience`.
  func allowsDrag(of entries: [FolderEntry]) -> Bool {
    if notice != nil { say(nil) }

    let name = StatusText.bounded(
      folder.title, maximumBytes: DirectoryWaitingView.maximumFolderBytes)

    guard entries.count <= Self.dragLimit else {
      say(
        "Nothing was dragged. A drag carries at most \(Self.dragLimit) items, "
          + "and this one had \(entries.count)")
      return false
    }

    guard folder.realPath != nil else {
      say("Nothing was dragged, since the real path of \(name) is not known")
      return false
    }

    if let paths = checkedPaths(of: entries), !answered(paths) {
      say("Nothing was dragged, since \(name) has not answered in time")
      return false
    }

    let leftOut = entries.filter { !$0.hasExactName }
    sayLeftOut(leftOut, from: "Not dragged")

    return leftOut.count < entries.count
  }

  /// True once `paths` have answered. A look at them that is still out is waited for and not
  /// started again. False at once when the app has no place for another look.
  private func answered(_ paths: [String]) -> Bool {
    if let dragCheck, dragCheck.isOut, dragCheck.paths == paths {
      return dragCheck.allAnswered(within: patience)
    }

    guard let check = DragCheck(paths: paths, slots: dragSlots, answers: reachProbe) else {
      return false
    }

    dragCheck = check

    return check.allAnswered(within: patience)
  }

  /// The folder's real path and then what a drag of `entries` carries, or nil when it carries none.
  private func checkedPaths(of entries: [FolderEntry]) -> [String]? {
    let paths = entries.compactMap(dragPath)

    guard !paths.isEmpty, let realPath = folder.realPath else { return nil }

    return [realPath] + paths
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
    move(to: directories.home.path, picking: [], records: true)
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

    if case .failed = listing?.state { return false }

    return true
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
    startWatch()
    listing = FolderSnapshot(state: .reading, realPath: nil, entries: [])
    isReadingAgain = false
    onChange?(old ?? folder.path)
    read(showingAsItArrives: true)
  }

  /// Drops the watch of the visit before, and makes one for this visit. The listing starts it.
  private func startWatch() {
    watch?.stop()

    let visit = visit

    watch = lister.makeWatch { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.watchReported(in: visit) }
      }
    }
  }

  private func watchReported(in reported: Int) {
    if reported == visit { refresh(.event) }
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
    listsAgain = false

    let generation = listingGeneration

    // A refresh that follows a slow one goes on saying so.
    if !showingAsItArrives, !isReadingAgain {
      slowNote = scheduler.schedule(after: Self.slowRefresh) { [weak self] in
        self?.noteSlowRefresh(generation: generation)
      }
    }

    let request = lister.list(folder.path, first: isInFront, watch: watch)

    cancelListing = request.cancel
    moveListing = request.setFirst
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

    if snapshot.state != .reading {
      slowNote?.cancel()
      isListing = false

      if !listsAgain { isReadingAgain = false }
    }

    if snapshot.state == .complete { picked = picked.filter(snapshot.names.contains) }

    var taken = snapshot
    taken.names = []
    listing = taken
    folder.setRealPath(snapshot.realPath)
    onChange?(folder.path)

    if !isListing, listsAgain { read(showingAsItArrives: false) }
  }

  /// Ends the watch and withdraws every request still waiting for a slot. One already in the kernel
  /// cannot be ended, and its answer is dropped.
  func close() {
    closed = true
    watch?.stop()
    watch = nil
    pendingCheck?.cancel()
    stopListing()
    pendingFocus?.cancel()
    pendingFocus = nil
  }

  /// Waits until no request runs. Tests use it. The app never waits.
  func settle() async {
    while true {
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

      if check == pendingCheck, listing == pendingListing, pendingFocus == nil { return }
    }
  }
}
