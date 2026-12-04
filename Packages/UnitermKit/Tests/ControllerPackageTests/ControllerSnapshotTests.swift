import ControllerTestSupport
import CryptoKit
import Darwin
import Foundation
import XCTest

@testable import ControllerPackage

/// A run's private copy of a package: what it refuses, and that nothing done to the source after
/// the command's read changes what it holds. The app reads no source folder, so the copy is made
/// from the bytes the command read.
final class ControllerSnapshotTests: XCTestCase {
  private var runs: URL!

  override func setUpWithError() throws {
    runs = try ControllerFixtures.temporaryFolder().appendingPathComponent("runs")
  }

  override func tearDown() {
    ControllerSnapshot.removeStale(in: runs)
  }

  private func snapshot(_ package: URL) throws -> ControllerSnapshot {
    try ControllerFixtures.snapshot(of: package, in: runs)
  }

  private func assertRefused(
    _ package: URL, saying fragment: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try snapshot(package), file: file, line: line) { error in
      XCTAssertTrue("\(error)".contains(fragment), "\(error)", file: file, line: line)
    }

    let left = (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []

    XCTAssertEqual(left, [], "a refused snapshot left a folder", file: file, line: line)
  }

  private func mode(_ url: URL) -> mode_t {
    var info = stat()

    _ = lstat(url.path, &info)

    return info.st_mode & 0o777
  }

  /// Catches a snapshot that holds more or less than the listed files, one whose files or folders
  /// stay writable, or one whose identity differs from the shared fixture's.
  func testASnapshotHoldsExactlyTheListedFilesReadOnly() throws {
    let made = try snapshot(ControllerFixtures.package("janet-hello"))

    XCTAssertEqual(made.controller.identity.version, ControllerFixtures.Hello.version)
    XCTAssertEqual(
      made.controller.identity.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)

    let held = try FileManager.default.subpathsOfDirectory(atPath: made.directory.path).sorted()

    XCTAssertEqual(
      held, ["controller.json", "controller.sig", "lib", "lib/greet.janet", "main.janet"])
    XCTAssertEqual(mode(made.directory), 0o500, "the snapshot folder")
    XCTAssertEqual(mode(made.directory.appendingPathComponent("lib")), 0o500, "its lib folder")
    XCTAssertEqual(mode(made.directory.appendingPathComponent("main.janet")), 0o400)
    XCTAssertEqual(mode(runs), 0o700)

    let loaded = try ControllerSnapshot.load(
      at: made.directory.path, version: made.controller.descriptor.versionDigest)

    XCTAssertEqual(
      loaded.files.mapValues { Data(SHA256.hash(data: $0)).hex }, ControllerFixtures.Hello.files)

    made.remove()

    XCTAssertFalse(FileManager.default.fileExists(atPath: made.directory.path))
  }

  /// Catches a package whose listed file is a link, whose folder is a link, or that holds a FIFO,
  /// a missing file, or a file the descriptor does not list.
  func testLinksSpecialFilesMissingAndUnlistedFilesFailClosed() throws {
    let main = Data("(print 1)\n".utf8)
    let builder = ControllerPackageBuilder(files: ["main.janet": main, "lib/a.janet": main])

    let linkedFile = try builder.write()
    let outside = linkedFile.deletingLastPathComponent().appendingPathComponent("outside.janet")

    try main.write(to: outside)
    try FileManager.default.removeItem(at: linkedFile.appendingPathComponent("lib/a.janet"))
    try FileManager.default.createSymbolicLink(
      at: linkedFile.appendingPathComponent("lib/a.janet"), withDestinationURL: outside)
    assertRefused(linkedFile, saying: "lib/a.janet is a link")

    let linkedFolder = try builder.write()
    let elsewhere = linkedFolder.deletingLastPathComponent().appendingPathComponent("elsewhere")

    try FileManager.default.moveItem(
      at: linkedFolder.appendingPathComponent("lib"), to: elsewhere)
    try FileManager.default.createSymbolicLink(
      at: linkedFolder.appendingPathComponent("lib"), withDestinationURL: elsewhere)
    assertRefused(linkedFolder, saying: "lib is a link")

    let fifo = try builder.write()

    XCTAssertEqual(mkfifo(fifo.appendingPathComponent("pipe").path, 0o600), 0)
    assertRefused(fifo, saying: "pipe is not a plain file or a folder")

    let missing = try builder.write()

    try FileManager.default.removeItem(at: missing.appendingPathComponent("lib/a.janet"))
    assertRefused(missing, saying: "lib/a.janet is listed in controller.json and is missing")

    var extra = builder

    extra.unlisted = ["lib/b.janet": main]
    assertRefused(try extra.write(), saying: "lib/b.janet is in the package and not listed")

    let changed = try builder.write()

    try Data("(print 2)\n".utf8).write(to: changed.appendingPathComponent("lib/a.janet"))
    assertRefused(changed, saying: "lib/a.janet does not match the digest")
  }

