import Foundation

/// Names one tab of an applet for as long as the process runs.
///
/// An ID is never reused. It pairs a random number picked once per launch with a counter that only
/// grows, so an ID from an earlier launch never names a tab of this one. IDs are not saved. A
/// restored tab gets a new ID, and an old ID resolves to nothing.
public struct AppletTabID: Hashable, Sendable, CustomStringConvertible {
  public let epoch: UInt64
  public let serial: UInt64

  public init(epoch: UInt64, serial: UInt64) {
    self.epoch = epoch
    self.serial = serial
  }

  public var description: String { "\(String(epoch, radix: 16))-\(serial)" }

  /// The next ID of this launch.
  @MainActor
  public static func make() -> AppletTabID {
    shared.next()
  }

  @MainActor private static var shared = AppletTabIDSource(epoch: .random(in: .min ... .max))
}

/// Hands out IDs under one epoch. Tests use their own source to stand for a second launch.
public struct AppletTabIDSource: Sendable {
  public let epoch: UInt64
  private var counter: UInt64 = 0

  public init(epoch: UInt64) {
    self.epoch = epoch
  }

  public mutating func next() -> AppletTabID {
    counter += 1
    return AppletTabID(epoch: epoch, serial: counter)
  }
}

/// What an applet tells the host about one of its tabs.
public struct AppletTab: Sendable, Equatable, Identifiable {
  public var id: AppletTabID

  /// The tab's name. A program may set it, so the host treats it as untrusted text.
  public var title: String

  /// Extra text the tab is found by, such as a working directory. Also untrusted text.
  public var details: [String]

  /// What the tab shows beside its title: at most one marker of each kind. A tab without markers
  /// draws as a plain tab.
  public var markers: AppletMarkerSet

  public init(
    id: AppletTabID, title: String, details: [String] = [], markers: AppletMarkerSet = .init()
  ) {
    self.id = id
    self.title = title
    self.details = details
    self.markers = markers
  }
}

/// One tab's published facts: its ID, its cleaned title, its markers, and where it sits.
///
/// The applet owns one entry per tab and changes it in place when the tab's own inputs change.
/// An update that really differs is noted in the entry's store, which journals it for the host.
///
/// The position is written only by the store, in the one pass that follows an insert or a remove.
///
/// The accessibility element for the tab hangs on the entry, so it is the same object for as long
/// as the tab lives.
@MainActor
public final class AppletTabEntry {
  public let id: AppletTabID
  public private(set) var title: String
  public private(set) var markers: AppletMarkerSet
  public fileprivate(set) var position: Int

  /// The store that holds this entry, or nil before it joins one and after it leaves. Weak, since
  /// the store owns its entries.
  fileprivate weak var store: AppletTabStore?

  /// Built on the first accessibility query that reaches the tab, and released with the entry.
  var element: AppletTabElement?

  public init(id: AppletTabID, title: String, markers: AppletMarkerSet = .init(), position: Int = 0)
  {
    self.id = id
    self.title = title
    self.markers = markers
    self.position = position
  }

  /// Sets the title and markers. True when either differed.
  @discardableResult
  public func update(title: String, markers: AppletMarkerSet) -> Bool {
    guard title != self.title || markers != self.markers else { return false }

    let old = self.markers

    self.title = title
    self.markers = markers

    store?.noteUpdated(self, markersWere: old)

    return true
  }
}

/// The entries of one applet's tabs, in order, with a map from ID to entry.
///
/// The store is the only writer of the entries' positions. An insert or a remove rewrites the
/// positions after the change point and nothing else.
///
/// The store also journals what happens to its entries, so the applet's report to the host names
/// what changed. The journal records the store's own writes: an insert, a remove, an entry update
/// that really differs, and a selection that moved. Details and pane-level events are not store
/// writes, so the applet marks them with `markChanged` and `markWholeList`. The journal calls
/// nothing, so nothing fires partway through a pass, and the store stays the one writer. The applet
/// drains it with `takeChange` after the writes of one event finish. The journal starts empty, so
/// writes at construction are never reported. A drain runs whether or not a host is set.
@MainActor
public final class AppletTabStore {
  public private(set) var entries: [AppletTabEntry]
  private var byID: [AppletTabID: AppletTabEntry]

  /// What happened since the last `takeChange`. An ID in `removed` was held at the last drain. An
  /// ID in `inserted` was not, or came back after leaving. A tab inserted and then removed before
  /// a drain is in neither. A tab inserted and then changed is in `inserted` only.
  private struct Journal {
    var removed: Set<AppletTabID> = []
    var inserted: Set<AppletTabID> = []
    var changed: Set<AppletTabID> = []
    var wholeList = false

