import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import FileWatchingTestSupport
import Foundation
import GeoData
import SourceAccess
import SourceTestSupport
import XCTest
import os

@testable import MapViewerApplet

/// A map over a drive of its own, whose watch a test answers for, so no check runs on its own.
@MainActor
struct MapReadRig {
  let scratch: GeoScratch
  let reads: DriveReads
  let looking = ScriptedFileLooking()
  let applet: MapViewerApplet
  let host = RecordingHost()
  let file: URL
  let asked = OSAllocatedUnfairLock(initialState: [String]())
  /// Set to hold every later look at a path until the gate is released.
  let lookGate = OSAllocatedUnfairLock(initialState: LookupGate?.none)

  var tab: MapTab { applet.selected }

  init(
    _ test: XCTestCase, folders: FolderAccess? = nil,
    directories: DirectoryResolver = DirectoryResolver.testing(), opens: Bool = true
  ) async throws {
    let scratch = try GeoScratch(test)
    let reads = DriveReads()
    var lookups = SourceLookups.testing()

    lookups.watching = looking

    let look = lookups.look
    let lookGate = lookGate

    lookups.look = { path, ask in
      if let gate = lookGate.withLock({ $0 }) { await gate.wait() }

      return await look(path, ask)
    }

    if let folders { lookups.folders = folders }

    self.scratch = scratch
    self.reads = reads
    file = try scratch.write("a.geojson", Self.bytes("A"))
    applet = MapViewerApplet(
      startDirectory: nil, directories: directories,
      sources: SourceResolver(lookups: lookups, reads: reads))
    applet.host = host

    let applet = applet

    test.addTeardownBlock { @MainActor in applet.close() }

    let asked = asked

    applet.resolveConflict = { _, _ in
      asked.withLock { $0.append("changed") }

      return .cancel
    }
    applet.resolveRemoved = { _, _ in
      asked.withLock { $0.append("removed") }

      return .cancel
    }

    guard opens else { return }

    open()
    await applet.opening?.value
    await quiet()
    XCTAssertEqual(tab.filePinsShown.map(\.label), ["A"])
  }

  static func bytes(_ label: String) -> String {
    GeoFixtures.collection([GeoFixtures.point(label, 5, 5)])
  }

  var questions: [String] { asked.withLock { $0 } }

  var labels: [String?] { tab.filePinsShown.map(\.label) }

  func open() {
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
  }

  func change(to label: String) throws {
    try Data(Self.bytes(label).utf8).write(to: file, options: .atomic)
  }

  func onDisk() throws -> Data { try Data(contentsOf: file) }

  func addPin() async {
    applet.addPin(at: GeoCoordinate(latitude: 7, longitude: 7))
    await tab.editing?.value
  }

  /// The check a report of the watch makes, to its end.
  func check() async {
    tab.fileChangedOnDisk()
    await settle()
  }

  func settle() async {
    await tab.checkingDisk?.value
    await tab.untilSettled()
  }

  func answer(_ found: MapOnDisk) {
    tab.readOnDisk = { _, _ in found }
  }

  func answerFromDisk() {
    tab.readOnDisk = { _, read in await read() }
  }

  func holdDrive() async throws -> HeldDrive {
    var found = stat()

    XCTAssertEqual(stat(file.path, &found), 0)

    return await HeldDrive(reads, device: FileIdentity(found).device)
  }

  /// Waits for what another thread or task is about to do, and fails the test when it never does.
  func until(
    _ done: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let deadline = ContinuousClock.now + .seconds(10)

    while !done(), ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertTrue(done(), "never happened", file: file, line: line)
  }

  /// Waits until every read has given its place back.
  func quiet(file: StaticString = #filePath, line: UInt = #line) async {
    await until({ reads.held == 0 && reads.waiting == 0 }, file: file, line: line)
  }

  var warnings: [String] { host.sent.filter { $0.level == .warning }.map(\.text) }

  var changedOnDisk: Bool {
    tab.segments.compactMap(\.text).contains("Changed on disk")
  }
}

/// Every read of a map's file takes a turn on its drive, and says one of five things.
@MainActor
final class MapDiskReadTests: XCTestCase {
  // MARK: What a read finds

