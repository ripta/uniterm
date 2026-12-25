import Darwin
import Foundation

/// A file that arrived beside a message. It closes with the object unless someone takes it.
public final class LookupFile: @unchecked Sendable {
  private let lock = NSLock()
  private var descriptor: Int32?

  init(descriptor: Int32) {
    self.descriptor = descriptor
  }

  deinit {
    if let descriptor { Darwin.close(descriptor) }
  }

  /// Hands the descriptor to the caller, who closes it. Nil once it was taken.
  public func take() -> Int32? {
    lock.lock()
    defer { lock.unlock() }

    defer { descriptor = nil }

    return descriptor
  }
}

/// One message from the helper, with the open file that belongs to it.
public struct LookupIncoming: Sendable {
  public let message: LookupHelperMessage

  /// Set for `opened`, and for no other message.
  public let file: LookupFile?

  public init(message: LookupHelperMessage, file: LookupFile? = nil) {
    self.message = message
    self.file = file
  }
}

/// uniterm's end of the connection to a lookup helper. One thread receives, and any thread sends.
///
/// Anything wrong from the helper ends the connection, so a helper that sent one bad message is
/// never read again.
public final class LookupChannel: Sendable {
  private let socket: FramedSocket

  public init(socket: FramedSocket) {
    self.socket = socket
  }

  /// Exchanges hellos. It throws `versionMismatch` for a helper that speaks other messages, and the
  /// caller shows `LookupProtocol.mismatchText`.
  public func connect(version: UInt16 = LookupProtocol.version) throws {
    let incoming = try receive()

    guard case .hello(let found) = incoming.message else {
      close()
      throw WireError.badValue("the helper did not start with a hello")
    }

    guard found == version else {
      close()
      throw WireError.versionMismatch(found: found, expected: version)
    }

    try send(.hello(version: version))
  }

  public func send(_ message: LookupAppMessage) throws {
    try socket.send(message.frame())
  }

  /// Reads the next message.
  ///
  /// A read takes no byte past its own frame, so a descriptor that has arrived belongs to the
  /// message just read. So each file is claimed here with its message, and none ever waits to be
  /// taken for a later one. The socket closes what passes four unclaimed.
  public func receive() throws -> LookupIncoming {
    do {
      let frame = try socket.readFrame { LookupHelperMessage.bodyLimit(type: $0) }
      let files = socket.drainDescriptors().map { LookupFile(descriptor: $0) }
      let message = try LookupHelperMessage.decode(type: frame.type, body: frame.body)

      if case .opened = message {
        guard files.count == 1 else {
          throw WireError.badValue("an opened file did not come with its message")
        }
      } else if !files.isEmpty {
        throw WireError.badValue("a descriptor came with a message that passes none")
      }

      return LookupIncoming(message: message, file: files.first)
    } catch {
      close()
      throw error
    }
  }

  public func close() {
    socket.shutdownAndClose()
  }
}
