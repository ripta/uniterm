import AppKit
import AppletKit
import AppletTestSupport
import Darwin
import ImageTestSupport
import ImageViewerModel
import SourceAccess
import SourceTestSupport
import XCTest
import os

@testable import ImageViewerApplet

/// A folder that is listed again, and a step that waits, against a real image helper.
@MainActor
final class ImageRelistTests: XCTestCase {
  private var folder: URL!
  private var panes: PaneFactory!
  private let faults = Faults()

  private var away: URL { folder.deletingLastPathComponent().appendingPathComponent("away") }

  override func setUp() async throws {
    let made = try ImageFixtures.makeFolder()
    let real = try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) })

    folder = URL(fileURLWithPath: real, isDirectory: true)
    panes = PaneFactory(folder: folder)
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func write(_ names: String..., in directory: URL? = nil) throws {
    for name in names {
      try ImageFixtures.write(ImageFixtures.png(), named: name, in: directory ?? folder)
    }
  }

  private func replaceFolder(with names: String...) throws {
    try FileManager.default.moveItem(at: folder, to: away)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

    for name in names { try write(name) }
  }

  /// Catches Reload Folder that keeps the shown image and says nothing while its listing gets no
  /// answer, and words that stay once the folder was listed.
  func testAReloadFolderThatWaitsSaysWhichDrive() async throws {
    try write("a.png")

    let gate = LookupGate()
    let held = OSAllocatedUnfairLock(initialState: false)
    var lookups = SourceLookups.testing()
    let list = lookups.folders.list

    lookups.folders.list = { folder, followsLinks, ask in
      guard held.withLock({ $0 }) else { return list(folder, followsLinks, ask) }

      return AsyncStream { continuation in
        Task {
          await gate.wait()

          for await read in list(folder, followsLinks, ask) { continuation.yield(read) }

          continuation.finish()
        }
      }
    }

    let reads = DriveReads()
    reads.askLookups { _ in .named("share") }

    let pane = panes.makePane(sources: SourceResolver(lookups: lookups, reads: reads))
    let (tab, _) = panes.prepare(pane)
    tab.content.readWait.patience = {}
    try tab.replaceSource(with: folder, startDirectory: folder.path)

    let shown = await shows(tab, "a.png")
    XCTAssertTrue(shown, "\(tab.phase)")

    held.withLock { $0 = true }
    tab.reloadFolder()

    let said = await Harness.eventually {
      tab.content.readWait.text == "Waiting for \u{201C}share\u{201D}."
    }
    XCTAssertTrue(said)

    await gate.release()

    let gone = await Harness.eventually {
      tab.scanTask == nil && tab.content.readWait.text == nil
    }
    XCTAssertTrue(gone)
  }

  private func open(
    file: String? = nil, sleeper: ManualSleeper? = nil,
    prefetching: (
      @Sendable (OpenedFolder, String) async -> Result<OpenedImageFile, FolderFailure>
    )? =
      nil
  ) async throws -> (ImageTab, RecordingHost) {
    let pane = panes.makePane(sleeper: sleeper, sources: faults.sources)
    let (tab, host) = panes.prepare(pane)

    tab.prefetchOpener =
      prefetching ?? { _, name in .failure(.access(.missing(path: name))) }
    try tab.replaceSource(
      with: file.map { folder.appendingPathComponent($0) } ?? folder, startDirectory: folder.path)

    let shown = await shows(tab, "a.png")

    XCTAssertTrue(shown, "\(tab.phase)")

    return (tab, host)
  }

  private func shows(_ tab: ImageTab, _ name: String) async -> Bool {
    await Harness.eventually {
      tab.committedName == name && tab.loadingName == nil && tab.phase == .showing
        && tab.scanTask == nil && tab.relisting == nil
    }
  }

  private func texts(_ host: RecordingHost) -> [String] { host.sent.map(\.text) }

  private func said(_ host: RecordingHost, _ part: String) async -> Bool {
    await Harness.eventually(seconds: 10) { self.texts(host).contains { $0.contains(part) } }
  }

  private func reached(_ gate: LookupGate) async -> Bool {
    for _ in 0..<2000 {
      if await gate.arrived > 0 { return true }

      try? await Task.sleep(for: .milliseconds(5))
    }

    return false
  }

  private func access() throws -> ReadAccess {
    let scope = try ReadScope(directories: [folder.deletingLastPathComponent().path])

    return ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())
  }

  private func handle(_ reply: AppletCommandReply) throws -> Int {
    guard case .immediate(.object(let fields)) = reply, case .string(let text)? = fields["handle"],
      let serial = HandleText.serial(text)
    else {
      XCTFail("no handle")

      return 0
    }

    return serial
  }

  /// What the handle reads once it has ended, or "pending".
  private func state(of handle: Int, _ tab: ImageTab) async throws -> String {
    let access = try access()

    _ = await Harness.eventually(seconds: 10) {
      tab.remote.running.allSatisfy { $0.id != handle }
    }

    guard
      case .immediate(.object(let fields)) = try tab.remote.wait(
        for: handle, milliseconds: 0, access: access),
      case .string(let state)? = fields["state"]
    else { return "nothing" }

    return state
  }

  private func scoped(_ tab: ImageTab) throws {
    let opened = try scopedOpen(folder.path, in: ReadScope(directories: [folder.path]))
      .get()

    tab.folder = try XCTUnwrap(
      OpenedFolder(scoped: opened, path: folder.path, access: faults.sources.folders))
  }

  // MARK: A program's folder

  /// Catches a program's folder that is gone read as each of its images vanishing in turn, which
  /// empties the listing one step at a time.
  func testAScopedFolderThatIsGoneIsReportedOnceAndKeepsItsListing() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, host) = try await open()

    try scoped(tab)
    try FileManager.default.moveItem(at: folder, to: away)
    tab.step(.next)

    let reported = await said(host, "no other image of it can be shown")
    XCTAssertTrue(reported, "\(texts(host))")
    XCTAssertFalse(texts(host).contains { $0.contains("skipped") }, "\(texts(host))")
    XCTAssertEqual(tab.listing.count, 3)
    XCTAssertEqual(tab.committedName, "a.png")
    XCTAssertEqual(tab.record.current, "a.png")
    XCTAssertTrue(tab.content.showsImage)
    XCTAssertFalse(tab.content.noticeOffersRetry, "Try Again can never help a program's folder")
  }

  // MARK: A program's step ends

  /// Catches a program's step that never ends: after an unchecked step, after a folder that was
  /// replaced twice, after a listing that failed, and at an end of the order.
  func testAProgramsStepEndsWhenNothingCanBeShown() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, _) = try await open()

    faults.unchecked("b.png", "c.png")

    var reply = try handle(try tab.stepRemotely(.next, access: access()))
    var found = try await state(of: reply, tab)
    XCTAssertEqual(found, "failed", "unchecked")

    reply = try handle(try tab.stepRemotely(.last, access: access()))
    found = try await state(of: reply, tab)
    XCTAssertEqual(found, "failed", "unchecked at the end")

    reply = try handle(try tab.stepRemotely(.next, access: access()))
    found = try await state(of: reply, tab)
    XCTAssertEqual(found, "failed", "past the end, on an image that could not be checked")

    faults.heal()
    faults.replaceEveryFolder()
    reply = try handle(try tab.stepRemotely(.first, access: access()))
    found = try await state(of: reply, tab)
    XCTAssertEqual(found, "shown", "the image on screen")

    reply = try handle(try tab.stepRemotely(.next, access: access()))
    found = try await state(of: reply, tab)
    XCTAssertEqual(found, "failed", "a folder that was replaced twice")
  }

  func testAProgramsStepEndsWhenTheFolderCannotBeListedAgain() async throws {
    try write("a.png", "b.png")

    let (tab, _) = try await open()

    try replaceFolder(with: "a.png", "b.png")
    faults.uncheckedLists(true)

    let reply = try handle(try tab.stepRemotely(.next, access: access()))
    let found = try await state(of: reply, tab)
    XCTAssertEqual(found, "failed")
  }

  // MARK: A listing that fails

  /// Catches the name of an image that never showed left over the one that does, and saved so.
  func testAFailedRelistNamesTheImageThatIsShownAndOffersATry() async throws {
    try write("a.png", "b.png")

    let (tab, host) = try await open()

    try replaceFolder(with: "a.png", "b.png")
    faults.uncheckedLists(true)
    tab.step(.next)

    let reported = await said(host, "could not be listed again")
    XCTAssertTrue(reported, "\(texts(host))")
    XCTAssertEqual(tab.record.current, "a.png")
    XCTAssertEqual(tab.listing.current?.name, "b.png")
    XCTAssertTrue(tab.content.noticeOffersRetry)

    faults.heal()
    tab.content.onRetry?()

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.phase)")
    XCTAssertNil(tab.content.noticeText)
  }

  /// Catches "Opening…" left for good when the first image finds the folder replaced and the
  /// folder cannot be listed again.
  func testAFailedRelistWithNothingShownOffersATry() async throws {
    try write("a.png", "b.png")

    let pane = panes.makePane(sources: faults.sources)
    let (tab, _) = panes.prepare(pane)

    faults.replaceEveryFolder()
    faults.answerOnlyLists(1)
    try tab.replaceSource(with: folder, startDirectory: folder.path)

    let refused = await Harness.eventually(seconds: 10) {
      if case .problem(let message) = tab.phase { return message.offersRetry }

      return false
    }
    XCTAssertTrue(refused, "\(tab.phase)")

    faults.heal()
    tab.retry(atUsersWord: true)

    let shown = await shows(tab, "a.png")
    XCTAssertTrue(shown, "\(tab.phase)")
  }

  /// Catches a Try Again on a folder that was replaced twice that asks the folder that is gone.
  func testTryAgainAfterAFolderWasReplacedAgainListsItAfresh() async throws {
    try write("a.png", "b.png")

    let (tab, host) = try await open()
    let gate = LookupGate()

    faults.holdLists(at: gate)
    try replaceFolder(with: "a.png", "b.png")
    tab.step(.next)

    let held = await reached(gate)
    XCTAssertTrue(held)

    // Replaced once more while it is listed again.
    try FileManager.default.moveItem(
      at: folder, to: folder.deletingLastPathComponent().appendingPathComponent("again"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try write("a.png", "b.png")
    await gate.release()

    let reported = await said(host, "no other image of it can be shown")
    XCTAssertTrue(reported, "\(texts(host))")
    XCTAssertTrue(tab.content.noticeOffersRetry)

    faults.heal()
    tab.content.onRetry?()

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.phase)")
    XCTAssertNil(tab.content.noticeText)
  }

  // MARK: While a folder is listed again

  /// Catches a step made while the folder is found again reported as a dead end, or overridden by
  /// the step before it once the folder has been listed.
  func testTheLastStepWinsOnceTheFolderHasBeenListedAgain() async throws {
    for holdsTheList in [false, true] {
      try? FileManager.default.removeItem(at: away)
      try write("a.png", "b.png", "c.png")

      let sleeper = ManualSleeper()
      let faults = Faults()
      let pane = panes.makePane(sleeper: sleeper, sources: faults.sources)
      let (tab, host) = panes.prepare(pane)

      tab.prefetchOpener = { _, name in .failure(.access(.missing(path: name))) }
      try tab.replaceSource(with: folder, startDirectory: folder.path)

      let first = await shows(tab, "a.png")
      XCTAssertTrue(first)

      let gate = LookupGate()

      if holdsTheList {
        faults.holdLists(at: gate)
      } else {
        faults.holdPath(folder.path, at: gate)
      }

      try replaceFolder(with: "a.png", "b.png", "c.png")
      tab.startSlideshow()

      let waiting = await Harness.eventually { sleeper.waitingCount == 1 }
      XCTAssertTrue(waiting)

      sleeper.tick()

      let held = await reached(gate)
      XCTAssertTrue(held)

      // A tick while the folder is listed again waits.
      let again = await Harness.eventually { sleeper.waitingCount == 1 }
      XCTAssertTrue(again)

      sleeper.tick()

      for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(5)) }

      XCTAssertTrue(tab.isPlaying, "holdsTheList \(holdsTheList)")
      XCTAssertFalse(
        texts(host).contains { $0.contains("no other image") }, "\(texts(host))")

      tab.step(.last)
      await gate.release()

      let shown = await shows(tab, "c.png")
      XCTAssertTrue(shown, "holdsTheList \(holdsTheList): \(tab.committedName ?? "nothing")")
      XCTAssertEqual(tab.listing.current?.name, "c.png")
      XCTAssertFalse(
        texts(host).contains { $0.contains("no other image") }, "\(texts(host))")
    }
  }

  // MARK: Commands

  /// Catches Reload Folder dropping the step that could not be checked, where the button beside the
  /// words tries it again.
  func testReloadFolderTriesTheUncheckedStepAgain() async throws {
    try write("a.png", "b.png")

    let (tab, _) = try await open()

    faults.unchecked("b.png")
    tab.step(.next)

    let noticed = await Harness.eventually { tab.content.noticeText != nil }
    XCTAssertTrue(noticed)

    faults.heal()
    tab.reloadFolder()

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.committedName ?? "nothing")")
    XCTAssertNil(tab.content.noticeText)
    XCTAssertTrue(faults.askedAgain)
  }

  private func noticed(_ tab: ImageTab) async -> Bool {
    await Harness.eventually { tab.content.noticeText != nil }
  }

  private func settled(_ tab: ImageTab) async -> Bool {
    await Harness.eventually {
      tab.scanTask == nil && tab.relisting == nil && tab.navTask == nil && tab.loadingName == nil
    }
  }

  private func opens(of name: String) -> Int { faults.opens.filter { $0 == name }.count }

  /// Catches a Reload Folder whose slow list moves the pane back to the image it tried again, after
  /// the user has stepped on to another.
  func testAStepAfterReloadFolderWinsOverTheTriedStep() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, _) = try await open()

    faults.unchecked("b.png")
    tab.step(.next)

    let failed = await noticed(tab)
    XCTAssertTrue(failed)

    let gate = LookupGate()
    faults.heal()
    faults.holdLists(at: gate)
    tab.reloadFolder()

    let tried = await Harness.eventually { tab.committedName == "b.png" && tab.loadingName == nil }
    XCTAssertTrue(tried)

    tab.step(.next)

    let stepped = await Harness.eventually {
      tab.committedName == "c.png" && tab.loadingName == nil
    }
    XCTAssertTrue(stepped)

    await gate.release()

    let done = await settled(tab)
    XCTAssertTrue(done)
    XCTAssertEqual(tab.committedName, "c.png")
    XCTAssertEqual(tab.listing.current?.name, "c.png")
  }

  /// Catches a tried step that fails before the list ends and is then asked for once more, which
  /// takes down the words about the second failure.
  func testReloadFolderAsksForTheUncheckedStepOnce() async throws {
    try write("a.png", "b.png")

    let (tab, _) = try await open()

    faults.unchecked("b.png")
    tab.step(.next)

    let failed = await noticed(tab)
    XCTAssertTrue(failed)

    let gate = LookupGate()
    faults.holdLists(at: gate)
    tab.reloadFolder()

    let failedAgain = await Harness.eventually {
      self.opens(of: "b.png") == 2 && tab.navTask == nil && tab.content.noticeText != nil
    }
    XCTAssertTrue(failedAgain)

    await gate.release()

    let done = await settled(tab)
    XCTAssertTrue(done)
    XCTAssertEqual(opens(of: "b.png"), 2)
    XCTAssertNotNil(tab.content.noticeText)
    XCTAssertEqual(tab.committedName, "a.png")
    XCTAssertEqual(tab.listing.current?.name, "b.png")
  }

  /// Catches a replaced folder that is reported twice, by Reload Folder's list and by the step it
  /// tries again, with the second report read as a second replacement.
  func testAReplacedFolderReportedTwiceIsListedAgainOnce() async throws {
    try write("a.png", "b.png")

    let (tab, host) = try await open()

    faults.unchecked("b.png")
    tab.step(.next)

    let failed = await noticed(tab)
    XCTAssertTrue(failed)

    let member = LookupGate()
    let relisting = LookupGate()
    faults.heal()
    faults.hold("b.png", at: member)
    faults.holdPath(folder.path, at: relisting)
    try replaceFolder(with: "a.png", "b.png")
    tab.reloadFolder()

    let listingAgain = await reached(relisting)
    XCTAssertTrue(listingAgain)

    await member.release()

    let answered = await Harness.eventually { tab.navTask == nil }
    XCTAssertTrue(answered)
    XCTAssertFalse(texts(host).contains { $0.contains("no other image") }, "\(texts(host))")

    await relisting.release()

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.committedName ?? "nothing")")
    XCTAssertNil(tab.content.noticeText)
  }

  // MARK: The shown image, loaded again

  /// Catches a lost decoder source answered by asking for the image the selection is on, where the
  /// pane shows another under the words about it.
  func testALostSourceUnderAnUncheckedStepLoadsTheShownImage() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, _) = try await open()

    // Back to an image the pane still holds, so no open file of it is kept.
    tab.step(.next)

    let second = await shows(tab, "b.png")
    XCTAssertTrue(second)

    tab.step(.previous)

    let first = await shows(tab, "a.png")
    XCTAssertTrue(first)
    XCTAssertNil(tab.openFile)

    faults.unchecked("c.png")
    tab.step(.last)

    let failed = await noticed(tab)
    XCTAssertTrue(failed)

    let before = opens(of: "a.png")

    tab.sourcesLost()

    let done = await settled(tab)
    XCTAssertTrue(done)
    XCTAssertEqual(opens(of: "c.png"), 1)
    XCTAssertEqual(opens(of: "a.png"), before + 1)
    XCTAssertEqual(tab.committedName, "a.png")
    XCTAssertEqual(tab.listing.current?.name, "c.png")
    XCTAssertNotNil(tab.content.noticeText)
    XCTAssertEqual(tab.uncheckedName, "c.png")
  }

  // MARK: A step that waits

  /// Catches a step onto an image being prefetched that stays behind everything else its drive is
  /// asked for.
  func testAStepOntoAPrefetchStillOpeningAsksAheadOfBackgroundWork() async throws {
    try write("a.png", "b.png")

    let gate = LookupGate()
    let (tab, _) = try await open(prefetching: { _, name in
      await gate.wait()

      return .failure(.access(.missing(path: name)))
    })
    let held = await reached(gate)
    XCTAssertTrue(held)

    tab.step(.next)

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "the step stayed behind the prefetch")
    XCTAssertTrue(faults.opens.contains("b.png"))
    XCTAssertFalse(faults.background.contains("b.png"))
    await gate.release()
  }

  /// Catches a step on a slow drive that says nothing, so the position beside the shown image reads
  /// as that image's.
  func testAStepThatWaitsNamesTheImageBeingOpened() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, _) = try await open()
    let sleeper = ManualSleeper()
    let gate = LookupGate()

    tab.openingSleep = { try await sleeper.sleep($0) }
    faults.hold("b.png", at: gate)

    func opening() -> [String] {
      tab.segmentsForState().compactMap(\.text).filter { $0.hasPrefix("Opening") }
    }

    tab.step(.next)

    let waiting = await Harness.eventually { sleeper.waitingCount == 1 }
    XCTAssertTrue(waiting)
    XCTAssertEqual(opening(), [], "it was named before it had waited")

    sleeper.tick()

    let named = await Harness.eventually { opening() == ["Opening b.png"] }
    XCTAssertTrue(named, "\(opening())")

    tab.step(.previous)
    XCTAssertEqual(opening(), [], "a step that was given up is still named")

    await gate.release()
    tab.step(.next)

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown)
    XCTAssertEqual(opening(), [])
  }

  // MARK: The Trash

  /// Catches a folder that was thrown away listed out of the Trash, where the file's bookmark
  /// leads.
  func testAFolderMovedToTheTrashIsNotListedFromThere() async throws {
    for source in ["a.png", nil] {
      try? FileManager.default.removeItem(at: folder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      try write("a.png", "b.png")

      let (tab, host) = try await open(file: source)
      let trash = folder.deletingLastPathComponent().appendingPathComponent(".Trash")
      let kept = await Harness.eventually { tab.record.bookmark != nil }

      XCTAssertTrue(kept)
      try? FileManager.default.removeItem(at: trash)
      try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
      try FileManager.default.moveItem(
        at: folder, to: trash.appendingPathComponent(folder.lastPathComponent))
      tab.step(.next)

      let reported = await said(host, "could not be listed again")
      XCTAssertTrue(reported, "\(source ?? "folder"): \(texts(host))")
      XCTAssertFalse(tab.record.path?.contains(".Trash") ?? true, "\(tab.record.path ?? "")")
      XCTAssertFalse(tab.folder?.path.contains(".Trash") ?? false)
      XCTAssertEqual(tab.committedName, "a.png")
    }
  }

  /// Catches a single file's tab that follows the opened file into another folder, when another
  /// folder stands where its folder was.
  func testASingleFilesReplacedFolderShowsWhatIsAtItsPath() async throws {
    try write("a.png", "b.png")

    let (tab, _) = try await open(file: "a.png")
    let listed = await Harness.eventually { tab.listing.count == 2 }

    XCTAssertTrue(listed)
    try replaceFolder(with: "b.png", "c.png")
    tab.step(.next)

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.committedName ?? "nothing")")
    XCTAssertEqual(tab.listing.images.map(\.name), ["b.png", "c.png"])
    XCTAssertEqual(tab.folder?.path, folder.path)
  }
}
