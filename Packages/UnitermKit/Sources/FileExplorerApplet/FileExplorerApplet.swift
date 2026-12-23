import AppKit
import AppletKit
import DirectoryResolution
import Theme

/// A pane that holds a folder. It lists nothing yet.
///
/// A saved description may hold several tabs. The pane publishes the selected one only, keeps the
/// others as the trees it was given, and writes them all back.
///
/// The folder is checked off the main thread. A new pane whose folder is gone starts in the home
/// folder, as a terminal does. A restored pane keeps the folder and says it cannot be found.
@MainActor
public final class FileExplorerApplet: Applet {
  public let typeID = FileExplorerDescription.typeID
  public let isRunningSomething = false
  public weak var host: (any AppletHost)?

  let explorer = FileExplorerView()

  public var view: NSView { explorer }

  private let tabID = AppletTabID.make()
  private var authority = PaneAuthority.none

  /// The explorer's own resolver, which no terminal waits on.
  private let directories: DirectoryResolver
  private let realPaths: FolderRealPaths

  /// Every saved tab, in order. Only the selected one's entry is ever written.
  private var trees: [JSONValue]
  private let selected: Int

  /// The selected tab's folder.
  private(set) var folder: FileExplorerFolder

  /// True for a restored pane, which keeps a folder that is gone.
  private let keepsMissingFolder: Bool

  private var started = false
  private var closed = false

  /// The check and the real-path resolve that run now. A test waits for them through `settle`.
  private var pendingCheck: Task<Void, Never>?
  private var pendingRealPath: Task<Void, Never>?

  /// The folder generation the pending resolve asks about, so repeated focus on a folder that does
  /// not answer adds no more waiters.
  private var resolvingGeneration: Int?

  /// A pane in `start`. A resolved directory shows at once, a held one is checked when the pane
  /// starts, and none shows the home folder.
  public convenience init(
    start: StartDirectory? = nil, directories: DirectoryResolver, realPaths: FolderRealPaths
  ) {
    let folder: FileExplorerFolder

    switch start {
    case .resolved(let directory):
      folder = FileExplorerFolder(path: directory.path, state: .shown)

    case .held(let path):
      folder = FileExplorerFolder(path: path, state: .requested)

    case nil:
      folder = FileExplorerFolder(path: directories.home.path, state: .shown)
    }

    self.init(
      trees: [FileExplorerDescription.tree(folder: folder.path)], selected: 0, folder: folder,
      keepsMissingFolder: false, directories: directories, realPaths: realPaths)
  }

  /// A pane as its saved description held it. Its folder is checked when the pane starts.
  convenience init(
    restoring restore: FileExplorerDescription.Restore, directories: DirectoryResolver,
    realPaths: FolderRealPaths
  ) {
    self.init(
      trees: restore.trees, selected: restore.selected,
      folder: FileExplorerFolder(path: restore.folder, state: .requested),
      keepsMissingFolder: true, directories: directories, realPaths: realPaths)
  }

  private init(
    trees: [JSONValue], selected: Int, folder: FileExplorerFolder, keepsMissingFolder: Bool,
    directories: DirectoryResolver, realPaths: FolderRealPaths
  ) {
    self.trees = trees
    self.selected = selected
    self.folder = folder
    self.keepsMissingFolder = keepsMissingFolder
    self.directories = directories
    self.realPaths = realPaths

    explorer.waitingView.onStartInHome = { [weak self] in self?.goHome() }
    explorer.onTakeKeyboard = { [weak self] in self?.refreshRealPath() }
    explorer.show(folder)
  }

  public var title: String { folder.title }

  public var segments: [AppletSegment] { [] }

  public var publishedTabs: AppletTabList {
    AppletTabList(first: authority.applyingOneTabMarker(to: AppletTab(id: tabID, title: title)))
  }

  /// The folder as typed, so a link keeps its own path.
  public var currentDirectory: String? { AppletDirectory.absolute(folder.path) }

  public func start(origin: StartOrigin) {
    guard !started, !closed else { return }

    started = true

    if folder.state == .requested {
      checkFolder()
    } else {
      refreshRealPath()
    }
  }

  private func checkFolder() {
    folder.check()
    explorer.show(folder)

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
      folderDidChange(from: folder.path)
      return
    }

    show(found.path)
  }

  /// Shows the home folder in place of a folder whose check has not answered. Only the button does
  /// this.
  func goHome() {
    guard !closed, folder.state == .checking else { return }

    pendingCheck?.cancel()
    show(directories.home.path)
  }

  private func show(_ path: String) {
    let old = folder.path

    folder.show(path)
    folderDidChange(from: old)
    refreshRealPath()
  }

  private func folderDidChange(from old: String) {
    if folder.path != old {
      trees[selected] = FileExplorerDescription.tree(folder: folder.path)
      host?.appletTabsDidChange(self, change: .all)
    }

    explorer.show(folder)
    host?.appletDidChange(self)
  }

  /// Resolves the shown folder's real path again. The answer held for the same folder stays until
  /// the new one lands.
  func refreshRealPath() {
    guard started, !closed, folder.state == .shown, resolvingGeneration != folder.generation else {
      return
    }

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

    if folder.setRealPath(answer) { host?.appletDidChange(self) }
  }

  /// Waits for the check and the resolve that run now. Tests use it. The app never waits.
  func settle() async {
    await pendingCheck?.value
    await pendingRealPath?.value
  }

  public func focus() {
    explorer.takeKeyboard()
    refreshRealPath()
  }

  public func willQuit() {}

  /// A check or a resolve still waiting for a slot is withdrawn. One already in the kernel cannot
  /// be ended, and its answer is dropped.
  public func close() {
    closed = true
    pendingCheck?.cancel()
    pendingRealPath?.cancel()
    pendingCheck = nil
    pendingRealPath = nil
  }

  public func describe() -> AppletDescription {
    FileExplorerDescription.description(trees: trees, selected: selected)
  }

  public func apply(_ palette: ThemePalette) {
    explorer.apply(palette)
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    host?.appletTabsDidChange(self, change: .all)
  }
}

extension FileExplorerApplet: UserFileSourcing {
  /// The real path of the folder, or a path no scope holds while that is not known.
  public var userFileSource: String? { folder.userFileSource }
}
