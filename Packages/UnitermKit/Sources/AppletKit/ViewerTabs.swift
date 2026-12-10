import Foundation

/// A tab a viewer keeps in a `ViewerTabs` list. The entry is what the host reads, and the ID names
/// the tab to every caller.
@MainActor
public protocol ViewerTab: AnyObject {
  var id: AppletTabID { get }
  var entry: AppletTabEntry { get }
}

/// The ordered tabs of one viewer, with the store that publishes them and the selection.
///
/// It is the one writer of the tab storage, the store, the ID map, and the selection. A viewer calls
/// `splice` for every insert, remove, and move of the selection. Nothing calls out between the
/// first write and the last, so no reader sees the storage and the store disagree. What the viewer
/// does after a splice, such as pruning owners or moving a revision, it does itself.
@MainActor
public final class ViewerTabs<Tab: ViewerTab> {
  /// Where `selectTab(number:)` sends this number. It selects the last tab, as the terminal does.
  public static var lastTabNumber: Int { 9 }

  public let store: AppletTabStore
  public private(set) var tabs: [Tab]
  public private(set) var byID: [AppletTabID: Tab]

  /// A list that starts with `tabs`, with the one at `selected` selected. `tabs` holds a tab and
  /// `selected` names one of them.
  public init(tabs: [Tab], selected: Int) {
    precondition(tabs.indices.contains(selected), "a viewer selects one of its tabs")

    self.tabs = tabs
    byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
    store = AppletTabStore(entries: tabs.map(\.entry), selected: tabs[selected].id)
  }

  public var count: Int { tabs.count }

  /// The selected tab.
  public var selected: Tab {
    guard let tab = byID[store.selected] else { preconditionFailure("no tab is selected") }

    return tab
  }

  public var selectedPosition: Int { selected.entry.position }

  /// Removes the tabs at `indexes`, ascending, inserts `new` at `position` counted from the tabs
  /// that stay, and selects `next`. `next` is a tab that stays or one of `new`.
  public func splice(
    removing indexes: [Int] = [], inserting new: [Tab] = [], at position: Int = 0,
    selecting next: Tab
  ) {
    var removed: [Tab] = []

    for index in indexes.reversed() { removed.append(tabs.remove(at: index)) }

    tabs.insert(contentsOf: new, at: position)

    store.remove(at: indexes)
    store.insert(new.map(\.entry), at: position)

    for tab in removed { byID[tab.id] = nil }

    for tab in new { byID[tab.id] = tab }

    store.selected = next.id
  }

  /// The tab that is selected once the tabs in `leaving` are gone. A selected tab that leaves hands
  /// the selection to the next tab that stays, or the nearest one before it. The list must keep
  /// at least one tab.
  public func successor(leaving: Set<AppletTabID>) -> Tab {
    guard leaving.contains(store.selected) else { return selected }

    var candidate = selectedPosition + 1

    while candidate < tabs.count, leaving.contains(tabs[candidate].id) { candidate += 1 }

    if candidate >= tabs.count {
      candidate = selectedPosition - 1

      while candidate >= 0, leaving.contains(tabs[candidate].id) { candidate -= 1 }
    }

    return tabs[candidate]
  }

  /// The tab numbered `number`, counting from 1. Number 9 is the last tab, as the terminal's tabs
  /// do. A number with no tab answers nil.
  public func tab(number: Int) -> Tab? {
    let index = number == Self.lastTabNumber ? tabs.count - 1 : number - 1

    return tabs.indices.contains(index) ? tabs[index] : nil
  }

  /// The tab `step` places from the selected one, wrapping at the ends. A list of one tab answers
  /// nil.
  public func tab(stepping step: Int) -> Tab? {
    guard tabs.count > 1 else { return nil }

    return tabs[(selectedPosition + step + tabs.count) % tabs.count]
  }
}
