import AppletKit
import Foundation
import PaneModel
import Synchronization

/// One request for a fresh ranking. It carries everything the worker needs that the window alone
/// knows: the text, the chip, the commands as the window sees them now, and the recency lists.
struct PaletteQuery: Sendable {
  var generation: Int
  var text: String
  var filter: PaletteFilter?
  var appletTypes: [PaletteAppletType]

  /// Every candidate that is not a tab, ordered from 0. The worker places them after the tabs.
  var nonTab: [PaletteCandidate]
  var recency: [PaletteTabKey]
  var target: NodeID
  var targetSelected: AppletTabID?
  var pageSize: Int
}

/// A request to bring the rows of the listing on show up to date where they stand.
struct PaletteRefresh: Sendable {
  /// The listing the view shows. A refresh for any other listing is skipped, since a newer ranking
  /// is on its way with fresher rows.
  var generation: Int
  var nonTab: [PaletteCandidate]
  var target: NodeID
  var targetSelected: AppletTabID?

  /// How many rows the view holds or has asked for. The reply covers that many.
  var held: Int

  /// True when only a controller's command whose controller ended should leave. No other row
  /// changes, and `nonTab` then holds only the live controller commands.
  var dropsEndedControllerRowsOnly = false
}

enum PaletteWorkerMessage: Sendable {
  case ingest(pane: NodeID, meta: PaletteTabMeta, tabs: [AppletTab])
  case update(pane: NodeID, PaneTabUpdate)
  case dropPane(NodeID)
  case paneOrder([NodeID])
  case removeTab(PaletteTabKey)
  case query(PaletteQuery)
  case refresh(PaletteRefresh)
  case fetch(generation: Int, offset: Int, count: Int)
  case hide
}

enum PaletteWorkerReply: Sendable {
  /// The top rows of a fresh ranking. `firstChoice` is the entry Return would run, and the rows
  /// reach at least as far as it.
  case ranked(generation: Int, rows: [PaletteEntry], total: Int, firstChoice: PaletteEntryID?)

  /// The first rows of the listing on show, updated where they stand.
  case updated(generation: Int, rows: [PaletteEntry], total: Int)

  /// More rows of the listing on show, from `offset`.
  case page(generation: Int, offset: Int, rows: [PaletteEntry], total: Int)

  /// The index could not apply a report to this pane. The window reads the pane again.
  case reread(pane: NodeID)
}

/// What the worker has done, for a test to read. The counts say where the work ran, never how long
/// it took.
struct PaletteWorkerProbes: Sendable, Equatable {
  var ranks = 0
  var skippedRanks = 0
  var refreshes = 0
  var fetches = 0
  var ingests = 0
  var updates = 0
  var rereads = 0
  var neutralizations = 0
  var listingRows = 0
}

/// Ranks the palette's tabs and commands off the main thread.
///
/// It owns the tab index and the frozen listing of the query on show. One serial queue runs it, so
/// messages apply in the order the window sent them. An insert never lands after its own retitle,
/// and a remove never lands before its insert.
///
/// The list holds still. A query ranks afresh and freezes the result. A change the user did not
/// cause updates the frozen rows where they stand. It adds no row, removes no row, and moves none,
/// except that a controller's command whose controller ended leaves. A hidden palette has no
/// listing, so a change to the index ranks nothing.
final class PaletteRankWorker: Sendable {
  private struct Listing {
    var generation: Int
    var rows: [PaletteEntry]
    var positions: [PaletteEntryID: Int]
    var nonTabPositions: [Int]
    var currentPosition: Int?

    init(generation: Int, rows: [PaletteEntry]) {
      self.generation = generation
      self.rows = rows
      positions = [:]
      nonTabPositions = []
      currentPosition = nil
      reindex()
    }

    mutating func reindex() {
      positions = [:]
      positions.reserveCapacity(rows.count)
      nonTabPositions = []
      currentPosition = nil

      for (position, row) in rows.enumerated() {
        positions[row.id] = position

        if row.kind != .tab { nonTabPositions.append(position) }

        if row.isCurrent, row.kind == .tab { currentPosition = position }
      }
    }
  }

  private struct State {
    var index = PaletteTabIndex()
    var listing: Listing?
    var awaitingReread: Set<NodeID> = []
    var probes = PaletteWorkerProbes()
  }

  private let state = Mutex(State())
  private let newest = Mutex(0)

  /// Tells the worker the newest generation the window has sent, from the main thread. A query
  /// older than it is skipped unranked, so a burst of keystrokes ranks only the last.
  func noteQuery(_ generation: Int) {
    newest.withLock { $0 = max($0, generation) }
  }

  var probes: PaletteWorkerProbes {
    state.withLock { state in
      var probes = state.probes

      probes.neutralizations = state.index.neutralizations
      probes.listingRows = state.listing?.rows.count ?? 0

      return probes
    }
  }

