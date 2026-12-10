import AppletKit
import PaneModel

/// What the index needs of a pane's applet type. It comes from the type's declaration, never from
/// the applet, so a program cannot set it.
struct PaletteTabMeta: Sendable, Equatable {
  var typeID: String
  var appletName: String?
  var symbolName: String?
}

/// Every tab of the window, as the palette lists it, kept for the window's life.
///
/// The index is a plain value. The worker that owns it is the only reader and writer, so it has no
/// lock and no queue of its own. It is keyed by pane and tab ID and reads no applet type, so it
/// takes any applet's reports: a by-ID change, a remove and an insert in one value, or the whole
/// list.
///
/// A tab's row text is neutralized once, when the tab arrives or changes, so a keystroke ranks text
/// that is ready. The index never reads an applet. It sees only what the window sent.
struct PaletteTabIndex: Sendable {
  /// What applying a report says about the index afterwards.
  enum Outcome: Equatable {
    case applied

    /// The report cannot be applied to what the index holds, so the pane must be read again. The
    /// pane is unknown, a named tab is missing, an insert lies out of range, or the counts differ.
    case needsReread
  }

  private struct Pane: Sendable {
    var meta: PaletteTabMeta
    var ids: [AppletTabID] = []
    var entries: [AppletTabID: PaletteEntry] = [:]
  }

  private var panes: [NodeID: Pane] = [:]

  /// Panes in tree order.
  private(set) var order: [NodeID] = []

  /// How many tab texts were neutralized. A test reads it to show where the work ran.
  private(set) var neutralizations = 0

  var paneCount: Int { panes.count }

  var tabCount: Int { panes.values.reduce(0) { $0 + $1.ids.count } }

  func holds(_ pane: NodeID) -> Bool { panes[pane] != nil }

  func count(in pane: NodeID) -> Int? { panes[pane]?.ids.count }

  func tabIDs(in pane: NodeID) -> [AppletTabID] { panes[pane]?.ids ?? [] }

  func entry(pane: NodeID, tab: AppletTabID) -> PaletteEntry? { panes[pane]?.entries[tab] }

  func contains(_ key: PaletteTabKey) -> Bool { panes[key.pane]?.entries[key.tab] != nil }

  /// Makes the pane hold exactly `tabs`, in order. An applet swap, a first read, and a re-read all
  /// come here, so the tabs the pane held before are gone.
  mutating func ingest(pane: NodeID, meta: PaletteTabMeta, tabs: [AppletTab]) {
    var next = Pane(meta: meta)

    next.ids.reserveCapacity(tabs.count)
    next.entries.reserveCapacity(tabs.count)

    for tab in tabs {
      guard next.entries[tab.id] == nil else { continue }

      next.ids.append(tab.id)
      next.entries[tab.id] = makeEntry(pane: pane, meta: meta, tab: tab)
    }

    panes[pane] = next
  }

  mutating func drop(pane: NodeID) {
    panes[pane] = nil
    order.removeAll { $0 == pane }
  }

  mutating func setOrder(_ order: [NodeID]) {
    self.order = order
  }

  /// Drops one tab, as when the window finds a chosen tab gone. The report that names the close
  /// follows, and finds nothing to remove.
  mutating func removeTab(_ key: PaletteTabKey) {
    guard var pane = panes.removeValue(forKey: key.pane) else { return }

    defer { panes[key.pane] = pane }

    guard pane.entries.removeValue(forKey: key.tab) != nil else { return }

    pane.ids.removeAll { $0 == key.tab }
  }

  /// Applies one report in the order the report defines: the removes, then the inserts by position,
  /// then the changes by ID. `touched` collects the IDs whose entries were written, so a listing
  /// that holds those rows can update them where they stand.
  mutating func apply(
    _ update: PaneTabUpdate, to pane: NodeID, touched: inout [AppletTabID]
  ) -> Outcome {
    guard var held = panes.removeValue(forKey: pane) else { return .needsReread }

    // The pane leaves the dictionary while it is edited, so its arrays have one owner and an edit
    // never copies them.
    defer { panes[pane] = held }

    if let whole = update.whole {
      var ids: [AppletTabID] = []
      var entries: [AppletTabID: PaletteEntry] = [:]

      ids.reserveCapacity(whole.count)
      entries.reserveCapacity(whole.count)

      for tab in whole where entries[tab.id] == nil {
        ids.append(tab.id)
        entries[tab.id] = makeEntry(pane: pane, meta: held.meta, tab: tab)
      }

      touched.append(contentsOf: ids)
      held.ids = ids
      held.entries = entries

      return ids.count == update.count ? .applied : .needsReread
    }

    if !update.removed.isEmpty {
      for id in update.removed { held.entries[id] = nil }

      held.ids.removeAll { update.removed.contains($0) }
    }

    for inserted in update.inserted {
      guard (0...held.ids.count).contains(inserted.position) else { return .needsReread }

      let id = inserted.tab.id

      if held.entries[id] != nil { held.ids.removeAll { $0 == id } }

      held.ids.insert(id, at: min(inserted.position, held.ids.count))
      held.entries[id] = makeEntry(pane: pane, meta: held.meta, tab: inserted.tab)
      touched.append(id)
    }

    for tab in update.changed {
      guard held.entries[tab.id] != nil else { return .needsReread }

      held.entries[tab.id] = makeEntry(pane: pane, meta: held.meta, tab: tab)
      touched.append(tab.id)
    }

    return held.ids.count == update.count && held.entries.count == update.count
      ? .applied : .needsReread
  }

  /// Every tab, in tree order, as candidates. `recency` holds the tab keys that took focus, newest
  /// first. A key the index no longer holds is skipped, so the rank counts only live tabs.
  func candidates(
    recency: [PaletteTabKey], target: NodeID, targetSelected: AppletTabID?
  ) -> [PaletteCandidate] {
    var ranks: [PaletteTabKey: Int] = [:]

    for key in recency where contains(key) { ranks[key] = ranks.count }

    var result: [PaletteCandidate] = []

    result.reserveCapacity(tabCount)

    for pane in order {
      guard let held = panes[pane] else { continue }

      for id in held.ids {
        guard var entry = held.entries[id] else { continue }

        entry.isCurrent = pane == target && id == targetSelected

        result.append(
          PaletteCandidate(
            entry: entry, recencyRank: ranks[PaletteTabKey(pane: pane, tab: id)],
            order: result.count))
      }
    }

    return result
  }

  private mutating func makeEntry(pane: NodeID, meta: PaletteTabMeta, tab: AppletTab)
    -> PaletteEntry
  {
    neutralizations += 1

    let title = PaletteText.neutralized(tab.title)
    let detail = PaletteText.neutralized(joining: tab.details)

    return PaletteEntry(
      id: .tab(pane: pane, tab: tab.id), kind: .tab, title: title.isEmpty ? "Untitled" : title,
      appletName: meta.appletName, symbolName: meta.symbolName, appletTypeID: meta.typeID,
      detail: detail.isEmpty ? nil : detail, isEnabled: true)
  }
}
