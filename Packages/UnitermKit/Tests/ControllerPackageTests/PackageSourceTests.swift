import ControllerTestSupport
import CryptoKit
import Darwin
import Foundation
import SourceAccess
import XCTest

@testable import ControllerPackage

/// The command's one read of a package folder. The app never opens the folder, so what this refuses
/// is what stops a package before any byte is sent.
final class PackageSourceTests: XCTestCase {
  private let main = Data("(print 1)\n".utf8)

  private func refusal(_ package: URL) -> String {
    do {
      _ = try PackageSource.read(at: package.path)

      return ""
    } catch {
      return "\(error)"
    }
  }

  /// Catches a link or a special file that is let through because it sits where the descriptor
  /// lists nothing. Each is refused anywhere in the package, listed or not, and an unlisted
  /// regular file is refused by its name.
  func testALinkOrASpecialFileAtAnUnlistedPathIsRefused() throws {
    let builder = ControllerPackageBuilder(files: ["main.janet": main, "lib/a.janet": main])

    let linked = try builder.write()

    try FileManager.default.createSymbolicLink(
      at: linked.appendingPathComponent("lib/extra"),
      withDestinationURL: linked.appendingPathComponent("main.janet"))
    XCTAssertTrue(refusal(linked).contains("lib/extra is a link"), refusal(linked))

    let folderLink = try builder.write()

    try FileManager.default.createSymbolicLink(
      at: folderLink.appendingPathComponent("elsewhere"),
      withDestinationURL: folderLink.appendingPathComponent("lib"))
    XCTAssertTrue(refusal(folderLink).contains("elsewhere is a link"), refusal(folderLink))

    let special = try builder.write()

    XCTAssertEqual(mkfifo(special.appendingPathComponent("lib/pipe").path, 0o600), 0)
    XCTAssertTrue(
      refusal(special).contains("lib/pipe is not a plain file or a folder"), refusal(special))

    var unlisted = builder

    unlisted.unlisted = [".DS_Store": Data()]
    XCTAssertTrue(
      refusal(try unlisted.write()).contains(".DS_Store is in the package and not listed"))
  }

  /// Catches a listed file that is a FIFO blocking the command's open, or a listed path that
  /// passes through a link. The open never blocks, and the refusal names the file.
  func testAListedFifoOrALinkedFolderIsRefusedWithoutBlocking() throws {
    let builder = ControllerPackageBuilder(files: ["main.janet": main, "lib/a.janet": main])
    let fifo = try builder.write()

    try FileManager.default.removeItem(at: fifo.appendingPathComponent("lib/a.janet"))
    XCTAssertEqual(mkfifo(fifo.appendingPathComponent("lib/a.janet").path, 0o600), 0)
    XCTAssertTrue(refusal(fifo).contains("lib/a.janet is not a plain file"), refusal(fifo))

    let linked = try builder.write()
    let moved = linked.deletingLastPathComponent().appendingPathComponent("moved")

    try FileManager.default.moveItem(at: linked.appendingPathComponent("lib"), to: moved)
    try FileManager.default.createSymbolicLink(
      at: linked.appendingPathComponent("lib"), withDestinationURL: moved)
    XCTAssertTrue(refusal(linked).contains("lib is a link"), refusal(linked))
  }

  /// Catches a package folder that is itself a link being followed at its last component. The
  /// command resolves the name the user typed with the invoker's access, and then opens the
  /// resolved folder without following a link.
  func testAPackageFolderThatIsALinkIsNotFollowed() throws {
    let package = try ControllerPackageBuilder(files: ["main.janet": main]).write()
    let link = package.deletingLastPathComponent().appendingPathComponent("link")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: package)

