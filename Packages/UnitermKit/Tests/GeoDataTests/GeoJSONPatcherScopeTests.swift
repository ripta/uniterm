import Foundation
import XCTest

@testable import GeoData

/// Scoped edits: every pin whose stored ID starts with a prefix and a slash, changed as one edit.
/// The model test below computes the expected document from the edit's meaning, with no patcher
/// code, and the byte tests pin how the file's own layout survives.
final class GeoJSONPatcherScopeTests: XCTestCase {
  private let trucks = PinIDScope(prefix: "trucks")!

  private func feature(_ id: String?, _ name: String, _ longitude: Double, _ latitude: Double)
    -> String
  {
    let stored = id.map { #", "uniterm:id": "\#($0)""# } ?? ""

    return
      #"{"type": "Feature", "properties": {"name": "\#(name)"\#(stored)}, "geometry": {"type": "Point", "coordinates": [\#(longitude), \#(latitude)]}}"#
  }

  private func document(_ features: [String], separator: String = ",\n  ") -> String {
    "{\"type\": \"FeatureCollection\", \"features\": [\n  " + features.joined(separator: separator)
      + "\n]}"
  }

  private func perform(_ edit: PinEdit, on text: String, limit: Int? = nil) throws
    -> (text: String, outcome: GeoJSONPatcher.Outcome)
  {
    let outcome = try GeoJSONPatcher.perform(edit, on: Data(text.utf8), shownLimit: limit)

    return (String(decoding: outcome.data, as: UTF8.self), outcome)
  }

  private func pin(_ id: String, _ longitude: Double? = nil, _ latitude: Double? = nil)
    -> ScopedPin
  {
    ScopedPin(
      id: id,
      patch: PinPatch(
        coordinate: longitude.flatMap { lon in
          latitude.map { GeoCoordinate(latitude: $0, longitude: lon) }
        }))
  }

  private func storedIDs(_ text: String) throws -> [String] {
    let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    let features = root?["features"] as? [[String: Any]] ?? []

    return features.map { ($0["properties"] as? [String: Any])?["uniterm:id"] as? String ?? "-" }
  }

  // MARK: Layout

  /// Catches a merged cut that leaves a comma behind or removes a neighbour. Removing the first,
  /// a middle run, and the last features each leaves valid JSON with the others byte for byte.
  func testCutsAtTheStartTheMiddleAndTheEndKeepTheRestAsItWas() throws {
    let keep = [feature(nil, "User", 1, 1), feature("other/1", "O", 2, 2)]
    let features = [
      feature("trucks/1", "a", 3, 3), keep[0], feature("trucks/2", "b", 4, 4),
      feature("trucks/3", "c", 5, 5), keep[1], feature("trucks/4", "d", 6, 6),
    ]
    let original = document(features)
    let cleared = try perform(.clearScope(trucks), on: original)

    XCTAssertEqual(cleared.text, document(keep))
    XCTAssertEqual(cleared.outcome.removed, 4)
    XCTAssertEqual(cleared.outcome.added, 0)
  }

  /// Catches an append that is lost or doubled when the last feature is cut. The new features go
  /// where the cut run was, with the collection's own separator, and the document stays valid.
  func testAppendsWorkWhenTheTrailingFeaturesAreCut() throws {
    let user = feature(nil, "User", 1, 1)
    let original = document([user, feature("trucks/1", "a", 3, 3), feature("trucks/2", "b", 4, 4)])
    let edit = PinEdit.setScope(trucks, [pin("trucks/9", 7, 8), pin("trucks/8", 5, 6)])
    let made = try perform(edit, on: original)

    XCTAssertEqual(try storedIDs(made.text), ["-", "trucks/9", "trucks/8"])
    XCTAssertTrue(made.text.hasPrefix(document([user]).dropLast(3)))
    XCTAssertEqual(made.outcome.added, 2)
    XCTAssertEqual(made.outcome.removed, 2)
  }

  /// Catches a whole-document cut with appends, and appends to an empty collection. Both keep the
  /// collection's layout and give valid JSON.
  func testEverythingCutAndAnEmptyCollectionBothTakeAppends() throws {
    let all = document([feature("trucks/1", "a", 3, 3), feature("trucks/2", "b", 4, 4)])
    let edit = PinEdit.setScope(trucks, [pin("trucks/5", 1, 2), pin("trucks/6", 3, 4)])

    XCTAssertEqual(try storedIDs(try perform(edit, on: all).text), ["trucks/5", "trucks/6"])

    let empty = String(decoding: GeoJSONPatcher.emptyDocument, as: UTF8.self)
    let made = try perform(edit, on: empty)

    XCTAssertEqual(try storedIDs(made.text), ["trucks/5", "trucks/6"])
    XCTAssertTrue(made.text.hasPrefix("{\n  \"type\": \"FeatureCollection\""))
  }

  /// Catches a listed pin that is rewritten whole. It is patched in place, so its unknown
  /// properties and its place in the file stay, and an unchanged listing changes nothing.
  func testAListedPinIsPatchedInPlaceAndAnUnchangedOneChangesNothing() throws {
    let held =
      #"{"type": "Feature", "properties": {"name": "a", "uniterm:id": "trucks/1", "owner": {"k": [1, 2]}}, "geometry": {"type": "Point", "coordinates": [3, 3, 9]}}"#
    let original = document([feature(nil, "User", 1, 1), held])

    let same = try perform(.setScope(trucks, [pin("trucks/1")]), on: original)

    XCTAssertEqual(same.text, original)
    XCTAssertEqual(same.outcome.changed, 0)

    let moved = try perform(.setScope(trucks, [pin("trucks/1", 4, 5)]), on: original)

    XCTAssertEqual(
      moved.text, original.replacingOccurrences(of: "[3, 3, 9]", with: "[4.0, 5.0, 9]"))
    XCTAssertEqual(moved.outcome.changed, 1)
  }

  // MARK: Rules

  /// Catches an edit that half applies. A listed ID outside the scope, a repeat in the list, a
  /// new pin with no coordinate, an ID held twice, and a MultiPoint or GeometryCollection in the
  /// scope each throw before any change.
  func testRefusalsComeBeforeAnyChange() throws {
    let multi =
      #"{"type": "Feature", "properties": {"uniterm:id": "trucks/m"}, "geometry": {"type": "MultiPoint", "coordinates": [[1, 1], [2, 2]]}}"#
    let collection =
      #"{"type": "Feature", "properties": {"uniterm:id": "trucks/c"}, "geometry": {"type": "GeometryCollection", "geometries": [{"type": "Point", "coordinates": [3, 3]}]}}"#
    let plain = document([feature("trucks/1", "a", 3, 3)])

    func refused(_ edit: PinEdit, on text: String, _ error: PinEditError) {
      XCTAssertThrowsError(try perform(edit, on: text)) {
        XCTAssertEqual($0 as? PinEditError, error)
      }
    }

    refused(.setScope(trucks, [pin("drones/1", 1, 1)]), on: plain, .outsideScope("drones/1"))
    refused(.setScope(trucks, [pin("trucks")]), on: plain, .outsideScope("trucks"))
    refused(
      .setScope(trucks, [pin("trucks/1"), pin("trucks/1")]), on: plain, .idNotUnique("trucks/1"))
    refused(.setScope(trucks, [pin("trucks/2")]), on: plain, .missingCoordinate)
    refused(
      .setScope(trucks, [pin("trucks/1")]),
      on: document([feature("trucks/1", "a", 1, 1), feature("trucks/1", "b", 2, 2)]),
      .idNotUnique("trucks/1"))
    refused(
      .clearScope(trucks), on: document([feature("trucks/1", "a", 1, 1), multi]),
      .notEditable("trucks/m"))
    refused(.clearScope(trucks), on: document([collection]), .notEditable("trucks/c"))
  }

  /// Catches a scope that reaches a shape with no pin. A LineString that carries a matching ID
  /// holds no pin, so it stays and blocks nothing.
  func testAFeatureThatHoldsNoPinIsNotInTheScope() throws {
    let line =
      #"{"type": "Feature", "properties": {"uniterm:id": "trucks/l"}, "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}}"#
    let made = try perform(
      .clearScope(trucks), on: document([feature("trucks/1", "a", 1, 1), line]))

    XCTAssertEqual(try storedIDs(made.text), ["trucks/l"])
  }

  // MARK: The shown count

  /// Catches a count that disagrees with the reader's rule. A point off the globe is not shown, a
  /// MultiPoint's members and a collection's points count, other shapes show none, and the count
  /// stops at the limit. MapKit refuses a document with an off-globe point, so this rule is proven
  /// on bytes here and against the real reader in the applet's tests.
  func testTheShownCountFollowsTheReadersRule() throws {
    let off = feature(nil, "off", 5, 95)
    let offLon = feature(nil, "off", 200, 5)
    let multi =
      #"{"type": "Feature", "properties": {}, "geometry": {"type": "MultiPoint", "coordinates": [[1, 1], [2, 95], [3, 3]]}}"#
    let collection =
      #"{"type": "Feature", "properties": {}, "geometry": {"type": "GeometryCollection", "geometries": [{"type": "Point", "coordinates": [3, 3]}, {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}]}}"#
    let line =
      #"{"type": "Feature", "properties": {}, "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}}"#
    let text = document([
      feature(nil, "ok", 1, 1), off, offLon, multi, collection, line, feature(nil, "ok2", 2, 2),
    ])
    let add = PinEdit.add(
      GeoPin(id: "", coordinate: GeoCoordinate(latitude: 1, longitude: 1), label: "n"))

    XCTAssertEqual(try perform(add, on: text, limit: 100).outcome.shownBeforeAdded, 5)
    XCTAssertEqual(try perform(add, on: text, limit: 3).outcome.shownBeforeAdded, 3)
    XCTAssertEqual(try perform(add, on: text, limit: 5).outcome.shownBeforeAdded, 5)
    XCTAssertNil(try perform(add, on: text).outcome.shownBeforeAdded)

    XCTAssertTrue(try perform(add, on: text, limit: 5).outcome.addsPastLimit)
    XCTAssertTrue(try perform(add, on: text, limit: 3).outcome.addsPastLimit)
    XCTAssertFalse(try perform(add, on: text, limit: 6).outcome.addsPastLimit)

    let patch = PinEdit.patch(
      .position("0:0", GeoCoordinate(latitude: 1, longitude: 1)), PinPatch(label: .set("x")))

    XCTAssertNil(try perform(patch, on: text, limit: 100).outcome.shownBeforeAdded)
    XCTAssertFalse(try perform(patch, on: text, limit: 1).outcome.addsPastLimit)
  }

  /// Catches a known range that is ignored, which would walk a large document for every edit, and
  /// one that is trusted past what it settles. A range that puts every outcome on one side skips the
  /// walk. A range that leaves the answer open walks.
  func testAKnownRangeSettlesTheAnswerWithoutAWalkOnlyWhenItCan() throws {
    let text = document([feature(nil, "a", 1, 1), feature(nil, "b", 2, 2)])
    let add = PinEdit.add(
      GeoPin(id: "", coordinate: GeoCoordinate(latitude: 1, longitude: 1), label: "n"))

    func run(_ range: ClosedRange<Int>?, limit: Int) throws -> GeoJSONPatcher.Outcome {
      try GeoJSONPatcher.perform(add, on: Data(text.utf8), shownLimit: limit, knownShown: range)
    }

    let below = try run(0...1, limit: 5)

    XCTAssertFalse(below.addsPastLimit)
    XCTAssertNil(below.shownBeforeAdded, "a range below the limit walked the document")

    let over = try run(5...5, limit: 5)

    XCTAssertTrue(over.addsPastLimit)
    XCTAssertNil(over.shownBeforeAdded, "a range at the limit walked the document")

    let open = try run(0...9, limit: 5)

    XCTAssertEqual(open.shownBeforeAdded, 2, "an open range did not walk")
    XCTAssertFalse(open.addsPastLimit)

    XCTAssertEqual(try run(nil, limit: 5).shownBeforeAdded, 2)
  }

  /// Catches a set count that counts a pin the edit removes, or misses one it moves onto the globe.
  func testTheShownCountOfAScopedEditSkipsRemovedPinsAndCountsMovedOnes() throws {
    let text = document([
      feature("trucks/1", "a", 1, 1), feature("trucks/2", "b", 5, 95), feature(nil, "u", 3, 3),
    ])
    let edit = PinEdit.setScope(trucks, [pin("trucks/2", 4, 4), pin("trucks/new", 6, 6)])
    let made = try perform(edit, on: text, limit: 100)

    XCTAssertEqual(made.outcome.shownBeforeAdded, 2, "trucks/1 goes, trucks/2 moves on, u stays")
    XCTAssertEqual(made.outcome.added, 1)
    XCTAssertEqual(made.outcome.changed, 1)
    XCTAssertEqual(made.outcome.removed, 1)
  }

  // MARK: Model

  /// Catches any layout of cuts, patches, and appends that loses a feature or keeps one it should
  /// not. Seeded documents mix scope pins, user pins, and neighbours with similar IDs. The
  /// expected stored IDs come from the edit's meaning, and every feature outside the scope keeps
  /// its text.
  func testRandomScopedEditsMatchTheModel() throws {
    var state: UInt64 = 0x5EED

    func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407

      return Int((state >> 33) % UInt64(bound))
    }

    for iteration in 0..<400 {
      var features: [String] = []
      var ids: [String?] = []

      for index in 0..<next(9) {
        let id: String? = [nil, "trucks/\(next(6))", "trucks2/1", "drones/1"][next(4)]

        ids.append(id)
        features.append(feature(id, "f\(index)", Double(index), 1))
      }

      var seen = Set<String>()
      var listed: [ScopedPin] = []

      for _ in 0..<next(5) {
        let id = "trucks/\(next(8))"

        if seen.insert(id).inserted { listed.append(pin(id, Double(next(60)), 2)) }
      }

      let counts = Dictionary(grouping: ids.compactMap { $0 }, by: { $0 }).mapValues(\.count)
      let doubled = listed.contains { (counts[$0.id] ?? 0) > 1 }
      let clearing = next(4) == 0
      let text = document(features, separator: next(2) == 0 ? ",\n  " : ", ")
      let edit: PinEdit = clearing ? .clearScope(trucks) : .setScope(trucks, listed)

      if !clearing, doubled {
        XCTAssertThrowsError(try perform(edit, on: text), "iteration \(iteration)")
        continue
      }

      let made = try perform(edit, on: text)
      let names = Set(listed.map(\.id))
      var expected: [String] = []

      for id in ids {
        if let id, id.hasPrefix("trucks/") {
          if !clearing, names.contains(id) { expected.append(id) }
        } else {
          expected.append(id ?? "-")
        }
      }

      if !clearing {
        for pin in listed where !expected.contains(pin.id) { expected.append(pin.id) }
      }

      XCTAssertEqual(try storedIDs(made.text), expected, "iteration \(iteration): \(text)")

      for (index, id) in ids.enumerated() where id?.hasPrefix("trucks/") != true {
        XCTAssertTrue(made.text.contains(features[index]), "iteration \(iteration): \(index)")
      }
    }
  }
}
