import AppletKit
import DirectoryTestSupport
import ImageTestSupport
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

@MainActor
final class ImageLookupLifeTests: XCTestCase {
  /// Catches an image held back by a stored bookmark whose drive does not answer, and a renewal of
  /// it that outlives the tab.
  func testAnImageShowsWhileItsBookmarkIsStillFollowed() async throws {
    let folder = try ImageFixtures.makeFolder()
    let file = try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: folder)
    let gate = LookupGate()
    let description = ImageViewerDescription(
      path: file.path, kind: .file, bookmark: try file.bookmarkData())
    let applet = try ImageViewerApplet(
      restoring: description.appletDescription(), directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: SourceLookups.testing().holdingFollows(at: gate)))

    addTeardownBlock { @MainActor in
      applet.close()
      try FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    applet.start(origin: .restore)

    let tab = applet.selected
    let deadline = ContinuousClock.now + .seconds(10)

    while tab.folder == nil, ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertNotNil(tab.folder)

    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    applet.close()

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }
}
