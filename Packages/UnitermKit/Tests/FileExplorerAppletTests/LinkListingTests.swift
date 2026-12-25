import AppKit
import LookupPool
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// A drive that holds the answers about some paths back until the test lets them go, as a share that
/// stopped answering does.
private final class Drive: Sendable {
  private let state = Mutex<(asked: [String], stuck: Bool)>(([], true))
  private let released = DispatchSemaphore(value: 0)

  var asked: [String] { state.withLock { $0.asked } }

  /// Every path under `/s` that ends in `folder` leads to a folder, and any other to a file.
  var info: FakeInfo {
    { [self] path, _ in
      let parks = state.withLock { state in
        state.asked.append(path)

        return state.stuck && path.hasPrefix("/s/")
      }

      if parks { _ = released.wait(timeout: .now() + 10) }

      return .success(FakeLookups.found(path, path.hasSuffix("folder") ? .folder : .regularFile))
    }
  }

  func stick() {
    state.withLock { $0.stuck = true }

    // What an earlier release left over would let the next question straight through.
    while released.wait(timeout: .now()) == .success {}
  }

  func release() {
    state.withLock { $0.stuck = false }

    for _ in 0..<16 { released.signal() }
  }
}

/// Work that waits until the test runs it, away from the main thread.
private final class HeldWork: Sendable {
  private let state = Mutex<(held: [@Sendable () -> Void], passes: Bool)>(([], false))
  private let arrived = XCTestExpectation(description: "some placing was asked for")

  init() { arrived.assertForOverFulfill = false }

  var placing: FolderPlacing {
    { [self] work in
      let passes = state.withLock { state in
        if !state.passes { state.held.append(work) }

        return state.passes
      }

      if passes { DispatchQueue.global().async(execute: work) }
      arrived.fulfill()
    }
  }

  /// Returns once some work has arrived, and fails the test when none does.
  func wait() async {
    let waited = await XCTWaiter().fulfillment(of: [arrived], timeout: 5)

    XCTAssertEqual(waited, .completed, "nothing was placed off the main thread")
  }

  /// Runs what is held, and whatever arrives from now on as it arrives.
  func run() {
    let held = state.withLock { state in
      state.passes = true
      defer { state.held = [] }

      return state.held
    }

    for work in held { DispatchQueue.global().async(execute: work) }
  }
}

/// The real pool, with what was asked of it kept.
private final class RecordedLooking: FolderLooking {
  private let pool: LookupPool
  private let asked = Mutex<[Lookup]>([])

  init(_ pool: LookupPool) { self.pool = pool }

  func makeFolderWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle {
    pool.makeFolderWatch(deliver: deliver)
  }

  func settle() { pool.settle() }

  /// The bytes of each path that an `info` lookup asked about.
  var infoPaths: [[UInt8]] {
    asked.withLock { asked in
      asked.compactMap { if case .info(let path, _) = $0 { [UInt8](path.bytes) } else { nil } }
    }
  }

  func look(
    up lookup: Lookup, for asker: LookupAsker, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket {
    asked.withLock { $0.append(lookup) }

    return pool.look(up: lookup, for: asker, priority: priority, deliver: deliver)
  }

  func volume(of path: LookupPath) -> MountedVolume? { pool.volume(of: path) }
}

/// Links, which a listing shows at once and takes the kind of when their drive answers, and folders
/// that could not be checked.
@MainActor
final class LinkListingTests: XCTestCase {
  private let entries: [FolderEntry] = [
    .file("apple"),
    FolderEntry(link: "to-file", modified: 0, ownSize: 7),
    FolderEntry(link: "to-folder", modified: 0, ownSize: 7),
    .folder("zeta"),
  ]

  private var panes: [ExplorerPane] = []

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func pane(_ lister: FolderLister, held: Bool = false) -> ExplorerPane {
    let pane = ExplorerPane("/s", lister: lister, held: held)
    panes.append(pane)

    return pane
  }

  private func listing(
    _ drive: Drive, of rows: [FolderEntry]? = nil,
    placing: @escaping FolderPlacing = FolderLister.placeInBackground
  ) -> FolderLister {
    let rows = rows ?? entries

    return FolderLister(
      read: { path, _, report in
        report(.opened(realPath: path))
        report(.entries(rows))
        return 0
      }, info: drive.info, placing: placing)
  }

