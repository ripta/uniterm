import AppKit
import AppletKit
import PaneModel

/// The applet a pane's tabs were last sent from. The reference is weak, so a freed applet and a new
/// one at the same address never look alike.
struct PaletteIngestedApplet {
  weak var applet: (any Applet)?
}

// MARK: Feeding the index

extension MainWindowController {
  /// Sends every tab of the pane's applet to the index, replacing what the index held for the pane.
  /// A pane's first read, an applet swap, and a re-read all come here.
  ///
  /// This reads each tab once on the main thread. It rides on work that is already linear in the
  /// tabs it brings, such as a restore, a bulk open, or a swap, and ADR-08's deviation for the
  /// window's share of that work is declared in the proposal.
  func ingestPaletteTabs(of applet: any Applet, in pane: NodeID) {
    let list = applet.publishedTabs
    let type = appletTypes.first { $0.typeID == applet.typeID }
    let meta = PaletteTabMeta(
      typeID: applet.typeID, appletName: type?.displayName, symbolName: type?.symbolName)

    paletteIngested[pane] = PaletteIngestedApplet(applet: applet)
    sendToPaletteWorker(.ingest(pane: pane, meta: meta, tabs: list.all))
  }

  /// Tells the index what one report named. A report from an applet the index has not read yet reads
  /// the whole pane instead, so a report that arrives before the pane's first read is not lost.
  ///
  /// The cost follows the report: the named tabs are read by ID or position, and a recency entry
  /// for a removed tab goes. The whole-list form reads the pane in full, as a pane-level event
  /// already does.
  func feedPaletteIndex(of applet: any Applet, in pane: NodeID, change: AppletTabChange) {
    guard paletteIngested[pane]?.applet === applet else {
      return ingestPaletteTabs(of: applet, in: pane)
    }

    let tabs = applet.publishedTabs
    let update = PaneTabUpdate.read(change, from: tabs)

    paneTabUpdateSink?(pane, update)

    if change.isWholeList {
      tabRecency.removeAll { $0.pane == pane && !tabs.contains($0.tab) }
    } else if !change.removed.isEmpty {
      tabRecency.removeAll {
        $0.pane == pane && change.removed.contains($0.tab) && !tabs.contains($0.tab)
      }
    }

    if pane == paletteTarget, paletteTargetTabMayHaveChanged(change, update: update, in: tabs) {
      paletteGoToStale = true
    }

    sendToPaletteWorker(.update(pane: pane, update))
  }

  /// True when the report may change what the target tab's go-tos are: the selection moved, the
  /// whole list changed, a tab came or went, or the selected tab's markers differ from the ones the
  /// links were found with. A retitle alone changes no link, so it does not count.
  private func paletteTargetTabMayHaveChanged(
    _ change: AppletTabChange, update: PaneTabUpdate, in tabs: AppletTabList
  ) -> Bool {
    guard paletteGoToLinks != nil else { return false }

    if change.selectionMoved || change.isWholeList { return true }

    let selected = tabs.selected

    if change.removed.contains(selected) || !change.inserted.isEmpty { return true }

    guard let named = update.changed.first(where: { $0.id == selected }) else { return false }

    return named.markers != paletteGoToOriginMarkers
  }

  /// Keeps the index's panes and their order in step with the tree. A pane that left takes its tabs
  /// and its recency entries with it. The work is linear in the panes, never in the tabs.
  func syncPaletteTree() {
    let panes = paneArea.tree.paneIDs
    let live = Set(panes)
    let gone = paletteIngested.keys.filter { !live.contains($0) }

    for pane in gone {
      paletteIngested[pane] = nil
      sendToPaletteWorker(.dropPane(pane))
    }

    if !gone.isEmpty {
      let left = Set(gone)

      tabRecency.removeAll { left.contains($0.pane) }
    }

    if panes != paletteSentOrder {
      paletteSentOrder = panes
      sendToPaletteWorker(.paneOrder(panes))
    }
  }

  /// Drops a tab the window found gone when the user chose it, from the index and from recency. The
  /// report that names the close finds nothing left to remove.
  func forgetPaletteTab(pane: NodeID, tab: AppletTabID) {
    let key = PaletteTabKey(pane: pane, tab: tab)

    tabRecency.removeAll { $0 == key }
    sendToPaletteWorker(.removeTab(key))
  }

  /// Reads a pane again after the index found a report it could not apply. A pane that is no longer
  /// here is dropped.
  private func rereadPalettePane(_ pane: NodeID) {
    guard let applet = paneArea.applet(for: pane) else {
      paletteIngested[pane] = nil

      return sendToPaletteWorker(.dropPane(pane))
    }

    ingestPaletteTabs(of: applet, in: pane)
  }

  // MARK: The worker

