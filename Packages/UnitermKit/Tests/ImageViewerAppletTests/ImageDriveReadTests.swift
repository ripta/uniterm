import AppKit
import AppletKit
import Darwin
import ImageTestSupport
import ImageViewerModel
import LookupWire
import SourceAccess
import SourceTestSupport
import Synchronization
import XCTest

@testable import ImageViewerApplet

/// The turns an image tab's reads take on a file's drive, against a real image helper. A mount table
/// that knows no volume makes every file one of a drive other than the startup disk, so its image
/// is copied before the helper sees it. A made-up device number stands for a second drive.
@MainActor
final class ImageDriveReadTests: XCTestCase {
  private static let slow: UInt64 = 100

  private let reads = DriveReads(volumes: { [] })
  private var folder: URL!
  private var panes: PaneFactory!

  override func setUp() async throws {
    let made = try ImageFixtures.makeFolder()
    let real = try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) })

    folder = URL(fileURLWithPath: real, isDirectory: true)
    panes = PaneFactory(folder: folder)
  }

  override func tearDown() async throws {
    panes.closeAll()

    await expectEventually("every place given back") {
      self.reads.held == 0 && self.reads.waiting == 0
    }
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  @discardableResult
  private func write(_ name: String) throws -> URL {
    try ImageFixtures.write(ImageFixtures.png(), named: name, in: folder)
  }

  private func pane(
    sleeper: ManualSleeper? = nil, reads: DriveReads? = nil
  ) -> (ImageViewerApplet, ImageTab) {
    let applet = panes.makePane(
      sleeper: sleeper, sources: SourceResolver(lookups: .testing(), reads: reads ?? self.reads))
    let (tab, _) = panes.prepare(applet)

    return (applet, tab)
  }

  private func device(of url: URL) -> UInt64 {
    var found = stat()
    XCTAssertEqual(stat(url.path, &found), 0)

    return FileIdentity(found).device
  }

  private func source(_ url: URL, on device: UInt64) -> SourceFile {
    let descriptor = Darwin.open(url.path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0, "the fixture could not be opened")

    return SourceFile(
      url,
      checked: CheckedFile(
        file: LookupFile(descriptor: descriptor, device: device),
        identity: FileIdentity(device: device, inode: 1)))
  }

  /// A tab showing the first of the folder's images, listed, with no prefetch.
  private func opened(sleeper: ManualSleeper? = nil) async throws -> ImageTab {
    let (_, tab) = pane(sleeper: sleeper)
    tab.prefetchOpener = { _, name in .failure(.access(.missing(path: name))) }

    try tab.replaceSource(with: folder, startDirectory: folder.path)
    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && tab.committedName == "a.png" && tab.listing.isComplete
        && self.reads.held == 0
    }

    return tab
  }

  /// Catches a copy made for every image, and a file of another drive handed to the decoder.
  func testTheDecoderGetsACopyOfANetworkImageAndTheFileItselfOfALocalOne() async throws {
    let file = try write("a.png")

    let (_, away) = pane()
    try away.replaceSource(with: file, startDirectory: folder.path)
    await expectEventually("\(away.phase)") { away.phase == .showing }

    let copy = try XCTUnwrap(away.openFile)

    XCTAssertTrue(copy.isLocalCopy)
    XCTAssertEqual(copy.realPath, file.path)
    XCTAssertEqual(links(of: copy), 0)

    let (_, here) = pane(reads: DriveReads())
    try here.replaceSource(with: file, startDirectory: folder.path)
    await expectEventually("\(here.phase)") { here.phase == .showing }

    let own = try XCTUnwrap(here.openFile)

    XCTAssertFalse(own.isLocalCopy)
    XCTAssertEqual(links(of: own), 1)
  }

  private func links(of file: OpenedImageFile) -> Int {
    var found = stat()
    XCTAssertEqual(fstat(file.descriptor, &found), 0)

    return Int(found.st_nlink)
  }

  /// Catches one line for the whole app, and a tab whose stuck read holds up the next one.
  func testAnImageOfOneDriveOpensBesideOneThatIsStuckOnAnother() async throws {
    let stuck = try write("a.png")
    let healthy = try write("b.png")
    let held = await HeldDrive(reads, device: Self.slow)

    let (applet, first) = pane()
    first.replace(with: source(stuck, on: Self.slow), startDirectory: folder.path)
    await expectEventually("the first waits") { self.reads.waiting == 1 }

    let second = applet.addTab(
      opening: SourceFile(healthy), startDirectory: folder.path, for: nil)
    let tab = try XCTUnwrap(applet.tabs.first { $0.id == second })
    await expectEventually("\(tab.phase)") { tab.phase == .showing }

    XCTAssertNotEqual(first.phase, .showing)

    await held.release()
    await expectEventually("\(first.phase)") { first.phase == .showing }
  }

  /// Catches a prefetch that takes the place a file somebody opens would need, when other opens hold
  /// the rest, and one that holds up the image that is opened.
  func testAPrefetchNeverTakesTheLastPlaceOfADrive() async throws {
    let first = try write("a.png")
    try write("b.png")
    let held = await HeldDrive(
      reads, device: device(of: first), places: DriveReads.placesPerDrive - 1)

    let (_, tab) = pane()
    try tab.replaceSource(with: folder, startDirectory: folder.path)

    await expectEventually("\(tab.phase) waiting \(reads.waiting) held \(reads.held)") {
      tab.phase == .showing && self.reads.waiting == 1
    }
    XCTAssertEqual(reads.held, DriveReads.placesPerDrive - 1)

    await held.release()
  }

  /// Catches a step that throws away the copy its prefetch has under way and copies the image again.
  func testAStepWaitsForTheCopyThatItsPrefetchHasStarted() async throws {
    let copies = HeldCopies(holding: "b.png")
    let tab = try await openedWithACopyOfTheNextHeld(copies)

    tab.step(.next)
    await expectEventually("the step is under way") { tab.loadingName == "b.png" }

    copies.release()

    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && tab.committedName == "b.png"
    }
    XCTAssertEqual(copies.started(of: "b.png"), 1)
    XCTAssertEqual(tab.openFile?.isLocalCopy, true)
  }

  /// Catches a copy that a step took over and that runs on after the step was taken back.
  func testAStepTakenBackStopsTheCopyItWaitsFor() async throws {
    let copies = HeldCopies(holding: "b.png")
    let tab = try await openedWithACopyOfTheNextHeld(copies)

    tab.step(.next)
    await expectEventually("the step is under way") { tab.loadingName == "b.png" }
    tab.step(.previous)

    // The cancel reaches the copy from the step's own task, which has yet to run.
    for _ in 0..<50 { await Task.yield() }
    copies.release()

    await expectEventually("the copy ends") { copies.ended(of: "b.png") >= 1 }
    XCTAssertEqual(copies.cancelled(of: "b.png"), 1)
    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && tab.committedName == "a.png"
    }
  }

  /// Catches a step that says nothing of the copy it took over and that failed.
  func testAStepSaysWhyTheCopyItWaitedForFailed() async throws {
    let copies = HeldCopies(holding: "b.png", failing: .failed(EIO))
    let tab = try await openedWithACopyOfTheNextHeld(copies)

    tab.step(.next)
    await expectEventually("the step is under way") { tab.loadingName == "b.png" }

    copies.release()

    let text = LocalCopyError.failed(EIO).message(for: "\u{201C}b.png\u{201D}")
    await expectEventually("\(tab.phase) \(tab.content.noticeText ?? "")") {
      tab.content.noticeText == text
    }
    XCTAssertNil(tab.loadingName)
    XCTAssertEqual(tab.committedName, "a.png")
    XCTAssertEqual(copies.started(of: "b.png"), 1)
  }

  /// Catches an image of another drive that does not open because there is no room for its copy.
  func testWithNoRoomForACopyTheImageStillOpens() async throws {
    let file = try write("a.png")
    let (_, tab) = pane()

    tab.copyImage = { try $0.localCopy(held: $1, freeSpace: { _ in 0 }, isCancelled: $2) }
    try tab.replaceSource(with: file, startDirectory: folder.path)

    await expectEventually("\(tab.phase) \(tab.content.messageText)") {
      tab.phase == .showing && tab.committedName == "a.png" && self.reads.held == 0
    }
    XCTAssertEqual(tab.openFile?.isLocalCopy, false)
  }

  /// Catches a dropped prefetch whose copy goes on reading its drive and filling the disk.
  func testADroppedPrefetchStopsItsCopy() async throws {
    let copies = HeldCopies(holding: "b.png")
    let tab = try await openedWithACopyOfTheNextHeld(copies)

    tab.dropPrefetched()
    copies.release()

    await expectEventually("the copy ends") { copies.ended(of: "b.png") == 1 }
    XCTAssertEqual(copies.cancelled(of: "b.png"), 1)
  }

  private func openedWithACopyOfTheNextHeld(_ copies: HeldCopies) async throws -> ImageTab {
    try write("a.png")
    try write("b.png")

    let (_, tab) = pane()
    tab.copyImage = { try copies.copy($0, held: $1, isCancelled: $2) }
    try tab.replaceSource(with: folder, startDirectory: folder.path)

    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && copies.started(of: "b.png") == 1
    }

    return tab
  }

  /// A mount table with a share that holds the files of `device`, mounted where no path of a test
  /// leads, as a folder behind a link is.
  private func shareReads(of device: UInt64) -> DriveReads {
    let share = MountedVolume(
      mountPoint: Data("/Volumes/share".utf8), source: Data("server:/share".utf8),
      fileSystemType: "nfs", identifier: device << 32, isLocal: false)

    return DriveReads(volumes: { [share] })
  }

  /// Catches opening words that name no drive for a file that a link leads to another drive.
  func testTheOpeningWordsNameADriveThatTheLookupReachesLater() async throws {
    let file = try write("a.png")
    let reads = LateDriveName().reads()
    let held = await HeldDrive(reads, device: device(of: file))
    let (_, tab) = pane(reads: reads)

    try tab.replaceSource(with: file, startDirectory: folder.path)

    await expectEventually("\(tab.content.messageText)") {
      tab.content.messageText == "Opening \u{201C}a.png\u{201D} on \u{201C}share\u{201D}\u{2026}"
    }

    await held.release()
    await expectEventually("\(tab.phase)") { tab.phase == .showing && reads.held == 0 }
  }

  /// Catches a status bar that names no drive while the copy of a step is stuck in a folder that was
  /// reached through a link.
  func testTheStatusBarNamesTheDriveOfAStuckStepInALinkedFolder() async throws {
    let reads = shareReads(of: device(of: try write("a.png")))
    try write("b.png")
    let copies = HeldCopies(holding: "b.png")
    let (applet, tab) = pane(reads: reads)

    tab.copyImage = { try copies.copy($0, held: $1, isCancelled: $2) }
    try tab.replaceSource(with: folder, startDirectory: folder.path)
    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && copies.started(of: "b.png") == 1
    }

    tab.openingSleep = { _ in }
    tab.step(.next)

    let named = "Opening b.png on \u{201C}share\u{201D}"
    await expectEventually("\(applet.segments.compactMap(\.text))") {
      applet.segments.contains { $0.text == named }
    }

    copies.release()
    await expectEventually("\(tab.phase)") {
      tab.committedName == "b.png" && reads.held == 0
    }
  }

  /// Catches a copy that fails because its drive stopped answering and names no drive.
  func testACopyThatItsDriveStoppedAnsweringNamesTheDrive() async throws {
    let file = try write("a.png")
    let reads = shareReads(of: device(of: file))
    let (_, tab) = pane(reads: reads)

    tab.copyImage = { _, _, _ in
      throw FileReadError.access(.posix(ETIMEDOUT, path: file.path))
    }
    try tab.replaceSource(with: file, startDirectory: folder.path)

    await expectEventually("\(tab.content.messageText)") {
      tab.content.messageText
        == "\u{201C}a.png\u{201D} could not be read: the drive \u{201C}share\u{201D} is not answering."
    }
    await expectEventually("every place") { reads.held == 0 }
  }

  /// Catches an image sent from elsewhere that the decoder gets from its own drive.
  func testAnImageSentToAPaneThatShowsOneIsCopiedInItsTurn() async throws {
    let first = try write("a.png")
    let tab = try await opened()
    let elsewhere = folder.appendingPathComponent("sent", isDirectory: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let sent = try ImageFixtures.write(ImageFixtures.png(), named: "c.png", in: elsewhere)
    let held = await HeldDrive(reads, device: device(of: first))

    let load = tab.beginAsideLoad(of: sent, startDirectory: elsewhere.path)

    await expectEventually("the sent image waits") { self.reads.waiting == 1 }
    XCTAssertEqual(tab.committedName, "a.png")

    await held.release()
    try await load.value

    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && tab.committedName == "c.png"
    }
    XCTAssertEqual(tab.openFile?.isLocalCopy, true)
  }

  /// Catches a slide that waits on in its drive's line after the slideshow was stopped.
  func testAStoppedSlideLeavesTheLine() async throws {
    let first = try write("a.png")
    try write("b.png")
    let sleeper = ManualSleeper()
    let tab = try await opened(sleeper: sleeper)
    let held = await HeldDrive(reads, device: device(of: first))

    tab.togglePlayback()
    await expectEventually("the slideshow waits") { sleeper.waitingCount == 1 }
    sleeper.tick()
    await expectEventually("the slide waits") { self.reads.waiting == 1 }

    tab.togglePlayback()

    await expectEventually("the line is empty") { self.reads.waiting == 0 }
    XCTAssertEqual(tab.listing.current?.name, "a.png")
    XCTAssertNil(tab.loadingName)
    XCTAssertEqual(tab.phase, .showing)

    await held.release()
    XCTAssertEqual(tab.committedName, "a.png")
  }

  /// Catches a step that was taken back, whose read stays in the line.
  func testAStepThatIsNoLongerWantedLeavesTheLine() async throws {
    let first = try write("a.png")
    try write("b.png")
    let tab = try await opened()
    let held = await HeldDrive(reads, device: device(of: first))

    tab.step(.next)
    await expectEventually("the step waits") { self.reads.waiting == 1 }
    tab.step(.previous)

    await expectEventually("the line is empty") { self.reads.waiting == 0 }
    XCTAssertEqual(tab.phase, .showing)

    await held.release()
    await expectEventually("\(tab.phase)") {
      tab.phase == .showing && tab.committedName == "a.png"
    }
  }

  /// Catches a file over the limit that is copied, and one refused in the wrong words.
  func testAnImageLargerThanTheDecoderMapsIsRefusedBeforeItIsCopied() async throws {
    let file = try write("a.png")
    XCTAssertEqual(truncate(file.path, off_t(OpenedImageFile.maxBytes + 1)), 0)

    let (_, tab) = pane()
    try tab.replaceSource(with: file, startDirectory: folder.path)

    await expectEventually("\(tab.phase)") {
      guard case .problem(let message) = tab.phase else { return false }

      return message.text == "\u{201C}a.png\u{201D} is larger than the decoder will map."
    }
  }
}

