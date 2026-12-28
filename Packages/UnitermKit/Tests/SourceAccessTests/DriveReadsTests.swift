import Darwin
import Foundation
import LookupWire
import SourceTestSupport
import Synchronization
import XCTest

@testable import SourceAccess

/// A body held on its thread until a test lets it go, as a read of a drive that does not answer is.
private final class Gate: Sendable {
  private struct State {
    var entered = 0
    var running = 0
    var peak = 0
    var cancelled = 0
  }

  private let state = Mutex(State())
  private let semaphore = DispatchSemaphore(value: 0)

  var entered: Int { state.withLock { $0.entered } }
  var running: Int { state.withLock { $0.running } }
  var peak: Int { state.withLock { $0.peak } }

  /// How many bodies were told, by the time they were let go, that their caller was gone.
  var cancelled: Int { state.withLock { $0.cancelled } }

  func hold(_ turn: ReadTurn) {
    state.withLock { state in
      state.entered += 1
      state.running += 1
      state.peak = max(state.peak, state.running)
    }

    semaphore.wait()
    semaphore.signal()

    state.withLock { state in
      state.running -= 1

      if turn.isCancelled { state.cancelled += 1 }
    }
  }

  /// Lets every body through, those held now and those that come later.
  func open() { semaphore.signal() }
}

/// Says which thread let it go.
private final class Probe: Sendable {
  private let freed: @Sendable (String) -> Void

  init(_ freed: @escaping @Sendable (String) -> Void) { self.freed = freed }

  deinit { freed(String(cString: __dispatch_queue_get_label(nil))) }
}

/// A value that several threads read and change.
private final class Box<Value: Sendable>: Sendable {
  private let held: Mutex<Value>

  init(_ value: Value) { held = Mutex(value) }

  var value: Value { held.withLock { $0 } }

  @discardableResult
  func change<Result: Sendable>(_ change: (inout Value) -> Result) -> Result {
    held.withLock { change(&$0) }
  }
}

/// A mount table that a test changes, with no server behind any of it.
private final class Table: Sendable {
  private let volumes: Mutex<[MountedVolume]>

  init() {
    volumes = Mutex([
      Self.volume("/", identifier: 1 << 32 | 17, local: true),
      Self.volume("/Volumes/a", identifier: 100 << 32 | 25),
      Self.volume("/Volumes/b", identifier: 200 << 32 | 25),
    ])
  }

  var value: [MountedVolume] { volumes.withLock { $0 } }

  func mountAgain(_ path: String, identifier: UInt64) {
    volumes.withLock { volumes in
      volumes.removeAll { $0.mountPoint == Data(path.utf8) }
      volumes.append(Self.volume(path, identifier: identifier))
    }
  }

  private static func volume(_ path: String, identifier: UInt64, local: Bool = false)
    -> MountedVolume
  {
    MountedVolume(
      mountPoint: Data(path.utf8), source: Data("server:\(path)".utf8),
      fileSystemType: local ? "apfs" : "nfs", identifier: identifier, isLocal: local)
  }
}

/// The limit on reads for each drive. Every body that blocks does so at a gate that teardown opens,
/// and every test ends with no place held and no read waiting.
@MainActor
final class DriveReadsTests: XCTestCase {
  private static let driveA: UInt64 = 100
  private static let driveB: UInt64 = 200

  private let table = Table()
  private lazy var reads = DriveReads(volumes: { [table] in table.value })

  private var gates: [Gate] = []
  private var tasks: [Task<Void, any Error>] = []
  private var inode: UInt64 = 0

  override func tearDown() async throws {
    for gate in gates { gate.open() }

    for task in tasks { _ = await task.result }

    await settle("every place given back") { self.reads.held == 0 && self.reads.waiting == 0 }
    gates = []
    tasks = []
  }

