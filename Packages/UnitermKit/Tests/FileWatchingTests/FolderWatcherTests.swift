import CoreServices
import FileWatching
import FileWatchingTestSupport
import Foundation
import Synchronization
import XCTest

/// Counts what a watcher reports.
private final class Reports: Sendable {
  private let count = Mutex(0)

  var total: Int { count.withLock { $0 } }

  var onChange: @Sendable () -> Void {
    { [self] in count.withLock { $0 += 1 } }
  }
}

/// Which events of a watched folder ask for a listing, how a burst of them is merged, and when the
/// stream under a watch starts and ends. Events are fed by hand, on a hand-advanced clock, except
/// where a test names a real folder.
final class FolderWatcherTests: XCTestCase {
  private let streams = FakeFolderStreams()
  private let reports = Reports()

  private func watcher(on folder: String = "/w/f") -> FolderWatcher {
    let watcher = FolderWatcher(streams.watching, onChange: reports.onChange)
    watcher.arm(folder)

    return watcher
  }

  /// Catches a change deeper than the folder that lists it, and one on the folder or a direct child
  /// that does not. Also catches events FSEvents dropped, or a scan it asks for, being ignored.
  func testOnlyTheFolderAndItsDirectChildrenAreReported() {
    let file = kFSEventStreamEventFlagItemModified
    let scan = kFSEventStreamEventFlagMustScanSubDirs

    let cases: [(String, Int, Int, String)] = [
      ("/w/f", file, 1, "the folder"),
      ("/w/f/", scan, 1, "the folder, with a slash"),
      ("/w/f/a", file, 1, "a child"),
      ("/w/f/sub", kFSEventStreamEventFlagItemCreated, 1, "a child folder"),
      ("/w/f/sub/a", file, 0, "a grandchild"),
      ("/w/f/sub/deeper/a", file, 0, "a great-grandchild"),
      ("/w/f/sub/deeper", scan, 0, "a scan deeper down"),
      ("/w/f/sub/deeper", scan | kFSEventStreamEventFlagUserDropped, 1, "dropped in the app"),
      ("/w/f/sub/deeper", scan | kFSEventStreamEventFlagKernelDropped, 1, "dropped in the kernel"),
      ("/w", scan, 1, "a scan of an ancestor"),
      ("/", scan, 1, "a scan of the root"),
      ("/w/fa", file, 1, "a path that is not under the folder"),
      ("/w/f", kFSEventStreamEventFlagRootChanged, 1, "the root changed"),
      ("/w/f/a", kFSEventStreamEventFlagHistoryDone, 0, "history done"),
      ("/w/f", kFSEventStreamEventFlagEventIdsWrapped, 0, "identifiers wrapped"),
    ]

    let watcher = watcher()

    for (path, flags, expected, name) in cases {
      let before = reports.total

      streams.deliver(to: "/w/f", [(path, flags)])
      streams.clock.advance(by: FolderWatcher.ceiling)

      XCTAssertEqual(reports.total - before, expected, name)
    }

    watcher.stop()
  }

  /// Catches the root folder's own path leaving nothing to tell a child from a grandchild by.
  func testTheRootFolderTellsItsChildrenFromWhatIsDeeper() {
    let watcher = watcher(on: "/")

    streams.deliver(to: "/", [("/a/b", kFSEventStreamEventFlagItemModified)])
    streams.clock.advance(by: FolderWatcher.ceiling)
    XCTAssertEqual(reports.total, 0)

    streams.deliver(to: "/", [("/a", kFSEventStreamEventFlagItemModified)])
    streams.clock.advance(by: FolderWatcher.ceiling)
    XCTAssertEqual(reports.total, 1)
    watcher.stop()
  }

  /// Catches a folder under `/System/Volumes/Data` where every change on the volume is reported.
  /// FSEvents spells the paths of such a stream without that prefix, so a path compared as spelled
  /// is never under the folder.
  func testEventsOfAFolderOnTheDataVolumeArePlacedWithoutItsPrefix() {
    let data = "/System/Volumes/Data"
    let cases: [(String, String, Int)] = [
      (data, "/Users/me/deep", 0),
      (data, "/private/tmp/deep", 0),
      (data, "/direct", 1),
      (data, "/Users", 1),
      (data, "/", 1),
      (data, data + "/direct", 1),
      (data, data + "/Users/me/deep", 0),
      (data + "/usr", "/usr/direct", 1),
      (data + "/usr", "/usr/local/deep", 0),
      (data + "/usr", data + "/usr/direct", 1),
      (data + "/usr", "/elsewhere/deep", 1),
      (data + "base", "/direct/deep", 1),
    ]

    for (folder, path, expected) in cases {
      let watcher = watcher(on: folder)
      let before = reports.total

      streams.deliver(to: folder, [(path, kFSEventStreamEventFlagItemModified)])
      streams.clock.advance(by: FolderWatcher.ceiling)

      XCTAssertEqual(reports.total - before, expected, "\(path) in \(folder)")
      watcher.stop()
    }
  }

