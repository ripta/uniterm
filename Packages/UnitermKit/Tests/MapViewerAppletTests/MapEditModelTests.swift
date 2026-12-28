import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// The map's edit model: no edit waits on a read, a read failure reverts nothing, and Go Back,
/// Save, and the byte bound hold in the failed state and out of it.
@MainActor
final class MapEditModelTests: XCTestCase {
  /// Holds a read open until `open()`, and tells a test when the read has arrived, so no test
  /// guesses how long to wait.
  private actor Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var isOpen = false
    private var arrived = false

    func wait() async {
      arrived = true
      arrival?.resume()
      arrival = nil

      if isOpen { return }

      await withCheckedContinuation { continuation = $0 }
    }

    func waitForArrival() async {
      if arrived { return }

      await withCheckedContinuation { arrival = $0 }
    }

    func open() {
      isOpen = true
      continuation?.resume()
      continuation = nil
    }
  }

  /// Counts reads and decides each one's verdict by its call number and bytes.
  private actor Reads {
    private(set) var count = 0
    private(set) var started: [Data] = []

    func next(_ bytes: Data) -> Int {
      count += 1
      started.append(bytes)
      return count
    }
  }

  private func loaded(_ scratch: GeoScratch, pins: Int = 1) async throws -> (
    MapViewerApplet, RecordingHost, Data, URL
  ) {
    let features = (0..<pins).map { GeoFixtures.point("P\($0)", Double($0), Double($0)) }
    let file = try scratch.write("places.geojson", GeoFixtures.collection(features))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    return (applet, host, try Data(contentsOf: file), file)
  }

  private func settle(_ applet: MapViewerApplet) async {
    await applet.editing?.value
  }

  /// The real reader for bytes the stub lets through.
  private nonisolated static func real(_ bytes: Data, _ path: String) async -> Result<
    GeoFileLayer, GeoJSONFileError
  > {
    await GeoJSONFileReader.layer(of: bytes, path: path)
  }

  private nonisolated static func refusal(_ path: String) -> Result<GeoFileLayer, GeoJSONFileError>
  {
    .failure(.invalid(path: path, reason: "refused for the test."))
  }

  // MARK: No edit waits on a read

  /// Catches an edit that is refused, or queued, while an earlier edit's read runs. The first read
  /// is held open. The second edit applies at once, the first read's verdict does not redraw a
  /// document it no longer describes, and the map then draws from one read of the latest bytes.
  func testAnEditWhileAReadRunsAppliesAtOnceAndTheMapDrawsFromTheLatestRead() async throws {
    let (applet, _, _, _) = try await loaded(try GeoScratch(self))
    let gate = Gate()
    let reads = Reads()

    applet.readLayer = { bytes, path in
      let call = await reads.next(bytes)

      if call == 1 { await gate.wait() }

      return await Self.real(bytes, path)
    }

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await gate.waitForArrival()

    let afterFirst = applet.document
    applet.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))

    XCTAssertNotEqual(applet.document, afterFirst, "the second edit waited")
    XCTAssertEqual(applet.filePinsShown.count, 1, "nothing is drawn while the first read runs")

    await gate.open()
    await settle(applet)

    let count = await reads.count

    XCTAssertEqual(count, 2)
    XCTAssertEqual(applet.filePinsShown.count, 3)
  }

  /// Catches a burst that reads once per edit, which would queue a MapKit decode for each. Thirty
  /// edits in one main-thread turn cost one read of the latest bytes, and each is its own undo
  /// step.
  func testABurstOfEditsInOneTurnCostsOneRead() async throws {
    let (applet, _, _, _) = try await loaded(try GeoScratch(self))
    let reads = Reads()

    applet.readLayer = { bytes, path in
      _ = await reads.next(bytes)
      return await Self.real(bytes, path)
    }

    for index in 0..<30 {
      applet.addPin(at: GeoCoordinate(latitude: Double(index), longitude: 1))
    }

    await settle(applet)

    let count = await reads.count

    XCTAssertEqual(count, 1)
    XCTAssertEqual(applet.filePinsShown.count, 31)

    for _ in 0..<30 { applet.undoManager.undo() }
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.count, 1)
  }

  /// Catches an edit that lands while a file opens or reloads. The user's edit is refused, and the
  /// document stays as it was.
  func testAnEditWhileAFileOpensIsRefused() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _, _, _) = try await loaded(scratch)
    let gate = Gate()
    let reload = try scratch.write("other.geojson", GeoFixtures.collection([]))

    applet.readDocument = { url, limits in
      await gate.wait()
      return await GeoJSONFileReader.readDocument(url, limits: limits)
    }

    applet.replaceSource(with: reload, startDirectory: scratch.url.path)
    await gate.waitForArrival()

    let before = applet.document

    XCTAssertFalse(applet.canEdit)

    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 1))

    XCTAssertEqual(applet.document, before)

    await gate.open()
    await applet.opening?.value

    XCTAssertTrue(applet.canEdit)
  }

  /// Catches an edit on a restored pane before it starts. The pane has a path and no read yet, and
  /// the read that start begins drops the document, so such an edit would vanish without a word.
  /// The edit is refused, and edits open once the file has loaded.
  func testAnEditOnARestoredPaneBeforeItStartsIsRefused() async throws {
    let (applet, _, original, _) = try await loaded(try GeoScratch(self))
    let restored = try MapViewerApplet(
      restoring: applet.describe(), directories: DirectoryResolver.testing(), sources: .testing())

    XCTAssertFalse(restored.canEdit)

    restored.addPin(at: GeoCoordinate(latitude: 9, longitude: 9))

    XCTAssertNil(restored.document)

    restored.start(origin: .user)
    await restored.opening?.value

    XCTAssertTrue(restored.canEdit)
    XCTAssertEqual(restored.document, original)
  }

  // MARK: A read failure

  /// Refuses exactly the bytes in `bad`, and reads every other document for real.
  private func refuse(_ bad: Set<Data>, in applet: MapViewerApplet) {
    applet.readLayer = { bytes, path in
      bad.contains(bytes) ? Self.refusal(path) : await Self.real(bytes, path)
    }
  }

  /// Catches a failed state that lets more edits pile onto bytes no read accepts. While the latest
  /// read refuses the document, every new edit is refused, and undo and redo still run.
  func testWhileAReadRefusesTheDocumentEveryNewEditIsRefusedAndUndoStillRuns() async throws {
    let (applet, _, original, _) = try await loaded(try GeoScratch(self))

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    let good = try XCTUnwrap(applet.document)
    let broken = Data("not geojson".utf8)

    refuse([broken], in: applet)
    applet.replaceDocument(with: broken, registeringUndo: true, actionName: "Break")
    await settle(applet)

    XCTAssertNotNil(applet.readRefusal)

    applet.addPin(at: GeoCoordinate(latitude: 9, longitude: 9))
    applet.remove(try XCTUnwrap(applet.filePinsShown.first))

    XCTAssertEqual(applet.document, broken)

    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.document, good)
    XCTAssertNil(applet.readRefusal)

    applet.undoManager.redo()
    await settle(applet)

    XCTAssertEqual(applet.document, broken, "redo is allowed in the failed state")
    XCTAssertNotNil(applet.readRefusal)

    applet.undoManager.undo()
    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.document, original)
  }

  /// Catches a restore that reverts the burst's replied edits and clears the undo stack. Three
  /// edits land between two reads, the later read refuses the third, and Go Back returns to the
  /// last bytes a read accepted as one step that undo reverses. Edits then open without waiting
  /// on a read.
  func testGoBackReturnsToTheLastAcceptedBytesAsOneUndoStep() async throws {
    let (applet, _, _, _) = try await loaded(try GeoScratch(self))

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    let accepted = try XCTUnwrap(applet.document)
    let broken = Data("not geojson".utf8)

    refuse([broken], in: applet)
    applet.replaceDocument(with: broken, registeringUndo: true, actionName: "Break")
    await settle(applet)

    XCTAssertTrue(applet.canGoBack)

    applet.goBackToLastReadableMap()

    XCTAssertEqual(applet.document, accepted)
    XCTAssertTrue(applet.canEdit, "edits wait on a read after Go Back")
    XCTAssertEqual(applet.undoManager.undoActionName, "Go Back to the Last Readable Map")

    applet.addPin(at: GeoCoordinate(latitude: 8, longitude: 8))
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.count, 3)

    applet.undoManager.undo()
    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.document, broken, "one undo reverses Go Back")
    XCTAssertNotNil(applet.readRefusal)
  }

  /// Catches a Go Back that returns to the pre-burst bytes, or to older bytes a slower read
  /// accepted after newer ones. Edit one is held in a read. Edit two is saved through its own read,
  /// which accepts newer bytes. When the held read ends on the older bytes, it must not replace
  /// them as the last accepted ones.
  func testAnOlderReadNeverReplacesNewerAcceptedBytes() async throws {
    let (applet, _, _, _) = try await loaded(try GeoScratch(self))
    let gate = Gate()
    let reads = Reads()

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    applet.readLayer = { bytes, path in
      let call = await reads.next(bytes)

      if call == 1 { await gate.wait() }

      if call >= 3 { return Self.refusal(path) }

      return await Self.real(bytes, path)
    }

    applet.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))
    await gate.waitForArrival()
    applet.addPin(at: GeoCoordinate(latitude: 7, longitude: 7))

    let newer = try XCTUnwrap(applet.document)
    let saved = await applet.save()

    XCTAssertTrue(saved, "Save waited on a read of other bytes")

    await gate.open()
    await settle(applet)

    XCTAssertNotNil(applet.readRefusal)

    applet.goBackToLastReadableMap()

    XCTAssertEqual(applet.document, newer)
  }

  /// Catches Go Back offered when nothing is refused, and left out of the Map menu.
  func testGoBackIsAMenuCommandThatIsOnlyAvailableInTheFailedState() async throws {
    let (applet, _, _, _) = try await loaded(try GeoScratch(self))
    let command = try XCTUnwrap(
      MapViewerApplet.commandSet.commands.first { $0.name == "go-back-to-last-readable-map" })

    XCTAssertEqual(command.title, "Go Back to the Last Readable Map")
    XCTAssertFalse(command.isAvailable(applet))

    let broken = Data("not geojson".utf8)

    refuse([broken], in: applet)
    applet.replaceDocument(with: broken, registeringUndo: true)
    await settle(applet)

    XCTAssertTrue(command.isAvailable(applet))
  }

  // MARK: Save

  /// Catches a Save that writes bytes no read accepted. The reader refuses the document, Save
  /// writes nothing, says why, and a later Save after Go Back writes the readable bytes.
  func testSaveWritesOnlyBytesAReadAccepted() async throws {
    let (applet, host, original, file) = try await loaded(try GeoScratch(self))
    let broken = Data("not geojson".utf8)

    refuse([broken], in: applet)
    applet.replaceDocument(with: broken, registeringUndo: true)
    await settle(applet)

    let saved = await applet.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(try Data(contentsOf: file), original)
    XCTAssertTrue(host.posts.contains { $0.text.hasPrefix("Nothing was saved") })

    applet.goBackToLastReadableMap()
    await settle(applet)

    let again = await applet.save()

    XCTAssertTrue(again)
    XCTAssertEqual(try Data(contentsOf: file), original)
  }

  /// Catches a Save that waits behind a stream of edits. A read of older bytes is held open for
  /// good. Save reads its own snapshot and finishes, and writes that snapshot.
  func testSaveFinishesWhileAReadOfOtherBytesIsStillRunning() async throws {
    let (applet, _, _, file) = try await loaded(try GeoScratch(self))
    let gate = Gate()
    let reads = Reads()

    applet.readLayer = { bytes, path in
      let call = await reads.next(bytes)

      if call == 1 { await gate.wait() }

      return await Self.real(bytes, path)
    }

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await gate.waitForArrival()
    applet.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))

    let snapshot = try XCTUnwrap(applet.document)
    let saved = await applet.save()

    XCTAssertTrue(saved)
    XCTAssertEqual(try Data(contentsOf: file), snapshot)

    await gate.open()
    await settle(applet)
  }

  /// Catches a Save that records the live document as saved. An edit lands while the write runs.
  /// The file holds the snapshot, and the map stays unsaved with the newer edit.
  func testSaveWritesItsSnapshotAndTheMapStaysUnsavedWhenTheDocumentMovedOn() async throws {
    let (applet, _, _, file) = try await loaded(try GeoScratch(self))

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    let snapshot = try XCTUnwrap(applet.document)

    applet.writeFile = { [applet] bytes, url, expected, _ in
      await MainActor.run { applet.addPin(at: GeoCoordinate(latitude: 6, longitude: 6)) }

      return await FileReplacement.write(bytes, to: url, over: expected)
    }

    let saved = await applet.save()
    await settle(applet)

    XCTAssertTrue(saved)
    XCTAssertEqual(try Data(contentsOf: file), snapshot)
    XCTAssertEqual(applet.savedDocument, snapshot)
    XCTAssertNotEqual(applet.document, snapshot)
    XCTAssertTrue(applet.isDirty)
  }

  /// Catches a reopened document the reader refuses that can still be saved or closed over. The
  /// notice shows, Save is refused, and choosing Save at a close prompt returns false, which
  /// cancels the close. Go Back then returns to the file's bytes, and the map is clean.
  func testAReopenedDocumentTheReaderRefusesKeepsSaveRefusedAndGoBackRestoresTheFile() async throws
  {
    let scratch = try GeoScratch(self)
    let (applet, _, original, file) = try await loaded(scratch)

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    let edited = try XCTUnwrap(applet.document)
    let description = applet.describe()
    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    reopened.host = host

    reopened.readLayer = { bytes, path in
      bytes == edited ? Self.refusal(path) : await Self.real(bytes, path)
    }

    reopened.start(origin: .user)
    await reopened.opening?.value
    await settle(reopened)

    XCTAssertEqual(reopened.document, edited)
    XCTAssertNotNil(reopened.readRefusal)
    XCTAssertTrue(
      host.posts.contains { $0.text.contains("Go Back to the Last Readable Map") })

    let saved = await reopened.saveUnsavedWork(reopened.unsavedWork)

    XCTAssertFalse(saved, "the close was not cancelled")
    XCTAssertEqual(try Data(contentsOf: file), original)

    reopened.goBackToLastReadableMap()
    await settle(reopened)

    XCTAssertEqual(reopened.document, original)
    XCTAssertFalse(reopened.isDirty)
  }

  // MARK: The byte bound

  /// Catches an edit that grows the document past the bound. It is refused before any effect, the
  /// document and the undo stack stay, and the user is told. An edit that fits still applies.
  func testAnEditThatWouldPassTheByteBoundIsRefusedBeforeAnyEffect() async throws {
    let (applet, host, original, _) = try await loaded(try GeoScratch(self))
    applet.limits.maxBytes = original.count + 120

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    let fitting = try XCTUnwrap(applet.document)

    XCTAssertLessThanOrEqual(fitting.count, applet.limits.maxBytes)

    applet.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))
    await settle(applet)

    XCTAssertEqual(applet.document, fitting)
    XCTAssertTrue(host.posts.contains { $0.text.contains("larger than the") })
    XCTAssertEqual(applet.filePinsShown.count, 2)

    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.document, original, "the refused edit registered an undo step")
  }

  /// Catches undo or redo refused at the bound. Both restore a document the map already accepted.
  func testUndoAndRedoAcrossTheByteBoundAreNeverRefused() async throws {
    let (applet, _, original, _) = try await loaded(try GeoScratch(self))

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    let bigger = try XCTUnwrap(applet.document)

    applet.limits.maxBytes = original.count + 10

    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.document, original)

    applet.undoManager.redo()
    await settle(applet)

    XCTAssertEqual(applet.document, bigger)
    XCTAssertGreaterThan(bigger.count, applet.limits.maxBytes)
    XCTAssertNil(applet.readRefusal)
  }
}