  /// What a read of a file on `device` says when a system call in it fails with `code`.
  private func failure(_ code: Int32, on device: UInt64) async throws -> String? {
    try await reads.run(onDriveOf: FileIdentity(device: device, inode: 1), as: .view) { _ in
      SourceAccessError.posix(code, path: "/x/c.png").errorDescription
    }
  }

  /// Catches a read that fails because its drive stopped answering and names no drive, and one that
  /// names a drive for a failure of another kind.
  func testAReadThatItsDriveStoppedAnsweringNamesTheDrive() async throws {
    for code in [ETIMEDOUT, EIO, ESTALE, EHOSTDOWN] {
      let said = try await failure(code, on: Self.driveA)

      XCTAssertEqual(
        said,
        "\u{201C}c.png\u{201D} could not be read: the drive \u{201C}a\u{201D} is not answering.")
    }

    for (code, device) in [(EISDIR, Self.driveA), (ETIMEDOUT, 900)] {
      let said = try await failure(code, on: device)

      XCTAssertEqual(
        said,
        "\u{201C}c.png\u{201D} could not be read: \(String(cString: strerror(code))).")
    }
  }

  /// Catches a path that a link leads to another drive, which the words of its read under way name
  /// no drive for.
  func testAReadUnderWayTellsTheDriveOfItsPath() async throws {
    let source = try source(on: Self.driveA)
    let path = source.url.path
    let stuck = gate()

    XCTAssertNil(reads.driveName(of: path))

    let read = run { try await self.reads.read(source, as: .view) { _, turn in stuck.hold(turn) } }

    await settle("the body") { stuck.entered == 1 }
    XCTAssertEqual(reads.driveName(of: path), "\u{201C}a\u{201D}")

    stuck.open()
    _ = await read.result
    XCTAssertNil(reads.driveName(of: path))
  }

  /// Catches a drive told by its path or its server's name rather than by what Finder calls it, and
  /// a name made up for the startup disk or a drive that is not mounted.
  func testADriveIsNamedByItsMountPoint() {
    XCTAssertEqual(reads.driveName(of: "/Volumes/a/b/c.png"), "\u{201C}a\u{201D}")
    XCTAssertEqual(
      reads.openingText(of: "/Volumes/b/c.png"),
      "Opening \u{201C}c.png\u{201D} on \u{201C}b\u{201D}\u{2026}")
    XCTAssertNil(reads.driveName(of: "/Users/x/c.png"))
    XCTAssertNil(reads.driveName(of: "not/absolute"))
    XCTAssertEqual(reads.openingText(of: "/Users/x/c.png"), "Opening\u{2026}")
    XCTAssertEqual(reads.openingText(of: nil), "Opening\u{2026}")
  }

  /// Catches a prefetch that takes the place a file somebody opens would need, whatever holds the
  /// others.
  func testAPrefetchNeverTakesTheLastPlace() async throws {
    let held = (0..<3).map { _ in gate() }

    for gate in held { try start(on: Self.driveA, at: gate) }

    await settle("three bodies") { self.reads.held == 3 }

    let prefetched = gate()
    try start(on: Self.driveA, at: prefetched, as: .prefetch)

    await settle("the prefetch in line") { self.reads.waiting == 1 || prefetched.entered == 1 }
    XCTAssertEqual(prefetched.entered, 0)

    let opened = gate()
    try start(on: Self.driveA, at: opened)

    await settle("the open has the last place") { opened.entered == 1 }
    XCTAssertEqual(prefetched.entered, 0)
  }

  /// Catches a link into a share that names no drive, and a share's name said for a lookup that is
  /// stuck on the startup disk.
  func testTheDriveThatALookupWaitsOnIsNamedBeforeWhatThePathSays() {
    reads.askLookups { path in
      switch path {
      case "/Users/x/link/c.png": .named("share")
      case "/Volumes/a/c.png": .unnamed
      default: nil
      }
    }

    XCTAssertEqual(reads.driveName(of: "/Users/x/link/c.png"), "\u{201C}share\u{201D}")
    XCTAssertNil(reads.driveName(of: "/Volumes/a/c.png"))
    XCTAssertEqual(reads.driveName(of: "/Volumes/a/d.png"), "\u{201C}a\u{201D}")
  }

