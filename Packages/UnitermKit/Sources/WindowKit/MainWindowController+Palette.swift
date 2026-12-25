import AppKit
import AppletKit
import PaneModel

/// A tab in a pane of this window.
struct PaletteTabKey: Hashable, Sendable {
  var pane: NodeID
  var tab: AppletTabID
}

// MARK: Command palette

extension MainWindowController {
  func wireCommandPalette() {
    let palette = contentController.commandPalette

    palette.onQueryChange = { [weak self] _ in self?.refreshCommandPalette() }
    palette.onFetch = { [weak self] offset, count in
      self?.fetchPaletteRows(offset: offset, count: count)
    }
    palette.onChoose = { [weak self] entry in self?.choose(entry) }
    palette.onSelectionChange = { [weak self] entry in self?.showPaletteOutline(for: entry) }
    palette.onDismiss = { [weak self] in self?.hideCommandPalette(restoringFocus: true) }
    palette.onActivate = { [weak self] in self?.showCommandPalette() }
    refreshPaletteHotkeyHint()
  }

  /// Activates the palette and gives its field the keyboard. A floating palette shows first. A
  /// docked one is always on show and takes the keyboard only now. The pane that has focus now
  /// becomes the target of every command the palette runs.
  ///
  /// The empty-query order is read here, after the focused tab is recorded, so it reflects
  /// recency at this moment.
  func showCommandPalette() {
    guard !isPaletteVisible, paneActionsEnabled, let window else { return }

    let palette = contentController.commandPalette

    paletteTarget = paneArea.focusedPane
    paletteTargetTypeID = paneArea.applet(for: paneArea.focusedPane)?.typeID
    paletteTargetName = layoutName(of: paneArea.focusedPane)
    paletteOpenedFromContent =
      paneArea.applet(for: paneArea.focusedPane).map {
        PaletteFocus.isContent(window.firstResponder, of: $0.view)
      } ?? false
    recordFocusedTab()
    paletteGoToLinks = nil
    paletteGoToStale = false
    palette.reset()
    palette.setActive(true)
    refreshCommandPalette()

    window.makeFirstResponder(palette.field)

    // Cmd-Z in the field undoes the field's edit, never a pane close. The field editor only
    // records edits to undo when it is told to.
    (palette.field.currentEditor() as? NSTextView)?.allowsUndo = true
  }

  /// Hides a floating palette, or deactivates a docked one. A docked palette stays on show with an
  /// empty field. When `restoringFocus` is set, the keyboard returns to the pane that had it
  /// before the palette showed, or to the window's focused pane if a zoom hides the original pane
  /// or it has closed.
  ///
  /// The keyboard moves only when the palette still holds it. A sheet, the applet chooser, or a
  /// window that a command opened may have taken it, and hiding the palette never takes it back.
  func hideCommandPalette(restoringFocus: Bool) {
    guard let target = paletteTarget, let window else { return }

    let palette = contentController.commandPalette
    let holdsKeyboard = Self.holdsKeyboard(palette, in: window)

    showPaletteOutline(for: nil)
    paletteTarget = nil
    paletteTargetTypeID = nil
    paletteTargetName = nil
    paletteOpenedFromContent = false
    endPaletteWork()

    if holdsKeyboard {
      window.makeFirstResponder(nil)
    }

    palette.setActive(false)
    palette.reset()
    refreshPaletteHotkeyHint()

    guard restoringFocus, holdsKeyboard, window.attachedSheet == nil else { return }

    let pane =
      paneArea.zoom?.pane ?? (paneArea.applet(for: target) == nil ? paneArea.focusedPane : target)
    paneArea.focus(pane)
  }

  private static func holdsKeyboard(_ palette: NSView, in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder else { return true }

    if responder === window { return true }

    return (responder as? NSView)?.isDescendant(of: palette) == true
  }

  /// Asks for the list sorted afresh for the current text and the current state of the window. Only
  /// the user's own edits call it: showing the palette, typing, and choosing a filter. The ranking
  /// runs off the main thread, and the rows land when it answers.
  func refreshCommandPalette() {
    guard let target = paletteTarget else { return }

    sendPaletteQuery(target: target)
  }

