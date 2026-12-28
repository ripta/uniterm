import Darwin
import Dispatch
import Foundation
import Synchronization

/// A serial queue for each device, so that a call that hangs on one device holds back that device's
/// work and no other's.
private final class DeviceQueues: @unchecked Sendable {
  private let label: String
  private let qos: DispatchQoS
  private let lock = NSLock()
  private var queues: [UInt64?: DispatchQueue] = [:]

  init(label: String, qos: DispatchQoS) {
    self.label = label
    self.qos = qos
  }

  func queue(for device: UInt64?) -> DispatchQueue {
    lock.lock()
    defer { lock.unlock() }

    let queue = queues[device] ?? DispatchQueue(label: label, qos: qos)
    queues[device] = queue

    return queue
  }
}

/// Closes files where nothing waits for the close. A close on a mount that stopped answering can
/// block, and so must not run on the main thread or on the queue the pool delivers on.
///
/// Each device has a serial queue of its own, and one more queue takes the descriptors that no reply
/// named a device for. Those come only from a helper that misbehaves, or from a connection that ends
/// before a reply is read. So a dead mount holds one thread here, and a second when such a
/// descriptor of its own blocks the shared queue. Its later files stay open until the close returns,
/// and so do later descriptors of the shared queue, whatever their device. No file of another device
/// that a reply named waits.
public final class LookupFileCloser: Sendable {
  public static let shared = LookupFileCloser()

  private let closing: @Sendable (Int32) -> Void
  private let queues = DeviceQueues(label: "uniterm.lookup.closing", qos: .utility)

  /// A test supplies its own `closing`, to hold a close back as a dead mount would.
  public init(closing: @escaping @Sendable (Int32) -> Void = { _ = Darwin.close($0) }) {
    self.closing = closing
  }

  /// Returns at once. `device` is nil for a descriptor no reply named a device for.
  public func close(_ descriptor: Int32, device: UInt64?) {
    queues.queue(for: device).async { [closing] in closing(descriptor) }
  }
}

/// Holds a passed descriptor to what its message says of it. The look at the descriptor can block on
/// a mount that stopped answering, so a reader that must go on reading runs it on the device's queue
/// here. A dead mount then holds one thread, and later files of that device wait behind it. Only so
/// many wait, each with its file open, and a file past them is let go unchecked.
public final class LookupFileChecks: Sendable {
  public static let shared = LookupFileChecks()

  private let status: @Sendable (Int32, UnsafeMutablePointer<stat>) -> Int32
  private let backlog: Int
  private let waiting = Mutex<[UInt64: Int]>([:])
  private let queues = DeviceQueues(label: "uniterm.lookup.checking", qos: .userInitiated)

  /// A test supplies its own `status`, to hold a check back as a dead mount would.
  public init(
    backlog: Int = 32,
    status: @escaping @Sendable (Int32, UnsafeMutablePointer<stat>) -> Int32 = { fstat($0, $1) }
  ) {
    self.backlog = backlog
    self.status = status
  }

  /// Runs `body` on the device's queue. False when too many of its checks wait already, and then
  /// `body` never runs.
  func later(device: UInt64, _ body: @escaping @Sendable () -> Void) -> Bool {
    let admitted = waiting.withLock { waiting in
      let held = waiting[device, default: 0]

      if held < backlog { waiting[device] = held + 1 }

      return held < backlog
    }

    guard admitted else { return false }

    queues.queue(for: device).async { [self] in
      body()
      waiting.withLock { $0[device, default: 1] -= 1 }
    }

    return true
  }

  /// A regular file or a folder, as the message says, and the one it describes. Its size and date are
  /// not compared, since a file that is being written changes both.
  func verify(_ descriptor: Int32, is info: LookupInfo) throws {
    var found = stat()
    let kind = info.kind == .folder ? S_IFDIR : S_IFREG

    guard status(descriptor, &found) == 0, found.st_mode & S_IFMT == kind else {
      throw WireError.badValue("a passed file that is not of the kind its message says")
    }

    guard UInt64(UInt32(bitPattern: found.st_dev)) == info.device, found.st_ino == info.inode else {
      throw WireError.badValue("a passed file that is not the one its message describes")
    }
  }
}

/// A file that arrived beside a message, open for reading. It closes with the object, on a
/// `LookupFileCloser`, so the last holder may drop it on any thread.
///
/// The descriptor's read position is shared by everything that holds the descriptor or a copy of
/// it. So readers use `read(upTo:at:)`, which moves none.
public final class LookupFile: Sendable {
  private let descriptor: Int32
  private let device: UInt64
  private let closer: LookupFileCloser

  /// Takes the descriptor over. Nothing else may close it.
  public init(descriptor: Int32, device: UInt64, closer: LookupFileCloser = .shared) {
    self.descriptor = descriptor
    self.device = device
    self.closer = closer
  }

  deinit {
    closer.close(descriptor, device: device)
  }

  /// Lends the descriptor for as long as `body` runs. The caller neither closes it nor keeps it.
  public func withDescriptor<Result>(_ body: (Int32) throws -> Result) rethrows -> Result {
    try withExtendedLifetime(self) { try body(descriptor) }
  }

  /// Up to `count` bytes from `offset`, and fewer only where the file ends. It can block for as
  /// long as the file's mount takes to answer.
  public func read(upTo count: Int, at offset: UInt64) throws -> Data {
    var data = Data(count: count)
    var filled = 0

    while filled < count {
      let (got, code) = withDescriptor { descriptor in
        data.withUnsafeMutableBytes { raw -> (Int, Int32) in
          let got = pread(
            descriptor, raw.baseAddress! + filled, count - filled,
            off_t(clamping: offset + UInt64(filled)))

          return (got, errno)
        }
      }

      if got < 0 {
        if code == EINTR { continue }

        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
      }

      if got == 0 { break }

      filled += got
    }

    return data.prefix(filled)
  }
}