  /// Catches a server's name long enough to fill the pane.
  func testALongDriveNameLosesItsMiddle() {
    let long = String(repeating: "a", count: 100) + String(repeating: "z", count: 100)
    let volume = MountedVolume(
      mountPoint: Data("/Volumes/\(long)".utf8), source: Data("server:/long".utf8),
      fileSystemType: "nfs", identifier: 9, isLocal: false)
    let reads = DriveReads(volumes: { [volume] })

    XCTAssertEqual(
      reads.driveName(of: "/Volumes/\(long)/c.png"),
      "\u{201C}" + String(repeating: "a", count: 20) + "\u{2026}"
        + String(repeating: "z", count: 19) + "\u{201D}")
  }

  /// Catches one limit for the whole app, under which a dead drive holds back every file.
  func testFourStuckReadsOnOneDriveHoldBackNoOtherDrive() async throws {
    let stuck = gate()

    for _ in 0..<4 { try start(on: Self.driveA, at: stuck) }

    await settle("four bodies on A") { stuck.entered == 4 }

    let healthy = gate()
    healthy.open()
    try start(on: Self.driveB, at: healthy)

    await settle("the read of B") { healthy.entered == 1 }
    XCTAssertEqual(stuck.running, 4)
  }

  /// Catches a fifth thread on a drive, and a closed tab whose read stays in the line.
  func testAFifthReadWaitsAndCancellingItEmptiesTheLine() async throws {
    let stuck = gate()

    for _ in 0..<4 { try start(on: Self.driveA, at: stuck) }

    await settle("four bodies") { stuck.entered == 4 }

    let fifth = try start(on: Self.driveA, at: stuck)

    await settle("the fifth in line") { self.reads.waiting == 1 }

    fifth.cancel()

    await assertCancelled(fifth)
    XCTAssertEqual(reads.waiting, 0)
    XCTAssertEqual(reads.held, 4)

    stuck.open()
    await settle("the places back") { self.reads.held == 0 }
    XCTAssertEqual(stuck.entered, 4)
  }

  /// Catches a closed tab that waits for its stuck read, and one that frees the place of a thread
  /// that is still in the kernel.
  func testCancellingARunningReadAnswersAtOnceAndKeepsItsPlace() async throws {
    let stuck = gate()
    let read = try start(on: Self.driveA, at: stuck)

    await settle("the body") { stuck.entered == 1 }
    read.cancel()

    await assertCancelled(read)
    XCTAssertEqual(stuck.running, 1)
    XCTAssertEqual(reads.held, 1)

    stuck.open()
    await settle("the place back") { self.reads.held == 0 }
    XCTAssertEqual(stuck.cancelled, 1, "the body was not told to stop")
  }

  /// Catches a place freed by closing a tab, through which reopening it passes the limit.
  func testClosingAndReopeningNeverPassesTheLimit() async throws {
    let stuck = gate()

    for round in 0..<20 {
      let read = try start(on: Self.driveA, at: stuck)

      await settle("round \(round)") { stuck.entered == min(round + 1, 4) && self.reads.held > 0 }

      if round >= 4 { await settle("round \(round) in line") { self.reads.waiting == 1 } }

      read.cancel()
      await assertCancelled(read)
    }

    XCTAssertEqual(stuck.peak, 4)
    XCTAssertEqual(stuck.entered, 4)
    XCTAssertEqual(reads.held, 4)
  }

