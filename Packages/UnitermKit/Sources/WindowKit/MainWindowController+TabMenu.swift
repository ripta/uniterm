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

    /// Ends one controller's authority, by owner. A controller that ended since the menu was built
    /// is found gone when the item is chosen.
    case revoke(GroupOwner)

    /// Stops or continues one controller uniterm started, by its target. A controller that changed
    /// state since the menu was built is found out when the item is chosen.
    case suspension(SuspendTarget, resuming: Bool)

    case goTo(GoToLink)
  }

  let pane: NodeID
  let tab: AppletTabID

  /// The tab's title as the menu was built, neutralized, for a notice after the tab is gone.
  let title: String
  let action: Action
}

// MARK: Tab menu

extension MainWindowController {
  /// The menu of one tab, built now from the published tabs and host state, and nothing that waits.
  ///
  /// A section for the controllers behind the tab's authority marker comes first. It comes from the
  /// published marker's owners that the window still grants. A section for the controllers behind
  /// its chip follows, built from host state. Each is headed by its marker's meaning.
  ///
  /// A section for each marker that offers actions comes next. Close Tab, Close Other Tabs, and
  /// Close Tabs to the Right come last. Nil when the tab is gone.
  func tabMenu(for pane: NodeID, tab: AppletTabID) -> NSMenu? {
    guard let applet = paneArea.applet(for: pane),
      let index = applet.publishedTabs.all.firstIndex(where: { $0.id == tab })
    else { return nil }

    let tabs = applet.publishedTabs.all
    let published = tabs[index]
    let title = PaletteText.tabTitle(published.title)

    let menu = NSMenu()
    menu.autoenablesItems = false

    let actionsEnabled = paneActionsEnabled

    @discardableResult
    func add(
      _ text: String, _ action: TabMenuChoice.Action, identifier: String, enabled: Bool = true
    ) -> NSMenuItem {
      let item = NSMenuItem(title: text, action: #selector(runTabMenuAction(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = enabled && actionsEnabled
      item.representedObject = TabMenuChoice(pane: pane, tab: tab, title: title, action: action)
      item.setAccessibilityIdentifier(identifier)
      item.setAccessibilityLabel(text)
      menu.addItem(item)

      return item
    }

    var revokable = Set<GroupOwner>()

    func addRevoke(_ owner: GroupOwner, section: String, index: Int) {
      guard revokable.insert(owner).inserted else { return }

      let menuName = controllerMenuName(owner)
      let item = add(
        "Revoke \(menuName.title)", .revoke(owner),
        identifier: "tab-menu-revoke-\(section)-\(index)")

      item.subtitle = ControllerMenuName.subtitle(
        menuName.detail, revocationReach(of: owner, from: pane))

      guard let target = suspendTarget(of: owner), let state = suspension(of: target) else {
        return
      }

      let resuming = state.isSuspended || state.canResume

      let suspendItem = add(
        "\(resuming ? "Resume" : "Suspend") \(menuName.title)",
        .suspension(target, resuming: resuming),
        identifier: "tab-menu-\(resuming ? "resume" : "suspend")-\(section)-\(index)")

      suspendItem.subtitle = menuName.detail
    }

    func addControlledTabs(of owner: GroupOwner, from origin: PaletteTabKey, index: Int) {
      let menuName = controllerMenuName(owner)
      let name = PaletteText.neutralized(menuName.title)
      let links = controlledLinks(of: owner, from: origin)

      let item = NSMenuItem(
        title: "Go to Tabs \(name) Controls", action: nil, keyEquivalent: "")

      item.setAccessibilityIdentifier("tab-menu-go-to-controlled-\(index)")
      item.isEnabled = !links.isEmpty && actionsEnabled
      item.subtitle = menuName.detail.map(PaletteText.neutralized)

      if links.isEmpty {
        item.subtitle = ControllerMenuName.subtitle(item.subtitle, "It can act on no other tab.")
      } else {
        item.submenu = controlledTabsMenu(links, pane: pane, tab: tab, title: title, index: index)
      }

      menu.addItem(item)
    }

    var sections = 0

    func heading(_ kind: AppletMarkerKind, section: String) {
      let header = NSMenuItem.sectionHeader(title: kind.meaning)
      header.setAccessibilityIdentifier("tab-menu-heading-\(kind.rawValue)-\(section)")
      menu.addItem(header)
    }

    let origin = PaletteTabKey(pane: pane, tab: tab)

    let granted = authorityOwners(of: tab, in: pane)

    if !granted.isEmpty {
      heading(.authority, section: "controllers")

      for (index, owner) in granted.enumerated() {
        if let link = controllingLink(of: owner, from: origin) {
          let menuName = controllerMenuName(owner)
          let name = PaletteText.neutralized(menuName.title)
          let item = add(
            "Go to \(name)\u{2019}s Tab", .goTo(link), identifier: "tab-menu-go-to-tab-\(index)")

          let place = targetInfo(link.target).flatMap { info in
            windowLabel(of: info.window).map { "\($0) \u{00B7} \(info.subtitle)" }
          }

          let lines = [menuName.detail.map(PaletteText.neutralized), place].compactMap { $0 }

          item.subtitle = lines.isEmpty ? nil : lines.joined(separator: " \u{00B7} ")
        }

        addRevoke(owner, section: "authority", index: index)
      }

      sections += 1
    }

    let controlling = chipOwners(of: tab, in: pane)

    if !controlling.isEmpty {
      heading(.chip, section: "controllers")

      for (index, owner) in controlling.enumerated() {
        addControlledTabs(of: owner, from: origin, index: index)
        addRevoke(owner, section: "chip", index: index)
      }

      sections += 1
    }

    for marker in published.markers.ordered where !marker.actions.isEmpty {
      heading(marker.kind, section: "actions")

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

  /// The submenu of the tabs a controller can act on. Each window has a header, this one first and
  /// the rest numbered in the Window menu's order. An item is the tab's title, neutralized, and
  /// its applet type and details sit under it.
  private func controlledTabsMenu(
    _ links: [GoToLink], pane: NodeID, tab: AppletTabID, title: String, index: Int
  ) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false

    var number = 0

    for window in [self] + windowsInMenuOrder.filter({ $0 !== self }) {
      let here = links.compactMap { link in targetInfo(link.target).map { (link, $0) } }
        .filter { $0.0.target.window == window.scriptWindowID }

      guard !here.isEmpty else { continue }

      guard let label = windowLabel(of: window) else { continue }

      let header = NSMenuItem.sectionHeader(title: label)
      header.setAccessibilityIdentifier("tab-menu-controlled-window-\(index)-\(number)")
      menu.addItem(header)

      for (link, info) in here {
        let item = NSMenuItem(
          title: info.title, action: #selector(runTabMenuAction(_:)), keyEquivalent: "")

        item.target = self
        item.isEnabled = paneActionsEnabled
        item.subtitle = info.subtitle
        item.representedObject = TabMenuChoice(
          pane: pane, tab: tab, title: title, action: .goTo(link))
        item.setAccessibilityIdentifier("tab-menu-controlled-\(index)-\(number)")
        item.setAccessibilityLabel(info.title)
        menu.addItem(item)

        number += 1
      }
    }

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
    switch choice.action {
    case .revoke(let owner):
      return revokeController(owner: owner, of: choice.pane)

    case .suspension(let target, let resuming):
      guard offersSuspension(of: target, resuming: resuming) else {
        return postSuspensionChanged()
      }

      return resuming ? resume(target) : suspend(target)

    case .goTo(let link):
      return perform(link)

    default:
      break
    }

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

    case .revoke, .suspension, .goTo:
      break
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

  /// The pane's selected tab, read by ID and position. A palette keystroke checks these commands,
  /// so none of them copies the tabs.
  private func selectedTab(of pane: NodeID?) -> (applet: any Applet, tab: AppletTab, index: Int)? {
    guard let pane, let applet = paneArea.applet(for: pane) else { return nil }

    let list = applet.publishedTabs

    guard let tab = list.tab(for: list.selected), let index = list.selectedPosition else {
      return nil
    }

    return (applet, tab, index)
  }

  func canCloseOtherTabs(_ pane: NodeID?) -> Bool {
    (selectedTab(of: pane)?.applet.publishedTabs.count ?? 0) > 1
  }

  func canCloseTabsToTheRight(_ pane: NodeID?) -> Bool {
    guard let selected = selectedTab(of: pane) else { return false }

    return selected.index < selected.applet.publishedTabs.count - 1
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

    perform(
      TabMenuChoice(
        pane: pane, tab: selected.tab.id, title: PaletteText.tabTitle(selected.tab.title),
        action: action))
  }
}
