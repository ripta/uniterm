import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import Foundation
import GeoData
import MapKit
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// Editing a file's pins through the applet: what the map shows, what Save writes, undo, the
/// unsaved state the close dialog reads, and changes on disk.
@MainActor
final class MapPinEditingTests: XCTestCase {
  private func load(_ applet: MapViewerApplet, _ file: URL) async {
    applet.replaceSource(with: file, startDirectory: file.deletingLastPathComponent().path)
    await applet.opening?.value
  }

  private func settle(_ applet: MapViewerApplet) async {
    await applet.editing?.value
  }

  private func mixedFile(_ scratch: GeoScratch) throws -> URL {
    try scratch.write(
      "places.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("A", 1, 1), GeoFixtures.line, GeoFixtures.point("B", 2, 2),
      ]))
  }

  /// Catches an edit the map shows but Save loses, a save that drops what the map cannot show,
  /// and a pane that still says it is edited after saving. An added pin shows at once, the pane
  /// is edited until Save, and the file on disk then holds the pin beside the original line.
  func testAnAddedPinShowsAndSaveWritesItBesideWhatTheMapCannotShow() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    await load(applet, file)

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 6))
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.count, 3)
    XCTAssertTrue(applet.isDirty)
    XCTAssertEqual(applet.unsavedWork.map(\.label), ["places.geojson"])
    XCTAssertEqual(applet.unsavedWork.map(\.tab), [applet.selected.id])
    XCTAssertEqual(applet.title, "places.geojson \u{2014} Edited")

    let changesBeforeSave = host.changes
    let saved = await applet.save()

    XCTAssertTrue(saved)
    XCTAssertFalse(applet.isDirty)
    XCTAssertTrue(applet.unsavedWork.isEmpty)

    // The host redraws the status bar only when told the segments changed. Without the call, the
    // bar keeps showing Edited after the save.
    XCTAssertFalse(applet.segments.contains { $0.text == "Edited" })
    XCTAssertGreaterThan(host.changes, changesBeforeSave, "Save never told the host to redraw")

    let onDisk = try String(contentsOf: file, encoding: .utf8)
    XCTAssertTrue(onDisk.contains(GeoFixtures.line), onDisk)
    XCTAssertTrue(onDisk.contains("[6.0, 5.0]"), onDisk)
  }

  /// Catches an undo that does not put the file's bytes back, and a redo that is lost because the
  /// undo registered a new action instead. Undo of a removal brings the pin and the clean state
  /// back. Redo removes it again.
  func testUndoAndRedoPutBackTheExactBytes() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let original = try Data(contentsOf: file)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    let pin = try XCTUnwrap(applet.filePinsShown.first { $0.label == "B" })
    applet.remove(pin)
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A"])
    XCTAssertEqual(applet.undoManager.undoActionName, "Remove Pin")

    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.document, original)
    XCTAssertFalse(applet.isDirty)
    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A", "B"])
    XCTAssertTrue(applet.undoManager.canRedo)

    applet.undoManager.redo()
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A"])
  }

  /// Catches an edit that waits on the read of the last one. Both edits are in the document at
  /// once, and the map redraws from the one read of the latest bytes.
  func testAnEditDoesNotWaitForTheLastOneToLand() async throws {
    let scratch = try GeoScratch(self)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, try mixedFile(scratch))

    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 2))
    XCTAssertTrue(applet.canEdit)

    let before = applet.document
    applet.addPin(at: GeoCoordinate(latitude: 3, longitude: 4))
    XCTAssertNotEqual(applet.document, before)

    await settle(applet)
    XCTAssertEqual(applet.filePinsShown.count, 4)
    XCTAssertTrue(applet.canEdit)
  }

  /// Catches a map with no file that cannot keep its pins. Its pins are unsaved, Save asks where,
  /// and the chosen file becomes the pane's file and is restored with it.
  func testPinsOnAMapWithNoFileSaveToANewFile() async throws {
    let scratch = try GeoScratch(self)
    let target = scratch.url.appendingPathComponent("new.geojson")
    let applet = MapViewerApplet(
      startDirectory: scratch.url.path, directories: DirectoryResolver.testing(),
      sources: .testing())
    var asked: [(String, String?)] = []
    applet.chooseSaveLocation = { request, _ in
      asked.append((request.suggestedName, request.folder))
      return target
    }

    applet.addPin(at: GeoCoordinate(latitude: 48.85, longitude: 2.35))
    await settle(applet)

    XCTAssertEqual(applet.unsavedWork.first?.label, "Untitled")

    let saved = await applet.saveUnsavedWork(applet.unsavedWork)

    XCTAssertTrue(saved)
    XCTAssertEqual(asked.first?.0, "Pins.geojson")
    XCTAssertEqual(asked.first?.1, scratch.url.path)
    XCTAssertFalse(applet.isDirty)
    XCTAssertEqual(try MapViewerDescription.decode(applet.describe()).path, target.path)

    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any]
    XCTAssertEqual((object?["features"] as? [Any])?.count, 1)
  }

  /// Catches a Save As that puts back the bytes it captured before the write, which erases an edit
  /// made while the write was in flight and leaves the map reading clean. The edit stays in the
  /// document, and the map stays unsaved.
  func testAnEditDuringSaveAsSurvivesAndStaysUnsaved() async throws {
    let scratch = try GeoScratch(self)
    let target = scratch.url.appendingPathComponent("new.geojson")
    let applet = MapViewerApplet(
      startDirectory: scratch.url.path, directories: DirectoryResolver.testing(),
      sources: .testing())
    applet.chooseSaveLocation = { _, _ in target }

    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 1))
    await settle(applet)

    applet.writeFile = { [applet] bytes, url, expected, _ in
      await MainActor.run {
        applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
      }
      await applet.editing?.value

      return await FileReplacement.write(bytes, to: url, over: expected)
    }

    let saved = await applet.saveAs()
    await settle(applet)

    XCTAssertTrue(saved)
    XCTAssertEqual(applet.filePinsShown.count, 2)
    XCTAssertTrue(applet.isDirty)

    let onDisk = try Data(contentsOf: target)
    XCTAssertNotEqual(applet.document, onDisk)
    XCTAssertEqual(applet.savedDocument, onDisk)
  }

  /// Holds a read open until `open()`, then refuses or accepts its bytes.
  private actor ReadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
      if isOpen { return }
      await withCheckedContinuation { continuation = $0 }
    }

    func open() {
      isOpen = true
      continuation?.resume()
      continuation = nil
    }
  }

  /// Catches a Save that writes an edit's bytes while the read-back of them is still running. The
  /// reader then refuses them, and the file on disk no longer opens. Save waits for the read and
  /// writes nothing when it refuses. The refused edit stays in the document, since a read failure
  /// takes nothing back. It cannot prove the patcher itself never makes such bytes.
  func testSaveDuringAReadThatRefusesTheEditWritesNothing() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let original = try Data(contentsOf: file)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    await load(applet, file)

    let gate = ReadGate()
    applet.readLayer = { _, path in
      await gate.wait()
      return .failure(.invalid(path: path, reason: "refused for the test."))
    }

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 6))
    XCTAssertNotNil(applet.editing)

    let saving = Task { await applet.save() }
    let opening = Task {
      for _ in 0..<50 { await Task.yield() }
      await gate.open()
    }

    let saved = await saving.value
    await opening.value
    await settle(applet)

    XCTAssertFalse(saved)
    XCTAssertEqual(try Data(contentsOf: file), original)
    XCTAssertNotEqual(applet.document, original)
    XCTAssertTrue(applet.isDirty)
    XCTAssertNotNil(applet.readRefusal)
  }

  /// Catches a Save that waits on a read and then drops the write when the read accepts. The edit's
  /// bytes are on disk after Save.
  func testSaveDuringAReadThatAcceptsTheEditWrites() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    await load(applet, file)

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 6))
    XCTAssertNotNil(applet.editing)

    let saved = await applet.save()

    XCTAssertTrue(saved)
    XCTAssertEqual(try Data(contentsOf: file), applet.document)
    XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("[6.0, 5.0]"))
  }

  /// Catches a Save that reads the file on the main thread, where a hung network mount freezes the
  /// app, and a Save that then writes edits the user discarded while its read ran. The read is held
  /// open while the user opens another file and discards the edits. Save then asks nothing and
  /// writes nothing. A held read stands in for the hung mount, so this cannot prove the default
  /// reader leaves the main thread.
  func testSaveWritesNothingWhenItsEditsAreDiscardedDuringItsRead() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let original = try Data(contentsOf: file)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    await load(applet, file)

    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await settle(applet)

    var asked = 0
    applet.resolveConflict = { _, _ -> SaveConflictChoice in
      asked += 1
      return .overwrite
    }

    let gate = ReadGate()
    applet.readOnDisk = { _, read in
      await gate.wait()
      return await read()
    }

    let saving = Task { await applet.save() }
    for _ in 0..<50 { await Task.yield() }

    let other = try scratch.write("other.geojson", GeoFixtures.collection([]))
    host.answer = true
    applet.replaceSource(with: other, startDirectory: scratch.url.path)
    await applet.asking?.value
    await applet.opening?.value
    await gate.open()

    let saved = await saving.value

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 0)
    XCTAssertEqual(try Data(contentsOf: file), original)
    XCTAssertEqual(applet.displayName, "other.geojson")
    XCTAssertFalse(applet.isDirty)
  }

  /// Catches a cancelled Save As that counts as saved, which would let a close drop the pins.
  func testACancelledSaveAsIsNotASave() async {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.chooseSaveLocation = { _, _ in nil }

    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 1))
    await settle(applet)

    let saved = await applet.saveUnsavedWork(applet.unsavedWork)

    XCTAssertFalse(saved)
    XCTAssertTrue(applet.isDirty)
  }

  /// Catches a save that silently overwrites another program's change. Save asks first. Cancel
  /// writes nothing, and Overwrite writes the edits.
  func testSaveAsksBeforeOverwritingAChangeOnDisk() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    var choices: [SaveConflictChoice] = [.cancel, .overwrite]
    var asked = 0
    applet.resolveConflict = { _, _ in
      asked += 1
      return choices.removeFirst()
    }
    await load(applet, file)

    applet.addPin(at: GeoCoordinate(latitude: 9, longitude: 9))
    await settle(applet)

    let theirs = GeoFixtures.collection([GeoFixtures.point("Theirs", 0, 0)])
    try Data(theirs.utf8).write(to: file)

    let cancelled = await applet.save()
    XCTAssertFalse(cancelled)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), theirs)

    let overwritten = await applet.save()
    XCTAssertTrue(overwritten)
    XCTAssertEqual(try Data(contentsOf: file), applet.document)
    XCTAssertEqual(asked, 2)
  }

  /// Catches a save that resets the file's permissions, as a plain atomic write does.
  func testSaveKeepsTheFilesPermissions() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    chmod(file.path, 0o600)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 2))
    await settle(applet)
    _ = await applet.save()

    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
  }

  /// Catches a pane that goes stale when another program changes its file, and one that drops
  /// the user's edits to follow the change. A clean pane reads the file again. An edited pane
  /// keeps its edits and says the file changed.
  func testAChangeOnDiskReloadsACleanPaneAndWarnsAnEditedOne() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    var lookups = SourceLookups.testing()

    // Only the test reports a change. A report from a real watch could start the reload over while
    // the test goes on.
    lookups.watching = ScriptedFileLooking()

    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups))
    await load(applet, file)

    try Data(GeoFixtures.collection([GeoFixtures.point("C", 3, 3)]).utf8).write(to: file)
    applet.fileChangedOnDisk()
    await applet.checkingDisk?.value
    await applet.opening?.value

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["C"])

    applet.addPin(at: GeoCoordinate(latitude: 4, longitude: 4))
    await settle(applet)
    try Data(GeoFixtures.collection([GeoFixtures.point("D", 5, 5)]).utf8).write(to: file)
    applet.fileChangedOnDisk()
    await applet.checkingDisk?.value

    XCTAssertEqual(applet.filePinsShown.count, 2)
    XCTAssertTrue(applet.isDirty)
    XCTAssertTrue(
      applet.statusNotices.contains {
        $0.level == .warning && $0.text.hasPrefix("The file changed on disk")
      })
  }

  /// Catches a change check that reads the file inline, which freezes the app on a mount that never
  /// answers. While the read is held open, the pane does not reload. A second change meanwhile
  /// starts no second read. It reads once more after the first returns, and the pane then shows
  /// the file. A held read stands in for the hung mount, so this cannot prove the default reader
  /// leaves the main thread.
  func testAChangeCheckReadsThroughTheReaderOneReadAtATime() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    let gate = ReadGate()
    let reads = ReadCount()
    applet.readOnDisk = { _, read in
      await reads.add()
      await gate.wait()
      return await read()
    }

    try Data(GeoFixtures.collection([GeoFixtures.point("C", 3, 3)]).utf8).write(to: file)
    applet.fileChangedOnDisk()
    for _ in 0..<50 { await Task.yield() }
    await applet.opening?.value

    XCTAssertNotEqual(applet.filePinsShown.map(\.label), ["C"], "the check read past the reader")

    applet.fileChangedOnDisk()
    for _ in 0..<50 { await Task.yield() }

    let held = await reads.count
    XCTAssertEqual(held, 1)

    await gate.open()

    var turns = 0

    while applet.filePinsShown.map(\.label) != ["C"], turns < 1000 {
      await Task.yield()
      await applet.opening?.value
      turns += 1
    }

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["C"])

    let total = await reads.count
    XCTAssertEqual(total, 2)
  }

  private actor ReadCount {
    private(set) var count = 0

    func add() { count += 1 }
  }

  /// Catches a watcher that never fires, or one that stops after an editor replaces the file by
  /// renaming a new one over it.
  func testTheWatcherSeesWritesAndReplacements() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    var changes = 0
    let replaced = expectation(description: "replaced")
    let written = expectation(description: "written")
    let watcher = FileWatcher(url: file, looking: DiskFileLooking()) { _ in
      changes += 1
      if changes == 1 { replaced.fulfill() }
      if changes == 2 { written.fulfill() }
    }
    defer { watcher.stop() }
    await watcher.whenArmed()

    let replacement = scratch.url.appendingPathComponent("replacement.geojson")
    try Data("{}".utf8).write(to: replacement)
    _ = try FileManager.default.replaceItemAt(file, withItemAt: replacement)
    await fulfillment(of: [replaced], timeout: 5)

    try Data("{} ".utf8).write(to: file)
    await fulfillment(of: [written], timeout: 5)
  }

  /// Catches a closed pane whose unsaved pins are gone on reopen. The undo-only part of its
  /// description carries them, and a reopen shows them as still unsaved. The layout file never
  /// holds them.
  func testReopenBringsBackUnsavedPins() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    applet.addPin(at: GeoCoordinate(latitude: 7, longitude: 7))
    await settle(applet)

    let description = applet.describe()
    XCTAssertNotNil(description.undoState)
    XCTAssertNil(description.withoutUndoState.undoState)
    XCTAssertNoThrow(try XCTUnwrap(description.undoState).json(), "the inspector could not show it")

    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    reopened.start(origin: .user)
    await reopened.opening?.value
    await settle(reopened)

    XCTAssertEqual(reopened.filePinsShown.count, 3)
    XCTAssertTrue(reopened.isDirty)
  }

  /// Catches a save or a change check that encodes a dirty pane's document and its base, which the
  /// layout file never holds, or that drops a field the layout does hold. The saved description
  /// alone equals `describe()` without its undo part, for a dirty pane and for a clean one, and it
  /// builds no undo part. The window calls it through the applet type it holds, so the call goes
  /// through `any Applet`, which reaches the map's own answer and not the default's.
  func testTheSavedDescriptionAloneBuildsNoUndoPart() async throws {
    let scratch = try GeoScratch(self)
    let file = try mixedFile(scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    let held: any Applet = applet

    XCTAssertFalse(applet.isDirty)

    let builds = applet.undoPartBuilds
    let clean = held.savedDescription()

    XCTAssertEqual(applet.undoPartBuilds, builds, "a clean pane's save built an undo part")
    XCTAssertEqual(clean, applet.describe().withoutUndoState)
    XCTAssertEqual(applet.undoPartBuilds, builds + 1, "describe builds the undo part once")

    applet.addPin(at: GeoCoordinate(latitude: 7, longitude: 7))
    await settle(applet)

    XCTAssertTrue(applet.isDirty)

    let dirtyBuilds = applet.undoPartBuilds
    let dirty = held.savedDescription()

    XCTAssertEqual(applet.undoPartBuilds, dirtyBuilds, "a dirty pane's save built an undo part")
    XCTAssertNil(dirty.undoState)

    let full = applet.describe()

    XCTAssertNotNil(full.undoState, "a close still carries the unsaved pins")
    XCTAssertEqual(dirty, full.withoutUndoState)
    XCTAssertNotNil(
      held.savedStateRevision, "the map keeps a revision, so the window skips a build")
  }

  /// Catches a context menu that adds nothing, or adds the pin somewhere other than where the
  /// user clicked.
  func testAddPinHereAddsAPinAtTheClick() async throws {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    applet.view.layoutSubtreeIfNeeded()

    let items = applet.content.contextItems(atWindowPoint: NSPoint(x: 300, y: 200))
    XCTAssertEqual(items.map(\.title), ["Add Pin Here"])

    (items.first as? ClosureMenuItem)?.perform()
    await settle(applet)

    let center = applet.content.mapView.convert(
      NSPoint(x: 300, y: 200), toCoordinateFrom: applet.content.mapView)
    let pin = try XCTUnwrap(applet.filePinsShown.first)
    XCTAssertEqual(pin.coordinate.latitude, center.latitude, accuracy: 0.0001)
    XCTAssertEqual(pin.coordinate.longitude, center.longitude, accuracy: 0.0001)
  }

  /// Catches an editor whose Done writes nothing, or a picked glyph that never reaches the file.
  /// A symbol picked from the grid, then characters typed past two, land as the last pick.
  func testTheEditorWritesWhatThePickerPicks() async throws {
    let scratch = try GeoScratch(self)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, try mixedFile(scratch))

    let pin = try XCTUnwrap(applet.filePinsShown.first { $0.label == "A" })
    let editor = PinEditorController(pin: pin, layerAccent: .blue, palette: .latte)
    _ = editor.view
    editor.onDone = { applet.update(pin, to: $0) }

    editor.labelField.stringValue = "Alpha"
    editor.accentMenu.selectItem(withTitle: "Peach")

    editor.showPicker()
    var picker = try XCTUnwrap(editor.picker?.controller)
    _ = picker.view
    try XCTUnwrap(picker.tiles["cup.and.saucer.fill"]).performClick(nil)

    XCTAssertEqual(editor.glyph, .symbol("cup.and.saucer.fill"))
    XCTAssertNil(editor.picker, "a pick left the picker open")
    XCTAssertEqual(editor.glyphButton.title, "cup.and.saucer.fill")

    editor.showPicker()
    picker = try XCTUnwrap(editor.picker?.controller)
    _ = picker.view
    picker.showCharacters()
    picker.characterField.stringValue = "ABC"
    picker.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: picker.characterField))
    XCTAssertEqual(picker.characterField.stringValue, "C", "a third character did not replace")

    picker.characterField.stringValue = "\u{2605}"
    picker.useCharacters()
    editor.done()
    await settle(applet)

    let edited = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Alpha" })
    XCTAssertEqual(edited.accent, .peach)
    XCTAssertEqual(edited.glyph, PinGlyph("\u{2605}"))
  }

  /// Catches No Glyph that leaves the old glyph, and a filter that hides the symbol it names.
  func testNoGlyphClearsAndTheFilterNarrowsTheGrid() throws {
    let pin = GeoPin(
      id: "0:0", coordinate: GeoCoordinate(latitude: 1, longitude: 1), label: "A",
      glyph: .symbol("star.fill"))
    let editor = PinEditorController(pin: pin, layerAccent: .blue, palette: .latte)
    _ = editor.view

    editor.showPicker()
    let picker = try XCTUnwrap(editor.picker?.controller)
    _ = picker.view
    XCTAssertEqual(picker.tiles["star.fill"]?.state, .on)

    picker.filterField.stringValue = "cup"
    picker.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: picker.filterField))
    XCTAssertEqual(
      Set(picker.tiles.keys), ["cup.and.saucer.fill", "takeoutbag.and.cup.and.straw.fill"])

    picker.pickNone()
    XCTAssertNil(editor.glyph)
    XCTAssertEqual(editor.editedPin.glyph, nil)
  }

  /// Catches a filter that spreads the remaining groups out or resizes the picker. The groups
  /// stay packed from the top, one spacing apart, and the grid's area keeps its height.
  func testFilteringKeepsTheGroupsPackedAndThePickerStill() throws {
    let picker = GlyphPickerController(current: nil, used: [])
    picker.view.layoutSubtreeIfNeeded()
    let height = picker.symbolArea.frame.height

    picker.filterField.stringValue = "h"
    picker.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: picker.filterField))
    picker.view.layoutSubtreeIfNeeded()

    XCTAssertEqual(picker.symbolArea.frame.height, height, accuracy: 0.5)

    let sections = picker.groupsStack.arrangedSubviews.map {
      $0.convert($0.bounds, to: picker.symbolArea.documentView)
    }

    XCTAssertGreaterThan(sections.count, 1)
    XCTAssertEqual(sections[0].minY, 0, accuracy: 0.5, "the first group is not at the top")

    for (above, below) in zip(sections, sections.dropFirst()) {
      XCTAssertEqual(below.minY - above.maxY, picker.groupsStack.spacing, accuracy: 0.5)
    }
  }

  /// Catches a symbol in the picker that this Mac cannot draw, which would show as a blank tile and
  /// save a glyph that draws as the default dot.
  func testEverySymbolThePickerOffersExists() {
    for group in GlyphCatalog.groups {
      for name in group.names {
        XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        XCTAssertEqual(PinGlyph(name), .symbol(name), name)
      }
    }
  }

  /// Catches a pin list that disagrees with the map, or a filter that misses.
  func testThePinListFollowsThePinsAndFilters() async throws {
    let scratch = try GeoScratch(self)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, try mixedFile(scratch))

    applet.content.setPinList(visible: true)
    let list = try XCTUnwrap(applet.content.pinList)
    XCTAssertEqual(list.shown.map(\.label), ["A", "B"])

    list.filter("b")
    XCTAssertEqual(list.shown.map(\.label), ["B"])

    list.filter("")
    applet.addPin(at: GeoCoordinate(latitude: 8, longitude: 8))
    await settle(applet)
    XCTAssertEqual(list.shown.count, 3)

    applet.content.setPinList(visible: false)
    XCTAssertNil(applet.content.pinList)
  }

  // MARK: The live view's drag, callout, and list

  private func marker(for pin: GeoPin, in applet: MapViewerApplet) throws -> MapMarkerView {
    let view = applet.content
    let annotation = try XCTUnwrap(
      view.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first {
        $0.layer == .file && $0.pin.id == pin.id
      }, "no annotation for \(pin.label)")

    return try XCTUnwrap(view.mapView(view.mapView, viewFor: annotation) as? MapMarkerView)
  }

  private func dragFile(_ scratch: GeoScratch) throws -> URL {
    try scratch.write(
      "drag.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("Kite Field", -122.42, 37.78), GeoFixtures.point(nil, -122.412, 37.765),
        GeoFixtures.line,
      ]))
  }

  /// Catches a drag MapKit ends that never becomes an edit, a move that takes more than one Cmd-Z,
  /// and an unnamed pin whose coordinate label stays at the old place. It also catches a pin whose
  /// press area shrinks to the drawn ring, so a drag that starts just outside it pans the map. The
  /// delegate gets the end of the drag the way MapKit reports it, with the annotation already
  /// moved. It cannot prove that MapKit starts a drag on a press.
  func testADragThatEndsIsOneMoveAndAnUnnamedPinsLabelFollowsIt() async throws {
    let scratch = try GeoScratch(self)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let view = applet.content
    await load(applet, try dragFile(scratch))

    let kite = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Kite Field" })
    let kiteMarker = try marker(for: kite, in: applet)

    XCTAssertTrue(kiteMarker.isDraggable)
    XCTAssertEqual(kiteMarker.frame.width, 36)
    XCTAssertEqual(kiteMarker.artView.frame.width, 26)
    XCTAssertEqual(kiteMarker.artView.frame.midX, kiteMarker.bounds.midX)

    let kiteAnnotation = try XCTUnwrap(kiteMarker.annotation as? MapPinAnnotation)
    kiteAnnotation.coordinate = CLLocationCoordinate2D(latitude: 37.79, longitude: -122.40)
    view.mapView(
      view.mapView, annotationView: kiteMarker, didChange: .ending, fromOldState: .dragging)
    await settle(applet)

    XCTAssertEqual(kiteMarker.dragState, .none)

    let moved = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Kite Field" })
    XCTAssertEqual(moved.coordinate.latitude, 37.79, accuracy: 0.000001)
    XCTAssertEqual(moved.coordinate.longitude, -122.40, accuracy: 0.000001)
    XCTAssertTrue(applet.isDirty)
    XCTAssertEqual(applet.undoManager.undoActionName, "Move Pin")

    applet.undoManager.undo()
    await settle(applet)

    let back = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Kite Field" })
    XCTAssertEqual(back.coordinate.latitude, 37.78, accuracy: 0.000001)
    XCTAssertEqual(back.coordinate.longitude, -122.42, accuracy: 0.000001)
    XCTAssertFalse(applet.isDirty, "one Cmd-Z did not take the whole move back")

    applet.undoManager.redo()
    await settle(applet)

    XCTAssertEqual(
      try XCTUnwrap(applet.filePinsShown.first { $0.label == "Kite Field" }).coordinate.latitude,
      37.79, accuracy: 0.000001)

    let unnamed = try XCTUnwrap(applet.filePinsShown.first { $0.label == "37.76500, -122.41200" })
    let unnamedMarker = try marker(for: unnamed, in: applet)
    let unnamedAnnotation = try XCTUnwrap(unnamedMarker.annotation as? MapPinAnnotation)

    unnamedAnnotation.coordinate = CLLocationCoordinate2D(latitude: 37.775, longitude: -122.41)
    view.mapView(
      view.mapView, annotationView: unnamedMarker, didChange: .ending, fromOldState: .dragging)
    await settle(applet)

    XCTAssertEqual(
      applet.filePinsShown.map(\.label).sorted(), ["37.77500, -122.41000", "Kite Field"],
      "the unnamed pin's label did not follow it")
  }

  /// Catches a cancelled drag that still edits the file. MapKit reports the cancel, and the file
  /// stays as it was.
  func testACancelledDragEditsNothing() async throws {
    let scratch = try GeoScratch(self)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let view = applet.content
    await load(applet, try dragFile(scratch))

    let kite = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Kite Field" })
    let kiteMarker = try marker(for: kite, in: applet)

    view.mapView(
      view.mapView, annotationView: kiteMarker, didChange: .canceling, fromOldState: .dragging)
    await settle(applet)

    XCTAssertEqual(kiteMarker.dragState, .none)
    XCTAssertFalse(applet.isDirty)
    XCTAssertFalse(applet.undoManager.canUndo)
  }

  /// Catches a file pin's callout without its Edit button, an Edit button that opens the editor
  /// for another pin or with other values, and a program pin offered for editing or dragging. The
  /// callout's accessory is uniterm's button, and a click on it opens the editor on that pin's
  /// label, color, and glyph. Cancel closes it and edits nothing. MapKit draws the callout, which
  /// this cannot see.
  func testOnlyAFilePinsCalloutHasEditAndItOpensTheEditorOnThatPin() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "callout.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("Kite Field", -122.42, 37.78),
        GeoFixtures.point(
          "Fern Corner", -122.435, 37.77, extra: #""uniterm:accent":"mauve","uniterm:glyph":"F""#),
      ]))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    let fern = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Fern Corner" })
    let fernMarker = try marker(for: fern, in: applet)

    XCTAssertTrue(fernMarker.canShowCallout)
    XCTAssertEqual((fernMarker.annotation as? MapPinAnnotation)?.title, "Fern Corner")

    let edit = try XCTUnwrap(fernMarker.rightCalloutAccessoryView as? NSButton)
    XCTAssertEqual(edit.title, "Edit")
    XCTAssertEqual(edit.accessibilityIdentifier(), "map-pin-edit")

    edit.performClick(nil)

    let editor = try XCTUnwrap(applet.content.editor?.controller, "Edit opened no editor")
    _ = editor.view

    XCTAssertEqual(editor.original.id, fern.id)
    XCTAssertEqual(editor.labelField.stringValue, "Fern Corner")
    XCTAssertEqual(editor.accentMenu.titleOfSelectedItem, "Mauve")
    XCTAssertEqual(editor.glyphButton.title, "F")

    editor.cancel()
    await settle(applet)

    XCTAssertNil(applet.content.editor, "Cancel left the editor open")
    XCTAssertFalse(applet.isDirty)
  }

  /// Catches a Map > Edit Pin that is offered with no pin selected, or that opens no editor or
  /// one on another pin. The command is off until a file pin is selected, then opens the editor
  /// on that pin.
  func testTheEditPinCommandOpensTheEditorOnTheSelectedPin() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "command.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("Kite Field", -122.42, 37.78),
        GeoFixtures.point("Bell Tower", -122.40, 37.79),
      ]))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    await load(applet, file)

    let command = try XCTUnwrap(
      MapViewerApplet.commandSet.commands.first { $0.name == "edit-pin" })
    XCTAssertFalse(command.isAvailable(applet), "Edit Pin is on with no pin selected")

    let bell = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Bell Tower" })
    let annotation = try XCTUnwrap(marker(for: bell, in: applet).annotation as? MapPinAnnotation)
    applet.content.mapView.selectAnnotation(annotation, animated: false)

    XCTAssertTrue(command.isAvailable(applet), "Edit Pin is off with a pin selected")
    command.run(applet)

    let editor = try XCTUnwrap(applet.content.editor?.controller, "Edit Pin opened no editor")
    XCTAssertEqual(editor.original.id, bell.id)
  }

  /// Catches a pin selected on the map that the list does not highlight, a list that moves the
  /// map back when it follows, and a row that neither selects its pin nor moves the map to it.
  func testTheListFollowsTheMapsSelectionAndARowSelectsAndCentersItsPin() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "list.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("Kite Field", -122.42, 37.78),
        GeoFixtures.point("Bell Tower", -122.405, 37.788),
      ]))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let view = applet.content
    view.animatesCommands = false
    applet.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
    await load(applet, file)

    view.show(
      region: try XCTUnwrap(
        GeoRegion(
          center: GeoCoordinate(latitude: 37.70, longitude: -122.30),
          span: GeoSpan(latitudeDelta: 0.5, longitudeDelta: 0.5))))
    view.setPinList(visible: true)
    applet.view.layoutSubtreeIfNeeded()

    let list = try XCTUnwrap(view.pinList)
    let before = view.mapView.centerCoordinate
    let bell = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Bell Tower" })

    view.mapView(view.mapView, didSelect: try marker(for: bell, in: applet))

    XCTAssertEqual(list.selectedID, bell.id, "the list did not follow the map's selection")
    XCTAssertEqual(view.mapView.centerCoordinate.latitude, before.latitude, accuracy: 0.000001)
    XCTAssertEqual(view.mapView.centerCoordinate.longitude, before.longitude, accuracy: 0.000001)

    let kite = try XCTUnwrap(applet.filePinsShown.first { $0.label == "Kite Field" })
    let row = try XCTUnwrap(list.shown.firstIndex { $0.id == kite.id })

    list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)

    XCTAssertEqual(view.selectedFilePin?.pin.id, kite.id, "the row did not select its pin")
    XCTAssertEqual(view.mapView.centerCoordinate.latitude, 37.78, accuracy: 0.0001)
    XCTAssertEqual(view.mapView.centerCoordinate.longitude, -122.42, accuracy: 0.0001)
  }
}