  /// Brings the rows on show up to date without moving any of them. A change the user did not
  /// cause, such as a retitled tab, a pane that opens or closes, or a new layout, calls it.
  ///
  /// A row takes its entry's current title and state where it stands. A row whose tab or pane is
  /// gone stays, and choosing it says so. Nothing new is listed until the user types. A list that
  /// moved under the pointer would run whatever row slid there.
  ///
  /// A controller's command whose controller ended is the one row that leaves. The coalesced wake
  /// passes `rebuildingGoTos: false`, since a title change in the background changes no go-to.
  /// Every other caller reports an event that can.
  func updateCommandPaletteInPlace(rebuildingGoTos: Bool = true) {
    guard let target = paletteTarget else { return }

    if let name = layoutName(of: target) { paletteTargetName = name }

    if rebuildingGoTos { paletteGoToLinks = nil }

    guard let generation = paletteShownGeneration,
      !contentController.commandPalette.isAwaitingRows
    else {
      paletteChangedWhileRanking = true
      return
    }

    sendPaletteRefresh(target: target, generation: generation)
  }

  /// Removes the rows of controller commands that are not live now, and no other row. A controller
  /// that ended while the palette showed leaves no row to choose. Nothing new is listed, so the
  /// list never moves under the pointer. The worker drops the rows when it brings the rest up to
  /// date.
  func dropStaleControllerRows() {
    guard let target = paletteTarget else { return }

    guard let generation = paletteShownGeneration,
      !contentController.commandPalette.isAwaitingRows
    else {
      paletteChangedWhileRanking = true
      return
    }

    sendPaletteRefresh(target: target, generation: generation, controllersOnly: true)
  }

  func paletteControllerCandidates(target: NodeID) -> [PaletteCandidate] {
    controllerCandidates(target: target, startingAt: 0)
  }

  /// The rows for the commands of the controllers that hold the target pane: the driver attached
  /// to it, and the owner of its innermost group, so a pane of a nested group never lists an outer
  /// controller's commands. They list only when the palette opened from the content of the pane.
  /// The rows hold each controller's own words, neutralized and bounded as a tab's details are, and
  /// each names its controller as pane chrome does. Asking the host reads a table, so a controller
  /// that stalled or crashed never delays the palette.
  private func controllerCandidates(target: NodeID, startingAt start: Int) -> [PaletteCandidate] {
    guard paletteOpenedFromContent else { return [] }

    var candidates: [PaletteCandidate] = []

    for owner in commandOwners(of: target) {
      let named = PaletteText.neutralized(controllerName(owner))

      for command in liveCommands(of: owner) {
        let title = PaletteText.neutralized(command.title)
        let entry = PaletteEntry(
          id: .controllerCommand(owner: owner, name: command.name), kind: .controller,
          title: title.isEmpty ? command.name : title, symbolName: PaletteEntry.commandSymbol,
          detail: named.isEmpty ? nil : named, isEnabled: true)

        candidates.append(
          PaletteCandidate(entry: entry, recencyRank: nil, order: start + candidates.count))
      }
    }

    return candidates
  }

  /// Every candidate that is not a tab, in its natural order, before any query or filter. The
  /// tabs come from the worker's index, which numbers them first. The work here follows the
  /// commands, the controllers, and the tabs a controller reaches, and never the tabs of a pane.
  func paletteNonTabCandidates(target: NodeID) -> [PaletteCandidate] {
    let context = CommandContext(controller: self, pane: target)
    var candidates = controllerCandidates(target: target, startingAt: 0)
    let focusedTypeID = paneArea.applet(for: target)?.typeID

    let walker = paletteWalker(from: target)

    for command in commands.commands where command.listedInPalette {
      var entry = PaletteEntry(
        id: .command(command.id), kind: .command, title: command.title,
        symbolName: PaletteEntry.commandSymbol, detail: nil, isEnabled: false)

      var walk = PaletteWalk.own
      var isFocusedApplet = false

      if case .applet(let typeID) = command.owner {
        entry.appletName = appletTypes.first { $0.typeID == typeID }?.displayName
        entry.appletTypeID = typeID
        isFocusedApplet = typeID == focusedTypeID
        walk = walker.walk(toType: typeID)
      }

      var distance = Int.max

      switch walk {
      case .own:
        entry.isEnabled = commands.isAvailable(command.id, in: context)
        entry.reason = commands.unavailability(of: command.id, in: context)?.reason
        distance = 0

      case .originGone:
        entry.isEnabled = commands.isAvailable(command.id, in: context)
        entry.reason = commands.unavailability(of: command.id, in: context)?.reason

      case .walked(let pane, let edges):
        let walked = CommandContext(controller: self, pane: pane)

        entry.isEnabled = commands.isAvailable(command.id, in: walked)
        entry.reason = commands.unavailability(of: command.id, in: walked)?.reason
        entry.walkTarget = pane
        entry.targetName = layoutName(of: pane)
        distance = edges

      case .noPane, .allControllerOwned:
        entry.reason = Self.noPaneReason(walk, typeName: entry.appletName ?? "applet")
      }

      candidates.append(
        PaletteCandidate(
          entry: entry, recencyRank: commands.recency.firstIndex(of: command.id),
          order: candidates.count, isFocusedApplet: isFocusedApplet, isForeign: walk != .own,
          distance: distance))
    }

    for revocation in revocations(for: target) {
      let entry = PaletteEntry(
        id: .revoke(pane: target, owner: revocation.owner), kind: .command,
        title: "Revoke \(revocation.name)", symbolName: PaletteEntry.commandSymbol,
        detail: revocation.reach, isEnabled: true)

      candidates.append(PaletteCandidate(entry: entry, recencyRank: nil, order: candidates.count))

      if let line = revocation.suspend, let suspendTarget = line.target {
        let resuming = line.state == .suspended || line.canResume
        let entry = PaletteEntry(
          id: .suspension(pane: target, target: suspendTarget, resuming: resuming),
          kind: .command, title: "\(resuming ? "Resume" : "Suspend") \(revocation.name)",
          symbolName: PaletteEntry.commandSymbol, detail: nil, isEnabled: true)

        candidates.append(
          PaletteCandidate(entry: entry, recencyRank: nil, order: candidates.count))
      }
    }

    candidates.append(contentsOf: goToCandidates(target: target, startingAt: candidates.count))

    return candidates
  }