  /// Catches a line in the order of asking alone, which leaves the tab in view behind hidden ones,
  /// and a save behind a tab.
  func testAFreePlaceGoesToTheSaveThenTheSelectedTabThenTheOldest() async throws {
    let held = (0..<4).map { _ in gate() }

    for gate in held { try start(on: Self.driveA, at: gate) }

    await settle("four bodies") { self.reads.held == 4 && held.allSatisfy { $0.entered == 1 } }

    let order = Box<[String]>([])
    let selected = Box(false)

    let asked: [(String, ReadKind)] = [
      ("older", .view), ("newer", .view), ("selected", .view), ("save", .beforeSave),
    ]

    for (number, (name, kind)) in asked.enumerated() {
      let source = try source(on: Self.driveA)

      run {
        try await self.reads.read(
          source, as: kind, isSelected: { name == "selected" && selected.value }
        ) {
          _, _ in order.change { $0.append(name) }
        }
      }

      await settle("\(name) in line") { self.reads.waiting == number + 1 }
    }

    // Asked when a place comes free, not when the read joined the line.
    selected.change { $0 = true }
    held[0].open()

    await settle("all four ran") { order.value.count == 4 }
    XCTAssertEqual(order.value, ["save", "selected", "older", "newer"])
  }

  /// Catches three long table loads, a prefetch, or a renewal that takes the place a file someone
  /// opens needs.
  func testLoadsAndWorkAheadNeverTakeTheLastPlace() async throws {
    let stuck = gate()

    for kind in [ReadKind.tableLoad, .prefetch, .renewal] {
      try start(on: Self.driveA, at: stuck, as: kind)
    }

    await settle("three bodies") { stuck.entered == 3 }

    for kind in [ReadKind.tableLoad, .resumedTableLoad, .prefetch, .renewal] {
      try start(on: Self.driveA, at: stuck, as: kind)
    }

    await settle("four in line") { self.reads.waiting == 4 }

    let view = gate()
    try start(on: Self.driveA, at: view, as: .view)

    await settle("the fourth place") { view.entered == 1 }
    XCTAssertEqual(stuck.entered, 3)
    XCTAssertEqual(reads.waiting, 4)
  }

  /// Catches stopped loads that all come back at once when memory is free again.
  func testOnlyOneStoppedLoadComesBackAtATimeOnADrive() async throws {
    let first = gate()
    let second = gate()

    try start(on: Self.driveA, at: first, as: .resumedTableLoad)
    await settle("the first") { first.entered == 1 }

    try start(on: Self.driveA, at: second, as: .resumedTableLoad)
    await settle("the second in line") { self.reads.waiting == 1 }

    let other = gate()
    try start(on: Self.driveB, at: other, as: .resumedTableLoad)
    await settle("another drive's") { other.entered == 1 }
    XCTAssertEqual(second.entered, 0)

    first.open()
    await settle("the second") { second.entered == 1 }
  }

  /// Catches places kept by the path or the source, under which a share that was mounted again
  /// still waits for the reads stuck on the old mount.
  ///
  /// A mount's device number is the high half of its identifier, and each NFS mount takes a new one.
  /// An attached disk image took its old number back. Such a mount has its old identifier, so it
  /// shares the places of reads still stuck on it, and waits for them.
  func testAShareMountedAgainHasFreePlaces() async throws {
    let stuck = gate()

    for _ in 0..<4 { try start(on: Self.driveA, at: stuck) }

    await settle("four bodies") { stuck.entered == 4 }

    let again = Self.driveA + 1
    table.mountAgain("/Volumes/a", identifier: again << 32 | 25)

    let fresh = gate()
    fresh.open()
    try start(on: again, at: fresh)

    await settle("the read of the new mount") { fresh.entered == 1 }
  }

