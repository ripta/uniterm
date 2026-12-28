import Foundation
import XCTest
import os

@testable import AtomicFile

/// The write behind Save As in the map viewer and the screenshot save. Each test names the
/// regression it would catch.
final class FileReplacementTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("file-replacement-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
  }

  private func leftovers() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
      $0.contains(".uniterm-")
    }
  }

  /// Catches a replace that makes the file private to the app, as `AtomicFile.write` does, or one
  /// that drops the permissions the person gave the file.
  func testReplacingKeepsTheFilesPermissions() throws {
    let url = folder.appendingPathComponent("shot.png")
    try Data("old".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)

    try FileReplacement.writeSynchronously(
      Data("new".utf8), to: url, over: .bytes(Data("old".utf8))
    ).get()

    XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
    XCTAssertEqual(try permissions(url), 0o640)
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a new file created private. A file the person chose is theirs, so it takes the
  /// default permissions and not the 0600 of the app's own state.
  func testANewFileIsNotPrivate() throws {
    let url = folder.appendingPathComponent("fresh.png")

    try FileReplacement.writeSynchronously(Data("x".utf8), to: url, over: .nothing).get()

    XCTAssertNotEqual(try permissions(url) & 0o044, 0, "readable beyond its owner by default")
  }

  /// Catches a failed write that damages the earlier file or leaves its temporary file behind. A
  /// folder that refuses new files makes the write fail.
  func testAFailedWriteKeepsTheEarlierFile() throws {
    let url = folder.appendingPathComponent("keep.png")
    try Data("old".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)

    let result = FileReplacement.writeSynchronously(
      Data("new".utf8), to: url, over: .bytes(Data("old".utf8)))

    guard case .failure = result else { return XCTFail("the write into a locked folder passed") }

    XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a declined replace that changes the file, leaves its staged file behind, or reports
  /// success. The bytes are already written beside the file when the replace is declined.
  func testADeclinedReplaceLeavesTheFileAndNoStagedFile() async throws {
    let url = folder.appendingPathComponent("declined.geojson")
    try Data("old".utf8).write(to: url)

    let result = await FileReplacement.write(
      Data("new".utf8), to: url, over: .bytes(Data("old".utf8))
    ) { false }

    guard case .failure(let error) = result, error is FileReplacement.Declined else {
      return XCTFail("the declined replace did not say so: \(result)")
    }

    XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches two saves to one new path that share a temporary name, or one that replaces the file
  /// the other created. Each reports its own result. Exactly one writes, the rest say a file
  /// appeared, the file holds that one write whole, and no temporary file stays.
  func testTwoSavesToOnePathEachReportTheirOwnResult() throws {
    for round in 0..<40 {
      let url = folder.appendingPathComponent("race-\(round).png")
      let payloads = (0..<8).map {
        Data("payload-\($0)-\(String(repeating: "x", count: 4096))".utf8)
      }
      let lock = NSLock()
      nonisolated(unsafe) var results: [Result<Void, any Error>] = []

      DispatchQueue.concurrentPerform(iterations: payloads.count) { index in
        let result = FileReplacement.writeSynchronously(
          payloads[index], to: url, over: .nothing)

        lock.lock()
        results.append(result)
        lock.unlock()
      }

      XCTAssertEqual(results.count, payloads.count)

      let failures = results.compactMap { result -> (any Error)? in
        if case .failure(let error) = result { return error }

        return nil
      }

      XCTAssertEqual(failures.count, payloads.count - 1, "round \(round): \(failures)")

      for error in failures {
        XCTAssertEqual(
          error as? FileReplacement.TargetChanged, .init(appeared: true), "round \(round)")
      }

      XCTAssertTrue(payloads.contains(try Data(contentsOf: url)), "round \(round)")
    }

    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches the async form skipping the swap, since the map viewer and the screenshot save call it.
  func testTheAsyncFormWritesTheFile() async throws {
    let url = folder.appendingPathComponent("async.png")

    try await FileReplacement.write(Data("a".utf8), to: url, over: .nothing).get()

    XCTAssertEqual(try Data(contentsOf: url), Data("a".utf8))
  }

  /// Catches a temporary name that holds the target's name. The default screenshot name runs to
  /// 255 bytes, and a temporary name that adds to it passes NAME_MAX and fails with ENAMETOOLONG
  /// on a name the app suggested. Both a new file and a replaced one must save.
  func testAFileNameOfTheLimitSaves() throws {
    let name = String(repeating: "a", count: 251) + ".png"
    XCTAssertEqual(name.utf8.count, 255)

    let url = folder.appendingPathComponent(name)

    try FileReplacement.writeSynchronously(Data("one".utf8), to: url, over: .nothing).get()
    try FileReplacement.writeSynchronously(
      Data("two".utf8), to: url, over: .bytes(Data("one".utf8))
    ).get()

    XCTAssertEqual(try Data(contentsOf: url), Data("two".utf8))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a save that swaps in a file whose bytes did not reach the disk.
  func testAFlushThatFailsKeepsTheEarlierFile() throws {
    let url = try file("flushed.txt", "old")
    var atTheName: String?

    let result = FileReplacement.writeSynchronously(
      to: url, over: .bytes(Data("old".utf8)), replacingIf: { true },
      flushing: { _ in
        atTheName = try String(contentsOf: url, encoding: .utf8)

        throw POSIXError(.EIO)
      },
      { try $0.write(contentsOf: Data("new".utf8)) })

    guard case .failure = result else { return XCTFail("the unflushed file took the name") }

    XCTAssertEqual(atTheName, "old", "the flush came after the swap")
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "old")
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a save refused on a volume that has no flush, which saved before there was one, and a
  /// failed flush that is taken for a missing one.
  func testAVolumeThatCannotFlushStillSaves() throws {
    for (code, saves) in [
      (ENOTSUP, true), (EOPNOTSUPP, true), (ENOSYS, true), (EINVAL, true), (EIO, false),
      (ENOSPC, false), (EDQUOT, false), (EPERM, false),
    ] {
      let url = try file("synced-\(code).txt", "old")

      let result = FileReplacement.writeSynchronously(
        to: url, over: .bytes(Data("old".utf8)), replacingIf: { true },
        flushing: { descriptor in
          try FileReplacement.flushToDrive(descriptor) { _ in
            errno = code

            return -1
          }
        },
        { try $0.write(contentsOf: Data("new".utf8)) })

      XCTAssertEqual((try? result.get()) != nil, saves, "errno \(code): \(result)")
      XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), saves ? "new" : "old", "\(code)")
    }

    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a save that swaps in a file shorter than what was written to it.
  func testAFileOfTheWrongSizeIsNotSwappedIn() throws {
    let url = try file("short.txt", "old")

    let result = FileReplacement.writeSynchronously(to: url, over: .bytes(Data("old".utf8))) {
      try $0.write(contentsOf: Data("longer".utf8))

      XCTAssertEqual(ftruncate($0.fileDescriptor, 2), 0)
    }

    guard case .failure(let error) = result else { return XCTFail("a cut file took the name") }

    XCTAssertTrue(error.localizedDescription.contains("whole"), error.localizedDescription)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "old")
    XCTAssertEqual(try leftovers(), [])
  }

  // MARK: What a write may replace

  private func file(_ name: String, _ contents: String) throws -> URL {
    let url = folder.appendingPathComponent(name)

    try Data(contents.utf8).write(to: url)

    return url
  }

  /// Writes "mine" over `expected`, with `other` run while the new file is being filled, which is
  /// after the caller looked and before the replacement.
  private func write(
    over expected: FileReplacement.Expected, to url: URL,
    hasExclusiveRename: Bool = true, meanwhile other: () throws -> Void = {}
  ) -> Result<Void, any Error> {
    let unsupported: FileReplacement.ExclusiveRename = { _, _ in ENOTSUP }
    let rename = hasExclusiveRename ? FileReplacement.exclusiveRename : unsupported

    let fill: (FileHandle) throws -> Void = { handle in
      try other()
      try handle.write(contentsOf: Data("mine".utf8))
    }

    return FileReplacement.writeSynchronously(
      to: url, over: expected, replacingIf: { true }, renaming: rename, fill)
  }

  private func assertKept(
    _ result: Result<Void, any Error>, appeared: Bool, _ url: URL, holds contents: String?,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    guard case .failure(let error) = result else {
      return XCTFail("the write went ahead", file: file, line: line)
    }

    XCTAssertEqual(
      error as? FileReplacement.TargetChanged, .init(appeared: appeared), "\(error)", file: file,
      line: line)
    XCTAssertEqual(
      try? String(contentsOf: url, encoding: .utf8), contents, file: file, line: line)
    XCTAssertEqual(try leftovers(), [], file: file, line: line)
  }

  private func seen(_ url: URL) async -> FileReplacement.Expected {
    await FileReplacement.seen(at: url)
  }

  /// Catches a write to a free name that replaces a file which appeared there.
  func testAFileThatAppearsAtAFreeNameIsKept() async throws {
    let url = folder.appendingPathComponent("new.txt")
    let expected = await seen(url)

    XCTAssertEqual(expected, .nothing)

    let result = write(over: expected, to: url) { try Data("theirs".utf8).write(to: url) }

    try assertKept(result, appeared: true, url, holds: "theirs")
  }

  /// Catches a check of the bytes made before the new file is complete, or none, and a comparison
  /// of only the front of a file that grew or shrank.
  func testBytesThatChangedOrWentAreKept() throws {
    for theirs in ["other", "rea", "read and more"] {
      let url = try file("\(theirs).txt", "read")
      let result = write(over: .bytes(Data("read".utf8)), to: url) {
        try Data(theirs.utf8).write(to: url)
      }

      try assertKept(result, appeared: false, url, holds: theirs)
    }

    let gone = try file("gone.txt", "read")
    let result = write(over: .bytes(Data("read".utf8)), to: gone) {
      try FileManager.default.removeItem(at: gone)
    }

    try assertKept(result, appeared: false, gone, holds: nil)
  }

  /// Catches a file that was agreed to unread and then written again in place, or swapped for
  /// another of the same size, and then replaced all the same.
  func testAnAgreedFileThatChangedIsKept() async throws {
    let rewritten = try file("rewritten.txt", "agreed")
    let first = await seen(rewritten)
    let inPlace = write(over: first, to: rewritten) {
      let handle = try FileHandle(forWritingTo: rewritten)

      try handle.seekToEnd()
      try handle.write(contentsOf: Data(" more".utf8))
      try handle.close()
    }

    try assertKept(inPlace, appeared: false, rewritten, holds: "agreed more")

    let swapped = try file("swapped.txt", "agreed")
    let second = await seen(swapped)
    let other = write(over: second, to: swapped) {
      try Data("theirs".utf8).write(to: swapped, options: .atomic)
    }

    try assertKept(other, appeared: false, swapped, holds: "theirs")
  }

  /// Catches an agreed file that went away and left the person unable to save to the free name.
  func testAnAgreedFileThatWentLeavesTheNameFreeToTake() async throws {
    let url = try file("agreed.txt", "agreed")
    let expected = await seen(url)

    try write(over: expected, to: url) { try FileManager.default.removeItem(at: url) }.get()

    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "mine")
  }

  /// Catches a file the caller could not read being replaced after it became readable, or an
  /// unchanged one reported as changed.
  func testAnUnreadableFileIsReplacedOnlyWhileItStaysAsSeen() async throws {
    for becomesReadable in [false, true] {
      let url = try file("locked-\(becomesReadable).txt", "locked")

      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)

      guard case .file(let stamp) = await seen(url) else { return XCTFail("nothing seen") }

      let result = write(over: .unreadable(stamp), to: url) {
        guard becomesReadable else { return }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
      }

      if becomesReadable {
        try assertKept(result, appeared: false, url, holds: "locked")
      } else {
        // The system refuses the replacement too. Its own error reaches the caller, which would
        // otherwise ask about a change that never happened, over and over.
        guard case .failure(let error) = result else { return XCTFail("replaced a locked file") }

        XCTAssertFalse(error is FileReplacement.TargetChanged, "\(error)")
      }
    }
  }

  /// Catches a file written again after the comparison, while the caller's check ran.
  func testAChangeAfterTheComparisonIsKept() async throws {
    for byBytes in [true, false] {
      let url = try file("late-\(byBytes).txt", "read")
      let expected = byBytes ? .bytes(Data("read".utf8)) : await seen(url)

      let result = FileReplacement.writeSynchronously(
        to: url, over: expected,
        replacingIf: {
          _ = try? Data("theirs".utf8).write(to: url)
          return true
        },
        contents("mine"))

      try assertKept(result, appeared: false, url, holds: "theirs")
    }
  }

  // MARK: A pipe at the name

  /// The result of a write over `url`, or nil when it did not return. A write that waits on the pipe
  /// is then let go by an open of the other end, so it ends before the test does.
  private func writeWithoutWaiting(
    over expected: FileReplacement.Expected, to url: URL
  ) -> Result<Void, any Error>? {
    let done = expectation(description: "the write returned")
    let ended = expectation(description: "the write ended")
    let outcome = OSAllocatedUnfairLock<Result<Void, any Error>?>(initialState: nil)

    DispatchQueue.global().async {
      let result = FileReplacement.writeSynchronously(Data("mine".utf8), to: url, over: expected)

      outcome.withLock { $0 = result }
      done.fulfill()
      ended.fulfill()
    }

    guard XCTWaiter().wait(for: [done], timeout: 10) == .completed else {
      let other = open(url.path, O_WRONLY | O_NONBLOCK)

      if other >= 0 { close(other) }

      wait(for: [ended], timeout: 10)

      return nil
    }

    wait(for: [ended], timeout: 10)

    return outcome.withLock { $0 }
  }

  private func isPipe(_ url: URL) -> Bool {
    var status = stat()

    return stat(url.path, &status) == 0 && status.st_mode & S_IFMT == S_IFIFO
  }

  /// Catches a save that opens a pipe to compare its bytes, and waits for a writer that never
  /// comes. It holds the file's turn, so every later save to the path waits behind it.
  func testAPipeDoesNotHoldTheExpectedBytes() throws {
    let pipe = folder.appendingPathComponent("map.geojson")
    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

    let link = folder.appendingPathComponent("link.geojson")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: pipe)

    for url in [pipe, link] {
      for bytes in ["read", ""] {
        let result = try XCTUnwrap(
          writeWithoutWaiting(over: .bytes(Data(bytes.utf8)), to: url), "the write waited")

        guard case .failure(let error) = result else { return XCTFail("replaced a pipe") }

        XCTAssertEqual(error as? FileReplacement.TargetChanged, .init(appeared: false), "\(error)")
      }
    }

    XCTAssertTrue(isPipe(pipe))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches the same wait for a file the caller could not read. Asking again about a pipe cannot
  /// help, so the error is not the one that has a caller ask again.
  func testAPipeSeenAsUnreadableIsLeftAndSaysSo() async throws {
    let pipe = folder.appendingPathComponent("unread.geojson")
    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

    guard case .file(let stamp) = await seen(pipe) else { return XCTFail("nothing seen") }

    let result = try XCTUnwrap(
      writeWithoutWaiting(over: .unreadable(stamp), to: pipe), "the write waited")

    guard case .failure(let error) = result else { return XCTFail("replaced a pipe") }

    XCTAssertFalse(error is FileReplacement.TargetChanged, "\(error)")
    XCTAssertTrue(error.localizedDescription.contains("not a file"), "\(error)")
    XCTAssertTrue(isPipe(pipe))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a file left non-blocking for its read, which fails for one that is kept elsewhere and
  /// has to be fetched first.
  func testAFileOpenedToCompareBlocksOnItsReads() throws {
    let url = folder.appendingPathComponent("map.geojson")
    try Data("read".utf8).write(to: url)

    let handle = try XCTUnwrap(FileReplacement.openRegularFile(url))

    defer { try? handle.close() }

    XCTAssertEqual(fcntl(handle.fileDescriptor, F_GETFL) & O_NONBLOCK, 0)
  }

  // MARK: A folder at the name

  private func isFolder(_ url: URL) -> Bool {
    var status = stat()

    return lstat(url.path, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR
  }

  /// A folder at `name`, holding one file when `holding`.
  private func folder(_ name: String, holding: Bool) throws -> URL {
    let url = self.folder.appendingPathComponent(name)

    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)

    if holding { try Data("kept".utf8).write(to: url.appendingPathComponent("inside")) }

    return url
  }

  /// Catches a write that puts its file where a folder is, which deletes the folder and all it
  /// holds. `seen(at:)` gives `.file` for a folder too, so an agreement to replace a file reaches
  /// one.
  func testAFolderIsNeverReplaced() async throws {
    for (name, holding) in [("plain.geojson", true), ("Package.rtfd", true), ("empty.txt", false)] {
      for unread in [false, true] {
        let url = try folder("\(unread)-\(name)", holding: holding)

        guard case .file(let stamp) = await seen(url) else { return XCTFail("nothing seen") }

        let result = FileReplacement.writeSynchronously(
          Data("mine".utf8), to: url, over: unread ? .unreadable(stamp) : .file(stamp))

        XCTAssertTrue(isFolder(url), "\(name), unread \(unread)")
        XCTAssertEqual(
          (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? ["gone"],
          holding ? ["inside"] : [], "\(name), unread \(unread)")

        assertFolderThere(result, "\(name), unread \(unread)")
      }
    }

    XCTAssertEqual(try leftovers(), [])
  }

  private func assertFolderThere(
    _ result: Result<Void, any Error>, _ message: String, line: UInt = #line
  ) {
    guard case .failure(let error) = result else {
      return XCTFail("\(message): the write passed", line: line)
    }

    XCTAssertTrue(error is FileReplacement.FolderThere, "\(message): \(error)", line: line)
  }

  /// Catches a folder at a name the caller read or saw free being reported as a changed file, which
  /// a caller answers with a question that no answer can settle.
  func testAFolderIsSaidForEveryExpectation() throws {
    let url = try folder("trip.geojson", holding: true)

    for expected in [FileReplacement.Expected.nothing, .bytes(Data("read".utf8))] {
      assertFolderThere(
        FileReplacement.writeSynchronously(Data("mine".utf8), to: url, over: expected),
        "\(expected)")
    }

    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a folder that takes the file's place while the caller's check runs, after the
  /// comparison passed.
  func testAFolderPutThereAfterTheComparisonIsKept() async throws {
    for agreed in [false, true] {
      let url = try file("late-folder-\(agreed).txt", "read")
      let expected = agreed ? await seen(url) : .bytes(Data("read".utf8))

      let result = FileReplacement.writeSynchronously(
        to: url, over: expected,
        replacingIf: {
          _ = try? FileManager.default.removeItem(at: url)
          _ = try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
          return true
        },
        contents("mine"))

      assertFolderThere(result, "agreed \(agreed)")
      XCTAssertTrue(isFolder(url))
    }
  }

  /// Catches a link to a folder taken for the folder, or a write through it that reaches what the
  /// folder holds. The system refuses to put a file in such a link's place.
  func testALinkToAFolderLeavesTheFolderAndTheLink() async throws {
    let target = try folder("target", holding: true)
    let link = self.folder.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    guard case .file(let stamp) = await seen(link) else { return XCTFail("nothing seen") }

    XCTAssertFalse(stamp.isFolder)

    for expected in [
      FileReplacement.Expected.file(stamp), .unreadable(stamp), .bytes(Data()), .nothing,
    ] {
      let result = FileReplacement.writeSynchronously(Data("mine".utf8), to: link, over: expected)

      guard case .failure = result else { return XCTFail("\(expected): the write passed") }

      XCTAssertEqual(
        try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["inside"])
    }
  }

  // MARK: Two writes at once

  /// A fill that writes `text`.
  private func contents(_ text: String) -> (FileHandle) throws -> Void {
    { handle in try handle.write(contentsOf: Data(text.utf8)) }
  }

  /// Starts a second write over `url` while the first sits between its check and its replacement,
  /// and returns both results. The second is let run until it ends, or until it finds the target
  /// held.
  private func overlapping(_ url: URL, _ other: URL) -> (
    first: Result<Void, any Error>, second: Result<Void, any Error>, secondWaited: Bool
  ) {
    let moved = DispatchSemaphore(value: 0)
    let done = DispatchGroup()
    nonisolated(unsafe) var second: Result<Void, any Error>?
    nonisolated(unsafe) var waited = false
    nonisolated(unsafe) let secondFill = contents("second")

    let first = FileReplacement.writeSynchronously(
      to: url, over: .bytes(Data("old".utf8)),
      replacingIf: {
        done.enter()
        DispatchQueue.global().async {
          second = FileReplacement.writeSynchronously(
            to: other, over: .bytes(Data("old".utf8)), replacingIf: { true },
            waiting: {
              waited = true
              moved.signal()
            }, secondFill)
          moved.signal()
          done.leave()
        }
        moved.wait()

        return true
      },
      contents("first"))

    done.wait()

    return (first, second!, waited)
  }

  /// Catches two writes over one file that both succeed, so the second silently replaces the
  /// first. The two spell the file in the same way, through a link to its folder, and in another
  /// case, which names the same entry on a volume that folds case.
  func testOfTwoWritesOverOneFileOnlyOneSucceedsHoweverItIsSpelled() throws {
    let link = folder.appendingPathComponent("linked")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

    var spellings = ["same", "link"]

    if FileManager.default.fileExists(atPath: folder.path.uppercased()) { spellings.append("case") }

    for spelling in spellings {
      let url = try file("\(spelling).txt", "old")
      let other: URL

      switch spelling {
      case "link": other = link.appendingPathComponent("\(spelling).txt")
      case "case": other = folder.appendingPathComponent("\(spelling.uppercased()).TXT")
      default: other = url
      }

      let results = overlapping(url, other)

      XCTAssertTrue(results.secondWaited, spelling)
      XCTAssertNoThrow(try results.first.get(), spelling)

      guard case .failure(let error) = results.second else {
        XCTFail("\(spelling): both writes succeeded")
        continue
      }

      XCTAssertEqual(error as? FileReplacement.TargetChanged, .init(appeared: false), spelling)
      XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "first", spelling)
    }

    XCTAssertEqual(try leftovers(), [])
    XCTAssertEqual(TargetLocks.shared.count, 0, "a finished write left its lock behind")
  }

  /// Catches one lock for every file, which lets a write stuck on a dead mount hold up all others.
  func testAWriteDoesNotWaitForAWriteToAnotherFile() throws {
    let url = try file("held.txt", "old")
    let other = try file("free.txt", "old")

    let results = overlapping(url, other)

    XCTAssertFalse(results.secondWaited)
    XCTAssertNoThrow(try results.first.get())
    XCTAssertNoThrow(try results.second.get())
  }

  // MARK: A write that fails

  /// Catches a full disk or a refused permission that says only that the file could not be saved.
  func testAFailedMoveGivesItsReason() throws {
    let cases: [(Int32, CocoaError.Code)] = [
      (ENOSPC, .fileWriteOutOfSpace), (EDQUOT, .fileWriteOutOfSpace),
      (EACCES, .fileWriteNoPermission), (EPERM, .fileWriteNoPermission),
      (EROFS, .fileWriteVolumeReadOnly), (EIO, .fileWriteUnknown),
    ]
    let unknown = CocoaError(.fileWriteUnknown).localizedDescription

    for (code, expected) in cases {
      let url = folder.appendingPathComponent("failed-\(code).txt")
      let result = FileReplacement.writeSynchronously(
        to: url, over: .nothing, replacingIf: { true }, renaming: { _, _ in code },
        contents("mine"))

      guard case .failure(let error) = result else { return XCTFail("\(code) passed") }

      XCTAssertEqual((error as? CocoaError)?.code, expected, "\(code)")
      XCTAssertNotEqual(error.localizedDescription, unknown, "\(code)")
    }

    XCTAssertEqual(try leftovers(), [])
  }

  /// What a rename over the claimed name finds, on a volume with no exclusive rename.
  private func writeOverClaim(
    to url: URL, _ rename: @escaping FileReplacement.ExclusiveRename
  ) -> Result<Void, any Error> {
    FileReplacement.writeSynchronously(
      to: url, over: .nothing, replacingIf: { true }, renaming: { _, _ in ENOTSUP },
      overClaim: rename,
      contents("mine"))
  }

  /// Catches a failed rename that leaves the empty file it claimed the name with.
  func testAFailedRenameRemovesItsEmptyClaim() {
    let url = folder.appendingPathComponent("claimed.txt")

    XCTAssertThrowsError(try writeOverClaim(to: url) { _, _ in EIO }.get())
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  /// Catches a cleanup after a failed rename that deletes what another program put at the name,
  /// whether a file written over the claim, a file swapped for it, or a folder.
  func testAFailedRenameDeletesNothingItDidNotMake() throws {
    for theirs in ["written", "swapped", "folder"] {
      let url = folder.appendingPathComponent("\(theirs).txt")
      let result = writeOverClaim(to: url) { _, target in
        switch theirs {
        case "written":
          try? Data("theirs".utf8).write(to: target)
        case "swapped":
          try? Data().write(to: target, options: .atomic)
        default:
          try? FileManager.default.removeItem(at: target)
          try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
          try? Data("theirs".utf8).write(to: target.appendingPathComponent("inside"))
        }

        return EIO
      }

      XCTAssertThrowsError(try result.get(), theirs)
      XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), theirs)
    }

    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a rename that reports a failure after it moved the file, whose finished file is then
  /// deleted.
  func testAFinishedFileAtTheNameIsKeptWhateverTheRenameReports() throws {
    let url = folder.appendingPathComponent("moved.txt")

    try writeOverClaim(to: url) { from, to in
      _ = FileReplacement.plainRename(from, to)
      return EIO
    }.get()

    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "mine")
  }

  /// Catches a volume with no exclusive rename, as ExFAT, that can then not save to a new name, or
  /// saves by replacing whatever is there.
  func testAVolumeWithNoExclusiveRenameStillNeverReplaces() throws {
    let free = folder.appendingPathComponent("free.txt")

    try write(over: .nothing, to: free, hasExclusiveRename: false).get()

    XCTAssertEqual(try String(contentsOf: free, encoding: .utf8), "mine")
    XCTAssertNotEqual(try permissions(free) & 0o044, 0)

    let taken = folder.appendingPathComponent("taken.txt")
    let result = write(over: .nothing, to: taken, hasExclusiveRename: false) {
      try Data("theirs".utf8).write(to: taken)
    }

    try assertKept(result, appeared: true, taken, holds: "theirs")
  }
}
