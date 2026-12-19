import Foundation
import XCTest

@testable import BrowserModel

/// What a save carries, proved on `HSTSFile.apply` and `HSTSFile.Pending` directly, with no store
/// and no queue. Each test has its own folder and a fixed clock. Host names are synthetic.
final class HSTSFilePendingTests: XCTestCase {
  private var folder: URL!
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appending(path: "uniterm-hsts-pending-\(UUID().uuidString)", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private var url: URL { folder.appending(path: "hsts.json") }
  private var lock: URL { folder.appending(path: "hsts.lock") }

  private func file() -> HSTSFile {
    let now = start

    return HSTSFile(url: url, now: { now })
  }

  private func entry(_ seconds: TimeInterval = 100) -> HSTSList.Entry {
    HSTSList.Entry(expires: start.addingTimeInterval(seconds), includeSubDomains: false)
  }

  private func hosts() throws -> Set<String> {
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    let entries = (object?["list"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []

    return Set(entries.compactMap { $0["host"] as? String })
  }

  /// Makes the folder read-only with the lock file in it, so a save reads and fails at its write.
  private func blockWrites() throws {
    if !FileManager.default.fileExists(atPath: lock.path) { try Data().write(to: lock) }

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
  }

  private func unblockWrites() throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
  }

  /// Catches a change that already landed coming back into the carried set. X fails at the lock,
  /// then Y's save lands X with it. Z then fails at the write, and only Z is carried. Another
  /// writer removes X, and this build's next save must not write X again.
  func testALandedChangeNeverReturnsToTheCarriedSet() throws {
    let mine = file()
    var pending = HSTSFile.Pending(seen: .missing)

    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)

    XCTAssertFalse(mine.apply(.set(host: "x.example", entry: entry()), pending: &pending).done)
    XCTAssertEqual(Set(pending.changes.keys), ["x.example"])

    try FileManager.default.removeItem(at: lock)

    XCTAssertTrue(mine.apply(.set(host: "y.example", entry: entry()), pending: &pending).done)
    XCTAssertTrue(pending.changes.isEmpty, "a landed change stayed carried")
    XCTAssertEqual(try hosts(), ["x.example", "y.example"])

    try blockWrites()

    XCTAssertFalse(mine.apply(.set(host: "z.example", entry: entry()), pending: &pending).done)
    XCTAssertEqual(Set(pending.changes.keys), ["z.example"], "a landed change came back")

    try unblockWrites()

    var theirs = HSTSFile.Pending()

    XCTAssertTrue(file().apply(.set(host: "x.example", entry: nil), pending: &theirs).done)

    _ = mine.apply(.set(host: "w.example", entry: entry()), pending: &pending)

    XCTAssertEqual(try hosts(), ["y.example", "w.example"])
    XCTAssertTrue(pending.changes.isEmpty)
  }

  /// Catches a carried change dropped when the file it waited on goes aside. A file past the read
  /// bound with no version must go aside, and the read-only folder makes the move fail, so A is
  /// carried. Nobody else writes. The next save moves the file aside and writes a fresh one, which
  /// must hold A beside B.
  func testAChangeCarriedPastAFailedMoveAsideLandsWithTheNextSave() throws {
    let padding = String(repeating: "x", count: HSTSFile.maxBytes)

    try Data(#"{"list":{"entries":[]},"padding":"\#(padding)"}"#.utf8).write(to: url)

    let mine = file()
    var pending = HSTSFile.Pending(seen: .missing)

    try blockWrites()

    XCTAssertFalse(mine.apply(.set(host: "a.example", entry: entry()), pending: &pending).done)
    XCTAssertEqual(Set(pending.changes.keys), ["a.example"])

    try unblockWrites()

    let outcome = mine.apply(.set(host: "b.example", entry: entry()), pending: &pending)

    XCTAssertTrue(outcome.done)
    XCTAssertEqual(try hosts(), ["a.example", "b.example"], "the carried change was dropped")
    XCTAssertEqual(outcome.list.map { Set($0.entries.keys) }, ["a.example", "b.example"])
    XCTAssertTrue(pending.changes.isEmpty)
  }

  /// Catches a failed clear forgotten beside a file past the read bound. A newer build's file
  /// past the bound stays untouched by a save, but a clear removes it. The clear's write fails in
  /// the read-only folder. Nobody else writes, so the next save must finish the clear.
  func testAClearThatFailedBesideAFilePastTheBoundLandsWithTheNextSave() throws {
    let padding = String(repeating: "p", count: HSTSFile.maxBytes)

    try Data(#"{"version":3,"padding":"\#(padding)"}"#.utf8).write(to: url)

    let mine = file()
    var pending = HSTSFile.Pending(seen: .missing)

    try blockWrites()

    XCTAssertFalse(mine.apply(.clear, pending: &pending).done)
    XCTAssertTrue(pending.clearsFile, "the failed clear was not owed")

    try unblockWrites()

    XCTAssertTrue(mine.apply(.set(host: "b.example", entry: entry()), pending: &pending).done)
    XCTAssertEqual(try hosts(), ["b.example"], "the owed clear did not land")
    XCTAssertFalse(pending.clearsFile)
  }

  /// Catches a carried set with no bound, and bookkeeping that outlives it. Saves fail at the lock
  /// for more hosts than the list holds. The set stays within the cap, and empties once a save
  /// lands.
  func testTheCarriedSetStaysWithinTheCapAndEmptiesWhenASaveLands() throws {
    let mine = file()
    var pending = HSTSFile.Pending(seen: .missing)

    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)

    for index in 0..<(HSTSList.capacity + 10) {
      _ = mine.apply(.set(host: "h\(index).example", entry: entry(100)), pending: &pending)
    }

    XCTAssertEqual(pending.changes.count, HSTSList.capacity)

    try FileManager.default.removeItem(at: lock)

    XCTAssertTrue(mine.apply(.set(host: "last.example", entry: entry()), pending: &pending).done)
    XCTAssertTrue(pending.changes.isEmpty)
  }

  /// Catches the bound dropping the wrong changes. Expired entries go at once. Past the cap,
  /// removals go first, so the store keeps a host HTTPS-only, then the entries that expire soonest.
  func testTheBoundDropsExpiredThenRemovalsThenTheSoonestToExpire() {
    var pending = HSTSFile.Pending()
    var changes: [String: HSTSList.Entry?] = [:]

    for index in 0..<HSTSList.capacity {
      changes.updateValue(entry(TimeInterval(1_000 + index)), forKey: "keep\(index).example")
    }

    changes.updateValue(entry(-1), forKey: "expired.example")
    changes.updateValue(nil, forKey: "removed.example")
    changes.updateValue(entry(10), forKey: "soonest.example")

    pending.carry(changes, now: start)

    XCTAssertEqual(pending.changes.count, HSTSList.capacity)
    XCTAssertNil(pending.changes.index(forKey: "expired.example"))
    XCTAssertNil(pending.changes.index(forKey: "removed.example"))
    XCTAssertNil(pending.changes.index(forKey: "soonest.example"))
    XCTAssertNotNil(pending.changes.index(forKey: "keep0.example"))
  }
}
