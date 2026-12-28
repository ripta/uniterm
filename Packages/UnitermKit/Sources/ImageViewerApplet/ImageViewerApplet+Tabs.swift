import AppKit
import AppletKit
import DirectoryResolution
import Foundation
import SourceAccess
import StatusKit

extension ImageViewerApplet {
  // MARK: Adding

  /// Makes a tab that belongs to this pane, with the pane's theme. It is not in the list yet.
  private func makeTab(startDirectory: String?) -> ImageTab {
    let tab = ImageTab(
      startDirectory: startDirectory, connection: connection, bitmapBudget: bitmapBudget,
      lease: lease, numbers: numbers, scanPace: scanPace, slideshowSleep: slideshowSleep)

    adopt(tab)

    return tab
  }

  func adopt(_ tab: ImageTab) {
    tab.pane = self
    tab.remote.scheduler = waitScheduler
    tab.content.backingScaleSource = { [weak self] in
      self?.container.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }
    tab.content.frame = CGRect(origin: .zero, size: container.bodySize)
    tab.apply(palette)
  }

  /// Gives every tab that is not shown the size of the pane's body. A hidden tab's view is out of
  /// the hierarchy and never lays out, yet it fits and decodes for the size it will have.
  func sizeHiddenTabs() {
    let size = container.bodySize

    for tab in tabs where tab.isOffScreen && tab.content.frame.size != size {
      tab.content.frame = CGRect(origin: .zero, size: size)
    }
  }

  /// Adds an empty tab, selects it, and returns it. A pane that holds no source shows one placeholder
  /// tab, and the first source takes its place with a new ID, so the opener owns the new tab and
  /// never inherits the placeholder's owner. A new tab inherits nothing from the tab before it.
  @discardableResult
  func insertEmptyTab(startDirectory: String?, for caller: AppletCaller?, selecting: Bool = true)
    -> ImageTab
  {
    let tab = makeTab(startDirectory: startDirectory)

    guard !closed else {
      tab.shutDown()
      return tab
    }

    let hadFocus = hasFocus
    let leaving = selected

    let replaced = selecting || !hadFocus ? placeholder : nil
    let shows = selecting || replaced != nil

    if let replaced {
      splice(removing: [replaced.entry.position], inserting: [tab], at: 0, selecting: tab)
      replaced.shutDown()
    } else if selecting {
      _ = leaving.syncSaved()
      leaving.leaveScreen()
      splice(inserting: [tab], at: tabs.count, selecting: tab)
    } else {
      splice(inserting: [tab], at: tabs.count, selecting: leaving)
      tab.leaveScreen()
    }

    tabOwners.set(caller, for: tab.id)
    publish(tab)

    if shows { showSelected() }

    if hadFocus, shows { focus() }

    return tab
  }

  /// Adds a tab for the file of `source`, selects it, and starts its load. The tab is in the list when this
  /// returns.
  @discardableResult
  public func addTab(opening source: SourceFile, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    let tab = insertEmptyTab(startDirectory: startDirectory, for: caller)

    if !tab.closed { tab.replace(with: source, startDirectory: startDirectory) }

    return tab.id
  }

  @discardableResult
  public func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID {
    let tab = insertEmptyTab(startDirectory: startDirectory, for: nil, selecting: false)

    if !tab.closed { tab.replace(with: source, startDirectory: startDirectory) }

    return tab.id
  }

  /// The pane's only tab when it holds no source, which a first open replaces.
  private var placeholder: ImageTab? {
    guard tabs.count == 1, tabs[0].holdsNothing else { return nil }

    return tabs[0]
  }

  /// A drop adds one tab for each file or folder, in order, and the last one's tab ends up
  /// selected. A drop that holds no file is refused with a warning.
  func handleDrop(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty else {
      deliver(
        .warning,
        "Drop a file or a folder from Finder. Images dragged from other apps are not supported.")
      return false
    }

    _ = addTabs(dropped: urls)

    return true
  }

  /// Posts an alert that has no load behind it.
  func deliver(_ level: StatusLevel, _ text: String) {
    alerts.deliver(level, text, from: self, to: host)
  }

  // MARK: The tab list

  /// Changes the tab list, then brings what follows the list up to date: the owners, the helper's
  /// choice of tab, and the saved-state revision. `removing` is ascending, and `at` counts from the
  /// tabs that stay.
  func splice(
    removing indexes: [Int] = [], inserting new: [ImageTab] = [], at position: Int = 0,
    selecting next: ImageTab
  ) {
    list.splice(removing: indexes, inserting: new, at: position, selecting: next)
    tabOwners.prune(keeping: publishedTabs)
    next.client.select()
    savedStateChanged()
  }

  /// Puts the selected tab's view in the pane, brings the tab back on screen, and starts a
  /// restored tab's read.
  func showSelected() {
    let tab = selected

    tab.returnToScreen()
    container.show(tab.content)

    if started { startLoad(of: tab) }

    tab.refresh()
  }

