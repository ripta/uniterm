import Darwin
import Foundation
import LookupWire
import XCTest

/// The helper under its read-only profile. Every lookup runs through a running helper, which
/// applies the profile before it reads a message. `make test-helper-sandbox` runs these against the
/// helper built into the app, and the package tests against the package's build.
final class LookupHelperSandboxTests: XCTestCase {
  private var folder = ""
  private var helper: RunningHelper!

  override func setUpWithError() throws {
    folder = try scratchFolder(self)
    helper = try RunningHelper(self)

    try Data("hello".utf8).write(to: URL(fileURLWithPath: folder + "/notes.txt"))
    XCTAssertEqual(mkdir(folder + "/inner", 0o700), 0)
    XCTAssertEqual(symlink("notes.txt", folder + "/link"), 0)
  }

  private func path(_ text: String) throws -> LookupPath {
    try XCTUnwrap(LookupPath(text))
  }

  private func ask(_ message: LookupAppMessage) throws -> LookupIncoming {
    try helper.channel.send(message)

    return try helper.channel.receive()
  }

  private func info(_ text: String) throws -> LookupInfo {
    let reply = try ask(.info(request: 1, path: try path(text))).message

    guard case .info(_, let info) = reply else {
      XCTFail("\(text) gave \(reply)")
      throw POSIXError(.EIO)
    }

    return info
  }

  /// Catches a profile that stops a folder's names from being read.
  func testAFolderIsListed() throws {
    var entries: [LookupEntry] = []

    try helper.channel.send(.list(request: 1, watch: 0, path: try path(folder)))
    XCTAssertEqual(
      try helper.channel.receive().message,
      .folder(request: 1, realPath: try path(folder), isWatched: false))

    while true {
      switch try helper.channel.receive().message {
      case .entries(_, let batch):
        entries += batch

      case .listed:
        let sorted = entries.sorted { $0.name.lexicographicallyPrecedes($1.name) }

        XCTAssertEqual(sorted.map(\.name), ["inner", "link", "notes.txt"].map { Data($0.utf8) })
        XCTAssertEqual(sorted.map(\.kind), [.folder, .link, .regularFile])
        XCTAssertEqual(sorted.map(\.contentType), ["public.folder", nil, nil])
        XCTAssertEqual(sorted.last?.details?.size, 5)
        return

      case let other:
        return XCTFail("\(other)")
      }
    }
  }

  /// Catches a listing that loses or repeats names at a batch's edge.
  func testAFolderPastOneBatchIsListedWhole() throws {
    let many = folder + "/inner"
    let count = LookupProtocol.maxBatchEntries * 2 + 1

    for index in 0..<count {
      let descriptor = open("\(many)/\(index)", O_WRONLY | O_CREAT, 0o600)

      XCTAssertGreaterThanOrEqual(descriptor, 0)
      close(descriptor)
    }

    var names: [Data] = []
    var batches = 0

    try helper.channel.send(.list(request: 1, watch: 0, path: try path(many)))
    _ = try helper.channel.receive()

    while case .entries(_, let batch) = try helper.channel.receive().message {
      names += batch.map(\.name)
      batches += 1
    }

    XCTAssertEqual(Set(names).count, count)
    XCTAssertEqual(names.count, count)
    XCTAssertEqual(batches, 3)
  }

  /// Catches a profile that stops the look at a drag's files.
  func testADragsFilesAreLookedAt() throws {
    let names = ["inner", "link", "notes.txt", "gone"].map { Data($0.utf8) }

    XCTAssertEqual(
      try ask(.reach(request: 1, folder: try path(folder), names: names)).message,
      .reached(request: 1, elsewhere: [1]))
  }

  /// Catches a profile that hides file types, which come from the system's type database.
  func testFileTypesAreRead() throws {
    let file = try info(folder + "/notes.txt")

    XCTAssertEqual(file.kind, .regularFile)
    XCTAssertEqual(file.size, 5)
    XCTAssertNil(file.linkTarget)
    XCTAssertEqual(file.contentType, "public.plain-text")

    let link = try info(folder + "/link")

    XCTAssertEqual(link.kind, .link)
    XCTAssertEqual(link.linkTarget, Data("notes.txt".utf8))
    XCTAssertNil(link.contentType)
    XCTAssertEqual(try info(folder + "/inner").contentType, "public.folder")
    XCTAssertEqual(
      try info("/System/Applications/Calculator.app").contentType,
      "com.apple.application-bundle")
  }

