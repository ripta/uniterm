import AppletKit
import BrowserInspector
import Foundation
import WebKit

/// What a raw session reports to the applet, which owns the ring.
enum RawNotice {
  /// A session began for `owner`. The ring of an earlier session is gone.
  case began(owner: AppletCaller?)

  /// One record for the ring: an event, a state, or a result.
  case record(JSONValue)

  /// Events the lane or the frontend dropped, by reason.
  case dropped(reason: String, count: Int)

  /// The session ended, and the ring goes with it.
  case ended(reason: String)
}

/// What a controller's raw session holds on one tab. It belongs to the view on screen, so a
/// replaced view ends it. Nothing in it is saved.
struct RawState {
  var handle: RawControl?
  var epoch = 0
  var owner: AppletCaller?
}

/// A controller's raw protocol on one tab. Like the other watches, it ends with the run, a revoked
/// grant, the tab leaving the controller, a replaced view, the tab closing, and the user's own
/// inspector. An end resets only what raw added: the subscriptions, the lane, and the object group.
extension BrowserTab {
  var watchesRaw: Bool { directSettings.watchesRaw }

  /// The control once it is up and still delivers.
  var runningRaw: RawControl? {
    guard let handle = raw.handle, handle.isActive else { return nil }

    return handle
  }

  /// Starts the raw session. The frontend comes up later and reports through a `ready` record.
  func enableRaw(owner: AppletCaller?, gate: PrivateCapabilityGate) throws {
    directGate = gate

    try gate.run(.rawProtocol) {}

    guard !directSettings.watchesRaw else { return }

    raw.owner = owner
    directSettings.watchesRaw = true

    delegate?.tab(self, raw: .began(owner: owner))

    if let current { beginRaw(on: current) }
  }

  func beginRaw(on view: WKWebView) {
    raw.epoch += 1

    let epoch = raw.epoch
    let built = generation
    let gate = directGate

    enqueueInspector { [weak self, weak view] in
      guard let self, let view, epoch == raw.epoch, !isClosed, generation == built else { return }

      do {
        let handle = try await RawControl.start(
          on: view, gate: gate, session: sharedInspectorSession(for: view),
          onEvent: { [weak self] event in
            guard let self, epoch == raw.epoch else { return }

            recordRawEvent(event)
          },
          onLoss: { [weak self] reason, count in
            guard let self, epoch == raw.epoch else { return }

            delegate?.tab(self, raw: .dropped(reason: reason, count: count))
          },
          onEnd: { [weak self] end in
            guard let self, epoch == raw.epoch else { return }

            let ended = raw.handle

            endRaw(reason: end.name, detail: Self.detail(of: end))

            if let ended { enqueueInspector { await ended.stop() } }
          })

        guard epoch == raw.epoch, !isClosed else {
          await handle.stop()

          return
        }

        raw.handle = handle

        recordRawState("ready", [:])
      } catch {
        guard epoch == raw.epoch else { return }

        let failure = error as? InspectorStartFailure
        let reason = failure?.end.name ?? "connect-failed"
        let detail = failure.flatMap { Self.detail(of: $0.end) } ?? String(describing: error)

        endRaw(reason: reason, detail: detail)
      }
    }
  }

  /// Ends the session at once. The object group and the subscriptions go a moment later, off this
  /// call. The ring goes now, and the call waiting on it fails.
  func cutRaw(reason: String) {
    let handle = raw.handle
    let was = directSettings.watchesRaw

    raw = RawState(epoch: raw.epoch + 1)
    directSettings.watchesRaw = false

    if let handle { enqueueInspector { await handle.stop() } }

    if was { delegate?.tab(self, raw: .ended(reason: reason)) }
  }

  /// The session ended by itself. The reason stays for a script that reads afterward.
  private func endRaw(reason: String, detail: String?) {
    let was = directSettings.watchesRaw

    raw = RawState(epoch: raw.epoch + 1)
    directSettings.watchesRaw = false

    guard was else { return }

    let text = detail.map { "\(reason): \($0)" } ?? reason

    delegate?.tab(self, raw: .ended(reason: BrowserEventFields.cut(text, to: 256).text))
  }

  // MARK: Records

  private func recordRawEvent(_ event: InspectorEvent) {
    var fields: [String: JSONValue] = ["kind": .string("event"), "method": .string(event.method)]

    if let worker = event.worker { fields["worker"] = .string(worker) }

    if let json = event.paramsJSON, let data = json.data(using: .utf8),
      let value = try? JSONDecoder().decode(JSONValue.self, from: data)
    {
      fields["params"] = value
    }

    delegate?.tab(self, raw: .record(.object(fields)))
  }

  func recordRawState(_ state: String, _ fields: [String: JSONValue], reason: String? = nil) {
    var all = fields

    all["kind"] = .string("state")
    all["state"] = .string(state)

    if let reason { all["reason"] = .string(BrowserEventFields.cut(reason, to: 64).text) }

    delegate?.tab(self, raw: .record(.object(all)))
  }

  /// Reports that a handle's result is ready or failed, in the raw ring and nowhere else.
  func recordRawResult(_ handle: String, size: Int?, reason: String? = nil) {
    var fields: [String: JSONValue] = [
      "kind": .string("result"), "handle": .string(handle), "size": .number(Double(size ?? 0)),
      "error": .bool(size == nil),
    ]

    if let reason { fields["reason"] = .string(reason) }

    delegate?.tab(self, raw: .record(.object(fields)))
  }

  /// Replaces the subscriptions on the running control. The frontend's answer arrives as a record.
  func subscribeRaw(_ control: RawControl, to events: [String]) {
    enqueueInspector { [weak self, weak control] in
      guard let self, let control else { return }

      do {
        try await control.subscribe(to: events)

        recordRawState("subscribed", ["count": .number(Double(events.count))])
      } catch {
        recordRawState(
          "subscribe-failed", [:], reason: (error as? RawError)?.name ?? "failed")
      }
    }
  }
}