/// Copies of images that wait, for one name, until `release`. It counts what each name's copies
/// did.
private final class HeldCopies: Sendable {
  private struct Counts {
    var started: [String: Int] = [:]
    var ended: [String: Int] = [:]
    var cancelled: [String: Int] = [:]
  }

  private let name: String
  private let failure: LocalCopyError?
  private let gate = DispatchSemaphore(value: 0)
  private let counts = Mutex(Counts())

  init(holding name: String, failing failure: LocalCopyError? = nil) {
    self.name = name
    self.failure = failure
  }

  func copy(
    _ file: OpenedImageFile, held: LocalCopy.Held, isCancelled: () -> Bool
  ) throws -> OpenedImageFile {
    counts.withLock { $0.started[file.name, default: 0] += 1 }

    defer { counts.withLock { $0.ended[file.name, default: 0] += 1 } }

    if file.name == name {
      gate.wait()
      gate.signal()

      if isCancelled() {
        counts.withLock { $0.cancelled[file.name, default: 0] += 1 }
        throw CancellationError()
      }

      if let failure { throw failure }
    }

    return try file.localCopy(held: held, isCancelled: isCancelled)
  }

  func release() { gate.signal() }

  func started(of name: String) -> Int { counts.withLock { $0.started[name] ?? 0 } }

  func ended(of name: String) -> Int { counts.withLock { $0.ended[name] ?? 0 } }

  func cancelled(of name: String) -> Int { counts.withLock { $0.cancelled[name] ?? 0 } }
}
