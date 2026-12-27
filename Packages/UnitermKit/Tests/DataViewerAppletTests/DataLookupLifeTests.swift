import AppletKit
import DirectoryTestSupport
import SourceTestSupport
import TableData
import XCTest

@testable import DataViewerApplet

@MainActor
final class DataLookupLifeTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-data-life-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  private func write(_ name: String) throws -> URL {
    let file = folder.appendingPathComponent(name)

    try Data("n\n1\n".utf8).write(to: file)

    return file
  }

  private func restored(
    _ file: URL, bookmark: Data, sources: SourceResolver
  ) throws -> DataViewerApplet {
    let description = DataViewerDescription(path: file.path, bookmark: bookmark)
    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(), sources: sources)

    addTeardownBlock { @MainActor in applet.close() }
    applet.start(origin: .restore)

    return applet
  }

  /// Catches a table held back by a stored bookmark whose drive does not answer, a late renewal
  /// that names the old file for the new one, and a renewal that outlives the tab.
  func testATableShowsWhileItsBookmarkIsStillFollowed() async throws {
    let file = try write("a.csv")
    let gate = LookupGate()
    let applet = try restored(
      file, bookmark: try file.bookmarkData(),
      sources: SourceResolver(lookups: SourceLookups.testing().holdingFollows(at: gate)))

    let loaded = await eventually { applet.session.phase == .loaded }

    XCTAssertTrue(loaded)

    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    applet.close()

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }

  /// Catches a renewal of the old file's bookmark that lands after another file took the tab.
  func testALateRenewalDoesNotReplaceTheBookmarkOfANewerFile() async throws {
    let old = try write("old.csv")
    let next = try write("next.csv")

    // The stored bookmark names another file, so the renewal has a new one to store.
    let other = try write("other.csv")
    let gate = LookupGate()
    let applet = try restored(
      old, bookmark: try other.bookmarkData(),
      sources: SourceResolver(lookups: SourceLookups.testing().holdingFollows(at: gate)))
    let loaded = await eventually { applet.session.phase == .loaded }
    let arrived = await reached(gate)

    XCTAssertTrue(loaded)
    XCTAssertTrue(arrived)

    try await applet.beginAsideLoad(in: applet.selected, of: next, startDirectory: folder.path)
      .value

    let kept = applet.selected.record.bookmark

    await gate.release()
    await applet.selected.bookmarkRenewal.task?.value

    XCTAssertNotNil(kept)
    XCTAssertEqual(applet.selected.record.path, next.path)
    XCTAssertEqual(applet.selected.record.bookmark, kept)
  }

  /// Catches a damaged bookmark taken for a drive that did not answer, which offers a Try Again
  /// that can never work.
  func testADamagedBookmarkOfAMissingFileSaysItIsMissing() async throws {
    let gone = folder.appendingPathComponent("gone.csv")
    let applet = try restored(gone, bookmark: Data("junk".utf8), sources: .testing())

    let failed = await eventually {
      if case .failed = applet.session.phase { return true }

      return false
    }

    XCTAssertTrue(failed)
    XCTAssertFalse(applet.canTryAgain)
  }

  /// Catches a tab that still counts its old file as unanswered after another one loaded aside.
  func testAnAsideLoadForgetsThatTheOldFileWasNotAnswered() async throws {
    let old = try write("old.csv")
    let next = try write("next.csv")
    let applet = try restored(old, bookmark: try old.bookmarkData(), sources: .testing())

    let loaded = await eventually { applet.session.phase == .loaded }

    XCTAssertTrue(loaded)

    applet.selected.lookupUnanswered = true

    try await applet.beginAsideLoad(in: applet.selected, of: next, startDirectory: folder.path)
      .value

    XCTAssertFalse(applet.selected.lookupUnanswered)
  }
}
