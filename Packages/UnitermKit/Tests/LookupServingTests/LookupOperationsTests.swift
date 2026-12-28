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
      operations.list(linkedFolder, of: nil, opened: { _ in true }, wanted: { true }) { _ in }, loop
    )
    XCTAssertEqual(operations.open(linkedFile).failure, loop)
    XCTAssertEqual(operations.open(linkedFolder).failure, loop)
    XCTAssertEqual(operations.open(through).failure, loop)

    // A link at a watched name is watched as itself, and one on the way is refused.
    let watched = operations.nameWatch(through, retire: { $0() }, report: { _ in })
    let watchedLink = operations.nameWatch(linkedFile, retire: { $0() }, report: { _ in })
    defer {
      watched.stop()
      watchedLink.stop()
    }

    XCTAssertEqual(watched.arm(), loop)
    XCTAssertNil(watchedLink.arm())
    XCTAssertEqual(operations.makeBookmark(through).failure, loop)
  }

  /// Catches a bookmark of a link that names the link's target.
  func testABookmarkOfALinkNamesTheLink() throws {
    let link = folder + "/to-file"
    let bookmark = try operations.makeBookmark(path(link)).get()

    XCTAssertEqual(try operations.resolveBookmark(bookmark).get().path.text, link)
  }

  /// Catches a file in a Trash not said to be in one, and a file that may not be opened losing
  /// where it is, which would read as a bookmark that leads nowhere.
  func testAFoundFileSaysWhetherItIsInATrashEvenWhenItMayNotBeOpened() throws {
    let made = folder + "/inner/notes.txt"
    let trashed = folder + "/.Trash/notes.txt"
    let bookmark = try operations.makeBookmark(path(made)).get()

    XCTAssertFalse(try operations.resolveBookmark(bookmark).get().isInTrash)

    XCTAssertEqual(mkdir(folder + "/.Trash", 0o700), 0)
    XCTAssertEqual(rename(made, trashed), 0)

    let found = try operations.resolveBookmark(bookmark).get()

    XCTAssertEqual(found.path.text, trashed)
    XCTAssertTrue(found.isInTrash)

    var refused = operations

    refused.openFound = { _ in .failure(.posix(EPERM)) }

    let unopened = try refused.resolveBookmark(bookmark).get()

    XCTAssertEqual(unopened.path.text, trashed)
    XCTAssertTrue(unopened.isInTrash)

    refused.openFound = { _ in .failure(.posix(EIO)) }

    XCTAssertEqual(refused.resolveBookmark(bookmark).failure, .posix(EIO))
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
  private func identity(_ text: String) throws -> LookupFolderID {
    let info = try operations.info(path(text)).get()

    return LookupFolderID(device: info.device, inode: info.inode)
  }

  /// Catches a member read from a folder that took the listed one's path, and a folder that is gone
  /// reported as a missing file.
  func testAMemberOpensOnlyThroughTheFolderItNames() throws {
    let inner = folder + "/inner"
    let listed = try identity(inner)
    let member = try path(inner + "/notes.txt")

    let opened = try operations.openMember(member, of: listed).get()
    let descriptor = try XCTUnwrap(opened.descriptor)

    defer { Darwin.close(descriptor) }

    XCTAssertEqual(opened.facts.info.kind, .regularFile)
    XCTAssertFalse(opened.facts.passesFolder)

    XCTAssertEqual(rename(inner, folder + "/moved"), 0)
    XCTAssertEqual(operations.openMember(member, of: listed).failure, .otherFolder)

    XCTAssertEqual(mkdir(inner, 0o700), 0)
    try Data("other".utf8).write(to: URL(fileURLWithPath: inner + "/notes.txt"))
    XCTAssertEqual(operations.openMember(member, of: listed).failure, .otherFolder)
  }

  /// Catches a member that is a link followed by the open, or one that is no file opened.
  func testAMemberThatIsALinkOrNoFileIsRefused() throws {
    let listed = try identity(folder)

    XCTAssertEqual(
      operations.openMember(try path(folder + "/to-file"), of: listed).failure, .posix(ELOOP))
    XCTAssertEqual(
      operations.openMember(try path(folder + "/inner"), of: listed).failure,
      .notRegularFile(.folder))
    XCTAssertEqual(
      operations.openMember(try path(folder + "/gone"), of: listed).failure, .posix(ENOENT))
  }

  /// Catches a listing that reads the names of a folder that took the listed one's path.
  func testAListingOfAnotherFolderReadsNoName() throws {
    let inner = folder + "/inner"
    let listed = try identity(inner)

    XCTAssertEqual(rename(inner, folder + "/moved"), 0)
    XCTAssertEqual(mkdir(inner, 0o700), 0)

    var read = false
    let failure = operations.list(
      try path(inner), of: listed,
      opened: { _ in
        read = true
        return true
      }, wanted: { true }, batch: { _ in read = true })

    XCTAssertEqual(failure, .otherFolder)
    XCTAssertFalse(read)
  }
}

