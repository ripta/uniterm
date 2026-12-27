import Darwin
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// What one read of a folder reported.
private struct ReadLog {
  var realPath: String?
  var batches: [[FolderEntry]] = []
  var failure: Int32 = 0

  var entries: [FolderEntry] { batches.reduce([]) { FolderOrder.merging($0, $1) } }
}

private func readLog(
  _ path: String, batchSize: Int = FolderReader.batchSize,
  nextEntry: FolderReader.NextEntry = { readdir($0) }
) -> ReadLog {
  var log = ReadLog()

  log.failure = FolderReader.read(
    path, batchSize: batchSize, nextEntry: nextEntry, isCancelled: { false },
    report: { event in
      switch event {
      case .opened(let realPath): log.realPath = realPath
      case .entries(let batch): log.batches.append(batch)
      }
    })

  return log
}

/// What the listing reads from a folder on disk, the order it lists it in, and how the lister
/// bounds and withdraws its reads.
final class FolderListingTests: XCTestCase {
  private let manager = FileManager.default

  private func makeFile(_ path: String, bytes: Int = 0) {
    XCTAssertTrue(manager.createFile(atPath: path, contents: Data(count: bytes)), path)
  }

  private func makeDirectory(_ path: String) throws {
    try manager.createDirectory(atPath: path, withIntermediateDirectories: false)
  }

  private func makeLink(_ path: String, to target: String) throws {
    try manager.createSymbolicLink(atPath: path, withDestinationPath: target)
  }

  /// Catches an entry left out, folders mixed with files, a name order that puts `file10` before
  /// `file2`, a package or a dangling link taken for a folder, a link to a folder taken for a file,
  /// and a size shown for a package or a link to one.
  func testEveryEntryIsListedFoldersFirstByName() throws {
    let base = try makeRealFolder()

    for name in ["zeta", "Alpha", "Tool.app"] { try makeDirectory(base + "/" + name) }
    for name in ["file10", "file2", ".hidden"] { makeFile(base + "/" + name, bytes: 3) }

    try makeLink(base + "/dangling", to: "nowhere")
    try makeLink(base + "/to-folder", to: "zeta")
    try makeLink(base + "/to-package", to: "Tool.app")
    try makeLink(base + "/to-file", to: "file2")

    let entries = readLog(base).entries

    XCTAssertEqual(
      entries.map(\.name),
      [
        "Alpha", "to-folder", "zeta", ".hidden", "dangling", "file2", "file10", "to-file",
        "to-package", "Tool.app",
      ])
    XCTAssertEqual(
      entries.map(\.isFolder),
      Array(repeating: true, count: 3)
        + Array(
          repeating: false, count: 7))

    let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

    for name in ["Alpha", "zeta", "to-folder"] {
      XCTAssertNil(byName[name]?.size, name)
      XCTAssertNotNil(byName[name]?.modified, name)
    }

    // A package is listed as a file, and the size of its directory entry says nothing of what it
    // holds. A link to one has only its own size, which says no more.
    for name in ["Tool.app", "to-package"] {
      XCTAssertNil(byName[name]?.size, name)
      XCTAssertNotNil(byName[name]?.modified, name)
    }

    XCTAssertEqual(byName["file2"]?.size, 3)
    XCTAssertEqual(byName["dangling"]?.size, Int64("nowhere".utf8.count))
    XCTAssertEqual(byName["to-file"]?.size, Int64("file2".utf8.count), "a link's size is its own")
  }

  /// Catches a real path taken from the path as typed, so a read scope could be checked against
  /// another folder than the rows came from.
  func testTheRealPathIsThatOfTheOpenedFolder() throws {
    let base = try makeRealFolder()
    try makeDirectory(base + "/target")
    makeFile(base + "/target/inside")
    try makeLink(base + "/link", to: "target")

    let log = readLog(base + "/link")

    XCTAssertEqual(log.realPath, base + "/target")
    XCTAssertEqual(log.entries.map(\.name), ["inside"])
  }

