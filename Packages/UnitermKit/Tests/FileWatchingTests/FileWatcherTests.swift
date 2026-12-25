import FileWatchingTestSupport
import Foundation
import XCTest

@testable import FileWatching

/// These tests use the real file system and short windows. Each one waits only for the event it
/// expects, and the one that expects silence waits a third of a second.
@MainActor
final class FileWatcherTests: XCTestCase {
  private static let policy = WatchPolicy(
    settle: 0.05, ceiling: 0.5, watchesFolder: true, retryLimit: nil, retryInterval: 0.05)

  private static let fileAlone = WatchPolicy(
    settle: 0, ceiling: 0, watchesFolder: false, retryLimit: 0, retryInterval: 0.05)

  private final class Log {
    var signatures: [FileSignature] = []
    var waiter: XCTestExpectation?
    var target = 0
    var wanted: Bool?

    /// Fulfills the wait once, at the target. A later delivery before the next wait finds no
    /// waiter, since one write can raise two deliveries.
    func record(_ signature: FileSignature) {
      signatures.append(signature)

      if let wanted, signature.exists != wanted { return }

      guard signatures.count >= target, let waiter else { return }

      self.waiter = nil
      waiter.fulfill()
    }
  }

  private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("filewatching-\(UUID().uuidString)").resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  private func watch(_ file: URL, policy: WatchPolicy = FileWatcherTests.policy) async -> (
    FileWatcher, Log
  ) {
    let log = Log()
    let watcher = FileWatcher(url: file, policy: policy) { log.record($0) }
    addTeardownBlock { @MainActor in watcher.stop() }
    await watcher.whenArmed()

    return (watcher, log)
  }

  private func next(_ log: Log, count: Int, _ action: () throws -> Void) async throws {
    let waiter = expectation(description: "delivery \(count)")

    log.waiter = waiter
    log.target = count

    try action()
    await fulfillment(of: [waiter], timeout: 5)
  }

  /// Catches a watch that never sees a write in place.
  func testAWriteInPlaceDelivers() async throws {
    let file = try scratch().appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (_, log) = await watch(file)

    try await next(log, count: 1) { try Data("two, longer".utf8).write(to: file) }

    XCTAssertEqual(log.signatures.last?.exists, true)
  }

  /// Catches a watch that follows the old file after an editor renames a new one over it, and one
  /// that stops watching after the rename.
  func testWriteNewThenRenameDeliversAndTheNextWriteStillDoes() async throws {
    let folder = try scratch()
    let file = folder.appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (_, log) = await watch(file)

    let replacement = folder.appendingPathComponent(".a.txt.tmp")
    try await next(log, count: 1) {
      try Data("two".utf8).write(to: replacement)
      XCTAssertEqual(rename(replacement.path, file.path), 0)
    }

    let before = log.signatures.count

    try await next(log, count: before + 1) { try Data("three three".utf8).write(to: file) }
  }

  /// Catches a folder watch that notes every neighbor's change. The neighbors churn first, and the
  /// watcher's own queue is drained before the file itself changes, so a note from the churn lands
  /// before the write. Then the write must be noted.
  ///
  /// The file's write may be noted more than once, since an in-place write can raise two events and
  /// a neighbor's folder event can be handled after it. The coalescer merges those into one
  /// delivery, so only the churn's notes count. A neighbor's event that the kernel delivers after
  /// the drain counts as the write's, so this can miss a watcher that notes neighbors late. It never
  /// fails a watcher that ignores them.
  func testChangesToOtherFilesInTheFolderDeliverNothing() async throws {
    let folder = try scratch()
    let file = folder.appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)

    let scheduler = ManualScheduler()
    let noted = expectation(description: "the file's own write is noted")
    noted.assertForOverFulfill = false
    scheduler.onSchedule = { noted.fulfill() }

    let watcher = FileWatcher(url: file, policy: Self.policy, scheduler: scheduler) { _ in }
    addTeardownBlock { @MainActor in watcher.stop() }
    await watcher.whenArmed()

