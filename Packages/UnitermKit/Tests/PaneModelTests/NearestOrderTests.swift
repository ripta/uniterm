import CoreGraphics
import XCTest

@testable import PaneModel

/// The shared "nearest" rule: edge distance, then the tie rule over the normalized tree. Expected
/// orders are worked out by hand from the IDs each tree uses.
final class NearestOrderTests: XCTestCase {
  private let flat = PaneMetrics(
    minimumPaneSize: CGSize(width: 100, height: 50), dividerThickness: 0)

  private func id(_ value: UInt64) -> NodeID { NodeID(rawValue: value) }

  private func pane(_ value: UInt64, weight: Double = 1) -> Child {
    Child(node: .pane(Pane(id: id(value))), weight: weight)
  }

  private func split(_ value: UInt64, _ axis: Axis, _ children: [Child], weight: Double = 1)
    -> Child
  {
    Child(node: .split(Split(id: id(value), axis: axis, children: children)), weight: weight)
  }

  private func tree(_ root: Node, mark: UInt64 = 20) throws -> PaneTree {
    try PaneTree(restoring: root, highWaterMark: mark, metrics: flat)
  }

  private func row(_ weights: [Double]) throws -> PaneTree {
    let children = weights.enumerated().map { pane(UInt64($0.offset + 1), weight: $0.element) }

    return try tree(.split(Split(id: id(10), axis: .row, children: children)))
  }

  /// Catches a flat row that breaks its ties by reading order alone. In [A|B|C] every pane is two
  /// edges from every other, and reading order would send C to A across the adjacent B. It also
  /// catches a pick that follows divider positions, by moving the dividers.
  func testAFlatRowPicksTheAdjacentPaneAndNoDividerMovesIt() throws {
    let even = try row([1, 1, 1])
    let skewed = try row([5, 1, 1])
    let other = try row([1, 1, 9])

    for tree in [even, skewed, other] {
      XCTAssertEqual(tree.nearestOrder(from: id(3)), [id(3), id(2), id(1)])
      XCTAssertEqual(tree.nearest(from: id(3), among: [id(1), id(2)]), id(2))
    }
  }

  /// Catches a child index compared as a position instead of a gap. From the third pane of four,
  /// the panes on either side tie on the gap, and reading order then takes the left one.
  func testEqualChildGapsFallToReadingOrder() throws {
    let tree = try tree(
      .split(
        Split(
          id: id(10), axis: .row, children: [pane(1), pane(2), pane(3), pane(4)])))

    XCTAssertEqual(tree.nearestOrder(from: id(3)), [id(3), id(2), id(4), id(1)])
    XCTAssertEqual(tree.nearestOrder(from: id(2)), [id(2), id(1), id(3), id(4)])
  }

  /// Catches a tie rule that ignores how deep the shared split is. In H[A, V[O, H[C, D]]], A and C
  /// are both three edges from O. C shares the column with O, and A shares only the root.
  func testADeeperSharedSplitBeatsACousinAtTheSameDistance() throws {
    let root: Node = .split(
      Split(
        id: id(10), axis: .row,
        children: [
          pane(1),
          split(11, .column, [pane(2), split(12, .row, [pane(3), pane(4)])]),
        ]))

    let tree = try tree(root)
    let distances = tree.edgeDistances(from: id(2))

    XCTAssertEqual(distances[id(1)], 3)
    XCTAssertEqual(distances[id(3)], 3)

    XCTAssertEqual(tree.nearestOrder(from: id(2)), [id(2), id(3), id(4), id(1)])
    XCTAssertEqual(tree.nearest(from: id(2), among: [id(1), id(3)]), id(3))
  }

  /// Catches a group wrapper that counts as a split, which would change the shared depth or the
  /// child index. The same row inside a group ranks the same as outside one.
  func testGroupWrappersAreTransparentToTheTieRule() throws {
    let content: Node = .split(
      Split(id: id(10), axis: .row, children: [pane(1), pane(2), pane(3)]))
    let grouped: Node = .group(
      Group(id: id(11), owner: nil, source: id(1), members: [id(2)], content: content))

    let tree = try tree(grouped)

    XCTAssertEqual(tree.nearestOrder(from: id(3)), [id(3), id(2), id(1)])
  }

  /// Catches an unknown origin that gets an order anyway. The caller names its own fallback.
  func testAnOriginOutsideTheTreeHasNoOrder() throws {
    let tree = try row([1, 1])

    XCTAssertNil(tree.nearestOrder(from: id(99)))
    XCTAssertNil(tree.nearest(from: id(99), among: [id(1)]))
    XCTAssertNil(tree.nearest(from: id(1), among: [id(99)]))
    XCTAssertEqual(tree.nearest(from: id(1), among: [id(1)]), id(1))
  }

  /// Catches a group wrapper that shifts a child index or the shared depth when it sits between two
  /// splits. Pane 1 and the group are children of the row, and the column inside the group holds
  /// panes 2 and 3. The same tree with no group must rank every origin the same way.
  func testAGroupBetweenTwoSplitsChangesNoRank() throws {
    let bare: Node = .split(
      Split(
        id: id(10), axis: .row,
        children: [pane(1), split(12, .column, [pane(2), pane(3), pane(4)])]))

    let grouped: Node = .split(
      Split(
        id: id(10), axis: .row,
        children: [
          pane(1),
          Child(
            node: .group(
              Group(
                id: id(11), owner: nil, source: id(2), members: [id(3)],
                content: .split(
                  Split(id: id(12), axis: .column, children: [pane(2), pane(3), pane(4)])))),
            weight: 1),
        ]))

    let plain = try tree(bare)
    let wrapped = try tree(grouped)

    for origin in 1...4 {
      XCTAssertEqual(
        wrapped.nearestOrder(from: id(UInt64(origin))),
        plain.nearestOrder(from: id(UInt64(origin))), "origin \(origin)")
    }

    XCTAssertEqual(wrapped.nearestOrder(from: id(3)), [id(3), id(2), id(4), id(1)])
  }

  /// Catches a group member that cannot be an origin or a candidate. Pane 3 is a member of the
  /// group, so it is both the origin of one walk and the pick of another.
  func testAGroupMemberIsBothAnOriginAndACandidate() throws {
    let content: Node = .split(
      Split(id: id(10), axis: .row, children: [pane(1), pane(2), pane(3)]))
    let grouped: Node = .group(
      Group(id: id(11), owner: nil, source: id(1), members: [id(3)], content: content))

    let tree = try tree(grouped)

    XCTAssertEqual(tree.nearestOrder(from: id(3)), [id(3), id(2), id(1)])
    XCTAssertEqual(tree.nearest(from: id(1), among: [id(3)]), id(3))
    XCTAssertEqual(tree.nearest(from: id(2), among: [id(3), id(1)]), id(1))
  }
}
