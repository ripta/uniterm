import Darwin
import Foundation
import HelperHost
import LookupWire

/// The pool's end of one running helper.
public protocol LookupHelperLink: Sendable {
  var processID: pid_t { get }

  func send(_ message: LookupAppMessage) throws

  /// Sends the helper SIGKILL and ends the connection, without waiting for either.
  func kill()
}

/// Starts helpers. A test supplies its own, to stand in for a process that does what it says.
public protocol LookupHelperStarting: Sendable {
  /// `events` is called in order, as `HelperProcess` delivers them, and may be called before this
  /// returns.
  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink
}

/// The helper in the app bundle, run as a process.
public struct LookupHelperStarter: LookupHelperStarting {
  private let location: HelperLocation
  private let reaping: HelperReaping

  public init(location: HelperLocation = .bundledLookupHelper, reaping: HelperReaping = .system) {
    self.location = location
    self.reaping = reaping
  }

  public func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    guard let url = location.url else { throw WireError.io(ENOENT) }

    let process = try HelperProcess.spawn(executable: url, reaping: reaping)
    let channel = LookupChannel(socket: process.socket)

    process.startReading(
      threadName: "uniterm.lookup.reader", read: { try channel.receive() }, deliver: events)

    return Link(process: process, channel: channel)
  }

  private struct Link: LookupHelperLink {
    let process: HelperProcess
    let channel: LookupChannel

    var processID: pid_t { process.pid }

    func send(_ message: LookupAppMessage) throws {
      try channel.send(message)
    }

    func kill() {
      process.kill()
    }
  }
}

extension HelperLocation {
  /// The lookup helper in the app bundle. A debug build honors `UNITERM_LOOKUP_HELPER`.
  public static var bundledLookupHelper: HelperLocation {
    bundled(named: "LookupHelper", debugOverride: "UNITERM_LOOKUP_HELPER")
  }
}