    mutating func insert(_ id: AppletTabID) {
      inserted.insert(id)
      changed.remove(id)
    }

    mutating func remove(_ id: AppletTabID) {
      changed.remove(id)

      if inserted.remove(id) == nil { removed.insert(id) }
    }

    mutating func change(_ id: AppletTabID) {
      if !inserted.contains(id) { changed.insert(id) }
    }
  }

  private var journal = Journal()

  /// The tabs whose authority marker names each grant. The store keeps it at each of its own
  /// writes: an insert, a remove, and an entry update whose marker differs. So a reader that wants
  /// one grant's tabs reads those tabs and never walks the rest.
  private var byAuthority: [AppletCaller: Set<AppletTabID>] = [:]

  /// The selected ID as of the last drain.
  private var reportedSelection: AppletTabID

  /// The selected tab's ID. It names an entry of the store, or the first when it names none.
  public var selected: AppletTabID

  /// Extra text for a tab, such as a working directory, read when a reader asks for one tab.
  public var details: (AppletTabID) -> [String] = { _ in [] }

  /// How many entry positions the store has written since it was made.
  package private(set) var positionWrites = 0

  /// How many entries readers have fetched since the store was made, counting each entry of a walk.
  /// A test reads it to show a read by ID touches a constant number of entries.
  package fileprivate(set) var entryReads = 0

  public init(entries: [AppletTabEntry], selected: AppletTabID? = nil) {
    precondition(!entries.isEmpty, "a tab store holds at least one tab")

    let map = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

    self.entries = entries
    self.byID = map
    let chosen = selected.flatMap { map[$0] != nil ? $0 : nil } ?? entries[0].id

    self.selected = chosen
    self.reportedSelection = chosen

    for (position, entry) in entries.enumerated() {
      entry.position = position
      entry.store = self
      index(entry.id, under: entry.markers)
    }
  }

  public var count: Int { entries.count }

  public func entry(for id: AppletTabID) -> AppletTabEntry? {
    entryReads += 1

    return byID[id]
  }

  /// Notes that the entry for `id` changed in a way the entry does not see, such as its details.
  /// An ID the store does not hold is ignored.
  public func markChanged(_ id: AppletTabID) {
    noteChanged(id)
  }

  /// Notes that any tab may differ, for an event that touches every tab. The next drain is
  /// the whole list.
  public func markWholeList() {
    journal.wholeList = true
  }

  fileprivate func noteChanged(_ id: AppletTabID) {
    guard byID[id] != nil else { return }

    journal.change(id)
  }

  fileprivate func noteUpdated(_ entry: AppletTabEntry, markersWere old: AppletMarkerSet) {
    guard byID[entry.id] === entry else { return }

    if old[.authority]?.owners != entry.markers[.authority]?.owners {
      unindex(entry.id, under: old)
      index(entry.id, under: entry.markers)
    }

    journal.change(entry.id)
  }

  private func index(_ id: AppletTabID, under markers: AppletMarkerSet) {
    for owner in markers[.authority]?.owners ?? [] { byAuthority[owner, default: []].insert(id) }
  }

  private func unindex(_ id: AppletTabID, under markers: AppletMarkerSet) {
    for owner in markers[.authority]?.owners ?? [] {
      byAuthority[owner]?.remove(id)

      if byAuthority[owner]?.isEmpty == true { byAuthority[owner] = nil }
    }
  }

  /// The entries whose authority marker names `owner`, in tab order. It reads those entries and no
  /// others, so its cost follows the tabs the grant can act on and not the tab count.
  public func entries(withAuthorityOf owner: AppletCaller) -> [AppletTabEntry] {
    guard let ids = byAuthority[owner] else { return [] }

    entryReads += ids.count

    return ids.compactMap { byID[$0] }.sorted { $0.position < $1.position }
  }

  /// Whether `takeChange` would return a change that names something.
  public var hasPendingChange: Bool {
    selected != reportedSelection || journal.wholeList || !journal.removed.isEmpty
      || !journal.inserted.isEmpty || !journal.changed.isEmpty
  }

