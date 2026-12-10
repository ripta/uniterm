import AppletKit
import Foundation

/// The terminal's tabs in order, with the map from ID to tab, held as one value.
///
/// The list and the map change together, in one `splice`, so no write can leave one without the
/// other. The applet holds the table in one stored property, so every write also reaches that
/// property's observer, which moves the saved-state revision. The map is the only one in the
/// terminal. A lookup by ID costs a hash and never a scan.
@MainActor
struct TerminalTabTable {
  private(set) var list: [TerminalApplet.Tab]
  private(set) var byID: [AppletTabID: TerminalApplet.Tab]

  init(_ tabs: [TerminalApplet.Tab]) {
    list = tabs
    byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
  }

  /// Removes the tabs at `indexes`, ascending, then inserts `new` so the first sits at `position`,
  /// which counts from the tabs that stay. Returns the tabs removed, in order.
  @discardableResult
  mutating func splice(
    removing indexes: [Int] = [], inserting new: [TerminalApplet.Tab] = [], at position: Int = 0
  ) -> [TerminalApplet.Tab] {
    var removed: [TerminalApplet.Tab] = []

    if indexes.count == 1 {
      removed = [list.remove(at: indexes[0])]
    } else if !indexes.isEmpty {
      let dropped = Set(indexes)
      var kept: [TerminalApplet.Tab] = []

      kept.reserveCapacity(list.count - dropped.count)

      for (index, tab) in list.enumerated() {
        if dropped.contains(index) {
          removed.append(tab)
        } else {
          kept.append(tab)
        }
      }

      list = kept
    }

    for tab in removed { byID[tab.id] = nil }

    if !new.isEmpty { list.insert(contentsOf: new, at: position) }

    for tab in new { byID[tab.id] = tab }

    return removed
  }
}