/// Remove Pin's Cmd-Delete belongs to the map, never to a text field over it.
@MainActor
final class RemovePinKeyTests: XCTestCase {
  /// Catches Cmd-Delete in the place search removing the selected pin. The command is on only
  /// while the map has the keyboard.
  func testRemovePinIsOffWhileATextFieldHasTheKeyboard() async throws {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.content
    defer { window.close() }

    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 1))
    await applet.editing?.value

    let annotation = try XCTUnwrap(
      applet.content.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first)
    applet.content.mapView.selectAnnotation(annotation, animated: false)

    let remove = try XCTUnwrap(
      MapViewerApplet.commandSet.commands.first { $0.name == "remove-pin" })

    window.makeFirstResponder(applet.content.mapView)
    XCTAssertTrue(remove.isAvailable(applet))

    let field = NSTextField()
    applet.content.addSubview(field)
    window.makeFirstResponder(field)
    XCTAssertFalse(remove.isAvailable(applet))
  }
}

/// Edits that must never leave the user's file at risk.
@MainActor
final class PinEditSafetyTests: XCTestCase {
  private func loaded(_ scratch: GeoScratch) async throws -> (MapViewerApplet, RecordingHost, Data)
  {
    let file = try scratch.write(
      "places.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    return (applet, host, try Data(contentsOf: file))
  }

  /// Catches a read failure that takes the edit back. The reader refuses the new bytes, and the
  /// document keeps them, the undo stack stays, and the pane says how to go back.
  func testAReadFailureRevertsNothing() async throws {
    let (applet, host, original) = try await loaded(try GeoScratch(self))
    let broken = Data("not geojson".utf8)

    applet.replaceDocument(with: broken, registeringUndo: true)
    await applet.editing?.value

    XCTAssertEqual(applet.document, broken)
    XCTAssertTrue(applet.isDirty)
    XCTAssertTrue(applet.undoManager.canUndo)
    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A"])
    XCTAssertFalse(applet.canEdit)
    XCTAssertTrue(
      host.posts.contains {
        $0.level == .warning && $0.text.contains("Go Back to the Last Readable Map")
      })
    XCTAssertTrue(applet.segments.contains { $0.text == "Edits not readable" })

    applet.undoManager.undo()
    await applet.editing?.value

    XCTAssertEqual(applet.document, original)
    XCTAssertTrue(applet.canEdit)
    XCTAssertFalse(applet.segments.contains { $0.text == "Edits not readable" })
  }

  /// Catches a failed save rated below the work it puts at risk. A save that cannot write leaves
  /// the edits unpersisted, and the user must act or lose them, so it stays an error.
  func testASaveThatCannotWriteIsAnError() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host, _) = try await loaded(scratch)
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    XCTAssertEqual(chmod(scratch.url.path, 0o500), 0)

