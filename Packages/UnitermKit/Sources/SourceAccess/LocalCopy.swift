import Darwin
import Foundation
import LookupWire
import Synchronization

/// Why the local copy of a file was not made, where the file itself could be read.
public enum LocalCopyError: Error, Equatable, Sendable, LocalizedError {
  case changed
  case failed(Int32)

  /// The sentence a viewer shows. `subject` names the file and starts it.
  public func message(for subject: String) -> String {
    switch self {
    case .changed:
      return "\(subject) changed while it was being read. Try again."

    case .failed(let code):
      return "\(subject) could not be copied to this Mac: \(String(cString: strerror(code)))."
    }
  }

  public var errorDescription: String? { message(for: "The file") }

}

/// The disk has no room for a copy, so the file is handed on as it is.
private struct NoRoom: Error {
  static func orFailure() -> any Error {
    [ENOSPC, EDQUOT, EFBIG].contains(errno) ? NoRoom() : LocalCopyError.failed(errno)
  }
}

/// A short-lived copy, on this Mac, of a file of a drive that can stop answering. A process handed
/// the copy maps it and reads it without ever waiting on that drive.
///
/// The copy has no name by the time its first byte is written, so it is gone once its last
/// descriptor closes, however uniterm ends.
///
/// The copies of one uniterm, however many are under way, never leave less than `reservedSpace` free
/// on their volume. Each counts what it has yet to write before it writes it, and the space is asked
/// for again as a copy grows, since other apps take it too. Where a copy would leave less, none is
/// made, and the caller hands on the file itself, as it does for a file on the startup disk. A
/// process handed that file can wait on its drive.
public enum LocalCopy {
  public typealias Writer = @Sendable (Int32, UnsafeRawPointer, Int) -> Int
  public typealias Reader = (LookupFile, UnsafeMutableRawPointer, Int, off_t) -> Int

  public static let reservedSpace = 10 << 30

  /// How much is copied between two looks at the free space.
  static let spaceCheckInterval = 16 << 20

  /// The bytes that each copy under way has yet to write, by its `Held`.
  private static let claims = Mutex<[ObjectIdentifier: Int]>([:])

  /// Counts `bytes` for the copy of `held`, in place of what it had counted, where they fit above the
  /// reserve beside what the other copies have counted.
  private static func claim(
    _ bytes: Int, for held: Held, on writing: Int32, freeSpace: (Int32) throws -> Int
  ) throws {
    let own = ObjectIdentifier(held)

    try claims.withLock { claims in
      let others = claims.reduce(0) { $1.key == own ? $0 : $0 + $1.value }

      guard try freeSpace(writing) - others - bytes >= reservedSpace else { throw NoRoom() }

      claims[own] = bytes
    }
  }

  private static func claimed(by held: Held) -> Int {
    claims.withLock { $0[ObjectIdentifier(held)] ?? 0 }
  }

  /// Takes what was written off the count, which the free space now shows.
  private static func spend(_ bytes: Int, of held: Held) {
    claims.withLock { claims in
      let own = ObjectIdentifier(held)

      if let claim = claims[own] { claims[own] = max(claim - bytes, 0) }
    }
  }

  private static func release(_ held: Held) {
    claims.withLock { $0[ObjectIdentifier(held)] = nil }
  }

  public static let folder = FileManager.default.temporaryDirectory.path + "/uniterm-local-copies"

  /// What is free on the volume of `descriptor`, one of the copies' own, so no call is made on the
  /// drive the user's file is on.
  public static func freeSpace(of descriptor: Int32) throws -> Int {
    var found = statfs()

    guard fstatfs(descriptor, &found) == 0 else { throw LocalCopyError.failed(errno) }

    return Int(clamping: found.f_bavail.multipliedReportingOverflow(by: UInt64(found.f_bsize)).0)
  }

  /// Removes the names that a uniterm ended while it made a copy left behind. A uniterm that is
  /// making one now holds a lock on it from the moment the file exists, so that file stays.
  public static func removeLeftovers(in folder: String = folder) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []

    for name in names where name.hasPrefix("copy.") {
      let path = folder + "/" + name
      let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK | O_CLOEXEC)

      guard descriptor >= 0 else { continue }

