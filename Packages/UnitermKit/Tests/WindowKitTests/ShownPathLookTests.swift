import Darwin
import FileRouting
import Foundation
import LookupTestSupport
import XCTest

@testable import WindowKit

/// The look at a path a terminal showed, through a real lookup helper. It is what stands between
/// text a program printed and a file uniterm opens, so it must open only the file or folder the
/// text names, with no link on the way.
final class ShownPathLookTests: XCTestCase {
  private var root = URL(fileURLWithPath: NSTemporaryDirectory())
    .appending(path: "uniterm-shown-\(UUID().uuidString)", directoryHint: .isDirectory)

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func makeFile(_ name: String, contents: String = "x") throws -> String {
    let url = root.appending(path: name)
    try contents.write(to: url, atomically: false, encoding: .utf8)

    return url.path
  }

  private func look(_ path: String) async -> FileLook {
    let looker = HelperFileLooker.shown(over: liveLookupPool())

    return await looker(URL(fileURLWithPath: path, isDirectory: false), false)
  }

  private func isFound(_ look: FileLook) -> Bool {
    if case .found = look { return true }

    return false
  }

  /// Catches a check that refuses a file the pane really showed. The temporary folder is under
  /// `/var`, so the printed path and the opened file's path differ by the `/private` alias. A folder
  /// needs the same match, and a file comes open for its viewer.
  func testAFileAndAFolderThatAreWhatTheyShowPass() async throws {
    let file = try makeFile("a.txt")

    guard case .found(let facts) = await look(file) else {
      return XCTFail("the shown file was refused")
    }

    XCTAssertNotNil(facts.checked)

    let folder = await look(root.path)
    let slashed = await look(root.path + "/")

    XCTAssertTrue(isFound(folder), "\(folder)")
    XCTAssertTrue(isFound(slashed), "\(slashed)")
  }

  /// Catches a look that hands on no file, or one that follows the path again when read. A link put
  /// at the path after the check must not change what the look holds.
  func testTheCheckedFileStaysAfterALinkTakesItsPath() async throws {
    let secret = try makeFile("secret.txt", contents: "secret")
    let shown = try makeFile("readme.txt", contents: "shown")

    guard case .found(let facts) = await look(shown), let checked = facts.checked else {
      return XCTFail("the shown file was refused")
    }

    try FileManager.default.removeItem(atPath: shown)
    try FileManager.default.createSymbolicLink(atPath: shown, withDestinationPath: secret)

    let read = try checked.file.read(upTo: 100, at: 0)

    XCTAssertEqual(String(decoding: read, as: UTF8.self), "shown")
  }

  /// Catches the printed-symlink attack. A link whose text reads like one file and leads to
  /// another is the case the shown target exists to stop.
  func testAPrintedSymlinkToAnotherFileOpensNothing() async throws {
    let target = try makeFile("secret.txt")
    let link = root.appending(path: "readme.txt").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)

    let answer = await look(link)

    XCTAssertEqual(answer, .refused(.leadsElsewhere))
  }

  /// Catches a link to a folder, and a path that goes through a link to another folder.
  func testAPathThroughALinkedFolderOpensNothing() async throws {
    let real = root.appending(path: "real", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    _ = try makeFile("real/inner.txt")

    let linked = root.appending(path: "linked").path
    try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: real.path)

    let folder = await look(linked)
    let inner = await look(linked + "/inner.txt")
    let direct = await look(real.path + "/inner.txt")

    XCTAssertEqual(folder, .refused(.leadsElsewhere))
    XCTAssertEqual(inner, .refused(.leadsElsewhere))
    XCTAssertTrue(isFound(direct), "\(direct)")
  }

  /// Catches a check that opens a path that is gone, or one that is neither a file nor a folder. A
  /// FIFO has no writer, and a plain open of it would block.
  func testAMissingPathAFifoAndADeviceOpenNothing() async {
    let fifo = root.appending(path: "pipe").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)

    let missing = await look(root.path + "/missing")
    let pipe = await look(fifo)
    let device = await look("/dev/null")

    XCTAssertEqual(missing, .refused(.nothingThere))
    XCTAssertEqual(pipe, .refused(.nothingThere))
    XCTAssertEqual(device, .refused(.nothingThere))
  }

  /// Catches a path spelled with a doubled slash or a dot segment passing as the file it shows.
  func testAnOddSpellingOfARealPathIsNotTheShownPath() async throws {
    _ = try makeFile("a.txt")

    for path in [
      root.path + "//a.txt", root.path + "/./a.txt",
      root.path + "/../" + root.lastPathComponent + "/a.txt",
    ] {
      let answer = await look(path)

      XCTAssertEqual(answer, .refused(.leadsElsewhere), path)
    }
  }

  /// Catches a path under a real alias that the check would call different.
  func testAFileShownUnderTheTmpAliasPasses() async throws {
    let path = "/tmp/uniterm-alias-\(UUID().uuidString).txt"

    guard FileManager.default.createFile(atPath: path, contents: Data("x".utf8)) else {
      throw XCTSkip("/tmp is not writable here")
    }

    addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }

    let answer = await look(path)

    XCTAssertTrue(isFound(answer), "\(answer)")
  }
}