  /// Catches opening words that name no drive for a file that a link leads to another drive.
  func testTheOpeningWordsNameADriveThatTheLookupReachesLater() async throws {
    let scratch = try GeoScratch(self)
    let reads = LateDriveName().reads()
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: .testing(), reads: reads))
    addTeardownBlock { @MainActor in applet.close() }
    let file = try scratch.write("a.geojson", MapReadRig.bytes("A"))
    let device = try XCTUnwrap(FileIdentity.at(path: file.path)).device
    let held = await HeldDrive(reads, device: device)

    func words(in view: NSView) -> [String] {
      if view.accessibilityIdentifier() == "map-viewer-explanation" {
        return [(view as? NSTextField)?.stringValue ?? ""]
      }

      return view.subviews.flatMap(words)
    }

    applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let named = "Opening \u{201C}a.geojson\u{201D} on \u{201C}share\u{201D}\u{2026}"
    for _ in 0..<500 where words(in: applet.view) != [named] {
      try await Task.sleep(for: .milliseconds(2))
    }

    XCTAssertEqual(words(in: applet.view), [named])

    await held.release()
    await applet.opening?.value
  }

  /// Catches a save that waits on a drive, before or during its write, and says nothing.
  func testASaveThatWaitsForItsDriveSaysWhichOne() async throws {
    let rig = try await MapReadRig(self)
    let words = "Waiting for \u{201C}share\u{201D}."

    rig.reads.askLookups { _ in .named("share") }
    rig.tab.readWait.patience = {}
    await rig.addPin()

    let reading = LookupGate()
    let writing = LookupGate()
    let write = rig.tab.writeFile

    rig.tab.readOnDisk = { _, read in
      await reading.wait()

      return await read()
    }
    rig.tab.writeFile = { bytes, url, expected, mayReplace in
      await writing.wait()

      return await write(bytes, url, expected, mayReplace)
    }

    let saved = Task { await rig.tab.save() }

    await rig.until { rig.tab.readWait.text == words }
    await reading.release()

    for _ in 0..<2000 where await writing.arrived == 0 { await Task.yield() }

    await rig.until { rig.tab.readWait.text == words }
    await writing.release()

    let wrote = await saved.value

    XCTAssertTrue(wrote)
    XCTAssertNil(rig.tab.readWait.text)
    await rig.quiet()
  }

  /// Holds the write of `url` until the gate is released, and gives the gate.
  private func holdWrite(of rig: MapReadRig, to url: URL) -> HeldStep {
    let gate = HeldStep()
    let write = rig.tab.writeFile
    let held = url.lastPathComponent

    rig.tab.writeFile = { bytes, url, expected, mayReplace in
      if url.lastPathComponent == held { await gate.wait() }

      return await write(bytes, url, expected, mayReplace)
    }

    return gate
  }

  /// Catches words of a save that stay over the map after Stop Saving, or after the tab closed,
  /// while the write they spoke of is still on its way.
  func testTheWordsOfASaveEndWithItWhileItsWriteIsStillOut() async throws {
    for end in ["stop", "close"] {
      let rig = try await MapReadRig(self)

      rig.reads.askLookups { _ in .named("share") }
      rig.tab.readWait.patience = {}
      await rig.addPin()

      let writing = holdWrite(of: rig, to: rig.file)
      let tab = rig.tab
      let saving = Task { await tab.save() }

      await writing.entered()

      await rig.until { tab.readWait.text == "Waiting for \u{201C}share\u{201D}." }

      let work = tab.saveWork

      if end == "stop" { tab.stopSaves() } else { rig.applet.close() }

      XCTAssertNil(tab.readWait.text, end)
      await writing.open()

      for task in work { await task.value }

      _ = await saving.value
      XCTAssertNil(tab.readWait.text, end)
      await rig.quiet()
    }
  }

  /// Catches words of a save that stay over the file a Save As gave the tab.
  func testTheWordsOfASaveEndWhenASaveAsReplacesIt() async throws {
    let rig = try await MapReadRig(self)
    let other = rig.scratch.url.appendingPathComponent("other.geojson")

    rig.reads.askLookups { _ in .named("share") }
    rig.tab.readWait.patience = {}
    rig.applet.chooseSaveLocation = { _, _ in other }
    await rig.addPin()

    let writing = holdWrite(of: rig, to: rig.file)
    let saving = Task { await rig.tab.save() }

    await writing.entered()
    await rig.until { rig.tab.readWait.text != nil }

    let work = rig.tab.saveWork
    let savedAs = await rig.tab.saveAs()

    XCTAssertTrue(savedAs)
    await rig.until { rig.tab.readWait.text == nil }
    await writing.open()

    for task in work { await task.value }

    _ = await saving.value
    await rig.quiet()
  }

  /// Catches a Save As that says nothing while the drive has not answered for the chosen name.
  func testASaveAsThatWaitsToSeeItsTargetSaysWhichDrive() async throws {
    let rig = try await MapReadRig(self)
    let other = rig.scratch.url.appendingPathComponent("other.geojson")
    let gate = HeldStep()

    rig.reads.askLookups { _ in .named("share") }
    rig.tab.readWait.patience = {}
    rig.applet.chooseSaveLocation = { _, _ in other }
    rig.tab.seenFile = { url in
      await gate.wait()

      return await FileReplacement.seen(at: url)
    }
    await rig.addPin()

    let saving = Task { await rig.tab.saveAs() }

    await gate.entered()
    await rig.until { rig.tab.readWait.text == "Waiting for \u{201C}share\u{201D}." }
    await gate.open()

    let saved = await saving.value

    XCTAssertTrue(saved)
    XCTAssertNil(rig.tab.readWait.text)
    await rig.quiet()
  }

  /// Catches a save that says its wait once for the read and again for the write.
  func testOneSaveIsOneWait() async throws {
    let rig = try await MapReadRig(self)
    let waits = OSAllocatedUnfairLock(initialState: 0)

    rig.reads.askLookups { _ in .named("share") }
    rig.tab.readWait.patience = { waits.withLock { $0 += 1 } }
    await rig.addPin()

    let saved = await rig.tab.save()

    XCTAssertTrue(saved)

    for _ in 0..<100 { await Task.yield() }

    XCTAssertEqual(waits.withLock { $0 }, 1)
    await rig.quiet()
  }

  /// Catches words that blame the drive for a Revert that has its bytes and waits to parse them.
  func testTheWordsOfARevertEndOnceTheFileIsRead() async throws {
    let rig = try await MapReadRig(self)
    let gate = rig.applet.loadGate

    rig.reads.askLookups { _ in .named("share") }
    await rig.addPin()

    var patiences = 0

    rig.tab.readWait.patience = { patiences += 1 }

    for _ in 0..<gate.limit { gate.request(isSelected: { false }, admitted: {}) }

    rig.tab.revert()
    await rig.until { gate.waitingCount == 1 && patiences > 0 }
    XCTAssertNil(rig.tab.readWait.text, "the words blame the drive for the parse's wait")

    for _ in 0..<gate.limit { gate.leave() }

    await rig.applet.opening?.value
    await rig.quiet()
  }

  /// Catches a Revert that keeps the old map and says nothing while its lookup gets no answer.
  func testARevertThatWaitsForItsLookupSaysWhichDrive() async throws {
    let rig = try await MapReadRig(self)

    rig.reads.askLookups { _ in .named("share") }
    rig.tab.readWait.patience = {}
    await rig.addPin()

    let gate = LookupGate()
    rig.lookGate.withLock { $0 = gate }
    rig.tab.revert()

    await rig.until { rig.tab.readWait.text == "Waiting for \u{201C}share\u{201D}." }
    await gate.release()
    await rig.applet.opening?.value
    await rig.until { rig.tab.readWait.text == nil }
    await rig.quiet()
  }

  /// Catches a read that takes a refusal for a missing file, or a missing one for a refusal.
  func testAReadSaysWhatItFound() async throws {
    let rig = try await MapReadRig(self)
    let path = rig.file.path
    let link = rig.scratch.url.appendingPathComponent("link.geojson")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.file)

    let there = await rig.tab.readDisk(link.path, as: .renewal)

    XCTAssertEqual(there, .bytes(try rig.onDisk(), at: rig.file))

    let gone = await rig.tab.readDisk(path + ".not", as: .renewal)

    XCTAssertEqual(gone, .missing)

    let folder = await rig.tab.readDisk(rig.scratch.url.path, as: .renewal)

    XCTAssertEqual(folder, .unreadable)

    let pipe = rig.scratch.url.appendingPathComponent("pipe.geojson")

    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

    let piped = await rig.tab.readDisk(pipe.path, as: .renewal)

    XCTAssertEqual(piped, .unreadable)

    XCTAssertEqual(chmod(path, 0), 0)
    addTeardownBlock { _ = chmod(path, 0o600) }

    let refused = await rig.tab.readDisk(path, as: .renewal)

    XCTAssertEqual(refused, .unreadable)
    await rig.quiet()
  }

  /// Catches a `..` after a link to a folder collapsed as text, which has a save write a file in
  /// the wrong folder.
  func testAReadThroughAParentOfALinkedFolderNamesTheFileThere() throws {
    let scratch = try GeoScratch(self)
    let manager = FileManager.default
    let real = scratch.url.appendingPathComponent("real", isDirectory: true)

    try manager.createDirectory(
      at: real.appendingPathComponent("inner"), withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      atPath: scratch.url.path + "/into", withDestinationPath: "real/inner")
    try manager.createSymbolicLink(
      atPath: scratch.url.path + "/link.geojson", withDestinationPath: "into/../a.geojson")

    let found = MapOnDisk(.success(Data()), at: scratch.url.path + "/link.geojson")

    XCTAssertEqual(found, .bytes(Data(), at: real.appendingPathComponent("a.geojson")))
  }

  /// Catches a drive that does not answer taken for a missing file.
  func testADriveThatDoesNotAnswerIsNotAMissingFile() async throws {
    var folders = FolderAccess.testing()

    folders.open = { path, _ in .failure(.unchecked(path: path, reason: "It did not answer.")) }

    let rig = try await MapReadRig(self, folders: folders, opens: false)
    rig.open()
    await rig.applet.opening?.value

    let found = await rig.tab.readDisk(rig.file.path, as: .renewal)

    XCTAssertEqual(found, .unchecked(reason: "It did not answer."))
    await rig.quiet()
  }

  /// Catches a read that failed part way, as with `EIO`, taken for a file that cannot be read.
  func testAReadThatFailsPartWayCouldNotBeChecked() {
    let failed = MapOnDisk(
      .failure(.access(.posix(EIO, path: "/x"))), at: "/x")
    let changed = MapOnDisk(
      .failure(.access(.unreadable(path: "/x", reason: "it changed while it was being read"))),
      at: "/x")
    let refused = MapOnDisk(.failure(.access(.posix(EPERM, path: "/x"))), at: "/x")

    XCTAssertEqual(failed, .unchecked(reason: "Input/output error."))
    XCTAssertEqual(changed, .unchecked(reason: "It changed while it was being read."))
    XCTAssertEqual(refused, .unreadable)
  }

  /// Catches a read that waits in line and is not withdrawn, or says something of the file.
  func testAReadTakenBackSaysNothingOfTheFile() async throws {
    let rig = try await MapReadRig(self)
    let held = try await rig.holdDrive()
    let reading = Task { await rig.tab.readDisk(rig.file.path, as: .renewal) }

    await rig.until { rig.reads.waiting == 1 }
    reading.cancel()

    let found = await reading.value

    XCTAssertEqual(found, .withdrawn)
    await held.release()
    await rig.quiet()
  }

  // MARK: Save

  /// Catches a save that asks about, or writes over, a file it could not check.
  func testAFileThatCouldNotBeCheckedIsNotSavedOver() async throws {
    let rig = try await MapReadRig(self)
    let before = try rig.onDisk()

    await rig.addPin()

    let edited = rig.tab.document

    rig.answer(.unchecked(reason: "The drive did not answer."))

    let saved = await rig.tab.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(rig.questions, [])
    XCTAssertEqual(try rig.onDisk(), before)
    XCTAssertEqual(rig.tab.document, edited)
    XCTAssertTrue(rig.tab.isDirty)
    let text = try XCTUnwrap(rig.tab.noticeText)

    XCTAssertTrue(
      text.contains("was not saved") && text.contains("The drive did not answer.")
        && text.contains("Save As"), text)
    XCTAssertTrue(rig.warnings.contains { $0.contains("was not saved") }, "\(rig.warnings)")
  }

  /// Catches a save that goes on after its read was taken back.
  func testASaveWhoseReadWasTakenBackWritesNothing() async throws {
    let rig = try await MapReadRig(self)
    let before = try rig.onDisk()

    await rig.addPin()
    rig.answer(.withdrawn)

    let saved = await rig.tab.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(rig.questions, [])
    XCTAssertEqual(try rig.onDisk(), before)
    XCTAssertTrue(rig.tab.isDirty)
  }

  /// Catches a save that no longer asks before it replaces a changed, removed, or unreadable file.
  func testASaveStillAsksAboutWhatItFinds() async throws {
    for (found, question) in [
      ("changed", "changed"), ("removed", "removed"), ("unreadable", "changed"),
    ] {
      let rig = try await MapReadRig(self)

      await rig.addPin()

      switch found {
      case "changed": try rig.change(to: "Theirs")
      case "removed": try FileManager.default.removeItem(at: rig.file)
      default:
        let path = rig.file.path

        XCTAssertEqual(chmod(path, 0), 0)
        addTeardownBlock { _ = chmod(path, 0o600) }
      }

      let saved = await rig.tab.save()

      XCTAssertFalse(saved, found)
      XCTAssertEqual(rig.questions, [question], found)
      XCTAssertTrue(rig.tab.isDirty, found)
      await rig.quiet()
    }
  }

  /// Catches a save that reads outside its drive's turns, and one that waits without saying so.
  func testTheReadBeforeASaveWaitsItsTurnAndSaysSo() async throws {
    let rig = try await MapReadRig(self)
    let before = try rig.onDisk()

    await rig.addPin()

    let held = try await rig.holdDrive()
    rig.tab.readWait.patience = {}

    let saving = Task { await rig.tab.save() }

    await rig.until { rig.reads.waiting == 1 }
    await rig.until { rig.tab.readWait.text?.hasPrefix("Waiting for ") == true }
    XCTAssertEqual(try rig.onDisk(), before)

    await held.release()

    let saved = await saving.value

    XCTAssertTrue(saved)
    XCTAssertNil(rig.tab.readWait.text)
    await rig.quiet()
  }

  /// Catches a save that waits behind a file somebody opened before it.
  func testTheReadBeforeASaveGoesAheadOfOtherReads() async throws {
    let rig = try await MapReadRig(self)

    await rig.addPin()

    var found = stat()

    XCTAssertEqual(stat(rig.file.path, &found), 0)

    let identity = FileIdentity(found)
    let gates = (0..<DriveReads.placesPerDrive).map { _ in DispatchSemaphore(value: 0) }
    let holding = gates.map { gate in
      Task {
        try await rig.reads.run(onDriveOf: identity, as: .view) { _ in gate.wait() }
      }
    }

    await rig.until { rig.reads.held == DriveReads.placesPerDrive }

    let last = DispatchSemaphore(value: 0)
    let queued = Task {
      try await rig.reads.run(onDriveOf: identity, as: .view) { _ in last.wait() }
    }

    await rig.until { rig.reads.waiting == 1 }

    let saving = Task { await rig.tab.save() }

    await rig.until { rig.reads.waiting == 2 }
    gates[0].signal()

    let saved = await saving.value

    XCTAssertTrue(saved)

    for gate in gates.dropFirst() { gate.signal() }

    last.signal()

    for task in holding + [queued] { _ = await task.result }

    await rig.quiet()
  }

  /// Catches a Stop Saving that leaves the save's read in line, or lets the save write later.
  func testStopSavingWithdrawsAWaitingRead() async throws {
    let rig = try await MapReadRig(self)
    let before = try rig.onDisk()

    await rig.addPin()

    let held = try await rig.holdDrive()
    let saving = Task { await rig.tab.save() }

    await rig.until { rig.reads.waiting == 1 }

    let work = rig.tab.saveWork

    rig.tab.stopSaves()

    let saved = await saving.value

    XCTAssertFalse(saved)
    await rig.until { rig.reads.waiting == 0 }

    for task in work { await task.value }

    await held.release()
    await rig.quiet()
    XCTAssertEqual(try rig.onDisk(), before)
    XCTAssertTrue(rig.tab.isDirty)
    XCTAssertEqual(rig.warnings, [])
  }

  /// Catches a Stop Saving that waits for a read stuck on its drive, and a save that writes once
  /// that read returns.
  func testStopSavingEndsASaveWhoseReadIsStuck() async throws {
    let rig = try await MapReadRig(self)
    let before = try rig.onDisk()
    let step = HeldStep()

    await rig.addPin()
    rig.tab.readOnDisk = { _, read in
      await step.wait()

      return await read()
    }

    let saving = Task { await rig.tab.save() }

    await step.entered()

    let work = rig.tab.saveWork

    rig.tab.stopSaves()

    let saved = await saving.value

    XCTAssertFalse(saved)
    await step.open()

    for task in work { await task.value }

    XCTAssertEqual(try rig.onDisk(), before)
    XCTAssertEqual(rig.questions, [])
    await rig.quiet()
  }

  /// Catches a closed tab whose save still writes, or keeps its place in the drive's line.
  func testClosingATabDuringTheReadBeforeASaveWritesNothing() async throws {
    let rig = try await MapReadRig(self)
    let before = try rig.onDisk()

    await rig.addPin()

    let held = try await rig.holdDrive()
    let tab = rig.tab
    let saving = Task { await tab.save() }

    await rig.until { rig.reads.waiting == 1 }
    rig.applet.close()

    let saved = await saving.value

    XCTAssertFalse(saved)
    await rig.until { rig.reads.waiting == 0 }
    await held.release()
    await rig.quiet()
    XCTAssertEqual(try rig.onDisk(), before)
    XCTAssertEqual(rig.questions, [])
  }

  // MARK: The checks

  /// Catches a check that concludes from a read it could not do that the file is gone, changed, or
  /// as it was.
  func testACheckThatCouldNotBeDoneConcludesNothing() async throws {
    let rig = try await MapReadRig(self)
    let lookups = OSAllocatedUnfairLock(initialState: 0)

    rig.tab.renewalResolver = { path, _ in
      lookups.withLock { $0 += 1 }

      return .failure(.missing(path: path))
    }
    try rig.change(to: "B")
    rig.answer(.unchecked(reason: "It did not answer."))

    await rig.check()

    XCTAssertEqual(rig.labels, ["A"])
    XCTAssertFalse(rig.tab.isDirty)
    XCTAssertFalse(rig.changedOnDisk)
    XCTAssertTrue(rig.tab.owesCheck)
    XCTAssertTrue(rig.applet.canReload)
    XCTAssertEqual(lookups.withLock { $0 }, 0)
  }

  /// Catches a check that acts on a read that was taken back.
  func testACheckWhoseReadWasTakenBackConcludesNothing() async throws {
    let rig = try await MapReadRig(self)

    try rig.change(to: "B")
    rig.answer(.withdrawn)

    await rig.check()

    XCTAssertEqual(rig.labels, ["A"])
    XCTAssertFalse(rig.tab.isDirty)
    XCTAssertFalse(rig.tab.owesCheck)
  }

  /// Catches a check that no longer keeps a map whose file is gone or refused, or no longer reads a
  /// changed file again.
  func testACheckActsOnWhatItFinds() async throws {
    for found in ["missing", "unreadable"] {
      let rig = try await MapReadRig(self)
      let path = rig.file.path

      if found == "missing" {
        try FileManager.default.removeItem(at: rig.file)
      } else {
        XCTAssertEqual(chmod(path, 0), 0)
        addTeardownBlock { _ = chmod(path, 0o600) }
      }

      await rig.check()

      XCTAssertTrue(rig.tab.isDirty, found)
      XCTAssertFalse(rig.tab.owesCheck, found)
      XCTAssertEqual(rig.labels, ["A"], found)
    }

    let rig = try await MapReadRig(self)

    try rig.change(to: "B")
    await rig.check()

    XCTAssertEqual(rig.labels, ["B"])
    await rig.quiet()
  }

  /// Catches an owed check that never runs, or that loses the change it was owed for.
  func testAnOwedCheckFindsTheChangeLater() async throws {
    for trigger in ["watch", "reload", "keyboard", "save"] {
      let rig = try await MapReadRig(self)

      try rig.change(to: "B")
      rig.answer(.unchecked(reason: "It did not answer."))
      await rig.check()
      XCTAssertEqual(rig.labels, ["A"], trigger)
      rig.answerFromDisk()

      switch trigger {
      case "watch": rig.tab.fileChangedOnDisk()
      case "reload": rig.applet.reload()
      case "keyboard": rig.tab.keyboardArrived()
      default: _ = await rig.tab.save()
      }

      await rig.settle()

      if trigger == "save" {
        XCTAssertEqual(rig.questions, ["changed"])
        XCTAssertEqual(try rig.onDisk(), Data(MapReadRig.bytes("B").utf8))
      } else {
        XCTAssertEqual(rig.labels, ["B"], trigger)
      }

      XCTAssertFalse(rig.tab.owesCheck, trigger)
      await rig.quiet()
    }
  }

  /// Catches a check that reads outside its drive's turns.
  func testACheckWaitsItsTurn() async throws {
    let rig = try await MapReadRig(self)

    try rig.change(to: "B")

    let held = try await rig.holdDrive()

    rig.tab.fileChangedOnDisk()
    await rig.until { rig.reads.waiting == 1 }
    XCTAssertEqual(rig.labels, ["A"])

    await held.release()
    await rig.settle()

    XCTAssertEqual(rig.labels, ["B"])
    await rig.quiet()
  }

  /// The check once the watch is armed, after a file chosen beside the shown one took its place.
  private func armed(
    _ rig: MapReadRig, answering found: MapOnDisk? = nil,
    striking strike: (@Sendable (String) -> Void)? = nil
  ) async throws -> Int {
    let second = try rig.scratch.write("b.geojson", MapReadRig.bytes("Second"))
    let count = OSAllocatedUnfairLock(initialState: 0)

    rig.tab.readOnDisk = { _, read in
      let first = count.withLock { count in
        count += 1

        return count == 1
      }

      // The file goes after the map read it, and before the check does.
      if first { strike?(second.path) }

      if let found { return found }

      return await read()
    }
    try await rig.applet.replaceSource(withSent: second, startDirectory: rig.scratch.url.path).value
    await rig.tab.armedCheck?.value
    await rig.settle()
    await rig.quiet()
    XCTAssertEqual(rig.labels, ["Second"])

    return count.withLock { $0 }
  }

  func testTheCheckOnceArmedConcludesNothingFromWhatItCouldNotRead() async throws {
    for found in [MapOnDisk.unchecked(reason: "It did not answer."), .withdrawn] {
      let rig = try await MapReadRig(self)
      let count = try await armed(rig, answering: found)

      XCTAssertEqual(count, 1, "\(found)")
      XCTAssertFalse(rig.tab.isDirty, "\(found)")
      XCTAssertEqual(rig.tab.owesCheck, found != .withdrawn, "\(found)")
    }
  }

  func testTheCheckOnceArmedActsOnWhatItFinds() async throws {
    let strikes: [(String, @Sendable (String) -> Void)] = [
      ("missing", { _ = unlink($0) }), ("unreadable", { _ = chmod($0, 0) }),
    ]

    for (found, strike) in strikes {
      let rig = try await MapReadRig(self)
      let count = try await armed(rig, striking: strike)

      XCTAssertEqual(count, 2, found)
      XCTAssertTrue(rig.tab.isDirty, found)
    }

    let rig = try await MapReadRig(self)
    let count = try await armed(rig)

    XCTAssertEqual(count, 1)
    XCTAssertFalse(rig.tab.isDirty)
  }

  // MARK: Loads

  /// Catches a load that reads outside its drive's turns, or waits without saying so.
  func testEveryLoadWaitsItsTurnAndSaysSo() async throws {
    let rig = try await MapReadRig(self, opens: false)

    for load in ["open", "reload", "revert", "aside"] {
      let held = try await rig.holdDrive()
      var aside: AsideLoad?

      rig.tab.readWait.patience = {}

      switch load {
      case "open": rig.open()
      case "reload":
        try rig.change(to: load)
        rig.answer(.bytes(try rig.onDisk(), at: rig.file))
        rig.tab.fileChangedOnDisk()
        await rig.tab.checkingDisk?.value
        rig.answerFromDisk()
      case "revert":
        try rig.change(to: load)
        rig.tab.revert()
      default:
        try rig.change(to: load)
        aside = try rig.applet.replaceSource(
          withSent: rig.file, startDirectory: rig.scratch.url.path)
      }

      await rig.until { rig.reads.waiting == 1 }
      await rig.until { rig.tab.readWait.text?.hasPrefix("Waiting for ") == true }
      XCTAssertEqual(rig.labels, load == "open" ? [] : [before(load)], load)

      await held.release()

      if let aside { try await aside.value }

      await rig.settle()
      await rig.tab.armedCheck?.value
      await rig.quiet()
      XCTAssertEqual(rig.labels, [load == "open" ? "A" : load], load)
      XCTAssertNil(rig.tab.readWait.text, load)
    }
  }

  private func before(_ load: String) -> String {
    ["reload": "A", "revert": "reload", "aside": "revert"][load] ?? ""
  }

  /// Catches a closed tab whose waiting reads stay in line.
  func testClosingATabWithdrawsItsWaitingReads() async throws {
    for load in ["open", "check"] {
      let rig = try await MapReadRig(self, opens: load == "check")
      let held: HeldDrive

      if load == "open" {
        held = try await rig.holdDrive()
        rig.open()
      } else {
        held = try await rig.holdDrive()
        rig.tab.fileChangedOnDisk()
      }

      await rig.until { rig.reads.waiting == 1 }
      rig.applet.close()
      await rig.until { rig.reads.waiting == 0 }
      await held.release()
      await rig.quiet()
    }
  }

  /// Catches a map whose file could not be read for a silent drive and that offers no way to ask
  /// again.
  func testALoadThatCouldNotBeCheckedOffersTryAgain() async throws {
    let answers = OSAllocatedUnfairLock(initialState: false)
    let real = FolderAccess.testing()
    var folders = real

    folders.open = { path, ask in
      guard answers.withLock({ $0 }) else {
        return .failure(.unchecked(path: path, reason: "It did not answer."))
      }

      return await real.open(path, ask)
    }

    let rig = try await MapReadRig(self, folders: folders, opens: false)

    rig.open()
    await rig.applet.opening?.value

    XCTAssertTrue(rig.applet.canTryAgain)
    XCTAssertEqual(rig.labels, [])

    answers.withLock { $0 = true }
    rig.applet.tryAgain()
    await rig.applet.opening?.value

    XCTAssertEqual(rig.labels, ["A"])
    await rig.quiet()
  }

  // MARK: A check the user is owed

  /// Catches a commit of a reload or a revert that forgets a check owed while it read, which leaves
  /// the map older than its file with nothing to look again.
  func testACheckOwedWhileAFileIsReadRunsOnceItCommits() async throws {
    for way in ["reload", "revert"] {
      let rig = try await MapReadRig(self)
      let step = HeldStep()
      let first = OSAllocatedUnfairLock(initialState: true)

      addTeardownBlock { await step.open() }
      rig.tab.readDocument = { _, _, parse in
        let read = await parse()
        let holds = first.withLock { first in
          defer { first = false }

          return first
        }

        if holds { await step.wait() }

        return read
      }

      try rig.change(to: "B")

      if way == "reload" { rig.tab.fileChangedOnDisk() } else { rig.tab.revert() }

      await step.entered()
      try rig.change(to: "C")
      rig.answer(.unchecked(reason: "It did not answer."))
      rig.tab.fileChangedOnDisk()
      await rig.tab.checkingDisk?.value
      XCTAssertTrue(rig.tab.owesCheck, way)

      rig.answerFromDisk()
      await step.open()
      await rig.settle()
      await rig.settle()

      XCTAssertEqual(rig.labels, ["C"], way)
      XCTAssertFalse(rig.tab.owesCheck, way)
      await rig.quiet()
    }
  }

  /// Catches the user's own Reload of an owed check that stands behind other reads with the last
  /// rank, or that waits for its drive with no word of it.
  func testTheUsersReloadOfAnOwedCheckIsReadAsTheirOwn() async throws {
    let rig = try await MapReadRig(self)

    func owe(_ label: String) async throws {
      rig.answer(.unchecked(reason: "It did not answer."))
      try rig.change(to: label)
      await rig.check()
      XCTAssertTrue(rig.tab.owesCheck)
      rig.answerFromDisk()
    }

    // Loads hold every place they may, which leaves one for a read somebody waits on.
    var found = stat()

    XCTAssertEqual(stat(rig.file.path, &found), 0)

    let identity = FileIdentity(found)
    let gate = DispatchSemaphore(value: 0)
    let reads = rig.reads

    // A test that fails here still lets the others go, since a held semaphore may not be freed.
    addTeardownBlock { gate.signal() }

    let others = (1..<DriveReads.placesPerDrive).map { _ in
      Task {
        try await reads.run(onDriveOf: identity, as: .tableLoad) { _ in
          gate.wait()
          gate.signal()
        }
      }
    }

    await rig.until { reads.held == others.count }
    try await owe("B")
    rig.tab.reloadCommand()
    await rig.until { rig.labels == ["B"] }
    await rig.settle()

    // One already waiting at the last rank is read again at theirs.
    try await owe("B2")
    rig.tab.fileChangedOnDisk()
    await rig.until { reads.waiting == 1 }
    rig.tab.reloadCommand()
    await rig.until { rig.labels == ["B2"] }

    gate.signal()

    for other in others { _ = await other.result }

    await rig.settle()
    await rig.quiet()

    try await owe("C")

    let held = try await rig.holdDrive()

    rig.tab.readWait.patience = {}
    rig.tab.reloadCommand()
    await rig.until { rig.tab.readWait.text != nil }
    await held.release()
    await rig.until { rig.labels == ["C"] }
    await rig.quiet()
  }

  /// Catches a Reload that could not check the file and says nothing, and a check nobody asked for
  /// that speaks up.
  func testAReloadThatStillCannotCheckSaysSo() async throws {
    let rig = try await MapReadRig(self)

    rig.answer(.unchecked(reason: "The drive did not answer."))
    await rig.check()
    XCTAssertNil(rig.tab.noticeText)

    rig.tab.reloadCommand()
    await rig.settle()

    let text = try XCTUnwrap(rig.tab.noticeText)

    XCTAssertTrue(text.contains("could not be checked"), text)
    XCTAssertTrue(text.contains("The drive did not answer."), text)

    rig.answerFromDisk()
    rig.tab.tryNoticeAgain()
    await rig.settle()

    XCTAssertNil(rig.tab.noticeText)
    XCTAssertFalse(rig.tab.owesCheck)
  }

  /// Catches a reload whose read could not be checked that marks a clean map as unsaved, after
  /// which it never reads its file by itself again.
  func testAReloadThatCouldNotReadConcludesNothing() async throws {
    let rig = try await MapReadRig(self)
    let fails: MapDocumentParser = { _, _, _ in
      .failure(.unchecked("The drive did not answer."))
    }
    let reads: MapDocumentParser = { _, _, parse in await parse() }

    rig.tab.readDocument = fails
    try rig.change(to: "B")
    await rig.check()

    XCTAssertFalse(rig.tab.isDirty)
    XCTAssertTrue(rig.tab.owesCheck)
    XCTAssertNil(rig.tab.noticeText)
    XCTAssertEqual(rig.labels, ["A"])

    rig.tab.reloadCommand()
    await rig.settle()

    let text = try XCTUnwrap(rig.tab.noticeText)

    XCTAssertTrue(text.contains("The drive did not answer."), text)
    XCTAssertFalse(rig.tab.isDirty)

    rig.tab.readDocument = reads
    await rig.check()

    XCTAssertEqual(rig.labels, ["B"])
    XCTAssertNil(rig.tab.noticeText)
    await rig.quiet()
  }

  // MARK: The refused save

  /// Catches a refused save that says so only in a line the status bar cuts off, a bar that takes
  /// the keyboard, one VoiceOver hears on every change, and one that stays once a save works.
  func testARefusedSaveShowsABarThatSavesAgain() async throws {
    let rig = try await MapReadRig(self)
    let view = rig.tab.content
    var heard: [String] = []

    view.announce = { heard.append($0) }

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = view
    addTeardownBlock { @MainActor in window.close() }

    await rig.addPin()
    rig.answer(.unchecked(reason: "The drive did not answer."))

    let refused = await rig.tab.save()

    XCTAssertFalse(refused)

    let text = try XCTUnwrap(rig.tab.noticeText)

    XCTAssertEqual(
      text,
      "\u{201C}a.geojson\u{201D} was not saved, because the file could not be checked. The drive "
        + "did not answer. Your edits are kept. Try Again, or use Save As to write them to another "
        + "file.")
    XCTAssertFalse(view.notice.isHidden)
    XCTAssertEqual(view.notice.label.stringValue, text)
    XCTAssertTrue(view.notice.retryButton.refusesFirstResponder)

    let short = try XCTUnwrap(rig.warnings.last)

    XCTAssertTrue(short.contains("\u{201C}a.geojson\u{201D} was not saved"), short)
    XCTAssertLessThan(short.count, 90, short)

    rig.tab.refresh()
    XCTAssertEqual(heard, [text])

    rig.answerFromDisk()
    view.notice.retryButton.performClick(nil)
    await rig.until { !rig.tab.isDirty && !rig.tab.isSaving }

    XCTAssertNil(rig.tab.noticeText)
    XCTAssertTrue(view.notice.isHidden)
    XCTAssertEqual(try rig.onDisk(), rig.tab.document)
  }

  /// Catches a bar about edits that are gone.
  func testTheRefusedSaveBarGoesWithTheEdits() async throws {
    let rig = try await MapReadRig(self)

    await rig.addPin()
    rig.answer(.unchecked(reason: "The drive did not answer."))
    _ = await rig.tab.save()
    XCTAssertNotNil(rig.tab.noticeText)

    rig.tab.undoManager.undo()
    await rig.tab.editing?.value

    XCTAssertFalse(rig.tab.isDirty)
    XCTAssertNil(rig.tab.noticeText)
  }

  /// Catches a Cmd-S that joins a save a Save As left behind, and so writes nothing.
  func testASaveAfterSaveAsOvertookAStuckOneWritesTheNewFile() async throws {
    let rig = try await MapReadRig(self)
    let other = rig.scratch.url.appendingPathComponent("other.geojson")
    let step = HeldStep()

    addTeardownBlock { await step.open() }
    rig.applet.chooseSaveLocation = { _, _ in other }
    await rig.addPin()
    rig.tab.readOnDisk = { _, read in
      await step.wait()

      return await read()
    }

    let stuck = Task { await rig.tab.save() }

    await step.entered()
    rig.answerFromDisk()

    let savedAs = await rig.tab.saveAs()

    XCTAssertTrue(savedAs)
    XCTAssertFalse(rig.tab.isSaving)

    await rig.addPin()

    let next = Task { await rig.tab.save() }

    await rig.until { (try? Data(contentsOf: other)) == rig.tab.document }
    await step.open()

    _ = await next.value
    _ = await stuck.value

    XCTAssertFalse(rig.tab.isDirty)
    XCTAssertFalse(rig.warnings.contains { $0.contains("was not saved") }, "\(rig.warnings)")
    await rig.quiet()
  }

  /// Catches a save that a Save As left behind, lands late, and tells the user that Stop Saving
  /// came too late, or takes back what the tab says of its new file.
  func testASaveLeftBehindThatStillLandsNamesTheFileItWrote() async throws {
    let rig = try await MapReadRig(self)
    let other = rig.scratch.url.appendingPathComponent("other.geojson")
    let step = HeldStep()
    let first = OSAllocatedUnfairLock(initialState: true)

    addTeardownBlock { await step.open() }
    rig.applet.chooseSaveLocation = { _, _ in other }
    await rig.addPin()
    rig.tab.writeFile = { bytes, url, expected, mayReplace in
      let holds = first.withLock { first in
        defer { first = false }

        return first
      }

      guard holds else {
        return await FileReplacement.write(
          bytes, to: url, over: expected, replacingIf: mayReplace)
      }

      let allowed = mayReplace()
      await step.wait()

      return await FileReplacement.write(bytes, to: url, over: expected, replacingIf: { allowed })
    }

    let old = Task { await rig.tab.save() }

    await step.entered()

    let work = rig.tab.saveWork
    let savedAs = await rig.tab.saveAs()

    XCTAssertTrue(savedAs)

    // The new file changes under an edit, which the tab says.
    await rig.addPin()
    try Data(MapReadRig.bytes("Theirs").utf8).write(to: other, options: .atomic)
    await rig.check()
    XCTAssertTrue(rig.changedOnDisk)

    await step.open()

    for task in work { await task.value }

    _ = await old.value

    let said = rig.host.sent.map(\.text) + rig.host.posts.map(\.text)

    XCTAssertFalse(said.contains { $0.contains("Stop Saving") }, "\(said)")
    XCTAssertTrue(
      said.contains { $0.contains("a.geojson") && $0.contains("other.geojson") }, "\(said)")
    XCTAssertTrue(rig.changedOnDisk, "the late write spoke for the new file")
  }

  /// Catches a bar that goes on saying the file could not be checked after a save did check it.
  func testTheRefusedSaveBarGoesOnceASaveCanReadTheFile() async throws {
    for end in ["conflict", "write error"] {
      let rig = try await MapReadRig(self)

      await rig.addPin()
      rig.answer(.unchecked(reason: "The drive did not answer."))
      _ = await rig.tab.save()
      XCTAssertNotNil(rig.tab.noticeText, end)

      if end == "conflict" {
        rig.answer(.bytes(Data(MapReadRig.bytes("Theirs").utf8), at: rig.file))
      } else {
        rig.answerFromDisk()
        rig.tab.writeFile = { _, _, _, _ in .failure(CocoaError(.fileWriteNoPermission)) }
      }

      let saved = await rig.tab.save()

      XCTAssertFalse(saved, end)
      XCTAssertNil(rig.tab.noticeText, end)
    }
  }

  /// Catches a save left behind while it waits for a panel's folder, which leaves every later
  /// Save As doing nothing.
  func testSaveAsWorksAfterOneLeftASaveWaitingForItsFolder() async throws {
    let parks = OSAllocatedUnfairLock(initialState: false)
    let gate = DirectoryGate(parking: { _ in parks.withLock { $0 } })
    let rig = try await MapReadRig(self, directories: gate.resolver())
    let other = rig.scratch.url.appendingPathComponent("other.geojson")
    let third = rig.scratch.url.appendingPathComponent("third.geojson")
    let step = HeldStep()
    let never = HeldStep()

    addTeardownBlock {
      await step.open()
      await never.open()
      gate.openAll()
    }
    rig.applet.chooseSaveLocation = { _, _ in other }
    rig.applet.resolveConflict = { _, _ in .saveAs }
    rig.applet.panelWait = { await never.wait() }
    await rig.addPin()
    rig.tab.writeFile = { bytes, url, expected, mayReplace in
      await step.wait()

      return await FileReplacement.write(bytes, to: url, over: expected, replacingIf: mayReplace)
    }

    let savingAs = Task { await rig.tab.saveAs() }

    await step.entered()

    // A Save meanwhile finds a changed file, and the answer sends it to a panel.
    rig.answer(.bytes(Data(MapReadRig.bytes("Theirs").utf8), at: rig.file))
    parks.withLock { $0 = true }

    let old = Task { await rig.tab.save() }
    let asked = await gate.waitForCheck()

    XCTAssertTrue(asked)
    await step.open()

    let savedAs = await savingAs.value
    _ = await old.value

    XCTAssertTrue(savedAs)

    parks.withLock { $0 = false }
    gate.openAll()
    rig.applet.chooseSaveLocation = { _, _ in third }

    let again = await rig.tab.saveAs()

    XCTAssertTrue(again)
    XCTAssertTrue(FileManager.default.fileExists(atPath: third.path))
  }

  // MARK: A file that grows

  /// Catches a read that follows a file that grows for as long as it grows.
  func testAFileThatGrowsWhileItIsReadEndsUnchecked() async throws {
    let scratch = try GeoScratch(self)
    let url = scratch.url.appendingPathComponent("grows.geojson")
    let block = Data(repeating: 0x20, count: 1 << 18)

    try block.write(to: url)

    let source = SourceFile(url, rereading: FolderAccess.testing())
    let taken = try await source.take()
    let checked = try XCTUnwrap(taken)
    let still = MapOnDisk.read(checked, path: url.path, into: ReadBytes(), isCancelled: { false })

    XCTAssertEqual(still, .bytes(block, at: url.resolvingSymlinksInPath()))

    let writer = try FileHandle(forWritingTo: url)

    defer { try? writer.close() }

    var appends = 0

    let grown = MapOnDisk.read(
      checked, path: url.path, into: ReadBytes(),
      isCancelled: {
        // It stops in the end, so a read that follows it fails the test and does not hang it.
        if appends < 40 {
          appends += 1
          _ = try? writer.seekToEnd()
          try? writer.write(contentsOf: block)
        }

        return false
      })

    XCTAssertEqual(grown, .unchecked(reason: "It changed while it was being read."))
  }
}
