import Darwin
import Foundation
import Synchronization

/// Why a capped read stopped.
public enum FileReadError: Error, Equatable, Sendable {
  case access(SourceAccessError)

  /// The file is larger than the viewer reads. `bytes` is its size, or the count read when the
  /// file grew while it was read.
  case tooLarge(path: String, bytes: Int, limit: Int)
}

/// Where a read puts what it has got so far. The caller of a cancelled read lets the bytes go here,
/// while the read may still be inside a call that a dead drive has not answered.
public final class ReadBytes: Sendable {
  private let held = Mutex<Data?>(Data())

  public init() {}

  /// Lets the bytes go, and takes no more.
  public func drop() {
    held.withLock { $0 = nil }
  }

  /// How many bytes are held now.
  public var count: Int { held.withLock { $0?.count ?? 0 } }

  /// False once dropped, and `chunk` is not kept then.
  fileprivate func append(_ chunk: ArraySlice<UInt8>) -> Bool {
    held.withLock { data in
      guard data != nil else { return false }

      data?.append(contentsOf: chunk)

      return true
    }
  }

  /// Gives the bytes away, or nil once dropped.
  fileprivate func take() -> Data? {
    held.withLock { data in
      defer { data = nil }

      return data
    }
  }
}

/// The one way a viewer opens a file by path and decides it holds data.
///
/// The open is non-blocking, so a named pipe never stalls the caller. The file is judged from the
/// descriptor with `fstat`, which follows symlinks, so a swap between a check and the open cannot
/// slip a pipe or a device past it. A symlink to `/dev/zero` is a device and is refused.
public enum RegularFile {
  /// What `fstat` says of a regular file.
  public struct Info: Sendable, Equatable {
    public let size: Int
    public let modified: timespec

    package init(size: Int, modified: timespec) {
      self.size = size
      self.modified = modified
    }

    public static func == (lhs: Info, rhs: Info) -> Bool {
      lhs.size == rhs.size && lhs.modified.tv_sec == rhs.modified.tv_sec
        && lhs.modified.tv_nsec == rhs.modified.tv_nsec
    }
  }

  /// Opens `path` read-only. The caller owns the descriptor and closes it.
  public static func open(path: String) -> Result<
    (descriptor: Int32, info: Info), SourceAccessError
  > {
    let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)

    guard descriptor >= 0 else { return .failure(.posix(errno, path: path)) }

    return check(descriptor: descriptor, path: path).map { (descriptor, $0) }
  }

  /// Takes ownership of `descriptor`. It is kept when it is a regular file, and closed otherwise.
  public static func check(descriptor: Int32, path: String) -> Result<Info, SourceAccessError> {
    var info = stat()

    guard fstat(descriptor, &info) == 0 else {
      let code = errno
      Darwin.close(descriptor)

      return .failure(.posix(code, path: path))
    }

    guard info.st_mode & S_IFMT == S_IFREG else {
      Darwin.close(descriptor)

      return .failure(
        .notARegularFile(path: path, kind: SourceAccessError.kind(of: info.st_mode)))
    }

    return .success(Info(size: Int(info.st_size), modified: info.st_mtimespec))
  }

  /// What `fstat` says of a checked file. The descriptor stays the file's own.
  public static func info(of checked: CheckedFile, path: String) -> Result<Info, SourceAccessError>
  {
    checked.file.withDescriptor { descriptor in
      var info = stat()

      guard fstat(descriptor, &info) == 0 else { return .failure(.posix(errno, path: path)) }

      guard info.st_mode & S_IFMT == S_IFREG else {
        return .failure(
          .notARegularFile(path: path, kind: SourceAccessError.kind(of: info.st_mode)))
      }

      return .success(Info(size: Int(info.st_size), modified: info.st_mtimespec))
    }
  }

  /// Reads a checked file whole, under the same limit as a read by path.
  public static func readAll(
    _ checked: CheckedFile, path: String, limit: Int, into held: ReadBytes? = nil,
    isCancelled: () -> Bool = { false }
  ) -> Result<Data, FileReadError> {
    switch info(of: checked, path: path) {
    case .failure(let error):
      return .failure(.access(error))

    case .success(let info):
      let bytes = checked.file.withDescriptor {
        read(
          descriptor: $0, path: path, size: info.size, limit: limit, into: held,
          isCancelled: isCancelled)
      }

      return whole(bytes, path: path, size: info.size)
    }
  }

  /// Opens `path` and reads it whole. A file whose size passes `limit` is refused before it is
  /// read. The bytes actually read are counted against the limit too, since a file can grow, and a
  /// size from `fstat` can be wrong.
  public static func readAll(path: String, limit: Int) -> Result<Data, FileReadError> {
    switch open(path: path) {
    case .failure(let error):
      return .failure(.access(error))

    case .success(let opened):
      defer { Darwin.close(opened.descriptor) }

      let bytes = read(
        descriptor: opened.descriptor, path: path, size: opened.info.size, limit: limit)

      return whole(bytes, path: path, size: opened.info.size)
    }
  }

  /// Refuses a read of a whole file that ended before the size the file had as the read began. Its
  /// bytes would be shown as the file, or read as a damaged one.
  private static func whole(
    _ read: Result<Data, FileReadError>, path: String, size: Int
  ) -> Result<Data, FileReadError> {
    if case .success(let data) = read, data.count < size {
      return .failure(
        .access(.unreadable(path: path, reason: "it changed while it was being read")))
    }

    return read
  }

  /// Reads an opened regular file from its start to its end, counting the bytes against `limit`. It
  /// reads at most `limit` plus one byte, so a file that grew or whose size lied costs no more than
  /// that. It moves no read position, since a passed descriptor shares its position with every copy.
  ///
  /// `isCancelled` is asked between chunks. A read that it stops could not be checked, so nothing is
  /// concluded from it. The bytes gather in `held` when one is given, and a read whose holder is
  /// dropped stops the same way.
  public static func read(
    descriptor: Int32, path: String, size: Int, limit: Int, into held: ReadBytes? = nil,
    isCancelled: () -> Bool = { false }
  ) -> Result<Data, FileReadError> {
    guard size <= limit else {
      return .failure(.tooLarge(path: path, bytes: size, limit: limit))
    }

    let data = held ?? ReadBytes()
    let cancelled = FileReadError.access(.unchecked(path: path, reason: "The read was cancelled."))
    var total = 0
    var chunk = [UInt8](repeating: 0, count: 1 << 16)

    while true {
      if isCancelled() { return .failure(cancelled) }

      // One byte past the limit is enough to know the file passes it. The sum stays in range for
      // a limit of `Int.max`.
      let wanted = min(chunk.count - 1, limit - total) + 1

      let count = chunk.withUnsafeMutableBytes {
        pread(descriptor, $0.baseAddress, wanted, off_t(total))
      }

      if count < 0 {
        if errno == EINTR { continue }

        return .failure(.access(.posix(errno, path: path)))
      }

      if count == 0 { break }

      guard data.append(chunk[0..<count]) else { return .failure(cancelled) }

      total += count

      if total > limit {
        return .failure(.tooLarge(path: path, bytes: total, limit: limit))
      }
    }

    guard let bytes = data.take() else { return .failure(cancelled) }

    return .success(bytes)
  }
}
