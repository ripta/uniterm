import Darwin
import Foundation
import LookupWire
import Synchronization
import XCTest

@testable import LookupServing

/// The file system calls themselves, with no helper and no profile.
final class LookupOperationsTests: XCTestCase {
  private let operations = SystemLookups()
  private var folder = ""

  override func setUpWithError() throws {
    folder = try scratchFolder(self)

    XCTAssertEqual(mkdir(folder + "/inner", 0o700), 0)
    try Data("hello".utf8).write(to: URL(fileURLWithPath: folder + "/inner/notes.txt"))
    XCTAssertEqual(symlink("inner/notes.txt", folder + "/to-file"), 0)
    XCTAssertEqual(symlink("inner", folder + "/to-folder"), 0)
  }

  private func path(_ text: String) throws -> LookupPath {
    try XCTUnwrap(LookupPath(text))
  }

  /// Catches a link followed to what it leads to, which can be on a drive that no longer answers.
  func testALinkIsReportedAsItself() throws {
    for name in ["to-file", "to-folder"] {
      let info = try operations.info(path(folder + "/" + name)).get()

      XCTAssertEqual(info.kind, .link, name)
      XCTAssertEqual(
        info.linkTarget, Data((name == "to-file" ? "inner/notes.txt" : "inner").utf8), name)
      XCTAssertNil(info.contentType, name)
    }
  }

  /// Catches a link in the middle of a path followed, or a last one followed by a call that needs
  /// what it leads to.
  func testNoLookupFollowsALink() throws {
    let through = try path(folder + "/to-folder/notes.txt")
    let linkedFolder = try path(folder + "/to-folder")
    let linkedFile = try path(folder + "/to-file")
    let loop = LookupFailure.posix(ELOOP)

    XCTAssertEqual(operations.info(through).failure, loop)
    XCTAssertEqual(
      operations.list(linkedFolder, opened: { _ in true }, wanted: { true }) { _ in }, loop)
    XCTAssertEqual(operations.open(linkedFile).failure, loop)
    XCTAssertEqual(operations.open(through).failure, loop)
    XCTAssertEqual(operations.watch(.file, linkedFile) {}.failure, loop)
    XCTAssertEqual(operations.makeBookmark(through).failure, loop)
  }

  /// Catches a resolved bookmark that names a precomposed file by its decomposed form, which a
  /// volume that tells the two apart would not find.
  func testAResolvedBookmarkNamesAFileByItsStoredBytes() throws {
    for name in ["\u{e9}", "u\u{308}"] {
      let made = folder + "/inner/" + name

      close(open(made, O_WRONLY | O_CREAT, 0o600))

      let bookmark = try operations.makeBookmark(path(made)).get()

      XCTAssertEqual(
        try operations.resolveBookmark(bookmark).get().path.bytes, Data(made.utf8), name)
    }
  }
}

/// What one listing gave.
private struct Listed {
  var realPath: LookupPath?
  var batches: [[LookupEntry]] = []
  var failure: LookupFailure?

  var entries: [LookupEntry] {
    batches.joined().sorted { $0.name.lexicographicallyPrecedes($1.name) }
  }
}

extension LookupOperationsTests {
  private func list(_ text: String, with operations: SystemLookups = SystemLookups()) throws
    -> Listed
  {
    var listed = Listed()

    let opened: (LookupPath?) -> Bool = {
      listed.realPath = $0
      return true
    }

    let wanted: () -> Bool = { true }

    listed.failure = operations.list(try path(text), opened: opened, wanted: wanted) {
      listed.batches.append($0)
    }

    return listed
  }

  /// Catches a link followed, a package not told apart from a folder, a link's size taken from what
  /// it leads to, and a real path that is not the open folder's.
  func testAListingSaysWhatEachNameItselfIs() throws {
    XCTAssertEqual(mkdir(folder + "/Tool.app", 0o700), 0)

    let listed = try list(folder)

    XCTAssertNil(listed.failure)
    XCTAssertEqual(listed.realPath, try path(folder))
    XCTAssertEqual(
      listed.entries.map(\.name),
      ["Tool.app", "inner", "to-file", "to-folder"].map { Data($0.utf8) })
    XCTAssertEqual(listed.entries.map(\.kind), [.folder, .folder, .link, .link])
    XCTAssertEqual(
      listed.entries.map(\.contentType),
      ["com.apple.application-bundle", "public.folder", nil, nil])
    XCTAssertEqual(listed.entries.map { $0.details?.size }.suffix(2), [15, 5])
    XCTAssertTrue(listed.entries.allSatisfy { $0.details != nil })
  }

