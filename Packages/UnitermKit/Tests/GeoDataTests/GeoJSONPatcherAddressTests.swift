import Foundation
import ThemeCore
import XCTest

@testable import GeoData

/// How a pin is addressed and patched: by its stored `uniterm:id` when one pin holds it, else by
/// its position and the coordinate the caller expects. A patch changes the fields it names, and
/// every other byte stays.
final class GeoJSONPatcherAddressTests: XCTestCase {
  private func apply(_ edit: PinEdit, to text: String) throws -> String {
    String(decoding: try GeoJSONPatcher.apply(edit, to: Data(text.utf8)), as: UTF8.self)
  }

  private func coordinate(_ longitude: Double, _ latitude: Double) -> GeoCoordinate {
    GeoCoordinate(latitude: latitude, longitude: longitude)
  }

  private let document = """
    {"type": "FeatureCollection", "features": [
      {"type": "Feature", "properties": {"name": "Truck", "uniterm:id": "trucks/7", "rank": 1, "x": [1, {"y": 2}]},
       "geometry": {"type": "Point", "coordinates": [10, 20, 5]}},
      {"type": "Feature", "properties": {"name": "Plain"},
       "geometry": {"type": "Point", "coordinates": [30, 40]}},
      {"type": "Feature", "properties": {"uniterm:id": "twin"},
       "geometry": {"type": "Point", "coordinates": [1, 1]}},
      {"type": "Feature", "properties": {"uniterm:id": "twin"},
       "geometry": {"type": "Point", "coordinates": [2, 2]}},
      {"type": "Feature", "properties": {"name": "Group", "uniterm:id": "group"},
       "geometry": {"type": "MultiPoint", "coordinates": [[50, 60], [51, 61]]}},
      {"type": "Feature", "properties": {"uniterm:id": "gone"}, "geometry": null}
    ]}
    """

  /// Catches an ID that finds the wrong pin or none. A stored ID that exactly one pin holds moves
  /// that pin, and only its coordinate bytes change.
  func testAStoredIDAddressesTheOnePinThatHoldsIt() throws {
    let result = try apply(
      .patch(.stored("trucks/7"), PinPatch(coordinate: coordinate(11, 21))), to: document)

    XCTAssertEqual(
      result, document.replacingOccurrences(of: "[10, 20, 5]", with: "[11.0, 21.0, 5]"))
  }

  /// Catches an ID held twice that still picks a pin, a MultiPoint's feature ID that addresses a
  /// member, and an ID that no pin holds. Each is refused, and a feature with no geometry holds no
  /// pin.
  func testAStoredIDThatIsNotExactlyOnePinIsRefused() {
    let patch = PinPatch(coordinate: coordinate(5, 5))

    XCTAssertThrowsError(try apply(.patch(.stored("twin"), patch), to: document)) {
      XCTAssertEqual($0 as? PinEditError, .idNotUnique("twin"))
    }

    XCTAssertThrowsError(try apply(.patch(.stored("group"), patch), to: document)) {
      XCTAssertEqual($0 as? PinEditError, .idNotUnique("group"))
    }

    XCTAssertThrowsError(try apply(.patch(.stored("gone"), patch), to: document)) {
      XCTAssertEqual($0 as? PinEditError, .notFound("gone"))
    }

    XCTAssertThrowsError(try apply(.delete(.stored("nobody")), to: document)) {
      XCTAssertEqual($0 as? PinEditError, .notFound("nobody"))
    }
  }

  /// Catches a position that lands on another pin after the file changed. The coordinate the
  /// caller expects must match, and a mismatch changes nothing.
  func testAPositionWithAMismatchedCoordinateIsRefused() throws {
    XCTAssertThrowsError(
      try apply(
        .patch(.position("1:0", coordinate(99, 40)), PinPatch(label: .set("x"))), to: document)
    ) {
      XCTAssertEqual($0 as? PinEditError, .notFound("1:0"))
    }

    let result = try apply(
      .patch(.position("1:0", coordinate(30, 40)), PinPatch(label: .set("Renamed"))),
      to: document)

    XCTAssertEqual(
      result,
      document.replacingOccurrences(of: "\"name\": \"Plain\"", with: "\"name\": \"Renamed\""))
  }

  /// Catches a patch that rewrites a field it did not name. A patch that names only a label leaves
  /// the accent, the glyph, the coordinate, and every property it does not know byte for byte.
  func testAPatchKeepsEveryFieldItDoesNotName() throws {
    let styled = """
      {"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"uniterm:id": "a", "name": "Old", "uniterm:accent": "teal", "uniterm:glyph": "ab", "keep": {"deep": [1, 2]}},
         "geometry": {"type": "Point", "coordinates": [1, 2]}}
      ]}
      """

    let result = try apply(
      .place(id: "a", PinPatch(label: .set("New"))), to: styled)

    XCTAssertEqual(result, styled.replacingOccurrences(of: "\"Old\"", with: "\"New\""))

    let unchanged = try apply(.place(id: "a", PinPatch()), to: styled)

    XCTAssertEqual(unchanged, styled)
  }

