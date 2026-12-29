import Foundation
import WebKit

/// A controller's hold on the raw protocol of one web view. It attaches to the view's shared
/// inspector session and counts once toward the tab's inspector. Like the other features, it
/// belongs to the web view on screen, and its end resets only what it added.
///
/// A raw command goes through `InspectorRawAdmission` here and again in the frontend. A call that
/// fails, fails alone. A reset ends the subscriptions and releases the object group the calls
/// made, and it never touches the network or debugger state of the same inspector.
@MainActor
public final class RawControl {
  private let session: InspectorTabSession
  private let gate: PrivateCapabilityGate
  private var token = 0
  private var stopped = false
  private var stopping = false

  public static func start(
    on view: WKWebView, gate: PrivateCapabilityGate,
    timeouts: InspectorConnection.Timeouts = InspectorConnection.Timeouts(),
    session: InspectorTabSession? = nil,
    onEvent: @escaping @MainActor (InspectorEvent) -> Void,
    onLoss: @escaping @MainActor (String, Int) -> Void,
    onEnd: @escaping @MainActor (InspectorWatchEnd) -> Void
  ) async throws -> RawControl {
    try gate.run(.rawProtocol) {}

    let session = session ?? InspectorTabSession(view: view, timeouts: timeouts)
    let control = RawControl(session: session, gate: gate)

    control.token = try await session.attach(
      .raw,
      listener: InspectorTabSession.Listener(
        onEvent: { event in onEvent(event) },
        onLoss: { reason, count in onLoss(reason, count) },
        onEnd: { [weak control] end in
          control?.stopped = true
          onEnd(end)
        }))

    return control
  }

  private init(session: InspectorTabSession, gate: PrivateCapabilityGate) {
    self.session = session
    self.gate = gate
  }

  public var isActive: Bool { !stopped && session.isActive(.raw) }

  /// Replaces the raw subscriptions with `events`.
  public func subscribe(to events: [String]) async throws {
    guard isActive, let connection = session.live else { throw RawError.ended }

    try await connection.rawSubscribe(to: events)
  }

  /// Why this WebKit's registration of `method` keeps it from being sent, or nil when it matches
  /// the table.
  public func drift(of method: String) -> RawFailure? {
    session.live?.rawDrift[method].map { .drifted($0) }
  }

  /// Sends one raw command and returns the reply's JSON.
  ///
  /// A result past the inline size asks `reserve` for room before the host pulls it. A false answer
  /// refuses the result as `run-budget`, and nothing is kept.
  ///
  /// Parameters that ask for a user gesture are refused unless `activation` names the program whose
  /// call it is, and its mark runs when the command is sent.
  public func send(
    method: String, paramsJSON: String, worker: String?, activation: PageActivation, script: Bool,
    reserve: (@MainActor (Int) -> Bool)? = nil
  ) async throws -> Data {
    guard isActive, let connection = session.live else { throw RawError.ended }

    try gate.run(.rawProtocol) {}

    return try await connection.rawSend(
      method: method, paramsJSON: paramsJSON, worker: worker, activation: activation,
      script: script, reserve: reserve)
  }

  /// Ends the control. The subscriptions end, the object group is released, and no later reply
  /// counts.
  public func stop() async {
    guard !stopping else { return }

    stopping = true
    stopped = true

    await session.detach(.raw, token: token)
  }
}