  /// Catches a mount point looked at, which asks the server mounted on it, and so a folder that
  /// holds one waiting on a server that no longer answers.
  func testAMountPointIsListedFromTheMountTableAndNeverLookedAt() throws {
    var operations = SystemLookups()
    let looked = Mutex<[Data]>([])
    let mounted = Data((folder + "/inner").utf8)

    operations.mounts = {
      [
        MountedVolume(
          mountPoint: mounted, source: Data("server:/x".utf8), fileSystemType: "nfs",
          identifier: 9, isLocal: false)
      ]
    }
    operations.status = { descriptor, name, found, flags in
      looked.withLock { $0.append(Data(String(cString: name).utf8)) }

      return fstatat(descriptor, name, found, flags)
    }

    let listed = try list(folder, with: operations)

    XCTAssertEqual(
      listed.entries.first, LookupEntry(name: Data("inner".utf8), kind: .folder))
    XCTAssertEqual(
      looked.withLock { $0.sorted { $0.lexicographicallyPrecedes($1) } },
      ["to-file", "to-folder"].map { Data($0.utf8) })
  }

  /// Catches a large folder sent in one message.
  func testAListingComesInBatches() throws {
    for number in 0..<(LookupProtocol.maxBatchEntries + 1) {
      close(open(folder + "/inner/\(number)", O_WRONLY | O_CREAT, 0o600))
    }

    let listed = try list(folder + "/inner")

    XCTAssertEqual(listed.batches.count, 2)
    XCTAssertEqual(listed.entries.count, LookupProtocol.maxBatchEntries + 2)
  }

  /// Catches a read that fails part way and passes for a short folder.
  func testAReadThatFailsPartWayIsAFailure() throws {
    var operations = SystemLookups()
    let reads = Mutex(0)

    operations.nextEntry = { stream in
      let number = reads.withLock {
        $0 += 1
        return $0
      }

      guard number <= 3 else {
        errno = EIO
        return nil
      }

      return readdir(stream)
    }

    XCTAssertEqual(try list(folder, with: operations).failure, .posix(EIO))
  }

  /// Catches a folder that cannot be opened reading as an empty one, and one that can be listed but
  /// not searched showing as empty, since no name in it can be looked at.
  func testAFolderThatCannotBeOpenedOrSearchedIsNotAnEmptyOne() throws {
    XCTAssertEqual(chmod(folder + "/inner", 0o400), 0)
    addTeardownBlock { [folder] in _ = chmod(folder + "/inner", 0o700) }

    let unsearchable = try list(folder + "/inner")

    XCTAssertNil(unsearchable.failure)
    XCTAssertEqual(
      unsearchable.entries,
      [LookupEntry(name: Data("notes.txt".utf8), kind: .regularFile)])

    XCTAssertEqual(chmod(folder + "/inner", 0), 0)
    XCTAssertEqual(try list(folder + "/inner").failure, .posix(EACCES))
    XCTAssertEqual(try list(folder + "/gone").failure, .posix(ENOENT))
  }

  /// Catches names read for a listing nobody lets go on.
  func testNoNameIsReadWhenTheListingIsNotToGoOn() throws {
    var operations = SystemLookups()

    operations.nextEntry = { _ in
      XCTFail("a name was read")
      return nil
    }

    XCTAssertNil(
      operations.list(try path(folder), opened: { _ in false }, wanted: { true }) { _ in
        XCTFail("a batch was given")
      })
  }

  private func reach(
    _ text: String, _ names: [String], with operations: SystemLookups = SystemLookups(),
    wanted: () -> Bool = { true }
  ) throws -> Result<[Int], LookupReachFailure> {
    operations.reach(try path(text), names: names.map { Data($0.utf8) }, wanted: wanted)
  }

  /// Catches a link followed, which can be on a drive that no longer answers, and a name that is
  /// gone or refused read as one that did not answer.
  func testAReachNamesTheLinksAndLooksPastNone() throws {
    XCTAssertEqual(try reach(folder, ["inner", "to-file", "gone", "to-folder"]).get(), [1, 3])
  }

  /// Catches a folder that can be searched and not read refused, whose files AppKit can read.
  func testAReachNeedsNoRightToReadTheFolder() throws {
    XCTAssertEqual(chmod(folder, 0o100), 0)
    addTeardownBlock { [folder] in _ = chmod(folder, 0o700) }

    XCTAssertEqual(try reach(folder, ["inner", "to-file"]).get(), [1])

    // With no right to search it either, each name is refused, which is an answer.
    XCTAssertEqual(chmod(folder, 0), 0)
    XCTAssertEqual(try reach(folder, ["inner", "to-file"]).get(), [])
  }

