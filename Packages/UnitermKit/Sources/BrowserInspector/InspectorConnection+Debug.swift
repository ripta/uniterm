import Foundation

/// What the frontend reports about the debugger, apart from the pause and resume events.
public enum DebugNotice: Equatable, Sendable {
  /// The frontend put the page back: it resumed it, removed the bridge's breakpoints, and gave the
  /// exception setting back. `reason` is `host` for a call and `fallback` for the frontend's own
  /// timer. A failure is a command WebKit refused or never answered.
  case recovered(reason: String, failures: Int)

  /// The page target changed while the page was paused, so the pause ended with it.
  case lost(reason: String)

  /// The breakpoints and the exception setting went onto a replacement page target.
  case reapplied(failures: Int)

  /// Pauses the page's own code caused that nobody asked for. The frontend resumed each at once.
  case foreignPauses(count: Int)
}

extension InspectorConnection {
  /// Sends one debugger operation and waits for WebKit's reply to the command it makes. Debugger
  /// commands are never admitted through `send`. Each one is built by the bridge from its own
  /// arguments, and `method` only names the command for the reply's schema check.
  func debugOperation(
    method: String, operation: [String: Any], activation: PageActivation
  ) async throws -> InspectorReply {
    let session = try admittedSession()

    guard DebugProtocol.methods.contains(method) else {
      throw InspectorError.methodRefused(method)
    }

    session.controlUsed = true

    return try await transmit(session, method: method, operation: operation, activation: activation)
  }

  /// Asks the frontend to put the debugger back. The report arrives as a `recovered` notice. This
  /// returns whether the frontend accepted the call.
  func requestDebugRecovery() async -> Bool {
    guard let session, session.admitting else { return false }

    let answer = try? await session.client.deliver(["op": "dbg-recover"])

    return (answer?["ok"] as? Bool) == true
  }

  /// Starts a profile and waits for its compact result. The frontend ends the profile at
  /// `durationMs`, or when `stopProfile` asks. It keeps at most the bulk limit and sends it in
  /// chunks. WebKit has relayed the whole result through the app before the frontend can measure
  /// it, so the limit bounds the frontend's copy and what the host keeps.
  func fetchProfile(durationMs: Int, started: @MainActor () -> Void) async throws -> NetworkBody {
    let session: Session

    do { session = try admittedSession() } catch { throw NetworkBodyError.bridgeEnded }

    preemptRaw(session)

    guard session.body == nil else { throw NetworkBodyError.busy }

    let transfer = BodyTransfer(id: session.nextTransfer)

    session.nextTransfer += 1
    session.body = transfer
    session.controlUsed = true

    do {
      let body = try await pullProfile(session, transfer, durationMs: durationMs, started: started)

      await release(session, transfer)

      return body
    } catch {
      await release(session, transfer)

      throw error
    }
  }

  /// Ends the running profile early. The result still arrives through `fetchProfile`.
  func stopProfile() async -> Bool {
    guard let session, session.admitting else { return false }

    let answer = try? await session.client.deliver(["op": "prof-stop", "requestId": 0])

    return (answer?["ok"] as? Bool) == true
  }

  private func pullProfile(
    _ session: Session, _ transfer: BodyTransfer, durationMs: Int, started: @MainActor () -> Void
  ) async throws -> NetworkBody {
    do {
      _ = try await transmit(
        session, method: DebugProtocol.startTracking,
        operation: ["op": "prof-start", "transfer": transfer.id, "durationMs": durationMs],
        activation: .none)
    } catch InspectorError.controlRefused(let why) {
      throw Self.bodyError(why, size: nil)
    } catch {
      throw NetworkBodyError.bridgeEnded
    }

    started()

    let first = await wait(transfer, extra: .milliseconds(durationMs) + timeouts.cleanup)

    guard case .ready(_, let size, _) = first else { throw Self.error(from: first) }

    return try await drain(
      session, transfer, size: size, isText: true, limit: NetworkLimits.bodyBytes)
  }
}