  /// Catches a large folder delivered in one piece.
  func testAReadDeliversInBatches() throws {
    let base = try makeRealFolder()

    for number in 0..<7 { makeFile(base + "/\(number)") }

    let log = readLog(base, batchSize: 3)

    XCTAssertEqual(log.failure, 0)
    XCTAssertGreaterThanOrEqual(log.batches.count, 3)
    XCTAssertTrue(log.batches.allSatisfy { $0.count <= 3 })
    XCTAssertEqual(log.entries.count, 7)
  }

  /// Catches a row whose name is not valid UTF-8 taking the kind of the file its repaired name
  /// names.
  func testARowWithARepairedNameDoesNotTakeItsTwinsKind() throws {
    let base = try makeRealFolder()
    try makeDirectory(base + "/a\u{FFFD}.app")

    let name = Array("a".utf8) + [0xFF] + Array(".app".utf8)
    nonisolated(unsafe) let fake = UnsafeMutablePointer<dirent>.allocate(capacity: 1)
    defer { fake.deallocate() }

    fake.initialize(to: dirent())
    fake.pointee.d_namlen = UInt16(name.count)
    fake.pointee.d_type = UInt8(DT_DIR)
    withUnsafeMutableBytes(of: &fake.pointee.d_name) { $0.copyBytes(from: name) }

    let calls = Mutex(0)
    var entries: [FolderEntry] = []

    let failure = FolderReader.read(
      base,
      nextEntry: { _ in
        calls.withLock {
          $0 += 1
          return $0 == 1
        } ? fake : nil
      },
      status: { _, _, info, _ in
        info.pointee = stat()
        info.pointee.st_mode = S_IFDIR | 0o755
        return 0
      },
      isCancelled: { false },
      report: { event in
        if case .entries(let batch) = event { entries += batch }
      })

    XCTAssertEqual(failure, 0)
    XCTAssertEqual(entries.map(\.hasExactName), [false])
    XCTAssertEqual(entries.map(\.isFolder), [true])
  }

  /// Catches a read that fails part way and passes for a short folder.
  func testAReadThatFailsPartWayIsAFailure() async throws {
    let base = try makeRealFolder()

    for number in 0..<20 { makeFile(base + "/\(number)") }

    let reads = Mutex(0)
    let failing: FolderReader.NextEntry = { stream in
      let number = reads.withLock {
        $0 += 1
        return $0
      }

      guard number <= 8 else {
        errno = EIO
        return nil
      }

      return readdir(stream)
    }
    let lister = FolderLister(read: { path, isCancelled, report in
      FolderReader.read(
        path, batchSize: 2, nextEntry: failing, isCancelled: isCancelled, report: report)
    })

    var last: FolderSnapshot?

    for await snapshot in lister.list(base).snapshots { last = snapshot }

    XCTAssertEqual(last, FolderSnapshot(state: .failed(EIO), realPath: nil, entries: []))
  }

  /// Catches a folder that cannot be opened reading as an empty one.
  func testAFolderThatCannotBeOpenedIsAFailure() throws {
    let base = try makeRealFolder()
    try makeDirectory(base + "/closed")
    makeFile(base + "/closed/inside")
    XCTAssertEqual(chmod(base + "/closed", 0), 0)
    addTeardownBlock { _ = chmod(base + "/closed", 0o700) }

    XCTAssertEqual(readLog(base + "/closed").failure, EACCES)
    XCTAssertEqual(readLog(base + "/gone").failure, ENOENT)
  }

  /// Catches a folder that can be listed but not searched showing as empty, since no entry in it
  /// can be read.
  func testAnEntryThatCannotBeReadIsStillListed() throws {
    let base = try makeRealFolder()
    try makeDirectory(base + "/unsearchable")
    try makeDirectory(base + "/unsearchable/folder")
    makeFile(base + "/unsearchable/file")
    XCTAssertEqual(chmod(base + "/unsearchable", 0o400), 0)
    addTeardownBlock { _ = chmod(base + "/unsearchable", 0o700) }

    let log = readLog(base + "/unsearchable")

    XCTAssertEqual(log.failure, 0)
    XCTAssertEqual(
      log.entries,
      [
        FolderEntry(name: "folder", isFolder: true, modified: nil, size: nil),
        FolderEntry(name: "file", isFolder: false, modified: nil, size: nil),
      ])
  }