  /// Catches an omitted field that clears instead of keeping, and a set field that cannot clear.
  func testAFieldSetToNilReturnsToTheDefaultAndKeepKeepsTheValue() throws {
    let styled = """
      {"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"name": "N", "uniterm:accent": "teal", "uniterm:glyph": "ab"},
         "geometry": {"type": "Point", "coordinates": [1, 2]}}
      ]}
      """

    let result = try apply(
      .patch(
        .position("0:0", coordinate(1, 2)),
        PinPatch(accent: .set(nil), glyph: .keep)), to: styled)

    XCTAssertEqual(
      result, styled.replacingOccurrences(of: "\"uniterm:accent\": \"teal\", ", with: ""))
  }

  /// Catches a pin with no label that gains a stale coordinate text as a label when it moves.
  func testMovingAPinWithNoLabelAddsNoName() throws {
    let result = try apply(
      .patch(.position("1:0", coordinate(30, 40)), PinPatch(coordinate: coordinate(31, 41))),
      to: """
        {"type": "FeatureCollection", "features": [
          {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [1, 2]}},
          {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [30, 40]}}
        ]}
        """)

    XCTAssertFalse(result.contains("name"), result)
    XCTAssertTrue(result.contains("[31.0, 41.0]"), result)
  }

  /// Catches an edit at a position that stamps `uniterm:id` onto a pin that has none, which would
  /// make the user's own pins into stored addresses.
  func testAnEditAtAPositionWritesNoStoredID() throws {
    let moved = try apply(
      .update(
        old: GeoPin(id: "1:0", coordinate: coordinate(30, 40), label: "Plain"),
        new: GeoPin(id: "1:0", coordinate: coordinate(31, 41), label: "Plain")), to: document)

    let patched = try apply(
      .patch(.position("1:0", coordinate(30, 40)), PinPatch(label: .set("Q"))), to: document)

    XCTAssertEqual(moved.components(separatedBy: "uniterm:id").count, 6)
    XCTAssertEqual(patched.components(separatedBy: "uniterm:id").count, 6)
  }

  /// Catches a patch that carries a new ID and writes it nowhere, or writes it over another pin's.
  func testANewStoredIDIsWrittenOnlyWhenNoOtherPinHoldsIt() throws {
    let result = try apply(
      .patch(.position("1:0", coordinate(30, 40)), PinPatch(storedID: "plain/1")), to: document)

    XCTAssertEqual(
      result,
      document.replacingOccurrences(
        of: "\"name\": \"Plain\"}", with: "\"name\": \"Plain\", \"uniterm:id\": \"plain/1\"}"))

    XCTAssertThrowsError(
      try apply(
        .patch(.position("1:0", coordinate(30, 40)), PinPatch(storedID: "trucks/7")),
        to: document)
    ) {
      XCTAssertEqual($0 as? PinEditError, .idNotUnique("trucks/7"))
    }
  }

