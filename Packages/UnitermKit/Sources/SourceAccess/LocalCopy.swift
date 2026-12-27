import Darwin
import Foundation
import LookupWire

/// Why the local copy of a file was not made, where the file itself could be read.
public enum LocalCopyError: Error, Equatable, Sendable, LocalizedError {
  case diskFull
  case changed
  case failed(Int32)

  /// The sentence a viewer shows. `subject` names the file and starts it.
  public func message(for subject: String) -> String {
    switch self {
    case .diskFull:
      return "\(subject) could not be copied to this Mac, because the disk is full. "
        + "Free up space, then try again."

    case .changed:
      return "\(subject) changed while it was being read. Try again."

    case .failed(let code):
      return "\(subject) could not be copied to this Mac: \(String(cString: strerror(code)))."
    }
  }

  public var errorDescription: String? { message(for: "The file") }

  fileprivate static func current() -> LocalCopyError {
    [ENOSPC, EDQUOT, EFBIG].contains(errno) ? .diskFull : .failed(errno)
  }
}

/// A short-lived copy, on this Mac, of a file of a drive that can stop answering. A process handed
/// the copy maps it and reads it without ever waiting on that drive.
///
/// The copy has no name by the time its first byte is written, so it is gone once its last
/// descriptor closes, however uniterm ends.
public enum LocalCopy {
  public typealias Writer = @Sendable (Int32, UnsafeRawPointer, Int) -> Int

  /// The copies' close queue, under a number no drive has. A close that hangs on a passed file then
  /// keeps no copy open, and so none of its disk space.
  private static let closingQueue = UInt64.max

  /// Copies the open file `source`, which `path` names, into a file that only the user can read, and
  /// gives that file open for reading alone. A file over `limit` bytes is refused with
  /// `FileReadError.tooLarge`, before a byte is copied when `size` already says so.
  ///
  /// It reads the drive, so it runs inside the file's turn.
  public static func make(
    of source: LookupFile, path: String, size: Int, limit: Int,
    isCancelled: () -> Bool = { false }, write: Writer = { Darwin.write($0, $1, $2) },
    closer: LookupFileCloser = .shared
  ) throws -> (file: LookupFile, size: Int) {
    guard size <= limit else {
      throw FileReadError.tooLarge(path: path, bytes: size, limit: limit)
    }

    let (writing, reading) = try unnamedFile()
    defer { Darwin.close(writing) }

    let copy = LookupFile(descriptor: reading, device: closingQueue, closer: closer)
    var copied = 0
    var chunk = [UInt8](repeating: 0, count: 1 << 16)

    while true {
      if isCancelled() { throw CancellationError() }

      // One byte past the limit is enough to know that a file which grew passes it.
      let wanted = min(chunk.count - 1, limit - copied) + 1
      let count = chunk.withUnsafeMutableBytes { bytes in
        source.withDescriptor { pread($0, bytes.baseAddress, wanted, off_t(copied)) }
      }

      if count == 0 {
        // A file cut short would be handed on as a whole one, and read as damaged.
        guard copied >= size else { throw LocalCopyError.changed }

        return (copy, copied)
      }

      if count < 0 {
        if errno == EINTR { continue }

        throw FileReadError.access(.posix(errno, path: path))
      }

      guard copied + count <= limit else {
        throw FileReadError.tooLarge(path: path, bytes: copied + count, limit: limit)
      }

      try chunk.withUnsafeBytes { bytes in
        var written = 0

        while written < count {
          let done = write(writing, bytes.baseAddress! + written, count - written)

          if done > 0 {
            written += done
          } else if done == 0 || errno != EINTR {
            throw LocalCopyError.current()
          }
        }
      }

      copied += count
    }
  }

  /// A file in uniterm's own temporary folder that no longer has a name, open once to write it and
  /// once to read it.
  private static func unnamedFile() throws -> (writing: Int32, reading: Int32) {
    let folder = FileManager.default.temporaryDirectory.path + "/uniterm-local-copies"

    if mkdir(folder, 0o700) != 0, errno != EEXIST { throw LocalCopyError.current() }

    var template = Array((folder + "/copy.XXXXXX").utf8CString)
    // Close-on-exec from the start, so no child started meanwhile inherits a way to write the copy.
    let writing = template.withUnsafeMutableBufferPointer {
      mkostemp($0.baseAddress!, O_CLOEXEC)
    }

    guard writing >= 0 else { throw LocalCopyError.current() }

    let reading = template.withUnsafeBufferPointer {
      Darwin.open($0.baseAddress!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    let openFailure = reading < 0 ? LocalCopyError.current() : nil

    template.withUnsafeBufferPointer { _ = unlink($0.baseAddress!) }

    if let openFailure {
      Darwin.close(writing)

      throw openFailure
    }

    return (writing, reading)
  }
}