  /// What changed since the last call, as the host reads it. Empties the journal. Call it after the
  /// writes of one event are finished, so the positions it reads are final.
  public func takeChange() -> AppletTabChange {
    let moved = selected != reportedSelection
    let taken = journal

    reportedSelection = selected
    journal = Journal()

    if taken.wholeList { return .all }

    let positions = taken.inserted.compactMap { byID[$0]?.position }.sorted()
    var ranges: [Range<Int>] = []

    for position in positions {
      if let last = ranges.last, last.upperBound == position {
        ranges[ranges.count - 1] = last.lowerBound..<(position + 1)
      } else {
        ranges.append(position..<(position + 1))
      }
    }

    return AppletTabChange(
      removed: taken.removed, inserted: ranges, changed: taken.changed, selectionMoved: moved)
  }

  /// Inserts `new` so the first of them sits at `position`, and rewrites the positions after it.
  public func insert(_ new: [AppletTabEntry], at position: Int) {
    guard !new.isEmpty else { return }

    entries.insert(contentsOf: new, at: position)

    for entry in new {
      byID[entry.id] = entry
      entry.store = self
      index(entry.id, under: entry.markers)
      journal.insert(entry.id)
    }

    renumber(from: position)
  }

  /// Removes the entries at `positions`, ascending, and rewrites the positions after the first.
  public func remove(at positions: [Int]) {
    guard let first = positions.first else { return }

    if positions.count == 1 {
      forget(entries[first])
      entries.remove(at: first)
    } else {
      let dropped = Set(positions)
      var kept: [AppletTabEntry] = []

      kept.reserveCapacity(entries.count - dropped.count)

      for (position, entry) in entries.enumerated() {
        if dropped.contains(position) {
          forget(entry)
        } else {
          kept.append(entry)
        }
      }

      entries = kept
    }

    renumber(from: first)
  }

  /// Makes the store hold the entries for `ids`, in that order, and no others. An entry the store
  /// already holds stays the same object, so the accessibility element hung on it survives. A new
  /// ID gets the entry `make` builds. Only the positions from the first change onward are written.
  public func reconcile(ids: [AppletTabID], make: (AppletTabID) -> AppletTabEntry) {
    precondition(!ids.isEmpty, "a tab store holds at least one tab")
    precondition(Set(ids).count == ids.count, "a tab store holds each tab ID once")

    let current = entries.map(\.id)

    guard current != ids else { return }

    var firstChange = 0

    while firstChange < min(current.count, ids.count), current[firstChange] == ids[firstChange] {
      firstChange += 1
    }

    let wanted = Set(ids)
    var next: [AppletTabEntry] = []

    next.reserveCapacity(ids.count)

    let reordered = current.filter(wanted.contains) != ids.filter { byID[$0] != nil }

    for id in ids {
      if let held = byID[id] {
        next.append(held)
      } else {
        let made = make(id)

        byID[id] = made
        made.store = self
        index(id, under: made.markers)
        journal.insert(id)
        next.append(made)
      }
    }

    for entry in entries where !wanted.contains(entry.id) { forget(entry) }

    if reordered { journal.wholeList = true }

    entries = next
    renumber(from: firstChange)
  }

  private func forget(_ entry: AppletTabEntry) {
    byID[entry.id] = nil
    entry.store = nil
    unindex(entry.id, under: entry.markers)
    journal.remove(entry.id)
  }

  private func renumber(from start: Int) {
    var position = start

    while position < entries.count {
      entries[position].position = position
      positionWrites += 1
      position += 1
    }
  }
}

/// A frozen copy of an applet's tabs. It is a value, so it can cross an await or leave the main
/// actor, and two of them compare. The live list never compares, since it follows the applet.
public struct AppletTabSnapshot: Sendable, Equatable {
  public let first: AppletTab
  public let rest: [AppletTab]

  /// The selected tab's ID. It names a tab of this snapshot.
  public let selected: AppletTabID

  /// `selected` that names no tab of the snapshot falls back to the first tab.
  public init(first: AppletTab, rest: [AppletTab] = [], selected: AppletTabID? = nil) {
    self.first = first
    self.rest = rest

    if let selected, ([first] + rest).contains(where: { $0.id == selected }) {
      self.selected = selected
    } else {
      self.selected = first.id
    }
  }

  public var all: [AppletTab] { [first] + rest }

  public var showsBar: Bool { 1 + rest.count >= 2 }

  public var paneLevelTab: AppletTab? { showsBar ? nil : first }

  public func contains(_ id: AppletTabID) -> Bool {
    all.contains { $0.id == id }
  }
}

/// The tabs an applet publishes. It always holds at least one tab while its applet lives, so an
/// applet cannot be left out of the palette. An applet with nothing to switch between publishes
/// one tab that stands for its whole session.
///
/// A list is a read-through view. An applet with many tabs hands out a view of its own store, so a
/// read reflects the applet now and no list is rebuilt per change. A reader that needs a fixed copy
/// takes `snapshot()`. A view whose applet is gone holds no tabs: its count is 0 and its lookups
/// answer nil.
@MainActor
public struct AppletTabList {
  private enum Backing {
    case owned(AppletTabStore)
    case following(Weak)
  }

