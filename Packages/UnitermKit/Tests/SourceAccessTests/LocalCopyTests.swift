import Darwin
import Dispatch
import Foundation
import LookupWire
import Synchronization
import XCTest

@testable import SourceAccess

/// The copy a decoder is handed in place of a file it could get stuck on.
final class LocalCopyTests: XCTestCase {
  private func source(_ text: String) throws -> (LookupFile, Int) {
    let scratch = try Scratch(self)
    let file = try scratch.write("source.bin", text)
    let descriptor = Darwin.open(file.path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0, "the fixture could not be opened")

    return (LookupFile(descriptor: descriptor, device: 1), text.utf8.count)
  }

  private static func status(_ descriptor: Int32) -> stat {
    var found = stat()
    XCTAssertEqual(fstat(descriptor, &found), 0)

    return found
  }

  /// Catches a copy that another user can read, that keeps a name on disk, that a decoder can
  /// write, or that holds other bytes.
  func testTheCopyHasNoNameIsTheUsersAloneAndIsReadOnly() throws {
    let text = String(repeating: "abcdefgh", count: 40_000)
    let (file, size) = try source(text)
    let linksAtTheFirstWrite = Mutex<Int?>(nil)

    let counting: LocalCopy.Writer = { descriptor, bytes, count in
      linksAtTheFirstWrite.withLock { links in
        if links == nil { links = Int(Self.status(descriptor).st_nlink) }
      }

      return Darwin.write(descriptor, bytes, count)
    }
    let copy = try LocalCopy.make(
      of: file, path: "/a/b", size: size, limit: size, write: counting)

    copy.file.withDescriptor { descriptor in
      let found = Self.status(descriptor)

      XCTAssertEqual(found.st_nlink, 0)
      XCTAssertEqual(found.st_mode & 0o077, 0)
      XCTAssertEqual(fcntl(descriptor, F_GETFL) & O_ACCMODE, O_RDONLY)
    }

    XCTAssertEqual(linksAtTheFirstWrite.withLock { $0 }, 0, "bytes were written under a name")
    XCTAssertEqual(copy.size, size)
    XCTAssertEqual(try copy.file.read(upTo: size + 1, at: 0), Data(text.utf8))
  }

  /// Catches a file past the limit that is copied before it is refused.
  func testAFileOverTheLimitIsRefusedWithNothingCopied() throws {
    let (file, size) = try source("0123456789")
    let writes = Mutex(0)

    let counting: LocalCopy.Writer = { descriptor, bytes, count in
      writes.withLock { $0 += 1 }

      return Darwin.write(descriptor, bytes, count)
    }

    XCTAssertThrowsError(
      try LocalCopy.make(of: file, path: "/a/b", size: size, limit: 4, write: counting)
    ) { error in
      XCTAssertEqual(error as? FileReadError, .tooLarge(path: "/a/b", bytes: 10, limit: 4))
    }

    XCTAssertEqual(writes.withLock { $0 }, 0)
  }

  /// Catches a cancelled copy that keeps its bytes while a read of a dead drive does not return.
  func testDroppingACopyUnderAStuckReadLetsItsBytesGo() throws {
    let size = 3 << 20
    let (file, _) = try source(String(repeating: "x", count: size))
    let held = LocalCopy.Held()
    var reads = 0
    var before = 0
    var during = -1

    XCTAssertThrowsError(
      try LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size, held: held,
        read: { source, bytes, count, offset in
          reads += 1

          // The second read stands for one that the drive has not answered.
          if reads == 2 {
            before = held.count
            held.drop()
            during = held.count
          }

          return source.withDescriptor { pread($0, bytes, count, offset) }
        })
    ) { XCTAssertTrue($0 is CancellationError, "\($0)") }

    XCTAssertGreaterThan(before, 0)
    XCTAssertEqual(during, 0)
    XCTAssertEqual(reads, 2)
  }

  /// Catches a file that grew past the limit since its size was read, copied whole.
  func testAFileThatGrewPastTheLimitIsRefused() throws {
    let (file, _) = try source("0123456789")

    XCTAssertThrowsError(try LocalCopy.make(of: file, path: "/a/b", size: 2, limit: 4)) { error in
      XCTAssertEqual(error as? FileReadError, .tooLarge(path: "/a/b", bytes: 5, limit: 4))
    }
  }

  /// Catches a closed tab whose copy goes on to the end.
  func testACancelledCopyStops() throws {
    let (file, size) = try source(String(repeating: "a", count: 300_000))
    let writes = Mutex(0)

    let counting: LocalCopy.Writer = { descriptor, bytes, count in
      writes.withLock { $0 += 1 }

      return Darwin.write(descriptor, bytes, count)
    }

    XCTAssertThrowsError(
      try LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size,
        isCancelled: { writes.withLock { $0 > 0 } }, write: counting)
    ) { error in
      XCTAssertTrue(error is CancellationError, "\(error)")
    }

    XCTAssertEqual(writes.withLock { $0 }, 1)
  }

  private final class Count: Sendable {
    private let count = Mutex(0)

    func next() -> Int {
      count.withLock { count in
        count += 1

        return count
      }
    }
  }

  /// A closer whose first close does not return until the test lets it, as one on a dead mount.
  private final class StuckCloser: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    let closer: LookupFileCloser
    let second = DispatchSemaphore(value: 0)

    init() {
      let calls = Count()
      let gate = gate
      let second = second

      closer = LookupFileCloser { descriptor in
        let call = calls.next()

        if call == 1 { gate.wait() }

        Darwin.close(descriptor)

        if call == 2 { second.signal() }
      }
    }

    func release() {
      gate.signal()
    }
  }

  private func descriptor() -> Int32 {
    let descriptor = Darwin.open("/dev/null", O_RDONLY)
    XCTAssertGreaterThanOrEqual(descriptor, 0)

    return descriptor
  }

  /// Catches a copy that closes behind a descriptor of no known drive. One such close that hangs
  /// would keep every later copy open, and its disk space with it.
  func testTheCopyClosesBehindNoOtherFile() throws {
    let stuck = StuckCloser()
    defer { stuck.release() }

    _ = LookupFile(descriptor: descriptor(), device: 0, closer: stuck.closer)

    do {
      let (file, size) = try source("0123456789")
      _ = try LocalCopy.make(of: file, path: "/a/b", size: size, limit: size, closer: stuck.closer)
    }

    XCTAssertEqual(stuck.second.wait(timeout: .now() + 5), .success)
  }

  /// Catches a file cut short while it was copied, handed on as a whole one that reads as damaged.
  func testAFileThatEndsBeforeItsSizeSaysItChanged() throws {
    let (file, size) = try source("0123456789")

    XCTAssertThrowsError(
      try LocalCopy.make(of: file, path: "/a/b", size: size + 5, limit: 100)
    ) { error in
      XCTAssertEqual(error as? LocalCopyError, .changed)
    }
  }

  /// Catches a full disk that reads as a damaged file.
  func testAFullDiskSaysSo() throws {
    let (file, size) = try source("0123456789")

    let full: LocalCopy.Writer = { _, _, _ in
      errno = ENOSPC

      return -1
    }

    XCTAssertThrowsError(
      try LocalCopy.make(of: file, path: "/a/b", size: size, limit: size, write: full)
    ) { error in
      XCTAssertEqual(error as? LocalCopyError, .diskFull)
    }

    XCTAssertTrue(LocalCopyError.diskFull.message(for: "The file").contains("disk is full"))
  }
}
