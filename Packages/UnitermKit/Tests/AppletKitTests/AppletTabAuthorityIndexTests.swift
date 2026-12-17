import AppletKit
import XCTest

/// The store's index of the tabs each grant can act on. A reader asks it for one grant's tabs, so
/// each rule here is what the go-to links and menus of every applet with a store are found by.
@MainActor
final class AppletTabAuthorityIndexTests: XCTestCase {
  private let alice = AppletCaller(grant: "connection 1")
  private let bob = AppletCaller(grant: "connection 2")

  /// A fixed sequence, so a failure names a seed that runs again the same way.
  private struct Generator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407

      return state
    }
  }

  private func markers(_ owners: Set<AppletCaller>) -> AppletMarkerSet {
    var set = AppletMarkerSet()

    if !owners.isEmpty { set.insert(AppletMarker(kind: .authority, owners: owners)) }

    return set
  }

  /// What a walk of every tab finds, computed from the entries alone.
  private func walked(_ store: AppletTabStore, _ owner: AppletCaller) -> [AppletTabID] {
    store.entries.filter { $0.markers[.authority]?.owners.contains(owner) == true }.map(\.id)
  }

  /// Catches a read by grant that walks every tab. Three of a thousand tabs name the grant, so the
  /// read touches three entries, and it names them in tab order.
  func testAReadByGrantTouchesOnlyThatGrantsTabs() {
    let entries = (0..<1_000).map { AppletTabEntry(id: .make(), title: "tab \($0)") }
    let store = AppletTabStore(entries: entries)

    for position in [900, 5, 400] {
      entries[position].update(title: "tab \(position)", markers: markers([alice]))
    }

    let before = store.entryReads
    let found = store.entries(withAuthorityOf: alice)

    XCTAssertEqual(store.entryReads - before, 3)
    XCTAssertEqual(found.map(\.id), [entries[5].id, entries[400].id, entries[900].id])
    XCTAssertEqual(AppletTabList(following: store).ids(withAuthorityOf: alice), found.map(\.id))
    XCTAssertEqual(store.entries(withAuthorityOf: bob).count, 0)
  }

  /// Catches a tab that is marked before it joins a store, or that a list builds already marked,
  /// and is then missing from the index. Neither goes through an update the store sees.
  func testATabMarkedBeforeItJoinsIsFound() {
    let early = AppletTabEntry(id: .make(), title: "early", markers: markers([alice]))
    let store = AppletTabStore(entries: [AppletTabEntry(id: .make(), title: "plain"), early])
    let late = AppletTabEntry(id: .make(), title: "late")

    late.update(title: "late", markers: markers([alice, bob]))
    store.insert([late], at: 0)

    XCTAssertEqual(store.entries(withAuthorityOf: alice).map(\.id), [late.id, early.id])
    XCTAssertEqual(store.entries(withAuthorityOf: bob).map(\.id), [late.id])

    let marked = AppletTab(id: .make(), title: "one", markers: markers([bob]))

    XCTAssertEqual(AppletTabList(first: marked).ids(withAuthorityOf: bob), [marked.id])
  }

  /// Catches a tab that left its store and is still found, or one whose later update reaches the
  /// store it left.
  func testATabThatLeftIsNotFoundAndItsLaterMarkChangesNothing() {
    let leaving = AppletTabEntry(id: .make(), title: "leaving", markers: markers([alice]))
    let store = AppletTabStore(entries: [AppletTabEntry(id: .make(), title: "plain"), leaving])

    store.remove(at: [1])

    XCTAssertEqual(store.entries(withAuthorityOf: alice).count, 0)

    leaving.update(title: "leaving", markers: markers([bob]))

    XCTAssertEqual(store.entries(withAuthorityOf: bob).count, 0)
  }

  /// Catches an index that drifts from the entries under any mix of the store's writes. After each
  /// insert, remove, reconcile, and marker change, the index names what a walk of every tab finds,
  /// in the same order, for each grant.
  func testARandomSequenceKeepsTheIndexEqualToAWalk() {
    for seed: UInt64 in 1...20 {
      var random = Generator(state: seed)
      let store = AppletTabStore(
        entries: (0..<4).map { AppletTabEntry(id: .make(), title: "tab \($0)") })
      let owners: [Set<AppletCaller>] = [[], [alice], [bob], [alice, bob]]

      for step in 0..<200 {
        switch Int.random(in: 0..<5, using: &random) {
        case 0:
          let new = (0..<Int.random(in: 1...3, using: &random)).map { _ in
            AppletTabEntry(
              id: .make(), title: "new", markers: markers(owners.randomElement(using: &random)!))
          }

          store.insert(new, at: Int.random(in: 0...store.count, using: &random))

        case 1 where store.count > 1:
          let doomed = Set(
            (0..<Int.random(in: 1..<store.count, using: &random)).map { _ in
              Int.random(in: 0..<store.count, using: &random)
            })

          if doomed.count < store.count { store.remove(at: doomed.sorted()) }

        case 2:
          var ids = store.entries.map(\.id).shuffled(using: &random)

          ids.removeLast(Int.random(in: 0..<ids.count, using: &random))
          ids.append(.make())

          store.reconcile(ids: ids) {
            AppletTabEntry(
              id: $0, title: "made", markers: self.markers(owners.randomElement(using: &random)!))
          }

        default:
          let entry = store.entries.randomElement(using: &random)!

          entry.update(title: entry.title, markers: markers(owners.randomElement(using: &random)!))
        }

        for owner in [alice, bob] {
          XCTAssertEqual(
            store.entries(withAuthorityOf: owner).map(\.id), walked(store, owner),
            "seed \(seed), step \(step)")
        }
      }
    }
  }
}
