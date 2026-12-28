import Darwin
import Foundation
import LookupPool
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// What the listing shows of a folder on disk, the order it lists it in, and how the lister orders
/// and withdraws its listings. The helper's own reading is covered beside the helper.
final class FolderListingTests: XCTestCase {
  private let manager = FileManager.default

  /// The last snapshot of a listing over real helpers, once every link has its kind.
  private func listed(_ path: String, links: Int = 0) async -> FolderSnapshot? {
    let lister = liveLister()
    let (answers, answered) = AsyncStream.makeStream(of: Void.self)
    let kinds = lister.makeLinks { answered.yield() }
    defer { kinds.stop() }

    var last: FolderSnapshot?

    for await snapshot in lister.list(path, links: kinds).snapshots { last = snapshot }

    if links > 0, var snapshot = last {
      // Answers are told in groups, so wait until no link is left unknown.
      var told = answers.makeAsyncIterator()

      while kinds.place(snapshot.entries).contains(where: { $0.kind == .link }) {
        _ = await told.next()
      }

      snapshot.entries = kinds.place(snapshot.entries)
      last = snapshot
    }

    return last
  }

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
  func testEveryEntryIsListedFoldersFirstByName() async throws {
    let base = try makeRealFolder()

    for name in ["zeta", "Alpha", "Tool.app"] { try makeDirectory(base + "/" + name) }
    for name in ["file10", "file2", ".hidden"] { makeFile(base + "/" + name, bytes: 3) }

    try makeLink(base + "/dangling", to: "nowhere")
    try makeLink(base + "/to-folder", to: "zeta")
    try makeLink(base + "/to-package", to: "Tool.app")
    try makeLink(base + "/to-file", to: "file2")

    let entries = await listed(base, links: 4)?.entries ?? []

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
  func testTheRealPathIsThatOfTheOpenedFolder() async throws {
    let base = try makeRealFolder()
    try makeDirectory(base + "/target")
    makeFile(base + "/target/inside")
    try makeLink(base + "/link", to: "target")

    let last = await listed(base + "/link")

    XCTAssertEqual(last?.realPath, base + "/target")
    XCTAssertEqual(last?.entries.map(\.name), ["inside"])
    XCTAssertEqual(last?.names, [Array("inside".utf8)])
  }

  /// Catches a mount point, which comes with no details, shown as a file, shown with a made-up time
  /// or size, or taken for a link still waiting for its kind.
  func testAMountPointIsAFolderRowWithNoTimeAndNoSize() {
    var collector = FolderCollector()

    let rows = collector.entries([
      LookupEntry(name: Data("share".utf8), kind: .folder, details: nil, contentType: nil)
    ])

    XCTAssertEqual(rows, [FolderEntry(name: "share", isFolder: true, modified: nil, size: nil)])
    XCTAssertFalse(rows[0].isLink)
  }

  /// Catches a row whose name is not valid UTF-8 taken for the file its repaired name names.
  func testARepairedNameKeepsItsOwnBytes() {
    var collector = FolderCollector()
    let bytes: [[UInt8]] = [[0x61, 0xFF], [0x61, 0xFE], Array("a\u{FFFD}".utf8)]

    let entries = collector.entries(
      bytes.map { LookupEntry(name: Data($0), kind: .regularFile) })

    XCTAssertEqual(entries.map(\.name), Array(repeating: "a\u{FFFD}", count: 3))
    XCTAssertEqual(entries.map(\.hasExactName), [false, false, true])
    XCTAssertEqual(entries.map(\.rowKey), bytes)
  }

  /// Catches a read that fails part way and passes for a short folder, or for a folder that is not
  /// there when its drive merely did not answer.
  func testAReadThatFailsPartWayShowsNoEntry() async {
    let lister = FolderLister(read: { path, _, report in
      report(.opened(realPath: path))
      report(.entries([.file("early")]))
      return EIO
    })

    var last: FolderSnapshot?

    for await snapshot in lister.list("/synthetic/folder").snapshots { last = snapshot }

    XCTAssertEqual(
      last, FolderSnapshot(state: .unchecked(.failed(EIO)), realPath: nil, entries: []))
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

    // Replies arrive in order, so once another listing is done this one's have all reached it.
    for await _ in lister.list("/synthetic/other").snapshots {}
    lister.settle()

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

    // Each is started on the lister's own queue, so all of them wait before one place is freed.
    lister.settle()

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