    let saved = await applet.save()

    XCTAssertFalse(saved)
    XCTAssertTrue(applet.isDirty, "the edits are still held")
    XCTAssertEqual(
      host.posts.filter { $0.text.contains("could not be saved") }.map(\.level), [.error])
  }

  /// Catches a write failure lost when the pane closes during the write. The save had already
  /// started, so the user must still hear that the file was not saved.
  func testAWriteFailureAfterThePaneClosedStillReachesTheUser() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host, _) = try await loaded(scratch)
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)

    applet.writeFile = { _, _, _, _ in
      startedSignal.yield()

      for await _ in release { break }

      return .failure(CocoaError(.fileWriteNoPermission))
    }

    let saving = Task { await applet.save() }

    for await _ in started { break }

    applet.close()
    releaseSignal.yield()

    let saved = await saving.value

    XCTAssertFalse(saved)
    XCTAssertEqual(
      host.posts.filter {
        $0.text.contains("places.geojson") && $0.text.contains("could not be saved")
      }
      .map(\.level),
      [.error])
  }

  /// Catches a write failure lost when the pane's window closes during the write. The window takes
  /// the pane's host with it, so the applet holds no host by the time the write fails. The route the
  /// save took from the host when it began must still carry the failure.
  func testAWriteFailureAfterTheWindowClosedTakesTheRouteTheSaveBeganWith() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host, _) = try await loaded(scratch)
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)

    applet.writeFile = { _, _, _, _ in
      startedSignal.yield()

      for await _ in release { break }

      return .failure(CocoaError(.fileWriteNoPermission))
    }

    let saving = Task { await applet.save() }

    for await _ in started { break }

    applet.close()
    applet.host = nil
    releaseSignal.yield()

    _ = await saving.value

    XCTAssertEqual(
      host.posts.filter {
        $0.text.contains("places.geojson") && $0.text.contains("could not be saved")
      }
      .map(\.level),
      [.error])
  }

  /// Catches a Save As that lands after its pane closed and goes on as if the tab were open. The
  /// write succeeds after the close. The closed tab must keep the file it closed with, and start no
  /// watch on the new one. The test cannot see the watcher, so it proves the file the tab names.
  func testASaveAsThatLandsAfterThePaneClosedLeavesTheClosedTabAlone() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _, _) = try await loaded(scratch)
    let original = applet.selected.record.path
    let target = scratch.url.appending(path: "elsewhere.geojson")
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)

    applet.chooseSaveLocation = { _, _ in target }
    applet.writeFile = { _, _, _, _ in
      startedSignal.yield()

      for await _ in release { break }

      return .success(())
    }

    let saving = Task { await applet.saveAs() }

    for await _ in started { break }

    applet.close()
    releaseSignal.yield()

    _ = await saving.value

    XCTAssertEqual(applet.selected.record.path, original, "the closed tab took the new file")
  }

  /// Catches Clear File Pins dropping unsaved pins without asking. Cancel keeps them, and
  /// confirming clears.
  func testClearingWithUnsavedPinsAsksFirst() async throws {
    let (applet, host, _) = try await loaded(try GeoScratch(self))
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    host.answer = false
    applet.clearFile()
    await applet.asking?.value

    XCTAssertEqual(host.confirmations.count, 1)
    XCTAssertEqual(applet.filePinsShown.count, 2)
    XCTAssertTrue(applet.isDirty)

    host.answer = true
    applet.clearFile()
    await applet.asking?.value

    XCTAssertTrue(applet.filePinsShown.isEmpty)
    XCTAssertFalse(applet.isDirty)
  }

  /// Catches an open that takes the unsaved pins of the tab the user is in. An open adds a tab, so
  /// the edited tab keeps its pins and nothing is asked.
  func testOpeningAnotherFileLeavesUnsavedPinsInTheirOwnTab() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host, _) = try await loaded(scratch)
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let edited = applet.selected
    let other = try scratch.write("other.geojson", GeoFixtures.collection([]))

    applet.addTab(
      opening: other, startDirectory: scratch.url.path, for: nil)
    await applet.selected.untilSettled()

    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(applet.displayName, "other.geojson")
    XCTAssertTrue(edited.isDirty)
    XCTAssertEqual(edited.displayName, "places.geojson")
    XCTAssertTrue(host.confirmations.isEmpty)
  }

  /// Catches a routed open that asks about the unsaved pins or takes them. A file from Finder or
  /// File > Open reaches a map pane through `addTab(chosen:)`, the call the window's walk makes. It
  /// adds a selected tab, asks nothing, and leaves the edited tab dirty with its own file. The walk
  /// that picks this pane is proven by `NearestOpenTests`.
  func testARoutedOpenAddsATabOverUnsavedPinsAndAsksNothing() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host, _) = try await loaded(scratch)
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let edited = applet.selected
    let other = try scratch.write("other.geojson", GeoFixtures.collection([]))

    await applet.addTab(chosen: other).value
    await applet.selected.untilSettled()

    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(applet.displayName, "other.geojson")
    XCTAssertTrue(edited.isDirty)
    XCTAssertEqual(edited.displayName, "places.geojson")
    XCTAssertTrue(host.confirmations.isEmpty)
  }
}

