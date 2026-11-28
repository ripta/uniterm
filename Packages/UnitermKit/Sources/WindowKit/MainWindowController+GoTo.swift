import AppKit
import AppletKit
import PaneModel

/// A tab in some window, held by IDs and never by index. The window is the script ID its window
/// set gave it, so a target in another window survives that window's reordering.
struct GoToTarget: Hashable, Sendable {
  let window: UInt64
  let pane: NodeID
  let tab: AppletTabID
}

/// One go-to a tab's menu or the palette offers for a controller. It holds the tab the offer was
/// made on, so choosing it checks that the controller still stands behind that tab.
///
/// The title is for the notice a gone target posts. It takes no part in equality, so a retitled
/// tab is still the same row.
struct GoToLink: Hashable, Sendable {
  enum Direction: Hashable, Sendable {
    /// From a tab the controller can act on, to the tab it runs in.
    case controlling

    /// From the tab the controller runs in, to a tab it can act on.
    case controlled
  }

  let direction: Direction
  let owner: GroupOwner
  let origin: PaletteTabKey
  let target: GoToTarget
  let title: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    (lhs.direction, lhs.owner, lhs.origin, lhs.target)
      == (rhs.direction, rhs.owner, rhs.origin, rhs.target)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(direction)
    hasher.combine(owner)
    hasher.combine(origin)
    hasher.combine(target)
  }
}

/// What the host says about a go-to target: its tab title and details neutralized, its applet
/// type from the type's declaration, and the window it is in.
struct GoToTargetInfo {
  let window: MainWindowController
  let title: String
  let typeName: String?
  let details: String

  /// The applet type and the tab's details, for a menu item's subtitle or a palette row's detail.
  var subtitle: String {
    [typeName, details.isEmpty ? nil : details].compactMap { $0 }.joined(separator: " \u{00B7} ")
  }
}

// MARK: Go to a controller's tabs

extension MainWindowController {
  /// The windows in the order the Window menu lists them: the order they opened. A window outside
  /// a set sees only itself.
  var windowsInMenuOrder: [MainWindowController] {
    windowSet?.controllers ?? [self]
  }

  /// "This Window" for this one, and "Window N" for another, numbered in the Window menu's order.
  /// Every main window is titled the same, so the number is the only name a window has.
  func windowLabel(of window: MainWindowController) -> String? {
    guard window !== self else { return "This Window" }

    guard let index = windowsInMenuOrder.firstIndex(where: { $0 === window }) else { return nil }

    return "Window \(index + 1)"
  }

  /// The owners behind a tab's authority marker that the window still grants now. The marker names
  /// the owners the applet was told, and the window's own set says which of them still stand.
  func authorityOwners(of tab: AppletTabID, in pane: NodeID) -> [GroupOwner] {
    guard let applet = paneArea.applet(for: pane),
      let marker = applet.publishedTabs.all.first(where: { $0.id == tab })?.markers[.authority]
    else { return [] }

    return grantedOwnerSet(for: pane, applet: applet)
      .filter { marker.owners.contains(AppletCaller(grant: $0.description)) }
      .sorted()
  }

  /// The tab that stands for a pane at the pane level: its one tab while no bar shows, and its
  /// selected tab while a bar does.
  func paneStandInTab(of pane: NodeID) -> AppletTabID? {
    guard let tabs = paneArea.applet(for: pane)?.publishedTabs else { return nil }

    return tabs.paneLevelTab?.id ?? tabs.selected
  }

  /// The controllers behind a tab's chip, from host state. A driver is bound to its pane, so it
  /// joins the tab that stands for the pane.
  func chipOwners(of tab: AppletTabID, in pane: NodeID) -> [GroupOwner] {
    var owners = controllingOwners(in: pane)[tab] ?? []

    if let driver = driverOwner(for: pane), !owners.contains(driver),
      paneStandInTab(of: pane) == tab
    {
      owners.append(driver)
    }

    return owners
  }

  /// The tab a controller runs in. A connection runs in the tab of its session root, in whichever
  /// window holds it. A driver runs in its pane, in this window, and its tab is the one showing.
  func runningTarget(of owner: GroupOwner) -> GoToTarget? {
    switch owner.kind {
    case .connection:
      guard let id = owner.connection, let root = controllerAuthority?.controllerSessionRoot(id)
      else { return nil }

      for window in windowsInMenuOrder {
        guard let entry = window.sessionTabs[root], window.contains(pane: entry.pane),
          window.paneArea.applet(for: entry.pane)?.publishedTabs.contains(entry.tab) == true
        else { continue }

        return GoToTarget(window: window.scriptWindowID, pane: entry.pane, tab: entry.tab)
      }

      return nil

    case .driver:
      guard let pane = execAttachments.first(where: { $0.value.owner == owner })?.key,
        contains(pane: pane), let applet = paneArea.applet(for: pane)
      else { return nil }

      return GoToTarget(window: scriptWindowID, pane: pane, tab: applet.publishedTabs.selected)
    }
  }

