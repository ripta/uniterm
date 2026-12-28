import AppletKit
import DirectoryTestSupport
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// What the map viewer publishes for the Pane Inspector, at pane level. The pins are never
/// published, only how many the file gave.
@MainActor
final class MapViewerInspectionTests: XCTestCase {
  private func fields(_ applet: MapViewerApplet) -> [String: AppletInspectionField.Value] {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections() {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a pane that publishes no region, style, or file state. The region is a record, the
  /// style is its stored name, and a pane with no file holds no failure and no file pins.
  func testItPublishesTheRegionTheStyleAndTheFileState() throws {
    let region = try XCTUnwrap(
      GeoRegion(
        center: GeoCoordinate(latitude: 10, longitude: 20),
        span: GeoSpan(latitudeDelta: 1, longitudeDelta: 2)))

    let description = MapViewerDescription(
      region: region, style: .satellite, path: "/synthetic/places.geojson")

    let applet = try MapViewerApplet(
      restoring: description.appletDescription(), directories: DirectoryResolver.testing(),
      sources: .testing())

    let shown = fields(applet)

    XCTAssertEqual(shown["path"], .text("/synthetic/places.geojson"))
    XCTAssertEqual(shown["style"], .text("satellite"))
    XCTAssertEqual(shown["file-pins"], .text("0"))
    XCTAssertEqual(shown["file-failure"], AppletInspectionField.Value.none)
    XCTAssertEqual(shown["tile-failure"], AppletInspectionField.Value.none)

    guard case .json(.object(let record))? = shown["region"] else {
      return XCTFail("the region is not a record: \(String(describing: shown["region"]))")
    }

    XCTAssertFalse(record.isEmpty)
    XCTAssertEqual(applet.inspectionSections(), applet.inspectionSections())
    XCTAssertEqual(applet.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
  }
}
