import FileWatching
import FileWatchingTestSupport
import Foundation
import LookupPool
import LookupTestSupport
import LookupWire
import XCTest

@testable import WindowKit

/// A viewer's watch over a real lookup helper.
@MainActor
final class HelperFileLookingTests: XCTestCase {
  /// Catches a helper's answer read into another signature than the disk's, a change of mode that
  /// does not reach the viewer, and a lost helper that leaves the file unwatched.
  func testAFileIsFollowedThroughAHelperAcrossItsDeath() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-helper-watch-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let made = folder
    addTeardownBlock { try? FileManager.default.removeItem(at: made) }

    let file = folder.appendingPathComponent("a.txt", isDirectory: false)
    try Data("one".utf8).write(to: file)

    let pool = liveLookupPool()
    var seen: [FileSignature] = []
    var delivered: XCTestExpectation?

    let watcher = FileWatcher(url: file, looking: HelperFileLooking(pool: pool), policy: .map) {
      seen.append($0)
      delivered?.fulfill()
      delivered = nil
    }

    addTeardownBlock { @MainActor in watcher.stop() }

    let first = await watcher.signature()

    XCTAssertEqual(first, FileSignature.of(path: file.path))

    func next(_ action: () -> Void) async {
      let change = expectation(description: "a delivery")
      delivered = change
      action()
      await fulfillment(of: [change], timeout: 10)
    }

    await next { XCTAssertEqual(chmod(file.path, 0o400), 0) }

    XCTAssertEqual(seen.last, FileSignature.of(path: file.path))

    // The change is made while no helper runs, so only a look after the watch returns finds it.
    let helper = try XCTUnwrap(pool.helperProcessIDs.first)

    await next {
      XCTAssertEqual(kill(helper, SIGKILL), 0)
      XCTAssertEqual(chmod(file.path, 0o600), 0)
    }

    XCTAssertEqual(seen.last, FileSignature.of(path: file.path))
    XCTAssertNotEqual(pool.helperProcessIDs.first, helper)
  }

  /// Catches a file that can be read, in a folder that can be searched and not listed, which is
  /// then followed by nothing, with nothing said.
  func testAFileInAFolderThatMayNotBeListedIsFollowed() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-helper-search-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let made = folder
    addTeardownBlock {
      chmod(made.path, 0o700)
      try? FileManager.default.removeItem(at: made)
    }

    let file = folder.appendingPathComponent("a.txt", isDirectory: false)
    let next = folder.appendingPathComponent("b.txt", isDirectory: false)
    try Data("one".utf8).write(to: file)
    try Data("three".utf8).write(to: next)
    XCTAssertEqual(chmod(folder.path, 0o311), 0)

    var seen: [FileSignature] = []
    var delivered: XCTestExpectation?

    let watcher = FileWatcher(
      url: file, looking: HelperFileLooking(pool: liveLookupPool()), policy: .map
    ) {
      seen.append($0)
      delivered?.fulfill()
      delivered = nil
    }

    addTeardownBlock { @MainActor in watcher.stop() }

    await watcher.whenArmed()

    for change in [
      { XCTAssertEqual(rename(next.path, file.path), 0) },
      { XCTAssertEqual(unlink(file.path), 0) },
    ] {
      let expected = expectation(description: "a delivery")
      delivered = expected
      change()
      await fulfillment(of: [expected], timeout: 10)
    }

    XCTAssertEqual(seen.last, .missing)
  }
}
