import AppKit
import AppletKit
import DirectoryResolution
import Foundation
import TableData

extension DataViewerApplet {
  // MARK: Adding

  /// Adds a tab for `file`, selects it, and starts its load. The tab is in the list when this
  /// returns. A pane that holds no file shows one placeholder tab, and the first file takes its
  /// place with a new ID, so the opener owns the new tab and never inherits the placeholder's
  /// owner.
  @discardableResult
  public func addTab(opening file: URL, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    let tab = DataTab(
      record: DataViewerDescription(startDirectory: startDirectory, path: file.path),
      session: TableSession(budget: budget, pageTarget: pageTarget))

    tab.primary.loader = sessionLoader
    wire(tab)

    guard !closed else {
      shutDown(tab)
      return tab.id
    }

    let hadFocus = hasFocus
    let leaving = selected

    if let placeholder = placeholder {
      splice(removing: [placeholder.entry.position], inserting: [tab], at: 0, selecting: tab)
      shutDown(placeholder)
    } else {
      splice(inserting: [tab], at: tabs.count, selecting: tab)
      leaving.closePopovers()
    }

    tabOwners.set(caller, for: tab.id)
    publish(tab)

    showSelected()
    open(tab, path: file.path, bookmark: nil, restoring: nil, sheet: nil, origin: .user)

    if hadFocus { focus() }

    return tab.id
  }

  /// The pane's only tab when it holds no file, which a first open replaces.
  private var placeholder: DataTab? {
    guard tabs.count == 1, tabs[0].displayed.path == nil, tabs[0].aside == nil else { return nil }

    return tabs[0]
  }

  /// A drop adds one tab for each file, in order, and the last file's tab ends up selected. A
  /// drop that holds no file is refused.
  func handleDrop(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty else { return false }

    addTabs(dropped: urls)

    return true
  }

  // MARK: The tab list

  /// The one writer of the tab storage, the store, the ID map, and the selection. Nothing calls out
  /// between the first write and the last, so no reader sees the storage and the store disagree.
  /// `removing` is ascending, and `at` counts from the tabs that stay.
  func splice(
    removing indexes: [Int] = [], inserting new: [DataTab] = [], at position: Int = 0,
    selecting next: DataTab
  ) {
    var removed: [DataTab] = []

    for index in indexes.reversed() { removed.append(tabs.remove(at: index)) }

    tabs.insert(contentsOf: new, at: position)

    store.remove(at: indexes)
    store.insert(new.map(\.entry), at: position)

    for tab in removed { tabByID[tab.id] = nil }

    for tab in new { tabByID[tab.id] = tab }

    store.selected = next.id
    syncSelection()
    tabOwners.prune(keeping: publishedTabs)
    savedStateChanged()
  }

  /// Tells every session whether its tab is the selected one. The load gate starts the selected
  /// tab's load first. A session starts unselected, so a tab made while another is selected never
  /// competes as selected.
  func syncSelection() {
    for tab in tabs {
      let isSelected = tab.id == store.selected

      tab.primary.isSelected = isSelected
      tab.aside?.session?.isSelected = isSelected
    }
  }

  /// Puts the selected tab's view in the pane and brings it up to date.
  func showSelected() {
    let tab = selected

    syncSelection()

    container.show(ensureView(tab))

    if started { startLoad(of: tab, origin: startedOrigin) }

    refresh(tab)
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

  func select(_ tab: DataTab) {
    guard !closed else { return }

    guard tab.id != store.selected else {
      container.tabBar.revealSelected()
      return
    }

    let hadFocus = hasFocus

    selected.closePopovers()
    store.selected = tab.id
    savedStateChanged()

    showSelected()

    if hadFocus { focus() }
  }

  /// Selects the tab numbered `number`, counting from 1. Number 9 selects the last tab, as the
  /// terminal's tabs do.
  func selectTab(number: Int) {
    let index = number == 9 ? tabs.count - 1 : number - 1

    guard tabs.indices.contains(index) else { return }

    select(tabs[index])
  }

  func step(by step: Int) {
    guard tabs.count > 1 else { return }

    select(tabs[(selectedPosition + step + tabs.count) % tabs.count])
  }

  var tabCount: Int { tabs.count }

  // MARK: Closing

  public func closeCurrentTab() async -> TabCloseResult {
    await closeTabs(ids: [store.selected])
  }

  /// Closes the tabs with these IDs. Nothing is asked, since a viewer holds no edits and Reopen
  /// brings a tab back with its sort and filter. Closing every tab is a pane close, which the host
  /// owns.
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
  /// other close in the window. Only inert data stays: the record, with its sort, filter, and
  /// sheet. The rows go with the tab.
  private func recordClosed(_ tab: DataTab, at index: Int) {
    guard let host else { return }

    closedTabs.insert(
      DataViewerPane.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: tab.fileName ?? Self.untitled,
        record: tab.savedRecord),
      at: 0)

    if closedTabs.count > DataViewerDescription.closedTabDepth {
      closedTabs.removeLast(closedTabs.count - DataViewerDescription.closedTabDepth)
    }
  }