extension LookupOperationsTests {
  /// Catches facts that are not the opened file's own, or a real path that is not where it is.
  func testAnOpenedFileComesWithItsOwnFacts() throws {
    let asked = try path(folder + "/inner/notes.txt")
    let opened = try operations.open(asked).get()
    let descriptor = try XCTUnwrap(opened.descriptor)
    var found = stat()

    defer { close(descriptor) }

    XCTAssertEqual(fstat(descriptor, &found), 0)
    XCTAssertEqual(opened.facts.info, try operations.info(asked).get())
    XCTAssertEqual(opened.facts.info.inode, found.st_ino)
    XCTAssertEqual(opened.facts.info.contentType, "public.plain-text")
    XCTAssertEqual(opened.facts.realPath, asked)
    XCTAssertEqual(fcntl(descriptor, F_GETFL) & (O_ACCMODE | O_NONBLOCK), O_RDONLY)
  }

  /// Catches a folder passed open, refused, or unanswered for want of a right to read it.
  func testAFolderIsAnsweredWithItsFactsAndNoDescriptor() throws {
    let asked = try path(folder + "/inner")

    for mode: mode_t in [0o700, 0o100, 0] {
      XCTAssertEqual(chmod(asked.text ?? "", mode), 0)

      let opened = try operations.open(asked).get()

      XCTAssertNil(opened.descriptor, "\(mode)")
      XCTAssertEqual(opened.facts.info.kind, .folder, "\(mode)")
      XCTAssertEqual(opened.facts.info.contentType, "public.folder", "\(mode)")
      // Search permission is all a folder's open asks, so one that may only be searched has its
      // path. One that may not be opened at all has none.
      XCTAssertEqual(opened.facts.realPath, mode == 0 ? nil : asked, "\(mode)")
    }

    XCTAssertEqual(chmod(asked.text ?? "", 0o700), 0)
  }

  /// Catches a held folder passed without its descriptor, or opened through a link that stands
  /// where the folder was.
  func testAHeldFolderComesWithItsDescriptorAndALinkToOneDoesNot() throws {
    let asked = try path(folder + "/inner")
    let opened = try operations.openHeld(asked).get()
    let descriptor = try XCTUnwrap(opened.descriptor)
    var found = stat()

    defer { close(descriptor) }

    XCTAssertTrue(opened.facts.passesFolder)
    XCTAssertEqual(fstat(descriptor, &found), 0)
    XCTAssertEqual(found.st_mode & S_IFMT, S_IFDIR)
    XCTAssertEqual(found.st_ino, opened.facts.info.inode)
    XCTAssertEqual(opened.facts.realPath, asked)

    XCTAssertEqual(symlink(folder + "/inner", folder + "/alias"), 0)
    XCTAssertEqual(operations.openHeld(try path(folder + "/alias")).failure, .posix(ELOOP))
  }

  /// Catches a folder that turned into a file handed on, or called missing, and a file that turned
  /// into a folder refused. The look is told the other kind, as if the name was swapped after it.
  func testANameThatChangesBetweenFileAndFolderUnderTheOpen() throws {
    var operations = SystemLookups()
    let file = folder + "/inner/notes.txt"
    let inner = folder + "/inner"

    operations.status = { descriptor, _, found, flags in
      fstatat(descriptor, inner, found, flags)
    }

    XCTAssertEqual(operations.open(try path(file)).failure, .posix(EAGAIN))

    operations.status = { descriptor, _, found, flags in
      fstatat(descriptor, file, found, flags)
    }

    let opened = try operations.open(try path(inner)).get()

    XCTAssertEqual(opened.facts.info.kind, .folder)
    XCTAssertNil(opened.descriptor)
  }

  /// Catches a FIFO, a device, or a socket opened although the look at its name said what it is.
  func testOnlyARegularFileIsOpened() throws {
    XCTAssertEqual(mkfifo(folder + "/pipe", 0o600), 0)
    try makeSocket(folder + "/socket")

    // An open of a socket fails with a code of its own, so the answer shows that none was made.
    for (asked, kind) in [
      (folder + "/pipe", LookupKind.fifo), ("/dev/null", .characterDevice),
      (folder + "/socket", .socket),
    ] {
      XCTAssertEqual(
        operations.open(try path(asked)).failure, .notRegularFile(kind), asked)
    }
  }

  /// Catches a name that turns into a FIFO between the look and the open waiting for a writer, or
  /// passed on.
  func testANameThatBecomesAFIFOUnderTheOpenIsRefusedWithoutWaiting() throws {
    var operations = SystemLookups()
    let pipe = folder + "/pipe"

    XCTAssertEqual(mkfifo(pipe, 0o600), 0)

    let file = folder + "/inner/notes.txt"

    operations.status = { descriptor, _, found, flags in
      fstatat(descriptor, file, found, flags)
    }

    XCTAssertEqual(operations.open(try path(pipe)).failure, .notRegularFile(.fifo))
  }

