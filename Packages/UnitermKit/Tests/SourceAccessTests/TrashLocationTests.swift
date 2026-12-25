import Foundation
import XCTest

@testable import SourceAccess

/// Which files are in a Trash, and how a bookmark that leads into one is answered. The system's
/// own moves are tried where the host allows them. iCloud Drive's Trash is checked by its path
/// alone, since a test has no iCloud account.
final class TrashLocationTests: XCTestCase {
  private func bookmark(of file: URL) throws -> Data {
    try file.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  /// Catches a Trash of one of the three kinds that is taken for an ordinary folder, and an
  /// ordinary folder with a like name taken for a Trash.
  func testTheUsersAVolumesAndICloudDrivesTrashAreTrashes() {
    let trashed = [
      "/Users/someone/.Trash/a.geojson",
      "/Volumes/Disk/.Trashes/501/a.geojson",
      "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/.Trash/a.geojson",
      "/Users/someone/Library/Mobile Documents/.Trash/folder/a.geojson",
    ]
    let ordinary = [
      "/Users/someone/Trash/a.geojson",
      "/Users/someone/.Trashed/a.geojson",
      "/Users/someone/maps/.Trash.geojson",
    ]

    for path in trashed {
      XCTAssertTrue(TrashLocation.holds(URL(fileURLWithPath: path)), path)
    }

    for path in ordinary {
      XCTAssertFalse(TrashLocation.holds(URL(fileURLWithPath: path)), path)
    }
  }

  /// Catches a bookmark followed into a Trash by a caller that refuses it, one no longer followed
  /// by a caller that does not, and a refusal of a path that already named a file in a Trash.
  func testOnlyAMoveIntoATrashFromElsewhereIsRefused() throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("a.csv", "a\n")
    let stored = try bookmark(of: file)
    let folder = scratch.url.appendingPathComponent(".Trash")
    let trashed = folder.appendingPathComponent("a.csv")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try FileManager.default.moveItem(at: file, to: trashed)

    XCTAssertThrowsError(
      try SourceResolver.resolveBlocking(
        path: file.path, bookmark: stored, followsIntoTrash: false
      ).get()
    ) { error in
      XCTAssertEqual(error as? SourceAccessError, .trashed(path: file.path))
    }

    let followed = try SourceResolver.resolveBlocking(path: file.path, bookmark: stored).get()
    XCTAssertEqual(followed.file.resolvingSymlinksInPath().path, trashed.path)

    let renamed = folder.appendingPathComponent("b.csv")
    let inside = try bookmark(of: trashed)

    try FileManager.default.moveItem(at: trashed, to: renamed)

    let within = try SourceResolver.resolveBlocking(
      path: trashed.path, bookmark: inside, followsIntoTrash: false
    ).get()
    XCTAssertEqual(within.file.resolvingSymlinksInPath().path, renamed.path)
  }

  /// Catches a file opened from a Trash through a link to its folder, and renamed there, that is
  /// reported as moved to the Trash.
  func testAFileOpenedFromATrashThroughALinkWasNotMovedThere() throws {
    let scratch = try Scratch(self)
    let folder = scratch.url.appendingPathComponent(".Trash")
    let link = scratch.url.appendingPathComponent("folder")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

    let file = folder.appendingPathComponent("a.csv")
    let path = link.appendingPathComponent("a.csv").path

    try Data("a\n".utf8).write(to: file)

    let stored = try XCTUnwrap(
      try SourceResolver.resolveBlocking(path: path, bookmark: nil).get().bookmark)
    let renamed = folder.appendingPathComponent("b.csv")

    try FileManager.default.moveItem(at: file, to: renamed)

    let found = try SourceResolver.resolveBlocking(
      path: path, bookmark: stored, followsIntoTrash: false
    ).get()

    XCTAssertEqual(found.file.resolvingSymlinksInPath().path, renamed.path)
  }

