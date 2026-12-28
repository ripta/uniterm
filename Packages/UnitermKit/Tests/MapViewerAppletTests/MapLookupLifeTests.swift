import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// What becomes of a map's lookups when the file or the tab they were made for is gone.
@MainActor
final class MapLookupLifeTests: XCTestCase {
  private var scratch: GeoScratch!

  override func setUpWithError() throws {
    scratch = try GeoScratch(self)
  }

  private func write(_ name: String, label: String) throws -> URL {
    try scratch.write(name, GeoFixtures.collection([GeoFixtures.point(label, 5, 5)]))
  }

  private func applet(_ lookups: SourceLookups) -> MapViewerApplet {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups))

    addTeardownBlock { @MainActor in applet.close() }

    return applet
  }

  private func shown(_ file: URL, in applet: MapViewerApplet) async {
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
  }

  /// Catches a chosen file that was replaced while it was looked at, reported as one that could not
  /// be checked.
  func testAReplacedAsideLoadIsCancelledNotUnchecked() async throws {
    let first = try write("first.geojson", label: "F")
    let held = try write("held.geojson", label: "H")
    let next = try write("next.geojson", label: "N")
    let gate = LookupGate()
    let applet = applet(SourceLookups.testing().holdingLooks(of: held.path, at: gate))

    await shown(first, in: applet)

    let replaced = applet.beginAsideLoad(of: held, startDirectory: scratch.url.path)
    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    let second = applet.beginAsideLoad(of: next, startDirectory: scratch.url.path)

    do {
      try await replaced.value
      XCTFail("the replaced load ran")
    } catch {
      XCTAssertTrue(error is CancellationError, "\(error)")
    }

    try await second.value
  }

  /// A map whose file left its path, with the check's follow of the bookmark held.
  private func checking(_ gate: LookupGate) async throws -> MapViewerApplet {
    let file = try write("a.geojson", label: "A")
    let applet = applet(SourceLookups.testing().holdingFollows(at: gate))

    await shown(file, in: applet)
    XCTAssertNotNil(applet.record.bookmark)

    try FileManager.default.removeItem(at: file)
    applet.fileChangedOnDisk()

    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    return applet
  }

  /// Catches a check of the old file that stays in its drive's line, or concludes something of the
  /// new one, once another file has the tab.
  func testAnotherFileWithdrawsTheCheckReadOfTheOldOne() async throws {
    let first = try write("a.geojson", label: "A")
    let second = try write("b.geojson", label: "B")
    let reads = DriveReads()
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: .testing(), reads: reads))

    addTeardownBlock { @MainActor in applet.close() }
    await shown(first, in: applet)

    var found = stat()

    XCTAssertEqual(stat(first.path, &found), 0)

    let held = await HeldDrive(reads, device: FileIdentity(found).device)

    applet.fileChangedOnDisk()
    await until { reads.waiting == 1 }

    applet.replaceSource(with: second, startDirectory: scratch.url.path)

    // The check has ended, and only the new file's load waits.
    await until { applet.selected.checkingDisk == nil && reads.waiting == 1 }

    await held.release()
    await applet.opening?.value

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["B"])
    XCTAssertFalse(applet.selected.isDirty)
    await until { reads.held == 0 }
  }

  private func until(
    _ done: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let deadline = ContinuousClock.now + .seconds(10)

    while !done(), ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertTrue(done(), "never happened", file: file, line: line)
  }

  /// Catches a closed tab whose check keeps a lookup, and with it a helper's place.
  func testAClosedTabWithdrawsItsTrashCheck() async throws {
    let gate = LookupGate()
    let applet = try await checking(gate)

    applet.close()

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }

  /// Catches a check of the old file that keeps its lookup after Save As gave the tab another one.
  func testSaveAsWithdrawsTheTrashCheckOfTheOldPath() async throws {
    let gate = LookupGate()
    let applet = try await checking(gate)
    let chosen = scratch.url.appendingPathComponent("saved.geojson", isDirectory: false)

    applet.chooseSaveLocation = { _, _ in chosen }

    let saved = await applet.saveAs()
    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(saved)
    XCTAssertTrue(withdrawn)
  }

  /// Catches a check of one file that keeps its lookup after another file takes the tab.
  func testANewFileWithdrawsTheTrashCheckOfTheOldOne() async throws {
    let gate = LookupGate()
    let applet = try await checking(gate)

    applet.replaceSource(
      with: try write("b.geojson", label: "B"), startDirectory: scratch.url.path)

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }

  /// Catches a closed tab that keeps renewing its bookmark.
  func testAClosedTabWithdrawsItsBookmarkRenewal() async throws {
    let file = try write("a.geojson", label: "A")
    let gate = LookupGate()
    let applet = applet(.testing())

    await shown(file, in: applet)

    let held = SourceResolver(
      lookups: SourceLookups.testing().holdingLooks(of: file.path, at: gate))

    applet.selected.renewalResolver = { await held.resolve(path: $0, bookmark: $1) }
    applet.fileChangedOnDisk()

    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    applet.close()

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }

  /// Catches a map held back by a stored bookmark whose drive does not answer, and a renewal of it
  /// that outlives the tab.
  func testAMapShowsWhileItsBookmarkIsStillFollowed() async throws {
    let file = try write("a.geojson", label: "A")
    let gate = LookupGate()
    let description = MapViewerDescription(path: file.path, bookmark: try file.bookmarkData())
    let applet = try MapViewerApplet(
      restoring: description.appletDescription(), directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: SourceLookups.testing().holdingFollows(at: gate)))

    addTeardownBlock { @MainActor in applet.close() }
    applet.start(origin: .restore)

    let deadline = ContinuousClock.now + .seconds(10)

    while applet.filePinsShown.isEmpty, ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertEqual(applet.filePinsShown.count, 1)

    let arrived = await reached(gate)

    XCTAssertTrue(arrived)

    applet.close()

    let withdrawn = await reached(gate, withdrawn: true, timeout: .seconds(2))

    XCTAssertTrue(withdrawn)
  }
}
