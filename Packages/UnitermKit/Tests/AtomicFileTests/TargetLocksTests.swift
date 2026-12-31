import Foundation
import XCTest
import os

@testable import AtomicFile

/// The key a write's lock is taken under. Two writes to one file take turns only while both get the
/// same key for it.
final class TargetLocksTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("target-locks-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func link(_ name: String, to text: String) throws -> URL {
    let url = folder.appendingPathComponent(name)

    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: text)

    return url
  }

  /// Catches a key taken from a name the system reports for the file while another write swaps it,
  /// which is the staged file's name. A writer that gets that key takes another lock, and replaces
  /// beside the writer that holds the file's.
  ///
  /// The moment the name is wrong depends on the kernel's timing. So the test can miss the bug on
  /// broken code. It cannot fail on correct code.
  func testAFileBeingReplacedKeepsOneKey() throws {
    let url = folder.appendingPathComponent("target.png")
    try Data("old".utf8).write(to: url)

    let stop = OSAllocatedUnfairLock(initialState: false)
    let replacing = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let staged = folder.appendingPathComponent(".uniterm-staged")

    Thread.detachNewThread {
      var first = true

      while !stop.withLock({ $0 }) {
        do {
          try Data("new".utf8).write(to: staged)
          _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
        } catch {
          XCTFail("the replace failed: \(error)")
          break
        }

        if first {
          first = false
          replacing.signal()
        }
      }

      if first { replacing.signal() }

      done.signal()
    }

    defer {
      stop.withLock { $0 = true }
      done.wait()
    }

    replacing.wait()

    var keys: Set<TargetLocks.Target> = []

    for _ in 0..<200_000 {
      keys.insert(TargetLocks.target(of: url))

      if keys.count > 1 { break }
    }

    XCTAssertEqual(keys.count, 1, "\(keys.map(\.name))")
  }

  /// Catches a link followed only one step, which gives a chain of links a lock of its own.
  func testAChainOfLinksHasTheFilesKey() throws {
    let url = folder.appendingPathComponent("file.txt")
    try Data("x".utf8).write(to: url)

    let near = try link("near", to: url.path)
    let far = try link("far", to: near.path)

    XCTAssertEqual(TargetLocks.target(of: far), TargetLocks.target(of: url))
  }

  /// Catches a relative link read from anywhere but its own folder, and a `..` after a link to a
  /// folder that is collapsed as text, which names a file in the wrong folder.
  func testARelativeLinkHasTheFilesKey() throws {
    let manager = FileManager.default
    let inner = folder.appendingPathComponent("real/inner", isDirectory: true)
    try manager.createDirectory(at: inner, withIntermediateDirectories: true)

    let url = folder.appendingPathComponent("real/file.txt")
    try Data("x".utf8).write(to: url)

    _ = try link("into", to: "real/inner")

    let up = try link("real/inner/up", to: "../file.txt")
    let through = try link("through", to: "into/../file.txt")

    XCTAssertEqual(TargetLocks.target(of: up), TargetLocks.target(of: url))
    XCTAssertEqual(TargetLocks.target(of: through), TargetLocks.target(of: url))
  }

  /// Catches a link to a file that is not there yet keyed by its own name, so a write through it
  /// and a write to the file take no turns.
  func testALinkToAMissingFileHasTheFilesKey() throws {
    let url = folder.appendingPathComponent("missing.txt")
    let dangling = try link("dangling", to: "missing.txt")

    XCTAssertEqual(TargetLocks.target(of: dangling), TargetLocks.target(of: url))
  }

  /// Catches a link to a missing name left as the link, so a save through it cannot create the file
  /// it names.
  func testFollowingALinkToAMissingNameGivesThatName() throws {
    let dangling = try link("dangling", to: "missing.txt")

    XCTAssertEqual(AtomicFile.followingLinks(dangling.path), folder.path + "/missing.txt")
  }
}