  /// The go-to links for the target pane's selected tab, found once and kept. Finding them reads
  /// a controller's tabs in other panes and other windows, so a keystroke and a wake reuse the last
  /// result.
  /// The palette showing, a controller or tree event, and a report from the target pane that may
  /// change the target tab drop it.
  private func goToLinks(target: NodeID) -> [(link: GoToLink, owner: GroupOwner)] {
    if let paletteGoToLinks { return paletteGoToLinks }

    var links: [(link: GoToLink, owner: GroupOwner)] = []

    paletteGoToBuilds += 1
    paletteGoToOriginMarkers = nil

    if let applet = paneArea.applet(for: target) {
      let origin = PaletteTabKey(pane: target, tab: applet.publishedTabs.selected)

      paletteGoToOriginMarkers = applet.publishedTabs.tab(for: origin.tab)?.markers

      for owner in authorityOwners(of: origin.tab, in: origin.pane) {
        if let link = controllingLink(of: owner, from: origin) { links.append((link, owner)) }
      }

      for owner in chipOwners(of: origin.tab, in: origin.pane) {
        for link in controlledLinks(of: owner, from: origin) { links.append((link, owner)) }
      }
    }

    paletteGoToLinks = links

    return links
  }

  /// The go-to entries for the target pane's selected tab.
  ///
  /// One entry takes the user to the tab each controller behind the authority marker runs in.
  ///
  /// One entry for each tab a controller behind the chip can act on takes the user there. A tab in
  /// this window gets one too, since the plain tab entries do not say which tabs a controller
  /// reaches.
  ///
  /// Every title names its controller, so typing the name finds them. The detail names the
  /// target's window and applet type.
  private func goToCandidates(target: NodeID, startingAt start: Int) -> [PaletteCandidate] {
    goToLinks(target: target).enumerated().compactMap { index, item in
      guard let info = targetInfo(item.link.target), let window = windowLabel(of: info.window)
      else { return nil }

      let name = PaletteText.neutralized(controllerName(item.owner))
      let title =
        item.link.direction == .controlling
        ? "Go to \(name)\u{2019}s Tab" : "Go to \(info.title) for \(name)"

      let entry = PaletteEntry(
        id: .goTo(item.link), kind: .command, title: title,
        symbolName: PaletteEntry.commandSymbol,
        detail: "\(window) \u{00B7} \(info.subtitle)", isEnabled: true)

      return PaletteCandidate(entry: entry, recencyRank: nil, order: start + index)
    }
  }

  /// Moves the focused pane's selected tab to the front of the recent tabs.
  func recordFocusedTab() {
    let pane = paneArea.focusedPane

    guard let applet = paneArea.applet(for: pane) else { return }

    let key = PaletteTabKey(pane: pane, tab: applet.publishedTabs.selected)

    guard tabRecency.first != key else { return }

    tabRecency.removeAll { $0 == key }
    tabRecency.insert(key, at: 0)

    if tabRecency.count > Self.maximumRecentTabs {
      tabRecency.removeLast(tabRecency.count - Self.maximumRecentTabs)
    }
  }

