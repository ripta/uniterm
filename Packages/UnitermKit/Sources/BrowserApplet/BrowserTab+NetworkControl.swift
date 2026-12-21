import AppletKit
import BrowserInspector
import Foundation
import WebKit

/// How long a held request waits for its answer, and the clock that measures it. A test supplies a
/// clock it moves by hand. The deadline is a policy value with no setting.
struct InterceptTiming {
  var clock: any Clock<Duration> = ContinuousClock()
  var deadline: Duration = .seconds(30)
}

/// What a controller's network control holds on one tab. It belongs to the view on screen, so a
/// replaced view ends it. Nothing in it is saved.
struct NetworkControlState {
  struct Binding: Equatable {
    var number: Int
    var navigation: Int
    var view: Int
    var epoch: Int
    var owner: AppletCaller?
  }

  var handle: NetworkControl?
  var epoch = 0
  var owner: AppletCaller?
  var timing = InterceptTiming()

  /// Work the controller asked for before the frontend finished starting. It runs in order once the
  /// control is up.
  var queue: [@MainActor (NetworkControl) -> Void] = []
  var starting = false

  /// References the tab handed out. A serial never repeats on one tab, so a reference from an
  /// earlier control never names a later one.
  var ruleSerial = 0
  var interceptSerial = 0

  /// A rule's reference to the control's own number, which is 0 until the control has taken it.
  var rules: [String: Int] = [:]
  var ruleRefs: [Int: String] = [:]
  var intercepts: [String: Binding] = [:]
  var interceptRefs: [Int: String] = [:]
  var interceptOrder: [String] = []
  var lostTotal = 0
}

/// A controller's network control on one tab: interception rules, the requests they hold, and the
/// cache setting. Like the watches, it belongs to the web view on screen. The run's end, a revoked
/// grant, the tab leaving the controller, a replaced view, and the tab closing end it, and so does
/// the user's own inspector.
///
/// Everything a controller held is put back when control ends. Rules go, held requests continue
/// unmodified, and the cache returns to the inspector's own setting. No request is replayed.
extension BrowserTab {
  var controlsNetwork: Bool { directSettings.controlsNetwork }

  /// Runs `work` against the control, starting it first when it is not running. The capability check
  /// is synchronous, so a build without it refuses the command. The frontend starts later and reports
  /// through page events.
  func withNetworkControl(
    owner: AppletCaller?, gate: PrivateCapabilityGate, timing: InterceptTiming,
    _ work: @escaping @MainActor (NetworkControl) -> Void
  ) throws {
    directGate = gate

    try gate.run(.networkControl) {}

    if let handle = networkControl.handle, handle.isActive {
      work(handle)

      return
    }

    networkControl.queue.append(work)

    guard !networkControl.starting else { return }

    networkControl.starting = true
    networkControl.owner = owner
    networkControl.timing = timing
    networkControl.lostTotal = 0
    directSettings.controlsNetwork = true

    if let current { beginNetworkControl(on: current) }
  }

  func beginNetworkControl(on view: WKWebView) {
    networkControl.epoch += 1

    let epoch = networkControl.epoch
    let built = generation
    let gate = directGate
    let timing = networkControl.timing

    enqueueInspector { [weak self, weak view] in
      guard let self, let view, epoch == networkControl.epoch, !isClosed, generation == built
      else { return }

      do {
        let handle = try await NetworkControl.start(
          on: view, gate: gate, session: sharedInspectorSession(for: view), clock: timing.clock,
          deadline: timing.deadline,
          onIntercept: { [weak self] intercept in
            guard let self, epoch == networkControl.epoch else { return }

            recordIntercept(intercept)
          },
          onNotice: { [weak self] notice in
            guard let self, epoch == networkControl.epoch else { return }

            recordControlNotice(notice)
          },
          onEnd: { [weak self] end in
            guard let self, epoch == networkControl.epoch else { return }

            let ended = networkControl.handle

            clearNetworkControl()
            directSettings.controlsNetwork = false

            if let ended { enqueueInspector { await ended.stop() } }

            recordControlStop(end.name, detail: Self.detail(of: end))
          })

        guard epoch == networkControl.epoch, !isClosed else {
          await handle.stop()

          return
        }

        networkControl.handle = handle
        networkControl.starting = false

        record(.networkControl, ["state": .string("ready")])

        let queued = networkControl.queue

        networkControl.queue = []

        for work in queued { work(handle) }
      } catch {
        guard epoch == networkControl.epoch else { return }

        clearNetworkControl()
        directSettings.controlsNetwork = false

        if let failure = error as? InspectorStartFailure {
          recordControlStop(failure.end.name, detail: Self.detail(of: failure.end))
        } else {
          recordControlStop("connect-failed", detail: String(describing: error))
        }
      }
    }
  }

