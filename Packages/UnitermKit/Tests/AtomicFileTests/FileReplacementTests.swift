import Foundation
import XCTest

@testable import AtomicFile

/// The write behind Save As in the map viewer and the screenshot save. Each test names the
/// regression it would catch.
final class FileReplacementTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("file-replacement-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
  }

  private func leftovers() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
      $0.contains(".uniterm-")
    }
  }

  /// Catches a replace that makes the file private to the app, as `AtomicFile.write` does, or one
  /// that drops the permissions the person gave the file.
  func testReplacingKeepsTheFilesPermissions() throws {
    let url = folder.appendingPathComponent("shot.png")
    try Data("old".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)

    try FileReplacement.writeSynchronously(Data("new".utf8), to: url).get()

    XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
    XCTAssertEqual(try permissions(url), 0o640)
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a new file created private. A file the person chose is theirs, so it takes the
  /// default permissions and not the 0600 of the app's own state.
  func testANewFileIsNotPrivate() throws {
    let url = folder.appendingPathComponent("fresh.png")

    try FileReplacement.writeSynchronously(Data("x".utf8), to: url).get()

    XCTAssertNotEqual(try permissions(url) & 0o044, 0, "readable beyond its owner by default")
  }

  /// Catches a failed write that damages the earlier file or leaves its temporary file behind. A
  /// folder that refuses new files makes the write fail.
  func testAFailedWriteKeepsTheEarlierFile() throws {
    let url = folder.appendingPathComponent("keep.png")
    try Data("old".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)

    let result = FileReplacement.writeSynchronously(Data("new".utf8), to: url)

    guard case .failure = result else { return XCTFail("the write into a locked folder passed") }

    XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches a declined replace that changes the file, leaves its staged file behind, or reports
  /// success. The bytes are already written beside the file when the replace is declined.
  func testADeclinedReplaceLeavesTheFileAndNoStagedFile() async throws {
    let url = folder.appendingPathComponent("declined.geojson")
    try Data("old".utf8).write(to: url)

    let result = await FileReplacement.write(Data("new".utf8), to: url) { false }

    guard case .failure(let error) = result, error is FileReplacement.Declined else {
      return XCTFail("the declined replace did not say so: \(result)")
    }

    XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches two saves to one new path that share a temporary name, or one that fails because the
  /// other created the file first. Neither found a file there, and each must report its own
  /// result. Every attempt succeeds, the file holds one of the writes whole, and no temporary file
  /// stays.
  func testTwoSavesToOnePathEachReportTheirOwnResult() throws {
    for round in 0..<40 {
      let url = folder.appendingPathComponent("race-\(round).png")
      let payloads = (0..<8).map {
        Data("payload-\($0)-\(String(repeating: "x", count: 4096))".utf8)
      }
      let lock = NSLock()
      nonisolated(unsafe) var results: [Result<Void, any Error>] = []

      DispatchQueue.concurrentPerform(iterations: payloads.count) { index in
        let result = FileReplacement.writeSynchronously(payloads[index], to: url)

        lock.lock()
        results.append(result)
        lock.unlock()
      }

      XCTAssertEqual(results.count, payloads.count)

      for result in results {
        if case .failure(let error) = result { XCTFail("round \(round): \(error)") }
      }

      XCTAssertTrue(payloads.contains(try Data(contentsOf: url)), "round \(round)")
    }

    XCTAssertEqual(try leftovers(), [])
  }

  /// Catches the async form skipping the swap, since the map viewer and the screenshot save call it.
  func testTheAsyncFormWritesTheFile() async throws {
    let url = folder.appendingPathComponent("async.png")

    try await FileReplacement.write(Data("a".utf8), to: url).get()

    XCTAssertEqual(try Data(contentsOf: url), Data("a".utf8))
  }

  /// Catches a temporary name that holds the target's name. The default screenshot name runs to
  /// 255 bytes, and a temporary name that adds to it passes NAME_MAX and fails with ENAMETOOLONG
  /// on a name the app suggested. Both a new file and a replaced one must save.
  func testAFileNameOfTheLimitSaves() throws {
    let name = String(repeating: "a", count: 251) + ".png"
    XCTAssertEqual(name.utf8.count, 255)

    let url = folder.appendingPathComponent(name)

    try FileReplacement.writeSynchronously(Data("one".utf8), to: url).get()
    try FileReplacement.writeSynchronously(Data("two".utf8), to: url).get()

    XCTAssertEqual(try Data(contentsOf: url), Data("two".utf8))
    XCTAssertEqual(try leftovers(), [])
  }
}
