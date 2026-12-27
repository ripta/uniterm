import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import Foundation
import GeoData
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

extension MapViewerApplet {
  /// Stops every save, as a wait that named every file does.
  fileprivate func stopAllSaves() {
    stopSavesUnderWay(of: Set(savesUnderWay.map(\.tab)))
  }
}

/// A close, a clear, and an open of another file over a save under way. The saves are held through
/// the tab's read, conflict, and write seams.
@MainActor
final class MapSaveWaitTests: XCTestCase {
  /// Where a test holds a save.
  private enum Phase: CaseIterable {
    case readBack
    case conflict
    case write
  }

  private struct Rig {
    let applet: MapViewerApplet
    let host: RecordingHost
    let scratch: GeoScratch
    let files: [URL]
    let originals: [Data]

    @MainActor var tab: MapTab { applet.tabs[0] }
  }

  /// A pane with a tab for each name, each holding one added pin that no file holds yet.
  private func rig(_ names: [String] = ["a.geojson", "b.geojson"]) async throws -> Rig {
    let scratch = try GeoScratch(self)
    let files = try names.map {
      try scratch.write($0, GeoFixtures.collection([GeoFixtures.point($0, 1, 1)]))
    }
    let originals = try files.map { try Data(contentsOf: $0) }
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    applet.host = host
    applet.start(origin: .user)

    for file in files {
      applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    }

    for tab in applet.tabs { await tab.untilSettled() }

    for tab in applet.tabs {
      applet.select(tab)
      applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
      await tab.editing?.value
    }

    applet.select(applet.tabs[0])
    addTeardownBlock { @MainActor in applet.close() }

    return Rig(applet: applet, host: host, scratch: scratch, files: files, originals: originals)
  }

  /// Holds the tab's next save at `phase`. `written` is reached once the write has returned.
  private func hold(_ rig: Rig, tab: MapTab, at phase: Phase) throws -> (
    step: HeldStep, written: HeldStep
  ) {
    let step = HeldStep()
    let written = HeldStep()

    tab.writeFile = { bytes, url, expected, mayReplace in
      if phase == .write { await step.wait() }

      let result = await FileReplacement.write(
        bytes, to: url, over: expected, replacingIf: mayReplace)

      await written.open()
      return result
    }

    switch phase {
    case .readBack:
      tab.readOnDisk = { _, read in
        await step.wait()
        return await read()
      }

    case .conflict:
      let index = try XCTUnwrap(rig.applet.tabs.firstIndex(where: { $0 === tab }))

      try Data(GeoFixtures.collection([GeoFixtures.point("Other", 3, 3)]).utf8)
        .write(to: rig.files[index])
      rig.applet.resolveConflict = { _, _ in
        await step.wait()
        return .overwrite
      }

    case .write:
      break
    }

    return (step, written)
  }

  private func failures(_ host: RecordingHost) -> [String] {
    host.sent.map(\.text).filter {
      $0.contains("could not be saved") || $0.contains("was not saved")
    }
  }

  /// Catches a tab close that asks about, or drops, pins a save is still writing. Cancel at the
  /// wait leaves the save running, and it then completes.
  func testATabCloseWaitsInEveryPhaseAndCancelLeavesTheSaveRunning() async throws {
    for phase in Phase.allCases {
      let rig = try await rig()
      let tab = rig.tab
      let held = try hold(rig, tab: tab, at: phase)
      let saving = Task { await tab.save() }
      await held.step.entered()

      XCTAssertEqual(rig.applet.savesUnderWay.map(\.label), ["a.geojson"], "\(phase)")

      rig.host.saveWaitAnswers = [.cancel]
      let result = await rig.applet.closeTabs(ids: [tab.id])

      XCTAssertEqual(result, .declined, "\(phase)")
      XCTAssertEqual(rig.host.saveWaits.map(\.labels), [["a.geojson"]], "\(phase)")
      XCTAssertEqual(rig.host.saveWaits.first?.stopTitle, "Close and Stop Saving")
      XCTAssertTrue(rig.host.unsavedQuestions.isEmpty, "\(phase)")

      await held.step.open()
      let saved = await saving.value

      XCTAssertTrue(saved, "\(phase)")
      XCTAssertNotEqual(try Data(contentsOf: rig.files[0]), rig.originals[0], "\(phase)")
      XCTAssertTrue(rig.applet.savesUnderWay.isEmpty, "\(phase)")

      if phase == .conflict { XCTAssertEqual(rig.host.savePrompts, [true, false]) }
    }
  }

