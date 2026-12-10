import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// The table that gives windows, panes, and tabs the opaque identities programs name them by. The
/// window tests prove what a call does with an identity. These prove the identities themselves.
@MainActor
final class PlaceIdentitiesTests: XCTestCase {
  /// Catches an identity that changes between two looks at one place, one that two places share, or
  /// one that carries the window or pane number it names. A program holds the text it was given and
  /// can read nothing from it.
  ///
  /// The draws are fixed, so no draw can spell the pane's number by chance. A system draw holds
  /// "4242" in one of the three identities in about 1 run in 750.
  func testAPlaceKeepsOneIdentityAndNoIdentityHoldsANumber() {
    var drawn: UInt64 = 0xA000_0000_0000_0000
    let identities = PlaceIdentities(draw: {
      drawn += 1
      return drawn
    })
    let tab = AppletTabID.make()

    let window = identities.window(7)
    let pane = identities.pane(NodeID(rawValue: 4242), in: 7)
    let tabText = identities.tab(tab, in: NodeID(rawValue: 4242), of: 7)

    XCTAssertEqual(identities.window(7), window)
    XCTAssertEqual(identities.pane(NodeID(rawValue: 4242), in: 7), pane)
    XCTAssertEqual(identities.tab(tab, in: NodeID(rawValue: 4242), of: 7), tabText)
    XCTAssertEqual(Set([window, pane, tabText]).count, 3)

    XCTAssertTrue(window.hasPrefix("w:"))
    XCTAssertTrue(pane.hasPrefix("p:"))
    XCTAssertTrue(tabText.hasPrefix("t:"))

    for text in [window, pane, tabText] {
      XCTAssertFalse(text.contains("4242"), text)
      XCTAssertNil(UInt64(text), "an identity reads as a number: \(text)")
      XCTAssertLessThanOrEqual(text.utf8.count, 64)
    }

    XCTAssertEqual(identities.place(of: pane), .pane(window: 7, pane: NodeID(rawValue: 4242)))
    XCTAssertNil(identities.place(of: "p:never-given-out"))
    XCTAssertNil(identities.place(of: "4242"))
  }

  /// Catches a draw that repeats giving two places one identity, which would name the wrong place.
  func testARepeatedDrawNeverGivesTwoPlacesOneIdentity() {
    var draws: [UInt64] = [1, 1, 1, 1, 2, 2]
    let identities = PlaceIdentities(draw: { draws.removeFirst() })

    let first = identities.window(1)
    let second = identities.window(2)

    XCTAssertNotEqual(first, second)
    XCTAssertEqual(identities.place(of: first), .window(1))
    XCTAssertEqual(identities.place(of: second), .window(2))
  }

  /// Catches a closed pane whose identities keep naming it, a close that takes another pane's
  /// identities with it, and a place that gets its old identity back after it was forgotten.
  func testForgettingAPaneDropsOnlyItsIdentitiesAndNeverReissuesThem() {
    let identities = PlaceIdentities()
    let (closing, staying) = (NodeID(rawValue: 1), NodeID(rawValue: 2))
    let tabs = (0..<2).map { _ in AppletTabID.make() }
    let other = AppletTabID.make()

    let pane = identities.pane(closing, in: 7)
    let closed = tabs.map { identities.tab($0, in: closing, of: 7) }
    let kept = identities.tab(other, in: staying, of: 7)
    let window = identities.window(7)

    identities.forget(pane: closing, in: 7)

    XCTAssertNil(identities.place(of: pane))
    XCTAssertEqual(closed.compactMap { identities.place(of: $0) }.count, 0)
    XCTAssertEqual(identities.place(of: kept), .tab(window: 7, pane: staying, tab: other))
    XCTAssertEqual(identities.place(of: window), .window(7))
    XCTAssertNotEqual(identities.pane(closing, in: 7), pane)
    XCTAssertFalse(closed.contains(identities.tab(tabs[0], in: closing, of: 7)))
  }

