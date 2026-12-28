import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

@MainActor
final class MapUncheckedRestoreTests: XCTestCase {
  /// Catches a restored map whose file could not be checked that follows its bookmark, loses the
  /// stored path or bookmark, offers no way to ask again, or asks again as if nobody had.
  func testAFileThatCouldNotBeCheckedIsAskedForAgain() async throws {
    let moved = try MovedFile(
      named: "pins.geojson",
      contents: Data(GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]).utf8))
    let sources = StallableSources()
    let description = MapViewerDescription(path: moved.path, bookmark: moved.bookmark)
    let applet = try MapViewerApplet(
      restoring: description.appletDescription(), directories: DirectoryResolver.testing(),
      sources: sources.resolver)
    let host = RecordingHost()

    applet.host = host
    addTeardownBlock { @MainActor in
      applet.close()
      try FileManager.default.removeItem(at: moved.folder)
    }

    applet.start(origin: .restore)
    await applet.opening?.value

    XCTAssertTrue(applet.canTryAgain)
    XCTAssertEqual(applet.filePinsShown.count, 0)
    XCTAssertEqual(applet.record.path, moved.path)
    XCTAssertEqual(applet.record.bookmark, moved.bookmark)

    sources.recover()
    applet.tryAgain()
    await applet.opening?.value

    XCTAssertEqual(applet.filePinsShown.count, 1)
    XCTAssertEqual(applet.record.path, moved.movedTo)
    XCTAssertTrue(sources.wasAskedAgain)
    XCTAssertFalse(applet.canTryAgain)
  }
}