  /// Applies one message and answers what the window must hear. It runs on the worker's queue.
  func handle(_ message: PaletteWorkerMessage) -> [PaletteWorkerReply] {
    switch message {
    case .query(let query):
      guard query.generation >= newest.withLock({ $0 }) else {
        state.withLock { $0.probes.skippedRanks += 1 }

        return []
      }

      return state.withLock { [rank(&$0, query)] }

    case .refresh(let request):
      return state.withLock { refresh(&$0, request).map { [$0] } ?? [] }

    case .fetch(let generation, let offset, let count):
      return state.withLock { fetch(&$0, generation: generation, offset: offset, count: count) }

    case .hide:
      state.withLock { $0.listing = nil }

      return []

    case .ingest(let pane, let meta, let tabs):
      return state.withLock { state in
        state.probes.ingests += 1
        state.awaitingReread.remove(pane)
        state.index.ingest(pane: pane, meta: meta, tabs: tabs)
        refreshRows(&state, pane: pane, touched: state.index.tabIDs(in: pane))

        return []
      }

    case .update(let pane, let update):
      return state.withLock { state in
        guard !state.awaitingReread.contains(pane) else { return [] }

        state.probes.updates += 1

        var touched: [AppletTabID] = []

        switch state.index.apply(update, to: pane, touched: &touched) {
        case .applied:
          refreshRows(&state, pane: pane, touched: touched)

          return []

        case .needsReread:
          state.awaitingReread.insert(pane)
          state.probes.rereads += 1
          refreshRows(&state, pane: pane, touched: touched)

          return [.reread(pane: pane)]
        }
      }

    case .dropPane(let pane):
      state.withLock { state in
        state.awaitingReread.remove(pane)
        state.index.drop(pane: pane)
      }

      return []

    case .paneOrder(let order):
      state.withLock { $0.index.setOrder(order) }

      return []

    case .removeTab(let key):
      state.withLock { $0.index.removeTab(key) }

      return []
    }
  }

  private func rank(_ state: inout State, _ query: PaletteQuery) -> PaletteWorkerReply {
    state.probes.ranks += 1

    var candidates = state.index.candidates(
      recency: query.recency, target: query.target, targetSelected: query.targetSelected)

    let tabCount = candidates.count

    candidates += query.nonTab.map { candidate in
      var placed = candidate

      placed.order += tabCount

      return placed
    }

    let rows = PaletteListing.entries(
      candidates, query: query.text, filter: query.filter, appletTypes: query.appletTypes)

    let listing = Listing(generation: query.generation, rows: rows)
    let first = PaletteListing.firstChoice(in: rows, emptyQuery: PaletteRanking.isEmpty(query.text))
    let reach = first.flatMap { listing.positions[$0] }.map { $0 + 1 } ?? 0

    state.listing = listing

    return .ranked(
      generation: query.generation, rows: Array(rows.prefix(max(query.pageSize, reach))),
      total: rows.count, firstChoice: first)
  }

  private func refresh(_ state: inout State, _ request: PaletteRefresh) -> PaletteWorkerReply? {
    guard var listing = state.listing, listing.generation == request.generation else { return nil }

    state.probes.refreshes += 1
    state.listing = nil

    defer { state.listing = listing }

    let fresh = Dictionary(
      request.nonTab.map { ($0.entry.id, $0.entry) }, uniquingKeysWith: { first, _ in first })

    var droppedController = false

    for position in listing.nonTabPositions {
      let id = listing.rows[position].id

      if request.dropsEndedControllerRowsOnly {
        if listing.rows[position].kind == .controller, fresh[id] == nil { droppedController = true }
      } else if let entry = fresh[id] {
        listing.rows[position] = entry
      } else if listing.rows[position].kind == .controller {
        droppedController = true
      }
    }

    if request.dropsEndedControllerRowsOnly, !droppedController { return nil }

    if droppedController {
      listing.rows.removeAll { $0.kind == .controller && fresh[$0.id] == nil }
      listing.reindex()
    }

    if !request.dropsEndedControllerRowsOnly {
      if let old = listing.currentPosition { listing.rows[old].isCurrent = false }

      listing.currentPosition = nil

      if let selected = request.targetSelected,
        let position = listing.positions[.tab(pane: request.target, tab: selected)]
      {
        listing.rows[position].isCurrent = true
        listing.currentPosition = position
      }
    }

    return .updated(
      generation: listing.generation, rows: Array(listing.rows.prefix(request.held)),
      total: listing.rows.count)
  }

  private func fetch(_ state: inout State, generation: Int, offset: Int, count: Int)
    -> [PaletteWorkerReply]
  {
    guard let listing = state.listing, listing.generation == generation else { return [] }

    state.probes.fetches += 1

    let total = listing.rows.count
    let start = min(max(offset, 0), total)
    let end = count >= total - start ? total : start + count

    return [
      .page(
        generation: generation, offset: start, rows: Array(listing.rows[start..<end]), total: total)
    ]
  }

  /// Writes the index's current entry into each frozen row for `touched`. A tab that is not in the
  /// listing is not added, and a row whose tab left the index keeps its last entry, so choosing it
  /// says it has closed.
  private func refreshRows(_ state: inout State, pane: NodeID, touched: [AppletTabID]) {
    guard var listing = state.listing else { return }

    state.listing = nil

    defer { state.listing = listing }

    for id in touched {
      guard let position = listing.positions[.tab(pane: pane, tab: id)],
        var entry = state.index.entry(pane: pane, tab: id)
      else { continue }

      entry.isCurrent = listing.rows[position].isCurrent
      listing.rows[position] = entry
    }
  }
}