    let neighbor = folder.appendingPathComponent("b.txt")
    try Data("x".utf8).write(to: neighbor)
    try Data("xy".utf8).write(to: neighbor)
    try FileManager.default.moveItem(at: neighbor, to: folder.appendingPathComponent("c.txt"))
    try FileManager.default.removeItem(at: folder.appendingPathComponent("c.txt"))

    // The worker sends each note to the main queue before this barrier resumes on it, so every
    // note the churn made has reached the scheduler once this returns.
    await watcher.whenArmed()

    XCTAssertEqual(scheduler.scheduled, 0, "a neighbor's change was noted")

    try Data("two two".utf8).write(to: file)

    await fulfillment(of: [noted], timeout: 5)

    XCTAssertGreaterThanOrEqual(scheduler.scheduled, 1)
  }

  /// Catches a delete that the watch loses, and a file that comes back unseen. The delivery after
  /// the delete says the file is gone, and the one after it says it is back.
  func testADeletedFileReportsGoneThenBack() async throws {
    let file = try scratch().appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (_, log) = await watch(file)

    try await next(log, count: 1) { try FileManager.default.removeItem(at: file) }
    XCTAssertEqual(log.signatures.last?.exists, false)

    try await next(log, count: 2) { try Data("back".utf8).write(to: file) }
    XCTAssertEqual(log.signatures.last?.exists, true)
  }

  /// Catches a watch that dies with its folder. The folder is deleted whole and made again with
  /// the file in it, and the watch reports the file back.
  func testADeletedAndRecreatedFolderReportsTheFileBack() async throws {
    let folder = try scratch().appendingPathComponent("sub")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (_, log) = await watch(file)

    try await next(log, count: 1) { try FileManager.default.removeItem(at: folder) }
    XCTAssertEqual(log.signatures.last?.exists, false)

    try await next(log, count: 2) {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      try Data("again".utf8).write(to: file)
    }
    XCTAssertEqual(log.signatures.last?.exists, true)
  }

  /// Waits for a delivery that says whether the file is there. One change can raise two
  /// deliveries, so a count alone could take the second one for the next change.
  private func report(_ log: Log, exists: Bool, _ action: () throws -> Void) async throws {
    log.wanted = exists
    try await next(log, count: 0, action)
    log.wanted = nil
  }

  /// Catches a map watch that needs a look on a timer to see its file come back. The looks are set
  /// an hour apart, so only an event can report the file.
  func testTheMapPolicySeesARemovedFileComeBackWithoutALook() async throws {
    let file = try scratch().appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    var policy = WatchPolicy.map
    policy.retryInterval = 3600
    let (_, log) = await watch(file, policy: policy)

    try await report(log, exists: false) { try FileManager.default.removeItem(at: file) }
    try await report(log, exists: true) { try Data("back".utf8).write(to: file) }
  }

  /// Catches a watch through a link that loses a target removed from another folder, since the
  /// link's own folder never sees it come back. The looks are set an hour apart.
  func testALinkedFileRemovedFromAnotherFolderReportsItBack() async throws {
    let root = try scratch()
    let folder = root.appendingPathComponent("target")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let target = folder.appendingPathComponent("a.txt")
    let link = root.appendingPathComponent("link.txt")
    try Data("one".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    var policy = Self.policy
    policy.retryInterval = 3600
    let (_, log) = await watch(link, policy: policy)

    try await report(log, exists: false) { try FileManager.default.removeItem(at: target) }
    try await report(log, exists: true) { try Data("back".utf8).write(to: target) }
  }

  /// Points `link`, whose target is missing, at `target`, and returns once `watcher` has handled the
  /// change. Neither target is there, so nothing is delivered. A second watch on a neighbor file
  /// says the change has reached this process.
  private func repoint(_ link: URL, to target: URL, seenBy watcher: FileWatcher) async throws {
    let folder = link.deletingLastPathComponent()
    let neighbor = folder.appendingPathComponent("neighbor.txt")
    let next = folder.appendingPathComponent("next.txt")
    try Data("one".utf8).write(to: neighbor)
    let (_, log) = await watch(neighbor, policy: Self.fileAlone)

    try FileManager.default.createSymbolicLink(at: next, withDestinationURL: target)
    XCTAssertEqual(rename(next.path, link.path), 0)
    try await self.next(log, count: 1) { try Data("two, longer".utf8).write(to: neighbor) }
    await watcher.whenArmed()
  }

  /// A link in `root` to a missing file in a folder that is there.
  private func danglingLink(in root: URL) throws -> URL {
    let folder = root.appendingPathComponent("first")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let link = root.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: folder.appendingPathComponent("a.txt"))

    return link
  }

  /// Catches a watch that stays on the old target's folder when a link with a missing target is
  /// pointed at a missing file in another folder. The looks are set an hour apart.
  func testADanglingLinkPointedAtAnotherFolderReportsTheNewTarget() async throws {
    let root = try scratch()
    let link = try danglingLink(in: root)
    let second = root.appendingPathComponent("second")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
    var policy = Self.policy
    policy.retryInterval = 3600
    let (watcher, log) = await watch(link, policy: policy)

    try await repoint(link, to: second.appendingPathComponent("a.txt"), seenBy: watcher)

    try await report(log, exists: true) {
      try Data("there".utf8).write(to: second.appendingPathComponent("a.txt"))
    }
  }

  /// Catches the text viewer's watch never looking for a link's new target, whose folder is not
  /// there yet.
  func testTheDocumentPolicyFindsALinksTargetInAFolderMadeLater() async throws {
    let root = try scratch()
    let link = try danglingLink(in: root)
    let later = root.appendingPathComponent("later")
    let (watcher, log) = await watch(link, policy: .document)

    try await repoint(link, to: later.appendingPathComponent("a.txt"), seenBy: watcher)

    try await report(log, exists: true) {
      try FileManager.default.createDirectory(at: later, withIntermediateDirectories: false)
      try Data("there".utf8).write(to: later.appendingPathComponent("a.txt"))
    }
  }

  /// Catches a stopped watch that still calls back. A second watcher on the same file is the
  /// sentinel: once it has delivered the write, the stopped one had every chance to.
  func testAStoppedWatchDeliversNothing() async throws {
    let file = try scratch().appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (stopped, stoppedLog) = await watch(file)
    let (_, sentinelLog) = await watch(file)

    stopped.stop()

    try await next(sentinelLog, count: 1) { try Data("two two".utf8).write(to: file) }

    XCTAssertEqual(stoppedLog.signatures.count, 0)
  }

  /// Catches a map watch that waits for a burst to end: the file's own write arrives at once.
  func testTheMapPolicyDeliversAWriteWithoutCoalescing() async throws {
    let file = try scratch().appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (_, log) = await watch(file, policy: .map)

    try await next(log, count: 1) { try Data("two two".utf8).write(to: file) }
  }

  /// Catches a log that fulfills its wait again on a delivery past the target. One write can raise
  /// two deliveries, and a second fulfill aborts the whole test process, not just this test.
  func testADeliveryPastTheTargetDoesNotFulfillTheWaitAgain() {
    let log = Log()
    let waiter = expectation(description: "delivery 1")
    log.waiter = waiter
    log.target = 1

    log.record(.missing)
    log.record(.missing)

    wait(for: [waiter], timeout: 1)
    XCTAssertEqual(log.signatures.count, 2)
  }

  /// Catches a watch that blocks the main thread on a named pipe. Opening a pipe for reading waits
  /// for a writer unless the open is non-blocking, and a viewer can be pointed at any path.
  func testWatchingANamedPipeNeverBlocks() async throws {
    let pipe = try scratch().appendingPathComponent("pipe.md")

    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

    let (watcher, _) = await watch(pipe, policy: .document)

    watcher.stop()
  }
}