  /// Removes the tabs at `indexes`, ascending. A selected tab that closes hands the selection to
  /// the next tab that stays, or the nearest one before it. The tabs leave in one splice, so a
  /// close of many costs one pass.
  private func removeTabs(at indexes: [Int]) {
    let hadFocus = hasFocus
    let leaving = indexes.map { tabs[$0] }
    let leavingIDs = Set(leaving.map(\.id))
    let wasSelected = leavingIDs.contains(store.selected)

    var next = selected

    if wasSelected {
      var candidate = selectedPosition + 1

      while candidate < tabs.count, leavingIDs.contains(tabs[candidate].id) { candidate += 1 }

      if candidate >= tabs.count {
        candidate = selectedPosition - 1

        while candidate >= 0, leavingIDs.contains(tabs[candidate].id) { candidate -= 1 }
      }

      next = tabs[candidate]
    }

    splice(removing: indexes, selecting: next)

    for tab in leaving { shutDown(tab) }

    if wasSelected { showSelected() } else { finishReport(of: next) }

    if hadFocus { focus() }
  }

  // MARK: Reopening

  public var closedTabStamps: [UInt64] {
    closedTabs.map(\.stamp)
  }

  public func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard !closed, let entry = closedTabs.first(where: { $0.stamp == stamp }) else {
      return .missing
    }

    return .noDirectory(title: entry.title)
  }

  /// Brings the tab back at its former place, clamped to the tab count, with a new ID and no owner.
  /// The file is read again, so the tab shows the file as it is now. It reads at once when
  /// selected, and at its first selection otherwise.
  public func reopenTab(stamp: UInt64, startingIn directory: ResolvedDirectory?, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.first(where: { $0.stamp == stamp }) else {
      return .missing
    }

    closedTabs.removeAll { $0.stamp == stamp }

    let tab = DataTab(
      restoring: DataViewerPane.Entry(
        record: entry.record, tree: (try? JSONValue(encoding: entry.record)) ?? .object([:])),
      session: TableSession(budget: budget, pageTarget: pageTarget))

    tab.primary.loader = sessionLoader
    tab.userStartOrigin = .user
    wire(tab)

    let position = min(max(entry.index, 0), tabs.count)
    let hadFocus = hasFocus

    guard select else {
      splice(inserting: [tab], at: position, selecting: selected)
      publish(tab)
      finishReport(of: tab)

      return .reopened(title: entry.title)
    }

    selected.closePopovers()
    splice(inserting: [tab], at: position, selecting: tab)
    publish(tab)
    showSelected()

    if hadFocus { focus() }

    return .reopened(title: entry.title)
  }

  // MARK: Per-tab reads

  public func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    guard let tab = tabByID[tab] else { return [] }

    return [Self.inspectionSection(of: tab)]
  }

  // MARK: Send

  /// Fills the tab the program named with a file it sent, and leaves every other tab as it was.
  /// The load runs aside in that tab, so a file that fails keeps the tab's table. A send never
  /// selects the tab it fills.
  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String, intoTab id: AppletTabID)
    throws -> AsideLoad
  {
    guard let tab = tabByID[id] else { throw UnknownTabError() }

    // The host passes the selected tab's directory. The named tab starts in its own.
    let own = Self.directory(of: tab) ?? startDirectory

    return warningOnFailure(
      of: beginAsideLoad(in: tab, of: file, startDirectory: own), for: file)
  }
}
