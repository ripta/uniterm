import Foundation
import XCTest

@testable import GeoData

/// The listing the map gives a program, and the index it names a selected pin by. The listing must
/// agree with the patcher about what a position and a stored ID address, since a program passes an
/// entry straight back to an edit.
final class GeoJSONPatcherListingTests: XCTestCase {
  private let longID = String(repeating: "x", count: 65)

  private func feature(
    _ geometry: String, properties: String = "{}"
  ) -> String {
    #"{"type":"Feature","properties":\#(properties),"geometry":\#(geometry)}"#
  }

  private func collection(_ features: [String]) -> Data {
    Data(#"{"type":"FeatureCollection","features":[\#(features.joined(separator: ","))]}"#.utf8)
  }

  private func point(_ longitude: Double, _ latitude: Double) -> String {
    #"{"type":"Point","coordinates":[\#(longitude),\#(latitude)]}"#
  }

  private func multi(_ pairs: [(Double, Double)]) -> String {
    let members = pairs.map { "[\($0.0),\($0.1)]" }.joined(separator: ",")

    return #"{"type":"MultiPoint","coordinates":[\#(members)]}"#
  }

  private func address(of pin: ListedPin) -> PinAddress {
    pin.storedID.map(PinAddress.stored) ?? .position(pin.position, pin.coordinate)
  }

  /// A document of every shape an address can meet.
  private var mixed: Data {
    collection([
      feature(point(1, 2), properties: #"{"name":"Truck","uniterm:id":"trucks/7"}"#),
      feature(point(3, 4)),
      feature(multi([(5, 6), (7, 8), (9, 10)]), properties: #"{"name":"Trio"}"#),
      feature(multi([(11, 12)]), properties: #"{"uniterm:id":"solo"}"#),
      feature(
        #"{"type":"GeometryCollection","geometries":[\#(point(13, 14)),\#(multi([(15, 16), (17, 18)]))]}"#,
        properties: #"{"name":"Mixed"}"#),
      feature(
        #"{"type":"LineString","coordinates":[[0,0],[1,1]]}"#,
        properties: #"{"uniterm:id":"line"}"#),
      feature(point(19, 20), properties: #"{"uniterm:id":"twin"}"#),
      feature(point(21, 22), properties: #"{"uniterm:id":"twin"}"#),
      feature(point(23, 24), properties: #"{"uniterm:id":"\#(longID)"}"#),
      feature(multi([(25, 26), (200, 0), (27, 28)])),
      feature("null"),
      feature(point(29, 30), properties: "null"),
    ])
  }

  /// Catches a position that names a pin the patcher does not, which would send a program's edit to
  /// another pin or refuse it. Every listed address, an ID or a position, patches the pin it
  /// lists, and a pin the patcher cannot rewrite says so up front.
  func testEveryListedAddressEditsThePinItNames() throws {
    let data = mixed
    let pins = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(
      pins.map(\.position),
      [
        "0:0", "1:0", "2:0", "2:1", "2:2", "3:0", "4:0", "4:1", "4:2", "6:0", "7:0", "8:0", "9:0",
        "9:2", "11:0",
      ])

    for pin in pins {
      let patch = PinPatch(label: .set("edited"))

      if pin.editable {
        let result = try GeoJSONPatcher.apply(.patch(address(of: pin), patch), to: data)

        XCTAssertNotEqual(result, data, pin.position)
      } else {
        XCTAssertThrowsError(try GeoJSONPatcher.apply(.patch(address(of: pin), patch), to: data)) {
          guard case .notEditable? = $0 as? PinEditError else {
            return XCTFail("\(pin.position) gave \($0)")
          }
        }
      }
    }

    XCTAssertEqual(pins.filter { !$0.editable }.map(\.position), ["4:0", "4:1", "4:2"])
  }

  /// Catches an ID listed for a pin it does not name alone: a MultiPoint's, a geometry
  /// collection's, a duplicate's, one that no add-pin accepts, and one a shape with no pin holds.
  func testOnlyAPointWithAnIDNoOtherPinHoldsIsListedByID() throws {
    let pins = try GeoJSONPatcher.listing(of: mixed)
    let byPosition = Dictionary(uniqueKeysWithValues: pins.map { ($0.position, $0.storedID) })

    XCTAssertEqual(byPosition["0:0"], "trucks/7")
    XCTAssertNil(byPosition["3:0"] ?? nil, "a MultiPoint's member has no ID of its own")
    XCTAssertNil(byPosition["6:0"] ?? nil, "an ID two pins hold names neither")
    XCTAssertNil(byPosition["7:0"] ?? nil)
    XCTAssertNil(byPosition["8:0"] ?? nil, "a 65-byte ID cannot be passed to add-pin")
    XCTAssertEqual(pins.filter { $0.storedID != nil }.count, 1)
  }

  /// Catches an ID held by a LineString or a geometry collection that changes who is unique. A
  /// shape the reader shows no pin for blocks nothing, and a collection holds one pin for counting.
  func testWhoHoldsAnIDIsCountedAsThePatcherCountsIt() throws {
    let data = collection([
      feature(point(1, 2), properties: #"{"uniterm:id":"a"}"#),
      feature(
        #"{"type":"LineString","coordinates":[[0,0],[1,1]]}"#, properties: #"{"uniterm:id":"a"}"#),
      feature(point(3, 4), properties: #"{"uniterm:id":"b"}"#),
      feature(
        #"{"type":"GeometryCollection","geometries":[\#(point(5, 6))]}"#,
        properties: #"{"uniterm:id":"b"}"#),
    ])
    let pins = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(pins.map(\.storedID), ["a", nil, nil])
    XCTAssertEqual(GeoJSONPatcher.addressIndex(in: data).uniqueIDs, [0: "a"])

    XCTAssertNoThrow(
      try GeoJSONPatcher.apply(.patch(.stored("a"), PinPatch(label: .set("x"))), to: data))
  }

  /// Catches an index that disagrees with the listing, or with the editable set the map has always
  /// computed. A selected pin must get the address a listing gives it.
  func testTheIndexAgreesWithTheListing() throws {
    let data = mixed
    let index = GeoJSONPatcher.addressIndex(in: data)
    let pins = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(index.editable, [0, 1, 2, 3, 6, 7, 8, 9, 11])
    XCTAssertEqual(index.editable, GeoJSONPatcher.editableOrdinals(in: data))
    XCTAssertEqual(index.uniqueIDs, [0: "trucks/7"])

    for pin in pins where pin.storedID != nil {
      let ordinal = Int(pin.position.split(separator: ":")[0])
      XCTAssertEqual(index.uniqueIDs[ordinal ?? -1], pin.storedID)
    }

    XCTAssertEqual(GeoJSONPatcher.addressIndex(in: Data("not json".utf8)), .empty)
  }

  /// Catches an address for a point in a nested geometry collection that edits another pin, and a
  /// listing that counts the nested members differently from the patcher. The patcher never
  /// rewrites a collection's points, so every nested address is refused as not editable and the
  /// document stays as it was.
  func testANestedCollectionsAddressesAreRefusedAndEditNothingElse() throws {
    let data = collection([
      feature(point(1, 2)),
      feature(
        #"{"type":"GeometryCollection","geometries":[\#(point(3, 4)),{"type":"GeometryCollection","geometries":[\#(point(5, 6)),\#(multi([(7, 8), (9, 10)]))]},\#(point(11, 12))]}"#
      ),
      feature(point(13, 14)),
    ])
    let pins = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(
      pins.map(\.position), ["0:0", "1:0", "1:1", "1:2", "1:3", "1:4", "2:0"])
    XCTAssertEqual(pins.filter { !$0.editable }.map(\.position).count, 5)

    for pin in pins where !pin.editable {
      XCTAssertThrowsError(
        try GeoJSONPatcher.apply(.delete(address(of: pin)), to: data), pin.position
      ) {
        guard case .notEditable? = $0 as? PinEditError else { return XCTFail("\($0)") }
      }
    }

    let result = try GeoJSONPatcher.apply(.delete(address(of: pins[6])), to: data)

    XCTAssertFalse(String(decoding: result, as: UTF8.self).contains("[13.0"))
    XCTAssertTrue(String(decoding: result, as: UTF8.self).contains("[11.0,12.0]"))
  }

  /// Catches a point off the globe that shifts the index of the members after it. The listing and
  /// the patcher both count it, so the address of the member after it removes that member and
  /// leaves the other two.
  func testAMemberAfterAnOffGlobePointIsAddressedByItsFileIndex() throws {
    let data = collection([feature(multi([(25, 26), (200, 0), (27, 28)]))])
    let pins = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(pins.map(\.position), ["0:0", "0:2"])

    let result = String(
      decoding: try GeoJSONPatcher.apply(.delete(address(of: pins[1])), to: data), as: UTF8.self)

    XCTAssertTrue(result.contains("[25.0,26.0]") || result.contains("[25,26]"), result)
    XCTAssertTrue(result.contains("[200"), result)
    XCTAssertFalse(result.contains("27"), result)
  }

  /// Catches a bare Feature or bare geometry document that the reader numbers differently from the
  /// listing. Either is one object at ordinal 0.
  func testABareFeatureOrGeometryIsOrdinalZero() throws {
    let bareFeature = Data(feature(multi([(1, 2), (3, 4)])).utf8)
    let bareGeometry = Data(point(5, 6).utf8)

    XCTAssertEqual(try GeoJSONPatcher.listing(of: bareFeature).map(\.position), ["0:0", "0:1"])
    XCTAssertEqual(try GeoJSONPatcher.listing(of: bareGeometry).map(\.position), ["0:0"])

    let result = try GeoJSONPatcher.apply(
      .patch(
        .position("0:1", GeoCoordinate(latitude: 4, longitude: 3)), PinPatch(label: .set("x"))),
      to: bareFeature)

    XCTAssertNotEqual(result, bareFeature)
  }

  /// Catches a label the reader would show differently, or one that is not cut. The label follows
  /// the reader's rule, falls back to the coordinate, and never passes 1,024 bytes.
  func testLabelsFollowTheReaderAndAreCutAtACharacter() throws {
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
    let long = String(repeating: family, count: 200)
    let data = collection([
      feature(point(1, 2), properties: #"{"name":"  ","title":"From title"}"#),
      feature(point(3, 4)),
      feature(point(5, 6), properties: #"{"name":"\#(long)"}"#),
    ])
    let pins = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(pins[0].label, "From title")
    XCTAssertEqual(pins[1].label, "4.00000, 3.00000")
    XCTAssertLessThanOrEqual(pins[2].label.utf8.count, GeoJSONPatcher.maxListedLabelBytes)
    XCTAssertGreaterThan(pins[2].label.utf8.count, GeoJSONPatcher.maxListedLabelBytes - 25)
    XCTAssertTrue(pins[2].label.hasPrefix(family))
    XCTAssertEqual(pins[2].label, String(repeating: family, count: pins[2].label.count))
  }

  /// Catches a listing that stops at the map's display bound. The document bound is the only one.
  func testAListingPassesTheDisplayBound() throws {
    let features = (0..<10_050).map { feature(point(Double($0 % 170), Double($0 % 80))) }
    let pins = try GeoJSONPatcher.listing(of: collection(features))

    XCTAssertEqual(pins.count, 10_050)
    XCTAssertEqual(pins.last?.position, "10049:0")
  }

  /// Catches a listing that keeps scanning for a caller nobody waits for.
  func testACancelledListingStops() async {
    let features = (0..<2_000).map { feature(point(Double($0 % 170), Double($0 % 80))) }
    let data = collection(features)

    let task = Task { () -> Bool in
      while !Task.isCancelled { await Task.yield() }

      do {
        _ = try GeoJSONPatcher.listing(of: data)
        return false
      } catch is CancellationError {
        return true
      } catch {
        return false
      }
    }

    task.cancel()

    let stopped = await task.value

    XCTAssertTrue(stopped)
  }

  /// Catches a document the span reader refuses that still yields a listing, which would hide a
  /// failure behind an empty page.
  func testAnUnreadableDocumentThrowsWithItsOffset() {
    XCTAssertThrowsError(
      try GeoJSONPatcher.listing(of: Data(#"{"type": "FeatureCollection", "features": [{"#.utf8))
    ) {
      XCTAssertTrue($0 is JSONSpanError)
    }
  }

  // MARK: Paging

  private func pin(_ index: Int, label: String = "") -> ListedPin {
    ListedPin(
      position: "\(index):0", storedID: nil, coordinate: GeoCoordinate(latitude: 1, longitude: 2),
      label: label, editable: true)
  }

  /// Catches a page that skips or repeats a pin, one that passes the byte budget, one that passes
  /// the entry count, and one that holds nothing for a pin too big for the budget.
  func testPagesCoverTheListingExactlyOnceWithinBudget() {
    let pins = (0..<500).map { pin($0, label: String(repeating: "a", count: 1_000 + $0 % 7)) }
    var offset = 0
    var covered = 0

    while offset < pins.count {
      let range = ListedPinPaging.page(of: pins, from: offset)
      let cost = pins[range].reduce(0) { $0 + ListedPinPaging.cost(of: $1) }

      XCTAssertEqual(range.lowerBound, offset)
      XCTAssertFalse(range.isEmpty)
      XCTAssertLessThanOrEqual(cost, ListedPinPaging.pageBudgetBytes)
      XCTAssertLessThanOrEqual(range.count, ListedPinPaging.maxEntries)

      covered += range.count
      offset = range.upperBound
    }

    XCTAssertEqual(covered, 500)

    let many = (0..<3_000).map { pin($0) }

    XCTAssertEqual(
      ListedPinPaging.page(of: many, from: 0, budget: .max).count, ListedPinPaging.maxEntries)
    XCTAssertLessThan(ListedPinPaging.page(of: many, from: 0).count, ListedPinPaging.maxEntries)

    let big = [pin(0, label: "x")]

    XCTAssertEqual(ListedPinPaging.page(of: big, from: 0, budget: 1), 0..<1)
    XCTAssertTrue(ListedPinPaging.page(of: big, from: 1).isEmpty)
    XCTAssertTrue(ListedPinPaging.page(of: big, from: 9).isEmpty)
  }
}
