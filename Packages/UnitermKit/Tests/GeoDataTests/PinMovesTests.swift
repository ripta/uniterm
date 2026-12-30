import Foundation
import XCTest

@testable import GeoData

/// Where each edit leaves the pins. A pin's ID is its place in the file, and `PinMoves` says which
/// ID the same pin has after an edit, and before it for an undo.
///
/// The expected IDs are counted by hand from each document. The tests do not prove that the map
/// keeps its selection, which the applet's tests cover.
final class PinMovesTests: XCTestCase {
  private func point(_ name: String, _ longitude: Double, _ latitude: Double, id: String? = nil)
    -> String
  {
    let stored = id.map { #", "uniterm:id": "\#($0)""# } ?? ""

    return
      #"{"type": "Feature", "properties": {"name": "\#(name)"\#(stored)}, "geometry": {"type": "Point", "coordinates": [\#(longitude), \#(latitude)]}}"#
  }

  private let line =
    #"{"type": "Feature", "properties": {}, "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}}"#

  private func multiPoint(_ members: [[Double]]) -> String {
    let coordinates = members.map { "[\($0[0]), \($0[1])]" }.joined(separator: ", ")

    return
      #"{"type": "Feature", "properties": null, "geometry": {"type": "MultiPoint", "coordinates": [\#(coordinates)]}}"#
  }

  private func document(_ features: [String]) -> Data {
    Data(
      (#"{"type": "FeatureCollection", "features": ["# + features.joined(separator: ", ") + "]}")
        .utf8)
  }

  private func pin(_ id: String, _ longitude: Double, _ latitude: Double, _ label: String? = nil)
    -> GeoPin
  {
    let coordinate = GeoCoordinate(latitude: latitude, longitude: longitude)

    return GeoPin(
      id: id, coordinate: coordinate, label: label ?? GeoFileLayerBuilder.coordinateText(coordinate)
    )
  }

  private func moves(_ edit: PinEdit, on data: Data) throws -> PinMoves {
    try GeoJSONPatcher.perform(edit, on: data).moves
  }

  /// A Point, a LineString, and a MultiPoint of three members.
  private var mixed: Data {
    document([point("A", 1, 1), line, multiPoint([[10, 20], [11, 21], [12, 22]])])
  }

  /// Catches a removed feature whose later pins keep their old IDs, which then name other pins.
  /// The removed pin has no ID afterwards, and the undo gives each pin its old ID back.
  func testRemovingAFeatureMovesEveryLaterPinUpOne() throws {
    let moves = try moves(.remove(pin("0:0", 1, 1, "A")), on: mixed)

    XCTAssertNil(moves.newID(for: "0:0"))
    XCTAssertEqual(moves.newID(for: "2:0"), "1:0")
    XCTAssertEqual(moves.newID(for: "2:2"), "1:2")

    XCTAssertEqual(moves.inverse.newID(for: "1:0"), "2:0")
    XCTAssertEqual(moves.inverse.newID(for: "1:2"), "2:2")
  }

  /// Catches a removed MultiPoint member whose later members keep their indexes. Pins of other
  /// features, and the members before it, stay.
  func testRemovingAMultiPointMemberMovesTheMembersAfterIt() throws {
    let moves = try moves(.remove(pin("2:1", 11, 21)), on: mixed)

    XCTAssertEqual(moves.newID(for: "0:0"), "0:0")
    XCTAssertEqual(moves.newID(for: "2:0"), "2:0")
    XCTAssertNil(moves.newID(for: "2:1"))
    XCTAssertEqual(moves.newID(for: "2:2"), "2:1")

    XCTAssertEqual(moves.inverse.newID(for: "2:0"), "2:0")
    XCTAssertEqual(moves.inverse.newID(for: "2:1"), "2:2")
  }

  /// Catches the last member of a MultiPoint counted as a member removal. The patcher removes the
  /// whole feature, so the pins after it move up.
  func testRemovingAMultiPointsOnlyMemberRemovesItsFeature() throws {
    let data = document([point("A", 1, 1), multiPoint([[5, 6]]), point("C", 3, 3)])
    let moves = try moves(.remove(pin("1:0", 5, 6)), on: data)

    XCTAssertNil(moves.newID(for: "1:0"))
    XCTAssertEqual(moves.newID(for: "2:0"), "1:0")
    XCTAssertEqual(moves.inverse.newID(for: "1:0"), "2:0")
  }

  /// Catches a relabeled MultiPoint member that is taken for the member after it. The patcher
  /// moves the member out to a new last feature, and the undo puts it back among the members.
  func testRestylingAMultiPointMemberFollowsItToTheNewLastFeature() throws {
    let moves = try moves(
      .update(old: pin("2:1", 11, 21), new: pin("2:1", 11, 21, "Named")), on: mixed)

    XCTAssertEqual(moves.newID(for: "0:0"), "0:0")
    XCTAssertEqual(moves.newID(for: "2:0"), "2:0")
    XCTAssertEqual(moves.newID(for: "2:1"), "3:0")
    XCTAssertEqual(moves.newID(for: "2:2"), "2:1")

    XCTAssertEqual(moves.inverse.newID(for: "3:0"), "2:1")
    XCTAssertEqual(moves.inverse.newID(for: "2:1"), "2:2")
    XCTAssertEqual(moves.inverse.newID(for: "2:0"), "2:0")
  }

  /// Catches an edit that changes a pin in place and still reports a move, which would drop the
  /// selection from a dragged pin.
  func testAMoveOfAPinLeavesEveryIDAsItWas() throws {
    let moves = try moves(
      .update(old: pin("2:1", 11, 21), new: pin("2:1", 11.5, 21.5)), on: mixed)

    XCTAssertEqual(moves, PinMoves.none)
    XCTAssertEqual(moves.newID(for: "2:1"), "2:1")
  }

  /// Catches an undo of an added pin that leaves the added pin's ID standing. An add moves no pin,
  /// and its undo removes the pin it added.
  func testAnAddMovesNoPinAndItsUndoDropsTheAddedPin() throws {
    let moves = try moves(.add(pin("", 7, 8, "New")), on: mixed)

    XCTAssertEqual(moves.newID(for: "2:2"), "2:2")
    XCTAssertNil(moves.inverse.newID(for: "3:0"))
    XCTAssertEqual(moves.inverse.newID(for: "2:2"), "2:2")
  }

  /// Catches a scoped replace whose removed pins leave the later pins' IDs unmoved, and one whose
  /// added pin is taken for a pin it replaced. `bus/1` is removed, `bus/2` is patched in place, and
  /// `bus/3` is added last.
  func testAScopedReplaceMovesPinsPastItsCutsAndAddsLast() throws {
    let data = document([
      point("A", 1, 1), point("One", 2, 2, id: "bus/1"), point("B", 3, 3),
      point("Two", 4, 4, id: "bus/2"), point("C", 5, 5),
    ])
    let scope = try XCTUnwrap(PinIDScope(prefix: "bus"))
    let moves = try moves(
      .setScope(
        scope,
        [
          ScopedPin(id: "bus/2", patch: PinPatch(label: .set("Second"))),
          ScopedPin(
            id: "bus/3", patch: PinPatch(coordinate: GeoCoordinate(latitude: 6, longitude: 6))),
        ]), on: data)

    XCTAssertEqual(moves.newID(for: "0:0"), "0:0")
    XCTAssertNil(moves.newID(for: "1:0"))
    XCTAssertEqual(moves.newID(for: "2:0"), "1:0")
    XCTAssertEqual(moves.newID(for: "3:0"), "2:0")
    XCTAssertEqual(moves.newID(for: "4:0"), "3:0")

    XCTAssertNil(moves.inverse.newID(for: "4:0"))
    XCTAssertEqual(moves.inverse.newID(for: "3:0"), "4:0")
    XCTAssertEqual(moves.inverse.newID(for: "1:0"), "2:0")
  }

  /// Catches two removed features that move a later pin up by one. Clearing the scope removes
  /// both, and the undo puts both back before the pins after them.
  func testClearingAScopeMovesPinsPastEveryCut() throws {
    let data = document([
      point("A", 1, 1), point("One", 2, 2, id: "bus/1"), point("B", 3, 3),
      point("Two", 4, 4, id: "bus/2"), point("C", 5, 5),
    ])
    let scope = try XCTUnwrap(PinIDScope(prefix: "bus"))
    let moves = try moves(.clearScope(scope), on: data)

    XCTAssertEqual(moves.newID(for: "2:0"), "1:0")
    XCTAssertNil(moves.newID(for: "3:0"))
    XCTAssertEqual(moves.newID(for: "4:0"), "2:0")

    XCTAssertEqual(moves.inverse.newID(for: "0:0"), "0:0")
    XCTAssertEqual(moves.inverse.newID(for: "1:0"), "2:0")
    XCTAssertEqual(moves.inverse.newID(for: "2:0"), "4:0")
  }

  /// Catches two edits whose moves are combined out of order, or only the last one kept. The first
  /// removes A, and the second removes the pin that is first after that.
  func testTwoEditsCombineInTheOrderTheyWereMade() throws {
    let data = document([point("A", 1, 1), point("B", 2, 2), point("C", 3, 3), point("D", 4, 4)])
    let first = try GeoJSONPatcher.perform(.remove(pin("0:0", 1, 1, "A")), on: data)
    let second = try GeoJSONPatcher.perform(.remove(pin("0:0", 2, 2, "B")), on: first.data)
    let both = first.moves.then(second.moves)

    XCTAssertNil(both.newID(for: "0:0"))
    XCTAssertNil(both.newID(for: "1:0"))
    XCTAssertEqual(both.newID(for: "2:0"), "0:0")
    XCTAssertEqual(both.newID(for: "3:0"), "1:0")

    XCTAssertEqual(both.inverse.newID(for: "0:0"), "2:0")
    XCTAssertEqual(both.inverse.newID(for: "1:0"), "3:0")
  }

  /// Catches a pin of another layer losing its selection to a file edit. Its ID names no place in
  /// a file, so no move changes it.
  func testAnIDThatIsNoFilePlaceIsLeftAlone() throws {
    let moves = try moves(.remove(pin("0:0", 1, 1, "A")), on: mixed)

    XCTAssertEqual(moves.newID(for: "trucks/7"), "trucks/7")
  }
}
