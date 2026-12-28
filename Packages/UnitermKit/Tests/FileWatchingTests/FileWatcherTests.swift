import FileWatchingTestSupport
import Foundation
import XCTest

@testable import FileWatching

/// These tests use the real file system, watched by the helper's own code, and short windows. Each
/// one waits only for the event it expects.
@MainActor
final class FileWatcherTests: XCTestCase {
  private static let policy = WatchPolicy(settle: 0.05, ceiling: 0.5, retryInterval: 0.05)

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
    let watcher = FileWatcher(url: file, looking: DiskFileLooking(), policy: policy) {
      log.record($0)
    }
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
    policy.longestRetryInterval = 3600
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
    policy.longestRetryInterval = 3600
    let (_, log) = await watch(link, policy: policy)

    try await report(log, exists: false) { try FileManager.default.removeItem(at: target) }
    try await report(log, exists: true) { try Data("back".utf8).write(to: target) }
  }

  /// Points `link`, whose target is missing, at `target`. Neither target is there.
  private func repoint(_ link: URL, to target: URL) throws {
    let next = link.deletingLastPathComponent().appendingPathComponent("next.txt")

    try FileManager.default.createSymbolicLink(at: next, withDestinationURL: target)
    XCTAssertEqual(rename(next.path, link.path), 0)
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
  /// pointed at a missing file in another folder.
  func testADanglingLinkPointedAtAnotherFolderReportsTheNewTarget() async throws {
    let root = try scratch()
    let link = try danglingLink(in: root)
    let second = root.appendingPathComponent("second")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
    var policy = Self.policy
    policy.retryInterval = 3600
    policy.longestRetryInterval = 3600
    let (_, log) = await watch(link, policy: policy)

    try repoint(link, to: second.appendingPathComponent("a.txt"))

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
    let (_, log) = await watch(link, policy: .document)

    try repoint(link, to: later.appendingPathComponent("a.txt"))

    try await report(log, exists: true) {
      try FileManager.default.createDirectory(at: later, withIntermediateDirectories: false)
      try Data("there".utf8).write(to: later.appendingPathComponent("a.txt"))
    }
  }

  /// Catches a change of who may read a file that the watch does not tell, so a viewer goes on
  /// showing a file that can no longer be read, or a failure for one that can.
  func testAChangeOfModeAloneDelivers() async throws {
    let file = try scratch().appendingPathComponent("a.txt")
    try Data("one".utf8).write(to: file)
    let (_, log) = await watch(file)

    try await next(log, count: 1) { XCTAssertEqual(chmod(file.path, 0o400), 0) }

    XCTAssertEqual(log.signatures.last.map { $0.mode & 0o777 }, 0o400)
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
