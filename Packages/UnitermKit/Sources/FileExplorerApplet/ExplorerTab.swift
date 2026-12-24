import AppletKit
import DirectoryResolution

/// One tab of the explorer: its folder, what was listed there, and the requests under way for it.
/// It has no AppKit.
///
/// The folder's check, its listing, and the resolve of its real path all run off the main thread.
/// The entries and the real path a program's read scope is checked against come from one open of
/// the folder, and they are taken together.
@MainActor
final class ExplorerTab {
  let id = AppletTabID.make()

  private(set) var folder: FileExplorerFolder

  /// The last listing taken, or nil before the folder was first listed.
  private(set) var listing: FolderSnapshot?

  /// True while the folder is listed again and `listing` still holds what the listing before it
  /// found. The pane says so, since a listing can wait for as long as a dead mount does.
  private(set) var isReadingAgain = false

  /// Runs when the folder or what was listed there changes. It gets the path the tab held before.
  var onChange: ((_ oldPath: String) -> Void)?

  /// Runs when only what a read scope is checked against changes.
  var onSourceChange: (() -> Void)?

  /// True for a restored tab, which keeps a folder that is gone.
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

  /// True from the start of a listing until it ends.
  private var isListing = false

  /// Moves with each listing, so a snapshot of one that was replaced is told apart and dropped.
  private var listingGeneration = 0

  /// The folder generation the pending resolve asks about, so repeated focus on a folder that does
  /// not answer adds no more waiters.
  private var resolvingGeneration: Int?

  init(
    folder: FileExplorerFolder, keepsMissingFolder: Bool, directories: DirectoryResolver,
    realPaths: FolderRealPaths, lister: FolderLister
  ) {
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

  /// Shows the home folder in place of a folder that has not answered. Only the waiting view's
  /// button does this.
  func goHome() {
    guard !closed, isWaiting else { return }

    pendingCheck?.cancel()
    show(directories.home.path)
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
    let request = lister.list(folder.path)

    cancelListing = request.cancel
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
