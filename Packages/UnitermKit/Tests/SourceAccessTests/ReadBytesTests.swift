import Foundation
import XCTest

@testable import SourceAccess

/// The bytes of a read are held where a cancelled caller can let them go.
final class ReadBytesTests: XCTestCase {
  /// Catches a cancelled read that goes on holding what it built, which a read stuck on its drive
  /// would do until the drive answered.
  func testDroppedBytesAreLetGoAndNoMoreAreTaken() throws {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-bytes-\(UUID().uuidString)")

    try Data(repeating: 1, count: 300_000).write(to: url)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }

    let descriptor = open(url.path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0)

    defer { close(descriptor) }

    let held = ReadBytes()
    var chunks = 0
    var before = 0
    let read = RegularFile.read(
      descriptor: descriptor, path: url.path, size: 300_000, limit: .max, into: held,
      isCancelled: {
        chunks += 1

        if chunks == 3 {
          before = held.count
          held.drop()
        }

        return false
      })

    XCTAssertGreaterThan(before, 0)
    XCTAssertEqual(held.count, 0)

    guard case .failure = read else { return XCTFail("a dropped read gave bytes") }
  }
}
