import Darwin
import Foundation
import LookupPool
import LookupTestSupport
import LookupWire
import XCTest

@testable import FileExplorerApplet

/// The cost of listing a large folder: how long until the first rows, how long until the listing
/// ends and every link has its kind, and the longest time the main thread did not turn. It prints
/// numbers and asserts counts only. It runs when `make folder-listing-cost` sets
/// `UNITERM_FOLDER_LISTING_COST`.
final class FolderListingCostTests: XCTestCase {
  private static let runs = 7

  private struct Sample {
    var first = 0.0
    var end = 0.0
    var kinds = 0.0
    var gap = 0.0
  }

  private struct Folder {
    let name: String
    let path: String
    let count: Int
  }

  override func setUpWithError() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["UNITERM_FOLDER_LISTING_COST"] == "1",
      "make folder-listing-cost runs this")
  }

  @MainActor
  func testListingCost() async throws {
    let base = try makeRealFolder()
    let folders = try [
      makeFolder(base, "files-50000", files: 50_000),
      makeFolder(base, "files-45000-folders-5000", files: 45_000, folders: 5_000),
      makeFolder(base, "links-1000", folders: 1, links: 1_000),
      makeFolder(base, "small-20", files: 20),
    ]
    let lister = makeLister()

    for folder in folders {
      _ = await sample(lister, folder)

      var samples: [Sample] = []

      for _ in 0..<Self.runs { samples.append(await sample(lister, folder)) }

      print("COST \(folder.name)")
      print("COST   first rows   \(summary(samples.map(\.first)))")
      print("COST   listing end  \(summary(samples.map(\.end)))")
      print("COST   kinds known  \(summary(samples.map(\.kinds)))")
      print("COST   main gap     \(summary(samples.map(\.gap)))")
    }
  }

  /// The same through a pane, where the tab and its table take what the lister made. Links move
  /// among the folders as they answer, both while the folder is first listed and on a refresh.
  @MainActor
  func testPaneCostWithManyLinks() async throws {
    let base = try makeRealFolder()
    let folder = try makeFolder(
      base, "files-40000-links-10000", files: 40_000, folders: 1, links: 10_000)
    var opened: [Sample] = []
    var refreshed: [Sample] = []

    for _ in 0..<Self.runs {
      let pane = ExplorerPane(folder.path, lister: liveLister())

      // The links lead to folders, so this row is a folder once every one of them is placed.
      let done = {
        pane.view.listing.entries.count == folder.count
          && pane.view.listing.entries[10_000].isFolder
      }
      let heartbeat = Heartbeat()
      var sample = Sample()
      let start = DispatchTime.now()

      heartbeat.start()
      pane.applet.start(origin: .user)

      while !done() {
        if sample.first == 0, !pane.view.listing.entries.isEmpty {
          sample.first = milliseconds(since: start)
        }

        try await Task.sleep(for: .milliseconds(2))
      }

      sample.kinds = milliseconds(since: start)
      sample.gap = heartbeat.stop()
      await pane.applet.settle()
      opened.append(sample)

      let again = Heartbeat()
      let restart = DispatchTime.now()

      again.start()
      pane.tab.reload()
      await pane.applet.settle()
      try await Task.sleep(for: .milliseconds(500))
      sample.end = milliseconds(since: restart)
      sample.gap = again.stop()
      refreshed.append(sample)

      pane.applet.close()
      pane.window.close()
    }

    print("COST pane \(folder.name)")
    print("COST   pane first rows   \(summary(opened.map(\.first)))")
    print("COST   pane kinds placed \(summary(opened.map(\.kinds)))")
    print("COST   pane main gap     \(summary(opened.map(\.gap)))")
    print("COST   refresh main gap  \(summary(refreshed.map(\.gap)))")
  }

  /// What leaving a folder costs while its links still wait on a drive that does not answer.
  @MainActor
  func testLeavingCostWithPendingLinks() async throws {
    let entries = (0..<10_000).map { FolderEntry(link: "link\($0)", modified: 0, ownSize: 4) }
    let folder = try XCTUnwrap(LookupPath("/s"))
    var stops: [Double] = []

    for _ in 0..<Self.runs {
      let released = DispatchSemaphore(value: 0)
      let lookups = FakeLookups(
        list: { _, _, _ in 0 },
        info: { _, _ in
          _ = released.wait(timeout: .now() + 30)
          return .failure(.posix(ENOENT))
        })
      let pool = LookupPool.fake(lookups)
      let links = FolderLister(looking: pool).makeLinks {}

      links.look(up: entries, in: folder)

      let start = DispatchTime.now()

      links.stop()
      stops.append(milliseconds(since: start))

      for _ in 0..<16 { released.signal() }
      pool.endAll()
    }

    print("COST leaving 10000 pending links")
    print("COST   stop on main      \(summary(stops))")
  }

  private func makeLister() -> FolderLister { liveLister() }

  @MainActor
  private func sample(_ lister: FolderLister, _ folder: Folder) async -> Sample {
    var sample = Sample()
    let heartbeat = Heartbeat()
    let watch = lister.makeWatch { _ in }
    let (changes, changed) = AsyncStream.makeStream(of: Void.self)
    let links = lister.makeLinks { changed.yield() }
    var entries: [FolderEntry] = []
    let start = DispatchTime.now()

    heartbeat.start()

    let request = lister.list(folder.path, watch: watch, links: links)

    for await snapshot in request.snapshots {
      if sample.first == 0, !snapshot.entries.isEmpty { sample.first = milliseconds(since: start) }

      if snapshot.state == .complete {
        sample.end = milliseconds(since: start)
        entries = snapshot.entries
        XCTAssertEqual(snapshot.entries.count, folder.count, folder.name)
      }
    }

    // A link has its kind once its drive answers, which the rows are then given.
    var answers = changes.makeAsyncIterator()

    while links.place(entries).contains(where: { $0.kind == .link }) {
      _ = await answers.next()
    }

    sample.kinds = milliseconds(since: start)
    sample.gap = heartbeat.stop()
    watch.stop()
    links.stop()

    return sample
  }

  private func milliseconds(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
  }

  private func summary(_ values: [Double]) -> String {
    let sorted = values.sorted()

    return String(
      format: "min %8.1f ms  median %8.1f ms  max %8.1f ms", sorted[0], sorted[sorted.count / 2],
      sorted[sorted.count - 1])
  }

  private func makeFolder(
    _ base: String, _ name: String, files: Int = 0, folders: Int = 0, links: Int = 0
  ) throws -> Folder {
    let path = base + "/" + name
    XCTAssertEqual(mkdir(path, 0o700), 0)

    for number in 0..<folders { XCTAssertEqual(mkdir(path + "/folder\(number)", 0o700), 0) }

    for number in 0..<files {
      let descriptor = open(path + "/file\(number)", O_WRONLY | O_CREAT, 0o600)
      XCTAssertGreaterThanOrEqual(descriptor, 0)
      close(descriptor)
    }

    for number in 0..<links {
      XCTAssertEqual(symlink("folder0", path + "/link\(number)"), 0)
    }

    return Folder(name: name, path: path, count: files + folders + links)
  }
}

/// Ticks on the main queue every millisecond and keeps the longest time between two ticks.
@MainActor
private final class Heartbeat {
  private var timer: DispatchSourceTimer?
  private var last = DispatchTime.now()
  private var longest = 0.0

  func start() {
    let timer = DispatchSource.makeTimerSource(queue: .main)

    last = .now()
    timer.schedule(deadline: .now(), repeating: .milliseconds(1), leeway: .nanoseconds(0))
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
    timer.resume()
    self.timer = timer
  }

  func stop() -> Double {
    tick()
    timer?.cancel()
    timer = nil

    return longest
  }

  private func tick() {
    let now = DispatchTime.now()

    longest = max(longest, Double(now.uptimeNanoseconds - last.uptimeNanoseconds) / 1_000_000)
    last = now
  }
}
