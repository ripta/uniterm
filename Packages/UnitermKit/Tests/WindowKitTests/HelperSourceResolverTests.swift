import Foundation
import HelperHost
import LookupPool
import LookupTestSupport
import LookupWire
import SourceAccess
import XCTest

@testable import WindowKit

private struct NoHelper: LookupHelperStarting {
  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    throw WireError.io(ENOENT)
  }
}

/// The app's way of finding a viewer's file again, against the real helper.
final class HelperSourceResolverTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    let made = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-source-\(UUID().uuidString)")

    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)

    let real = try XCTUnwrap(realpath(made.path, nil))

    defer { free(real) }

    folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  /// Catches an answer of the helper read wrongly on its way to a viewer: a new bookmark, a moved
  /// file, and a file moved into a Trash.
  func testAMovedFileIsFollowedAndOneInATrashIsNot() async throws {
    let sources = HelperSourceResolver.resolver(over: liveLookupPool())
    let file = folder.appendingPathComponent("a.csv")

    try Data("a\n".utf8).write(to: file)

    let first = try await sources.resolve(path: file.path, bookmark: nil).get()
    let stored = try XCTUnwrap(first.bookmark)
    let again = try await sources.resolve(path: file.path, bookmark: stored).get()

    let renewed = await sources.renewedBookmark(of: again)

    XCTAssertEqual(renewed, stored)

    let moved = folder.appendingPathComponent("b.csv")

    try FileManager.default.moveItem(at: file, to: moved)

    let followed = try await sources.resolve(
      path: file.path, bookmark: stored, followsIntoTrash: false
    ).get()

    XCTAssertEqual(followed.movedFrom, moved.path)

    let trash = folder.appendingPathComponent(".Trash")

    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
    try FileManager.default.moveItem(at: moved, to: trash.appendingPathComponent("b.csv"))

    let refused = await sources.resolve(path: file.path, bookmark: stored, followsIntoTrash: false)

    XCTAssertEqual(refused, .failure(.trashed(path: file.path)))
  }

  /// Catches a bookmark that the system cannot read taken for one whose drive did not answer.
  func testADamagedBookmarkLeadsNowhere() async {
    let sources = HelperSourceResolver.resolver(over: liveLookupPool())
    let path = folder.appendingPathComponent("gone.csv").path

    let found = await sources.resolve(path: path, bookmark: Data("junk".utf8))

    XCTAssertEqual(found, .failure(.missing(path: path)))
  }

  /// Catches a damaged bookmark kept for good beside a file that is there.
  func testADamagedBookmarkOfAFileThatIsThereIsMadeAgain() async throws {
    let sources = HelperSourceResolver.resolver(over: liveLookupPool())
    let file = folder.appendingPathComponent("a.csv")
    let damaged = Data("junk".utf8)

    try Data("a\n".utf8).write(to: file)

    let shown = try await sources.resolve(path: file.path, bookmark: damaged).get()
    let renewed = await sources.renewedBookmark(of: shown)

    XCTAssertNotNil(renewed)
    XCTAssertNotEqual(renewed, damaged)
  }

  /// Catches a bookmark whose volume is not there, which the helper could not check, read as one
  /// that leads nowhere. The volume is a small disk image, and the test skips where `hdiutil`
  /// cannot create or attach one.
  func testABookmarkOnAVolumeThatIsGoneIsNotAMissingFile() async throws {
    let image = folder.appendingPathComponent("gone.dmg").path
    let mount = folder.appendingPathComponent("mnt")

    try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
    try hdiutil(["create", "-size", "8m", "-fs", "APFS", "-volname", "ugone", image])
    try hdiutil(["attach", "-nobrowse", "-mountpoint", mount.path, image])

    let mounted = mount.path
    var isMounted = true

    defer { if isMounted { try? hdiutil(["detach", "-force", mounted]) } }

    let sources = HelperSourceResolver.resolver(over: liveLookupPool())
    let file = mount.appendingPathComponent("a.csv")

    try Data("a\n".utf8).write(to: file)

    let stored = try await sources.resolve(path: file.path, bookmark: nil).get().bookmark

    try hdiutil(["detach", "-force", mounted])
    isMounted = false

    let found = await sources.resolve(path: file.path, bookmark: try XCTUnwrap(stored))

    guard case .failure(.unchecked) = found else { return XCTFail("\(found)") }
  }

  private func hdiutil(_ arguments: [String]) throws {
    let process = Process()

    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
      throw XCTSkip("hdiutil \(arguments[0]) failed with \(process.terminationStatus)")
    }
  }

  /// Catches a lookup that could not be made told as a missing file.
  func testAHelperThatCannotStartLeavesThePathUnchecked() async {
    let sources = HelperSourceResolver.resolver(over: LookupPool(starter: NoHelper()))

    let found = await sources.resolve(path: "/tmp/a.csv", bookmark: Data([1]))

    XCTAssertEqual(
      found,
      .failure(
        .unchecked(
          path: "/tmp/a.csv", reason: "The lookup helper could not start. Relaunch uniterm.")
      ))
  }
}