  /// Catches a link to a file in a Trash that is reported as moved there once the file is renamed.
  /// The bookmark of such a link names the link, so the file reads as missing.
  func testALinkToAFileRenamedWithinATrashIsNotReportedAsMovedThere() throws {
    let scratch = try Scratch(self)
    let folder = scratch.url.appendingPathComponent(".Trash")
    let file = folder.appendingPathComponent("a.csv")
    let link = scratch.url.appendingPathComponent("link.csv")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("a\n".utf8).write(to: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    let stored = try XCTUnwrap(
      try SourceResolver.resolveBlocking(path: link.path, bookmark: nil).get().bookmark)

    try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("b.csv"))

    XCTAssertThrowsError(
      try SourceResolver.resolveBlocking(
        path: link.path, bookmark: stored, followsIntoTrash: false
      ).get()
    ) { error in
      XCTAssertEqual(error as? SourceAccessError, .missing(path: link.path))
    }
  }

  /// Moves `file` to the Trash the system picks for it, and checks what becomes of a bookmark of it.
  /// Skips where the host moves nothing to a Trash for a test.
  private func assertTheSystemsMoveIsKnown(_ file: URL) throws {
    let stored = try bookmark(of: file)
    var moved: NSURL?

    do {
      try FileManager.default.trashItem(at: file, resultingItemURL: &moved)
    } catch {
      throw XCTSkip("this host moves nothing to the Trash for a test: \(error)")
    }

    let trashed = try XCTUnwrap(moved as URL?)
    // Only the one file this test put there, and a failure to take it out fails the test.
    addTeardownBlock { try FileManager.default.removeItem(at: trashed) }

    XCTAssertTrue(TrashLocation.holds(trashed), trashed.path)
    XCTAssertThrowsError(
      try SourceResolver.resolveBlocking(
        path: file.path, bookmark: stored, followsIntoTrash: false
      ).get(), trashed.path
    ) { error in
      XCTAssertEqual(error as? SourceAccessError, .trashed(path: file.path), trashed.path)
    }
  }

  /// Runs only where the process may read the user's Trash, since it could not take its file out
  /// again otherwise.
  func testTheSystemsMoveToTheUsersTrashIsKnown() throws {
    let trash = try FileManager.default.url(
      for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false)

    do {
      _ = try FileManager.default.contentsOfDirectory(atPath: trash.path)
    } catch {
      throw XCTSkip(
        "this process may not read the user's Trash, so it puts nothing there: \(error)")
    }

    let scratch = try Scratch(self)

    try assertTheSystemsMoveIsKnown(
      try scratch.write("uniterm-\(UUID().uuidString).csv", "a\n"))
  }

  /// A volume of its own has a Trash of its own. The test makes one in a small disk image, and
  /// skips where `hdiutil` cannot create or attach it.
  func testTheSystemsMoveToAVolumesTrashIsKnown() throws {
    let scratch = try Scratch(self)
    let image = scratch.url.appendingPathComponent("trash.dmg").path
    let mount = scratch.url.appendingPathComponent("mnt")

    try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)

    try Self.hdiutil(["create", "-size", "8m", "-fs", "APFS", "-volname", "utrash", image])
    try Self.hdiutil(["attach", "-nobrowse", "-mountpoint", mount.path, image])

    // Teardown blocks run last first, so the volume goes before the folder that holds it.
    let mounted = mount.path
    addTeardownBlock { try? Self.hdiutil(["detach", "-force", mounted]) }

    let file = mount.appendingPathComponent("a.csv")

    try Data("a\n".utf8).write(to: file)
    try assertTheSystemsMoveIsKnown(file)
  }

  private static func hdiutil(_ arguments: [String]) throws {
    let process = Process()

    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice

    do {
      try process.run()
    } catch {
      throw XCTSkip("hdiutil could not run: \(error)")
    }

    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
      throw XCTSkip("hdiutil \(arguments[0]) failed with \(process.terminationStatus)")
    }
  }
}