  /// Catches entries merged out of order, and one looked up at another's place.
  func testBatchesMergeInOrder() {
    let first = FolderOrder.merging([], [.file("file10"), .folder("beta"), .file("a")])
    let merged = FolderOrder.merging(first, [.folder("alpha"), .file("file2"), .folder("gamma")])

    XCTAssertEqual(merged.map(\.name), ["alpha", "beta", "gamma", "a", "file2", "file10"])
    XCTAssertEqual(FolderOrder.index(of: .file("file2"), in: merged), 4)
    XCTAssertNil(FolderOrder.index(of: .file("absent"), in: merged))
  }

  /// Catches a read on the main thread, and a slow reader handed a backlog in place of the newest
  /// whole listing.
  @MainActor
  func testASnapshotHoldsAllThatWasRead() async {
    let onMain = Mutex(false)
    let delivered = DispatchSemaphore(value: 0)
    let lister = FolderLister(read: { _, _, report in
      onMain.withLock { $0 = Thread.isMainThread }
      report(.opened(realPath: "/synthetic/real"))

      for name in ["c", "a", "b"] { report(.entries([.file(name)])) }

      delivered.signal()
      return 0
    })

    let snapshots = lister.list("/synthetic/folder").snapshots
    XCTAssertEqual(delivered.wait(timeout: .now() + 10), .success)

    var seen: [FolderSnapshot] = []

    for await snapshot in snapshots { seen.append(snapshot) }

    XCTAssertFalse(onMain.withLock { $0 })
    XCTAssertEqual(seen.last?.state, .complete)
    XCTAssertEqual(seen.last?.realPath, "/synthetic/real")
    XCTAssertEqual(seen.last?.entries.map(\.name), ["a", "b", "c"])
    XCTAssertLessThanOrEqual(seen.count, 2)
  }

  /// Catches listings parked on dead paths that use up every thread, a cancelled listing that
  /// still starts once a slot frees, and one behind it that never does.
  func testAListingCancelledWhileItWaitsNeverStarts() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(read: parked.read(), maximumInFlight: 1)
    let first = lister.list("/synthetic/first").snapshots

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    let second = lister.list("/synthetic/second")

    // Only a lister with no bound ever enters here, and it enters at once.
    let entered = await parked.waitUntilParked(timeout: 0.5)
    XCTAssertFalse(entered)

    second.cancel()

    let third = lister.list("/synthetic/third").snapshots
    parked.releaseOne()

    let nextStarted = await parked.waitUntilParked()
    XCTAssertTrue(nextStarted)
    XCTAssertEqual(parked.calls, ["/synthetic/first", "/synthetic/third"])

    parked.release()
    for await _ in first {}
    for await _ in third {}
  }

  /// Catches a selected tab's listing that waits behind hidden ones, and one that a new selection
  /// does not move up.
  func testAListingMarkedFirstGoesAheadOfThoseWaiting() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(read: parked.read(), maximumInFlight: 1)
    var streams = [lister.list("/running", first: false).snapshots]
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    streams.append(lister.list("/hidden", first: false).snapshots)
    let later = lister.list("/selected-later", first: false)
    streams.append(later.snapshots)
    streams.append(lister.list("/selected", first: true).snapshots)

    for expected in ["/selected", "/selected-later", "/hidden"] {
      parked.releaseOne()
      let next = await parked.waitUntilParked()
      XCTAssertTrue(next)
      XCTAssertEqual(parked.calls.last, expected)

      later.setFirst(true)
    }

    parked.release()
    for stream in streams { for await _ in stream {} }
  }
}
