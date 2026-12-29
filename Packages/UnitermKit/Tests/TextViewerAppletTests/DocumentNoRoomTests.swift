import Darwin
import DocumentTestSupport
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest

@testable import TextViewerApplet

/// The decoder's file for a document of another drive, on a disk with no room for a copy.
@MainActor
final class DocumentNoRoomTests: XCTestCase {
  private static let slow: UInt64 = 100

  /// Catches a document that does not open because there is no room for its copy, and a Markdown
  /// image of another drive the same.
  func testWithNoRoomForACopyTheDecoderGetsTheFileItself() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("letter.txt", Data("Words.".utf8))
    let reads = DriveReads(volumes: { [] })
    var original = stat()
    XCTAssertEqual(stat(file.path, &original), 0)

    reads.freeSpace = { _ in 0 }

    let size = Int(original.st_size)
    let slow = FileIdentity(device: Self.slow, inode: 0)

    let read = try await reads.run(onDriveOf: slow, as: .view) { turn in
      let checked = CheckedFile(
        file: LookupFile.passed(Darwin.open(file.path, O_RDONLY)), identity: slow)

      return try OpenedDocumentFile.reading(
        checked, path: file.path, limit: 1 << 20, turn: turn)
    }
    let drawn = try await reads.run(onDriveOf: slow, as: .view) { turn in
      try OpenedDocumentFile.drawing(
        LookupFile.passed(Darwin.open(file.path, O_RDONLY)), path: "a", size: size,
        limit: 1 << 20, turn: turn, held: LocalCopy.Held())
    }

    for handed in [read, drawn] {
      var found = stat()
      XCTAssertEqual(fstat(handed.descriptor, &found), 0)
      XCTAssertEqual(found.st_ino, original.st_ino)
      XCTAssertEqual(handed.size, size)
    }
  }
}
