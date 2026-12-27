import Darwin
import LookupWire
import XCTest

@testable import LookupServing

/// The watch of one name in its folder, on the real file system. No test waits on time: what a
/// change raised has arrived once a source that was changed after it has been told.
final class LookupNameWatchTests: XCTestCase {
  private var folder = ""

  override func setUpWithError() throws {
    folder = try scratchFolder(self)
    XCTAssertEqual(mkdir(folder + "/watched", 0o700), 0)
    XCTAssertEqual(mkdir(folder + "/elsewhere", 0o700), 0)
  }

  private func path(_ name: String) throws -> LookupPath {
    try XCTUnwrap(LookupPath(folder + "/" + name))
  }

  private func write(_ name: String, _ text: String) throws {
    writeInPlace(folder + "/" + name, text)
  }

  /// A watch that is armed, and what it reports.
  private func watch(_ name: String, calls: SystemLookups = SystemLookups()) throws
    -> (NameWatcher, Reports)
  {
    let reports = Reports()
    let watcher = NameWatcher(
      try path(name), calls: calls, retire: { $0() }, report: reports.add)
    addTeardownBlock { watcher.stop() }
    XCTAssertNil(watcher.arm(), name)

    return (watcher, reports)
  }

  /// How many reports came, once what the changes so far raised has arrived and been handled. One
  /// change can raise more than one.
  private func heard(_ watcher: NameWatcher, _ reports: Reports) throws -> Int {
    waitForEvents(in: folder)
    watcher.settle()

    return reports.all.count
  }

  /// Catches a name that is missing at the start refused, and one that comes, goes, and comes back
  /// unseen.
  func testAMissingNameIsSeenToAppearGoAndComeBack() throws {
    let (watcher, reports) = try watch("watched/a")

    try write("watched/a", "one")
    XCTAssertTrue(reports.wait(for: 1))

    var count = try heard(watcher, reports)
    XCTAssertEqual(unlink(folder + "/watched/a"), 0)
    XCTAssertTrue(reports.wait(for: count + 1))

    count = try heard(watcher, reports)
    try write("watched/a", "two")
    XCTAssertTrue(reports.wait(for: count + 1))
  }

  /// Catches a write in place missed, and a watch that stays on the old file after another is
  /// renamed over it, so the next write is missed.
  func testAWriteAndAReplacementAreSeenAndSoIsTheNextWrite() throws {
    try write("watched/a", "one")
    let (watcher, reports) = try watch("watched/a")

    try write("watched/a", "one, longer")
    XCTAssertTrue(reports.wait(for: 1))

    var count = try heard(watcher, reports)
    try write("watched/new", "two")
    XCTAssertEqual(rename(folder + "/watched/new", folder + "/watched/a"), 0)
    XCTAssertTrue(reports.wait(for: count + 1))

    count = try heard(watcher, reports)
    try write("watched/a", "two, longer")
    XCTAssertTrue(reports.wait(for: count + 1))
  }

  /// Catches a change of permissions alone missed, also one that takes the right to read the file
  /// away and one that gives it back, and a lock or unlock of it.
  func testAChangeOfModeOrFlagsAloneIsSeen() throws {
    try write("watched/a", "one")
    let (watcher, reports) = try watch("watched/a")

    for mode: mode_t in [0o400, 0, 0o600] {
      let count = try heard(watcher, reports)
      XCTAssertEqual(chmod(folder + "/watched/a", mode), 0)
      XCTAssertTrue(reports.wait(for: count + 1), "\(mode)")
    }

    for flags in [UInt32(UF_IMMUTABLE), 0] {
      let count = try heard(watcher, reports)
      XCTAssertEqual(chflags(folder + "/watched/a", flags), 0)
      XCTAssertTrue(reports.wait(for: count + 1), "\(flags)")
    }
  }

  /// Catches a file that could not be opened left unwatched, so that it stays unreadable to a
  /// viewer after it is unlocked, and looks that come without a growing wait or go on after they
  /// are not needed.
  func testAFileThatMayNotBeOpenedIsLookedAtUntilItCanBe() throws {
    try write("watched/a", "one")
    XCTAssertEqual(chmod(folder + "/watched/a", 0), 0)

    let timer = Timer()
    var calls = SystemLookups()
    calls.later = timer.later
    let (watcher, reports) = try watch("watched/a", calls: calls)

    for _ in 0..<5 {
      XCTAssertTrue(timer.fire())
      watcher.settle()
    }

    XCTAssertEqual(reports.all, [])
    XCTAssertEqual(
      timer.waits,
      [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5), .seconds(5)])

