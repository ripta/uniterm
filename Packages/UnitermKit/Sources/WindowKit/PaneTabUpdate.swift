import AppletKit
import Foundation

/// What a tab report says, with the values the window read back for the tabs it names.
///
/// The published list stays the only source of a tab's text. The reader asks it for each named tab
/// by ID or by position, and for nothing else, so its cost follows the change and not the pane. The
/// whole list is read only when the change names it.
struct PaneTabUpdate: Sendable, Equatable {
  struct Inserted: Sendable, Equatable {
    let position: Int
    let tab: AppletTab
  }

  /// IDs the pane dropped. An ID that came back at another place is also in `inserted`.
  let removed: Set<AppletTabID>
  let inserted: [Inserted]
  let changed: [AppletTab]

  /// Every tab, in order. Set only when the change names the whole list.
  let whole: [AppletTab]?

  /// The selected tab, and how many tabs the pane holds. The index checks its own count against it.
  let selected: AppletTabID
  let count: Int

  /// Reads the tabs `change` names from `list`. A tab the list no longer holds is skipped, since a
  /// later report names its removal.
  @MainActor
  static func read(_ change: AppletTabChange, from list: AppletTabList) -> PaneTabUpdate {
    if change.isWholeList {
      return PaneTabUpdate(
        removed: [], inserted: [], changed: [], whole: list.all, selected: list.selected,
        count: list.count)
    }

    var inserted: [Inserted] = []

    for range in change.inserted {
      for position in range {
        if let tab = list[position] { inserted.append(Inserted(position: position, tab: tab)) }
      }
    }

    let changed = change.changed.compactMap { list.tab(for: $0) }

    return PaneTabUpdate(
      removed: change.removed, inserted: inserted, changed: changed, whole: nil,
      selected: list.selected, count: list.count)
  }
}
