import AppletKit
import DirectoryResolution

extension FileExplorerApplet: TabSelecting {
  public var tabCount: Int { tabs.count }

  public func selectTab(number: Int) {
    if let next = list.tab(number: number) { _ = selectTab(id: next.id) }
  }

  public func step(by step: Int) {
    if let next = list.tab(stepping: step) { _ = selectTab(id: next.id) }
  }
}

extension FileExplorerApplet: TabOpening, GroupMarkedTabOwning {
  public var canOpenTab: Bool { !closed }

  public var tabsStartInDirectory: Bool { true }

  /// Opens a tab after the selected one and selects it. With no directory named it starts in the
  /// selected tab's folder, which the explorer checks through its own resolver, so this answers at
  /// once. The user's own tab takes the keyboard. A program's tab takes it only when the pane held
  /// it.
  @discardableResult
  public func openTab(
    startingIn directory: ResolvedDirectory?, for caller: AppletCaller?, byGroupOwner: Bool
  ) -> AppletTabID? {
    guard canOpenTab else { return nil }

    let new = makeTab(
      folder: directory.map { FileExplorerFolder(path: $0.path, state: .shown) }
        ?? FileExplorerFolder(path: folder.path, state: .requested),
      keepsMissingFolder: false)
    new.openedByGroupOwner = byGroupOwner
    tabOwners[new.id] = caller

    insert(
      [new], at: list.selectedPosition + 1, selecting: new,
      takingKeyboard: caller == nil || hasFocus)

    return new.id
  }

  public func controlDidChange(_ control: PaneControl) {
    guard control.generation != controlGeneration else { return }

    controlGeneration = control.generation
    tabOwners.removeAll()
    ownersDidChange()
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    guard let first = tabs.first else { return }

    tabOwners[first.id] = caller
    first.openedByGroupOwner = true
    ownersDidChange()
  }

  public func markFirstTabOpenedByGroupOwner() {
    tabs.first?.openedByGroupOwner = true
  }

  public func handMarkedTabs(to caller: AppletCaller) {
    for tab in tabs where tab.openedByGroupOwner { tabOwners[tab.id] = caller }

    ownersDidChange()
  }

  public var markedTabTitles: [String] {
    tabs.filter(\.openedByGroupOwner).map(\.entry.title)
  }

  public var tabOpenCommand: String { "open-tab" }

  public func grantDidEnd(_ caller: AppletCaller) {
    tabOwners = tabOwners.filter { $0.value != caller }
    ownersDidChange()
  }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners[tab]
  }

  private func ownersDidChange() {
    retitle()

    if store.hasPendingChange { report() }
  }
}