  /// True while the pane's view holds the window's first responder, whether or not the window is
  /// key.
  var hasFocus: Bool {
    guard let responder = container.window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: container)
  }

  // MARK: Selecting

  public func selectTab(id: AppletTabID) -> Bool {
    guard let tab = tabByID[id] else { return false }

    select(tab)

    return true
  }

  func select(_ tab: ImageTab) {
    guard !closed else { return }

    guard tab.id != store.selected else {
      container.tabBar.revealSelected()
      return
    }

    let hadFocus = hasFocus
    let leaving = selected

    _ = leaving.syncSaved()
    leaving.leaveScreen()
    store.selected = tab.id
    tab.client.select()
    savedStateChanged()

    showSelected()

    if hadFocus { focus() }
  }

  public func selectTab(number: Int) {
    guard let tab = list.tab(number: number) else { return }

    select(tab)
  }

  public func step(by step: Int) {
    guard let tab = list.tab(stepping: step) else { return }

    select(tab)
  }

  public var tabCount: Int { tabs.count }

  // MARK: Closing

  public func closeCurrentTab() async -> TabCloseResult {
    await closeTabs(ids: [store.selected])
  }

  /// Closes the tabs with these IDs. Nothing is asked, since a viewer holds no edits and Reopen
  /// brings a tab back with its place. Closing every tab is a pane close, which the host owns.
  public func closeTabs(ids: [AppletTabID]) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    let live = Set(ids.filter { tabByID[$0] != nil })

    guard !closed, !live.isEmpty else { return .declined }

    guard live.count < tabs.count else { return .nothingToClose }

    let indexes = tabs.indices.filter { live.contains(tabs[$0].id) }

    for index in indexes.reversed() { recordClosed(tabs[index], at: index) }

    removeTabs(at: indexes)

    return .closed
  }

  /// Keeps a closed tab for reopening. The stamp is taken now, so it orders the close against every
  /// other close in the window. Only inert data stays: the record with its place. An image goes
  /// with the tab.
  private func recordClosed(_ tab: ImageTab, at index: Int) {
    guard let host else { return }

    closedTabs.record(
      ImageViewerPane.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: tab.title, record: tab.savedRecord))
  }

  /// Removes the tabs at `indexes`, ascending. A selected tab that closes hands the selection to
  /// the next tab that stays, or the nearest one before it. The tabs leave in one splice, so a
  /// close of many costs one pass.
  private func removeTabs(at indexes: [Int]) {
    let hadFocus = hasFocus
    let leaving = indexes.map { tabs[$0] }
    let leavingIDs = Set(leaving.map(\.id))
    let wasSelected = leavingIDs.contains(store.selected)
    let next = list.successor(leaving: leavingIDs)

    splice(removing: indexes, selecting: next)

    for tab in leaving { tab.shutDown() }

    if wasSelected { showSelected() } else { finishReport(of: next) }

    if hadFocus { focus() }
  }

  // MARK: Reopening

  public var closedTabStamps: [UInt64] {
    closedTabs.stamps
  }

  public func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard !closed else { return .missing }

    return closedTabs.beginReopen(stamp: stamp)
  }

  /// Brings the tab back at its former place, clamped to the tab count, with a new ID and no owner.
  /// The source is read again, so the tab shows the image as it is now. It reads at once when
  /// selected, and at its first selection otherwise.
  public func reopenTab(stamp: UInt64, startingIn directory: ResolvedDirectory?, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.entry(stamp: stamp) else { return .missing }

    closedTabs.remove(stamp: stamp)

    let kept = entry.record
    let value = ImageRestoreValue(record: kept, tree: KeptRecord.encode(kept))
    let tab = ImageTab(
      restored: value, connection: connection, bitmapBudget: bitmapBudget, lease: lease,
      numbers: numbers, scanPace: scanPace, slideshowSleep: slideshowSleep)

    adopt(tab)
    tab.userStartOrigin = .user

    let position = min(max(entry.index, 0), tabs.count)
    let hadFocus = hasFocus

    guard select else {
      splice(inserting: [tab], at: position, selecting: selected)
      publish(tab)
      finishReport(of: tab)

      return .reopened(title: entry.title)
    }

    let leaving = selected

    _ = leaving.syncSaved()
    leaving.leaveScreen()
    splice(inserting: [tab], at: position, selecting: tab)
    publish(tab)
    showSelected()

    if hadFocus { focus() }

    return .reopened(title: entry.title)
  }

  // MARK: Per-tab reads

  public func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    guard let tab = tabByID[tab] else { return [] }

    return [tab.inspectionSection()]
  }

  /// The source and the position the selected tab shows, as the tab stores them. Each tab's own
  /// section comes through `inspectionSections(of:)`.
  public func inspectionSections() -> [AppletInspectionSection] {
    [selected.inspectionSection()]
  }
}

extension ImageViewerApplet: FirstFileAsking {
  public var awaitsFirstFile: Bool { placeholder != nil }
}