  /// Catches facts read by the name, which another file has taken since the look at it.
  func testTheFactsAreThoseOfTheFileThatWasOpened() throws {
    var operations = SystemLookups()
    let asked = folder + "/inner/notes.txt"
    let other = folder + "/inner/other"

    XCTAssertTrue(
      FileManager.default.createFile(atPath: other, contents: Data("longer than it was".utf8)))

    operations.status = { descriptor, name, found, flags in
      let looked = fstatat(descriptor, name, found, flags)

      XCTAssertEqual(rename(other, asked), 0)

      return looked
    }

    let opened = try operations.open(try path(asked)).get()
    let descriptor = try XCTUnwrap(opened.descriptor)

    defer { close(descriptor) }

    XCTAssertEqual(opened.facts.info.size, 18)
  }

  private func link(_ text: String, with operations: SystemLookups = SystemLookups()) throws
    -> LookupLink?
  {
    operations.link(on: try path(folder + text))
  }

  /// Where the names of `folder` end, so a test can count from there.
  private var depth: Int {
    MountPaths.components(Data(folder.utf8)).count
  }

  /// Catches a link said to be somewhere else, or one looked past.
  func testTheFirstLinkOfAPathIsToldByItsPlace() throws {
    XCTAssertEqual(
      try link("/to-folder/notes.txt"), LookupLink(name: depth, target: Data("inner".utf8)))
    XCTAssertEqual(
      try link("/to-file"), LookupLink(name: depth, target: Data("inner/notes.txt".utf8)))
    XCTAssertEqual(symlink("x", folder + "/inner/again"), 0)
    XCTAssertEqual(
      try link("/to-folder/again/y"), LookupLink(name: depth, target: Data("inner".utf8)))
    XCTAssertNil(try link("/inner/notes.txt"))
    XCTAssertNil(try link("/gone/x"))
    XCTAssertNil(try link("/inner/../to-file"))
  }

  /// Catches a search that follows a link, looks past the first one, looks at a mount point, or
  /// goes on into a second drive.
  func testTheSearchForALinkFollowsNothingAndTouchesNoMountPoint() throws {
    var operations = SystemLookups()
    let looked = Mutex<[(path: String, follows: Bool)]>([])
    let mounted = Data((folder + "/inner").utf8)
    let volume = MountedVolume(
      mountPoint: mounted, source: Data("server:/x".utf8), fileSystemType: "nfs", identifier: 9,
      isLocal: false)

    operations.mounts = { [volume] }
    operations.status = { descriptor, name, found, flags in
      let follows = flags & AT_SYMLINK_NOFOLLOW == 0 || flags & AT_SYMLINK_NOFOLLOW_ANY == 0
      looked.withLock { $0.append((String(cString: name), follows)) }

      return fstatat(descriptor, name, found, flags)
    }

    XCTAssertEqual(symlink("x", folder + "/inner/again"), 0)
    XCTAssertEqual(
      try link("/inner/again/further", with: operations),
      LookupLink(name: depth + 1, target: Data("x".utf8)))

    let seen = looked.withLock { $0 }

    XCTAssertEqual(seen.last?.path, folder + "/inner/again")
    XCTAssertFalse(seen.contains { $0.path == folder + "/inner" || $0.follows })

    let second = MountedVolume(
      mountPoint: Data((folder + "/inner/deeper").utf8), source: Data("server:/y".utf8),
      fileSystemType: "nfs", identifier: 10, isLocal: false)
    let automount = MountedVolume(
      mountPoint: mounted, source: Data("map".utf8), fileSystemType: "autofs", identifier: 11,
      isLocal: true)

    for table in [[volume, second], [automount]] {
      looked.withLock { $0 = [] }
      operations.mounts = { table }

      XCTAssertNil(try link("/inner/deeper/again", with: operations))
      XCTAssertEqual(looked.withLock { $0.count }, 0)
    }
  }

  private func list(_ text: String, with operations: SystemLookups = SystemLookups()) throws
    -> Listed
  {
    var listed = Listed()

    let opened: (LookupPath?) -> Bool = {
      listed.realPath = $0
      return true
    }

    let wanted: () -> Bool = { true }

    listed.failure = operations.list(try path(text), of: nil, opened: opened, wanted: wanted) {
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
      operations.list(try path(folder), of: nil, opened: { _ in false }, wanted: { true }) { _ in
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

  /// Catches a file that is gone read as anything but not there, and a bookmark that the system
  /// cannot read taken for a drive that did not answer.
  func testOnlyAMissingFileIsNotThere() throws {
    let made = folder + "/inner/notes.txt"
    let bookmark = try operations.makeBookmark(path(made)).get()

    XCTAssertEqual(unlink(made), 0)
    XCTAssertEqual(operations.resolveBookmark(bookmark).failure, .posix(ENOENT))

    for damaged in [Data("junk".utf8), bookmark.prefix(bookmark.count / 2), Data(count: 1024)] {
      XCTAssertEqual(operations.resolveBookmark(damaged).failure, .posix(EILSEQ))
    }
  }

  /// Catches a failure that says nothing about a bookmark or its file read as an answer.
  func testAnUnknownFailureSaysNothingAboutTheFile() {
    let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)

    XCTAssertEqual(
      SystemLookups.bookmarkFailure(error, volume: "/", mounts: []), .posix(EFTYPE))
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
