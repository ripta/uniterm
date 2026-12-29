import Darwin
import Dispatch
import Foundation
import LookupWire
import Synchronization
import XCTest

@testable import SourceAccess

/// The copy a decoder is handed in place of a file it could get stuck on.
final class LocalCopyTests: XCTestCase {
  /// The copy of a call that was to make one.
  private func made(_ copy: (file: LookupFile, size: Int)?) throws -> (file: LookupFile, size: Int)
  {
    try XCTUnwrap(copy)
  }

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
    let copy = try made(
      LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size, write: counting))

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

  /// A source of `size` zero bytes that takes no room on disk.
  private func sparseSource(_ size: Int) throws -> LookupFile {
    let scratch = try Scratch(self)
    let file = try scratch.write("sparse.bin", "")

    XCTAssertEqual(truncate(file.path, off_t(size)), 0)

    let descriptor = Darwin.open(file.path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0, "the fixture could not be opened")

    return LookupFile(descriptor: descriptor, device: 1)
  }

  /// Catches a copy that starts where it would leave less than the reserve free, or that fails the
  /// open there.
  func testACopyThatWouldLeaveTooLittleFreeIsNotMade() throws {
    let (file, size) = try source("0123456789")
    let writes = Mutex(0)

    let counting: LocalCopy.Writer = { descriptor, bytes, count in
      writes.withLock { $0 += 1 }

      return Darwin.write(descriptor, bytes, count)
    }

    XCTAssertNil(
      try LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size, write: counting,
        freeSpace: { _ in LocalCopy.reservedSpace + size - 1 }))
    XCTAssertEqual(writes.withLock { $0 }, 0)

    XCTAssertNotNil(
      try LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size,
        freeSpace: { _ in LocalCopy.reservedSpace + size }))
  }

  /// Catches a file over the limit that is handed over because there was no room to copy it.
  func testAFileOverTheLimitIsRefusedWithNoRoomToo() throws {
    let (file, _) = try source("0123456789")

    XCTAssertThrowsError(
      try LocalCopy.make(of: file, path: "/a/b", size: 4, limit: 4, freeSpace: { _ in 0 })
    ) { XCTAssertEqual($0 as? FileReadError, .tooLarge(path: "/a/b", bytes: 10, limit: 4)) }
  }

  /// Catches a copy that looks at the disk once and then fills it, and one that keeps its bytes
  /// after it stops.
  func testACopyStopsWhenTheDiskRunsShortAndGivesItsSpaceBack() throws {
    let size = 40 << 20
    let file = try sparseSource(size)
    var looks = 0
    let kept = Mutex<Int32>(-1)

    defer { close(kept.withLock { $0 }) }

    XCTAssertNil(
      try LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size,
        write: { descriptor, bytes, count in
          kept.withLock { if $0 < 0 { $0 = dup(descriptor) } }

          return Darwin.write(descriptor, bytes, count)
        },
        freeSpace: { _ in
          looks += 1

          return looks < 2 ? Int.max / 2 : LocalCopy.reservedSpace
        }))
    XCTAssertEqual(looks, 2)
    XCTAssertEqual(Self.status(kept.withLock { $0 }).st_size, 0, "the stopped copy kept its bytes")
  }

  /// Catches copies under way at once that each count only their own bytes, and pass the reserve
  /// together.
  func testCopiesUnderWayLeaveRoomForEachOther() throws {
    let (file, size) = try source("0123456789")
    let free: @Sendable (Int32) throws -> Int = { _ in LocalCopy.reservedSpace + size + size / 2 }
    let second = Mutex<Bool?>(nil)

    let first = try LocalCopy.make(
      of: file, path: "/a/b", size: size, limit: size,
      write: { descriptor, bytes, count in
        second.withLock { second in
          if second == nil {
            second =
              (try? LocalCopy.make(
                of: file, path: "/a/b", size: size, limit: size, freeSpace: free)) != nil
          }
        }

        return Darwin.write(descriptor, bytes, count)
      },
      freeSpace: free)

    XCTAssertNotNil(first)
    XCTAssertEqual(second.withLock { $0 }, false, "a second copy took room the first had counted")
    XCTAssertNotNil(
      try LocalCopy.make(of: file, path: "/a/b", size: size, limit: size, freeSpace: free))
  }

  /// Catches a cancelled copy, still inside a read that its drive has not answered, that keeps room
  /// from the others.
  func testADroppedCopyCountsNoLonger() throws {
    let (file, size) = try source("0123456789")
    let free: @Sendable (Int32) throws -> Int = { _ in LocalCopy.reservedSpace + size + size / 2 }
    let held = LocalCopy.Held()
    let second = Mutex<Bool?>(nil)

    XCTAssertThrowsError(
      try LocalCopy.make(
        of: file, path: "/a/b", size: size, limit: size, held: held,
        write: { descriptor, bytes, count in
          held.drop()
          second.withLock { second in
            second =
              (try? LocalCopy.make(
                of: file, path: "/a/b", size: size, limit: size, freeSpace: free)) != nil
          }

          return Darwin.write(descriptor, bytes, count)
        },
        freeSpace: free)
    ) { XCTAssertTrue($0 is CancellationError, "\($0)") }

    XCTAssertEqual(second.withLock { $0 }, true)
  }

  /// Catches a copy that asks for the free space less often than it says, or at every chunk.
  func testTheFreeSpaceIsAskedAgainAsTheCopyGrows() throws {
    let size = 40 << 20
    let file = try sparseSource(size)
    var looks = 0

    _ = try LocalCopy.make(
      of: file, path: "/a/b", size: size, limit: size,
      freeSpace: { _ in
        looks += 1

        return Int.max / 2
      })

    XCTAssertEqual(looks, 3)
  }

  /// Catches a free space read that answers nothing of the volume of the copies.
  func testTheFreeSpaceOfAVolumeIsRead() throws {
    let (file, _) = try source("x")

    XCTAssertGreaterThan(try file.withDescriptor { try LocalCopy.freeSpace(of: $0) }, 0)
  }

  /// Catches a launch that leaves a file a uniterm left behind, or takes one that a running
  /// uniterm has just made and still holds.
  func testLeftoversGoAndAFileStillBeingMadeStays() throws {
    let scratch = try Scratch(self)
    let left = try scratch.write("copy.AAAAAA", "")
    let making = try scratch.write("copy.BBBBBB", "")
    let holding = Darwin.open(making.path, O_WRONLY | O_EXLOCK)

    defer { close(holding) }

    LocalCopy.removeLeftovers(in: left.deletingLastPathComponent().path)

    XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: making.path))
  }

  /// Catches a new copy that another uniterm's launch can remove before it has opened it.
  func testACopyBeingMadeSurvivesAnotherLaunch() throws {
    let scratch = try Scratch(self)
    let folder = try scratch.write("mark", "").deletingLastPathComponent().path + "/copies"

    let (writing, reading) = try LocalCopy.unnamedFile(in: folder) {
      LocalCopy.removeLeftovers(in: $0)
    }

    close(writing)
    close(reading)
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

  /// Catches a disk that is full all the same, which fails the open of a file that needs no copy.
  func testAFullDiskHandsOverNoCopy() throws {
    let (file, size) = try source("0123456789")

    let full: LocalCopy.Writer = { _, _, _ in
      errno = ENOSPC

      return -1
    }

    XCTAssertNil(try LocalCopy.make(of: file, path: "/a/b", size: size, limit: size, write: full))
  }
}
