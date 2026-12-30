import Darwin
import ImageTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import ImageViewerModel

/// The open of a path the user named, which the helper makes. These run its own calls in the test
/// process.
final class SourceOpenerTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = try ImageFixtures.makeFolder()
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private let access = FolderAccess.testing()

  private func open(_ path: String) async -> Result<PathOpening, SourceAccessError> {
    await access.open(path, SourceAsk())
  }

  /// Catches a named pipe blocking the worker. The open is non-blocking, so it returns at once with
  /// the regular-file refusal, and no reader ever has to appear on the other end.
  func testANamedPipeIsRefusedWithoutBlocking() async throws {
    let fifo = folder.appendingPathComponent("pipe.png").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)

    let result = await open(fifo)

    guard case .failure(.notARegularFile(_, let kind)) = result else {
      return XCTFail("a pipe was accepted: \(result)")
    }

    XCTAssertEqual(kind, "a pipe")
  }

  /// Catches a symlink to a pipe passing as a file.
  func testASymlinkToAPipeIsRefused() async throws {
    let fifo = folder.appendingPathComponent("pipe").path
    let link = folder.appendingPathComponent("link.png").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: fifo)

    guard case .failure(.notARegularFile) = await open(link) else {
      return XCTFail("a symlinked pipe was accepted")
    }
  }

  /// Catches a shown file read by its path again. What was opened stays what is read when the path
  /// is replaced by a pipe afterwards.
  func testAnOpenedFileStaysTheFileThatWasOpened() async throws {
    let file = folder.appendingPathComponent("a.png")
    try ImageFixtures.png().write(to: file)

    let opening = try await open(file.path).get()
    let opened = try XCTUnwrap(OpenedImageFile(opening, path: file.path))

    try FileManager.default.removeItem(at: file)
    XCTAssertEqual(mkfifo(file.path, 0o600), 0)

    var bytes = [UInt8](repeating: 0, count: 4)

    XCTAssertEqual(pread(opened.descriptor, &bytes, 4, 0), 4)
    XCTAssertEqual(bytes, [0x89, 0x50, 0x4E, 0x47])
    XCTAssertEqual(opened.size, ImageFixtures.png().count)
  }

  /// Catches a step that reads whatever has taken the listed folder's path. Nothing is listed or
  /// opened in the other folder, and the caller is told that the folder is not there.
  func testAFolderSwappedAtItsPathIsRefused() async throws {
    try ImageFixtures.write(ImageFixtures.png(), named: "mine.png", in: folder)

    guard case .success(.folder(let opened)) = SourceOpener.open(path: folder.path) else {
      return XCTFail("a folder was refused")
    }

    let moved = folder.deletingLastPathComponent().appendingPathComponent("moved")
    try FileManager.default.moveItem(at: folder, to: moved)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try ImageFixtures.write(ImageFixtures.png(), named: "mine.png", in: folder)
    defer { try? FileManager.default.removeItem(at: moved) }

    let listed = await opened.list(supporting: SupportedImageTypes(), sort: .name)
    let member = await opened.openFile(named: "mine.png")

    XCTAssertEqual(listed, .failure(.replaced))

    guard case .failure(.replaced) = member else {
      return XCTFail("a file of the other folder was opened")
    }
  }

  /// Catches a name that leads out of the folder.
  func testANameWithASlashIsRefused() async throws {
    guard case .success(.folder(let opened)) = SourceOpener.open(path: folder.path) else {
      return XCTFail("a folder was refused")
    }

    guard case .failure = await opened.openFile(named: "../theirs.png") else {
      return XCTFail("a name with a slash was opened")
    }
  }

  /// Catches a missing path reporting anything but the shared missing-file message.
  func testAMissingPathIsReportedAsMissing() async {
    guard case .failure(.missing) = await open(folder.appendingPathComponent("no").path) else {
      return XCTFail("a missing path was not reported missing")
    }
  }

  /// Catches a name with a slash before a combining mark, which a test of characters takes for one
  /// name and asks the folder to open. The folder's own check then calls the folder replaced.
  func testANameWithAHiddenSlashIsRefused() async throws {
    let below = folder.appendingPathComponent("sub", isDirectory: true)

    try FileManager.default.createDirectory(at: below, withIntermediateDirectories: false)
    try ImageFixtures.write(ImageFixtures.png(), named: "\u{301}c.png", in: below)

    guard case .success(.folder(let opened)) = SourceOpener.open(path: folder.path) else {
      return XCTFail("a folder was refused")
    }

    let result = await opened.openFile(named: "sub/\u{301}c.png")

    guard case .failure(.access(.missing)) = result else {
      return XCTFail("a name with a slash was taken as one name")
    }
  }
}
