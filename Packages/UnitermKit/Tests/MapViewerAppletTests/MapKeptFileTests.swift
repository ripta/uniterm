import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import FileWatchingTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest
import os

@testable import MapViewerApplet

/// A tab whose file changes on disk and cannot be read again. The tab holds the only copy of the
/// map then, so it keeps the pins and the undo history until the map is in a file.
///
/// Most changes are delivered by hand. One test waits for the shipped watcher.
@MainActor
final class MapKeptFileTests: XCTestCase {
  private struct Rig {
    let applet: MapViewerApplet
    let host: RecordingHost
    let scratch: GeoScratch
    let file: URL
    let saved: Data

    @MainActor var tab: MapTab { applet.selected }
    @MainActor var labels: [String?] { tab.filePinsShown.map(\.label) }
  }

  private enum Trouble: CaseIterable {
    case removed
    case locked
    case notGeoJSON

    func strike(_ file: URL) throws {
      switch self {
      case .removed:
        try FileManager.default.removeItem(at: file)
      case .locked:
        // A change of permissions alone raises no event, so a new locked file replaces it.
        let locked = file.appendingPathExtension("locked")
        try Data("{}".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        _ = rename(locked.path, file.path)
      case .notGeoJSON:
        try Data("not a map".utf8).write(to: file, options: .atomic)
      }
    }
  }

  /// A tab on a saved map of two pins, the second added here, so one undo step stands.
  private func rig(shippedWatch: Bool = false) async throws -> Rig {
    let scratch = try GeoScratch(self)
    let file = try scratch.write("a.geojson", Self.collection("A"))
    var lookups = SourceLookups.testing()

    // Only the test reports a change, unless the watch is what it tests. A real watch can report
    // one after the test has moved on.
    if !shippedWatch { lookups.watching = ScriptedFileLooking() }

    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups))
    let host = RecordingHost()

    applet.host = host
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await applet.editing?.value

    let saved = await applet.save()
    XCTAssertTrue(saved)
    addTeardownBlock { @MainActor in applet.close() }