  /// Catches a folder watch that hears nothing for a name stored precomposed.
  func testAWatchOnAPrecomposedFolderSeesAChange() throws {
    let made = folder + "/\u{e9}"

    XCTAssertEqual(made.withCString { mkdir($0, 0o700) }, 0)

    try assertFolderWatchSees(made) {
      try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/\u{e9}/new"))
    }
  }

  /// Catches the helper reading a name in another normalization than the one it was asked for.
  func testADecomposedNameIsListedAsItsOwnBytes() throws {
    let name = Data("e\u{301}".utf8)
    let made = try XCTUnwrap(LookupPath(bytes: Data("\(folder)/inner/".utf8) + name))

    XCTAssertEqual(made.withCString { mkdir($0, 0o700) }, 0)
    try helper.channel.send(
      .list(request: 1, watch: 0, path: try path(folder + "/inner")))
    _ = try helper.channel.receive()

    guard case .entries(_, let entries) = try helper.channel.receive().message else {
      return XCTFail("no entries")
    }

    XCTAssertEqual(entries.map(\.name), [name])
  }

  /// A listing that is given a watch number sets the watch up.
  private func assertFolderWatchSees(_ watched: String, change: () throws -> Void) throws {
    XCTAssertEqual(
      try ask(.list(request: 7, watch: 9, path: try path(watched))).message,
      .folder(request: 7, realPath: try path(watched), isWatched: true))

    listing: while true {
      switch try helper.channel.receive().message {
      case .entries: continue
      case .listed: break listing
      case let other: return XCTFail("\(other)")
      }
    }

    try change()

    XCTAssertEqual(try helper.channel.receive().message, .changed(watch: 9))
  }

  /// Catches a profile that stops FSEvents.
  func testAFolderWatchSeesAChange() throws {
    // An entry of the watched folder itself. Nothing deeper is told of.
    try assertFolderWatchSees(folder) {
      try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/new"))
    }
  }

  /// Catches a profile that stops the watch of a name from seeing a write.
  func testAFileWatchSeesAChange() throws {
    XCTAssertEqual(
      try ask(.watch(request: 7, watch: 9, path: try path(folder + "/notes.txt"))).message,
      .watching(request: 7))

    try Data("more".utf8).write(to: URL(fileURLWithPath: folder + "/notes.txt"))

    XCTAssertEqual(try helper.channel.receive().message, .changed(watch: 9))
  }

  /// Catches a profile that stops the watch of a name from seeing the name come, and the folder
  /// go.
  func testAWatchOfAMissingNameSeesItAppear() throws {
    XCTAssertEqual(
      try ask(.watch(request: 7, watch: 9, path: try path(folder + "/inner/later"))).message,
      .watching(request: 7))

    close(open(folder + "/inner/later", O_WRONLY | O_CREAT, 0o600))
    XCTAssertEqual(try helper.channel.receive().message, .changed(watch: 9))

    try FileManager.default.removeItem(atPath: folder + "/inner")

    var reply = try helper.channel.receive().message

    while reply == .changed(watch: 9) { reply = try helper.channel.receive().message }

    XCTAssertEqual(reply, .unwatched(watch: 9))
  }

  /// Catches a helper left at the limit it was started with, which about a hundred watches use up.
  func testAHelperStartedWithALowLimitHoldsHundredsOfWatches() throws {
    // A shell lowers its own limit and then becomes the helper. The test process keeps its limit,
    // which counts every descriptor that any earlier test still holds.
    let lowered = folder + "/lowered"
    let script = """
      #!/bin/sh
      ulimit -S -n 256 || exit 1
      exec '\(RunningHelper.executable.path)' "$@"

      """

    try Data(script.utf8).write(to: URL(fileURLWithPath: lowered))
    XCTAssertEqual(chmod(lowered, 0o700), 0)

    let limited = try RunningHelper(self, executable: URL(fileURLWithPath: lowered))

    for request in 1...UInt64(300) {
      let file = folder + "/\(request)"
      XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: Data()))

      try limited.channel.send(.watch(request: request, watch: request, path: try path(file)))