    XCTAssertEqual(chmod(folder + "/watched/a", 0o600), 0)
    XCTAssertTrue(timer.fire())
    XCTAssertTrue(reports.wait(for: 1))
    XCTAssertEqual(try heard(watcher, reports), 1)
    XCTAssertFalse(timer.fire(), "a held file is still looked at")

    try write("watched/a", "one, longer")
    XCTAssertTrue(reports.wait(for: 2))
  }

  /// Catches a folder that can be searched and not listed refused, which leaves a file that can be
  /// read followed by nothing.
  func testAFolderThatMayNotBeListedIsStillWatched() throws {
    try write("watched/a", "one")
    try write("watched/new", "two")
    XCTAssertEqual(chmod(folder + "/watched", 0o311), 0)
    let watched = folder + "/watched"
    addTeardownBlock { chmod(watched, 0o700) }

    let (watcher, reports) = try watch("watched/a")

    XCTAssertEqual(rename(folder + "/watched/new", folder + "/watched/a"), 0)
    XCTAssertTrue(reports.wait(for: 1))

    let count = try heard(watcher, reports)
    XCTAssertEqual(unlink(folder + "/watched/a"), 0)
    XCTAssertTrue(reports.wait(for: count + 1))
  }

  /// Catches the wait a helper really uses never ending.
  func testAHelpersOwnWaitRunsWhatFollowsIt() {
    let ran = DispatchSemaphore(value: 0)

    SystemLookups().later(.zero, DispatchQueue(label: "uniterm.test.wait")) { ran.signal() }

    XCTAssertEqual(ran.wait(timeout: .now() + 30), .success)
  }

  /// Catches a file that may be opened again, with nothing else about it changed, not told.
  func testAFileThatBecomesOpenableUnchangedIsTold() throws {
    try write("watched/a", "one")

    let refusal = Refusal()
    let timer = Timer()
    var calls = SystemLookups()
    calls.openWatched = refusal.open
    calls.later = timer.later
    refusal.code = EPERM

    let (watcher, reports) = try watch("watched/a", calls: calls)

    refusal.code = 0
    XCTAssertTrue(timer.fire())
    watcher.settle()

    XCTAssertEqual(reports.all, [.changed])
  }

  /// Catches a neighbor's change told to the caller, or an attribute that says nothing of the
  /// file.
  func testNeighborsAndExtendedAttributesAreNotTold() throws {
    try write("watched/a", "one")

    let looks = Looks()
    var calls = SystemLookups()
    calls.status = looks.status
    let (watcher, reports) = try watch("watched/a", calls: calls)

    for change in [
      { try self.write("watched/b", "x") },
      { XCTAssertEqual(rename(self.folder + "/watched/b", self.folder + "/watched/c"), 0) },
      { XCTAssertEqual(unlink(self.folder + "/watched/c"), 0) },
      { XCTAssertEqual(setxattr(self.folder + "/watched/a", "user.note", "x", 1, 0, 0), 0) },
    ] {
      let before = looks.count
      try change()
      XCTAssertTrue(looks.wait(for: before + 1))
    }

    XCTAssertEqual(try heard(watcher, reports), 0)
  }

  /// Catches a link at the name followed, so what it leads to is told of, and a link pointed
  /// elsewhere that is missed.
  func testALinkIsWatchedAsItself() throws {
    try write("elsewhere/target", "one")
    XCTAssertEqual(symlink(folder + "/elsewhere/target", folder + "/watched/link"), 0)

    let (watcher, reports) = try watch("watched/link")
    let (_, target) = try watch("elsewhere/target")

    try write("elsewhere/target", "one, longer")
    XCTAssertTrue(target.wait(for: 1))
    XCTAssertEqual(try heard(watcher, reports), 0)

    XCTAssertEqual(symlink(folder + "/elsewhere/other", folder + "/watched/next"), 0)
    XCTAssertEqual(rename(folder + "/watched/next", folder + "/watched/link"), 0)
    XCTAssertTrue(reports.wait(for: 1))
  }

  /// Catches a folder's contents told to whoever watches its name, and its mode not told.
  func testAFolderAtTheNameTellsOfItselfAndNotOfItsContents() throws {
    XCTAssertEqual(mkdir(folder + "/watched/sub", 0o700), 0)

    let (watcher, reports) = try watch("watched/sub")
    let (_, inside) = try watch("watched/sub/file")

    try write("watched/sub/file", "x")
    XCTAssertTrue(inside.wait(for: 1))

    // A change beside the folder has the watch look at it again, and its size has changed.
    try write("watched/beside", "x")
    XCTAssertEqual(try heard(watcher, reports), 0)

    XCTAssertEqual(chmod(folder + "/watched/sub", 0o500), 0)
    XCTAssertTrue(reports.wait(for: 1))
    XCTAssertEqual(chmod(folder + "/watched/sub", 0o700), 0)
  }

  /// Catches a folder that is removed or renamed away without a word, or still watched.
  func testAFolderThatGoesEndsTheWatch() throws {
    for removes in [true, false] {
      XCTAssertEqual(mkdir(folder + "/gone", 0o700), 0)
      let (_, reports) = try watch("gone/a")

      if removes {
        XCTAssertEqual(rmdir(folder + "/gone"), 0)
      } else {
        XCTAssertEqual(rename(folder + "/gone", folder + "/moved"), 0)
      }

      XCTAssertTrue(reports.wait(for: 1))
      XCTAssertEqual(reports.all, [.lost], "\(removes)")

      if !removes { XCTAssertEqual(rmdir(folder + "/moved"), 0) }
    }
  }

  /// Catches a watch that stays with a folder that another has taken the place of.
  func testAFolderPutInPlaceOfTheWatchedOneIsWatched() throws {
    try write("watched/a", "one")
    try write("elsewhere/a", "another")

    let (watcher, reports) = try watch("watched/a")

    XCTAssertEqual(
      renamex_np(folder + "/watched", folder + "/elsewhere", UInt32(RENAME_SWAP)), 0)
    XCTAssertTrue(reports.wait(for: 1))

    let count = try heard(watcher, reports)
    try write("watched/a", "another, longer")
    XCTAssertTrue(reports.wait(for: count + 1))
    XCTAssertEqual(reports.all.filter { $0 == .lost }, [])
  }

  /// Catches an event that arrives while the watch is set up and is dropped: a write that the
  /// caller's read may have missed, and a folder that left, which would be held for good.
  func testAnEventThatArrivesDuringTheSetupIsHandled() throws {
    for (change, expected) in [("write", LookupNameEvent.changed), ("rename", .lost)] {
      XCTAssertEqual(mkdir(folder + "/early", 0o700), 0)
      try write("early/a", "one")

      let reports = Reports()
      let folder = folder
      var calls = SystemLookups()
      calls.beforeReady = {
        if change == "write" {
          writeInPlace(folder + "/early/a", "one, longer")
        } else {
          XCTAssertEqual(rename(folder + "/early", folder + "/left"), 0)
        }

        // What the change raised has arrived once a later change has been told.
        waitForEvents(in: folder)
      }

      let watcher = NameWatcher(
        try path("early/a"), calls: calls, retire: { $0() }, report: reports.add)
      addTeardownBlock { watcher.stop() }
      XCTAssertNil(watcher.arm(), change)

      // Nothing has waited for an event since, so what the setup buffered is all there is.
      XCTAssertEqual(reports.all.last, expected, change)

      watcher.stop()
      try FileManager.default.removeItem(atPath: folder + (change == "write" ? "/early" : "/left"))
    }
  }

  /// Catches a path with no folder to hold taken on, or answered as if it were there.
  func testAPathThatCannotBeWatchedIsRefused() throws {
    XCTAssertEqual(symlink(folder + "/watched", folder + "/alias"), 0)

    for (name, code) in [("missing/a", ENOENT), ("alias/a", ELOOP)] {
      let watch = SystemLookups().nameWatch(try path(name), retire: { $0() }, report: { _ in })
      XCTAssertEqual(watch.arm(), .posix(code), name)
    }

    for text in ["/", "/a/.."] {
      let path = try XCTUnwrap(LookupPath(text))
      let watch = SystemLookups().nameWatch(path, retire: { $0() }, report: { _ in })
      XCTAssertEqual(watch.arm(), .posix(EINVAL), text)
    }
  }

  /// Catches a shortage of descriptors that leaves a watch that says it runs and misses writes, and
  /// a file that may not be opened refused.
  func testAShortageOfDescriptorsFailsTheWatch() throws {
    try write("watched/a", "one")

    let refusal = Refusal()
    var calls = SystemLookups()
    calls.openWatched = refusal.open

    refusal.code = EMFILE
    let refused = calls.nameWatch(try path("watched/a"), retire: { $0() }, report: { _ in })
    XCTAssertEqual(refused.arm(), .posix(EMFILE))

    refusal.code = EACCES
    _ = try watch("watched/a", calls: calls)

    refusal.code = 0
    let (watcher, reports) = try watch("watched/a", calls: calls)

    refusal.code = EMFILE
    try write("watched/new", "two")
    XCTAssertEqual(rename(folder + "/watched/new", folder + "/watched/a"), 0)
    XCTAssertTrue(reports.wait(for: 1))
    XCTAssertEqual(try heard(watcher, reports), 1)
    XCTAssertEqual(reports.all, [.lost])
  }

  /// Catches a descriptor left open, or closed anywhere but where the closes go.
  func testEveryDescriptorIsClosedWhereTheClosesGo() throws {
    try write("watched/a", "one")

    let closes = Counter()
    let retired = Counter()
    var calls = SystemLookups()
    calls.closeWatched = { descriptor in
      XCTAssertEqual(Darwin.close(descriptor), 0)
      closes.add()
    }

    let reports = Reports()
    let watch = calls.nameWatch(
      try path("watched/a"),
      retire: { close in
        retired.add()
        close()
      }, report: reports.add)

    XCTAssertNil(watch.arm())

    try write("watched/new", "two")
    XCTAssertEqual(rename(folder + "/watched/new", folder + "/watched/a"), 0)
    XCTAssertTrue(reports.wait(for: 1))
    XCTAssertTrue(closes.wait(for: 1), "the replaced file was not closed")

    watch.stop()
    XCTAssertTrue(closes.wait(for: 3))
    XCTAssertEqual(retired.count, closes.count)
  }

  /// Catches a close or a look that hangs holding back another watch, or the stop of its own.
  func testAWatchStuckInACallHoldsBackNoOther() throws {
    try write("watched/a", "one")
    try write("watched/b", "one")

    for sticks in ["close", "look"] {
      let release = DispatchSemaphore(value: 0)
      let stuck = DispatchSemaphore(value: 0)
      let armed = Counter()
      var calls = SystemLookups()

      if sticks == "close" {
        calls.closeWatched = { descriptor in
          stuck.signal()
          release.wait()
          release.signal()
          _ = Darwin.close(descriptor)
        }
      } else {
        calls.status = { descriptor, name, found, flags in
          if armed.count > 0 {
            stuck.signal()
            release.wait()
            release.signal()
          }

          return fstatat(descriptor, name, found, flags)
        }
      }

      defer { release.signal() }

      // A close that hangs holds the thread it runs on, which is not the watch's.
      let closing = DispatchQueue(label: "uniterm.test.closing", attributes: .concurrent)
      let held = calls.nameWatch(
        try path("watched/a"), retire: { close in closing.async(execute: close) },
        report: { _ in })
      XCTAssertNil(held.arm())
      armed.add()

      let (_, reports) = try watch("watched/b")

      if sticks == "close" {
        held.stop()
      } else {
        try write("watched/a", "one, longer")
      }

      XCTAssertEqual(stuck.wait(timeout: .now() + 30), .success, sticks)
      try write("watched/b", "one, longer \(sticks)")
      XCTAssertTrue(reports.wait(for: 1), sticks)
      held.stop()
    }
  }

  /// Catches a look at a name that something is mounted on, which would ask the mounted server.
  func testAMountPointIsNotLookedAt() throws {
    let looks = Looks()
    var calls = SystemLookups()
    let mounted = MountedVolume(
      mountPoint: Data((folder + "/watched/share").utf8), source: Data("server:/x".utf8),
      fileSystemType: "nfs", identifier: 9, isLocal: false)
    calls.status = looks.status
    calls.mounts = { [mounted] }

    _ = try watch("watched/share", calls: calls)

    XCTAssertEqual(looks.count, 0)
  }
}