  private final class Weak {
    weak var store: AppletTabStore?

    init(_ store: AppletTabStore) { self.store = store }
  }

  private let backing: Backing

  /// A list that holds its tabs itself, for an applet with one tab or a fixed few.
  public init(first: AppletTab, rest: [AppletTab] = [], selected: AppletTabID? = nil) {
    let tabs = [first] + rest
    let store = AppletTabStore(
      entries: tabs.map { AppletTabEntry(id: $0.id, title: $0.title, markers: $0.markers) },
      selected: selected)
    let details = Dictionary(
      tabs.map { ($0.id, $0.details) }, uniquingKeysWith: { first, _ in first })

    store.details = { details[$0] ?? [] }
    backing = .owned(store)
  }

  /// A view that follows `store`. It does not keep the store alive.
  public init(following store: AppletTabStore) {
    backing = .following(Weak(store))
  }

  var store: AppletTabStore? {
    switch backing {
    case .owned(let store): store
    case .following(let weak): weak.store
    }
  }

  /// The ID that stands in for a tab when the applet is gone.
  private static let gone = AppletTab(id: AppletTabID(epoch: 0, serial: 0), title: "")

  public var count: Int { store?.count ?? 0 }

  public var selected: AppletTabID { store?.selected ?? Self.gone.id }

  /// The selected tab's position, or nil when the applet is gone.
  public var selectedPosition: Int? { store?.entry(for: selected)?.position }

  public subscript(position: Int) -> AppletTab? {
    guard let store, store.entries.indices.contains(position) else { return nil }

    store.entryReads += 1

    return value(of: store.entries[position], in: store)
  }

  public func entry(at position: Int) -> AppletTabEntry? {
    guard let store, store.entries.indices.contains(position) else { return nil }

    store.entryReads += 1

    return store.entries[position]
  }

  public func entry(for id: AppletTabID) -> AppletTabEntry? { store?.entry(for: id) }

  public func contains(_ id: AppletTabID) -> Bool { entry(for: id) != nil }

  public func position(of id: AppletTabID) -> Int? { entry(for: id)?.position }

  public func title(of id: AppletTabID) -> String? { entry(for: id)?.title }

  public func details(of id: AppletTabID) -> [String]? {
    guard let store, store.entry(for: id) != nil else { return nil }

    return store.details(id)
  }

  /// The IDs of the tabs whose authority marker names `owner`, in tab order. It reads those tabs
  /// and no others.
  public func ids(withAuthorityOf owner: AppletCaller) -> [AppletTabID] {
    store?.entries(withAuthorityOf: owner).map(\.id) ?? []
  }

  public func tab(for id: AppletTabID) -> AppletTab? {
    guard let store, let entry = store.entry(for: id) else { return nil }

    return value(of: entry, in: store)
  }

  private func value(of entry: AppletTabEntry, in store: AppletTabStore) -> AppletTab {
    AppletTab(
      id: entry.id, title: entry.title, details: store.details(entry.id), markers: entry.markers)
  }

  /// The first tab. A list whose applet is gone answers an empty placeholder.
  public var first: AppletTab { self[0] ?? Self.gone }

  /// Every tab after the first, copied. A reader that walks every tab pays for the copy.
  public var rest: [AppletTab] { Array(all.dropFirst()) }

  /// Every tab, copied. A reader that walks every tab pays for the copy.
  public var all: [AppletTab] {
    guard let store else { return [] }

    store.entryReads += store.entries.count

    return store.entries.map { value(of: $0, in: store) }
  }

  public func snapshot() -> AppletTabSnapshot {
    let tabs = all

    guard let first = tabs.first else { return AppletTabSnapshot(first: Self.gone) }

    return AppletTabSnapshot(first: first, rest: Array(tabs.dropFirst()), selected: selected)
  }

  /// True when a tab bar shows for this many tabs. Every applet with a bar follows it, and the host
  /// reads it to know whether the pane's one tab shows its markers at the pane level.
  public static func barShows(forTabCount count: Int) -> Bool {
    count >= 2
  }

  /// True when the applet's tab bar shows.
  public var showsBar: Bool { Self.barShows(forTabCount: count) }

  /// The tab that stands for the pane when no bar shows. Nil while a bar shows.
  public var paneLevelTab: AppletTab? { showsBar ? nil : first }
}
