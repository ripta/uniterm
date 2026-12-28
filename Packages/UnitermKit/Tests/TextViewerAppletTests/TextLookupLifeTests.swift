import AppletKit
import DirectoryTestSupport
import SourceTestSupport
import XCTest

@testable import TextViewerApplet

@MainActor
final class TextLookupLifeTests: XCTestCase {
  /// Catches a page held back by a stored bookmark whose drive does not answer, and a renewal of it
  /// that outlives the tab.
  func testAPageOpensWhileItsBookmarkIsStillFollowed() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-text-life-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let file = folder.appendingPathComponent("a.md")

    try Data("hello\n".utf8).write(to: file)

    let gate = LookupGate()
    let description = TextViewerDescription(path: file.path, bookmark: try file.bookmarkData())
    let applet = try TextViewerApplet(
      restoring: description.appletDescription(), settings: Harness.settings(),
      directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: SourceLookups.testing().holdingFollows(at: gate)))

    addTeardownBlock { @MainActor in
      applet.close()
      try FileManager.default.removeItem(at: folder)
    }

    applet.start(origin: .restore)

    let shown = await Harness.eventually { applet.selected.content.body == .markdown }

    XCTAssertTrue(shown, "\(applet.selected.content.body)")

    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    applet.close()

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }
}