/// Review findings in the applet: restored unsaved bytes, refused drags, and symlinked files.
@MainActor
final class PinEditReviewTests: XCTestCase {
  /// Catches unsaved pins from a closed pane being laid over a different file. The pane's own file
  /// is gone on reopen, so its unsaved pins cannot apply, and a file opened later in the pane must
  /// show as it is on disk.
  func testRestoredUnsavedPinsNeverLandOnAnotherFile() async throws {
    let scratch = try GeoScratch(self)
    let first = try scratch.write(
      "first.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.replaceSource(with: first, startDirectory: scratch.url.path)
    await applet.opening?.value
    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let description = applet.describe()
    try FileManager.default.removeItem(at: first)

    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    reopened.start(origin: .user)
    await reopened.opening?.value

    let second = try scratch.write(
      "second.geojson", GeoFixtures.collection([GeoFixtures.point("Z", 5, 5)]))
    reopened.replaceSource(with: second, startDirectory: scratch.url.path)
    await reopened.asking?.value
    await reopened.opening?.value
    await reopened.editing?.value

    XCTAssertEqual(reopened.document, try Data(contentsOf: second))
    XCTAssertFalse(reopened.isDirty)
    XCTAssertEqual(reopened.filePinsShown.map(\.label), ["Z"])
  }

  /// Catches a refused drag that leaves the pin where it was dropped while the file keeps it
  /// where it was. The pin goes back to the file's coordinate.
  func testARefusedDragPutsThePinBack() async throws {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 1))
    await applet.editing?.value

