import AppKit
import AppletKit
import DirectoryResolution
import Foundation
import GeoData
import PlaceSearch
import SourceAccess
import StatusKit

extension MapViewerApplet {
  // MARK: Adding

  /// Brings a tab under the pane: its pane, the pane's hooks, and its theme. It is not in the list
  /// yet.
  func adopt(_ tab: MapTab) {
    tab.pane = self
    tab.writeFile = writeFile
    tab.readOnDisk = readOnDisk
    tab.readLayer = readLayer
    tab.readDocument = readDocument
    tab.limits = limits
    tab.apply(palette)
  }

  /// Adds an empty tab, selects it, and returns it. A pane that holds no file shows one placeholder
  /// tab, and the first file takes its place with a new ID, so the opener owns the new tab and never
  /// inherits the placeholder's owner. The new tab keeps the style and the region the placeholder
  /// showed, which the user chose. A tab beside others inherits nothing from the tab before it.
  @discardableResult
  func insertEmptyTab(startDirectory: String?, for caller: AppletCaller?, selecting: Bool = true)
    -> MapTab
  {
    let held = placeholder

    let tab = MapTab(
      startDirectory: startDirectory, region: held?.record.region,
      style: held?.record.style ?? .standard, places: services)

    adopt(tab)

    guard !closed else {
      tab.shutDown()
      return tab
    }

    let hadFocus = hasFocus
    let leaving = selected

    let replaced = selecting || !hadFocus ? held : nil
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

  /// The pane's only tab when it holds no file and no edit, which a first open replaces.
  private var placeholder: MapTab? {
    guard tabs.count == 1, tabs[0].holdsNothing else { return nil }

    return tabs[0]
  }

  /// A drop adds one tab for each file, in order, and the last one's tab ends up selected. A drop
  /// that holds no file is refused with a warning.
  func handleDrop(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty else {
      deliver(.warning, "Drop a GeoJSON file from Finder.")
      return false
    }

    _ = addTabs(dropped: urls)

    return true
  }

  // MARK: The tab list

  /// Changes the tab list, then brings what follows the list up to date: the owners and the
  /// saved-state revision. `removing` is ascending, and `at` counts from the tabs that stay.
  func splice(
    removing indexes: [Int] = [], inserting new: [MapTab] = [], at position: Int = 0,
    selecting next: MapTab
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

    tab.content.setPinList(visible: pinListWanted)
    container.show(tab.content)

    if started { startLoad(of: tab) }

    tab.refresh()
  }

  /// Shows or hides the pin list of the tab on screen. The choice belongs to the pane, so a tab the
  /// user selects or adds shows the list as the last tab did.
  func togglePinList() {
    pinListWanted = !selected.content.showsPinList
    selected.content.setPinList(visible: pinListWanted)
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

  func select(_ tab: MapTab, byUser: Bool = false) {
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

  /// Closes the tabs with these IDs. A tab with unsaved pins is asked about first, and the question
  /// lists every such tab in tab order. Save writes each of them, Don't Save closes them and keeps
  /// their pins for Reopen, and Cancel closes none. Closing every tab is a pane close, which the host
  /// owns.
  public func closeTabs(ids: [AppletTabID]) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    let live = Set(ids.filter { tabByID[$0] != nil })

    guard !closed, !live.isEmpty else { return .declined }

    guard live.count < tabs.count else { return .nothingToClose }

    if closeQuestion != nil {
      deliver(.info, AppletTabClosing.questionPendingNotice)
      return .questionPending
    }

    let holds = tabs.contains { live.contains($0.id) && ($0.hasUnsavedWork || $0.isSaving) }

    if holds {
      guard await settleUnsaved(of: live) else { return .declined }
    }

    // The question and the saves took turns of the main actor, and a tab may have closed meanwhile.
    let remaining = Set(live.filter { tabByID[$0] != nil })

    guard !closed, !remaining.isEmpty else { return .declined }

    guard remaining.count < tabs.count else { return .nothingToClose }

    let indexes = tabs.indices.filter { remaining.contains(tabs[$0].id) }

    for index in indexes.reversed() { recordClosed(tabs[index], at: index) }

    removeTabs(at: indexes)

    return .closed
  }

  /// Waits for the saves of the closing tabs, then asks about their unsaved pins, and saves them
  /// when the user says so. False when the close should not go on. A tab that gained edits while
  /// the user was asked is asked about again, so a close never drops pins the question did not
  /// name. The saves of the pane's other tabs go on.
  private func settleUnsaved(of closing: Set<AppletTabID>) async -> Bool {
    guard let host else { return false }

    let lifetime = LinkLifetime()

    closeQuestion = lifetime

    defer {
      if closeQuestion === lifetime { closeQuestion = nil }
    }

    let acted = { [self] in tabs.filter { closing.contains($0.id) } }

    let party = UnsavedParty(
      id: ObjectIdentifier(self), unsaved: { acted().compactMap(\.unsavedWork) },
      saving: { acted().compactMap(\.saveUnderWay) },
      untilSavesEnd: { for tab in acted() { await tab.untilSaveEnds() } },
      stopSaves: { ids in for tab in acted() where ids.contains(tab.id) { tab.stopSaves() } },
      save: { [self] in await saveUnsavedWork($0) },
      settling: { settling in for tab in acted() { tab.setSettling(settling) } })

    let settlement = UnsavedSettlement(
      parties: { [party] },
      waitDetail: {
        "Close and Stop Saving stops each write before it replaces its file. The edits then stay "
          + "only for Reopen, until uniterm quits."
      },
      stopTitle: "Close and Stop Saving", lifetime: lifetime,
      awaitSaves: { [self] wait, lifetime in
        await host.applet(self, awaitSaves: wait, lifetime: lifetime)
      },
      ask: { [self] listed, _ in
        let question = AppletUnsavedQuestion(
          title: listed.count == 1
            ? "Do you want to save the changes to \u{201C}\(listed[0].label)\u{201D}?"
            : "Do you want to save the changes to \(listed.count) maps?",
          detail: "Your changes will be lost if you do not save them.",
          labels: listed.map(\.label))

        return await host.applet(self, askUnsaved: question, lifetime: lifetime)
      })

    return await settlement.run() && !closed
  }

  /// Keeps a closed tab for reopening. The stamp is taken now, so it orders the close against every
  /// other close in the window. The record holds the pins the tab had that no file does, so Reopen
  /// brings the edits back even after Don't Save.
  private func recordClosed(_ tab: MapTab, at index: Int) {
    guard let host else { return }

    closedTabs.record(
      MapViewerPane.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: tab.title, record: tab.closedRecord))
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
  /// The file is read again, so the tab shows the pins as the file holds them now, with the unsaved
  /// pins it was closed with applied over them. It reads at once when selected, and at its first
  /// selection otherwise. Until then it counts as unsaved work.
  public func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.entry(stamp: stamp) else { return .missing }

    closedTabs.remove(stamp: stamp)

    let kept = entry.record
    let value = MapRestoreValue(
      record: kept.record, tree: KeptRecord.encode(kept.record), unsaved: kept.unsaved)
    let tab = MapTab(restored: value, places: services)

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

    return [Self.inspectionSection(of: tab)]
  }

  /// The file and the region the selected tab shows, as the tab stores them. Each tab's own section
  /// comes through `inspectionSections(of:)`.
  public func inspectionSections() -> [AppletInspectionSection] {
    [Self.inspectionSection(of: selected)]
  }

  private static func inspectionSection(of tab: MapTab) -> AppletInspectionSection {
    AppletInspectionSection(id: "map-viewer", heading: "Map viewer", fields: tab.inspectionFields)
  }
}
