import Darwin
import Foundation
import LookupWire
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
    XCTAssertEqual(operations.list(linkedFolder, wanted: { true }) { _ in }, loop)
    XCTAssertEqual(operations.open(linkedFile).failure, loop)
    XCTAssertEqual(operations.open(through).failure, loop)
    XCTAssertEqual(operations.watch(.folder, linkedFolder) {}.failure, loop)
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

extension LookupOperationsTests {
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
