import AppletKit
import GeoData
import XCTest

@testable import MapViewerApplet

/// The saved payload. ADR-06 makes the applet own its version and refuse what it cannot read.
final class MapViewerDescriptionTests: XCTestCase {
  private let region = GeoRegion(
    center: GeoCoordinate(latitude: 37.5, longitude: -122.25),
    span: GeoSpan(latitudeDelta: 0.5, longitudeDelta: 0.75))

  private var full: MapViewerDescription {
    MapViewerDescription(
      startDirectory: "/work", region: region, style: .hybrid, fileAccent: "mauve",
      path: "/work/places.geojson", bookmark: Data([1, 2, 3]))
  }

  /// Catches a payload that loses a field on the way to the layout file. The round trip keeps
  /// every field, including the ones only later sources write.
  func testEveryFieldSurvivesARoundTripThroughTheLayoutJSON() throws {
    let description = try full.appletDescription()

    XCTAssertEqual(description.type, "map-viewer")
    XCTAssertEqual(description.version, 1)

    let data = try JSONEncoder().encode(description)
    let decoded = try JSONDecoder().decode(AppletDescription.self, from: data)

    XCTAssertEqual(try MapViewerDescription.decode(decoded), full)
  }

  /// Catches a stored key that is added, dropped, or renamed without a deliberate edit. The keys
  /// are the contract with every layout file users already have. Adding one bumps the version.
  func testThePayloadKeysAreTheStoredContract() throws {
    guard case .object(let fields) = try full.appletDescription().payload else {
      return XCTFail("not an object")
    }

    XCTAssertEqual(
      Set(fields.keys),
      ["startDirectory", "region", "style", "fileAccent", "path", "bookmark"])

    XCTAssertEqual(fields["style"], .string("hybrid"))

    guard case .object(let stored)? = fields["region"],
      case .object(let center)? = stored["center"], case .object(let span)? = stored["span"]
    else { return XCTFail("the region has no center and span") }

    XCTAssertEqual(Set(stored.keys), ["center", "span"])
    XCTAssertEqual(Set(center.keys), ["latitude", "longitude"])
    XCTAssertEqual(Set(span.keys), ["latitudeDelta", "longitudeDelta"])
  }

  /// Catches an empty pane that forgets where it started, and a fresh pane whose payload holds a
  /// pin source it never had. The style is always written.
  func testAnEmptyPaneStoresItsStartDirectoryAndNothingElse() throws {
    let empty = try MapViewerDescription(startDirectory: "/work").appletDescription()

    guard case .object(let fields) = empty.payload else { return XCTFail("not an object") }

    XCTAssertEqual(Set(fields.keys), ["startDirectory", "style"])
    XCTAssertEqual(try MapViewerDescription.decode(empty).startDirectory, "/work")
    XCTAssertEqual(try MapViewerDescription.decode(empty).style, .standard)
  }

  /// Catches a stored style from a newer build that makes the pane unreadable. It shows the
  /// standard map. The next save writes `standard`, which is why a build adding a style bumps
  /// the version.
  func testAnUnknownStyleIsTheStandardMapAndNotDamage() throws {
    let description = AppletDescription(
      type: "map-viewer", version: 1, payload: .object(["style": .string("terrain")]))

    XCTAssertEqual(try MapViewerDescription.decode(description).style, .standard)
  }

  /// Catches a payload without a style or a count that is refused, as a layout written by a
  /// source that never filled them would be.
  func testAbsentKeysTakeTheirDefaults() throws {
    let description = AppletDescription(type: "map-viewer", version: 1, payload: .object([:]))
    let decoded = try MapViewerDescription.decode(description)

    XCTAssertEqual(decoded, MapViewerDescription())
  }