  /// Catches a burst that costs a listing for each change, and one that never stops and so is never
  /// reported.
  func testABurstOfAThousandChangesIsReportedABoundedNumberOfTimes() {
    let watcher = watcher()
    let change = { (number: Int) in
      self.streams.deliver(
        to: "/w/f", [("/w/f/\(number)", kFSEventStreamEventFlagItemCreated)])
    }

    for number in 0..<1_000 { change(number) }

    XCTAssertEqual(reports.total, 0)
    streams.clock.advance(by: FolderWatcher.settle)
    XCTAssertEqual(reports.total, 1, "all at once")

    streams.clock.advance(by: 60)
    XCTAssertEqual(reports.total, 1, "a quiet folder is reported no more")

    // One change each 10 ms for 10 s: one report for each 2 s ceiling.
    for number in 0..<1_000 {
      change(number)
      streams.clock.advance(by: 0.01)
    }

    streams.clock.advance(by: 60)
    XCTAssertEqual(reports.total, 1 + 5, "one change after another")
    watcher.stop()
  }

  /// Catches a stream started again for a folder that is watched already, a stream left on a folder
  /// the path no longer leads to, and one not started again after the folder itself was moved.
  func testTheStreamFollowsTheFoldersRealPath() {
    let watcher = watcher()

    watcher.arm("/w/f")
    XCTAssertEqual(streams.opened, ["/w/f"])

    watcher.arm("/w/g")
    XCTAssertEqual(streams.live, ["/w/g"])

    for flags in [
      kFSEventStreamEventFlagRootChanged, kFSEventStreamEventFlagMount,
      kFSEventStreamEventFlagUnmount,
    ] {
      let before = streams.opened.count

      streams.deliver(to: "/w/g", [("/w/g", flags)])
      watcher.arm("/w/g")

      XCTAssertEqual(streams.opened.count, before + 1, "flags \(flags)")
      XCTAssertEqual(streams.live, ["/w/g"], "flags \(flags)")
    }

    watcher.stop()
    XCTAssertEqual(streams.live, [])
  }

  /// Catches a stream that cannot be started being taken for a watch, so it is never tried again,
  /// and the stream of another folder left in its place.
  func testAStreamThatCannotStartIsTriedAgain() {
    let watcher = watcher()

    streams.fail(true)
    XCTAssertFalse(watcher.arm("/w/g"))
    XCTAssertEqual(streams.live, [])

    streams.fail(false)
    XCTAssertTrue(watcher.arm("/w/g"))
    XCTAssertTrue(watcher.arm("/w/g"))
    XCTAssertEqual(streams.live, ["/w/g"])
    watcher.stop()
  }

  /// Catches a stopped watch that still reports, or that starts a stream again.
  func testAStoppedWatchReportsAndStartsNothing() {
    let watcher = watcher()

    streams.deliver(to: "/w/f", [("/w/f/a", kFSEventStreamEventFlagItemCreated)])
    watcher.stop()
    streams.clock.advance(by: 60)
    XCTAssertFalse(watcher.arm("/w/g"))

    XCTAssertEqual(reports.total, 0)
    XCTAssertEqual(streams.opened, ["/w/f"])
    XCTAssertEqual(streams.live, [])
  }

  /// Catches a stop that waits for a stream that does not start, as on a mount that does not answer,
  /// and a stream that starts after the stop and is kept.
  func testAStopWhileAStreamStartsReturnsAtOnceAndLeavesNoStream() {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let ended = Mutex(0)
    var watching = streams.watching
    watching.open = { _, _ in
      started.signal()
      _ = release.wait(timeout: .now() + 10)

      return FolderEventStream { ended.withLock { $0 += 1 } }
    }
    let watcher = FolderWatcher(watching, onChange: reports.onChange)
    let armed = expectation(description: "the start returned")

    DispatchQueue.global().async {
      watcher.arm("/w/f")
      armed.fulfill()
    }

    XCTAssertEqual(started.wait(timeout: .now() + 10), .success)
    watcher.stop()
    XCTAssertEqual(ended.withLock { $0 }, 0)

    release.signal()
    wait(for: [armed], timeout: 10)
    XCTAssertEqual(ended.withLock { $0 }, 1)
  }

  /// Catches FSEvents used so that a change on disk is not reported: an entry added, written,
  /// renamed, or removed, and the folder itself removed. Each step waits for the event with its own
  /// path and flag, so a late event of an earlier step does not pass for it, and then for the report.
  func testARealFolderReportsItsChanges() throws {
    let folder = try makeRealFolder() + "/watched"
    let manager = FileManager.default
    try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)