  private func wait(_ pane: ExplorerPane, until done: @escaping () -> Bool) async {
    let reached = expectation(description: "the pane reached the state")
    reached.assertForOverFulfill = false

    let onChange = pane.tab.onChange
    pane.tab.onChange = { [weak tab = pane.tab] old in
      onChange?(old)

      if tab != nil, done() { reached.fulfill() }
    }

    if done() { reached.fulfill() }

    await fulfillment(of: [reached], timeout: 10)
  }

  /// Catches a listing that waits for what its links lead to, a link that keeps its kind and place
  /// once its drive answered, and a pick that is lost when its row moves.
  func testRowsShowAtOnceAndALinkTakesItsKindAndPlaceWhenItsDriveAnswers() async {
    let drive = Drive()
    defer { drive.release() }

    let pane = pane(listing(drive))
    await pane.open()

    XCTAssertEqual(pane.names, ["zeta", "apple", "to-file", "to-folder"])
    XCTAssertEqual(pane.view.listing.entries.map(\.kind), [.folder, .file, .link, .link])
    pane.pick("to-folder")

    drive.release()
    await wait(pane) { pane.view.listing.entries.allSatisfy { $0.kind != .link } }

    XCTAssertEqual(pane.names, ["to-folder", "zeta", "apple", "to-file"])
    XCTAssertEqual(pane.view.listing.entries.map(\.size), [nil, nil, 1, 7])
    XCTAssertEqual(pane.picked, ["to-folder"])
  }

  /// Catches a refresh that turns every link back into an unknown one while its drive is asked
  /// again.
  func testARefreshKeepsWhatALinkIsKnownToLeadTo() async {
    let drive = Drive()
    drive.release()

    let pane = pane(listing(drive))
    await pane.open()
    await wait(pane) { pane.view.listing.entries.allSatisfy { $0.kind != .link } }
    let asked = drive.asked.count

    pane.applet.focus()
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["to-folder", "zeta", "apple", "to-file"])
    XCTAssertGreaterThan(drive.asked.count, asked, "the refresh did not ask again")
  }

  /// Catches a link that still shows what it led to before it was pointed elsewhere, while its
  /// drive does not answer, and an unchanged link that turns back into an unknown one.
  func testALinkPointedElsewhereShowsAsALinkUntilItsDriveAnswers() async {
    let drive = Drive()
    drive.release()

    let rows = Mutex(entries)
    let lister = FolderLister(
      read: { path, _, report in
        report(.opened(realPath: path))
        report(.entries(rows.withLock { $0 }))
        return 0
      }, info: drive.info)
    let pane = pane(lister)
    await pane.open()
    await wait(pane) { pane.view.listing.entries.allSatisfy { $0.kind != .link } }

    drive.stick()
    defer { drive.release() }
    rows.withLock { $0[2] = FolderEntry(link: "to-folder", modified: 1, ownSize: 7) }
    pane.applet.focus()
    await pane.applet.settle()

    let kinds = Dictionary(
      uniqueKeysWithValues: pane.view.listing.entries.map { ($0.name, $0.kind) })
    XCTAssertEqual(kinds["to-folder"], .link)
    XCTAssertEqual(kinds["to-file"], .file)
  }

  /// Catches the rows of a large folder sorted and merged on the main thread each time links answer.
  func testAnAnswerMovesItsRowOnlyOnceItsPlacingHasRunOffTheMainThread() async {
    let drive = Drive()
    defer { drive.release() }

    let work = HeldWork()
    let pane = pane(listing(drive, placing: work.placing))
    await pane.open()

    drive.release()
    await work.wait()
    XCTAssertEqual(pane.names, ["zeta", "apple", "to-file", "to-folder"])

    work.run()
    await wait(pane) { pane.view.listing.entries.allSatisfy { $0.kind != .link } }

    XCTAssertEqual(pane.names, ["to-folder", "zeta", "apple", "to-file"])
  }

  /// Catches rows placed from an older listing put over the listing that replaced it, or over
  /// another folder's.
  func testPlacingThatFinishesAfterItsRowsWereReplacedIsNotShown() async {
    for move in [false, true] {
      let drive = Drive()
      defer { drive.release() }

      let rows = Mutex(entries)
      let work = HeldWork()
      let lister = FolderLister(
        read: { path, _, report in
          report(.opened(realPath: path))
          report(.entries(path == "/t" ? [.file("elsewhere")] : rows.withLock { $0 }))
          return 0
        }, info: drive.info, placing: work.placing)
      let pane = pane(lister)
      await pane.open()
      drive.release()
      await work.wait()

      let expected: [String]

      if move {
        expected = ["elsewhere"]
        pane.tab.go(to: "/t")
      } else {
        expected = ["to-folder", "zeta", "apple", "new", "to-file"]
        rows.withLock { $0.insert(.file("new"), at: 1) }
        pane.tab.reload()
      }

      await wait(pane) { pane.names == expected }
      work.run()
      await pane.applet.settle()

      XCTAssertEqual(pane.names, expected, move ? "after a move" : "after a refresh")
    }
  }

