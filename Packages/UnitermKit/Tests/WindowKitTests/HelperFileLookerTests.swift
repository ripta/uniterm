import FileRouting
import HelperHost
import LookupPool
import LookupTestSupport
import LookupWire
import XCTest

@testable import WindowKit

private struct NoHelper: LookupHelperStarting {
  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    throw WireError.io(ENOENT)
  }
}

/// What the router learns of a path from the real helper.
@MainActor
final class HelperFileLookerTests: XCTestCase {
  private var folder: URL!

  override func setUp() async throws {
    folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-look-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folder = folder.resolvingSymlinksInPath()
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func look(_ url: URL) async -> FileLook {
    await HelperFileLooker.looker(over: liveLookupPool())(url, false)
  }

  private func file(_ name: String) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try Data("x".utf8).write(to: url)
    return url
  }

  private func text(_ kind: FileKind, extension ext: String) -> FileLook {
    .found(FileFacts(kind: kind, type: "public.plain-text", targetExtension: ext))
  }

  func testAFileAndAFolderAreSeenAsTheyAre() async throws {
    let plain = try file("notes.txt")

    let found = await look(plain)
    let directory = await look(folder)

    XCTAssertEqual(found, text(.regularFile, extension: "txt"))
    XCTAssertEqual(
      directory, .found(FileFacts(kind: .folder, type: "public.folder", targetExtension: "")))
  }

  /// Catches a checked file that loses what the helper read of it, for which its reader would look
  /// at the file again itself.
  func testTheCheckedFileCarriesWhatTheHelperRead() async throws {
    let plain = try file("notes.txt")

    guard case .found(let facts) = await look(plain) else { return XCTFail("not found") }

    let read = try XCTUnwrap(facts.checked?.facts)

    XCTAssertEqual(read.size, 1)
    let real = try XCTUnwrap(realpath(plain.path, nil))

    defer { free(real) }

    XCTAssertEqual(read.realPath, String(cString: real))
    XCTAssertGreaterThan(read.modified.tv_sec, 0)
  }

  /// Catches a link typed by its own name, where its target's type and extension are wanted.
  func testALinkTakesItsTargetsTypeAndExtension() async throws {
    let target = try file("notes.txt")
    let link = folder.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    let found = await look(link)

    XCTAssertEqual(found, text(.regularFile, extension: "txt"))
  }

  /// Catches a helper that cannot start told as a missing file, or with nothing the user can do.
  func testAHelperThatCannotStartAsksForARelaunch() async throws {
    let pool = LookupPool(starter: NoHelper())

    let found = await HelperFileLooker.looker(over: pool)(try file("notes.txt"), true)

    XCTAssertEqual(found, .unchecked("The lookup helper could not start. Relaunch uniterm."))
  }

  /// Catches a path that is not there, a FIFO, and a file that may not be read, each told apart
  /// from one that could not be checked.
  func testRefusalsAreAnswersAboutThePath() async throws {
    let missing = await look(folder.appendingPathComponent("gone"))

    let fifo = folder.appendingPathComponent("pipe")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    let pipe = await look(fifo)

    let secret = try file("secret.txt")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)
    let unreadable = await look(secret)

    XCTAssertEqual(missing, .refused(.missing))
    XCTAssertEqual(pipe, .refused(.special(kind: "a FIFO")))
    XCTAssertEqual(unreadable, text(.regularFile, extension: "txt"), "its viewer says why")
  }
}
