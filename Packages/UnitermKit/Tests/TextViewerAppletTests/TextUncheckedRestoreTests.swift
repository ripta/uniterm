import AppletKit
import DirectoryTestSupport
import SourceTestSupport
import XCTest

@testable import TextViewerApplet

@MainActor
final class TextUncheckedRestoreTests: XCTestCase {
  /// Catches a restored page whose file could not be checked that loses its stored path or
  /// bookmark, or whose Try Again reads the stored path alone and never looks for the moved file.
  func testAFileThatCouldNotBeCheckedIsAskedForAgain() async throws {
    let moved = try MovedFile(named: "a.txt", contents: Data("hello\n".utf8))
    let sources = StallableSources()
    let description = TextViewerDescription(path: moved.path, bookmark: moved.bookmark)
    let applet = try TextViewerApplet(
      restoring: description.appletDescription(), settings: Harness.settings(),
      directories: DirectoryResolver.testing(), sources: sources.resolver)

    addTeardownBlock { @MainActor in
      applet.close()
      try FileManager.default.removeItem(at: moved.folder)
    }

    applet.start(origin: .restore)

    let failed = await Harness.eventually {
      guard case .message(let text, _, _) = applet.selected.content.body else { return false }

      return text.contains("could not be checked")
    }

    XCTAssertTrue(failed)
    XCTAssertEqual(applet.selected.record.path, moved.path)
    XCTAssertEqual(applet.selected.record.bookmark, moved.bookmark)

    sources.recover()
    applet.selected.content.onTryAgain?()

    let followed = await Harness.eventually {
      applet.selected.record.path == moved.movedTo
    }

    XCTAssertTrue(followed)
    XCTAssertTrue(sources.wasAskedAgain)
  }
}
