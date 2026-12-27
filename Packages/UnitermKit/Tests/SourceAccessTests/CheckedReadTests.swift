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

  /// Catches a file cut short while it was read, shown as a whole one, which reads as damaged.
  func testAFileCutShortDuringItsReadSaysItChanged() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-short-\(UUID().uuidString)")
    try Data("0123456789".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let checked = CheckedFile(
      file: LookupFile(descriptor: Darwin.open(url.path, O_RDONLY), device: 1),
      identity: FileIdentity(device: 1, inode: 1))

    // Asked before the first chunk, so the file shrinks after its size was read.
    let read = RegularFile.readAll(
      checked, path: url.path, limit: 100,
      isCancelled: {
        _ = truncate(url.path, 4)

        return false
      })

    XCTAssertThrowsError(try read.get()) { error in
      XCTAssertEqual(
        error as? FileReadError,
        .access(.unreadable(path: url.path, reason: "it changed while it was being read")))
    }
  }
}