  /// Catches a file that changed drive while it waited and is read under the old drive's limit,
  /// past the limit of the drive that holds it.
  func testAFileOnAnotherDriveByItsSecondLookWaitsInThatLine() async throws {
    let stuck = gate()

    for _ in 0..<4 { try start(on: Self.driveB, at: stuck) }

    await settle("four bodies on B") { stuck.entered == 4 }

    let files = try [file(on: Self.driveA), file(on: Self.driveB)]
    let looks = Box(0)
    // No room to keep the first look's file, so the read looks again.
    let source = SourceFile(URL(fileURLWithPath: "/dev/null"), budget: CheckedFileBudget(limit: 0))
    {
      _ in
      files[
        min(
          looks.change {
            $0 += 1
            return $0
          }, 2) - 1]
    }
    let seen = Box<UInt64?>(nil)

    run {
      try await self.reads.read(source, as: .view) { file, _ in
        seen.change { $0 = file.identity.device }
      }
    }

    await settle("the read in B's line") { self.reads.waiting == 1 }
    XCTAssertEqual(looks.value, 2)
    XCTAssertEqual(reads.held, 4, "a place on A is still held")

    stuck.open()
    await settle("the read") { seen.value != nil }
    XCTAssertEqual(seen.value, Self.driveB)
  }

  /// Catches a place that a cancelled second look never gives back, and a withdrawn lookup taken
  /// for a drive that does not answer. The first look and the one made with the place held.
  func testCancellingALookEndsAsCancelledAndGivesThePlaceBack() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("file.txt", "four")

