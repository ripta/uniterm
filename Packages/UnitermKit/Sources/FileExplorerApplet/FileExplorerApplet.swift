import AppKit
import AppletKit
import DirectoryResolution
import Theme

/// A pane that lists a folder.
///
/// A saved description may hold several tabs. The pane publishes the selected one only, keeps the
/// others as the trees it was given, and writes them all back.
///
/// Nothing is read from disk on the main thread. A new pane whose folder is gone starts in the home
/// folder, as a terminal does. A restored pane keeps the folder and says it cannot be found.
@MainActor
public final class FileExplorerApplet: Applet {
  public let typeID = FileExplorerDescription.typeID
  public let isRunningSomething = false
  public weak var host: (any AppletHost)?

  let explorer: FileExplorerView

  public var view: NSView { explorer }

  private var authority = PaneAuthority.none

  /// Every saved tab, in order. Only the selected one's entry is ever written.
  private var trees: [JSONValue]
  private let selected: Int

  /// The selected tab.
  let tab: ExplorerTab

  private var started = false

  /// The selected tab's folder.
  var folder: FileExplorerFolder { tab.folder }

  /// A pane in `start`. A resolved directory shows at once, a held one is checked when the pane
  /// starts, and none shows the home folder.
  public convenience init(
    start: StartDirectory? = nil, directories: DirectoryResolver, realPaths: FolderRealPaths,
    lister: FolderLister
  ) {
    self.init(
      start: start, directories: directories, realPaths: realPaths, lister: lister,
      times: .system, subscribe: TimeChangeObserver.system)
  }

  convenience init(
    start: StartDirectory?, directories: DirectoryResolver, realPaths: FolderRealPaths,
    lister: FolderLister, times: ExplorerTimes, subscribe: TimeChangeObserver.Subscribe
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
      trees: [FileExplorerDescription.tree(folder: folder.path)], selected: 0,
      tab: ExplorerTab(
        folder: folder, keepsMissingFolder: false, directories: directories, realPaths: realPaths,
        lister: lister),
      view: FileExplorerView(times: times, subscribe: subscribe))
  }

  /// A pane as its saved description held it. Its folder is checked when the pane starts.
  convenience init(
    restoring restore: FileExplorerDescription.Restore, directories: DirectoryResolver,
    realPaths: FolderRealPaths, lister: FolderLister
  ) {
    self.init(
      trees: restore.trees, selected: restore.selected,
      tab: ExplorerTab(
        folder: FileExplorerFolder(path: restore.folder, state: .requested),
        keepsMissingFolder: true, directories: directories, realPaths: realPaths, lister: lister),
      view: FileExplorerView(times: .system, subscribe: TimeChangeObserver.system))
  }

  private init(trees: [JSONValue], selected: Int, tab: ExplorerTab, view: FileExplorerView) {
    self.trees = trees
    self.selected = selected
    self.tab = tab
    explorer = view

    tab.onChange = { [weak self] old in self?.tabDidChange(from: old) }
    tab.onSourceChange = { [weak self] in self?.sourceDidChange() }
    explorer.waitingView.onStartInHome = { [weak self] in self?.tab.goHome() }
    explorer.onBack = { [weak self] in self?.tab.goBack() }
    explorer.onEnclosing = { [weak self] in self?.tab.goToEnclosing() }
    explorer.onHome = { [weak self] in self?.tab.goHome() }
    explorer.pathBar.onGo = { [weak self] path in self?.tab.go(to: path) }
    explorer.listing.onPick = { [weak self] names in self?.tab.pick(names) }
    explorer.listing.onOpen = { [weak self] in self?.openPicked() }
    explorer.onTakeKeyboard = { [weak self] in self?.tab.refreshRealPath() }
    explorer.show(tab)
  }

  public var title: String { folder.title }

  public var segments: [AppletSegment] { [] }

  public var publishedTabs: AppletTabList {
    AppletTabList(first: authority.applyingOneTabMarker(to: AppletTab(id: tab.id, title: title)))
  }

  /// The folder as typed, so a link keeps its own path.
  public var currentDirectory: String? { AppletDirectory.absolute(folder.path) }

  public func start(origin: StartOrigin) {
    guard !started else { return }

    started = true
    tab.start()
  }

  /// Opens what is picked. One folder is entered here, since a routed folder would open a terminal.
  /// Files go to the host, which finds the pane for each and asks before a large batch. Folders
  /// picked with anything else are not entered, since a pane shows one folder.
  func openPicked() {
    let picked = tab.pickedEntries

    if picked.count == 1, let only = picked.first, only.isFolder {
      tab.enter(only)
      return
    }

    let files = picked.filter { !$0.isFolder }.map {
      // Told that it is no directory, the URL reads nothing from disk as it is made.
      URL(
        fileURLWithPath: FolderPath.appending($0.name, to: folder.path), isDirectory: false)
    }

    if files.count < picked.count {
      host?.applet(self, post: .info, text: "Open one folder at a time.")
    }

    if files.count == 1 {
      host?.applet(self, open: files[0])
    } else if !files.isEmpty {
      host?.applet(self, openFiles: files)
    }
  }

  private func tabDidChange(from old: String) {
    let moved = folder.path != old

    if moved {
      trees[selected] = FileExplorerDescription.tree(folder: folder.path)
      host?.appletTabsDidChange(self, change: .all)
    }

    explorer.show(tab)
    host?.appletDidChange(self)
  }

  private func sourceDidChange() {
    host?.appletDidChange(self)
  }

  /// Waits for what the selected tab reads now. Tests use it. The app never waits.
  func settle() async {
    await tab.settle()
  }

  public func focus() {
    explorer.takeKeyboard()
    tab.refreshRealPath()
  }

  public func willQuit() {}

  public func close() {
    started = true
    tab.close()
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
  /// The real path of the folder that was listed, or a path no scope holds while that is not known.
  public var userFileSource: String? { folder.userFileSource }
}
