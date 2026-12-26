import Darwin
import Foundation

/// One message from the helper, with the open file that belongs to it.
public struct LookupIncoming: Sendable {
  public let message: LookupHelperMessage

  /// Set for the `opened` of a regular file or of a folder that is passed, and for no other message.
  public let file: LookupFile?

  /// True for an `opened` whose file was let go with no check, since too many checks of its device
  /// waited already. Nothing is known of the path then.
  public let isUnchecked: Bool

  public init(message: LookupHelperMessage, file: LookupFile? = nil, isUnchecked: Bool = false) {
    self.message = message
    self.file = file
    self.isUnchecked = isUnchecked
  }
}

/// uniterm's end of the connection to a lookup helper. One thread receives, and any thread sends.
///
/// Anything wrong from the helper ends the connection, so a helper that sent one bad message is
/// never read again.
public final class LookupChannel: Sendable {
  private let socket: FramedSocket
  private let closer: LookupFileCloser

  private let checks: LookupFileChecks

  public init(
    socket: FramedSocket, closer: LookupFileCloser = .shared, checks: LookupFileChecks = .shared
  ) {
    self.socket = socket
    self.closer = closer
    self.checks = checks

    // What arrived and was never claimed is closed by whoever ends the connection, which may be a
    // thread that cannot wait.
    socket.closeUnclaimed { closer.close($0, device: nil) }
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

  /// Reads the next message, and checks the file it passes before returning it. The check can block
  /// on a mount that stopped answering, so a reader that must hear of the connection's end uses
  /// `receive(later:)`.
  public func receive() throws -> LookupIncoming {
    let (incoming, facts) = try next()

    if let facts { try check(incoming, is: facts) }

    return incoming
  }

  /// Reads the next message without waiting on the file it passes. It returns a message that passes
  /// none. One with a file gives nil, and goes to `later` once the file has been checked on the
  /// queue of its device. It can so arrive after messages sent later, or after the end of the
  /// connection. It is the one reply to its request, so no other depends on its place. A file that
  /// fails the check ends the connection, and `later` is not called.
  public func receive(later: @escaping @Sendable (LookupIncoming) -> Void) throws
    -> LookupIncoming?
  {
    let (incoming, facts) = try next()

    guard let facts else { return incoming }

    let queued = checks.later(device: facts.device) { [self] in
      guard (try? check(incoming, is: facts)) != nil else { return }

      later(incoming)
    }

    return queued ? nil : LookupIncoming(message: incoming.message, isUnchecked: true)
  }

  /// Reads one message and claims its descriptor. A file comes back with the facts it has yet to be
  /// checked against.
  ///
  /// A read takes no byte past its own frame, so a descriptor that has arrived belongs to the
  /// message just read. So each file is claimed here with its message, and none ever waits to be
  /// taken for a later one. The socket closes what passes four unclaimed.
  private func next() throws -> (LookupIncoming, LookupInfo?) {
    do {
      let frame = try socket.readFrame { LookupHelperMessage.bodyLimit(type: $0) }
      var passed = socket.drainDescriptors()

      // A refused descriptor closes on the queue of the device its reply names, when it names one.
      var device: UInt64?

      defer {
        for descriptor in passed { closer.close(descriptor, device: device) }
      }

      let message = try LookupHelperMessage.decode(type: frame.type, body: frame.body)
      var opened: LookupInfo?

      if case .opened(_, let facts) = message {
        device = facts.info.device

        if facts.info.kind == .regularFile || facts.passesFolder { opened = facts.info }
      }

      if let opened {
        guard passed.count == 1 else {
          throw WireError.badValue("an opened file did not come with its message")
        }

        let file = LookupFile(
          descriptor: passed.removeFirst(), device: opened.device, closer: closer)

        return (LookupIncoming(message: message, file: file), opened)
      }

      guard passed.isEmpty else {
        throw WireError.badValue("a descriptor came with a message that passes none")
      }

      return (LookupIncoming(message: message), nil)
    } catch {
      close()
      throw error
    }
  }

  private func check(_ incoming: LookupIncoming, is info: LookupInfo) throws {
    do {
      try incoming.file?.withDescriptor { try checks.verify($0, is: info) }
    } catch {
      close()
      throw error
    }
  }

  public func close() {
    socket.shutdownAndClose()
  }
}
