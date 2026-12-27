import AppletKit
import DirectoryTestSupport
import SourceTestSupport
import TableData
import XCTest

@testable import DataViewerApplet

@MainActor
final class DataUncheckedRestoreTests: XCTestCase {
  /// Catches a restored table whose file could not be checked that offers no way to ask again, or
  /// that loses its stored path, bookmark, or sort on the way.
  func testAFileThatCouldNotBeCheckedIsAskedForAgain() async throws {
    let moved = try MovedFile(named: "a.csv", contents: Data("n\n2\n1\n".utf8))
    let sources = StallableSources()
    let sort = SortSpec(column: .named("n"), ascending: true)
    let description = DataViewerDescription(
      path: moved.path, bookmark: moved.bookmark, sort: sort)
    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(), sources: sources.resolver)

    addTeardownBlock { @MainActor in
      applet.close()
      try FileManager.default.removeItem(at: moved.folder)
    }

    applet.start(origin: .restore)

    let offered = await eventually { applet.canTryAgain }

    XCTAssertTrue(offered)
    XCTAssertEqual(applet.selected.record.path, moved.path)
    XCTAssertEqual(applet.selected.record.bookmark, moved.bookmark)

    sources.recover()
    applet.tryAgain()

    let loaded = await eventually { applet.session.phase == .loaded }

    XCTAssertTrue(loaded)
    XCTAssertEqual(applet.selected.record.path, moved.movedTo)
    XCTAssertEqual(applet.selected.record.sort, sort)
    XCTAssertTrue(sources.wasAskedAgain)
  }
}
