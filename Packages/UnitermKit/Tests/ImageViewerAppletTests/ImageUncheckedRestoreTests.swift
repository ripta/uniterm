import AppletKit
import DirectoryTestSupport
import ImageTestSupport
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

@MainActor
final class ImageUncheckedRestoreTests: XCTestCase {
  /// Catches a restored image whose file could not be checked that offers no way to ask again, or
  /// that loses its stored path or bookmark on the way.
  func testAFileThatCouldNotBeCheckedIsAskedForAgain() async throws {
    let moved = try MovedFile(named: "a.png", contents: ImageFixtures.png())
    let sources = StallableSources()
    let description = ImageViewerDescription(
      path: moved.path, kind: .file, bookmark: moved.bookmark)
    let applet = try ImageViewerApplet(
      restoring: description.appletDescription(), directories: DirectoryResolver.testing(),
      sources: sources.resolver)

    addTeardownBlock { @MainActor in
      applet.close()
      try FileManager.default.removeItem(at: moved.folder)
    }

    applet.start(origin: .restore)
    await applet.selected.loading?.value

    let tab = applet.selected

    guard case .problem(let message) = tab.phase else { return XCTFail("\(tab.phase)") }

    XCTAssertTrue(message.offersRetry)
    XCTAssertEqual(tab.record.path, moved.path)
    XCTAssertEqual(tab.record.bookmark, moved.bookmark)

    sources.recover()
    tab.retry(atUsersWord: true)
    await tab.loading?.value

    XCTAssertEqual(tab.record.path, moved.movedTo)
    XCTAssertTrue(sources.wasAskedAgain)
  }
}