    return Rig(
      applet: applet, host: host, scratch: scratch, file: file,
      saved: try Data(contentsOf: file))
  }

  private nonisolated static func collection(_ name: String) -> String {
    GeoFixtures.collection([GeoFixtures.point(name, 1, 1)])
  }

  private func change(_ tab: MapTab) async {
    tab.fileChangedOnDisk()
    await tab.checkingDisk?.value
    await tab.untilSettled()
    await tab.editing?.value
  }

  private func segments(_ tab: MapTab) -> [String] {
    tab.segments.compactMap(\.text)
  }

  private func keptWarnings(_ host: RecordingHost) -> [String] {
    host.posts.filter { $0.text.contains("was not read again") }.map(\.text)
  }

  /// Catches a reload that drops the pins and the undo history before it finds there is nothing
  /// to read, and a map that then counts as saved, so a close drops it without asking.
  func testAFileThatCannotBeReadAgainKeepsTheMapAsUnsaved() async throws {
    for trouble in Trouble.allCases {
      let rig = try await rig()
      let tab = rig.tab

      try trouble.strike(rig.file)
      await change(tab)

      XCTAssertEqual(tab.document, rig.saved, "\(trouble)")
      XCTAssertEqual(rig.labels.count, 2, "\(trouble)")
      XCTAssertTrue(tab.isDirty, "\(trouble)")
      XCTAssertTrue(tab.canSave, "\(trouble)")
      XCTAssertEqual(tab.unsavedWork?.label, "a.geojson", "\(trouble)")
      XCTAssertEqual(tab.title, "a.geojson \u{2014} Edited", "\(trouble)")
      XCTAssertTrue(segments(tab).contains("Edited"), "\(trouble)")
      XCTAssertTrue(segments(tab).contains("Changed on disk"), "\(trouble)")
      XCTAssertEqual(keptWarnings(rig.host).count, 1, "\(trouble): \(rig.host.sent)")
      XCTAssertEqual(tab.closedRecord.unsaved?.document, rig.saved, "\(trouble)")
      XCTAssertEqual(tab.closedRecord.unsaved?.base, rig.saved, "\(trouble)")

      // A second delivery for the same trouble says nothing more.
      await change(tab)
      XCTAssertEqual(keptWarnings(rig.host).count, 1, "\(trouble): \(rig.host.sent)")

      tab.undoManager.undo()
      await tab.editing?.value
      XCTAssertEqual(rig.labels, ["A"], "\(trouble)")
      XCTAssertTrue(tab.isDirty, "\(trouble)")

      tab.undoManager.redo()
      await tab.editing?.value
      XCTAssertEqual(tab.document, rig.saved, "\(trouble)")
      XCTAssertTrue(tab.isDirty, "\(trouble): no file holds the map after redo")
    }
  }

  /// Catches a removed file that Save writes without asking, asks about as a changed one, or
  /// cannot write, and a tab that stays unsaved once it has.
  func testSaveAsksAboutTheRemovedFileAndWritesItAgain() async throws {
    let rig = try await rig()
    let tab = rig.tab
    var changed = 0
    var removed = 0

    rig.applet.resolveConflict = { _, _ in
      changed += 1
      return .cancel
    }
    rig.applet.resolveRemoved = { _, _ in
      removed += 1
      return .overwrite
    }

    try Trouble.removed.strike(rig.file)
    await change(tab)

    let saved = await tab.save()

    XCTAssertTrue(saved)
    XCTAssertEqual([changed, removed], [0, 1])
    XCTAssertEqual(try Data(contentsOf: rig.file), rig.saved)
    XCTAssertFalse(tab.isDirty)
    XCTAssertFalse(segments(tab).contains("Edited"))
    XCTAssertFalse(segments(tab).contains("Changed on disk"))
    XCTAssertTrue(tab.undoManager.canUndo)
  }

  /// Catches a kept map that stays unsaved after Save As gave it a file.
  func testSaveAsGivesAKeptMapAFile() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let target = rig.scratch.url.appendingPathComponent("b.geojson")

    rig.applet.chooseSaveLocation = { _, _ in target }
    try Trouble.removed.strike(rig.file)
    await change(tab)

    let saved = await tab.saveAs()

    XCTAssertTrue(saved)
    XCTAssertEqual(try Data(contentsOf: target), rig.saved)
    XCTAssertFalse(tab.isDirty)
    XCTAssertFalse(segments(tab).contains("Changed on disk"))
  }

  /// Catches a kept map that another program's file replaces without a question, with its pins
  /// and undo history, and a Save that writes over that file without asking.
  func testAFileThatComesBackChangedIsNotReadOverAKeptMap() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let theirs = Data(Self.collection("Back").utf8)
    var changed = 0
    var removed = 0

    rig.applet.resolveConflict = { _, _ in
      changed += 1
      return .cancel
    }
    rig.applet.resolveRemoved = { _, _ in
      removed += 1
      return .cancel
    }

    try Trouble.removed.strike(rig.file)
    await change(tab)
    try theirs.write(to: rig.file, options: .atomic)
    await change(tab)

    XCTAssertEqual(tab.document, rig.saved)
    XCTAssertEqual(rig.labels.count, 2)
    XCTAssertTrue(tab.undoManager.canUndo)
    XCTAssertTrue(segments(tab).contains("Changed on disk"))
    assertSaysTheFileChanged(rig, "removed, then another file")

    let saved = await tab.save()

    XCTAssertFalse(saved)
    XCTAssertEqual([changed, removed], [1, 0])
    XCTAssertEqual(try Data(contentsOf: rig.file), theirs)

    // A second delivery of the same file says nothing more.
    await change(tab)
    assertSaysTheFileChanged(rig, "the same file again")

    tab.revert()
    await tab.untilSettled()

    XCTAssertEqual(rig.labels, ["Back"])
    XCTAssertFalse(tab.isDirty)
    XCTAssertFalse(segments(tab).contains("Changed on disk"))
  }

  /// Catches a map kept because its file could not be read, replaced once another map can be read
  /// there.
  func testAKeptMapThatCouldNotBeReadIsNotReplacedByAReadableFile() async throws {
    for trouble in [Trouble.locked, .notGeoJSON] {
      let rig = try await rig()
      let tab = rig.tab

      try trouble.strike(rig.file)
      await change(tab)
      try write("Back", to: rig.file)
      // An atomic write keeps the permissions of the file it replaces.
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: rig.file.path)
      await change(tab)

      XCTAssertEqual(tab.document, rig.saved, "\(trouble)")
      XCTAssertEqual(rig.labels.count, 2, "\(trouble)")
      XCTAssertTrue(tab.undoManager.canUndo, "\(trouble)")

      let notices = tab.statusNotices.map(\.text)

      XCTAssertTrue(
        notices.contains { $0.hasPrefix("The file changed on disk") }, "\(trouble): \(notices)")
      XCTAssertFalse(
        notices.contains { $0.contains("was not read again") }, "\(trouble): \(notices)")
      XCTAssertTrue(tab.isDirty, "\(trouble)")
    }
  }

  /// Catches a kept map replaced by a file that was not there when the change was checked and is
  /// by the time it is read, and one that loses its history to a read of its own bytes.
  func testAFileThatAppearsAsAKeptMapIsReadAgainDoesNotReplaceIt() async throws {
    for isOwn in [false, true] {
      let rig = try await rig()
      let tab = rig.tab
      let context = isOwn ? "its own bytes" : "another map"

      try Trouble.removed.strike(rig.file)
      await change(tab)
      tab.watcher?.stop()

      if isOwn {
        try rig.saved.write(to: rig.file, options: .atomic)
      } else {
        try write("Back", to: rig.file)
      }

      tab.readOnDisk = { _, _ in .unreadable }
      await change(tab)

      XCTAssertEqual(tab.document, rig.saved, context)
      XCTAssertTrue(tab.undoManager.canUndo, context)
      XCTAssertEqual(tab.isDirty, !isOwn, context)
      XCTAssertEqual(segments(tab).contains("Changed on disk"), !isOwn, context)
    }
  }

  /// Catches a kept map replaced by its own file, found under a new name with other content, and a
  /// tab that does not follow the file there.
  func testAKeptMapFollowsItsMovedFileWithoutReadingItOverTheMap() async throws {
    for isOwn in [false, true] {
      let scratch = try GeoScratch(self)
      let file = try scratch.write("a.geojson", Self.collection("A"))
      let moved = scratch.url.appendingPathComponent("moved.geojson")
      let applet = MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
      let host = RecordingHost()
      let context = isOwn ? "its own bytes" : "another map"

      applet.host = host
      applet.replaceSource(with: file, startDirectory: scratch.url.path)
      await applet.opening?.value
      addTeardownBlock { @MainActor in applet.close() }

      let tab = applet.selected
      let saved = try Data(contentsOf: file)

      tab.watcher?.stop()
      XCTAssertEqual(rename(file.path, moved.path), 0, context)
      try Trouble.notGeoJSON.strike(file)
      await change(tab)

      // Written in place, so the file stays the one the tab's bookmark names.
      if !isOwn { try Data(Self.collection("Back").utf8).write(to: moved) }

      try Trouble.removed.strike(file)
      await change(tab)

      XCTAssertEqual(tab.document, saved, context)
      XCTAssertEqual(tab.displayName, "moved.geojson", context)
      XCTAssertEqual(tab.isDirty, !isOwn, context)
      XCTAssertEqual(segments(tab).contains("Changed on disk"), !isOwn, context)
    }
  }

  /// Catches a file that comes back with the map's own bytes and still leaves the tab unsaved, or
  /// is loaded again and takes the undo history.
  func testAFileThatComesBackTheSameCountsAsSaved() async throws {
    let rig = try await rig()
    let tab = rig.tab

    try Trouble.removed.strike(rig.file)
    await change(tab)
    try rig.saved.write(to: rig.file, options: .atomic)
    await change(tab)

    XCTAssertFalse(tab.isDirty)
    XCTAssertFalse(segments(tab).contains("Edited"))
    XCTAssertFalse(segments(tab).contains("Changed on disk"))
    XCTAssertTrue(tab.undoManager.canUndo)
  }

  /// Catches a change to a kept map's file that drops an undo the user made while it was gone.
  func testAKeptMapWithAnEditIsNotReplacedWhenTheFileComesBack() async throws {
    let rig = try await rig()
    let tab = rig.tab

    try Trouble.removed.strike(rig.file)
    await change(tab)
    tab.undoManager.undo()
    await tab.editing?.value
    try Data(Self.collection("Back").utf8).write(to: rig.file, options: .atomic)
    await change(tab)

    XCTAssertEqual(rig.labels, ["A"])
    XCTAssertTrue(tab.isDirty)
    XCTAssertTrue(tab.undoManager.canRedo)
    XCTAssertTrue(segments(tab).contains("Changed on disk"))
  }

  /// Catches a tab with unsaved edits that says its file was not read again, when it never read it.
  func testATabWithUnsavedEditsOnlyWarnsWhenItsFileIsRemoved() async throws {
    let rig = try await rig()
    let tab = rig.tab

    tab.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))
    await tab.editing?.value
    try Trouble.removed.strike(rig.file)
    await change(tab)

    XCTAssertEqual(rig.labels.count, 3)
    XCTAssertTrue(tab.isDirty)
    XCTAssertEqual(keptWarnings(rig.host), [])
    XCTAssertTrue(
      tab.statusNotices.contains { $0.text.hasPrefix("The file changed on disk") })
  }

  private enum Elsewhere: CaseIterable {
    case removed
    case locked
    case notGeoJSON
    case anotherMap

    func strike(_ file: URL) throws {
      switch self {
      case .removed: try Trouble.removed.strike(file)
      case .locked: try Trouble.locked.strike(file)
      case .notGeoJSON: try Trouble.notGeoJSON.strike(file)
      case .anotherMap:
        try Data(MapKeptFileTests.collection("Theirs").utf8).write(to: file, options: .atomic)
      }
    }
  }

  /// A rig whose tab holds a third pin that its file does not.
  private func editedRig() async throws -> Rig {
    let rig = try await rig()

    rig.applet.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))
    await rig.tab.editing?.value

    return rig
  }

  private func undo(_ tab: MapTab) async {
    tab.undoManager.undo()
    await tab.editing?.value
    await tab.untilSettled()
  }

  private func assertHoldsTheOnlyCopy(_ rig: Rig, _ context: String) {
    XCTAssertEqual(rig.tab.document, rig.saved, context)
    XCTAssertTrue(rig.tab.isDirty, context)
    XCTAssertEqual(rig.tab.unsavedWork?.label, "a.geojson", context)
    XCTAssertEqual(rig.tab.title, "a.geojson \u{2014} Edited", context)
    XCTAssertEqual(rig.tab.closedRecord.unsaved?.document, rig.saved, context)
  }

  /// Catches an undo back to the last saved pins that counts them as saved when no file holds them
  /// any more, so a close drops them without asking.
  func testAnUndoBackToTheSavedPinsStaysUnsavedOnceTheFileNoLongerHoldsThem() async throws {
    for trouble in Elsewhere.allCases {
      let rig = try await editedRig()
      let tab = rig.tab

      // The test delivers each change itself, so none lands after the undo on its own.
      tab.watcher?.stop()
      try trouble.strike(rig.file)
      await change(tab)
      await undo(tab)

      assertHoldsTheOnlyCopy(rig, "\(trouble)")

      // A later delivery for the same file replaces nothing.
      await change(tab)
      assertHoldsTheOnlyCopy(rig, "\(trouble), delivered again")
      XCTAssertTrue(tab.undoManager.canRedo, "\(trouble)")

      // The file may be locked, so it goes before the saved bytes come back.
      if FileManager.default.fileExists(atPath: rig.file.path) {
        try FileManager.default.removeItem(at: rig.file)
      }

      try rig.saved.write(to: rig.file, options: .atomic)
      await change(tab)

      XCTAssertFalse(tab.isDirty, "\(trouble): the file is back")
      XCTAssertFalse(segments(tab).contains("Changed on disk"), "\(trouble)")
    }
  }

  /// Catches a file that comes back under unsaved edits and still reads as changed.
  func testAFileThatComesBackUnderUnsavedEditsNoLongerReadsAsChanged() async throws {
    let rig = try await editedRig()
    let tab = rig.tab

    tab.watcher?.stop()
    try Trouble.removed.strike(rig.file)
    await change(tab)
    try rig.saved.write(to: rig.file, options: .atomic)
    await change(tab)

    XCTAssertTrue(tab.isDirty)
    XCTAssertFalse(segments(tab).contains("Changed on disk"))

    await undo(tab)
    XCTAssertFalse(tab.isDirty)
  }

  /// Catches a Revert that finds the file gone or unreadable with no change delivered first, and
  /// an undo that then counts the pins as saved.
  func testAFailedRevertLeavesTheSavedPinsUnsavedAfterUndo() async throws {
    for trouble in Trouble.allCases {
      let rig = try await editedRig()
      let tab = rig.tab

      tab.watcher?.stop()
      try trouble.strike(rig.file)
      tab.revert()
      await tab.untilSettled()
      await undo(tab)

      assertHoldsTheOnlyCopy(rig, "\(trouble)")
    }
  }

  /// Catches a Save that finds the file changed with no change delivered first, as on a drive that
  /// reports none, and is cancelled. An undo must not then count the pins as saved.
  func testACancelledSaveOverAChangedFileLeavesTheSavedPinsUnsavedAfterUndo() async throws {
    for trouble in Elsewhere.allCases {
      let rig = try await editedRig()
      let tab = rig.tab

      rig.applet.resolveConflict = { _, _ in .cancel }
      rig.applet.resolveRemoved = { _, _ in .cancel }
      tab.watcher?.stop()
      try trouble.strike(rig.file)

      let saved = await tab.save()

      XCTAssertFalse(saved, "\(trouble)")
      await undo(tab)
      assertHoldsTheOnlyCopy(rig, "\(trouble)")
    }
  }

  /// Catches a reopened tab whose edits are taken back by hand, and then counts as saved over a
  /// file that holds another map.
  func testAReopenedTabEditedBackToItsSavedPinsStaysUnsavedOverAChangedFile() async throws {
    let rig = try await editedRig()
    let description = rig.applet.describe()

    try write("Back", to: rig.file)

    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    addTeardownBlock { @MainActor in reopened.close() }
    reopened.start(origin: .user)

    let tab = reopened.selected

    await tab.untilSettled()
    await tab.editing?.value

    let added = try XCTUnwrap(reopened.filePinsShown.last)

    tab.remove(added)
    await tab.editing?.value
    await tab.untilSettled()

    XCTAssertEqual(tab.document, rig.saved)
    XCTAssertTrue(tab.isDirty)
    XCTAssertEqual(tab.unsavedWork?.label, "a.geojson")
  }

  /// Catches a reload that replaces the map after an undo made while it was reading.
  func testAnUndoMadeWhileTheFileIsReadAgainIsKept() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let script = ReadScript()
    let (started, starts) = AsyncStream.makeStream(of: Void.self)
    let hold = script.hold("a.geojson")

    script.notifyOnStart { _ in starts.yield() }
    tab.readDocument = { await script.read($0, $1, $2) }
    // The test delivers each change itself, so one read is held and no other starts.
    tab.watcher?.stop()
    try Data(Self.collection("Theirs").utf8).write(to: rig.file, options: .atomic)
    tab.fileChangedOnDisk()

    var turns = started.makeAsyncIterator()
    _ = await turns.next()

    tab.undoManager.undo()
    await hold.open()
    await tab.untilSettled()
    await tab.editing?.value

    XCTAssertEqual(rig.labels, ["A"])
    XCTAssertTrue(tab.isDirty)
    XCTAssertTrue(tab.undoManager.canRedo)
    XCTAssertTrue(segments(tab).contains("Changed on disk"))
  }

  /// Catches a reload still running when the file takes back the map's own bytes, which then
  /// drops the undo history for nothing.
  func testAFileThatChangesBackWhileItIsReadAgainKeepsTheHistory() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let script = ReadScript()
    let (started, starts) = AsyncStream.makeStream(of: Void.self)
    let hold = script.hold("a.geojson")

    script.notifyOnStart { _ in starts.yield() }
    tab.readDocument = { await script.read($0, $1, $2) }
    tab.watcher?.stop()
    try Data(Self.collection("Theirs").utf8).write(to: rig.file, options: .atomic)
    tab.fileChangedOnDisk()

    var turns = started.makeAsyncIterator()
    _ = await turns.next()

    try rig.saved.write(to: rig.file, options: .atomic)
    tab.fileChangedOnDisk()
    await tab.checkingDisk?.value
    await hold.open()
    await tab.untilSettled()

    XCTAssertEqual(tab.document, rig.saved)
    XCTAssertFalse(tab.isDirty)
    XCTAssertTrue(tab.undoManager.canUndo)
  }

  /// Catches a reload that replaces the map while a save is under way, and a change met during a
  /// save that is never read once the save ends.
  func testAChangeDuringASaveIsReadOnceTheSaveEnds() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let panel = HeldStep()
    let theirs = Data(Self.collection("Theirs").utf8)

    rig.applet.chooseSaveLocation = { _, _ in
      await panel.wait()
      return nil
    }
    tab.watcher?.stop()

    let saving = Task { await tab.saveAs() }
    await panel.entered()
    try theirs.write(to: rig.file, options: .atomic)
    await change(tab)

    XCTAssertEqual(tab.document, rig.saved)

    let read = expectation(description: "the change was checked again")
    checks(tab, fulfill: read) { $0 == theirs }
    await panel.open()
    _ = await saving.value
    await fulfillment(of: [read], timeout: 5)
    await tab.checkingDisk?.value
    await tab.untilSettled()

    XCTAssertEqual(rig.labels, ["Theirs"])
  }

  /// Catches a Revert that lands after Save As moved the tab to another file, and puts the old
  /// file's pins under the new file's name.
  func testARevertThatSaveAsOvertakesChangesNothing() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let target = rig.scratch.url.appendingPathComponent("b.geojson")
    let script = ReadScript()
    let (started, starts) = AsyncStream.makeStream(of: Void.self)
    let hold = script.hold("a.geojson")

    tab.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))
    await tab.editing?.value
    let edited = tab.document

    rig.applet.chooseSaveLocation = { _, _ in target }
    script.notifyOnStart { _ in starts.yield() }
    tab.readDocument = { await script.read($0, $1, $2) }
    tab.revert()

    var turns = started.makeAsyncIterator()
    _ = await turns.next()

    let saved = await tab.saveAs()
    await hold.open()
    await tab.untilSettled()

    XCTAssertTrue(saved)
    XCTAssertEqual(tab.document, edited)
    XCTAssertEqual(tab.displayName, "b.geojson")
    XCTAssertFalse(tab.isDirty)
  }

  /// Catches a reopened tab that drops a kept map's pins for the file that has since come back with
  /// other content, or shows them as saved over it.
  func testAReopenedKeptMapKeepsItsPinsWhenTheFileThatCameBackDiffers() async throws {
    let rig = try await rig()

    try Trouble.removed.strike(rig.file)
    await change(rig.tab)

    let description = rig.applet.describe()

    try write("Back", to: rig.file)

    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    addTeardownBlock { @MainActor in reopened.close() }
    reopened.start(origin: .user)

    let tab = reopened.selected

    await tab.untilSettled()
    await tab.editing?.value

    XCTAssertEqual(tab.document, rig.saved)
    XCTAssertEqual(reopened.filePinsShown.count, 2)
    XCTAssertTrue(reopened.isDirty)
    XCTAssertTrue(reopened.segments.map(\.text).contains("Changed on disk"))

    tab.revert()
    await tab.untilSettled()

    XCTAssertEqual(reopened.filePinsShown.map(\.label), ["Back"])
    XCTAssertFalse(reopened.isDirty)
  }

  /// Brings a closed tab back and reads its file, as the pane does once the tab is shown.
  private func reopen(_ description: AppletDescription) async throws -> (
    MapViewerApplet, RecordingHost
  ) {
    let applet = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    applet.host = host
    addTeardownBlock { @MainActor in applet.close() }
    applet.start(origin: .user)
    await applet.selected.untilSettled()
    await applet.selected.editing?.value

    return (applet, host)
  }

  private func assertCameBackKept(
    _ applet: MapViewerApplet, holding pins: Data?, _ context: String
  ) {
    let tab = applet.selected

    XCTAssertEqual(tab.document, pins, context)
    XCTAssertTrue(applet.isDirty, context)
    XCTAssertEqual(tab.unsavedWork?.label, tab.displayName, context)
    XCTAssertEqual(tab.closedRecord.unsaved?.document, pins, context)
    XCTAssertTrue(
      tab.statusNotices.contains { $0.text.contains("was not read again") },
      "\(context): \(tab.statusNotices.map(\.text))")
  }

  /// Catches a reopen that drops the pins a closed tab carried because its file does not read, and
  /// a Save at the next close that then reports success.
  func testAReopenedTabWhoseFileCannotBeReadComesBackWithItsPins() async throws {
    for trouble in Trouble.allCases {
      for isEdited in [false, true] {
        let rig = try await isEdited ? editedRig() : rig()
        let context = "\(trouble), edited: \(isEdited)"

        rig.tab.watcher?.stop()

        // A map with no edit is carried across a close only once it is a kept one.
        if !isEdited {
          try trouble.strike(rig.file)
          await change(rig.tab)
        }

        let pins = rig.tab.document
        let description = rig.applet.describe()

        if isEdited { try trouble.strike(rig.file) }

        let (reopened, host) = try await reopen(description)

        assertCameBackKept(reopened, holding: pins, context)
        XCTAssertEqual(reopened.filePinsShown.count, isEdited ? 3 : 2, context)
        XCTAssertEqual(host.posts.filter { $0.level == .error }.map(\.text), [], context)

        // A second close before the file reads carries the same pins.
        let (again, _) = try await reopen(reopened.describe())

        assertCameBackKept(again, holding: pins, "\(context), again")

        var asked = 0

        again.resolveConflict = { _, _ in
          asked += 1
          return .cancel
        }
        again.resolveRemoved = { _, _ in
          asked += 1
          return .cancel
        }

        let saved = await again.saveUnsavedWork(again.unsavedWork)

        XCTAssertFalse(saved, context)
        XCTAssertEqual(asked, 1, context)
        XCTAssertEqual(again.selected.document, pins, context)
      }
    }
  }

  /// Catches a Save at a close, made before the reopened tab read its file, that reports success
  /// without writing, or writes over a removed file without asking.
  func testASaveAtACloseOfAnUnreadTabAsksBeforeItWritesARemovedFile() async throws {
    let rig = try await editedRig()
    let pins = try XCTUnwrap(rig.tab.document)
    let description = rig.applet.describe()

    rig.tab.watcher?.stop()
    try Trouble.removed.strike(rig.file)

    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    var asked = 0

    reopened.host = host
    reopened.resolveRemoved = { _, _ in
      asked += 1
      return .overwrite
    }
    addTeardownBlock { @MainActor in reopened.close() }

    let saved = await reopened.saveUnsavedWork(reopened.unsavedWork)

    XCTAssertTrue(saved)
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(try? Data(contentsOf: rig.file), pins)
    XCTAssertFalse(reopened.isDirty)
  }

  /// Catches a Save that reports success while the tab still waits to read the pins it holds.
  func testASaveBeforeTheReopenedTabReadsItsFileDoesNotReportSuccess() async throws {
    let rig = try await editedRig()
    let reopened = try MapViewerApplet(
      restoring: rig.applet.describe(), directories: DirectoryResolver.testing(),
      sources: .testing())
    addTeardownBlock { @MainActor in reopened.close() }

    let saved = await reopened.selected.save()

    XCTAssertFalse(saved)
    XCTAssertTrue(reopened.selected.hasUnsavedWork)
  }

  /// Catches a Save at a close that reports success after the carried pins were let go, as pins
  /// that name another file are, and lost pins reported as a warning, which clears in seconds.
  func testASaveAtACloseThatDropsTheCarriedPinsDoesNotReportSuccess() async throws {
    let rig = try await rig()
    let plain = try MapViewerDescription(path: rig.file.path).appletDescription()
    let other = rig.scratch.url.appendingPathComponent("other.geojson").path
    let pins = Data(Self.collection("Unsaved").utf8)
    let description = AppletDescription(
      type: plain.type, version: plain.version, payload: plain.payload,
      undoState: AppletUndoState(
        MapViewerPane.undoPart(
          closed: [], unsaved: [0: UnsavedPins(document: pins, base: rig.saved, path: other)])))
    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    reopened.host = host
    addTeardownBlock { @MainActor in reopened.close() }

    let saved = await reopened.saveUnsavedWork(reopened.unsavedWork)

    XCTAssertFalse(saved)
    XCTAssertEqual(host.posts.filter { $0.level == .error }.count, 1, "\(host.sent)")
  }

  /// Catches a tab that came back kept and then does not settle against the file once it reads.
  func testAReopenedKeptMapSettlesOnceItsFileReads() async throws {
    for isSame in [false, true] {
      let rig = try await rig()
      let context = isSame ? "its own bytes" : "another map"

      rig.tab.watcher?.stop()
      try Trouble.removed.strike(rig.file)
      await change(rig.tab)

      let (reopened, _) = try await reopen(rig.applet.describe())
      let tab = reopened.selected

      tab.watcher?.stop()

      if isSame {
        try rig.saved.write(to: rig.file, options: .atomic)
      } else {
        try write("Back", to: rig.file)
      }

      await change(tab)

      XCTAssertEqual(tab.document, rig.saved, context)
      XCTAssertEqual(tab.isDirty, !isSame, context)
      XCTAssertEqual(segments(tab).contains("Changed on disk"), !isSame, context)
      XCTAssertFalse(
        tab.statusNotices.contains { $0.text.contains("was not read again") }, context)
    }
  }

  /// Catches the pins of a closed tab dropped because its file moved and does not read where it
  /// is found.
  func testAReopenedTabKeepsItsPinsWhenItsMovedFileCannotBeRead() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write("a.geojson", Self.collection("A"))
    let moved = scratch.url.appendingPathComponent("moved.geojson")
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await applet.editing?.value
    addTeardownBlock { @MainActor in applet.close() }

    let pins = applet.selected.document
    let description = applet.describe()

    applet.selected.watcher?.stop()
    XCTAssertEqual(rename(file.path, moved.path), 0)
    // Written in place, so the file stays the one the tab's bookmark names.
    try Data("not a map".utf8).write(to: moved)

    let (reopened, host) = try await reopen(description)

    assertCameBackKept(reopened, holding: pins, "moved")
    XCTAssertEqual(reopened.selected.displayName, "moved.geojson")
    XCTAssertEqual(host.posts.filter { $0.level == .error }.map(\.text), [])
  }

  /// A closed tab with a third pin that its file does not hold, brought back and not yet read.
  private func unreadReopened() async throws -> (
    Rig, MapViewerApplet, RecordingHost, pins: Data?
  ) {
    let rig = try await editedRig()
    let reopened = try MapViewerApplet(
      restoring: rig.applet.describe(), directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()

    reopened.host = host
    addTeardownBlock { @MainActor in reopened.close() }

    return (rig, reopened, host, rig.tab.document)
  }

  /// Catches a file opened into a reopened tab that has not read its own, or is still reading it,
  /// that drops the tab's unsaved pins without the question a tab with edits asks, or reports
  /// them lost after the user agreed to discard them.
  func testAFileOpenedIntoAnUnreadReopenedTabAsksBeforeItDropsThePins() async throws {
    for isReading in [false, true] {
      for discards in [false, true] {
        let (rig, reopened, host, pins) = try await unreadReopened()
        let other = try rig.scratch.write("other.geojson", Self.collection("Other"))
        let context = "reading: \(isReading), discards: \(discards)"
        let tab = reopened.selected
        var own: HeldStep?

        if isReading {
          own = holdFirstRead(tab)
          reopened.start(origin: .user)
          await own?.entered()
        }

        host.answer = discards

        let load = reopened.beginAsideLoad(of: other, startDirectory: rig.scratch.url.path)
        let result = await load.result

        XCTAssertEqual(host.confirmations.count, 1, context)

        await own?.open()
        reopened.start(origin: .user)
        await tab.untilSettled()
        await tab.editing?.value

        if discards {
          XCTAssertNoThrow(try result.get(), context)
          XCTAssertEqual(reopened.filePinsShown.map(\.label), ["Other"], context)
          XCTAssertFalse(tab.hasUnsavedWork, context)
        } else {
          XCTAssertThrowsError(try result.get(), context)
          XCTAssertEqual(tab.document, pins, context)
          XCTAssertTrue(tab.hasUnsavedWork, context)
        }

        XCTAssertEqual(host.posts.filter { $0.level == .error }.map(\.text), [], context)
      }
    }
  }

  /// Catches Clear File Pins dropping the pins of a reopened tab that has not read its file, with
  /// no question first.
  func testClearingAnUnreadReopenedTabAsksBeforeItDropsThePins() async throws {
    for discards in [false, true] {
      let (_, reopened, host, _) = try await unreadReopened()
      let context = "discards: \(discards)"

      host.answer = discards
      reopened.clearFile()
      await reopened.asking?.value

      XCTAssertEqual(host.confirmations.count, 1, context)
      XCTAssertEqual(reopened.selected.hasUnsavedWork, !discards, context)
      XCTAssertEqual(reopened.selected.displayName == "a.geojson", !discards, context)
      XCTAssertEqual(host.posts.filter { $0.level == .error }.map(\.text), [], context)
    }
  }

  /// Catches a save for a close that reports success when its tab closed while the file was still
  /// being read. Nothing was written, and a quit that went on would lose the pins.
  func testASaveAtACloseOfATabThatClosesWhileItReadsDoesNotReportSuccess() async throws {
    let (rig, reopened, host, _) = try await unreadReopened()
    let read = holdFirstRead(reopened.selected)
    let listed = reopened.unsavedWork
    let saving = Task { await reopened.saveUnsavedWork(listed) }

    await read.entered()
    reopened.close()
    await read.open()

    let saved = await saving.value

    XCTAssertFalse(saved)
    XCTAssertEqual(try Data(contentsOf: rig.file), rig.saved)

    // The pane is gone, so no Reopen Closed Tab of its own holds the tab, and it says none does.
    XCTAssertEqual(
      host.sent.filter { $0.text.contains("was not saved") }.map(\.text),
      ["\u{201C}a.geojson\u{201D} was not saved, since it closed while its file was being read."])
  }

  /// Moves a file into a Trash folder of the test's own, which the rule knows by its name. It is
  /// a rename, as the system's move on one volume is.
  @discardableResult
  private func trash(_ file: URL, in scratch: GeoScratch) throws -> URL {
    let folder = scratch.url.appendingPathComponent(".Trash")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let target = folder.appendingPathComponent(file.lastPathComponent)

    XCTAssertEqual(rename(file.path, target.path), 0)

    return target
  }

  /// A tab that has only opened its file, so its bookmark names the file as it is.
  private func opened(_ name: String = "a.geojson") async throws -> (
    MapViewerApplet, GeoScratch, URL
  ) {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(name, Self.collection("A"))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    addTeardownBlock { @MainActor in applet.close() }

    return (applet, scratch, file)
  }

  private func saysTrashed(_ tab: MapTab, _ context: String) {
    XCTAssertTrue(
      tab.statusNotices.contains { $0.text.contains("was moved to the Trash") },
      "\(context): \(tab.statusNotices.map(\.text))")
  }

  /// Saves over a removed file, and checks that the file in the Trash was left alone.
  private func assertSaveAsksAsForARemovedFile(
    _ applet: MapViewerApplet, writing file: URL, leaving trashed: URL, _ context: String
  ) async throws {
    let left = try Data(contentsOf: trashed)
    let pins = applet.selected.document
    var asked = (removed: 0, changed: 0)

    applet.resolveRemoved = { _, _ in
      asked.removed += 1
      return .overwrite
    }
    applet.resolveConflict = { _, _ in
      asked.changed += 1
      return .cancel
    }

    let saved = await applet.selected.save()

    XCTAssertTrue(saved, context)
    XCTAssertEqual([asked.removed, asked.changed], [1, 0], context)
    XCTAssertEqual(try Data(contentsOf: file), pins, context)
    XCTAssertEqual(try Data(contentsOf: trashed), left, context)
    XCTAssertFalse(applet.selected.isDirty, context)
  }

  /// Catches a map that follows its file into the Trash, drops its history, shows as saved, and
  /// then saves into the Trash.
  func testAFileMovedToTheTrashCountsAsRemoved() async throws {
    for saves in [false, true] {
      let (applet, scratch, file) = try await opened()
      let tab = applet.selected
      let context = "saved first: \(saves)"

      tab.watcher?.stop()

      if saves {
        applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
        await tab.editing?.value

        let saved = await tab.save()
        XCTAssertTrue(saved, context)

        // No change is delivered for the save, as on a drive that reports none.
        await tab.bookmarking?.value
      }

      let pins = tab.document
      let trashed = try trash(file, in: scratch)

      await change(tab)

      XCTAssertEqual(tab.document, pins, context)
      XCTAssertEqual(tab.displayName, "a.geojson", context)
      XCTAssertEqual(tab.closedRecord.record.path, file.path, context)
      XCTAssertEqual(tab.undoManager.canUndo, saves, context)
      XCTAssertTrue(tab.isDirty, context)
      saysTrashed(tab, context)

      try await assertSaveAsksAsForARemovedFile(
        applet, writing: file, leaving: trashed, context)
    }
  }

  /// Catches a map with unsaved edits that says only that its file changed, or counts as saved
  /// after undo takes the edits back.
  func testAnEditedMapSaysItsFileWasMovedToTheTrash() async throws {
    let (applet, scratch, file) = try await opened()
    let tab = applet.selected

    tab.watcher?.stop()
    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await tab.editing?.value
    try trash(file, in: scratch)
    await change(tab)

    saysTrashed(tab, "edited")

    await undo(tab)
    XCTAssertTrue(tab.isDirty)
  }

  /// Catches a Revert that reads the file in the Trash over the map.
  func testARevertDoesNotReadTheFileInTheTrash() async throws {
    let (applet, scratch, file) = try await opened()
    let tab = applet.selected

    tab.watcher?.stop()
    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await tab.editing?.value

    let pins = tab.document

    try trash(file, in: scratch)
    tab.revert()
    await tab.untilSettled()

    XCTAssertEqual(tab.document, pins)
    XCTAssertEqual(tab.closedRecord.record.path, file.path)
    XCTAssertTrue(tab.isDirty)
    XCTAssertTrue(
      tab.statusNotices.allSatisfy { !$0.text.hasPrefix("Moved. Found at") },
      "\(tab.statusNotices.map(\.text))")
  }

  /// Catches a restore or a reopen that follows a file into the Trash, with or without pins that
  /// only the closed tab holds.
  func testAReopenDoesNotFollowTheFileIntoTheTrash() async throws {
    for hasPins in [false, true] {
      let (applet, scratch, file) = try await opened()
      let context = "unsaved pins: \(hasPins)"

      applet.selected.watcher?.stop()

      if hasPins {
        applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
        await applet.selected.editing?.value
      }

      let pins = hasPins ? applet.selected.document : nil
      let description = applet.describe()

      try trash(file, in: scratch)

      let (reopened, _) = try await reopen(description)
      let tab = reopened.selected

      XCTAssertEqual(tab.document, pins, context)
      XCTAssertEqual(tab.closedRecord.record.path, file.path, context)
      XCTAssertEqual(tab.isDirty, hasPins, context)
      saysTrashed(tab, context)
    }
  }

  /// Catches a file given a new name by Save As that is then not known to go to the Trash, and one
  /// renamed elsewhere after a save that is not followed.
  func testAFileSavedUnderANewNameIsTrackedToTheTrashAndElsewhere() async throws {
    for isTrashed in [false, true] {
      let (applet, scratch, _) = try await opened()
      let tab = applet.selected
      let target = scratch.url.appendingPathComponent("b.geojson")
      let context = "trashed: \(isTrashed)"

      applet.chooseSaveLocation = { _, _ in target }

      let saved = await tab.saveAs()

      XCTAssertTrue(saved, context)
      tab.watcher?.stop()
      await tab.bookmarking?.value

      if isTrashed {
        try trash(target, in: scratch)
      } else {
        XCTAssertEqual(
          rename(target.path, scratch.url.appendingPathComponent("c.geojson").path), 0)
      }

      await change(tab)

      XCTAssertEqual(tab.displayName, isTrashed ? "b.geojson" : "c.geojson", context)
      XCTAssertEqual(tab.isDirty, isTrashed, context)

      if isTrashed { saysTrashed(tab, context) }
    }
  }

  /// Catches a map the user opened from the Trash that is then treated as removed.
  func testAMapOpenedFromTheTrashOpensAsUsualAndIsFollowedThere() async throws {
    let scratch = try GeoScratch(self)
    let outside = try scratch.write("a.geojson", Self.collection("A"))
    let file = try trash(outside, in: scratch)
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    addTeardownBlock { @MainActor in applet.close() }

    let tab = applet.selected

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A"])
    XCTAssertFalse(tab.isDirty)

    tab.watcher?.stop()
    XCTAssertEqual(
      rename(file.path, file.deletingLastPathComponent().appendingPathComponent("b.geojson").path),
      0)
    await change(tab)

    XCTAssertEqual(tab.displayName, "b.geojson")
    XCTAssertFalse(tab.isDirty)
  }

  /// The system's own move to a Trash. The volume is a disk image of the test's own, so nothing is
  /// put in the user's Trash, and the file goes away with the image.
  func testAFileTheSystemMovesToTheTrashCountsAsRemoved() async throws {
    let scratch = try GeoScratch(self)
    let mount = try volume(in: scratch)
    let file = mount.appendingPathComponent("a.geojson")

    try Data(Self.collection("A").utf8).write(to: file)

    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    var moved: NSURL?

    applet.replaceSource(with: file, startDirectory: mount.path)
    await applet.opening?.value
    addTeardownBlock { @MainActor in applet.close() }

    let tab = applet.selected

    tab.watcher?.stop()

    do {
      try FileManager.default.trashItem(at: file, resultingItemURL: &moved)
    } catch {
      throw XCTSkip("this host moves nothing to the Trash for a test: \(error)")
    }

    let trashed = try XCTUnwrap(moved as URL?)

    XCTAssertTrue(trashed.path.contains("/.Trashes/"), trashed.path)
    await change(tab)

    XCTAssertEqual(tab.closedRecord.record.path, file.path)
    XCTAssertTrue(tab.isDirty, trashed.path)
    saysTrashed(tab, trashed.path)
  }

  /// A small volume of the test's own, detached when the test ends.
  private func volume(in scratch: GeoScratch) throws -> URL {
    let image = scratch.url.appendingPathComponent("trash.dmg").path
    let mount = scratch.url.appendingPathComponent("mnt")
    let mounted = mount.path

    try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
    try Self.hdiutil(["create", "-size", "8m", "-fs", "APFS", "-volname", "umap", image])
    try Self.hdiutil(["attach", "-nobrowse", "-mountpoint", mounted, image])
    addTeardownBlock { try? Self.hdiutil(["detach", "-force", mounted]) }

    return mount
  }

  private nonisolated static func hdiutil(_ arguments: [String]) throws {
    let process = Process()

    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice

    do {
      try process.run()
    } catch {
      throw XCTSkip("hdiutil could not run: \(error)")
    }

    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
      throw XCTSkip("hdiutil \(arguments[0]) failed with \(process.terminationStatus)")
    }
  }

  /// Catches a Revert that a later write cancels without a word, or that ends on a file older
  /// than the one there now.
  func testARevertEndsOnTheNewestFileWhenItIsWrittenAgainDuringTheRead() async throws {
    for isKept in [true, false] {
      let rig = try await isKept ? rig() : editedRig()
      let tab = rig.tab
      let context = "kept: \(isKept)"

      tab.watcher?.stop()

      if isKept {
        try Trouble.removed.strike(rig.file)
        await change(tab)
      }

      try write("Second", to: rig.file)

      if isKept { await change(tab) }

      let read = holdFirstRead(tab)

      tab.revert()
      await read.entered()

      try write("Third", to: rig.file)
      tab.fileChangedOnDisk()
      await tab.checkingDisk?.value
      await read.open()
      await tab.untilSettled()
      await tab.checkingDisk?.value
      await tab.untilSettled()

      XCTAssertEqual(rig.labels, ["Third"], context)
      XCTAssertFalse(tab.isDirty, context)
      XCTAssertFalse(segments(tab).contains("Changed on disk"), context)
    }
  }

  /// Catches Go Back after a reader refused the pins a closed tab carried that leaves no map, so
  /// a close no longer asks.
  func testGoBackOverRefusedCarriedPinsKeepsAMapThatACloseAsksAbout() async throws {
    let rig = try await editedRig()
    let pins = try XCTUnwrap(rig.tab.document)
    let description = rig.applet.describe()

    rig.tab.watcher?.stop()
    try Trouble.removed.strike(rig.file)

    let reopened = try MapViewerApplet(
      restoring: description, directories: DirectoryResolver.testing(), sources: .testing())
    addTeardownBlock { @MainActor in reopened.close() }

    let tab = reopened.selected

    tab.readLayer = { bytes, path in
      guard bytes != pins else {
        return .failure(.invalid(path: path, reason: "refused for the test."))
      }

      return await GeoJSONFileReader.layer(of: bytes, path: path)
    }

    reopened.start(origin: .user)
    await tab.untilSettled()

    XCTAssertNotNil(tab.readRefusal)

    tab.goBackToLastReadableMap()
    await tab.untilSettled()

    XCTAssertEqual(tab.document, rig.saved)
    XCTAssertTrue(tab.isDirty)
    XCTAssertEqual(tab.unsavedWork?.label, "a.geojson")

    await undo(tab)
    XCTAssertEqual(tab.document, pins)
  }

  /// Catches a slow renewal of the bookmark that ends after a later one, and leaves the record
  /// naming a file that was replaced.
  func testALaterRenewalOfTheBookmarkWins() async throws {
    let (applet, scratch, file) = try await opened()
    let tab = applet.selected
    let step = HeldStep()
    let taken = OSAllocatedUnfairLock(initialState: false)
    let resolve = tab.renewalResolver

    tab.watcher?.stop()
    tab.renewalResolver = { path, bookmark in
      let resolved = await resolve(path, bookmark)
      let isFirst = taken.withLock { taken in
        defer { taken = true }
        return !taken
      }

      if isFirst { await step.wait() }

      return resolved
    }

    // Each atomic write puts another file at the path, with the bytes the map holds.
    let bytes = try Data(contentsOf: file)

    try bytes.write(to: file, options: .atomic)
    await change(tab)
    await step.entered()

    let first = tab.bookmarking

    try bytes.write(to: file, options: .atomic)
    await change(tab)
    await tab.bookmarking?.value
    await step.open()
    await first?.value

    XCTAssertEqual(rename(file.path, scratch.url.appendingPathComponent("b.geojson").path), 0)
    await change(tab)

    XCTAssertEqual(tab.displayName, "b.geojson")
    XCTAssertFalse(tab.isDirty)
  }

  /// Makes the tab's first read of its file take the bytes and then wait, so it holds what the
  /// file held when it started. Later reads pass.
  private func holdFirstRead(_ tab: MapTab) -> HeldStep {
    let step = HeldStep()
    let taken = OSAllocatedUnfairLock(initialState: false)

    tab.readDocument = { _, _, parse in
      let read = await parse()
      let isFirst = taken.withLock { taken in
        defer { taken = true }
        return !taken
      }

      if isFirst { await step.wait() }

      return read
    }

    return step
  }

  private func write(_ name: String, to url: URL) throws {
    try Data(Self.collection(name).utf8).write(to: url, options: .atomic)
  }

  private func changedWarnings(_ host: RecordingHost) -> [String] {
    host.posts.filter { $0.text.hasPrefix("The file changed on disk") }.map(\.text)
  }

  private func assertSaysTheFileChanged(_ rig: Rig, _ context: String) {
    let notices = rig.tab.statusNotices.map(\.text)

    XCTAssertTrue(
      notices.contains { $0.hasPrefix("The file changed on disk") }, "\(context): \(notices)")
    XCTAssertFalse(
      notices.contains { $0.contains("was not read again") }, "\(context): \(notices)")
    XCTAssertEqual(changedWarnings(rig.host).count, 1, "\(context): \(rig.host.sent)")
    XCTAssertTrue(rig.tab.isDirty, context)
  }

  /// Catches a kept map's warning that still says the file could not be read once the file is
  /// back with other content, and hides that it changed.
  func testAKeptMapWithAnUndoSaysItsFileChanged() async throws {
    let rig = try await rig()
    let tab = rig.tab

    try Trouble.removed.strike(rig.file)
    await change(tab)
    tab.undoManager.undo()
    await tab.editing?.value
    try write("Back", to: rig.file)
    await change(tab)

    assertSaysTheFileChanged(rig, "undo, then the file")

    // No file holds these pins, though they are the ones the tab last read.
    tab.undoManager.redo()
    await tab.editing?.value
    XCTAssertTrue(tab.isDirty)
  }

  /// The same, for an undo made while the file that came back was being read.
  func testAKeptMapUndoneDuringTheReadSaysItsFileChanged() async throws {
    let rig = try await rig()
    let tab = rig.tab

    try Trouble.removed.strike(rig.file)
    await change(tab)
    tab.watcher?.stop()
    let read = holdFirstRead(tab)
    try write("Back", to: rig.file)
    tab.fileChangedOnDisk()
    await read.entered()

    tab.undoManager.undo()
    await read.open()
    await tab.untilSettled()
    await tab.editing?.value

    assertSaysTheFileChanged(rig, "undo during the read")
  }

  /// Catches a kept map that still says its file is gone once another file is there that cannot
  /// be read.
  func testAKeptMapSaysWhyTheFileThatCameBackWasNotRead() async throws {
    let rig = try await rig()
    let tab = rig.tab

    try Trouble.removed.strike(rig.file)
    await change(tab)
    try Trouble.locked.strike(rig.file)
    await change(tab)

    let warnings = keptWarnings(rig.host)

    XCTAssertEqual(warnings.count, 2, "\(rig.host.sent)")
    XCTAssertNotEqual(warnings.first, warnings.last)
  }

  /// Catches a check that drops a change because a reload or a Revert finished while it read the
  /// file, and leaves the older content showing as saved.
  func testACheckThatALoadOvertookReadsAgain() async throws {
    for reverts in [false, true] {
      let rig = try await rig()
      let tab = rig.tab
      let context = reverts ? "revert" : "reload"

      if reverts {
        tab.addPin(at: GeoCoordinate(latitude: 6, longitude: 6))
        await tab.editing?.value
      }

      tab.watcher?.stop()
      let read = holdFirstRead(tab)
      try write("Second", to: rig.file)

      if reverts { tab.revert() } else { tab.fileChangedOnDisk() }

      await read.entered()
      await tab.checkingDisk?.value

      let check = HeldStep()
      tab.readOnDisk = { _, read in
        await check.wait()
        return await read()
      }
      try write("Third", to: rig.file)
      tab.fileChangedOnDisk()
      await check.entered()
      let checking = tab.checkingDisk

      await read.open()
      await tab.untilSettled()
      XCTAssertEqual(rig.labels, ["Second"], context)

      await check.open()
      await checking?.value
      await tab.untilSettled()

      XCTAssertEqual(rig.labels, ["Third"], context)
      XCTAssertFalse(tab.isDirty, context)
    }
  }

  /// Catches a second change during a reload that leaves the tab on the first one.
  func testASecondChangeDuringAReloadIsRead() async throws {
    let rig = try await rig()
    let tab = rig.tab

    tab.watcher?.stop()
    let read = holdFirstRead(tab)
    try write("Second", to: rig.file)
    tab.fileChangedOnDisk()
    await read.entered()

    try write("Third", to: rig.file)
    tab.fileChangedOnDisk()
    await tab.checkingDisk?.value
    await read.open()
    await tab.untilSettled()

    XCTAssertEqual(rig.labels, ["Third"])
    XCTAssertFalse(tab.isDirty)
  }

  /// Catches a reload that takes what it read before a save replaced the file.
  func testAReloadThatASaveRanPastIsNotTaken() async throws {
    let rig = try await rig()
    let tab = rig.tab

    rig.applet.resolveConflict = { _, _ in .overwrite }
    tab.watcher?.stop()
    let read = holdFirstRead(tab)
    try write("Second", to: rig.file)
    tab.fileChangedOnDisk()
    await read.entered()
    await tab.checkingDisk?.value

    let saved = await tab.save()
    await read.open()
    await tab.untilSettled()

    XCTAssertTrue(saved)
    XCTAssertEqual(tab.document, rig.saved)
    XCTAssertEqual(try Data(contentsOf: rig.file), rig.saved)
    XCTAssertFalse(tab.isDirty)
  }

  /// Catches a reload, read or failed, that lands while a save is under way, and one that is
  /// never made again once the save ends.
  func testAReloadThatEndsDuringASaveWaitsForTheSave() async throws {
    for fails in [false, true] {
      let rig = try await rig()
      let tab = rig.tab
      let panel = HeldStep()
      let theirs = Data((fails ? "not a map" : Self.collection("Theirs")).utf8)
      let context = "fails: \(fails)"

      rig.applet.chooseSaveLocation = { _, _ in
        await panel.wait()
        return nil
      }
      tab.watcher?.stop()
      let read = holdFirstRead(tab)
      try theirs.write(to: rig.file, options: .atomic)
      tab.fileChangedOnDisk()
      await read.entered()
      await tab.checkingDisk?.value

      let saving = Task { await tab.saveAs() }
      await panel.entered()
      await read.open()
      await tab.untilSettled()

      XCTAssertEqual(tab.document, rig.saved, context)
      XCTAssertFalse(tab.isDirty, context)
      XCTAssertEqual(keptWarnings(rig.host), [], context)

      let again = expectation(description: "the change was checked again, \(context)")
      checks(tab, fulfill: again) { $0 == theirs }
      await panel.open()
      _ = await saving.value
      await fulfillment(of: [again], timeout: 5)
      await tab.checkingDisk?.value
      await tab.untilSettled()

      XCTAssertEqual(rig.labels.count, fails ? 2 : 1, context)
      XCTAssertEqual(keptWarnings(rig.host).count, fails ? 1 : 0, context)
    }
  }

  /// Catches a watch that ends with the failed reload, so a file that comes back is never seen.
  /// The shipped watcher drives this one.
  func testTheWatchOutlivesAFailedReload() async throws {
    let rig = try await rig(shippedWatch: true)
    let tab = rig.tab
    let back = Data(Self.collection("Back").utf8)

    await tab.watcher?.whenArmed()

    let gone = expectation(description: "the removal was checked")
    checks(tab, fulfill: gone) { $0 == nil }
    try Trouble.removed.strike(rig.file)
    await fulfillment(of: [gone], timeout: 5)
    await tab.checkingDisk?.value
    await tab.untilSettled()

    let returned = expectation(description: "the file that came back was checked")
    checks(tab, fulfill: returned) { $0 == back }
    try back.write(to: rig.file, options: .atomic)
    await fulfillment(of: [returned], timeout: 5)
    await tab.checkingDisk?.value
    await tab.untilSettled()

    XCTAssertEqual(rig.labels.count, 2)
    assertSaysTheFileChanged(rig, "the shipped watcher")
  }

  private func checks(
    _ tab: MapTab, fulfill expectation: XCTestExpectation,
    when matches: @escaping @Sendable (Data?) -> Bool
  ) {
    expectation.assertForOverFulfill = false
    tab.readOnDisk = { _, read in
      let found = await read()
      let bytes: Data? = if case .bytes(let bytes, _) = found { bytes } else { nil }

      if matches(bytes) { expectation.fulfill() }

      return found
    }
  }
}
