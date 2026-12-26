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
  /// `events` may be called before this returns. It is called in the order `HelperProcess` delivers
  /// in, except for a message that passes a file. That one comes once its file has been checked, from
  /// the queue of the check. It can so follow later messages, or `closed` or `exited`, and can run at
  /// the same time as a call from the reader thread.
  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink
}

/// The helper in the app bundle, run as a process.
public struct LookupHelperStarter: LookupHelperStarting {
  private let location: HelperLocation
  private let reaping: HelperReaping

  private let checks: LookupFileChecks

  public init(
    location: HelperLocation = .bundledLookupHelper, reaping: HelperReaping = .system,
    checks: LookupFileChecks = .shared
  ) {
    self.location = location
    self.reaping = reaping
    self.checks = checks
  }

  public func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    guard let url = location.url else { throw WireError.io(ENOENT) }

    let process = try HelperProcess.spawn(executable: url, reaping: reaping)
    let channel = LookupChannel(socket: process.socket, checks: checks)

    // The reader reports the helper's end, so it never waits on a passed file. A read gives nil for
    // a message whose file is still being checked, which the channel delivers itself.
    process.startReading(
      threadName: "uniterm.lookup.reader",
      read: { try channel.receive { events(.message($0)) } },
      deliver: { read in
        switch read {
        case .message(let incoming):
          if let incoming { events(.message(incoming)) }

        case .violation(let reason): events(.violation(reason))
        case .closed: events(.closed)
        case .exitDelayed: events(.exitDelayed)
        case .exited(let status): events(.exited(status))
        }
      })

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