  /// Catches a wait that lets the save go, then asks about pins it wrote.
  func testATabCloseGoesOnOnceTheSaveEnds() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let held = try hold(rig, tab: tab, at: .write)
    let saving = Task { await tab.save() }
    await held.step.entered()

    let closing = Task { await rig.applet.closeTabs(ids: [tab.id]) }
    var waits = rig.host.savesAwaited.stream.makeAsyncIterator()
    await waits.next()
    await held.step.open()

    let result = await closing.value
    _ = await saving.value

    XCTAssertEqual(result, .closed)
    XCTAssertTrue(rig.host.unsavedQuestions.isEmpty)
  }

  /// The declined pins never reach the file. A close over a write held open waits, and Close and
  /// Stop Saving leaves the file as it was. Reopen brings the pins back unsaved.
  func testStopAtATabCloseLeavesTheFileAndReopenBringsThePinsBack() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let pins = tab.document
    let held = try hold(rig, tab: tab, at: .write)
    let saving = Task { await tab.save() }
    await held.step.entered()
    let work = tab.saveWork

    rig.host.saveWaitAnswers = [.stop]
    let result = await rig.applet.closeTabs(ids: [tab.id])

    XCTAssertEqual(result, .closed)
    XCTAssertTrue(rig.host.unsavedQuestions.isEmpty, "a stopped tab was asked about")
    XCTAssertTrue(
      rig.host.saveWaits.first?.detail.contains("Reopen, until uniterm quits") == true)

    await held.step.open()
    for task in work { await task.value }
    let saved = await saving.value

    XCTAssertFalse(saved)
    XCTAssertEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])
    XCTAssertTrue(failures(rig.host).isEmpty, "\(failures(rig.host))")

    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.first)
    _ = rig.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
    let reopened = rig.applet.selected
    await reopened.untilSettled()

    XCTAssertTrue(reopened.isDirty)
    XCTAssertEqual(reopened.document, pins)
  }

  /// Catches a close told its restored pins were saved, when a Save As ended its save while the
  /// pins still waited for their file to load.
  func testACloseWaitingOnRestoredPinsIsNotToldThatASaveAsSavedThem() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let held = try hold(rig, tab: tab, at: .readBack)
    let saving = Task { await tab.save() }

    await held.step.entered()

    let work = tab.saveWork

    rig.host.saveWaitAnswers = [.stop]
    _ = await rig.applet.closeTabs(ids: [tab.id])
    await held.step.open()
    for task in work { await task.value }
    _ = await saving.value

    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.first)
    _ = rig.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)

    let reopened = rig.applet.selected
    let load = HeldStep()

    addTeardownBlock { await load.open() }
    reopened.readDocument = { _, _, parse in
      await load.wait()

      return await parse()
    }
    await load.entered()
    XCTAssertTrue(reopened.hasUnsavedWork)

    let other = rig.scratch.url.appendingPathComponent("other.geojson")

    rig.applet.chooseSaveLocation = { _, _ in other }

    let closing = Task.immediate { await reopened.saveForClose(origin: .user) }

    // No command offers Save As before the map is there, so this calls it.
    _ = await reopened.saveAs()

    let saved = await closing.value

    XCTAssertFalse(saved)
    await load.open()
  }

  /// Catches a stop that reports the file unchanged once the replace had begun, and a reopen that
  /// calls a file holding the tab's own pins a change on disk.
  func testAStopAfterTheReplaceBeganLandsAndSaysSoAndReopenShowsSaved() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let step = HeldStep()

    tab.writeFile = { bytes, url, expected, mayReplace in
      let allowed = mayReplace()
      await step.wait()

      return await FileReplacement.write(bytes, to: url, over: expected, replacingIf: { allowed })
    }

    let saving = Task { await tab.save() }
    await step.entered()
    let work = tab.saveWork

    rig.host.saveWaitAnswers = [.stop]
    _ = await rig.applet.closeTabs(ids: [tab.id])

    await step.open()
    for task in work { await task.value }
    _ = await saving.value

    XCTAssertNotEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])
    XCTAssertEqual(
      rig.host.sent.filter { $0.text.contains("was saved after all") }.count, 1,
      "\(rig.host.sent)")

    rig.applet.resolveConflict = { _, _ in
      XCTFail("a saved tab asked about a conflict")
      return .cancel
    }
    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.first)
    _ = rig.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
    let reopened = rig.applet.selected
    await reopened.untilSettled()

    XCTAssertFalse(reopened.isDirty)
    XCTAssertFalse(reopened.statusNotices.map(\.text).contains(MapTab.changedOnDiskNotice))

    let savedAgain = await reopened.save()
    XCTAssertTrue(savedAgain)
  }

  /// Catches a tab reopened before the late write landed, which then calls its own pins a change on
  /// disk.
  func testAWriteThatLandsAfterTheReopenLeavesTheTabSaved() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let step = HeldStep()

    tab.writeFile = { bytes, url, expected, mayReplace in
      let allowed = mayReplace()
      await step.wait()

      return await FileReplacement.write(bytes, to: url, over: expected, replacingIf: { allowed })
    }

    let saving = Task { await tab.save() }
    await step.entered()
    let work = tab.saveWork

    rig.host.saveWaitAnswers = [.stop]
    _ = await rig.applet.closeTabs(ids: [tab.id])

    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.first)
    _ = rig.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
    let reopened = rig.applet.selected
    await reopened.untilSettled()
    XCTAssertTrue(reopened.isDirty)

    await step.open()
    for task in work { await task.value }
    _ = await saving.value

    reopened.fileChangedOnDisk()
    await reopened.checkingDisk?.value

    XCTAssertFalse(reopened.isDirty)
    XCTAssertFalse(reopened.statusNotices.map(\.text).contains(MapTab.changedOnDiskNotice))
  }

  /// Races the stop against the replace, at the point between the staging file's close and the
  /// replace. Either the stop wins and the file is untouched, or the write lands and says so.
  func testAStopRacedAgainstTheReplaceStopsOrReportsTheLanding() async throws {
    for stopFirst in [true, false] {
      let rig = try await rig()
      let tab = rig.tab
      let reached = AsyncStream.makeStream(of: Void.self)
      let go = DispatchSemaphore(value: 0)

      tab.writeFile = { bytes, url, expected, mayReplace in
        await FileReplacement.write(bytes, to: url, over: expected) {
          let early = stopFirst ? nil : mayReplace()

          reached.continuation.yield()
          go.wait()

          return early ?? mayReplace()
        }
      }

      let saving = Task { await tab.save() }
      var arrivals = reached.stream.makeAsyncIterator()
      await arrivals.next()
      let work = tab.saveWork

      rig.applet.stopAllSaves()
      go.signal()
      for task in work { await task.value }
      _ = await saving.value

      let changed = try Data(contentsOf: rig.files[0]) != rig.originals[0]
      let said = rig.host.sent.contains { $0.text.contains("was saved after all") }

      XCTAssertEqual(changed, !stopFirst)
      XCTAssertEqual(said, changed)

      let staged = try FileManager.default.contentsOfDirectory(atPath: rig.scratch.url.path)
        .filter { $0.hasPrefix(".uniterm-") }
      XCTAssertEqual(staged, [])
    }
  }

  /// Catches a stop that waits on the write, a stopped tab that still counts as saving, and a new
  /// Save that joins the parked one.
  func testAStoppedSaveEndsAtOnceForItsTab() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let parked = HeldStep()
    addTeardownBlock { await parked.open() }

    tab.writeFile = { _, _, _, _ in
      await parked.wait()
      return .failure(CocoaError(.fileWriteUnknown))
    }

    let saving = Task { await tab.save() }
    await parked.entered()
    let work = tab.saveWork

    rig.applet.stopAllSaves()

    XCTAssertTrue(rig.applet.savesUnderWay.isEmpty)
    await rig.applet.untilSavesEnd()
    let stopped = await saving.value
    XCTAssertFalse(stopped)
    XCTAssertTrue(tab.isDirty)

    tab.writeFile = { await FileReplacement.write($0, to: $1, over: $2, replacingIf: $3) }
    let saved = await tab.save()
    XCTAssertTrue(saved, "a new Save joined the parked one")

    rig.applet.addPinAtCenter()
    await tab.editing?.value
    rig.host.unsavedAnswer = .discard
    let result = await rig.applet.closeTabs(ids: [tab.id])

    XCTAssertEqual(result, .closed)
    XCTAssertTrue(rig.host.saveWaits.isEmpty, "a later close waited on the stopped save")

    await parked.open()
    for task in work { await task.value }

    XCTAssertTrue(failures(rig.host).isEmpty, "a stopped save said it failed")
  }

  /// Catches a discard question that leaves the save running, so the discarded pins land.
  func testClearFilePinsWaitsThenAsksOnlyWhatRemains() async throws {
    let rig = try await rig()
    let tab = rig.tab

    // Cancel at the wait leaves the file and the save.
    var held = try hold(rig, tab: tab, at: .write)
    var saving = Task { await tab.save() }
    await held.step.entered()

    rig.host.saveWaitAnswers = [.cancel]
    tab.clearFile()
    await tab.asking?.value

    XCTAssertNotNil(tab.record.path)
    XCTAssertEqual(rig.host.saveWaits.last?.stopTitle, "Stop Saving")

    // Stop, then Cancel at the discard question, leaves the tab unsaved and saveable.
    rig.host.saveWaitAnswers = [.stop]
    rig.host.answer = false
    tab.clearFile()
    await tab.asking?.value

    XCTAssertEqual(rig.host.confirmations.count, 1)
    XCTAssertTrue(tab.isDirty)
    XCTAssertTrue(rig.applet.savesUnderWay.isEmpty)
    await held.step.open()
    let stopped = await saving.value
    XCTAssertFalse(stopped)

    // A save that ends on its own leaves nothing to ask about.
    held = try hold(rig, tab: tab, at: .write)
    saving = Task { await tab.save() }
    await held.step.entered()

    tab.clearFile()
    var waits = rig.host.savesAwaited.stream.makeAsyncIterator()
    for _ in 0..<rig.host.saveWaits.count + 1 { await waits.next() }
    await held.step.open()
    await tab.asking?.value
    _ = await saving.value

    XCTAssertEqual(rig.host.confirmations.count, 1, "a saved tab was asked to discard")
    XCTAssertNil(tab.record.path)
    XCTAssertNotEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])
  }

  /// The same for opening another file in the tab.
  func testOpeningAnotherFileWaitsThenAsksOnlyWhatRemains() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let other = try rig.scratch.write(
      "c.geojson", GeoFixtures.collection([GeoFixtures.point("C", 1, 1)]))
    let held = try hold(rig, tab: tab, at: .write)
    let saving = Task { await tab.save() }
    await held.step.entered()
    let work = tab.saveWork

    rig.host.saveWaitAnswers = [.stop]
    rig.host.answer = false
    let load = tab.beginAsideLoad(of: other, startDirectory: rig.scratch.url.path)

    do {
      try await load.value
      XCTFail("a declined discard opened the file")
    } catch is CancellationError {}

    XCTAssertEqual(rig.host.confirmations.count, 1)
    XCTAssertEqual(tab.record.path, rig.files[0].path)
    XCTAssertTrue(tab.isDirty)

    await held.step.open()
    for task in work { await task.value }
    _ = await saving.value
    XCTAssertEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])

    tab.writeFile = { await FileReplacement.write($0, to: $1, over: $2, replacingIf: $3) }
    let saved = await tab.save()
    XCTAssertTrue(saved)
  }

  /// Catches a write that lands in a file its tab has left, or read again.
  func testAWriteWhoseTabLeftOrRereadItsFileDoesNotReplaceIt() async throws {
    for leaves in [true, false] {
      let rig = try await rig()
      let tab = rig.tab
      let held = try hold(rig, tab: tab, at: .write)
      let saving = Task { await tab.save() }
      await held.step.entered()

      if leaves {
        tab.replace(with: SourceFile(rig.files[1]), startDirectory: rig.scratch.url.path)
      } else {
        tab.revert()
      }

      await held.step.open()
      let saved = await saving.value

      XCTAssertFalse(saved)
      XCTAssertEqual(try Data(contentsOf: rig.files[0]), rig.originals[0], "leaves: \(leaves)")
      XCTAssertEqual(failures(rig.host).count, 1, "\(rig.host.sent)")
    }
  }

  /// Catches a stop that reaches past the tabs a clear or a close acts on.
  func testAClearAndATabCloseStopOnlyTheirOwnTabsSaves() async throws {
    for clears in [true, false] {
      let rig = try await rig(["a.geojson", "b.geojson", "c.geojson"])
      let first = rig.applet.tabs[0]
      let second = rig.applet.tabs[1]
      let held = try hold(rig, tab: first, at: .write)
      let other = try hold(rig, tab: second, at: .write)
      let saving = Task { await first.save() }
      let otherSaving = Task { await second.save() }
      await held.step.entered()
      await other.step.entered()

      rig.host.saveWaitAnswers = [.stop]

      if clears {
        first.clearFile()
        await first.asking?.value
      } else {
        _ = await rig.applet.closeTabs(ids: [first.id])
      }

      XCTAssertEqual(rig.applet.savesUnderWay.map(\.label), ["b.geojson"])

      await held.step.open()
      await other.step.open()
      _ = await saving.value
      let saved = await otherSaving.value

      XCTAssertTrue(saved)
      XCTAssertEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])
      XCTAssertNotEqual(try Data(contentsOf: rig.files[1]), rig.originals[1])
    }
  }

  /// Catches a Save over several tabs that writes an unlisted one, or that gives up on the rest
  /// when one is stopped.
  func testASaveWritesTheListedTabsAndAStoppedOneDoesNotKeepTheLaterOnesBack() async throws {
    let rig = try await rig(["a.geojson", "b.geojson", "c.geojson"])
    let listed = Array(rig.applet.unsavedWork.prefix(2))
    let held = try hold(rig, tab: rig.applet.tabs[0], at: .write)
    let saving = Task { await rig.applet.saveUnsavedWork(listed) }
    await held.step.entered()

    rig.applet.stopAllSaves()
    let saved = await saving.value
    await held.step.open()

    XCTAssertFalse(saved)
    XCTAssertEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])
    XCTAssertNotEqual(try Data(contentsOf: rig.files[1]), rig.originals[1])
    XCTAssertEqual(try Data(contentsOf: rig.files[2]), rig.originals[2])
    XCTAssertEqual(rig.applet.unsavedWork.map(\.label), ["a.geojson", "c.geojson"])
  }

  /// Catches a cancelled Save that goes on to the entries it had not reached, which for an
  /// untitled tab opens a save panel.
  func testACancelledSaveStartsNoLaterSave() async throws {
    let rig = try await rig(["a.geojson", "b.geojson"])
    let listed = rig.applet.unsavedWork
    let held = try hold(rig, tab: rig.applet.tabs[0], at: .write)
    let saving = Task { await rig.applet.saveUnsavedWork(listed) }
    await held.step.entered()

    saving.cancel()
    await held.step.open()
    let saved = await saving.value

    XCTAssertFalse(saved)
    XCTAssertNotEqual(try Data(contentsOf: rig.files[0]), rig.originals[0])
    XCTAssertEqual(try Data(contentsOf: rig.files[1]), rig.originals[1])
    XCTAssertTrue(rig.applet.tabs[1].isDirty)
  }

  /// Catches a Stop Saving after a Save answer that stops only the running write, so a file the
  /// sheet named is written all the same, or whose pins are not kept for Reopen.
  func testStopAfterASaveAnswerStartsNoSaveTheSheetNamed() async throws {
    let rig = try await rig(["a.geojson", "b.geojson", "c.geojson"])
    let first = rig.applet.tabs[0]
    let second = rig.applet.tabs[1]
    let pins = second.document
    let held = try hold(rig, tab: first, at: .write)
    rig.host.unsavedAnswer = .save
    rig.host.saveWaitAnswers = [.stop]

    let result = await rig.applet.closeTabs(ids: [first.id, second.id])

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(rig.host.saveWaits.map(\.labels), [["a.geojson", "b.geojson"]])
    XCTAssertEqual(rig.host.unsavedQuestions.count, 1)

    await held.step.open()
    XCTAssertEqual(try Data(contentsOf: rig.files[1]), rig.originals[1])

    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.last)
    _ = rig.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
    let reopened = rig.applet.selected
    await reopened.untilSettled()

    XCTAssertEqual(reopened.record.path, rig.files[1].path)
    XCTAssertEqual(reopened.document, pins)
    XCTAssertTrue(reopened.isDirty)
  }

  /// Catches a save the host is not told about, so the inspector names no file while it runs, or
  /// goes on naming one after it ended or was stopped.
  func testTheHostIsToldWhenASaveStartsEndsAndIsStopped() async throws {
    let rig = try await rig()
    let tab = rig.tab
    var told: [[String]] = []
    rig.host.onChange = { _ in told.append(rig.applet.savesUnderWay.map(\.label)) }

    var held = try hold(rig, tab: tab, at: .readBack)
    var saving = Task { await tab.save() }
    await held.step.entered()
    XCTAssertEqual(told.last, ["a.geojson"], "the start was not reported")

    await held.step.open()
    _ = await saving.value
    XCTAssertEqual(told.last, [], "the end was not reported")

    rig.applet.addPinAtCenter()
    await tab.editing?.value
    held = try hold(rig, tab: tab, at: .write)
    saving = Task { await tab.save() }
    await held.step.entered()
    told = []

    rig.applet.stopAllSaves()
    XCTAssertEqual(told.last, [], "the stop was not reported")

    await held.step.open()
    _ = await saving.value
  }

  /// Catches a stopped save that leaves the question it asked on the window. The question is the
  /// map's own alert.
  func testAStoppedSaveTakesDownItsOwnConflictQuestion() async throws {
    let rig = try await rig()
    let tab = rig.tab
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = rig.applet.view
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    try Data(GeoFixtures.collection([GeoFixtures.point("Other", 3, 3)]).utf8)
      .write(to: rig.files[0])

    let began = expectation(forNotification: NSWindow.willBeginSheetNotification, object: window)
    let saving = Task { await tab.save() }
    await fulfillment(of: [began], timeout: 10)

    let ended = expectation(forNotification: NSWindow.didEndSheetNotification, object: window)
    rig.applet.stopAllSaves()
    await fulfillment(of: [ended], timeout: 10)

    XCTAssertNil(window.attachedSheet)

    // A question left up is ended, so the test goes on.
    if let sheet = window.attachedSheet { window.endSheet(sheet) }

    _ = await saving.value
  }

  /// Catches a stopped save that leaves its conflict question up. The real alert ends when the
  /// save's task is cancelled.
  func testAStopEndsTheConflictAlert() async throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    let began = expectation(forNotification: NSWindow.willBeginSheetNotification, object: window)
    let asking = Task { await MapTab.runConflictAlert("a.geojson", window) }
    await fulfillment(of: [began], timeout: 10)

    asking.cancel()
    let choice = await asking.value

    XCTAssertEqual(choice, .cancel)
    XCTAssertNil(window.attachedSheet)
  }

  /// The same for the save panel.
  func testAStopEndsTheSavePanel() async throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    let began = expectation(forNotification: NSWindow.willBeginSheetNotification, object: window)
    let request = SavePanelRequest(
      suggestedName: "Pins.geojson", folder: NSTemporaryDirectory(), message: "Save",
      contentTypes: [.json])
    let asking = Task { await MapTab.runSavePanel(request, window) }
    await fulfillment(of: [began], timeout: 10)

    asking.cancel()
    let chosen = await asking.value

    XCTAssertNil(chosen)
  }
}