  /// Catches a newer payload that is read as if it were this version, which would drop its fields
  /// on the next save, and a description of another type.
  func testANewerVersionAndAnotherTypeAreRefused() {
    let newer = AppletDescription(type: "map-viewer", version: 2, payload: .object([:]))

    XCTAssertThrowsError(try MapViewerDescription.decode(newer)) {
      XCTAssertEqual($0 as? AppletRestoreError, .newerVersion(found: 2, supported: 1))
    }

    let other = AppletDescription(type: "data-viewer", version: 1, payload: .object([:]))

    XCTAssertThrowsError(try MapViewerDescription.decode(other)) {
      XCTAssertEqual(
        $0 as? AppletRestoreError, .wrongType(expected: "map-viewer", found: "data-viewer"))
    }
  }

  /// Catches a payload from a build that kept command layers being refused or read for a count. A
  /// version 1 payload that still holds the retired count decodes, whatever the count, and the
  /// writer omits it.
  func testAPayloadHoldingTheRetiredLayerCountDecodesAndTheWriterOmitsIt() throws {
    for count in [0, 2, -1] {
      let old = AppletDescription(
        type: "map-viewer", version: 1,
        payload: .object([
          "startDirectory": .string("/work"), "commandLayerCount": .number(Double(count)),
        ]))
      let decoded = try MapViewerDescription.decode(old)

      XCTAssertEqual(decoded.startDirectory, "/work", "count \(count)")

      guard case .object(let fields) = try decoded.appletDescription().payload else {
        return XCTFail("not an object")
      }

      XCTAssertNil(fields["commandLayerCount"], "count \(count)")
    }
  }

  /// Catches a damaged payload that restores. A wrong shape, a relative path, and an out-of-range
  /// region are all corrupt.
  func testADamagedPayloadIsCorrupt() {
    let badRegion = JSONValue.object([
      "center": .object(["latitude": .number(95), "longitude": .number(0)]),
      "span": .object(["latitudeDelta": .number(1), "longitudeDelta": .number(1)]),
    ])

    for payload in [
      JSONValue.string("x"), .object(["path": .number(3)]), .object(["path": .string("rel.json")]),
      .object(["startDirectory": .string("rel")]), .object(["region": badRegion]),
      .object(["style": .number(3)]),
    ] {
      let description = AppletDescription(type: "map-viewer", version: 1, payload: payload)

      XCTAssertThrowsError(try MapViewerDescription.decode(description)) {
        guard case .corrupt? = $0 as? AppletRestoreError else {
          return XCTFail("expected corrupt for \(payload)")
        }
      }
    }
  }

  /// Catches an unsaved-pins part that fails to decode and takes the restore with it. The step
  /// decodes the base64 document itself. A part that is not base64 gives no unsaved pins and no
  /// error, a good one gives the exact bytes, and a payload that cannot be read still throws.
  func testTheStepDecodesTheUnsavedDocumentAndForgivesOnlyThatPart() throws {
    let base = try MapViewerDescription(startDirectory: "/work").appletDescription()

    func described(_ undo: JSONValue) -> AppletDescription {
      AppletDescription(
        type: base.type, version: base.version, payload: base.payload,
        undoState: AppletUndoState(undo))
    }

    let document = Data(#"{"type":"FeatureCollection","features":[]}"#.utf8)

    let good = try MapRestoreValue(
      described(.object([MapTab.unsavedKey: .string(document.base64EncodedString())])))

    XCTAssertEqual(good.unsaved?.document, document)

    let bad = try MapRestoreValue(
      described(.object([MapTab.unsavedKey: .string("%% not base64 %%")])))

    XCTAssertNil(bad.unsaved)
    XCTAssertEqual(bad.record.startDirectory, "/work")

    XCTAssertThrowsError(
      try MapRestoreValue(
        AppletDescription(type: base.type, version: base.version, payload: .string("x"))))
  }

  /// Catches a test of the first character, which reads a name in `/` that starts with a combining
  /// mark as a relative path and refuses the pane.
  func testAMarkedNameInTheRootIsAnAbsolutePath() throws {
    for field in ["path", "startDirectory"] {
      var fields: [String: JSONValue] = [
        "startDirectory": .string("/data"), "style": .string("standard"),
      ]

      fields[field] = .string("/\u{301}x")

      let entry = JSONValue.object(fields)

      XCTAssertNoThrow(try MapViewerDescription.decode(entry: entry), field)
    }
  }
}