    XCTAssertTrue(refusal(link).contains("cannot open the package"), refusal(link))
  }

  /// Catches a read whose bytes, table, or begin disagree with the descriptor. The contents hold
  /// each listed file once, the table names them in path order with their sizes, and the begin
  /// announces the sizes of what follows.
  func testTheContentsCarryTheBytesTheTableAndTheBeginTheAppChecks() throws {
    let files = ["main.janet": main, "lib/a.janet": Data("(print 2)\n".utf8)]
    let package = try ControllerPackageBuilder(files: files).write()
    let contents = try PackageSource.read(at: package.path)

    XCTAssertEqual(contents.files, files)
    XCTAssertEqual(contents.version, Data(SHA256.hash(data: contents.descriptorBytes)))
    XCTAssertEqual(contents.segments.count, 2 + files.count)
    XCTAssertEqual(contents.segments[1], contents.counts)

    let begin = contents.begin(entry: .janet, capabilities: ["fs-read"])

    XCTAssertEqual(begin.descriptorBytes, contents.descriptorBytes.count)
    XCTAssertNil(begin.signatureBytes)
    XCTAssertEqual(begin.countsBytes, contents.counts.count)

    let manifest = try PackageManifest.check(
      descriptor: contents.descriptorBytes, signature: nil, counts: contents.counts, entry: .janet,
      capabilities: [])

    XCTAssertEqual(manifest.files.map(\.path), ["lib/a.janet", "main.janet"])
    XCTAssertEqual(manifest.files.map(\.count), [files["lib/a.janet"]!.count, main.count])
    XCTAssertEqual(manifest.totalBytes, main.count + files["lib/a.janet"]!.count)
  }

  /// Catches a skipped folder that is read, listed, or counted against the entry bound, and a skip
  /// that lets something other than a folder through. A folder named in `skip` is left out at any
  /// depth, with a link or a special file inside it. A link or a file that only has the name is
  /// refused as it would be anywhere else.
  func testASkippedFolderIsLeftOutAtAnyDepthAndOnlyAFolderIsSkipped() throws {
    var builder = ControllerPackageBuilder(files: ["main.janet": main, "lib/a.janet": main])

    builder.extraFields = [#""skip": ["node_modules"]"#]

    let package = try builder.write()
    let manager = FileManager.default

    for place in ["node_modules/deep/more", "lib/node_modules"] {
      try manager.createDirectory(
        at: package.appendingPathComponent(place), withIntermediateDirectories: true)
    }

    try main.write(to: package.appendingPathComponent("node_modules/deep/more/x.js"))
    try manager.createSymbolicLink(
      at: package.appendingPathComponent("lib/node_modules/escape"),
      withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
    XCTAssertEqual(mkfifo(package.appendingPathComponent("node_modules/pipe").path, 0o600), 0)

    let contents = try PackageSource.read(at: package.path)

    XCTAssertEqual(Set(contents.files.keys), ["main.janet", "lib/a.janet"])
    XCTAssertEqual(contents.segments.count, 2 + 2)

    let linked = try builder.write()

    try manager.createSymbolicLink(
      at: linked.appendingPathComponent("lib/node_modules"),
      withDestinationURL: linked.appendingPathComponent("main.janet"))
    XCTAssertTrue(refusal(linked).contains("lib/node_modules is a link"), refusal(linked))

    let plain = try builder.write()

    try main.write(to: plain.appendingPathComponent("lib/node_modules"))
    XCTAssertTrue(
      refusal(plain).contains("lib/node_modules is in the package and not listed"), refusal(plain))
  }

  /// Catches a skipped folder whose contents count toward the bound on a package's entries, which
  /// would refuse a package for the dependencies it asks uniterm to ignore.
  func testASkippedFolderDoesNotCountTowardTheEntryBound() throws {
    var builder = ControllerPackageBuilder(files: ["main.janet": main])

    builder.extraFields = [#""skip": ["vendor"]"#]

    let package = try builder.write()
    let vendor = package.appendingPathComponent("vendor", isDirectory: true)

    try FileManager.default.createDirectory(at: vendor, withIntermediateDirectories: true)

    for index in 0...PackageFiles.maxEntries {
      XCTAssertTrue(
        FileManager.default.createFile(
          atPath: vendor.appendingPathComponent("f\(index)").path, contents: nil))
    }

    XCTAssertNoThrow(try PackageSource.read(at: package.path))

    let crowded = try ControllerPackageBuilder(files: ["main.janet": main]).write()

    try FileManager.default.copyItem(at: vendor, to: crowded.appendingPathComponent("vendor"))
    XCTAssertTrue(refusal(crowded).contains("more than"), refusal(crowded))
  }

  /// Catches a skip name compared by raw bytes in the walk. A decomposed spelling of a name is the
  /// composed one, and a differently cased name is the same on a volume that ignores case. A folder
  /// the descriptor skips by name must be skipped whichever way the disk spells it.
  func testASkippedFolderIsMatchedAsTheVolumeMatchesNames() throws {
    var builder = ControllerPackageBuilder(files: ["main.janet": main])

    builder.extraFields = [#""skip": ["__pycache__", "caf\u00e9"]"#]

    let package = try builder.write()
    var spellings = ["cafe\u{301}"]

    if !PathComparison.ofVolume(at: package.path).isCaseSensitive {
      spellings.append("__PyCache__")
    }

    for name in spellings {
      let folder = package.appendingPathComponent(name, isDirectory: true)

      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try main.write(to: folder.appendingPathComponent("x.pyc"))
    }

    let contents = try PackageSource.read(at: package.path)

    XCTAssertEqual(Set(contents.files.keys), ["main.janet"])
  }
}

extension PackageSourceTests {
  /// Catches an unlisted file whose name is not valid UTF-8 that passes the package's check under a
  /// repaired name. The bytes are injected, since the local disk refuses such names.
  func testAnEntryWhoseNameIsNotUTF8FailsTheListing() throws {
    let builder = ControllerPackageBuilder(files: ["main.janet": main])
    let package = try builder.write()

    try Data().write(to: package.appendingPathComponent("extra"))

    let root = Darwin.open(package.path, O_RDONLY | O_DIRECTORY)
    defer { close(root) }

    XCTAssertThrowsError(
      try PackageFiles.listTree(
        root, what: "the package",
        entryBytes: { $0 == Array("extra".utf8) ? $0 + [0xFF] : $0 })
    ) {
      XCTAssertEqual(
        "\($0)",
        "\(ControllerPackageError.contents("the package holds \"extra\u{FFFD}\", whose name is not valid UTF-8. Rename or remove it."))"
      )
    }
  }
}

extension PackageSourceTests {
  /// Catches a packaged path split by characters. A mark after a slash makes one character with
  /// it, so the whole text reaches one `openat`, which follows a link before the last name. A
  /// package's listed paths are ASCII, so only a direct call can pass such a path.
  func testAMarkedNameOpensOneNameAtATimeAndFollowsNoLink() throws {
    let builder = ControllerPackageBuilder(files: ["main.janet": main, "d/a.janet": main])
    let package = try builder.write()
    let outside = package.deletingLastPathComponent().appendingPathComponent("outside")

    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try main.write(to: outside.appendingPathComponent("\u{301}f"))
    try main.write(to: package.appendingPathComponent("d/\u{301}f"))
    try FileManager.default.createSymbolicLink(
      at: package.appendingPathComponent("link"), withDestinationURL: outside)

    let root = Darwin.open(package.path, O_RDONLY | O_DIRECTORY)
    defer { close(root) }

    XCTAssertEqual(try PackageFiles.readFile("d/\u{301}f", in: root, limit: 1024), main)
    XCTAssertThrowsError(try PackageFiles.readFile("link/\u{301}f", in: root, limit: 1024)) {
      XCTAssertTrue("\($0)".contains("passes through a link"), "\($0)")
    }
  }

  /// Catches a path with no name in it ending the process, where a refusal is due.
  func testOpeningAPathThatHoldsNoNameIsRefused() throws {
    let package = try ControllerPackageBuilder(files: ["main.janet": main]).write()
    let root = Darwin.open(package.path, O_RDONLY | O_DIRECTORY)
    defer { close(root) }

    for path in ["", "/"] {
      XCTAssertThrowsError(try PackageFiles.openFile(path, in: root), path) {
        XCTAssertTrue("\($0)".contains("names no file"), "\($0)")
      }
    }
  }

  /// A writer of a snapshot of a one-file package, in a runs folder of its own.
  private func snapshotWriter() throws -> SnapshotWriter {
    let package = try ControllerPackageBuilder(files: ["main.janet": main]).write()
    let contents = try PackageSource.read(at: package.path)
    let manifest = try PackageManifest.check(
      descriptor: contents.descriptorBytes, signature: nil, counts: contents.counts, entry: .janet,
      capabilities: [])

    return try SnapshotWriter(
      manifest: manifest, descriptorBytes: contents.descriptorBytes,
      in: try ControllerFixtures.temporaryFolder().appendingPathComponent("runs"))
  }

  /// Catches a snapshot path split by characters, which makes no folder for the name before a
  /// marked one.
  func testASnapshotMakesTheFolderBeforeAMarkedName() throws {
    let writer = try snapshotWriter()
    defer { writer.abort() }

    try writer.begin(path: "d/\u{301}f")
    try writer.write(main)
    try writer.end()

    XCTAssertEqual(
      try Data(contentsOf: writer.directory.appendingPathComponent("d/\u{301}f")), main)
  }

  /// Catches a path with no name in it ending the process, where a refusal is due.
  func testWritingAPathThatHoldsNoNameIsRefused() throws {
    let writer = try snapshotWriter()
    defer { writer.abort() }

    for path in ["", "/"] {
      XCTAssertThrowsError(try writer.begin(path: path), path) {
        XCTAssertTrue("\($0)".contains("names no file"), "\($0)")
      }
    }
  }

  /// Catches a snapshot write that follows a link out of the run folder, because a marked name
  /// after it made the link part of the last name.
  func testASnapshotWriteBeforeAMarkedNameFollowsNoLink() throws {
    let writer = try snapshotWriter()
    defer { writer.abort() }

    let outside = try ControllerFixtures.temporaryFolder()

    try FileManager.default.createSymbolicLink(
      at: writer.directory.appendingPathComponent("link"), withDestinationURL: outside)

    XCTAssertThrowsError(try writer.begin(path: "link/\u{301}f"))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
  }
}