      unlink(path)
      Darwin.close(descriptor)
    }
  }

  /// What a copy under way has written. The caller of a cancelled copy lets the bytes go here, and
  /// so their disk space, while the copy may still be inside a read that a dead drive has not
  /// answered.
  public final class Held: Sendable {
    private struct State {
      /// The copy's writing descriptor, set only while the copy runs.
      var writing: Int32?
      var isDropped = false
    }

    private let state = Mutex(State())

    public init() {}

    /// Lets the bytes go, and takes no more.
    public func drop() {
      state.withLock { state in
        state.isDropped = true

        if let writing = state.writing { _ = ftruncate(writing, 0) }
      }

      LocalCopy.release(self)
    }

    /// How many bytes the copy under way holds now.
    public var count: Int {
      state.withLock { state in
        var info = stat()

        guard let writing = state.writing, fstat(writing, &info) == 0 else { return 0 }

        return Int(info.st_size)
      }
    }

    fileprivate func hold(_ writing: Int32) {
      state.withLock { $0.writing = writing }
    }

    fileprivate func letGo() {
      state.withLock { $0.writing = nil }
    }

    /// False once dropped. A write that was under way as the drop came is taken back here.
    fileprivate func keeps() -> Bool {
      state.withLock { state in
        if state.isDropped, let writing = state.writing { _ = ftruncate(writing, 0) }

        return !state.isDropped
      }
    }
  }

  /// The copies' close queue, under a number no drive has. A close that hangs on a passed file then
  /// keeps no copy open, and so none of its disk space.
  private static let closingQueue = UInt64.max

  /// Copies the open file `source`, which `path` names, into a file that only the user can read, and
  /// gives that file open for reading alone. A file over `limit` bytes is refused with
  /// `FileReadError.tooLarge`, before a byte is copied when `size` already says so.
  ///
  /// Nil when the disk has no room for the copy, also part way through one, whose bytes are given
  /// back first.
  ///
  /// It reads the drive, so it runs inside the file's turn.
  public static func make(
    of source: LookupFile, path: String, size: Int, limit: Int, held: Held = Held(),
    isCancelled: () -> Bool = { false },
    read: Reader = { source, bytes, count, offset in
      source.withDescriptor { pread($0, bytes, count, offset) }
    },
    write: Writer = { Darwin.write($0, $1, $2) }, closer: LookupFileCloser = .shared,
    freeSpace: (Int32) throws -> Int = { try LocalCopy.freeSpace(of: $0) }
  ) throws -> (file: LookupFile, size: Int)? {
    guard size <= limit else {
      throw FileReadError.tooLarge(path: path, bytes: size, limit: limit)
    }

    do {
      return try copy(
        of: source, path: path, size: size, limit: limit, held: held, isCancelled: isCancelled,
        read: read, write: write, closer: closer, freeSpace: freeSpace)
    } catch is NoRoom {
      // The file goes on as it is, so the limit is held to what it measures now.
      var found = stat()

      guard source.withDescriptor({ fstat($0, &found) }) == 0 else {
        throw FileReadError.access(.posix(errno, path: path))
      }

      guard found.st_size <= limit else {
        throw FileReadError.tooLarge(path: path, bytes: Int(found.st_size), limit: limit)
      }

      return nil
    }
  }

  private static func copy(
    of source: LookupFile, path: String, size: Int, limit: Int, held: Held,
    isCancelled: () -> Bool, read: Reader, write: Writer, closer: LookupFileCloser,
    freeSpace: (Int32) throws -> Int
  ) throws -> (file: LookupFile, size: Int) {
    let (writing, reading) = try unnamedFile()
    var isWhole = false

    held.hold(writing)
    defer {
      held.letGo()
      release(held)

      // A copy that stopped gives its space back now, not once its descriptors close.
      if !isWhole { _ = ftruncate(writing, 0) }

      Darwin.close(writing)
    }

    let copy = LookupFile(descriptor: reading, device: closingQueue, closer: closer)
    var copied = 0
    var nextSpaceCheck = 0
    var chunk = [UInt8](repeating: 0, count: 1 << 16)

    while true {
      if isCancelled() { throw CancellationError() }

      if copied >= nextSpaceCheck {
        try claim(max(size - copied, 0), for: held, on: writing, freeSpace: freeSpace)
        nextSpaceCheck += spaceCheckInterval
      }

      // One byte past the limit is enough to know that a file which grew passes it.
      let wanted = min(chunk.count - 1, limit - copied) + 1
      let count = chunk.withUnsafeMutableBytes { bytes in
        read(source, bytes.baseAddress!, wanted, off_t(copied))
      }

      if count == 0 {
        // A file cut short would be handed on as a whole one, and read as damaged.
        guard copied >= size else { throw LocalCopyError.changed }
        guard held.keeps() else { throw CancellationError() }

        isWhole = true

        return (copy, copied)
      }

      if count < 0 {
        if errno == EINTR { continue }

        throw FileReadError.access(.posix(errno, path: path))
      }

      guard copied + count <= limit else {
        throw FileReadError.tooLarge(path: path, bytes: copied + count, limit: limit)
      }

      // A file that grew past its size has nothing counted for what it grew by.
      if claimed(by: held) < count {
        try claim(count, for: held, on: writing, freeSpace: freeSpace)
      }

      try chunk.withUnsafeBytes { bytes in
        var written = 0

        while written < count {
          let done = write(writing, bytes.baseAddress! + written, count - written)

          if done > 0 {
            written += done
          } else if done == 0 || errno != EINTR {
            throw NoRoom.orFailure()
          }
        }
      }

      guard held.keeps() else { throw CancellationError() }

      spend(count, of: held)
      copied += count
    }
  }

  /// A file in uniterm's own temporary folder that no longer has a name, open once to write it and
  /// once to read it.
  static func unnamedFile(
    in folder: String = folder,
    created: (String) -> Void = { _ in }
  ) throws -> (writing: Int32, reading: Int32) {

    if mkdir(folder, 0o700) != 0, errno != EEXIST { throw NoRoom.orFailure() }

    var template = Array((folder + "/copy.XXXXXX").utf8CString)
    // Close-on-exec from the start, so no child started meanwhile inherits a way to write the copy.
    // Locked from the start, so another uniterm's `removeLeftovers` leaves it.
    let writing = template.withUnsafeMutableBufferPointer {
      mkostemp($0.baseAddress!, O_CLOEXEC | O_EXLOCK)
    }

    guard writing >= 0 else { throw NoRoom.orFailure() }

    created(folder)

    let reading = template.withUnsafeBufferPointer {
      Darwin.open($0.baseAddress!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    let openFailure = reading < 0 ? NoRoom.orFailure() : nil

    template.withUnsafeBufferPointer { _ = unlink($0.baseAddress!) }

    if let openFailure {
      Darwin.close(writing)

      throw openFailure
    }

    return (writing, reading)
  }
}
