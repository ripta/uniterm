import Darwin
import Foundation
import LookupWire
import XCTest

@testable import SourceAccess

final class CheckedReadTests: XCTestCase {
  /// Catches a read that goes by the descriptor's position, which every copy of a passed
  /// descriptor shares, so another reader of the same open file leaves this one short.
  func testACheckedFileIsReadFromItsStartWhereverItsPositionIs() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-position-\(UUID().uuidString)")
    try Data("checked".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let descriptor = Darwin.open(url.path, O_RDONLY)
    XCTAssertEqual(lseek(descriptor, 0, SEEK_END), 7)

    let checked = CheckedFile(
      file: LookupFile(descriptor: descriptor, device: 1),
      identity: FileIdentity(device: 1, inode: 1))
    let read = RegularFile.readAll(checked, path: url.path, limit: 100)

    XCTAssertEqual(try read.get(), Data("checked".utf8))
    XCTAssertEqual(lseek(descriptor, 0, SEEK_CUR), 7, "and the read moved nothing")
  }
}
