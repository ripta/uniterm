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
}