  /// Catches a copy that takes source bytes that changed after the command read them. A file
  /// replaced, linked away, or removed after the read leaves the snapshot's verified copy alone,
  /// since the bytes come from the one read and the source is never opened again.
  func testReplacingTheSourceAfterTheReadCannotSubstituteCode() throws {
    let original = Data("(print :original)\n".utf8)
    let substitute = Data("(print :substitute)\n".utf8)
    let builder = ControllerPackageBuilder(files: ["a.janet": original, "main.janet": original])
    let package = try builder.write()
    let contents = try PackageSource.read(at: package.path)
    let outside = package.deletingLastPathComponent().appendingPathComponent("outside.janet")

    try substitute.write(to: package.appendingPathComponent("a.janet"))
    try substitute.write(to: outside)
    try FileManager.default.removeItem(at: package.appendingPathComponent("main.janet"))
    try FileManager.default.createSymbolicLink(
      at: package.appendingPathComponent("main.janet"), withDestinationURL: outside)

    let made = try ControllerFixtures.snapshot(of: contents, in: runs)

    XCTAssertEqual(try Data(contentsOf: made.directory.appendingPathComponent("a.janet")), original)
    XCTAssertEqual(
      try Data(contentsOf: made.directory.appendingPathComponent("main.janet")), original)
  }

  /// Catches a snapshot made from bytes that do not match the digests the descriptor lists. A
  /// listed file whose bytes changed before the command read them is refused by name, and the
  /// writer removes the run folder it had started.
  func testBytesThatFailTheirListedDigestLeaveNoFolder() throws {
    let builder = ControllerPackageBuilder(files: ["main.janet": Data("(print :a)\n".utf8)])
    let package = try builder.write()
    var contents = try PackageSource.read(at: package.path)

    contents = PackageContents(
      descriptorBytes: contents.descriptorBytes, signatureBytes: nil,
      descriptor: contents.descriptor, files: ["main.janet": Data("(print :b)\n".utf8)],
      counts: contents.counts)

    XCTAssertThrowsError(try ControllerFixtures.snapshot(of: contents, in: runs)) { error in
      XCTAssertTrue("\(error)".contains("main.janet"), "\(error)")
    }

    XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? [], [])
  }

  /// Catches a snapshot that follows its source. Editing a file, replacing the whole package folder
  /// at the original path, or removing it, after the snapshot is made, leaves the snapshot and
  /// what the loader reads from it as they were.
  func testUpdatingTheOriginalPathAfterTheSnapshotLeavesItUnchanged() throws {
    let source = try ControllerFixtures.copy("janet-hello")
    let made = try snapshot(source)
    let version = made.controller.descriptor.versionDigest

    try Data("(print :edited)\n".utf8).write(to: source.appendingPathComponent("main.janet"))

    let replacement = try ControllerPackageBuilder(
      files: ["main.janet": Data("(print :replaced)\n".utf8)]
    ).write()

    try FileManager.default.removeItem(at: source)
    try FileManager.default.moveItem(at: replacement, to: source)

    let loaded = try ControllerSnapshot.load(at: made.directory.path, version: version)

    XCTAssertEqual(
      loaded.files.mapValues { Data(SHA256.hash(data: $0)).hex }, ControllerFixtures.Hello.files)
    XCTAssertEqual(loaded.descriptor.id, ControllerFixtures.Hello.id)
  }

  /// Catches a loader that runs a snapshot whose descriptor is not the version the app verified,
  /// or whose file changed after the check.
  func testTheLoaderRefusesAnotherVersionOrAChangedSnapshotFile() throws {
    let made = try snapshot(ControllerFixtures.package("janet-hello"))

    XCTAssertThrowsError(
      try ControllerSnapshot.load(at: made.directory.path, version: Data(count: 32)))

    let main = made.directory.appendingPathComponent("main.janet")

    XCTAssertEqual(chmod(made.directory.path, 0o700), 0)
    XCTAssertEqual(chmod(main.path, 0o600), 0)
    try Data("(print :tampered)\n".utf8).write(to: main)

    XCTAssertThrowsError(
      try ControllerSnapshot.load(
        at: made.directory.path, version: made.controller.descriptor.versionDigest)
    ) { error in
      XCTAssertTrue("\(error)".contains("no longer matches"), "\(error)")
    }
  }

  /// Catches the stale cleanup leaving a run folder behind, including a read-only one.
  func testStaleRunFoldersAreRemovedAtLaunch() throws {
    let made = try snapshot(ControllerFixtures.package("janet-hello"))

    ControllerSnapshot.removeStale(in: runs)

    XCTAssertFalse(FileManager.default.fileExists(atPath: made.directory.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: runs.path))
  }
}