  /// Updates the rows in place after a short wait, so a burst of title changes costs one pass.
  func schedulePaletteRefresh() {
    guard isPaletteVisible, !paletteRefreshPending else { return }

    paletteRefreshPending = true

    paletteWake(Self.paletteRefreshInterval) { [weak self] in
      guard let self else { return }

      paletteRefreshPending = false

      let stale = paletteGoToStale

      paletteGoToStale = false
      updateCommandPaletteInPlace(rebuildingGoTos: stale)
    }
  }

  /// Runs the entry the user chose. The palette hides and gives the keyboard back first, so a
  /// launcher, a sheet, or a window that the command opens ends up holding it.
  ///
  /// A command that can no longer run leaves the palette up with its row dimmed in place, and
  /// says so. That is checked before the palette hides, because hiding first would leave the user
  /// with nothing to retry from. A gone pane still hides, and the registry says why.
  private func choose(_ entry: PaletteEntry) {
    guard let target = paletteTarget else { return }

    switch entry.id {
    case .command(let id):
      chooseCommand(id, entry: entry, origin: target)

    case .tab(let pane, let tab):
      chooseTab(pane: pane, tab: tab, title: entry.title)

    case .controllerCommand(let owner, let name):
      chooseControllerCommand(owner: owner, name: name, title: entry.title)

    case .revoke(let pane, let owner):
      guard canRevokeController(owner: owner, of: pane) else {
        updateCommandPaletteInPlace()
        return postControllerGone()
      }

      hideCommandPalette(restoringFocus: true)
      revokeController(owner: owner, of: pane)

    case .suspension(_, let suspendTarget, let resuming):
      guard offersSuspension(of: suspendTarget, resuming: resuming) else {
        updateCommandPaletteInPlace()
        return postSuspensionChanged()
      }

      hideCommandPalette(restoringFocus: true)

      if resuming { resume(suspendTarget) } else { suspend(suspendTarget) }

    case .goTo(let link):
      guard goToStands(link) else {
        updateCommandPaletteInPlace()
        return postGoToControllerGone()
      }

      let went = go(to: link.target) { hideCommandPalette(restoringFocus: false) }

      if !went {
        updateCommandPaletteInPlace()
        postTabGone(for: link.title)
      }

    // The palette view acts on its own filter rows, and a notice does nothing.
    case .filterKeyword, .filter, .notice:
      break
    }
  }

  /// Runs a command row. A command of the origin pane's own type, or one of uniterm's, runs in the
  /// origin. A command of another type is resolved again here, and runs only in the pane the row
  /// showed outlined. When the walk now names another pane, the row takes it in place and nothing
  /// runs, so a command never lands where the user did not see it.
  ///
  /// A foreign command checks its own availability on the walked pane, then focuses that pane,
  /// then runs, so it behaves as the user's own "focus that pane, then run".
  private func chooseCommand(_ id: CommandID, entry: PaletteEntry, origin: NodeID) {
    let walk: PaletteWalk

    if case .applet(let typeID) = commands.command(id)?.owner {
      walk = paletteWalker(from: origin).walk(toType: typeID)
    } else {
      walk = .own
    }

    switch walk {
    case .own:
      let context = CommandContext(controller: self, pane: origin)

      guard commands.isAvailable(id, in: context) else {
        updateCommandPaletteInPlace()
        postCommandUnavailable(for: entry.title, of: id, in: context)
        return
      }

      hideCommandPalette(restoringFocus: true)

      // Giving the keyboard back moves focus, which a command's check may read. A refusal here is
      // rare, but it is never silent.
      if commands.attempt(id, in: context) == .unavailable {
        postCommandUnavailable(for: entry.title, of: id, in: context)
      }

    case .originGone:
      let name = paletteTargetName

      hideCommandPalette(restoringFocus: true)
      postOriginGone(for: entry.title, origin: name)

    case .noPane, .allControllerOwned:
      updateCommandPaletteInPlace()
      postNoPane(
        for: entry.title,
        reason: Self.noPaneReason(walk, typeName: entry.appletName ?? "applet")
          ?? "No pane of its type is available")

    case .walked(let pane, _):
      let context = CommandContext(controller: self, pane: pane)

      guard pane == entry.walkTarget else {
        updateCommandPaletteInPlace()
        postWalkMoved(for: entry.title, to: layoutName(of: pane) ?? "another pane")
        return
      }

      guard commands.isAvailable(id, in: context) else {
        updateCommandPaletteInPlace()
        postCommandUnavailable(for: entry.title, of: id, in: context)
        return
      }

      hideCommandPalette(restoringFocus: false)
      paneArea.focus(pane)

      if commands.attempt(id, in: context) == .unavailable {
        postCommandUnavailable(for: entry.title, of: id, in: context)
      }
    }
  }