    for call in [1, 2] {
      let lookup = LookupGate()
      // No room to keep the first look's file, so the read looks again.
      let source = SourceFile(
        file, rereading: .withdrawing(at: lookup, call: call),
        budget: CheckedFileBudget(limit: 0))
      let read = run { try await self.reads.read(source, as: .view) { _, _ in } }

      let held = await reached(lookup)
      XCTAssertTrue(held)
      XCTAssertEqual(reads.held, call - 1)

      read.cancel()
      await assertCancelled(read)
      await settle("no place held") { self.reads.held == 0 }
      XCTAssertFalse(source.isUnanswered, "look \(call)")
    }
  }

  /// Catches what a cancelled read made being let go on the main thread, where unmapping a file of
  /// a dead drive would freeze the app.
  func testALateResultIsLetGoOnThePlacesThread() async throws {
    let stuck = gate()
    let freed = Box<String?>(nil)
    let source = try source(on: Self.driveA)
    let read = run {
      _ = try await self.reads.read(source, as: .view) { _, turn in
        stuck.hold(turn)

        return Probe { label in freed.change { $0 = label } }
      }
    }

    await settle("the body") { stuck.entered == 1 }
    read.cancel()
    await assertCancelled(read)

    stuck.open()
    await settle("the place back") { self.reads.held == 0 }
    XCTAssertEqual(freed.value, "uniterm.drive-read", "let go late, or on another thread")
  }

  /// Catches work ahead of need, or a load that was stopped, that passes a file somebody opened
  /// because it asked first or says it is selected.
  func testWorkAheadNeverOutranksAView() async throws {
    let held = (0..<4).map { _ in gate() }

    for gate in held { try start(on: Self.driveA, at: gate) }

    await settle("four bodies") { held.allSatisfy { $0.entered == 1 } }

    let order = Box<[String]>([])
    let asked: [(String, ReadKind, Bool)] = [
      ("prefetch", .prefetch, true), ("renewal", .renewal, true),
      ("resumed", .resumedTableLoad, true), ("view", .view, false),
    ]

    for (number, (name, kind, isSelected)) in asked.enumerated() {
      let source = try source(on: Self.driveA)

      run {
        try await self.reads.read(source, as: kind, isSelected: { isSelected }) { _, _ in
          order.change { $0.append(name) }
        }
      }

      await settle("\(name) in line") { self.reads.waiting == number + 1 }
    }

    held[0].open()

    // The prefetch takes no last place, so it waits until a second one is free.
    await settle("all but the prefetch ran") { order.value.count == 3 }
    XCTAssertEqual(order.value, ["view", "renewal", "resumed"])

    held[1].open()

    await settle("the prefetch ran") { order.value.count == 4 }
    XCTAssertEqual(order.value.last, "prefetch")
  }

  /// Catches a read that runs on Swift's shared threads, on the global queue, or on the main thread.
  func testABodyRunsOnAThreadOfItsDrivesOwn() async throws {
    let source = try source(on: Self.driveA)
    let label = try await reads.read(source, as: .view) { _, _ in
      (String(cString: __dispatch_queue_get_label(nil)), Thread.isMainThread)
    }

    XCTAssertEqual(label.0, "uniterm.drive-read")
    XCTAssertFalse(label.1)
  }

  /// Catches a place kept by a read that failed.
  func testAReadThatThrowsGivesItsPlaceBack() async throws {
    let source = try source(on: Self.driveA)

    do {
      try await reads.read(source, as: .view) { _, _ in throw CocoaError(.fileReadUnknown) }
      XCTFail("the body's error did not come back")
    } catch {
      XCTAssertEqual((error as? CocoaError)?.code, .fileReadUnknown)
    }

    XCTAssertEqual(reads.held, 0)
  }

  /// Catches a read that goes on to the path when there is no checked file to read.
  func testWithNoCheckedFileNoBodyRuns() async throws {
    let url = URL(fileURLWithPath: "/dev/null")
    let failing = SourceFile(url) { _ in throw SourceUncheckedError(file: url, reason: "Away.") }

    for (source, reason) in [(SourceFile(url), nil), (failing, "Away.")] {
      do {
        try await reads.read(source, as: .view) { _, _ in XCTFail("a body ran") }
        XCTFail("the read did not fail")
      } catch {
        let unchecked = try XCTUnwrap(error as? SourceUncheckedError)

        if let reason { XCTAssertEqual(unchecked.reason, reason) }
      }

      XCTAssertEqual(reads.held, 0)
    }
  }

  /// Catches the reason a source has no file being replaced by one that says nothing.
  func testASourceThatKnowsWhyItHasNoFileSaysSo() async throws {
    let url = URL(fileURLWithPath: "/nowhere/file.txt")
    let why = SourceAccessError.missing(path: url.path)
    let refusing = SourceFile(url) { _ in throw SourceNoFile(why: why) }

    for source in [refusing, SourceFile(url, without: why)] {
      do {
        try await reads.read(source, as: .view) { _, _ in XCTFail("a body ran") }
        XCTFail("the read did not fail")
      } catch {
        XCTAssertEqual(error as? SourceAccessError, why)
      }

      XCTAssertEqual(reads.held, 0)
    }

    // A viewer that reads by the path is told to, as before.
    let taken = try await SourceFile(url) { _ in throw SourceNoFile(why: why) }.take()
    XCTAssertNil(taken)
  }

  /// Catches a walk that opens its own files and takes no place on its folder's drive.
  func testARunByIdentityTakesAPlaceOfThatDrive() async throws {
    let stuck = gate()

    for _ in 0..<4 { try start(on: Self.driveA, at: stuck) }

    await settle("four bodies") { stuck.entered == 4 }

    let walk = run {
      try await self.reads.run(
        onDriveOf: FileIdentity(device: Self.driveA, inode: 9), as: .view
      ) { _ in }
    }

    await settle("the walk in line") { self.reads.waiting == 1 }

    stuck.open()
    try await walk.value
  }

  /// Catches a viewer that says it waits where it does not, never says so, names the drive by
  /// anything but the mount table, or keeps saying so once the wait is over.
  func testAReadThatMustWaitIsToldTheDriveAndToldWhenTheWaitIsOver() async throws {
    let waits = Box<[String]>([])
    let over = Box(0)
    let told: DriveWaiting = { drive in
      waits.change { $0.append(drive) }

      return { over.change { $0 += 1 } }
    }

    let free = try source(on: Self.driveB)
    try await reads.read(free, as: .view, waiting: told) { _, _ in }
    XCTAssertEqual(waits.value, [], "a read with a free place was told that it waits")

    let stuck = gate()

    for _ in 0..<4 { try start(on: Self.driveA, at: stuck) }

    await settle("four bodies") { stuck.entered == 4 }

    let cancelledSource = try source(on: Self.driveA)
    let cancelled = run {
      try await self.reads.read(cancelledSource, as: .view, waiting: told) { _, _ in }
    }
    let grantedSource = try source(on: Self.driveA)
    run { try await self.reads.read(grantedSource, as: .view, waiting: told) { _, _ in } }

    await settle("both told") { waits.value.count == 2 }
    XCTAssertEqual(waits.value, ["\u{201C}a\u{201D}", "\u{201C}a\u{201D}"])
    XCTAssertEqual(over.value, 0)

    cancelled.cancel()
    await assertCancelled(cancelled)
    await settle("the cancelled wait over") { over.value == 1 }

    stuck.open()
    await settle("the granted wait over") { over.value == 2 }
  }

  /// Catches a place given up before the caller has finished with what was read, through which more
  /// reads of the drive pile up behind a busy decoder, and one kept by a caller that left.
  func testThePlaceStaysUntilTheStepAfterTheBodyHasEnded() async throws {
    let source = try source(on: Self.driveA)
    let entered = Box(false)

    let read = run {
      try await self.reads.read(source, as: .view) { _, _ in
      } then: { _ in
        entered.change { $0 = true }
        try await Task.sleep(for: .seconds(3600))
      }
    }

    await settle("the step after the body") { entered.value }
    XCTAssertEqual(reads.held, 1)

    read.cancel()
    _ = await read.result
    await settle("the place back") { self.reads.held == 0 }
  }

  /// Catches a reader that leaves a file of another drive to a process that maps it.
  func testABodyIsToldWhetherItsFileIsOnTheStartupDisk() async throws {
    let startup = try await reads.run(onDriveOf: FileIdentity(device: 1, inode: 1), as: .view) {
      $0.isOnStartupDisk
    }
    let other = try await reads.run(
      onDriveOf: FileIdentity(device: Self.driveA, inode: 1), as: .view
    ) { $0.isOnStartupDisk }

    XCTAssertTrue(startup)
    XCTAssertFalse(other)
  }

  /// Catches a passed file whose drive is found with a call that asks the drive, or that is put in
  /// another drive's line.
  func testAnOpenFileWaitsInTheLineOfTheDriveItsPathIsOn() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("passed.txt", "x")
    let descriptor = Darwin.open(file.path, O_RDONLY)
    defer { Darwin.close(descriptor) }

    // The mount table of a test says that the file's folder is a volume of its own.
    let resolved = try XCTUnwrap(DescriptorPath.read(descriptor))
    table.mountAgain((resolved as NSString).deletingLastPathComponent, identifier: 300 << 32 | 25)

    let stuck = gate()

    for _ in 0..<4 { try start(on: 300, at: stuck) }

    await settle("four bodies") { stuck.entered == 4 }

    run { try await self.reads.run(onDriveOfOpen: descriptor, as: .view) { _ in } }

    await settle("the passed file in line") { self.reads.waiting == 1 }
  }

  /// Catches a viewer that says other files are being read where every place is held by a read that
  /// is done with the drive and waits for something else, such as a turn to decode.
  func testNoWaitIsSaidWhileNoPlaceReadsTheDrive() async throws {
    let told = Box(0)
    let over = Box(0)
    let waiting: DriveWaiting = { _ in
      told.change { $0 += 1 }

      return { over.change { $0 += 1 } }
    }
    let stuck = gate()
    let parked = Box(0)
    let decoding = Box(true)
    var holders: [Task<Void, any Error>] = []
    addTeardownBlock { decoding.change { $0 = false } }

    for _ in 0..<4 {
      let source = try source(on: Self.driveA)

      holders.append(
        run {
          try await self.reads.read(source, as: .view) { _, turn in
            stuck.hold(turn)
          } then: { _ in
            parked.change { $0 += 1 }

            while decoding.value { try await Task.sleep(for: .milliseconds(5)) }
          }
        })
    }

    await settle("four bodies") { stuck.entered == 4 }

    let lateSource = try source(on: Self.driveA)
    let late = run {
      try await self.reads.read(lateSource, as: .view, waiting: waiting) { _, _ in }
    }

    await settle("told while the drive is read") { told.value == 1 }

    stuck.open()
    await settle("all done with the drive") { parked.value == 4 }
    XCTAssertEqual(over.value, 1, "the words stayed with no file of the drive being read")

    let lastSource = try source(on: Self.driveA)
    let last = run {
      try await self.reads.read(lastSource, as: .view, waiting: waiting) { _, _ in }
    }

    await settle("both in line") { self.reads.waiting == 2 }
    XCTAssertEqual(told.value, 1, "a wait was said with no file of the drive being read")

    decoding.change { $0 = false }
    try await late.value
    try await last.value

    for holder in holders { try await holder.value }

    XCTAssertEqual(over.value, told.value)
  }

  // MARK: Fixtures

  private func gate() -> Gate {
    let gate = Gate()
    gates.append(gate)

    return gate
  }

  private func file(on device: UInt64) throws -> CheckedFile {
    let descriptor = Darwin.open("/dev/null", O_RDONLY)

    try XCTSkipIf(descriptor < 0)
    inode += 1

    return CheckedFile(
      file: LookupFile(descriptor: descriptor, device: device),
      identity: FileIdentity(device: device, inode: inode))
  }

  private func source(on device: UInt64) throws -> SourceFile {
    SourceFile(URL(fileURLWithPath: "/dev/null"), checked: try file(on: device))
  }

  @discardableResult
  private func run(_ work: @escaping @MainActor () async throws -> Void) -> Task<Void, any Error> {
    let task = Task { try await work() }
    tasks.append(task)

    return task
  }

  @discardableResult
  private func start(on device: UInt64, at gate: Gate, as kind: ReadKind = .view) throws -> Task<
    Void, any Error
  > {
    let source = try source(on: device)

    return run { try await self.reads.read(source, as: kind) { _, turn in gate.hold(turn) } }
  }

  private func assertCancelled(
    _ task: Task<Void, any Error>, file: StaticString = #filePath, line: UInt = #line
  ) async {
    // A read that does not answer would hang the test, so its gate's state is what fails first.
    let answered = Box(false)
    let watch = Task {
      _ = await task.result
      answered.change { $0 = true }
    }

    await settle("an answer", file: file, line: line) { answered.value }

    guard answered.value else { return }

    await watch.value

    switch await task.result {
    case .success: XCTFail("the read was not cancelled", file: file, line: line)
    case .failure(let error):
      XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
    }
  }

  /// Yields until `condition` holds, and fails the test past a deadline.
  private func settle(
    _ what: String, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = ContinuousClock.now + .seconds(10)

    while !condition() {
      guard ContinuousClock.now < deadline else {
        return XCTFail("timed out waiting for \(what)", file: file, line: line)
      }

      await Task.yield()
    }
  }
}

/// Which drive a file's device number names.
final class LookupDriveKeyTests: XCTestCase {
  /// Catches a match of `st_dev` with the mount table that does not hold on this Mac, under which
  /// files of the startup disk would be drives of their own.
  func testFilesOfTheStartupDiskAreOnTheStartupDisk() throws {
    let volumes = try XCTUnwrap(MountTable.read())

    for path in ["/", "/usr/bin/true", NSHomeDirectory(), NSTemporaryDirectory()] {
      let identity = try XCTUnwrap(FileIdentity.at(path: path), path)

      XCTAssertEqual(
        LookupDriveKey.holding(device: identity.device, in: volumes), .startupDisk, path)
    }
  }

  /// Catches a device with no mount, as after a forced unmount, that shares another drive's places.
  func testADeviceWithNoMountIsADriveOfItsOwn() throws {
    let volumes = try XCTUnwrap(MountTable.read())
    let gone = LookupDriveKey.holding(device: 0x7fff_fff0, in: volumes)

    XCTAssertNotEqual(gone, .startupDisk)
    XCTAssertNotEqual(gone, LookupDriveKey.holding(device: 0x7fff_fff1, in: volumes))
  }
}
