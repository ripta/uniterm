import Darwin
import Foundation

/// The file handling both trust stores share. Each store keeps its own format and its own errors.
/// The helpers report a failure as the text a store wraps in its own error type.
enum LockedFile {
  /// Reads at most one byte past `maxBytes`, so a huge file is refused without reading it all. Only
  /// a regular file is read. The open never waits, so a FIFO or a device in the file's place
  /// cannot hold the lock that every other read needs.
  ///
  /// A missing file throws `CocoaError(.fileReadNoSuchFile)`, so a caller can tell it from a
  /// failure. Any other failure throws `fail` with a message.
  static func readBounded(
    _ url: URL, maxBytes: Int, fail: (String) -> any Error
  ) throws -> Data {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)

    guard descriptor >= 0 else {
      if errno == ENOENT { throw CocoaError(.fileReadNoSuchFile) }

      throw fail("cannot open \(url.path): \(String(cString: strerror(errno)))")
    }

    defer { close(descriptor) }

    var info = stat()

    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw fail("\(url.path) is not a regular file")
    }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    while data.count <= maxBytes {
      let count = Darwin.read(descriptor, &buffer, buffer.count)

      if count < 0, errno == EINTR { continue }

      guard count >= 0 else {
        throw fail("cannot read \(url.path): \(String(cString: strerror(errno)))")
      }

      if count == 0 { break }

      data.append(contentsOf: buffer[0..<count])
    }

    return data
  }

  /// Runs `body` while holding an exclusive `flock` on the lock file at `lockURL`. The caller makes
  /// the folder first.
  static func locked<T>(
    at lockURL: URL, fail: (String) -> any Error, _ body: () throws -> T
  ) throws -> T {
    let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)

    guard descriptor >= 0 else {
      throw fail("cannot open \(lockURL.path): \(String(cString: strerror(errno)))")
    }

    defer { close(descriptor) }

    while flock(descriptor, LOCK_EX) != 0 {
      guard errno == EINTR else {
        throw fail("cannot lock \(lockURL.path): \(String(cString: strerror(errno)))")
      }
    }

    defer { flock(descriptor, LOCK_UN) }

    return try body()
  }
}
