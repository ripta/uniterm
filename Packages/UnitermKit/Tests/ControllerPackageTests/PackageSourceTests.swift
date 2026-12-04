import ControllerTestSupport
import CryptoKit
import Darwin
import Foundation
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
}