  /// Records that the user chose a controller's command, once the command is checked to stand. A
  /// command whose controller ended, was revoked, or lost the pane records nothing. The palette
  /// stays up, loses the row, and says so. Recording never waits on the controller.
  private func chooseControllerCommand(owner: GroupOwner, name: String, title: String) {
    guard let target = paletteTarget else { return }

    guard controllerCommandStands(owner: owner, name: name, in: target) else {
      dropStaleControllerRows()

      return postControllerCommandGone(title)
    }

    hideCommandPalette(restoringFocus: true)

    if !invoke(owner: owner, command: name, in: target, input: .palette) {
      postControllerCommandGone(title)
    }
  }

  private func controllerCommandStands(owner: GroupOwner, name: String, in pane: NodeID) -> Bool {
    paletteOpenedFromContent && commandStands(owner: owner, name: name, in: pane)
  }

  private func postControllerCommandGone(_ title: String) {
    statusCenter.post(
      level: .warning,
      text: "\u{201C}\(title)\u{201D} belongs to a controller that has ended. Nothing was sent.")
  }

  /// Focuses the pane and selects the tab, both by ID. A tab that is gone, or that the applet
  /// refuses to select, leaves the palette up with its row in place, and says so. The palette hides
  /// without taking the keyboard back, so the chosen tab ends up holding it.
  private func chooseTab(pane: NodeID, tab: AppletTabID, title: String) {
    guard let applet = paneArea.applet(for: pane), applet.selectTab(id: tab) else {
      if paneArea.applet(for: pane)?.publishedTabs.contains(tab) != true {
        forgetPaletteTab(pane: pane, tab: tab)
      }

      updateCommandPaletteInPlace()
      postTabGone(for: title)
      return
    }

    hideCommandPalette(restoringFocus: false)
    paneArea.focus(pane)
  }

  func postTabGone(for title: String) {
    statusCenter.post(
      level: .warning,
      text: "\u{201C}\(title)\u{201D} has closed.")
  }

  /// A mouse press outside the palette's field and results hides it, or deactivates a docked one.
  /// The press then goes to what it hit, even a terminal that reports the mouse to its program. The
  /// window calls this before it handles the event.
  ///
  /// Returns whether the press hid the palette.
  func paletteWillHandleMouseDown(_ event: NSEvent) -> Bool {
    guard isPaletteVisible, event.window === window else { return false }

    let palette = contentController.commandPalette

    guard !palette.contains(windowPoint: event.locationInWindow) else { return false }

    hideCommandPalette(restoringFocus: false)
    return true
  }

  /// A press that hid the palette may land on something that takes no keyboard, such as the status
  /// bar. The keyboard then returns to the window's focused pane, so keys do not go nowhere.
  func paletteDidHandleMouseDown() {
    guard let window, !isPaletteVisible, window.attachedSheet == nil else { return }

    if window.firstResponder == nil || window.firstResponder === window {
      paneArea.focus(paneArea.focusedPane)
    }
  }
}

// MARK: Docking

extension MainWindowController {
  /// Applies a changed mode or edge. An active palette deactivates first and returns the keyboard
  /// to the pane that had it, so a switch never leaves the field holding a keyboard it was moved
  /// out from under. The palette starts the new placement inactive.
  func paletteSettingsDidChange(to value: PalettePlacement.Value) {
    if isPaletteVisible {
      hideCommandPalette(restoringFocus: true)
    }

    contentController.setPalette(value)
    refreshPaletteHotkeyHint()
  }

  /// Reads the key of the "Show Command Palette" menu item as it is now, so a user's App Shortcuts
  /// remap shows in the docked placeholder.
  func refreshPaletteHotkeyHint() {
    let live = commands.menu?.keyEquivalent(of: .showCommandPalette)

    contentController.commandPalette.setHotkeyHint(
      live.flatMap { KeyEquivalentText.spell(key: $0.key, modifiers: $0.modifiers) })
  }

  public func windowDidBecomeKey(_ notification: Notification) {
    restoreZoomKeyboardFocus()
    onBecomeKey?(self)
    refreshPaletteHotkeyHint()
  }
}