  /// Sends one message to the worker. Messages apply in the order they are sent, and the answers
  /// come back to the main actor in that order too.
  func sendToPaletteWorker(_ message: PaletteWorkerMessage) {
    let worker = paletteWorker
    let executor = paletteExecutor

    executor.toWorker { [weak self] in
      let replies = worker.handle(message)

      guard !replies.isEmpty else { return }

      executor.toMain { self?.applyPaletteReplies(replies) }
    }
  }

  /// Sends a fresh ranking request for the text and the chip in the field.
  ///
  /// The state a reply depends on is settled before the send. An injected executor answers inside
  /// the call, so a reply can land before this function returns.
  func sendPaletteQuery(target: NodeID) {
    let palette = contentController.commandPalette

    paletteGeneration += 1
    paletteChangedWhileRanking = false

    let generation = paletteGeneration

    palette.expectRows()
    paletteWorker.noteQuery(generation)
    armPaletteOverdueWake()

    sendToPaletteWorker(
      .query(
        PaletteQuery(
          generation: generation, text: palette.query, filter: palette.filter,
          appletTypes: appletTypes.map(PaletteAppletType.init),
          nonTab: paletteNonTabCandidates(target: target), recency: tabRecency, target: target,
          targetSelected: paneArea.applet(for: target)?.publishedTabs.selected,
          pageSize: palette.pageSize)))
  }

  /// Asks the worker to bring the rows on show up to date where they stand, or with
  /// `controllersOnly`, to drop only the rows of controller commands that are not live.
  func sendPaletteRefresh(target: NodeID, generation: Int, controllersOnly: Bool = false) {
    let palette = contentController.commandPalette

    sendToPaletteWorker(
      .refresh(
        PaletteRefresh(
          generation: generation,
          nonTab: controllersOnly
            ? paletteControllerCandidates(target: target)
            : paletteNonTabCandidates(target: target),
          target: target, targetSelected: paneArea.applet(for: target)?.publishedTabs.selected,
          held: palette.requestedRowCount, dropsEndedControllerRowsOnly: controllersOnly)))
  }

  /// Asks for more rows of the ranking on show.
  func fetchPaletteRows(offset: Int, count: Int) {
    guard let generation = paletteShownGeneration else { return }

    sendToPaletteWorker(.fetch(generation: generation, offset: offset, count: count))
  }

  /// Ends the palette's work: a late answer is dropped, a ranking not yet started is skipped, and
  /// the worker forgets the listing it froze, so a hidden palette ranks nothing.
  func endPaletteWork() {
    paletteGeneration += 1
    paletteShownGeneration = nil
    paletteChangedWhileRanking = false
    paletteGoToLinks = nil
    paletteGoToStale = false
    paletteGoToOriginMarkers = nil
    paletteWorker.noteQuery(paletteGeneration)
    contentController.commandPalette.reset()
    sendToPaletteWorker(.hide)
  }

  // MARK: The pending state

  /// Arms the one wake that shows the pending state. A burst of keystrokes shares it. When the wake
  /// fires while a newer ranking waits, it arms again for that one, so a reply is overdue only once
  /// its own query has waited the full delay.
  private func armPaletteOverdueWake() {
    guard !paletteOverdueArmed else { return }

    paletteOverdueArmed = true

    let armedFor = paletteGeneration

    palettePendingWake(Self.palettePendingDelay) { [weak self] in
      self?.paletteOverdueWakeFired(armedFor: armedFor)
    }
  }

  private func paletteOverdueWakeFired(armedFor generation: Int) {
    paletteOverdueArmed = false

    let palette = contentController.commandPalette

    guard isPaletteVisible, palette.isAwaitingRows else { return }

    if paletteGeneration == generation {
      palette.setPending(true)
    } else {
      armPaletteOverdueWake()
    }
  }

  // MARK: Answers

  func applyPaletteReplies(_ replies: [PaletteWorkerReply]) {
    for reply in replies { applyPaletteReply(reply) }
  }

  private func applyPaletteReply(_ reply: PaletteWorkerReply) {
    if case .reread(let pane) = reply { return rereadPalettePane(pane) }

    guard isPaletteVisible else { return }

    let palette = contentController.commandPalette

    switch reply {
    case .ranked(let generation, let rows, let total, let first):
      guard generation == paletteGeneration else { return }

      paletteShownGeneration = generation
      palette.setEntries(rows, total: total, firstChoice: first)

      if paletteChangedWhileRanking {
        paletteChangedWhileRanking = false
        updateCommandPaletteInPlace(rebuildingGoTos: false)
      }

    case .updated(let generation, let rows, let total):
      guard generation == paletteShownGeneration else { return }

      palette.updateEntriesInPlace(rows, total: total)

    case .page(let generation, let offset, let rows, let total):
      guard generation == paletteShownGeneration, palette.isFetchingRows,
        offset == palette.entries.count
      else { return }

      palette.appendEntries(rows, total: total)

    case .reread:
      break
    }
  }
}
