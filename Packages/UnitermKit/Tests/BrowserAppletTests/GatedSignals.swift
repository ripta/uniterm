import Darwin
import ProcessInspection
import ProcessTestSupport
import Synchronization

@testable import BrowserApplet

/// Records every signal a test sends through `WebContentProcess`, with what the guarded call
/// reported. `record` sends none.
final class SignalLog: Sendable {
  private struct Sent {
    var identity: ContentProcessIdentity
    var result: ProcessInspection.SignalResult
  }

  private let sent = Mutex<[Sent]>([])

  var identities: [ContentProcessIdentity] { sent.withLock { $0.map(\.identity) } }
  var pids: [pid_t] { identities.map(\.pid) }
  var results: [ProcessInspection.SignalResult] { sent.withLock { $0.map(\.result) } }

  /// Records the signal and sends none, as if the token reached the process.
  func record(_ identity: ContentProcessIdentity, _: Int32) -> ProcessInspection.SignalResult {
    add(identity, .byToken)
  }

  @discardableResult
  func add(_ identity: ContentProcessIdentity, _ result: ProcessInspection.SignalResult)
    -> ProcessInspection.SignalResult
  {
    sent.withLock { $0.append(Sent(identity: identity, result: result)) }

    return result
  }
}

/// A hang policy whose bound the test fires by hand and whose kill reaches a real process only
/// when the test recorded it through `WebContent.record(of:)`. Every signal goes to `log`.
@MainActor
func gatedPolicy(
  _ timer: ManualHangTimer, log: SignalLog? = nil,
  sample: @escaping WebContentProcess.Sample = WebContentProcess.usage
) -> HangPolicy {
  var policy = timer.policy

  policy.process = WebContentProcess(
    sample: sample,
    signal: { identity, number in
      // Only a process the test recorded is signalled. The product's identity goes to the
      // sender as read, so a start time that is off reaches no process.
      let known = learnedContent.withLock { $0.contains { $0.pid == identity.pid } }
      let result =
        known
        ? ProcessSender.send(
          number,
          ProcessRecord(pid: identity.pid, startedMicroseconds: identity.startedMicroseconds),
          expecting: .token)
        : .refused

      log?.add(identity, result)

      return result
    })

  return policy
}
