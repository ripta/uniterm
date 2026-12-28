import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import GeoData
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest
import os

@testable import MapViewerApplet

/// A map whose file could not be looked at again, and what asking again or opening another file
/// does to what the tab holds.
@MainActor
final class MapTryAgainTests: XCTestCase {
  private var applets: [MapViewerApplet] = []

  /// An applet holds its host weakly, and a save's waits and questions go through it.
  private var hosts: [RecordingHost] = []

  override func tearDown() async throws {
    for applet in applets { applet.close() }
  }

  /// Catches a Try Again that drops pins added since the failed look without asking.
  func testTryAgainAsksBeforeItDropsPinsAddedSinceTheFailedLook() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "pins.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let source = SourceFile(file) { again in
      if !again { throw SourceUncheckedError(file: file, reason: "The drive did not answer.") }

      return nil
    }
    let applet = MapViewerApplet.opening(
      source, startDirectory: scratch.url.path, directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()
    applet.host = host
    applets.append(applet)

    await applet.opening?.value
    XCTAssertTrue(applet.canTryAgain)

    applet.addPin(at: GeoCoordinate(latitude: 3, longitude: 3))
    await applet.editing?.value

    let added = try XCTUnwrap(applet.document)

    host.answer = false
    applet.tryAgain()
    await applet.asking?.value
    await applet.opening?.value

    XCTAssertEqual(applet.document, added, "the pins went without a yes")
    XCTAssertEqual(host.confirmations.map(\.confirmTitle), ["Discard and Try Again"])
    XCTAssertTrue(applet.canTryAgain, "a refusal took the offer away")

    host.answer = true
    applet.tryAgain()
    await applet.asking?.value
    await applet.opening?.value

    XCTAssertEqual(applet.document, try Data(contentsOf: file))
    XCTAssertEqual(host.confirmations.count, 2)
  }

  /// Catches a Try Again of a restored map, whose file was found and then could not be read, that
  /// moves the map off the region it was saved with.
  func testTryingAgainAfterAReadGotNoAnswerKeepsTheSavedRegion() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "a.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let region = try XCTUnwrap(
      GeoRegion(
        center: GeoCoordinate(latitude: 40, longitude: 40),
        span: GeoSpan(latitudeDelta: 2, longitudeDelta: 2)))
    let answers = OSAllocatedUnfairLock(initialState: false)
    let real = FolderAccess.testing()
    var lookups = SourceLookups.testing()

    lookups.folders = real
    lookups.folders.open = { path, ask in
      guard answers.withLock({ $0 }) else {
        return .failure(.unchecked(path: path, reason: "The drive did not answer."))
      }

      return await real.open(path, ask)
    }

    let applet = try MapViewerApplet(
      restoring: MapViewerDescription(region: region, path: file.path).appletDescription(),
      directories: DirectoryResolver.testing(), sources: SourceResolver(lookups: lookups))
    let host = RecordingHost()

    applet.host = host
    hosts.append(host)
    applets.append(applet)
    applet.start(origin: .restore)
    await applet.opening?.value

    XCTAssertTrue(applet.canTryAgain)

    answers.withLock { $0 = true }
    applet.tryAgain()
    await applet.opening?.value

    XCTAssertEqual(applet.document, try Data(contentsOf: file))
    XCTAssertEqual(applet.selected.record.region, region)
  }

  private func until(_ done: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)

    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }

    XCTAssertTrue(done())
  }

  /// A map whose second look got no answer, with one pin added since.
  private func unread() async throws -> (applet: MapViewerApplet, scratch: GeoScratch, file: URL) {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "a.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let applet = MapViewerApplet.opening(
      SourceFile(file) { again in
        if !again { throw SourceUncheckedError(file: file, reason: "The drive did not answer.") }

        return try CheckedFixture.open(file)
      }, startDirectory: scratch.url.path, directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()
    applet.host = host
    hosts.append(host)
    applets.append(applet)

    await applet.opening?.value
    applet.addPin(at: GeoCoordinate(latitude: 3, longitude: 3))
    await applet.editing?.value
    XCTAssertTrue(applet.canTryAgain)

    return (applet, scratch, file)
  }

  /// Catches a map saved to another file that still says the first one could not be checked, and
  /// asks for the first one again under the new name.
  func testSaveAsAfterAFailedLookLeavesOnlyTheSavedFile() async throws {
    let (applet, scratch, _) = try await unread()
    let target = scratch.url.appendingPathComponent("b.geojson")
    applet.chooseSaveLocation = { _, _ in target }

    let saved = await applet.saveAs()

    XCTAssertTrue(saved)
    XCTAssertEqual(applet.selected.record.path, target.path)
    XCTAssertFalse(applet.canTryAgain)
    XCTAssertNil(applet.selected.currentSource)
    XCTAssertFalse(applet.content.explanationLines.contains { $0.contains("did not answer") })

    await applet.selected.bookmarking?.value
    let bookmark = try XCTUnwrap(applet.selected.record.bookmark)
    var stale = false
    let named = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
    XCTAssertEqual(named.lastPathComponent, "b.geojson")

    let theirs = Data(GeoFixtures.collection([GeoFixtures.point("T", 4, 4)]).utf8)
    try theirs.write(to: target, options: .atomic)
    try await until { applet.document == theirs }
  }

  /// Catches a Try Again pressed during a save that loads the first file once the save has moved
  /// the tab to another.
  func testTryAgainDuringASaveAsDoesNothingOnceItLands() async throws {
    let (applet, scratch, _) = try await unread()
    let target = scratch.url.appendingPathComponent("b.geojson")
    let step = HeldStep()
    applet.chooseSaveLocation = { _, _ in target }
    applet.writeFile = { bytes, url, expected, mayReplace in
      await step.wait()

      return await FileReplacement.write(bytes, to: url, over: expected, replacingIf: mayReplace)
    }

    let saving = Task { await applet.saveAs() }
    await step.entered()

    applet.tryAgain()
    await step.open()

    let saved = await saving.value
    await applet.asking?.value
    await applet.opening?.value

    XCTAssertTrue(saved)
    XCTAssertEqual(hosts.first?.saveWaits.count, 1, "Try Again waits for the save")
    XCTAssertEqual(applet.selected.record.path, target.path)
    XCTAssertNil(applet.selected.currentSource)
    XCTAssertEqual(applet.document, try Data(contentsOf: target))
  }

  /// Catches a Save over the unread file that leaves the offer up, or leaves the saved file
  /// unwatched.
  func testSaveAfterAFailedLookTakesTheOfferAwayAndWatchesTheFile() async throws {
    let (applet, _, file) = try await unread()
    applet.resolveConflict = { _, _ in .overwrite }

    let saved = await applet.selected.save()

    XCTAssertTrue(saved)
    XCTAssertFalse(applet.canTryAgain)
    XCTAssertNil(applet.selected.currentSource)

    let theirs = Data(GeoFixtures.collection([GeoFixtures.point("T", 4, 4)]).utf8)
    try theirs.write(to: file, options: .atomic)
    try await until { applet.document == theirs }
  }

  /// Catches a save that failed and yet took the offer to try again away.
  func testASaveThatFailsKeepsThePinsAndTheOffer() async throws {
    let (applet, scratch, file) = try await unread()
    let pins = applet.document
    applet.chooseSaveLocation = { _, _ in scratch.url.appendingPathComponent("b.geojson") }
    applet.writeFile = { _, _, _, _ in .failure(CocoaError(.fileWriteNoPermission)) }

    let saved = await applet.saveAs()

    XCTAssertFalse(saved)
    XCTAssertEqual(applet.selected.record.path, file.path)
    XCTAssertEqual(applet.document, pins)
    XCTAssertTrue(applet.canTryAgain)
  }

  /// Catches a map that holds on to the file of the load another one replaced, and with it one of
  /// the few places for files that are held open.
  func testAFileThatCommitsBesideAnUnreadOneGivesItsPlaceBack() async throws {
    let scratch = try GeoScratch(self)
    let first = try scratch.write(
      "first.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let second = try scratch.write(
      "second.geojson", GeoFixtures.collection([GeoFixtures.point("B", 2, 2)]))
    let budget = CheckedFileBudget()
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.host = RecordingHost()
    applets.append(applet)

    // The first file's second look answers only after the second file has taken the tab.
    let (entered, entering) = AsyncStream.makeStream(of: Void.self)
    let (answers, answer) = AsyncStream.makeStream(of: Void.self)

    applet.selected.replace(
      with: SourceFile(first, budget: budget) { _ in
        entering.yield()

        for await _ in answers { break }

        return try CheckedFixture.open(first)
      }, startDirectory: scratch.url.path)

    let loading = applet.opening

    for await _ in entered { break }

    try await applet.replaceSource(withSent: second, startDirectory: scratch.url.path).value

    answer.yield()
    await loading?.value

    XCTAssertNil(applet.selected.currentSource)
    XCTAssertEqual(budget.held, 0)
  }
}

private enum CheckedFixture {
  static func open(_ url: URL) throws -> CheckedFile {
    let descriptor = Darwin.open(url.path, O_RDONLY)
    var info = stat()
    try XCTSkipIf(fstat(descriptor, &info) != 0)

    let identity = FileIdentity(info)

    return CheckedFile(
      file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity)
  }
}
