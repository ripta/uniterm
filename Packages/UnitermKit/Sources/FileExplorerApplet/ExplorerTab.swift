import AppletKit
import DirectoryResolution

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
/// The folder's check, its listing, and the resolve of its real path all run off the main thread.
/// The entries and the real path a program's read scope is checked against come from one open of
/// the folder, and they are taken together.
@MainActor
final class ExplorerTab: ViewerTab {
  static let historyLimit = 100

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

  /// True while the folder is listed again and `listing` still holds what the listing before it
  /// found. The pane says so, since a listing can wait for as long as a dead mount does.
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

  /// Runs when only what a read scope is checked against changes.
  var onSourceChange: (() -> Void)?

  /// True for a restored or reopened tab, which keeps a folder that is gone.
  private let keepsMissingFolder: Bool

  private let directories: DirectoryResolver
  private let realPaths: FolderRealPaths
  private let lister: FolderLister

  private var closed = false

  /// The requests that run now. A test waits for them through `settle`.
  private var pendingCheck: Task<Void, Never>?
  private var pendingListing: Task<Void, Never>?
  private var pendingRealPath: Task<Void, Never>?

  /// Withdraws the listing that `pendingListing` reads.
  private var cancelListing: (() -> Void)?

  /// Moves the listing that `pendingListing` reads within the line it waits in.
  private var moveListing: ((Bool) -> Void)?

  /// True from the start of a listing until it ends.
  private var isListing = false

  /// Moves with each listing, so a snapshot of one that was replaced is told apart and dropped.
  private var listingGeneration = 0

  /// The folder generation the pending resolve asks about, so repeated focus on a folder that does
  /// not answer adds no more waiters.
  private var resolvingGeneration: Int?

  init(
    folder: FileExplorerFolder, tree: JSONValue? = nil, keepsMissingFolder: Bool,
    directories: DirectoryResolver, realPaths: FolderRealPaths, lister: FolderLister
  ) {
    entry = AppletTabEntry(id: id, title: folder.title)
    self.tree = tree ?? FileExplorerDescription.tree(folder: folder.path)
    self.folder = folder
    self.keepsMissingFolder = keepsMissingFolder
    self.directories = directories
    self.realPaths = realPaths
    self.lister = lister
  }

  /// True while the folder is being checked, or while its listing has shown nothing yet.
  var isWaiting: Bool {
    switch folder.state {
    case .checking: true
    case .shown: listing.map { $0.state == .reading && $0.entries.isEmpty } ?? false
    case .requested, .missing: false
    }
  }

  func start() {
    switch folder.state {
    case .requested: checkFolder()
    case .shown: list()
    case .checking, .missing: break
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
      folder.markMissing()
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
  }

  func setInFront(_ inFront: Bool) {
    isInFront = inFront
    moveListing?(inFront)
  }

  var canGoBack: Bool { !history.isEmpty }

  /// Where the folder stands, or nil when its path does not say. See `FolderPath.standing`.
  var standing: FolderPath? {
    FolderPath.standing(at: folder.path, realPath: folder.realPath)
  }

  var enclosingPath: String? { standing?.enclosing }

  func enter(_ entry: FolderEntry) {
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
    pendingRealPath?.cancel()
    resolvingGeneration = nil

    // Back to the folder that shows would do nothing, as after a folder that never listed.
    while let last = history.last, FolderPath.same(last.path, path) { history.removeLast() }

    picked = names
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

  /// Lists the folder from nothing. The entries show as they arrive.
  private func list(replacing old: String? = nil) {
    listing = FolderSnapshot(state: .reading, realPath: nil, entries: [])
    onChange?(old ?? folder.path)
    read(showingAsItArrives: true)
  }

  /// Reads the folder. A read that is not shown as it arrives replaces the listing whole, so what
  /// is on screen stays until the new one is complete.
  private func read(showingAsItArrives: Bool) {
    stopListing()
    listingGeneration += 1
    isListing = true
    isReadingAgain = !showingAsItArrives

    let generation = listingGeneration
    let request = lister.list(folder.path, first: isInFront)

    cancelListing = request.cancel
    moveListing = request.setFirst
    pendingListing = Task { [weak self] in
      for await snapshot in request.snapshots {
        guard showingAsItArrives || snapshot.state != .reading else { continue }

        self?.take(snapshot, generation: generation)
      }
    }
  }

  private func stopListing() {
    cancelListing?()
    pendingListing?.cancel()
  }

  private func take(_ snapshot: FolderSnapshot, generation: Int) {
    guard !closed, listingGeneration == generation else { return }

    if snapshot.state != .reading {
      isListing = false
      isReadingAgain = false
    }

    if snapshot.state == .complete, !picked.isEmpty {
      picked = Set(snapshot.entries.lazy.map { Array($0.name.utf8) }.filter(picked.contains))
    }

    listing = snapshot
    _ = folder.setRealPath(snapshot.realPath)
    onChange?(folder.path)
  }

  /// Resolves the folder's real path again, and lists the folder again when it leads elsewhere than
  /// the listing did. The old listing and its path stay together until the new one is in.
  func refreshRealPath() {
    guard !closed, folder.state == .shown, listing != nil, !isListing,
      resolvingGeneration != folder.generation
    else { return }

    let generation = folder.generation
    let path = folder.path
    let realPaths = realPaths

    resolvingGeneration = generation
    pendingRealPath = Task { [weak self] in
      let answer = await realPaths.realPath(of: path)

      self?.resolved(answer, generation: generation)
    }
  }

  private func resolved(_ answer: String?, generation: Int) {
    guard !closed, folder.generation == generation else { return }

    resolvingGeneration = nil

    guard answer != folder.realPath, !isListing else { return }

    // A path that no longer resolves is withheld at once, since the listing may stall.
    if answer == nil, folder.setRealPath(nil) { onSourceChange?() }

    read(showingAsItArrives: false)
    onChange?(folder.path)
  }

  /// Withdraws every request still waiting for a slot. One already in the kernel cannot be ended,
  /// and its answer is dropped.
  func close() {
    closed = true
    pendingCheck?.cancel()
    stopListing()
    pendingRealPath?.cancel()
  }

  /// Waits until no request runs. Tests use it. The app never waits.
  func settle() async {
    while true {
      let check = pendingCheck
      let listing = pendingListing
      let realPath = pendingRealPath

      await check?.value
      await listing?.value
      await realPath?.value

      if check == pendingCheck, listing == pendingListing, realPath == pendingRealPath { return }
    }
  }
}
