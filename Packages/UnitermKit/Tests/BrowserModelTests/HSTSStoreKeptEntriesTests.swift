import Darwin
import Foundation
import XCTest

@testable import BrowserModel

/// The HSTS file keeps what this build cannot read. Each test has its own folder and a fixed clock.
/// Host names are synthetic. A test waits for the store's saves with `finishSaves`, never a timer.
@MainActor
final class HSTSStoreKeptEntriesTests: XCTestCase {
  private var folder: URL!
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appending(path: "uniterm-hsts-kept-\(UUID().uuidString)", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private var file: URL { folder.appending(path: HSTSStore.fileName) }

  private func store() -> HSTSStore {
    let now = start

    return HSTSStore(file: file, now: { now })
  }

  /// An expiry a day after the test's clock, as an entry writes it.
  private var live: String { Self.iso(start.addingTimeInterval(86_400)) }

  private static func iso(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
  }

  private func write(_ text: String) throws {
    try Data(text.utf8).write(to: file)
  }

  private func contents() throws -> String {
    String(decoding: try Data(contentsOf: file), as: UTF8.self)
  }

  private func entry(_ host: String, subdomains: Bool = false) -> String {
    #"{"expires":"\#(live)","host":"\#(host)","includeSubDomains":\#(subdomains)}"#
  }

  private func version2(_ entries: [String], list: String = "", top: String = "") -> String {
    #"{"version":2,"list":{"entries":[\#(entries.joined(separator: ","))]\#(list)}\#(top)}"#
  }

  private func version1(_ members: [String]) -> String {
    #"{"version":1,"list":{"entries":{\#(members.joined(separator: ","))}}}"#
  }

  private func v1Member(_ host: String) -> String {
    #""\#(host)":{"expires":"\#(live)","includeSubDomains":false}"#
  }

  /// The hosts of the entries this build reads in the file, in the file's order.
  private func readableHosts() throws -> [String] {
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    let list = object?["list"] as? [String: Any]

    // A version 1 file keys its entries by host. Reading it here lets a test fail for its own
    // reason against a build that still writes version 1.
    if let byHost = list?["entries"] as? [String: Any] { return byHost.keys.sorted() }

    let entries = list?["entries"] as? [Any] ?? []

    return entries.compactMap { entry in
      guard let fields = entry as? [String: Any], Set(fields.keys) == Self.fields,
        fields["expires"] is String
      else { return nil }

      return fields["host"] as? String
    }
  }

  private static let fields: Set<String> = ["host", "expires", "includeSubDomains"]

  private var lockFile: URL { folder.appending(path: "hsts.lock") }

  /// Puts a folder where the lock file goes, so every save and clear fails before it reads the
  /// file. Nothing else on disk changes.
  private func blockTheLock() throws {
    try FileManager.default.createDirectory(at: lockFile, withIntermediateDirectories: true)
  }

  private func unblockTheLock() throws {
    try FileManager.default.removeItem(at: lockFile)
  }

  /// A version 2 file of one kept entry, padded to leave `slack` bytes under the read bound. A
  /// save fails when what it adds does not fit in the slack.
  private func padded(leaving slack: Int) -> String {
    let start = version2([#"{"pad":""#])
    let filler = String(repeating: "p", count: HSTSStore.maxBytes - start.utf8.count - 2 - slack)

    return version2([#"{"pad":"\#(filler)"}"#])
  }

  private var keptCopies: [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []

    return names.filter { $0.hasPrefix("hsts.kept-") }.sorted().map {
      folder.appending(path: $0)
    }
  }

  // MARK: Entries this build cannot read

  /// Catches one bad entry emptying the list. The entry between two good ones has a date that is
  /// not ISO 8601, and both good hosts stay in use.
  func testOneUnreadableEntryLeavesEveryOtherHostInUse() throws {
    let bad = #"{"expires":"next tuesday","host":"bad.example","includeSubDomains":false}"#

    try write(version2([entry("a.example"), bad, entry("b.example", subdomains: true)]))

    let store = store()

    XCTAssertTrue(store.contains(host: "a.example"))
    XCTAssertTrue(store.contains(host: "www.b.example"))
    XCTAssertFalse(store.contains(host: "bad.example"), "an unread entry was acted on")
  }

  /// Catches an unread entry lost or reformatted at the next change. Its odd spacing and its number
  /// for a date must come back exactly as written.
  func testAnUnreadableEntryIsWrittenBackByteForByte() async throws {
    let kept = #"{ "host" : "k.example",  "expires": 17 , "includeSubDomains": false }"#

    try write(version2([kept, entry("a.example")]))

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertTrue(try contents().contains(kept), "the kept entry did not survive byte for byte")
    XCTAssertEqual(Set(try readableHosts()), ["a.example", "c.example"])
  }

  /// Catches an entry with a key this build does not know being read with the key dropped. It must
  /// stay unread, so it covers nothing, and come back with the key.
  func testAnEntryWithAnUnknownKeyIsKeptUnread() async throws {
    let future =
      #"{"expires":"\#(live)","host":"f.example","includeSubDomains":false,"pinned":true}"#

    try write(version2([future]))

    let store = store()

    XCTAssertFalse(store.contains(host: "f.example"), "an entry was read with its key dropped")

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertTrue(try contents().contains(future))
  }

  /// Catches a fault inside one entry's own bytes costing the whole file. A bad escape, a short
  /// `\u` escape, a repeated key, and a missing field each cost only their own entry.
  func testAFaultInsideOneEntryCostsOnlyThatEntry() async throws {
    let faults = [
      #"{"expires":"\#(live)","host":"b\q.example","includeSubDomains":false}"#,
      #"{"expires":"\#(live)","host":"s\u12.example","includeSubDomains":false}"#,
      #"{"expires":"\#(live)","host":"r.example","host":"r.example","includeSubDomains":false}"#,
      #"{"expires":"\#(live)","host":"m.example"}"#,
      #"{"expires":"\#(live)","host":"n.example","includeSubDomains":0}"#,
      #"{"expires":"\#(live)","host":"UPPER.example","includeSubDomains":false}"#,
    ]

    try write(version2(faults + [entry("a.example")]))

    let store = store()

    XCTAssertTrue(store.contains(host: "a.example"))

    for host in ["r.example", "m.example", "n.example", "upper.example"] {
      XCTAssertFalse(store.contains(host: host), "\(host) was read from a faulty entry")
    }

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    let text = try contents()

    for fault in faults {
      XCTAssertTrue(text.contains(fault), "a faulty entry was lost: \(fault)")
    }
  }

  /// Catches a member this build does not know being dropped. One sits at the top of the file and
  /// one inside `list`. Each key and value comes back byte for byte. Only the space around the
  /// colon between them is the writer's own.
  func testAMemberThisBuildDoesNotKnowIsWrittenBackAsRead() async throws {
    try write(
      version2(
        [entry("a.example")], list: #","note" : [1,  2]"#, top: #","origin":{"build": "x"}"#))

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    let text = try contents()

    XCTAssertTrue(text.contains(#""note":[1,  2]"#), text)
    XCTAssertTrue(text.contains(#""origin":{"build": "x"}"#), text)
    XCTAssertEqual(Set(try readableHosts()), ["a.example", "c.example"])
  }

  // MARK: Files that go aside

  /// Catches a file that is not JSON being overwritten, or left to block the list. It is kept aside
  /// with its bytes, and a fresh list starts and saves.
  func testAFileThatIsNotJSONIsKeptAsideAndAFreshListStarts() async throws {
    try write("not json at all")

    let store = store()

    XCTAssertEqual(store.count, 0)

    await store.finishSaves()

    XCTAssertEqual(keptCopies.count, 1)
    XCTAssertEqual(
      try keptCopies.first.map { try Data(contentsOf: $0) }, Data("not json at all".utf8))

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["c.example"])
  }

  /// Catches the bug where a file with no `version` was overwritten, and version 0 was read as
  /// newer and never saved over. Each is kept aside with its bytes, and the next host saves.
  func testAFileAtVersion0OrWithNoVersionIsKeptAsideAndAFreshListStarts() async throws {
    for text in [#"{"list":{"entries":{}}}"#, #"{"version":0,"list":{"entries":{}}}"#] {
      for copy in keptCopies { try FileManager.default.removeItem(at: copy) }

      try write(text)

      let store = store()

      store.record(host: "c.example", header: "max-age=100")
      await store.finishSaves()

      XCTAssertEqual(
        try keptCopies.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }, [text],
        "the file was not kept aside")
      XCTAssertEqual(try readableHosts(), ["c.example"], "the next host was not saved")
    }
  }

  /// Catches a version that is not a whole number above zero being read, or read as newer. Each
  /// file is kept aside like version 0.
  func testAVersionThatIsNotAWholeNumberAboveZeroIsKeptAside() async throws {
    let versions = ["-1", "1.5", "2.0", "1e0", #""2""#, "true", "null", "[2]", "01"]

    for version in versions {
      for copy in keptCopies { try FileManager.default.removeItem(at: copy) }

      let text = #"{"version":\#(version),"list":{"entries":[\#(entry("a.example"))]}}"#

      try write(text)

      let store = store()

      XCTAssertFalse(store.contains(host: "a.example"), "version \(version) was read")

      await store.finishSaves()

      XCTAssertEqual(keptCopies.count, 1, "version \(version) was not kept aside")
    }
  }

  /// Catches a read of entries with no bound. A version 2 file one byte past the bound puts no host
  /// in use, and the queue keeps it aside whole, since this build reads no entries past the bound.
  func testAFilePastTheReadBoundIsKeptAside() async throws {
    var text = version2([entry("a.example")])

    text += String(repeating: " ", count: HSTSStore.maxBytes + 1 - text.utf8.count)

    try write(text)

    let store = store()

    XCTAssertEqual(store.count, 0)

    await store.finishSaves()

    XCTAssertEqual(keptCopies.count, 1)
  }

  // MARK: Version 1

  /// Catches a version 1 file read whole, so one bad entry empties it. A fault inside one entry
  /// costs only that entry, and the rest stay in use.
  func testAVersion1FileIsReadEntryByEntry() throws {
    try write(
      version1([
        v1Member("a.example"), #""bad.example":{"expires":"\#(live)"}"#,
        #""esc.example":{"expires":"\#(live)\q","includeSubDomains":false}"#,
        v1Member("b.example"),
      ]))

    let store = store()

    XCTAssertTrue(store.contains(host: "a.example"))
    XCTAssertTrue(store.contains(host: "b.example"))
    XCTAssertFalse(store.contains(host: "bad.example"))
  }

  /// Catches a save that reads a version 1 file an older build wrote meanwhile as damaged or empty.
  /// The re-read finds its hosts, and the save writes version 2 with them.
  func testAVersion1FileIsReadEntryByEntryAtASavesReRead() async throws {
    let store = store()

    try write(version1([v1Member("old.example")]))

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertTrue(try contents().hasPrefix(#"{"version":2,"#))
    XCTAssertEqual(Set(try readableHosts()), ["old.example", "c.example"])
    XCTAssertTrue(store.contains(host: "old.example"), "the re-read hosts were not put in use")
    XCTAssertTrue(keptCopies.isEmpty, "a clean version 1 file was kept aside")
  }

  /// Catches a damaged version 1 file losing its damaged entry at conversion. The whole file is
  /// copied aside first, so its bytes outlive the version 2 write.
  func testADamagedVersion1FileIsCopiedAsideBeforeVersion2IsWritten() async throws {
    let damaged = version1([v1Member("a.example"), #""bad.example":{"expires":3}"#])

    try write(damaged)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(
      try keptCopies.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }, [damaged])
    XCTAssertEqual(Set(try readableHosts()), ["a.example", "c.example"])
  }

  /// Catches a damaged version 1 file piling up copies when an older build writes it again, and a
  /// new copy replacing an earlier one. The same bytes keep one copy. Other bytes get a second.
  func testADamagedVersion1FileMetAgainNeitherPilesUpNorLosesACopy() async throws {
    let damaged = version1([v1Member("a.example"), #""bad.example":{"expires":3}"#])
    let other = version1([v1Member("b.example"), #""worse.example":[]"#])
    let store = store()

    for (index, text) in [damaged, damaged, other].enumerated() {
      try write(text)

      store.record(host: "h\(index).example", header: "max-age=100")
      await store.finishSaves()
    }

    XCTAssertEqual(
      try keptCopies.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) },
      [damaged, other])
  }

  /// Pins what a build from before this format does with a version 2 file that holds a kept entry
  /// with a short `\u` escape. The old reader decoded only the version from the whole file. On
  /// macOS 26 the system decoder skips the values it is not asked for without checking their
  /// escapes, so the old reader sees version 2 and leaves the file untouched. It does not fail the
  /// decode and overwrite the file, as the proposal expected. A file the decoder cannot parse at
  /// all still takes the overwrite path. The old reader is copied here as it was.
  func testAVersion1ReaderLeavesAVersion2FileWithAShortEscapeUntouched() async throws {
    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(OldReader.load(try Data(contentsOf: file)), .newer)

    try write(version2([#"{"host":"s\u12.example","expires":1}"#, entry("a.example")]))

    XCTAssertEqual(OldReader.load(try Data(contentsOf: file)), .newer)
    XCTAssertEqual(OldReader.load(Data("not json".utf8)), .failedAndWouldOverwrite)
  }

  /// Catches a file past the read bound moved aside when it comes from a newer build. Its version
  /// is read from the start of the file, so it is left untouched, and a save writes nothing.
  func testANewerFilePastTheReadBoundIsLeftUntouched() async throws {
    var text = #"{"version":3,"list":{"entries":[]},"pad":""#

    text += String(repeating: "p", count: HSTSStore.maxBytes) + #""}"#

    try write(text)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertTrue(keptCopies.isEmpty, "a newer file was moved aside")
    XCTAssertTrue(try contents() == text, "a newer file was written over")
    XCTAssertTrue(store.contains(host: "c.example"))
  }

  /// Catches a past-bound file at version 2 left untouched once the launch stops judging files
  /// whose version is not first. The queue's whole read finds version 2, which is not newer, so the
  /// file goes aside, and a fresh list starts and saves. It writes one 4 MiB file.
  func testAPastBoundFileWhoseFirstMemberIsNotItsVersionGoesAside() async throws {
    try write(listFirstPastBound(tail: #","version":2"#))

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(keptCopies.count, 1, "the file was not moved aside")
    XCTAssertEqual(try readableHosts(), ["c.example"])
  }

  /// Catches the launch judging a past-bound file its start cannot prove, or missing a newer one.
  /// Only a complete newer `version` as the first member leaves it untouched at launch. A value cut
  /// off where the read stopped, a first member other than `version`, bytes that are not an
  /// object, and any version that is not newer each leave it to the queue. A version named twice
  /// follows its first value.
  func testOnlyANewerFirstVersionLeavesAPastBoundFileUntouched() {
    func outcome(_ prefix: String) -> String {
      switch HSTSFile.pastBound(Array(prefix.utf8)) {
      case .undecided: "queue"
      case .newer: "untouched"
      case .missing, .readable, .setAside, .failed: "other"
      }
    }

    XCTAssertEqual(outcome(#"{"version":3,"list":{"#), "untouched")
    XCTAssertEqual(outcome(#"{"version":3,"version":2,"list":{"#), "untouched")

    for prefix in [
      #"{"version":3"#, #"{"version":1"#, #"{"list":{"entries":[{"#,
      #"{"pad":1,"version":3,"list":{"#, "not json at all", #"{"version":1,"list":{"#,
      #"{"version":2 ,"list""#, #"{"version":0,"list":{"#, #"{"version":-1,"list":{"#,
      #"{"version":1.5,"list":{"#, #"{"version":"3","list":{"#,
      #"{"version":2,"version":3,"list":{"#,
    ] {
      XCTAssertEqual(outcome(prefix), "queue", prefix)
    }
  }

  /// A file past the read bound whose list comes first, so its start shows no version. `tail`
  /// follows the list inside the object.
  ///
  /// The bounded read may take one 64 KiB chunk past the bound. The file runs 128 KiB past it, so
  /// `tail` lies beyond every byte the launch reads, and only the queue's whole read finds it.
  private func listFirstPastBound(tail: String) -> String {
    let head = #"{"list":{"entries":[],"pad":""#
    let rest = #""}\#(tail)}"#
    let size = HSTSStore.maxBytes + (128 << 10)
    let pad = String(repeating: "p", count: size - head.utf8.count - rest.utf8.count)

    return head + pad + rest
  }

  /// Catches a newer build's file past the bound moved aside because its version is not its first
  /// member. The queue reads all of it, finds version 3, and leaves it byte for byte. A later host
  /// writes nothing. It writes one 4 MiB file.
  func testANewerFilePastTheBoundWhoseVersionComesLastIsLeftUntouched() async throws {
    let text = listFirstPastBound(tail: #","version":3"#)

    try write(text)

    let store = store()

    await store.finishSaves()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertTrue(keptCopies.isEmpty, "a newer file was moved aside")
    XCTAssertTrue(try contents() == text, "a newer file was written over")
    XCTAssertTrue(store.contains(host: "c.example"), "this session lost the host it learned")
  }

  /// Catches a past-bound file with no version left untouched once the launch stops judging it. The
  /// queue reads all of it, keeps it aside, and the next host saves a fresh version 2 file. It
  /// writes one 4 MiB file.
  func testAPastBoundFileWithNoVersionIsKeptAsideByTheQueue() async throws {
    let text = listFirstPastBound(tail: "")

    try write(text)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try keptCopies.map { try Data(contentsOf: $0) }, [Data(text.utf8)])
    XCTAssertTrue(try contents().hasPrefix(#"{"version":2,"#))
    XCTAssertEqual(try readableHosts(), ["c.example"])
  }

  /// Catches version 0 read as newer, or kept, when only the whole read finds it. It comes after a
  /// list that spans the bound, and it goes aside like version 0 within the bound. It writes one
  /// 4 MiB file.
  func testAPastBoundFileAtVersion0FoundByTheWholeReadGoesAside() async throws {
    let text = listFirstPastBound(tail: #","version":0"#)

    try write(text)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(keptCopies.count, 1, "the file was not kept aside")
    XCTAssertEqual(try readableHosts(), ["c.example"])
  }

  /// Catches the queue judging one file and acting on another. Between the bounded read of a file
  /// past the bound and the scan of the rest, a small version 1 file takes its place, as an older
  /// build writing without the lock could leave. The past-bound file is judged from the
  /// descriptor that read it, and the move aside sees that the path now holds another file. The
  /// queue reads that file again and uses its host. Nothing goes aside as "over the bound". It
  /// writes one 4 MiB file.
  func testAFileReplacedBeforeTheWholeReadIsReadAsItself() throws {
    let small = version1([v1Member("old.example")])
    let url = file

    try write(listFirstPastBound(tail: #","version":2"#))

    var hsts = HSTSFile(url: url, now: { [start] in start })

    hsts.afterBoundedRead = { try? Data(small.utf8).write(to: url, options: .atomic) }

    var pending = HSTSFile.Pending()
    let outcome = hsts.apply(.reread, pending: &pending)

    XCTAssertTrue(keptCopies.isEmpty, "the small file was moved aside")
    XCTAssertEqual(try contents(), small)
    XCTAssertEqual(outcome.list?.contains(host: "old.example", now: start), true)
  }

  /// Catches the launch deciding a past-bound file itself, by reading all of it on the main thread.
  /// The launch returns while the test holds the lock. The test then puts bytes that are not JSON
  /// in its place. The queue decides from what it reads under the lock, so those bytes go aside. A
  /// launch that had judged the newer file would leave them in place. It writes one 4 MiB file.
  func testTheLaunchLeavesAPastBoundFileItCannotJudgeToTheQueue() async throws {
    try write(listFirstPastBound(tail: #","version":3"#))

    let lock = try HeldLock(lockFile)
    let store = store()

    XCTAssertEqual(store.count, 0)

    try write("not json")
    lock.release()
    await store.finishSaves()

    XCTAssertEqual(try keptCopies.map { try Data(contentsOf: $0) }, [Data("not json".utf8)])
  }

  /// Catches a save that would pass the read bound writing a file its own reader then refuses.
  func testASaveThatWouldPassTheBoundWritesNothing() async throws {
    let start = version2([#"{"pad":""#])
    let filler = String(repeating: "p", count: HSTSStore.maxBytes - start.utf8.count - 2)
    let text = version2([#"{"pad":"\#(filler)"}"#])

    XCTAssertEqual(text.utf8.count, HSTSStore.maxBytes)

    try write(text)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try contents(), text, "a save past the bound was written")
    XCTAssertTrue(store.contains(host: "c.example"), "this session lost the host it learned")
  }

  /// Catches a file that cannot be moved aside being written over. The folder takes no new name,
  /// so the move fails, and the damaged file stays with nothing written.
  func testAFileThatCannotBeMovedAsideStaysAndNothingIsWritten() async throws {
    try write("not json")
    try Data().write(to: folder.appending(path: "hsts.lock"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try contents(), "not json")
    XCTAssertTrue(keptCopies.isEmpty)
  }

  /// Catches a damaged version 1 file written over when its copy aside fails. A folder sits at the
  /// staging name, so the copy cannot land, and the version 1 file stays as it was.
  func testAFailedCopyAsideLeavesTheVersion1FileAndWritesNothing() async throws {
    let damaged = version1([v1Member("a.example"), #""bad.example":{"expires":3}"#])

    try write(damaged)
    try FileManager.default.createDirectory(
      at: folder.appending(path: "hsts.json.tmp-aside"), withIntermediateDirectories: true)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try contents(), damaged, "version 2 was written before the copy landed")
    XCTAssertTrue(keptCopies.isEmpty)
  }

  /// Catches a change whose save failed being lost at the next save that succeeds. The first save
  /// cannot take the lock. Nothing else writes the file, so the second must carry both hosts.
  func testAChangeWhoseSaveFailedLandsWithTheNextSave() async throws {
    let store = store()

    try blockTheLock()

    store.record(host: "first.example", header: "max-age=100")
    await store.finishSaves()

    try unblockTheLock()

    store.record(host: "second.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["first.example", "second.example"])
    XCTAssertTrue(store.contains(host: "first.example"), "the failed change left memory")
  }

  /// Catches a save whose read failed dropping what was carried, or storing a change that can never
  /// land. Save 1 cannot take the lock, and save 2 cannot read the file, which a folder in its place
  /// stops. Nobody else writes, so save 3 lands all three hosts.
  func testASaveWhoseReadFailedKeepsWhatWasCarried() async throws {
    let store = store()

    try blockTheLock()

    store.record(host: "x.example", header: "max-age=100")
    await store.finishSaves()

    try unblockTheLock()
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)

    store.record(host: "y.example", header: "max-age=100")
    await store.finishSaves()

    try FileManager.default.removeItem(at: file)

    store.record(host: "z.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["x.example", "y.example", "z.example"])
  }

  /// Makes the folder read-only with the lock file already in it. A save then takes the lock and
  /// reads the file, and fails only at its write. Returns the call that undoes it.
  private func blockWrites() throws -> () -> Void {
    if !FileManager.default.fileExists(atPath: lockFile.path) {
      try Data().write(to: lockFile)
    }

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)

    return { [folder] in
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: folder!.path)
    }
  }

  /// Catches a change whose save failed at its write being dropped when nobody wrote since that
  /// save's own read. Another instance wrote before the failed save, so the match is on the state
  /// the failed save read, not the one this instance saw at launch.
  func testAChangeWhoseWriteFailedLandsWhenTheFileIsAsItsSaveReadIt() async throws {
    let first = store()
    let second = store()

    second.record(host: "q.example", header: "max-age=100")
    await second.finishSaves()

    let unblock = try blockWrites()

    first.record(host: "x.example", header: "max-age=100")
    await first.finishSaves()

    unblock()

    first.record(host: "y.example", header: "max-age=100")
    await first.finishSaves()

    XCTAssertEqual(Set(try readableHosts()), ["q.example", "x.example", "y.example"])
  }

  /// Catches a change whose save failed coming back over another instance's clear. The second
  /// instance clears after the failure, so the first instance's next save applies only its own
  /// new host, and its list follows the file.
  func testAFailedChangeDoesNotComeBackOverAnotherInstancesClear() async throws {
    let first = store()

    try blockTheLock()

    first.record(host: "x.example", header: "max-age=100")
    await first.finishSaves()

    try unblockTheLock()

    let cleared = await store().removeAll()

    XCTAssertTrue(cleared)

    first.record(host: "y.example", header: "max-age=100")
    await first.finishSaves()

    XCTAssertEqual(try readableHosts(), ["y.example"], "a carried change undid the clear")
    XCTAssertFalse(first.contains(host: "x.example"), "memory kept a change the file dropped")
  }

  /// Catches a change carried over another instance's writes that left the same bytes. The failed
  /// save read the empty file. The other instance then records a host and clears, which writes the
  /// same empty bytes again. The file is a new one, so the carried change must not land.
  func testAFailedChangeDoesNotLandOnAFileRewrittenWithTheSameBytes() async throws {
    let empty = #"{"version":2,"list":{"entries":[]}}"#

    try write(empty)

    let first = store()
    let unblock = try blockWrites()

    first.record(host: "x.example", header: "max-age=100")
    await first.finishSaves()

    unblock()

    let second = store()

    second.record(host: "b.example", header: "max-age=100")
    await second.finishSaves()

    let cleared = await second.removeAll()

    XCTAssertTrue(cleared)
    XCTAssertEqual(try contents(), empty)

    first.record(host: "y.example", header: "max-age=100")
    await first.finishSaves()

    XCTAssertEqual(try readableHosts(), ["y.example"], "a carried change undid the clear")
    XCTAssertFalse(first.contains(host: "x.example"))
  }

  /// Catches a failed `max-age=0` deleting an entry another instance wrote for the host later. The
  /// file changed after the failure, so the removal is not carried.
  func testAFailedRemovalDoesNotDeleteAnEntryAnotherInstanceWroteLater() async throws {
    try write(version2([entry("x.example")]))

    let first = store()

    try blockTheLock()

    first.record(host: "x.example", header: "max-age=0")
    await first.finishSaves()

    try unblockTheLock()

    let second = store()

    second.record(host: "x.example", header: "max-age=100; includeSubDomains")
    await second.finishSaves()

    first.record(host: "z.example", header: "max-age=100")
    await first.finishSaves()

    XCTAssertEqual(Set(try readableHosts()), ["x.example", "z.example"])
    XCTAssertTrue(first.contains(host: "www.x.example"), "the other instance's entry is not in use")
  }

  /// Catches a save that was queued before a clear, then failed, coming back after the clear.
  func testASaveInFlightWhenAClearIsIssuedIsNotCarriedPastIt() async throws {
    try write(padded(leaving: 0))

    let store = store()
    let lock = try HeldLock(lockFile)

    store.record(host: "before.example", header: "max-age=100")

    let clear = store.scheduleClear()

    store.record(host: "after.example", header: "max-age=100")
    lock.release()

    let cleared = await clear.value

    XCTAssertTrue(cleared)

    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["after.example"])
    XCTAssertFalse(store.contains(host: "before.example"))
  }

  /// Pins that a clear which could not take the lock owes nothing. It never read the file, so no
  /// later save could tell that nobody wrote since. The call reports failure, and the next save
  /// applies its own host to the file as it is.
  func testAClearThatCouldNotTakeTheLockIsNotOwed() async throws {
    try write(version2([entry("old.example")]))

    let store = store()

    try blockTheLock()

    let cleared = await store.removeAll()

    XCTAssertFalse(cleared)

    try unblockTheLock()

    store.record(host: "new.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(Set(try readableHosts()), ["old.example", "new.example"])
    XCTAssertTrue(store.contains(host: "old.example"), "the list did not follow the file")
  }

  /// Catches an owed clear that erases what another instance wrote after the clear failed. The
  /// file changed, so the owed clear is dropped. The old host, the other instance's host, and this
  /// instance's new host all stay.
  func testAFailedClearDoesNotEraseWhatAnotherInstanceWroteAfterIt() async throws {
    try write(version2([entry("old.example")]))

    let first = store()
    let unblock = try blockWrites()
    let cleared = await first.removeAll()

    unblock()

    XCTAssertFalse(cleared)

    let second = store()

    second.record(host: "b.example", header: "max-age=100")
    await second.finishSaves()

    first.record(host: "a.example", header: "max-age=100")
    await first.finishSaves()

    XCTAssertEqual(Set(try readableHosts()), ["old.example", "b.example", "a.example"])
  }

  /// Catches an owed clear that writes over a newer build's file, which appeared after the clear
  /// failed. The newer file stays byte for byte.
  func testAFailedClearDoesNotWriteOverANewerFileThatAppearedAfterIt() async throws {
    try write(version2([entry("old.example")]))

    let store = store()
    let unblock = try blockWrites()
    let cleared = await store.removeAll()

    unblock()

    XCTAssertFalse(cleared)

    let newer = #"{"version":3,"list":{"entries":[]},"hosts":["n.example"]}"#

    try write(newer)

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try contents(), newer)
  }

  /// Catches an owed clear that removes a copy kept aside after the clear failed. The retry
  /// removes only the copies the clear meant to remove.
  func testACopyKeptAsideAfterAFailedClearSurvivesTheRetry() async throws {
    try write(version2([entry("old.example")]))
    try Data("aside.example".utf8).write(to: folder.appending(path: "hsts.kept-1.json"))

    let store = store()
    let unblock = try blockWrites()
    let cleared = await store.removeAll()

    unblock()

    XCTAssertFalse(cleared)

    let later = folder.appending(path: "hsts.kept-2.json")

    try Data("later.example".utf8).write(to: later)

    store.record(host: "new.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["new.example"], "the owed clear was not finished")
    XCTAssertEqual(keptCopies, [later], "the retry removed the wrong copies")
  }

  /// Catches a clear that fails at its write under the lock, then is undone by the next save. The
  /// clear reads nothing and cannot write the file or remove the kept-aside copy. The next save
  /// finishes both, so only the new host stays.
  func testAClearWhoseWriteFailedUnderTheLockIsFinishedByTheNextSave() async throws {
    try write(version2([entry("old.example")]))
    try Data("aside.example".utf8).write(to: folder.appending(path: "hsts.kept-1.json"))

    let store = store()
    let unblock = try blockWrites()
    let cleared = await store.removeAll()

    unblock()

    XCTAssertFalse(cleared)

    store.record(host: "new.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["new.example"], "the next save undid the clear")
    XCTAssertFalse(store.contains(host: "old.example"))
    XCTAssertTrue(keptCopies.isEmpty, "the kept-aside copy outlived the clear")
  }

  /// Catches a failed change coming back after a clear issued later. The clear erases everything
  /// issued before it.
  func testAClearDropsAChangeWhoseSaveFailed() async throws {
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)

    let store = store()

    store.record(host: "first.example", header: "max-age=100")
    await store.finishSaves()

    try FileManager.default.removeItem(at: file)

    let cleared = await store.removeAll()

    XCTAssertTrue(cleared)

    store.record(host: "second.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["second.example"])
  }

  /// Catches a host this build writes that it cannot read back. A name with two trailing dots and
  /// one with a space come out of a header, so each must be refused, or read back as it was written.
  func testEveryEntryThisBuildWritesReadsBackAsReadable() async throws {
    let first = store()

    for host in ["dots.example..", "Mixed.Example.", "sp ace.example", "tab\t.example"] {
      first.record(host: host, header: "max-age=100")
    }

    await first.finishSaves()

    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    let entries = (object?["list"] as? [String: Any])?["entries"] as? [Any] ?? []

    XCTAssertEqual(try readableHosts().count, entries.count, "an entry was written unreadable")
    XCTAssertEqual(Set(try readableHosts()), ["dots.example", "mixed.example"])
    XCTAssertEqual(store().count, 2)
  }

  // MARK: Two entries for one host

  /// Catches a header for a host with a kept entry replacing it, or being refused. The file then
  /// holds both, the kept one byte for byte, and the host is covered by the readable one.
  func testAHeaderForAHostWithAKeptEntryWritesASecondEntry() async throws {
    let kept = #"{"expires":"\#(live)","host":"k.example","includeSubDomains":false,"x":1}"#

    try write(version2([kept]))

    let store = store()

    XCTAssertFalse(store.contains(host: "k.example"))

    store.record(host: "k.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertTrue(store.contains(host: "k.example"))
    XCTAssertTrue(try contents().contains(kept))
    XCTAssertEqual(try readableHosts(), ["k.example"])
  }

  /// Catches `max-age=0` removing a kept entry it cannot read, or leaving a readable one.
  func testMaxAgeZeroRemovesOnlyTheEntriesThisBuildReads() async throws {
    let kept = #"{"expires":"\#(live)","host":"k.example","includeSubDomains":false,"x":1}"#

    try write(version2([kept, entry("k.example")]))

    let store = store()

    XCTAssertTrue(store.contains(host: "k.example"))

    store.record(host: "k.example", header: "max-age=0")
    await store.finishSaves()

    XCTAssertFalse(store.contains(host: "k.example"))
    XCTAssertTrue(try contents().contains(kept))
    XCTAssertEqual(try readableHosts(), [])
  }

  /// Catches two readable entries for one host collapsing into one on read, which would drop one
  /// entry's subdomains. Either entry covers. A header then replaces both.
  func testTwoReadableEntriesForOneHostBothCoverUntilAHeaderReplacesThem() async throws {
    let short =
      #"{"expires":"\#(Self.iso(start.addingTimeInterval(60)))","host":"d.example","#
      + #""includeSubDomains":true}"#

    try write(version2([entry("d.example"), short]))

    let store = store()

    XCTAssertTrue(store.contains(host: "d.example"))
    XCTAssertTrue(store.contains(host: "www.d.example"), "the second entry's subdomains were lost")

    store.record(host: "d.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["d.example"])
    XCTAssertFalse(store.contains(host: "www.d.example"))
  }

  /// Catches kept entries counting toward the cap. A file with as many kept entries as the cap and
  /// one readable entry short of it takes one more host, and prunes nothing.
  func testKeptEntriesLeaveThisBuildItsFullCap() async throws {
    let kept = (0..<HSTSList.capacity).map {
      #"{"expires":"\#(live)","host":"k\#($0).example","includeSubDomains":false,"x":1}"#
    }
    let readable = (0..<(HSTSList.capacity - 1)).map { entry("r\($0).example") }

    try write(version2(kept + readable))

    let store = store()

    store.record(host: "last.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(store.count, HSTSList.capacity)
    XCTAssertTrue(store.contains(host: "r0.example"), "a readable host was pruned")
    XCTAssertEqual(try readableHosts().count, HSTSList.capacity)

    XCTAssertTrue(
      try contents().contains(kept.joined(separator: ",")), "a kept entry was pruned or changed")
  }

  // MARK: The format

  /// Catches a file in any other shape than a list of entries that name their hosts, at version 2.
  func testTheFileIsAVersion2ListOfEntriesThatNameTheirHosts() async throws {
    let store = store()

    store.record(host: "Example.COM.", header: "max-age=86400; includeSubDomains")
    await store.finishSaves()

    let object = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])

    XCTAssertEqual(Set(object.keys), ["version", "list"])
    XCTAssertEqual(object["version"] as? Int, 2)

    let list = try XCTUnwrap(object["list"] as? [String: Any])

    XCTAssertEqual(Set(list.keys), ["entries"])

    let entries = try XCTUnwrap(list["entries"] as? [[String: Any]])

    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(entries.first?["host"] as? String, "example.com")
    XCTAssertEqual(entries.first?["expires"] as? String, live)
    XCTAssertEqual(entries.first?["includeSubDomains"] as? Bool, true)
  }

  /// Catches a writer that puts any member before `version`. The launch tells a newer file past the
  /// bound from its first member, without the whole read, so every file this build writes starts
  /// with it: a saved list with members this build does not know, and the empty file a clear
  /// leaves.
  func testEveryFileThisBuildWritesNamesItsVersionFirst() async throws {
    try write(#"{"origin":1,"version":2,"list":{"note":2,"entries":[]}}"#)

    let store = store()

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    let saved = try contents()

    XCTAssertTrue(saved.hasPrefix(#"{"version":2,"#), saved)

    let cleared = await store.removeAll()
    let empty = try contents()

    XCTAssertTrue(cleared)
    XCTAssertTrue(empty.hasPrefix(#"{"version":2,"#), empty)
  }

  // MARK: Clear Website Data

  /// Catches a clear that leaves a host on disk: a readable entry, a kept entry, a member this
  /// build does not know, a kept-aside copy, or a leftover staging copy. The file is left as an
  /// empty version 2 file, and the clear succeeds once that write is done.
  func testAClearLeavesNoHostOnDisk() async throws {
    let kept = #"{"expires":"\#(live)","host":"k.example","includeSubDomains":false,"x":1}"#

    try write(version2([kept, entry("a.example")], list: #","n":"l.example""#, top: #","t":1"#))
    try Data("aside.example".utf8).write(to: folder.appending(path: "hsts.kept-1.json"))
    try Data("staged.example".utf8).write(to: folder.appending(path: "hsts.json.tmp-aside"))

    let unrelated = folder.appending(path: "layout.json")

    try Data("keep me".utf8).write(to: unrelated)

    let store = store()
    let cleared = await store.removeAll()

    XCTAssertTrue(cleared)
    XCTAssertEqual(try contents(), #"{"version":2,"list":{"entries":[]}}"#)
    XCTAssertEqual(store.count, 0)

    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()

    XCTAssertEqual(names, ["hsts.json", "hsts.lock", "layout.json"])
  }

  /// Catches a clear that reports success when its write failed beside a newer file past the
  /// bound. The call must report failure, and the file keeps its bytes until a later save
  /// finishes the clear. It writes a 4 MiB file, about 0.3 s. `HSTSFilePendingTests` proves the
  /// owed clear lands.
  func testAClearWhoseWriteFailsBesideAFilePastTheBoundReportsFailure() async throws {
    let text = #"{"version":3,"pad":""# + String(repeating: "p", count: HSTSStore.maxBytes) + #""}"#

    try write(text)

    let store = store()
    let unblock = try blockWrites()
    let cleared = await store.removeAll()

    unblock()

    XCTAssertFalse(cleared, "a clear whose write failed reported success")
    XCTAssertTrue(try contents() == text, "the file lost its bytes")
  }

  /// Catches a clear that reports success when a kept-aside copy could not be removed. The copy is
  /// immutable, so its removal fails while the file's write lands.
  func testAClearWhoseCopyRemovalFailsReportsFailure() async throws {
    let copy = folder.appending(path: "hsts.kept-1.json")

    try Data("aside.example".utf8).write(to: copy)
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: copy.path)
    defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: copy.path) }

    let cleared = await store().removeAll()

    XCTAssertFalse(cleared, "a clear that left a copy reported success")
    XCTAssertEqual(try contents(), #"{"version":2,"list":{"entries":[]}}"#)
  }

  /// Catches a clear that leaves a file from a newer build on disk, or one that is not JSON.
  func testAClearRemovesANewerOrUnreadableFile() async throws {
    for text in [#"{"version":3,"hosts":["n.example"]}"#, "n.example, not json"] {
      try write(text)

      let store = store()

      await store.finishSaves()

      let cleared = await store.removeAll()

      XCTAssertTrue(cleared)
      XCTAssertEqual(try contents(), #"{"version":2,"list":{"entries":[]}}"#)
      XCTAssertTrue(keptCopies.isEmpty)
    }
  }

  // MARK: Two instances

  /// Catches a save that writes its whole list over the file. Another instance's host, saved after
  /// this one loaded, survives this one's next save, and this one then uses it too.
  func testAnEntryAnotherInstanceWroteSurvivesThisInstancesNextSave() async throws {
    let first = store()
    let second = store()

    second.record(host: "b.example", header: "max-age=100")
    await second.finishSaves()

    first.record(host: "a.example", header: "max-age=100")
    await first.finishSaves()

    XCTAssertEqual(Set(try readableHosts()), ["a.example", "b.example"])
    XCTAssertTrue(first.contains(host: "b.example"))
  }

  /// Catches the bug where a second running instance brought back the hosts another instance
  /// cleared. The second instance's next save applies only its own new host.
  func testAClearInOneInstanceSurvivesALaterSaveFromAnother() async throws {
    let first = store()
    let second = store()

    second.record(host: "before.example", header: "max-age=100")
    await second.finishSaves()

    let cleared = await first.removeAll()

    XCTAssertTrue(cleared)

    second.record(host: "after.example", header: "max-age=100")
    await second.finishSaves()

    XCTAssertEqual(try readableHosts(), ["after.example"])
  }

  /// Catches a save that writes over a file another instance moved to a newer version.
  func testASaveThatFindsANewerFileWritesNothing() async throws {
    let store = store()
    let newer = #"{"version":3,"list":{"entries":[]},"hosts":["n.example"]}"#

    try write(newer)

    store.record(host: "c.example", header: "max-age=100")
    await store.finishSaves()

    XCTAssertEqual(try contents(), newer)
    XCTAssertTrue(store.contains(host: "c.example"), "this session lost the host it learned")
  }

  // MARK: The lock and the main thread

  /// Catches a save made on the main thread, or one that runs without the lock. While the test
  /// holds the lock, a record returns at once and the file stays as it was. The save lands when
  /// the lock is let go.
  func testASaveRunsOffTheMainThreadAndWaitsForTheLock() async throws {
    let store = store()
    let lock = try HeldLock(folder.appending(path: "hsts.lock"))

    store.record(host: "c.example", header: "max-age=100")

    XCTAssertTrue(store.contains(host: "c.example"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the save skipped the lock")

    lock.release()
    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["c.example"])
  }

  /// Catches a file moved aside at launch without the lock, or without a second read. The launch
  /// returns while the test holds the lock. The test then puts a good file in the damaged one's
  /// place, as another instance would, and nothing goes aside.
  func testAFileGoesAsideOnlyUnderTheLockAfterItIsReadAgain() async throws {
    try write("not json")

    let lock = try HeldLock(folder.appending(path: "hsts.lock"))
    let store = store()

    XCTAssertEqual(try contents(), "not json", "the file moved while another held the lock")

    try write(version2([entry("a.example")]))
    lock.release()
    await store.finishSaves()

    XCTAssertTrue(keptCopies.isEmpty, "a good file was moved aside")
    XCTAssertEqual(try readableHosts(), ["a.example"])
    XCTAssertTrue(store.contains(host: "a.example"))
  }

  /// Catches a clear that lands before a save issued ahead of it, or a save issued after it landing
  /// first. The three calls queue behind the test's lock in the order they were issued.
  func testSavesAndAClearLandInTheOrderTheyWereIssued() async throws {
    let store = store()
    let lock = try HeldLock(folder.appending(path: "hsts.lock"))

    store.record(host: "before.example", header: "max-age=100")

    let clear = store.scheduleClear()

    store.record(host: "after.example", header: "max-age=100")

    XCTAssertTrue(store.contains(host: "after.example"))
    XCTAssertFalse(store.contains(host: "before.example"))

    lock.release()

    let cleared = await clear.value

    XCTAssertTrue(cleared)

    await store.finishSaves()

    XCTAssertEqual(try readableHosts(), ["after.example"])
    XCTAssertFalse(store.contains(host: "before.example"))
  }
}

/// An exclusive lock the test holds on the store's lock file, through a descriptor of its own.
private final class HeldLock {
  private var descriptor: Int32

  init(_ url: URL) throws {
    descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)

    guard descriptor >= 0, flock(descriptor, LOCK_EX) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func release() {
    guard descriptor >= 0 else { return }

    flock(descriptor, LOCK_UN)
    close(descriptor)
    descriptor = -1
  }

  deinit { release() }
}

/// The reader of the builds before version 2, copied as it was. It decoded a header with the version
/// first, from the whole file, and read the list only at version 1.
private enum OldReader {
  enum Outcome: Equatable {
    case read
    case newer
    case failedAndWouldOverwrite
  }

  private struct Header: Decodable {
    var version: Int
  }

  static func load(_ data: Data) -> Outcome {
    let decoder = JSONDecoder()

    decoder.dateDecodingStrategy = .iso8601

    guard let header = try? decoder.decode(Header.self, from: data) else {
      return .failedAndWouldOverwrite
    }

    return header.version == 1 ? .read : .newer
  }
}