      let reply = try limited.channel.receive().message

      guard reply == .watching(request: request) else {
        return XCTFail("watch \(request): \(reply)")
      }
    }
  }

  /// Catches a profile that stops a bookmark from being made or followed.
  func testABookmarkFindsAMovedFile() throws {
    let made = try ask(.makeBookmark(request: 1, path: try path(folder + "/notes.txt"))).message

    guard case .bookmark(_, let bookmark) = made else { return XCTFail("\(made)") }

    XCTAssertEqual(rename(folder + "/notes.txt", folder + "/inner/moved.txt"), 0)

    let found = try ask(.resolveBookmark(request: 2, bookmark: bookmark)).message

    guard case .resolved(_, let moved, _, let isInTrash) = found else {
      return XCTFail("\(found)")
    }

    XCTAssertEqual(moved, try path(folder + "/inner/moved.txt"))
    XCTAssertFalse(isInTrash)
  }

  /// Catches a profile under which the system cannot say that a file is in a Trash.
  func testABookmarkOfAFileMovedIntoATrashSaysSo() throws {
    let made = try ask(.makeBookmark(request: 1, path: try path(folder + "/notes.txt"))).message

    guard case .bookmark(_, let bookmark) = made else { return XCTFail("\(made)") }

    XCTAssertEqual(mkdir(folder + "/.Trash", 0o700), 0)
    XCTAssertEqual(rename(folder + "/notes.txt", folder + "/.Trash/notes.txt"), 0)

    let found = try ask(.resolveBookmark(request: 2, bookmark: bookmark)).message

    guard case .resolved(_, _, _, let isInTrash) = found else { return XCTFail("\(found)") }

    XCTAssertTrue(isInTrash)
  }

  /// Catches a profile under which only a file on the temporary folder's own volume is found. The
  /// helper has to be asked about a bookmark it did not make, since one it made is found from what
  /// the process already holds. The Preboot volume is on every Mac, and is not the data volume.
  func testABookmarkToAFileOnAnotherVolumeIsFound() throws {
    let preboot = "/System/Volumes/Preboot"
    let file = try XCTUnwrap(
      try FileManager.default.contentsOfDirectory(atPath: preboot)
        .map { "\(preboot)/\($0)/boot/active" }
        .first { FileManager.default.isReadableFile(atPath: $0) })
    let bookmark = try URL(fileURLWithPath: file).bookmarkData()

    var there = stat()
    var here = stat()

    XCTAssertEqual(stat(file, &there), 0)
    XCTAssertEqual(stat(folder, &here), 0)
    XCTAssertNotEqual(there.st_dev, here.st_dev)

    let found = try ask(.resolveBookmark(request: 2, bookmark: bookmark)).message

    guard case .resolved(_, let resolved, _, _) = found else { return XCTFail("\(found)") }

    XCTAssertEqual(resolved, try path(file))
  }

  /// Catches a file on a detached disk called gone, and a profile under which the helper cannot
  /// tell that its volume is not mounted.
  func testABookmarkOnADetachedDiskCouldNotBeChecked() throws {
    let image = folder + "/disk.dmg"
    let mountPoint = folder + "/disk"

    try Self.hdiutil(
      "create", "-quiet", "-size", "4m", "-fs", "HFS+", "-volname", "Detached", image)
    XCTAssertEqual(mkdir(mountPoint, 0o700), 0)
    try Self.hdiutil("attach", "-quiet", "-nobrowse", "-mountpoint", mountPoint, image)
    addTeardownBlock { try? Self.hdiutil("detach", "-quiet", "-force", mountPoint) }

    try Data("x".utf8).write(to: URL(fileURLWithPath: mountPoint + "/file"))

    let bookmark = try URL(fileURLWithPath: mountPoint + "/file").bookmarkData()

    try Self.hdiutil("detach", "-quiet", "-force", mountPoint)

    XCTAssertEqual(
      try ask(.resolveBookmark(request: 2, bookmark: bookmark)).message,
      .failed(request: 2, failure: .posix(ENXIO)))
  }

  private static func hdiutil(_ arguments: String...) throws {
    let process = Process()

    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else { throw POSIXError(.EIO) }
  }

  /// Catches a profile that stops an open or a read of the file's facts, and a file that does not
  /// reach uniterm open.
  func testAFileIsPassedOpen() throws {
    let opened = try ask(.open(request: 3, path: try path(folder + "/notes.txt")))

    guard case .opened(3, let facts) = opened.message else {
      return XCTFail("\(opened.message)")
    }

    XCTAssertEqual(facts.info.kind, .regularFile)
    XCTAssertEqual(facts.info.size, 5)
    XCTAssertEqual(facts.info.contentType, "public.plain-text")
    XCTAssertEqual(facts.realPath, try path(folder + "/notes.txt"))

    let file = try XCTUnwrap(opened.file)

    XCTAssertEqual(try file.read(upTo: 8, at: 0), Data("hello".utf8))
    XCTAssertEqual(file.withDescriptor { fcntl($0, F_GETFL) & O_ACCMODE }, O_RDONLY)
  }

  /// Catches an open of a FIFO that waits for a writer and keeps a worker, and a folder passed
  /// open or refused.
  func testAFIFOIsRefusedAndAFolderComesWithNoFile() throws {
    XCTAssertEqual(mkfifo(folder + "/pipe", 0o600), 0)

    XCTAssertEqual(
      try ask(.open(request: 1, path: try path(folder + "/pipe"))).message,
      .failed(request: 1, failure: .notRegularFile(.fifo)))

    // An open of a socket fails with a code of its own, so the answer shows that none was made.
    try makeSocket(folder + "/socket")
    XCTAssertEqual(
      try ask(.open(request: 3, path: try path(folder + "/socket"))).message,
      .failed(request: 3, failure: .notRegularFile(.socket)))

    let opened = try ask(.open(request: 2, path: try path(folder)))

    guard case .opened(2, let facts) = opened.message else {
      return XCTFail("\(opened.message)")
    }

    XCTAssertEqual(facts.info.kind, .folder)
    XCTAssertEqual(facts.realPath, try path(folder))
    XCTAssertNil(opened.file)
  }

  /// Catches a profile that stops the search for a link.
  func testALinkOnTheWayIsSaidByItsPlace() throws {
    let asked = folder + "/link/further"
    let reply = try ask(.open(request: 1, path: try path(asked))).message
    let names = MountPaths.components(Data(asked.utf8))

    guard case .linked(1, let link) = reply else { return XCTFail("\(reply)") }

    XCTAssertEqual(link.name, names.count - 2)
  }

  private func probe(control: Bool) throws -> (status: Int32, output: String) {
    try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/existing"))

    let process = Process()
    let pipe = Pipe()

    process.executableURL = RunningHelper.executable
    process.arguments = ["--probe-sandbox", folder] + (control ? ["--control"] : [])
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()

    let data = pipe.fileHandleForReading.readDataToEndOfFile()

    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  private static let denied = [
    "write", "create", "mkdir", "rename", "chmod", "unlink", "connect", "spawn", "signal",
    "preference-write", "preference-daemon", "pasteboard", "security-server", "keychain-daemon",
    "url-session-daemon", "disk-service",
    "open-app", "apple-events", "launchd-job",
  ]

  private static let allowed = [
    "read", "file-types-service", "file-events-service", "volume-service",
  ]

  /// What the probe's preference holds, read by this process.
  private func probePreference() -> String? {
    let domain = "dev.uniterm.lookup-probe" as CFString

    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

    return CFPreferencesCopyValue(
      "probe" as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
  }

  /// Catches a probe that always says denied. With no profile, every attempt gets through.
  func testTheProbeReportsEachAttemptAllowedWithNoProfile() throws {
    let result = try probe(control: true)

    for name in Self.allowed + Self.denied {
      XCTAssertTrue(result.output.contains("\(name): allowed"), result.output)
    }
  }

  /// Catches a profile that lets the helper write, reach the network, start a program, or signal
  /// another process.
  func testTheProfileAllowsReadingAndDeniesTheRest() throws {
    let result = try probe(control: false)

    for name in Self.allowed {
      XCTAssertTrue(result.output.contains("\(name): allowed"), result.output)
    }

    XCTAssertNil(probePreference(), "the preference was written")

    for name in Self.denied {
      XCTAssertTrue(result.output.contains("\(name): denied"), result.output)
    }

    XCTAssertEqual(result.status, 0, result.output)
  }
}