  /// Ends control at once. A request the controller held is no longer answerable, and every
  /// reference expires. The frontend puts WebKit back a moment later, off this call. `reason` names
  /// why a controller still reading is told, and nil is a silent end.
  func cutNetworkControl(reason: String? = nil) {
    let handle = networkControl.handle
    let was = directSettings.controlsNetwork

    clearNetworkControl()
    directSettings.controlsNetwork = false

    if let handle { enqueueInspector { await handle.stop() } }

    if was, let reason, !isClosed { recordControlStop(reason, detail: nil) }
  }

  /// Drops every reference and every queued piece of work, and invalidates what a late callback of
  /// the ended control would touch.
  private func clearNetworkControl() {
    let serials = (networkControl.ruleSerial, networkControl.interceptSerial)
    let epoch = networkControl.epoch + 1
    let timing = networkControl.timing

    networkControl = NetworkControlState()
    networkControl.ruleSerial = serials.0
    networkControl.interceptSerial = serials.1
    networkControl.epoch = epoch
    networkControl.timing = timing
  }

  // MARK: Rules

  /// The count of rules the controller holds, with those still waiting for the frontend.
  var controlRuleCount: Int { networkControl.rules.count }

  /// Hands out a rule's reference at once and applies the rule when the control is up. A rule the
  /// control refuses afterward is reported as `rule-failed` and gone.
  func addControlRule(
    _ rule: InterceptRule, owner: AppletCaller?, gate: PrivateCapabilityGate,
    timing: InterceptTiming
  ) throws -> String {
    networkControl.ruleSerial += 1

    let reference = "\(id)/ru\(networkControl.ruleSerial)"

    networkControl.rules[reference] = 0

    do {
      try withNetworkControl(owner: owner, gate: gate, timing: timing) { [weak self] control in
        guard let self, networkControl.rules[reference] != nil else { return }

        do {
          let number = try control.addRule(rule)

          networkControl.rules[reference] = number
          networkControl.ruleRefs[number] = reference
        } catch {
          networkControl.rules[reference] = nil

          recordControlFailure(
            "rule-failed", ["rule": .string(reference)],
            reason: (error as? NetworkControlError)?.name ?? "failed")
        }
      }
    } catch {
      networkControl.rules[reference] = nil

      throw error
    }

    return reference
  }

  /// The references of the rules the controller holds now.
  var controlRuleReferences: [String] { Array(networkControl.rules.keys) }

  func removeControlRule(_ reference: String) -> Bool {
    guard let number = networkControl.rules.removeValue(forKey: reference) else { return false }

    // The number's reference stays, so a removal WebKit refuses is reported against it.
    if number > 0, let handle = networkControl.handle { try? handle.removeRule(number) }

    let live = Set(networkControl.rules.values)

    if networkControl.ruleRefs.count > NetworkControlLimits.rules * 4 {
      networkControl.ruleRefs = networkControl.ruleRefs.filter { live.contains($0.key) }
    }

    return true
  }

  // MARK: Answers

  /// Checks `name`. A reference that is not this run's, this view's, this page's, or this control's
  /// is expired, and an expired one never reaches the frontend.
  func answerIntercept(_ name: String, caller: AppletCaller, with answer: InterceptAnswer) throws {
    guard let handle = networkControl.handle, handle.isActive else {
      throw NetworkControlError.notControlling
    }

    guard let binding = networkControl.intercepts[name], binding.owner == caller,
      binding.epoch == networkControl.epoch, binding.view == generation,
      binding.navigation == navigationGeneration
    else { throw NetworkControlError.expired }

    try handle.answer(binding.number, with: answer)
  }

