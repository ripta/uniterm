import Darwin
import Foundation
import ImageTestSupport
import LookupWire
import SourceAccess
import XCTest

@testable import ImageViewerModel

final class CheckedImageFileTests: XCTestCase {
  /// Catches an image file that closes a checked descriptor itself. A tab closes on the main
  /// thread, and a close on a mount that stopped answering can wait without an end.
  func testDroppingACheckedImageLeavesItsCloseToTheCloser() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-close-\(UUID().uuidString).png")
    try ImageFixtures.png(width: 4, height: 4).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let descriptor = Darwin.open(url.path, O_RDONLY)
    let held = DispatchSemaphore(value: 0)
    let asked = expectation(description: "the closer is asked")

    // The closer is held, as a close on a dead mount would hold it.
    let closer = LookupFileCloser { descriptor in
      XCTAssertFalse(Thread.isMainThread)
      asked.fulfill()
      held.wait()
      Darwin.close(descriptor)
    }

    var checked: CheckedFile? = CheckedFile(
      file: LookupFile(descriptor: descriptor, device: 1, closer: closer),
      identity: FileIdentity(device: 1, inode: 1))
    var opened: OpenedSource? = try SourceOpener.open(XCTUnwrap(checked), path: url.path).get()

    checked = nil
    XCTAssertNotNil(opened)

    opened = nil

    XCTAssertNotEqual(fcntl(descriptor, F_GETFD), -1, "the drop returned with the file still open")
    held.signal()
    wait(for: [asked], timeout: 10)
  }
}