/// In place, so a watch of the file sees the write itself.
private func writeInPlace(_ file: String, _ text: String) {
  let descriptor = open(file, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
  XCTAssertGreaterThanOrEqual(descriptor, 0)
  defer { close(descriptor) }

  let bytes = Array(text.utf8)
  XCTAssertEqual(Darwin.write(descriptor, bytes, bytes.count), bytes.count)
}

/// Returns once a change made now has been told, which is after those made before it.
private func waitForEvents(in folder: String) {
  let file = folder + "/sentinel"
  let descriptor = open(file, O_WRONLY | O_CREAT, 0o600)
  XCTAssertGreaterThanOrEqual(descriptor, 0)
  defer { close(descriptor) }

  let registered = DispatchSemaphore(value: 0)
  let told = DispatchSemaphore(value: 0)
  let source = DispatchSource.makeFileSystemObjectSource(
    fileDescriptor: descriptor, eventMask: .write,
    queue: DispatchQueue(label: "uniterm.test.sentinel", qos: .userInitiated))
  source.setRegistrationHandler { registered.signal() }
  source.setEventHandler { told.signal() }
  source.activate()
  defer { source.cancel() }

  XCTAssertEqual(registered.wait(timeout: .now() + 30), .success)
  XCTAssertEqual(Darwin.write(descriptor, "x", 1), 1)
  XCTAssertEqual(told.wait(timeout: .now() + 30), .success)
}

/// A count that a test can wait for.
private final class Counter: @unchecked Sendable {
  private let condition = NSCondition()
  private var value = 0

  var count: Int {
    condition.lock()
    defer { condition.unlock() }

    return value
  }

  func add() {
    condition.lock()
    defer { condition.unlock() }

    value += 1
    condition.broadcast()
  }

  func wait(for target: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }

    let deadline = Date(timeIntervalSinceNow: 30)

    while value < target {
      if !condition.wait(until: deadline) { return false }
    }

    return true
  }
}