    let annotation = try XCTUnwrap(
      applet.content.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first)
    let old = annotation.pin
    annotation.coordinate = CLLocationCoordinate2D(latitude: 30, longitude: 30)

    let gone = GeoPin(id: "9:0", coordinate: old.coordinate, label: old.label)
    applet.update(
      gone,
      to: GeoPin(
        id: "9:0", coordinate: GeoCoordinate(latitude: 30, longitude: 30), label: old.label))
    await applet.editing?.value

    let shown = try XCTUnwrap(
      applet.content.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first)
    XCTAssertEqual(shown.coordinate.latitude, 1, accuracy: 0.0001)
  }

  /// Catches a pin in a geometry collection offered for dragging and editing, which the patcher
  /// refuses.
  func testAPinInAGeometryCollectionIsNotEditable() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "gc.geojson",
      #"{"type":"FeatureCollection","features":[{"type":"Feature","properties":{"name":"G"},"geometry":{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[1,2]}]}},{"type":"Feature","properties":{"name":"P"},"geometry":{"type":"Point","coordinates":[3,4]}}]}"#
    )
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    let editable = applet.content.mapView.annotations.compactMap { $0 as? MapPinAnnotation }
      .filter(\.isEditable).map(\.pin.label)
    XCTAssertEqual(editable, ["P"])
  }

  /// Catches a save that replaces a symlinked file with a plain one, which breaks the link. Also
  /// catches a save through the link that leaves the pane edited, so the next Save asks about a
  /// change on disk the map made itself.
  func testSaveThroughASymlinkKeepsTheLink() async throws {
    let scratch = try GeoScratch(self)
    let target = try scratch.write(
      "real.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let link = scratch.url.appendingPathComponent("link.geojson")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    applet.replaceSource(with: link, startDirectory: scratch.url.path)
    await applet.opening?.value

    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value
    _ = await applet.save()

    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType,
      .typeSymbolicLink)
    XCTAssertEqual(try Data(contentsOf: target), applet.document)
    XCTAssertFalse(applet.isDirty, "the saved pane still reads as edited")

    var asked = 0
    applet.resolveConflict = { _, _ -> SaveConflictChoice in
      asked += 1
      return .cancel
    }

    applet.addPin(at: GeoCoordinate(latitude: 3, longitude: 3))
    await applet.editing?.value
    let saved = await applet.save()

    XCTAssertTrue(saved)
    XCTAssertEqual(asked, 0, "the second save asked about the map's own write")
  }

  /// Catches a save through a link whose file was removed that takes the link for the file. It then
  /// asks about a changed file, and cannot write over the link.
  func testSaveThroughALinkToARemovedFileCreatesTheFile() async throws {
    let scratch = try GeoScratch(self)
    let target = try scratch.write(
      "real.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let link = scratch.url.appendingPathComponent("link.geojson")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    addTeardownBlock { @MainActor in applet.close() }
    applet.replaceSource(with: link, startDirectory: scratch.url.path)
    await applet.opening?.value

    var questions: [String] = []
    applet.resolveConflict = { _, _ -> SaveConflictChoice in
      questions.append("changed")
      return .cancel
    }
    applet.resolveRemoved = { _, _ -> SaveConflictChoice in
      questions.append("removed")
      return .overwrite
    }

    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value
    try FileManager.default.removeItem(at: target)
    let saved = await applet.save()

    XCTAssertEqual(questions, ["removed"])
    XCTAssertTrue(saved)
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType,
      .typeSymbolicLink)
    XCTAssertEqual(try? Data(contentsOf: target), applet.document)
  }
}