  /// Catches a mount point or a link looked past, which asks the server it leads to. The folder is
  /// looked at, and its names by their whole paths, so what is looked at is recorded.
  func testAReachNeverTouchesAMountPointAndFollowsNoLink() throws {
    var operations = SystemLookups()
    let looked = Mutex<[(path: String, follows: Bool)]>([])
    let mounted = Data((folder + "/inner").utf8)

    operations.mounts = {
      [
        MountedVolume(
          mountPoint: mounted, source: Data("server:/x".utf8), fileSystemType: "nfs",
          identifier: 9, isLocal: false)
      ]
    }
    operations.status = { descriptor, name, found, flags in
      let follows = flags & AT_SYMLINK_NOFOLLOW == 0 || flags & AT_SYMLINK_NOFOLLOW_ANY == 0
      looked.withLock { $0.append((String(cString: name), follows)) }

      return fstatat(descriptor, name, found, flags)
    }

    XCTAssertEqual(try reach(folder, ["inner", "to-folder"], with: operations).get(), [0, 1])
    XCTAssertEqual(looked.withLock { $0.map(\.path) }, [folder + "/to-folder"])
    XCTAssertEqual(looked.withLock { $0.map(\.follows) }, [false])
  }

  /// Catches a folder that is now a link looked into, and a folder that is gone or a file passing
  /// for one whose names answered.
  func testAReachLooksAtTheFolderFirst() throws {
    for (path, name, code) in [
      ("/to-folder", "notes.txt", ELOOP), ("/inner/notes.txt", "a", ENOTDIR),
      ("/gone", "a", ENOENT),
      ("/to-folder/x", "a", ELOOP),
    ] {
      XCTAssertEqual(
        try reach(folder + path, [name]).failure, LookupReachFailure(failure: .posix(code)), path)
    }
  }

  /// Catches a file whose drive did not answer passing for one that did.
  func testAReachStopsAtAFailureThatSaysNothingAboutTheFile() throws {
    for code in [EIO, ESTALE, ETIMEDOUT, ELOOP] {
      var operations = SystemLookups()
      let looks = Mutex(0)

      operations.status = { _, _, _, _ in
        looks.withLock { $0 += 1 }
        errno = code

        return -1
      }

      // A loop is a link on the folder's path, so it says nothing of the name.
      XCTAssertEqual(
        try reach(folder, ["inner", "to-file"], with: operations).failure,
        LookupReachFailure(row: code == ELOOP ? nil : 0, failure: .posix(code)), "\(code)")
      XCTAssertEqual(looks.withLock { $0 }, 1, "\(code)")
    }
  }

  /// Catches the failure of a later name laid to the folder or to the first name.
  func testAReachSaysWhichNameFailed() throws {
    var operations = SystemLookups()

    operations.status = { descriptor, name, found, flags in
      guard String(cString: name).hasSuffix("/to-file") else {
        return fstatat(descriptor, name, found, flags)
      }

      errno = EIO

      return -1
    }

    XCTAssertEqual(
      try reach(folder, ["inner", "to-file"], with: operations).failure,
      LookupReachFailure(row: 1, failure: .posix(EIO)))
  }

  /// Catches a check nobody waits for that goes on, and so holds its place for a whole slow drag.
  func testAReachStopsBetweenTwoNamesOnceUnwanted() throws {
    var operations = SystemLookups()
    let looks = Mutex(0)

    operations.status = { descriptor, name, found, flags in
      looks.withLock { $0 += 1 }

      return fstatat(descriptor, name, found, flags)
    }

    _ = try reach(folder, ["inner", "to-file", "to-folder"], with: operations) {
      looks.withLock { $0 < 1 }
    }

    XCTAssertEqual(looks.withLock { $0 }, 1)
  }

  /// Catches a file that is gone read as anything but not there, and a failure that says nothing
  /// about a file read as not there.
  func testOnlyAMissingFileIsNotThere() throws {
    let made = folder + "/inner/notes.txt"
    let bookmark = try operations.makeBookmark(path(made)).get()

    XCTAssertEqual(unlink(made), 0)
    XCTAssertEqual(operations.resolveBookmark(bookmark).failure, .posix(ENOENT))
    XCTAssertEqual(operations.resolveBookmark(Data("junk".utf8)).failure, .posix(EFTYPE))
  }

  /// Catches a file on a volume that is not mounted read as gone, since the system reports both
  /// the same way.
  func testAFileOnAVolumeThatIsNotMountedIsNotCalledGone() throws {
    let made = folder + "/inner/notes.txt"
    let bookmark = try operations.makeBookmark(path(made)).get()
    var elsewhere = operations

    elsewhere.mounts = { [] }
    XCTAssertEqual(unlink(made), 0)
    XCTAssertEqual(elsewhere.resolveBookmark(bookmark).failure, .posix(ENXIO))
  }

  /// Catches a code the system gave under its own error being replaced.
  func testAPOSIXCodeUnderAnErrorIsPassedOn() {
    let under = NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))
    let error = NSError(
      domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError,
      userInfo: [NSUnderlyingErrorKey: under])

    XCTAssertEqual(
      SystemLookups.bookmarkFailure(error, volume: "/", mounts: []), .posix(ETIMEDOUT))
  }
}

extension Result {
  fileprivate var failure: Failure? {
    if case .failure(let failure) = self { return failure }

    return nil
  }
}