  func setControlCache(
    _ disabled: Bool?, owner: AppletCaller?, gate: PrivateCapabilityGate, timing: InterceptTiming
  ) throws {
    try withNetworkControl(owner: owner, gate: gate, timing: timing) { [weak self] control in
      do {
        try control.setCacheDisabled(disabled)
      } catch {
        self?.recordControlFailure(
          "cache-failed", [:], reason: (error as? NetworkControlError)?.name ?? "failed")
      }
    }
  }

  // MARK: Reports

  private func recordIntercept(_ held: NetworkIntercept) {
    networkControl.interceptSerial += 1

    let reference = "\(id)/i\(networkControl.interceptSerial)"

    networkControl.intercepts[reference] = NetworkControlState.Binding(
      number: held.number, navigation: navigationGeneration, view: generation,
      epoch: networkControl.epoch, owner: networkControl.owner)
    networkControl.interceptRefs[held.number] = reference
    networkControl.interceptOrder.append(reference)

    let kept = NetworkControlLimits.held * 4

    while networkControl.interceptOrder.count > kept {
      let oldest = networkControl.interceptOrder.removeFirst()

      if let gone = networkControl.intercepts.removeValue(forKey: oldest) {
        networkControl.interceptRefs[gone.number] = nil
      }
    }

    var fields = BrowserEventFields.address(held.url)

    fields["intercept"] = .string(reference)
    fields["stage"] = .string(held.stage.rawValue)

    if let rule = networkControl.ruleRefs[held.rule] { fields["rule"] = .string(rule) }

    if let method = held.method { fields["method"] = .string(method) }

    if let postBytes = held.postBytes { fields["post-bytes"] = .number(Double(postBytes)) }

    if let status = held.status { fields["status"] = .number(Double(status)) }

    if let statusText = held.statusText { fields["status-text"] = .string(statusText) }

    if let mime = held.mime { fields["mime"] = .string(mime) }

    record(.networkIntercepted, fields)
  }

  private func recordControlNotice(_ notice: NetworkControlNotice) {
    switch notice {
    case .expired(let number):
      guard let reference = networkControl.interceptRefs[number] else { return }

      record(
        .networkControl, ["state": .string("expired"), "intercept": .string(reference)])

    case .lost(let reason, let count):
      networkControl.lostTotal += count

      record(
        .networkControl,
        [
          "state": .string("lost"), "reason": .string(reason), "count": .number(Double(count)),
          "total": .number(Double(networkControl.lostTotal)),
        ])

    case .ruleReady(let number):
      guard let reference = networkControl.ruleRefs[number] else { return }

      record(.networkControl, ["state": .string("rule-ready"), "rule": .string(reference)])

    case .ruleFailed(let number, let reason):
      guard let reference = networkControl.ruleRefs.removeValue(forKey: number) else { return }

      networkControl.rules[reference] = nil

      recordControlFailure("rule-failed", ["rule": .string(reference)], reason: reason)

    case .answerFailed(let number, let reason):
      guard let reference = networkControl.interceptRefs[number] else { return }

      recordControlFailure("answer-failed", ["intercept": .string(reference)], reason: reason)

    case .cacheFailed(let reason):
      recordControlFailure("cache-failed", [:], reason: reason)

    case .cacheReady(let disabled):
      record(
        .networkControl,
        [
          "state": .string("cache-ready"),
          "disabled": disabled.map { .bool($0) } ?? .null,
        ])

    case .reapplied(let failures):
      record(
        .networkControl,
        ["state": .string("reapplied"), "failures": .number(Double(failures))])
    }
  }

  private func recordControlFailure(
    _ state: String, _ fields: [String: JSONValue], reason: String
  ) {
    var all = fields

    all["state"] = .string(state)
    all["reason"] = .string(BrowserEventFields.cut(reason, to: 64).text)

    record(.networkControl, all)
  }

  private func recordControlStop(_ reason: String, detail: String?) {
    var fields: [String: JSONValue] = ["state": .string("stopped"), "reason": .string(reason)]

    if let detail {
      fields["detail"] = .string(
        BrowserEventFields.cut(detail, to: BrowserEventLimits.failureBytes).text)
    }

    record(.networkControl, fields)
  }
}
