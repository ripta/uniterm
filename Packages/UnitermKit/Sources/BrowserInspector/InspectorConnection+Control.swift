import Foundation

/// What the frontend reports about held interceptions, apart from the events that carry them.
public enum ControlNotice: Equatable, Sendable {
  /// The frontend's own fallback continued the request, since the host's timer never did.
  case expired(id: String)

  /// The page target changed or went away, and the requests it held went with it.
  case lost(count: Int)

  /// The frontend put the rules and the cache setting on a replacement target.
  case applied(failures: Int)
}

/// How much a reset puts back. A feature that ends resets its own part, so it never undoes
/// another feature's state on the same inspector.
public enum ControlScope: String, Sendable {
  case network
  case debug
  case raw
  case all
}

/// What a reset reported. A failure is a command WebKit refused or never answered.
public struct ControlReset: Equatable, Sendable {
  public var failures: Int
  public var continued: Int
}

extension InspectorConnection.Session {
  func finishReset(failures: Int, continued: Int) {
    finishReset(ControlReset(failures: failures, continued: continued))
  }

  func finishReset(_ report: ControlReset?) {
    guard let waiter = resetWaiter else { return }

    resetWaiter = nil
    waiter.resume(returning: report)
  }
}

extension InspectorConnection {
  /// Sends one control operation and waits for WebKit's reply to the command it makes. Control
  /// commands are never admitted through `send`. Each one is built by the bridge from its own
  /// arguments, and `method` only names the command for the reply's schema check.
  func controlOperation(method: String, operation: [String: Any]) async throws {
    let session = try admittedSession()

    guard ControlProtocol.methods.contains(method) else {
      throw InspectorError.methodRefused(method)
    }

    session.controlUsed = true

    _ = try await transmit(session, method: method, operation: operation, activation: .none)
  }

  /// Puts the frontend back as it found it. Every rule the bridge added is removed, every request it
  /// holds continues unchanged, and the cache setting returns to the frontend's own. Nothing is
  /// replayed, and nothing the frontend or the user set is touched. Returns nil when the frontend
  /// did not confirm in time.
  public func resetControl(scope: ControlScope = .all) async -> ControlReset? {
    guard let session else { return ControlReset(failures: 0, continued: 0) }

    return await resetControl(session, scope: scope)
  }

  func resetControl(_ session: Session, scope: ControlScope = .all) async -> ControlReset? {
    guard session.controlUsed else { return ControlReset(failures: 0, continued: 0) }

    let clock = clock
    let limit = timeouts.cleanup

    let report: ControlReset? = await withCheckedContinuation { continuation in
      session.resetWaiter = continuation

      session.resetTimer = Task { @MainActor in
        try? await clock.sleep(for: limit)

        session.finishReset(nil)
      }

      Task { @MainActor in
        let answer = try? await session.client.deliver(["op": "ctl-reset", "scope": scope.rawValue])

        if (answer?["ok"] as? Bool) != true { session.finishReset(nil) }
      }
    }

    session.resetTimer?.cancel()
    session.resetTimer = nil

    if let report, report.failures == 0, scope == .all { session.controlUsed = false }

    return report
  }

  /// Whether the retirement may go on. A reset that failed leaves the session's cleanup failed.
  func controlResetConfirmed(_ session: Session) async -> Bool {
    guard let report = await resetControl(session) else { return false }

    return report.failures == 0
  }
}
