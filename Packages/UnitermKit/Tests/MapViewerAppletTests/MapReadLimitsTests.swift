import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// The point bound the pane holds applies to the read that follows an edit, as it does to the
/// read that opens a file.
@MainActor
final class MapReadLimitsTests: XCTestCase {
  /// Catches an edit's read-back that ignores the pane's point bound. With the bound at two, a file
  /// of two points shows two. An added pin goes past the bound, so the map still shows two after the
  /// read of the edited document, and it says the file has more points than it shows.
  func testTheReadAfterAnEditUsesThePanesPointBound() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "two.geojson",
      GeoFixtures.collection([GeoFixtures.point("A", 1, 1), GeoFixtures.point("B", 2, 2)]))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    applet.host = host
    applet.limits.maxPoints = 2
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    XCTAssertEqual(applet.filePinsShown.count, 2)

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await applet.editing?.value

    XCTAssertEqual(applet.filePinsShown.count, 2, "the read after the edit showed the extra pin")
    XCTAssertTrue(
      applet.statusNotices.contains { $0.text.contains("more than 2 points") },
      "\(applet.statusNotices.map(\.text))")
  }
}
