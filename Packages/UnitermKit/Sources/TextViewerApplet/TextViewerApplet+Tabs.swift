import AppKit
import AppletKit
import DirectoryResolution
import Foundation
import SourceAccess

extension TextViewerApplet {
  // MARK: Adding

  /// Makes a tab that belongs to this pane, with the pane's settings and theme. It is not in the
  /// list yet.
  private func makeTab(startDirectory: String?) -> TextTab {
    let tab = TextTab(
      startDirectory: startDirectory, settings: settings, pageDrawer: pageDrawer, remote: remote)

    adopt(tab)

    return tab
  }

  private func adopt(_ tab: TextTab) {
    tab.pane = self
    tab.watchPolicy = watchPolicy
    tab.asideRenderBound = asideRenderBound
    tab.apply(palette)
  }

  /// Adds a tab for the file of `source`, selects it, and starts its load. The tab is in the list when this
  /// returns. A pane that holds no file shows one placeholder tab, and the first file takes its
  /// place with a new ID, so the opener owns the new tab and never inherits the placeholder's
  /// owner. A new tab starts with the sidebar hidden and inherits nothing from the tab before it.
  @discardableResult
  public func addTab(opening source: SourceFile, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    insertTab(source, startDirectory: startDirectory, for: caller, selecting: true)
  }

  @discardableResult
  public func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID {
    insertTab(source, startDirectory: startDirectory, for: nil, selecting: false)
  }

  private func insertTab(
    _ source: SourceFile, startDirectory: String, for caller: AppletCaller?, selecting: Bool
  ) -> AppletTabID {
    let tab = makeTab(startDirectory: startDirectory)

    guard !closed else {
      tab.shutDown()
      return tab.id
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

    tab.replace(with: source, startDirectory: startDirectory)

    if hadFocus, shows { focus() }

    return tab.id
  }

  /// The pane's only tab when it holds no file, which a first open replaces.
  private var placeholder: TextTab? {
    guard tabs.count == 1, tabs[0].holdsNothing else { return nil }

    return tabs[0]
  }

  /// A drop adds one tab for each file, in order, and the last file's tab ends up selected. A
  /// drop that holds no file is refused.
  func handleDrop(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty else { return false }

    _ = addTabs(dropped: urls)

    return true
  }

  // MARK: The tab list

  /// Changes the tab list, then brings what follows the list up to date: the owners and the
  /// saved-state revision. `removing` is ascending, and `at` counts from the tabs that stay.
  func splice(
    removing indexes: [Int] = [], inserting new: [TextTab] = [], at position: Int = 0,
    selecting next: TextTab
  ) {
    list.splice(removing: indexes, inserting: new, at: position, selecting: next)
    tabOwners.prune(keeping: publishedTabs)
    savedStateChanged()
  }

  /// Puts the selected tab's view in the pane, brings the tab back on screen, and starts a
  /// restored tab's read. `byUser` says that the user chose the tab, as against a close or an open
  /// that put it there.
  func showSelected(byUser: Bool = false) {
    let tab = selected

    tab.returnToScreen()

    if byUser { tab.keyboardArrived() } else { tab.shownWithoutTheUser() }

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

    select(tab, byUser: true)

    return true
  }

  func select(_ tab: TextTab, byUser: Bool = false) {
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
    savedStateChanged()

    showSelected(byUser: byUser)

    if hadFocus { focus() }
  }

  public func selectTab(number: Int) {
    guard let tab = list.tab(number: number) else { return }

    select(tab, byUser: true)
  }

  public func step(by step: Int) {
    guard let tab = list.tab(stepping: step) else { return }

    select(tab, byUser: true)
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
  /// other close in the window. Only inert data stays: the record with its place, and the inline
  /// Markdown the tab showed. A file's content goes with the tab.
  private func recordClosed(_ tab: TextTab, at index: Int) {
    guard let host else { return }

    closedTabs.record(
      TextViewerPane.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: tab.title,
        record: ClosedText(record: tab.savedRecord, inline: tab.inlineUndo)))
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
  /// The file is read again, so the tab shows the file as it is now. It reads at once when selected,
  /// and at its first selection otherwise.
  public func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.entry(stamp: stamp) else { return .missing }

    closedTabs.remove(stamp: stamp)

    let kept = entry.record
    let value = TextRestoreValue(
      record: kept.record, tree: KeptRecord.encode(kept.record),
      inline: kept.record.path == nil && kept.record.inlineContent
        ? kept.inline.flatMap { TextTab.keptInline(in: $0) } : nil)
    let tab = TextTab(restored: value, settings: settings, pageDrawer: pageDrawer, remote: remote)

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

  /// The file and the position the selected tab shows, as the tab stores them. Each tab's own
  /// section comes through `inspectionSections(of:)`.
  public func inspectionSections() -> [AppletInspectionSection] {
    [selected.inspectionSection()]
  }
}

extension TextViewerApplet: FirstFileAsking {
  public var awaitsFirstFile: Bool { placeholder != nil }
}
