import AppKit
import AppletKit
import PaneModel

/// What a tab's menu item does. The item holds the pane and the tab by ID, never by index, so a
/// tab that closes while the menu is open is found gone when the item is chosen.
struct TabMenuChoice {
  enum Action: Equatable {
    case closeTab
    case closeOtherTabs
    case closeTabsToTheRight
    case marker(AppletMarkerAction, kind: AppletMarkerKind)
  }

  let pane: NodeID
  let tab: AppletTabID

  /// The tab's title as the menu was built, neutralized, for a notice after the tab is gone.
  let title: String
  let action: Action
}

// MARK: Tab menu

extension MainWindowController {
  /// The menu of one tab, built now from the published tabs and nothing that waits. It holds a
  /// section for each marker the tab carries that offers actions, headed by the marker's meaning,
  /// then Close Tab, Close Other Tabs, and Close Tabs to the Right. Nil when the tab is gone.
  func tabMenu(for pane: NodeID, tab: AppletTabID) -> NSMenu? {
    guard let applet = paneArea.applet(for: pane),
      let index = applet.publishedTabs.all.firstIndex(where: { $0.id == tab })
    else { return nil }

    let tabs = applet.publishedTabs.all
    let published = tabs[index]
    let neutral = PaletteText.neutralized(published.title)
    let title = neutral.isEmpty ? "Untitled" : neutral

    let menu = NSMenu()
    menu.autoenablesItems = false

    let actionsEnabled = paneActionsEnabled

    func add(
      _ text: String, _ action: TabMenuChoice.Action, identifier: String, enabled: Bool = true
    ) {
      let item = NSMenuItem(title: text, action: #selector(runTabMenuAction(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = enabled && actionsEnabled
      item.representedObject = TabMenuChoice(pane: pane, tab: tab, title: title, action: action)
      item.setAccessibilityIdentifier(identifier)
      item.setAccessibilityLabel(text)
      menu.addItem(item)
    }

    var sections = 0

    for marker in published.markers.ordered where !marker.actions.isEmpty {
      let header = NSMenuItem.sectionHeader(title: marker.kind.meaning)
      header.setAccessibilityIdentifier("tab-menu-heading-\(marker.kind.rawValue)")
      menu.addItem(header)

      for action in marker.actions {
        add(
          action.title, .marker(action, kind: marker.kind),
          identifier: "tab-menu-\(action.rawValue)")
      }

      sections += 1
    }

    if sections > 0 { menu.addItem(.separator()) }

    add("Close Tab", .closeTab, identifier: "tab-menu-close")
    add(
      "Close Other Tabs", .closeOtherTabs, identifier: "tab-menu-close-others",
      enabled: tabs.count > 1)
    add(
      "Close Tabs to the Right", .closeTabsToTheRight, identifier: "tab-menu-close-right",
      enabled: index < tabs.count - 1)

    return menu
  }

  @objc func runTabMenuAction(_ item: NSMenuItem) {
    guard let choice = item.representedObject as? TabMenuChoice else { return }

    perform(choice)
  }

  /// Runs a chosen item against the tab it was built for, resolved again now. A tab or pane that
  /// closed meanwhile changes nothing and posts a notice. The sets of the two bulk closes are read
  /// now too, so they name the tabs the pane has at this moment.
  func perform(_ choice: TabMenuChoice) {
    guard let applet = paneArea.applet(for: choice.pane),
      let index = applet.publishedTabs.all.firstIndex(where: { $0.id == choice.tab })
    else { return postTabGone(for: choice.title) }

    let ids = applet.publishedTabs.all.map(\.id)

    switch choice.action {
    case .closeTab:
      closeTabs([choice.tab], in: choice.pane, closesPaneWhenLast: true)

    case .closeOtherTabs:
      closeTabs(ids.filter { $0 != choice.tab }, in: choice.pane, closesPaneWhenLast: false)

    case .closeTabsToTheRight:
      closeTabs(Array(ids[(index + 1)...]), in: choice.pane, closesPaneWhenLast: false)

    case .marker(let action, let kind):
      guard applet.performMarkerAction(action, kind: kind, on: choice.tab) else {
        return statusCenter.post(
          level: .warning,
          text: "\u{201C}\(choice.title)\u{201D} cannot do \(action.title) now.")
      }
    }
  }

  /// Closes the tabs of a pane's applet by ID, through the applet's one call. The applet asks one
  /// question for the set. A close of the applet's only tab is a pane close when the caller says
  /// so, and the window asks as usual when something is running. The pane is looked up again after
  /// the applet answers, since it may have closed meanwhile.
  func closeTabs(_ ids: [AppletTabID], in pane: NodeID, closesPaneWhenLast: Bool) {
    guard paneActionsEnabled, let applet = paneArea.applet(for: pane) else { return }

    Task.immediate { @MainActor [weak self, weak applet] in
      guard let applet, await applet.closeTabs(ids: ids) == .nothingToClose, closesPaneWhenLast,
        let self, paneArea.applet(for: pane) === applet
      else { return }

      closePane(pane, appletEnded: false)
    }
  }

  // MARK: Palette commands on the selected tab

  private func selectedTab(of pane: NodeID?) -> (applet: any Applet, tab: AppletTab, index: Int)? {
    guard let pane, let applet = paneArea.applet(for: pane) else { return nil }

    let list = applet.publishedTabs

    guard let index = list.all.firstIndex(where: { $0.id == list.selected }) else { return nil }

    return (applet, list.all[index], index)
  }

  func canCloseOtherTabs(_ pane: NodeID?) -> Bool {
    (selectedTab(of: pane)?.applet.publishedTabs.all.count ?? 0) > 1
  }

  func canCloseTabsToTheRight(_ pane: NodeID?) -> Bool {
    guard let selected = selectedTab(of: pane) else { return false }

    return selected.index < selected.applet.publishedTabs.all.count - 1
  }

  func canRebuildSelectedTab(_ pane: NodeID?) -> Bool {
    selectedTab(of: pane)?.tab.markers[.runEnded]?.actions.contains(.rebuildTab) == true
  }

  func closeOtherTabs(_ pane: NodeID?) {
    chooseOnSelectedTab(pane, .closeOtherTabs)
  }

  func closeTabsToTheRight(_ pane: NodeID?) {
    chooseOnSelectedTab(pane, .closeTabsToTheRight)
  }

  func rebuildSelectedTab(_ pane: NodeID?) {
    chooseOnSelectedTab(pane, .marker(.rebuildTab, kind: .runEnded))
  }

  private func chooseOnSelectedTab(_ pane: NodeID?, _ action: TabMenuChoice.Action) {
    guard let pane, let selected = selectedTab(of: pane) else { return }

    let neutral = PaletteText.neutralized(selected.tab.title)

    perform(
      TabMenuChoice(
        pane: pane, tab: selected.tab.id, title: neutral.isEmpty ? "Untitled" : neutral,
        action: action))
  }
}