  /// Catches a closed window that leaves identities behind, and one that takes another window's.
  func testForgettingAWindowDropsEverythingInItAndNothingElse() {
    let identities = PlaceIdentities()
    let pane = NodeID(rawValue: 1)

    let gone = [
      identities.window(1), identities.pane(pane, in: 1),
      identities.tab(.make(), in: pane, of: 1),
    ]
    let stays = [identities.window(2), identities.pane(pane, in: 2)]

    identities.forget(window: 1)

    XCTAssertEqual(gone.compactMap { identities.place(of: $0) }.count, 0)
    XCTAssertEqual(stays.compactMap { identities.place(of: $0) }.count, 2)
  }

  /// Catches a keyed drop that takes the wrong tab's identity, or one that takes a neighbor's in
  /// another pane. Dropping a named tab forgets only that identity, in that pane. The pane keeps
  /// its own, a tab that never had one costs nothing, and the index count follows.
  func testForgettingNamedTabsDropsOnlyThoseIdentities() {
    let identities = PlaceIdentities()
    let (pane, other) = (NodeID(rawValue: 1), NodeID(rawValue: 2))
    let tabs = (0..<4).map { _ in AppletTabID.make() }

    let paneText = identities.pane(pane, in: 7)
    let texts = tabs.map { identities.tab($0, in: pane, of: 7) }
    let sameTabElsewhere = identities.tab(tabs[0], in: other, of: 7)

    XCTAssertEqual(identities.tabIdentityCount(in: pane, of: 7), 4)

    identities.forget(tabs: [tabs[0], tabs[2], AppletTabID.make()], in: pane, of: 7)

    XCTAssertNil(identities.place(of: texts[0]))
    XCTAssertNil(identities.place(of: texts[2]))
    XCTAssertNotNil(identities.place(of: texts[1]))
    XCTAssertNotNil(identities.place(of: texts[3]))
    XCTAssertNotNil(identities.place(of: paneText))
    XCTAssertNotNil(identities.place(of: sameTabElsewhere))
    XCTAssertEqual(identities.tabIdentityCount(in: pane, of: 7), 2)
    XCTAssertEqual(identities.tabIdentityCount(in: other, of: 7), 1)
    XCTAssertNotEqual(identities.tab(tabs[0], in: pane, of: 7), texts[0])
  }

  /// Catches a prune that walks identities of other panes or other windows. The predicate runs once
  /// for each tab identity the pane holds, and for no other. A tab it keeps keeps its identity.
  func testPruningAPaneAsksAboutItsOwnTabsOnly() {
    let identities = PlaceIdentities()
    let (pane, other) = (NodeID(rawValue: 1), NodeID(rawValue: 2))
    let mine = (0..<3).map { _ in AppletTabID.make() }
    let theirs = (0..<50).map { _ in AppletTabID.make() }

    let texts = mine.map { identities.tab($0, in: pane, of: 7) }

    for tab in theirs {
      _ = identities.tab(tab, in: other, of: 7)
      _ = identities.tab(tab, in: pane, of: 8)
    }

    var asked: [AppletTabID] = []

    identities.forgetTabs(in: pane, of: 7) { tab in
      asked.append(tab)

      return tab == mine[1]
    }

    XCTAssertEqual(Set(asked), Set(mine))
    XCTAssertEqual(asked.count, 3)
    XCTAssertNil(identities.place(of: texts[0]))
    XCTAssertNotNil(identities.place(of: texts[1]))
    XCTAssertNil(identities.place(of: texts[2]))
    XCTAssertEqual(identities.tabIdentityCount(in: other, of: 7), 50)
    XCTAssertEqual(identities.tabIdentityCount(in: pane, of: 8), 50)
  }

  /// Catches an index that outlives the identities it counts. A pane's forget and a window's forget
  /// both empty the pane's count, so a later tab of that pane starts a fresh count.
  func testTheIndexEmptiesWithThePaneAndWithTheWindow() {
    let identities = PlaceIdentities()
    let (pane, other) = (NodeID(rawValue: 1), NodeID(rawValue: 2))

    _ = identities.tab(.make(), in: pane, of: 7)
    _ = identities.tab(.make(), in: other, of: 7)

    identities.forget(pane: pane, in: 7)

    XCTAssertEqual(identities.tabIdentityCount(in: pane, of: 7), 0)
    XCTAssertEqual(identities.tabIdentityCount(in: other, of: 7), 1)

    identities.forget(window: 7)

    XCTAssertEqual(identities.tabIdentityCount(in: other, of: 7), 0)
  }
}