  /// Catches an add on an existing address that adds a second pin or rewrites unknown properties.
  /// The pin is patched in place, and its `rank` and nested `x` stay byte for byte.
  func testAddOnAnExistingStoredIDPatchesThePinInPlace() throws {
    let result = try apply(
      .place(
        id: "trucks/7",
        PinPatch(coordinate: coordinate(12, 22), label: .set("Truck 7"), accent: .set(.teal))),
      to: document)

    XCTAssertEqual(
      result.components(separatedBy: "\"type\": \"Feature\"").count,
      document.components(separatedBy: "\"type\": \"Feature\"").count)
    XCTAssertTrue(result.contains(#""rank": 1, "x": [1, {"y": 2}]"#), result)
    XCTAssertTrue(result.contains("[12.0, 22.0, 5]"), result)
    XCTAssertTrue(result.contains(#""name": "Truck 7""#), result)
    XCTAssertEqual(result.components(separatedBy: #""uniterm:id": "trucks/7""#).count, 2)
  }

  /// Catches an add with a new ID that writes none, and an add that makes a second holder of an ID
  /// two pins or a MultiPoint's feature already holds.
  func testAddNeverMakesASecondHolderOfAStoredID() throws {
    let added = try apply(
      .place(id: "fleet/1", PinPatch(coordinate: coordinate(7, 8), label: .set("New"))),
      to: document)

    XCTAssertTrue(added.contains(#""uniterm:id": "fleet/1""#), added)

    for id in ["twin", "group"] {
      XCTAssertThrowsError(
        try apply(.place(id: id, PinPatch(coordinate: coordinate(7, 8))), to: document)
      ) {
        XCTAssertEqual($0 as? PinEditError, .idNotUnique(id))
      }
    }

    XCTAssertThrowsError(try apply(.place(id: "fleet/1", PinPatch()), to: document)) {
      XCTAssertEqual($0 as? PinEditError, .missingCoordinate)
    }
  }

  /// Catches a MultiPoint member split off by a restyle that carries the feature's stored ID with
  /// it, which would make two holders of one ID. The ID stays with the feature, and the member
  /// moves out without it.
  func testSplittingAMultiPointMemberNeverDuplicatesTheStoredID() throws {
    let result = try apply(
      .update(
        old: GeoPin(id: "4:1", coordinate: coordinate(51, 61), label: "Group"),
        new: GeoPin(id: "4:1", coordinate: coordinate(51, 61), label: "Member", accent: .teal)),
      to: document)

    XCTAssertEqual(result.components(separatedBy: #""uniterm:id": "group""#).count, 2)
    XCTAssertTrue(result.contains(#""coordinates": [[50, 60]]"#), result)
    XCTAssertTrue(result.contains(#""name": "Member""#), result)
  }

  /// Catches a coordinate the writer would print as text no JSON reader takes. Each is refused
  /// before any byte changes.
  func testNonFiniteCoordinatesAreRefused() {
    let bad = [Double.nan, .infinity, -.infinity]

    for value in bad {
      let wrong = GeoCoordinate(latitude: value, longitude: 1)
      let pin = GeoPin(id: "", coordinate: wrong, label: "x")

      XCTAssertThrowsError(try apply(.add(pin), to: document)) {
        XCTAssertEqual($0 as? PinEditError, .invalidCoordinate)
      }

      XCTAssertThrowsError(
        try apply(.patch(.stored("trucks/7"), PinPatch(coordinate: wrong)), to: document)
      ) {
        XCTAssertEqual($0 as? PinEditError, .invalidCoordinate)
      }

      XCTAssertThrowsError(
        try apply(
          .update(
            old: GeoPin(id: "1:0", coordinate: coordinate(30, 40), label: "Plain"),
            new: GeoPin(id: "1:0", coordinate: wrong, label: "Plain")), to: document)
      ) {
        XCTAssertEqual($0 as? PinEditError, .invalidCoordinate)
      }
    }
  }

  /// Catches a pin the patcher lists as editable that it cannot address, and a pin it cannot
  /// address that the pane would offer for dragging.
  func testEditableOrdinalsCoverPointsAndMultiPointsOnly() {
    let ordinals = GeoJSONPatcher.editableOrdinals(in: Data(document.utf8))

    XCTAssertEqual(ordinals, [0, 1, 2, 3, 4])
  }

  /// Catches a LineString or Polygon that carries an ID blocking an add or misdirecting an
  /// address. The reader shows no pin for those shapes, so they hold none.
  func testShapesThatShowNoPinHoldNoStoredID() throws {
    let shapes = """
      {"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"uniterm:id": "route"},
         "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}},
        {"type": "Feature", "properties": {"uniterm:id": "area"},
         "geometry": {"type": "Polygon", "coordinates": [[[0, 0], [1, 0], [1, 1], [0, 0]]]}}
      ]}
      """

    for id in ["route", "area"] {
      let added = try apply(
        .place(id: id, PinPatch(coordinate: coordinate(3, 4), label: .set("Mine"))), to: shapes)

      XCTAssertTrue(added.contains(#""name": "Mine""#), added)

      XCTAssertThrowsError(
        try apply(.patch(.stored(id), PinPatch(label: .set("x"))), to: shapes)
      ) {
        XCTAssertEqual($0 as? PinEditError, .notFound(id))
      }
    }
  }

  /// Catches a document with two `features` keys whose features list and span disagree, which
  /// would edit one array with the other's offsets. The first key is the one that counts. A first
  /// key that is not an array is refused.
  func testTwoFeaturesKeysUseTheFirstOrAreRefused() throws {
    let pin = GeoPin(id: "", coordinate: coordinate(1, 2), label: "x")
    let notAnArray = #"{"type": "FeatureCollection", "features": null, "features": []}"#

    XCTAssertThrowsError(try apply(.add(pin), to: notAnArray)) {
      guard case .unreadable? = $0 as? PinEditError else { return XCTFail("\($0)") }
    }

    let twoArrays = #"{"type": "FeatureCollection", "features": [], "features": [1, 2, 3]}"#
    let result = try apply(.add(pin), to: twoArrays)

    XCTAssertTrue(result.hasSuffix(#""features": [1, 2, 3]}"#), result)
    XCTAssertTrue(result.contains(#""features": [{"type": "Feature""#), result)
  }
}