  /// Every tab a controller can act on, in every window it reaches. A tab counts when it carries
  /// an authority marker for the controller and its window still grants it. A driver's number is
  /// unique only within its window, so a driver is looked for in this window alone.
  func controlledTargets(of owner: GroupOwner) -> [GoToTarget] {
    let grant = AppletCaller(grant: owner.description)
    let windows = owner.kind == .driver ? [self] : windowsInMenuOrder

    var targets: [GoToTarget] = []

    for window in windows {
      for pane in window.paneArea.tree.paneIDs {
        guard let applet = window.paneArea.applet(for: pane),
          window.grantedOwnerSet(for: pane, applet: applet).contains(owner)
        else { continue }

        for tab in applet.publishedTabs.all
        where tab.markers[.authority]?.owners.contains(grant) == true {
          targets.append(GoToTarget(window: window.scriptWindowID, pane: pane, tab: tab.id))
        }
      }
    }

    return targets
  }

  /// What a target looks like to the user now, or nil when it is gone.
  func targetInfo(_ target: GoToTarget) -> GoToTargetInfo? {
    guard let (window, applet) = resolve(target),
      let tab = applet.publishedTabs.all.first(where: { $0.id == target.tab })
    else { return nil }

    let title = PaletteText.neutralized(tab.title)

    return GoToTargetInfo(
      window: window, title: title.isEmpty ? "Untitled" : title,
      typeName: window.appletTypes.first { $0.typeID == applet.typeID }?.displayName,
      details: PaletteText.neutralized(tab.details.joined(separator: " ")))
  }

  /// The go-to from a tab the controller can act on to the tab the controller runs in. Nil when the
  /// controller runs nowhere the window can find, or runs in the tab itself.
  func controllingLink(of owner: GroupOwner, from origin: PaletteTabKey) -> GoToLink? {
    guard let target = runningTarget(of: owner), !isOrigin(target, origin),
      let info = targetInfo(target)
    else { return nil }

    return GoToLink(
      direction: .controlling, owner: owner, origin: origin, target: target, title: info.title)
  }

  /// The go-tos from the tab a controller runs in to each tab it can act on, leaving out the tab
  /// the offer is made on.
  func controlledLinks(of owner: GroupOwner, from origin: PaletteTabKey) -> [GoToLink] {
    controlledTargets(of: owner).compactMap { target in
      guard !isOrigin(target, origin), let info = targetInfo(target) else { return nil }

      return GoToLink(
        direction: .controlled, owner: owner, origin: origin, target: target, title: info.title)
    }
  }

  private func isOrigin(_ target: GoToTarget, _ origin: PaletteTabKey) -> Bool {
    target.window == scriptWindowID && target.pane == origin.pane && target.tab == origin.tab
  }

  /// True when the controller still stands behind the tab the go-to was offered on.
  func goToStands(_ link: GoToLink) -> Bool {
    let owners: [GroupOwner]

    switch link.direction {
    case .controlling: owners = authorityOwners(of: link.origin.tab, in: link.origin.pane)
    case .controlled: owners = chipOwners(of: link.origin.tab, in: link.origin.pane)
    }

    return owners.contains(link.owner)
  }

  /// The pane and the applet a target names, when both are still in the window it names.
  func resolve(_ target: GoToTarget) -> (MainWindowController, any Applet)? {
    guard let window = windowsInMenuOrder.first(where: { $0.scriptWindowID == target.window }),
      window.contains(pane: target.pane), let applet = window.paneArea.applet(for: target.pane),
      applet.publishedTabs.contains(target.tab)
    else { return nil }

    return (window, applet)
  }

  /// Selects the target's tab, raises its window when that is another one, and focuses its pane.
  /// The target is resolved and its tab selected first, so one that is gone changes nothing and
  /// never raises a window. `beforeFocus` runs once the tab is selected.
  @discardableResult
  func go(to target: GoToTarget, beforeFocus: () -> Void = {}) -> Bool {
    guard let (window, applet) = resolve(target), applet.selectTab(id: target.tab) else {
      return false
    }

    beforeFocus()

    if window !== self { raiseWindow(window) }

    window.paneArea.focus(target.pane)

    return true
  }

  /// Runs a go-to the user chose. A controller that no longer stands behind the tab, or a target
  /// that is gone, changes nothing and posts a notice.
  func perform(_ link: GoToLink) {
    guard goToStands(link) else { return postGoToControllerGone() }

    guard go(to: link.target) else { return postTabGone(for: link.title) }
  }

  func postGoToControllerGone() {
    statusCenter.post(
      level: .warning, text: "That controller no longer acts on this tab. Nothing changed.")
  }
}