  /// Catches a name that is not valid UTF-8 looked up by its repaired text, which names no file or
  /// another one.
  func testALinkWhoseNameIsNotTextIsLookedUpByItsBytes() async {
    let name: [UInt8] = [0x61, 0xFF]
    let looking = RecordedLooking(
      LookupPool.fake(
        FakeLookups(list: { path, _, report in
          report(.opened(realPath: path))
          report(
            .entries([
              LookupEntry(name: Data(name), kind: .link, details: nil, contentType: nil)
            ]))
          return 0
        })))
    let lister = FolderLister(looking: looking)
    let kinds = lister.makeLinks {}
    var shown: [FolderEntry] = []

    for await snapshot in lister.list("/s", links: kinds).snapshots { shown = snapshot.entries }

    lister.settle()
    XCTAssertEqual(shown.map(\.nameBytes), [name])
    XCTAssertEqual(looking.infoPaths, [Array("/s/".utf8) + name])
  }

  /// Catches a link opened as a file while it may lead to a folder, and a press that does nothing
  /// with no word why.
  func testALinkThatHasNotAnsweredIsNotOpenedAndSaysWhy() async throws {
    let drive = Drive()
    defer { drive.release() }

    let pane = pane(listing(drive))
    await pane.open()
    pane.pick("to-folder")

    try await pane.pressReturn()

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertTrue(pane.host.openedFiles.isEmpty)
    XCTAssertEqual(
      pane.view.status.stringValue,
      "Not opened, since it is not yet known where the link leads: to-folder")
  }

  /// Catches a new pane sent home by a folder that could not be checked, a message with no way to
  /// try again, and a try that does not list.
  func testAFolderThatCannotBeCheckedStaysAndOffersAnotherTry() async throws {
    let answers = Mutex(false)
    let lister = FolderLister(
      read: { path, _, report in
        report(.opened(realPath: path))
        report(.entries([.file("back")]))
        return 0
      },
      info: { path, _ in
        answers.withLock { $0 }
          ? .success(FakeLookups.folder(path)) : .failure(.posix(EIO))
      })
    let pane = pane(lister, held: true)

    await pane.open()

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(
      pane.view.message.stringValue,
      "\u{201C}/s\u{201D} could not be checked. The drive is not answering.")
    XCTAssertFalse(pane.view.problemRetry.isHidden)
    XCTAssertEqual(pane.view.problemRetry.title, "Try Again")
    XCTAssertTrue(pane.view.listing.isHidden)

    answers.withLock { $0 = true }
    pane.view.problemRetry.performClick(nil)
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["back"])
    XCTAssertTrue(pane.view.message.isHidden)
    XCTAssertTrue(pane.view.problemRetry.isHidden)
  }

  /// Catches a try offered for a folder that is gone, which a second look would not bring back.
  func testAFolderThatCannotBeFoundOffersNoTry() async {
    let pane = pane(FakeFolders([:]).lister)

    await pane.open()

    XCTAssertFalse(pane.view.message.isHidden)
    XCTAssertTrue(pane.view.problemRetry.isHidden)
  }

  /// Catches rows shown twice, or a list that shrinks to a few rows and grows again, when a helper
  /// dies part way and the folder is read again.
  func testAListingReadAgainAfterACrashShowsEachRowOnce() async {
    let reads = Mutex(0)
    let lister = FolderLister(
      read: { path, _, report in
        let read = reads.withLock {
          $0 += 1
          return $0
        }

        report(.opened(realPath: path))
        report(.entries([.file("a"), .file("b")]))

        if read == 1 {
          report(.crash)
          return 0
        }

        report(.entries([.file("c")]))
        return 0
      })
    let pane = pane(lister)

    await pane.open()

    XCTAssertEqual(reads.withLock { $0 }, 2)
    XCTAssertEqual(pane.names, ["a", "b", "c"])
  }
}