private final class Reports: Sendable {
  private let counter = Counter()
  private let events = Events()

  var all: [LookupNameEvent] { events.all }

  func add(_ event: LookupNameEvent) {
    events.add(event)
    counter.add()
  }

  func wait(for target: Int) -> Bool {
    counter.wait(for: target)
  }
}

private final class Events: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [LookupNameEvent] = []

  var all: [LookupNameEvent] { lock.withLock { events } }

  func add(_ event: LookupNameEvent) {
    lock.withLock { events.append(event) }
  }
}

/// Counts the looks at watched names.
private final class Looks: Sendable {
  private let counter = Counter()

  var count: Int { counter.count }

  func wait(for target: Int) -> Bool {
    counter.wait(for: target)
  }

  var status: @Sendable (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<stat>, Int32) -> Int32 {
    { [counter] descriptor, name, found, flags in
      let result = fstatat(descriptor, name, found, flags)
      counter.add()

      return result
    }
  }
}

/// Holds the waits of a watch, which a test ends itself.
private final class Timer: @unchecked Sendable {
  private let lock = NSLock()
  private var pending: [(DispatchQueue, @Sendable () -> Void)] = []
  private var asked: [Duration] = []

  var waits: [Duration] { lock.withLock { asked } }

  var later: @Sendable (Duration, DispatchQueue, @escaping @Sendable () -> Void) -> Void {
    { delay, queue, work in
      self.lock.withLock {
        self.asked.append(delay)
        self.pending.append((queue, work))
      }
    }
  }

  /// Ends the oldest wait. False when there is none.
  func fire() -> Bool {
    let next = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }

    guard let (queue, work) = next else { return false }

    queue.async(execute: work)

    return true
  }
}

private final class Refusal: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Int32 = 0

  var code: Int32 {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }

  var open: @Sendable (Int32, UnsafePointer<CChar>, Int32) -> Int32 {
    { folder, name, flags in
      let code = self.code

      guard code == 0 else {
        errno = code

        return -1
      }

      return openat(folder, name, flags)
    }
  }
}