    let changes: [(String, String, Int, () throws -> Void)] = [
      (
        "add", folder + "/a", kFSEventStreamEventFlagItemCreated,
        { XCTAssertEqual(close(open(folder + "/a", O_CREAT | O_WRONLY, 0o644)), 0) }
      ),
      (
        "write", folder + "/a", kFSEventStreamEventFlagItemModified,
        { try Data("more".utf8).write(to: URL(fileURLWithPath: folder + "/a")) }
      ),
      (
        "rename", folder + "/b", kFSEventStreamEventFlagItemRenamed,
        { try manager.moveItem(atPath: folder + "/a", toPath: folder + "/b") }
      ),
      (
        "remove", folder + "/b", kFSEventStreamEventFlagItemRemoved,
        { try manager.removeItem(atPath: folder + "/b") }
      ),
      (
        "remove the folder", folder, kFSEventStreamEventFlagRootChanged,
        { try manager.removeItem(atPath: folder) }
      ),
    ]

    let waited = Mutex<(path: String, flag: Int, XCTestExpectation)?>(nil)
    let clock = ManualWatchClock()
    var watching = FolderWatching.system
    let start = watching.open
    watching.clock = clock
    watching.retire = { $0() }
    // The step is let go only once the watcher has had its event.
    watching.open = { path, deliver in
      start(path) { events in
        deliver(events)

        waited.withLock { step in
          guard let (path, flag, expectation) = step else { return }

          let arrived = (0..<events.count).contains {
            String(cString: events.paths[$0]) == path && events.flags[$0] & UInt32(flag) != 0
          }

          if arrived {
            expectation.fulfill()
            step = nil
          }
        }
      }
    }
    let watcher = FolderWatcher(watching, onChange: reports.onChange)
    defer { watcher.stop() }
    watcher.arm(folder)

    for (name, path, flag, change) in changes {
      // What the step before left to report is reported first.
      clock.advance(by: FolderWatcher.ceiling)
      let before = reports.total
      let arrived = expectation(description: name)
      waited.withLock { $0 = (path, flag, arrived) }

      try change()
      wait(for: [arrived], timeout: 10)
      clock.advance(by: FolderWatcher.ceiling)
      XCTAssertGreaterThan(reports.total, before, name)
    }
  }

  /// Catches a change below a direct child of a real folder being reported. Each event reaches the
  /// watcher by itself and is judged by its path, however FSEvents groups them. A later change to a
  /// direct child shows that the watcher does report.
  func testARealFolderReportsNothingForAChangeDeeperDown() throws {
    let folder = try makeRealFolder()
    let manager = FileManager.default
    try manager.createDirectory(atPath: folder + "/sub", withIntermediateDirectories: true)

    let clock = ManualWatchClock()
    let reports = reports
    let judged = Mutex<[(path: String, reported: Bool)]>([])
    let arrived = Mutex<[(String, XCTestExpectation)]>([])
    var watching = FolderWatching.system
    let open = watching.open
    watching.clock = clock
    watching.retire = { $0() }
    watching.open = { path, deliver in
      open(path) { events in
        for index in 0..<events.count {
          let path = String(cString: events.paths[index])
          let before = reports.total

          deliver(FolderEvents(count: 1, paths: events.paths + index, flags: events.flags + index))
          clock.advance(by: FolderWatcher.ceiling)

          judged.withLock { $0.append((path, reports.total > before)) }
          arrived.withLock { waiting in
            for (name, expectation) in waiting where name == path { expectation.fulfill() }
            waiting.removeAll { $0.0 == path }
          }
        }
      }
    }
    let watcher = FolderWatcher(watching, onChange: reports.onChange)
    defer { watcher.stop() }
    watcher.arm(folder)

    func create(_ name: String) {
      let seen = expectation(description: name)
      seen.assertForOverFulfill = false
      arrived.withLock { $0.append((folder + name, seen)) }

      XCTAssertTrue(manager.createFile(atPath: folder + name, contents: nil))
      wait(for: [seen], timeout: 10)
    }

    create("/sub/deep")
    create("/direct")

    let events = judged.withLock { $0 }
    let deeper = events.filter { $0.path.hasPrefix(folder + "/sub/") }
    let direct = events.filter { $0.path == folder + "/direct" }

    XCTAssertFalse(deeper.isEmpty)
    XCTAssertFalse(deeper.contains { $0.reported }, "a change deeper down")
    XCTAssertFalse(direct.isEmpty)
    XCTAssertTrue(direct.allSatisfy { $0.reported }, "a change of a direct child")
  }

  private func makeRealFolder() throws -> String {
    let folder = NSTemporaryDirectory() + "uniterm-folder-watch-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

    let pointer = try XCTUnwrap(realpath(folder, nil))
    defer { free(pointer) }

    let real = String(cString: pointer)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: real) }

    return real
  }
}
