import AppletKit
import BrowserInspector
import Foundation
import WebKit

/// A command that waits for the debugger to start. `drop` runs with the stop reason when the work
/// is thrown away, so the handle it holds never waits forever.
struct QueuedDebugWork {
  var run: @MainActor (DebugControl) -> Void
  var drop: (@MainActor (String) -> Void)?
}

/// What a controller's debugging holds on one tab. It belongs to the view on screen, so a replaced
/// view ends it. Nothing in it is saved.
struct DebugState {
  var handle: DebugControl?
  var epoch = 0
  var owner: AppletCaller?
  var timing = InterceptTiming()
  var capability = PrivateCapability.debugging

  /// Work the controller asked for before the frontend finished starting. It runs in order once the
  /// control is up.
  var queue: [QueuedDebugWork] = []
  var starting = false

  /// A serial never repeats on one tab, so a reference from an earlier control never names a later
  /// one.
  var breakpointSerial = 0
  var breakpoints: [String: Int] = [:]
  var breakpointRefs: [Int: String] = [:]

  /// The pause the pane shows, and why the debugger stopped when it stopped for a reason the pane
  /// explains.
  var pause: DebugPause?
  var stopped: String?
  var foreignTotal = 0
  var profiling = false
}

/// A controller's debugging of one tab: breakpoints, pauses, evaluation in a paused frame, matched
/// CSS rules, and a profile. Like the watches, it belongs to the web view on screen. The run's end,
/// a revoked grant, the tab leaving the controller, a replaced view, the tab closing, and the
/// user's own inspector end it.
///
/// A paused page resumes at 30 seconds, when the user presses Resume or Stop in the pane, and when
/// debugging ends. A recurring breakpoint cannot pause it again until the controller starts
/// debugging again.
extension BrowserTab {
  var debugs: Bool { directSettings.debugs }

  var isPausedByDebugger: Bool { debug.pause != nil }

  /// Runs `work` against the control, starting it first when it is not running. The capability
  /// check is synchronous, so a build without it refuses the command.
  func withDebug(
    owner: AppletCaller?, gate: PrivateCapabilityGate, timing: InterceptTiming,
    capability: PrivateCapability = .debugging,
    onDrop: (@MainActor (String) -> Void)? = nil,
    _ work: @escaping @MainActor (DebugControl) -> Void
  ) throws {
    directGate = gate

    try gate.run(capability) {}

    if let handle = debug.handle, handle.isActive {
      work(handle)

      return
    }

    debug.queue.append(QueuedDebugWork(run: work, drop: onDrop))

    guard !debug.starting else { return }

    debug.starting = true
    debug.owner = owner
    debug.timing = timing
    debug.capability = capability
    debug.stopped = nil
    debug.foreignTotal = 0
    directSettings.debugs = true

    if let current { beginDebug(on: current) }
  }

  func beginDebug(on view: WKWebView) {
    debug.epoch += 1

    let epoch = debug.epoch
    let built = generation
    let gate = directGate
    let timing = debug.timing
    let capability = debug.capability

    enqueueInspector { [weak self, weak view] in
      guard let self, let view, epoch == debug.epoch, !isClosed, generation == built else {
        return
      }

      do {
        let handle = try await DebugControl.start(
          on: view, gate: gate, capability: capability, session: sharedInspectorSession(for: view),
          clock: timing.clock, deadline: timing.deadline,
          onPause: { [weak self] pause in
            guard let self, epoch == debug.epoch else { return }

            recordPause(pause)
          },
          onNotice: { [weak self] notice in
            guard let self, epoch == debug.epoch else { return }

            recordDebugNotice(notice)
          },
          onEnd: { [weak self] end in
            guard let self, epoch == debug.epoch else { return }

            let ended = debug.handle

            clearDebug(reason: end.name)
            directSettings.debugs = false

            if let ended { enqueueInspector { await ended.stop() } }

            recordDebugStop(end.name, detail: Self.detail(of: end), keepsPane: true)
          })

        guard epoch == debug.epoch, !isClosed else {
          await handle.stop()

          return
        }

        debug.handle = handle
        debug.starting = false

        record(.debuggerState, ["state": .string("ready")])

        let queued = debug.queue

        debug.queue = []

        for item in queued { item.run(handle) }
      } catch {
        guard epoch == debug.epoch else { return }

        clearDebug(reason: (error as? InspectorStartFailure)?.end.name ?? "connect-failed")
        directSettings.debugs = false

        if let failure = error as? InspectorStartFailure {
          recordDebugStop(failure.end.name, detail: Self.detail(of: failure.end), keepsPane: false)
        } else {
          recordDebugStop("connect-failed", detail: String(describing: error), keepsPane: false)
        }
      }
    }
  }

  /// Ends debugging at once. A paused page resumes a moment later, off this call, and every
  /// reference expires. `reason` names why a controller still reading is told, and nil is a silent
  /// end.
  func cutDebug(reason: String? = nil) {
    let handle = debug.handle
    let was = directSettings.debugs
    let changesPane = debug.pause != nil || debug.stopped != nil

    clearDebug(reason: reason ?? "stopped")
    directSettings.debugs = false
    debug.stopped = nil

    if let handle { enqueueInspector { await handle.stop() } }

    if was, let reason, !isClosed { recordDebugStop(reason, detail: nil, keepsPane: false) }

    if changesPane, !isClosed { delegate?.tabDidChange(self) }
  }

  private func clearDebug(reason: String = "stopped") {
    let dropped = debug.queue

    for item in dropped { item.drop?(reason) }

    let serial = debug.breakpointSerial
    let epoch = debug.epoch + 1
    let timing = debug.timing
    let stopped = debug.stopped

    debug = DebugState()
    debug.breakpointSerial = serial
    debug.epoch = epoch
    debug.timing = timing
    debug.stopped = stopped
  }

  /// The user pressed Resume in the pane. The page resumes, the breakpoints go, and the controller
  /// may debug again only by starting it again. The network and console watches stay.
  func resumeFromPane() {
    guard let handle = debug.handle, debug.pause != nil else { return }

    debug.pause = nil
    delegate?.tabDidChange(self)

    enqueueInspector { await handle.recover(reason: "user") }
  }

  /// The user pressed Stop in the pane. Every inspector feature of the tab ends, which resumes the
  /// page and puts back what the controller changed.
  func stopFromPane() {
    let reason = "user-stopped"

    if directSettings.watchesConsole {
      directSettings.watchesConsole = false
      cutConsole()
      recordConsoleStop(reason, detail: nil)
    }

    if directSettings.watchesNetwork {
      directSettings.watchesNetwork = false
      cutNetwork()
      recordNetworkStop(reason, detail: nil)
    }

    cutNetworkControl(reason: reason)
    cutDebug(reason: reason)
    cutRaw(reason: reason)
  }

  // MARK: Breakpoints

  var breakpointCount: Int { debug.breakpoints.count }

  /// Sets a breakpoint on the running control and hands out its reference at once. WebKit's
  /// refusal afterward arrives as `breakpoint-failed`, and the breakpoint is gone.
  func addBreakpoint(
    _ control: DebugControl, url: String?, urlRegex: String?, line: Int, column: Int?
  ) throws -> String {
    let number = try control.setBreakpoint(url: url, urlRegex: urlRegex, line: line, column: column)

    debug.breakpointSerial += 1

    let reference = "\(id)/b\(debug.breakpointSerial)"

    debug.breakpoints[reference] = number
    debug.breakpointRefs[number] = reference

    return reference
  }

  /// The references of the breakpoints the controller holds now.
  var breakpointReferences: [String] { Array(debug.breakpoints.keys) }

  func removeBreakpoint(_ reference: String) -> Bool {
    guard let number = debug.breakpoints.removeValue(forKey: reference) else { return false }

    if let handle = debug.handle { try? handle.removeBreakpoint(number) }

    return true
  }

  /// The handle once it is up, for a call that needs the running control.
  var runningDebug: DebugControl? {
    guard let handle = debug.handle, handle.isActive else { return nil }

    return handle
  }

  /// Starts debugging, or turns it on again after a recovery. The frontend starts later and
  /// reports through a `ready` event.
  func enableDebugging(owner: AppletCaller?, gate: PrivateCapabilityGate, timing: InterceptTiming)
    throws
  {
    try withDebug(owner: owner, gate: gate, timing: timing) { [weak self] control in
      do { try control.enable() } catch {
        self?.recordDebugFailure(
          "enable-failed", [:], reason: (error as? DebugError)?.name ?? "failed")
      }
    }
  }

  // MARK: Reports

  private func recordPause(_ pause: DebugPause) {
    debug.pause = pause

    var fields: [String: JSONValue] = [
      "episode": .number(Double(pause.episode)), "reason": .string(pause.reason),
      "frames-cut": .number(Double(pause.framesCut)),
    ]

    if pause.oversized { fields["oversized"] = .bool(true) }

    if let number = pause.breakpoint, let reference = debug.breakpointRefs[number] {
      fields["breakpoint"] = .string(reference)
    }

    fields["frames"] = .array(
      pause.frames.map { frame in
        .object([
          "index": .number(Double(frame.index)),
          "function": .string(frame.function),
          "url": .string(frame.url),
          "line": .number(Double(frame.line)),
          "column": .number(Double(frame.column)),
        ])
      })

    record(.debuggerPaused, fields)
    delegate?.tabDidChange(self)
  }

  private func recordDebugNotice(_ notice: DebugControlNotice) {
    switch notice {
    case .resumed(let episode):
      debug.pause = nil

      record(.debuggerResumed, ["episode": .number(Double(episode))])
      delegate?.tabDidChange(self)

    case .deadline(let episode):
      debug.pause = nil

      record(
        .debuggerState, ["state": .string("deadline"), "episode": .number(Double(episode))])
      delegate?.tabDidChange(self)

    case .recovered(let reason):
      debug.pause = nil
      debug.breakpoints = [:]
      debug.breakpointRefs = [:]

      record(.debuggerState, ["state": .string("recovered"), "reason": .string(reason)])
      delegate?.tabDidChange(self)

    case .lost:
      debug.pause = nil

      record(.debuggerState, ["state": .string("lost"), "reason": .string("target")])
      delegate?.tabDidChange(self)

    case .reapplied(let failures):
      record(
        .debuggerState,
        ["state": .string("reapplied"), "failures": .number(Double(failures))])

    case .foreignPauses(let count):
      debug.foreignTotal += count

      record(
        .debuggerState,
        [
          "state": .string("foreign-pauses"), "count": .number(Double(count)),
          "total": .number(Double(debug.foreignTotal)),
        ])

    case .breakpointResolved(let number, let line, let column):
      guard let reference = debug.breakpointRefs[number] else { return }

      record(
        .debuggerState,
        [
          "state": .string("breakpoint-resolved"), "breakpoint": .string(reference),
          "line": .number(Double(line)), "column": .number(Double(column)),
        ])

    case .breakpointFailed(let number, let reason):
      guard let reference = debug.breakpointRefs.removeValue(forKey: number) else { return }

      debug.breakpoints[reference] = nil

      recordDebugFailure("breakpoint-failed", ["breakpoint": .string(reference)], reason: reason)

    case .commandFailed(let command, let reason):
      recordDebugFailure("command-failed", ["command": .string(command)], reason: reason)
    }
  }

  func recordDebugFailure(_ state: String, _ fields: [String: JSONValue], reason: String) {
    var all = fields

    all["state"] = .string(state)
    all["reason"] = .string(BrowserEventFields.cut(reason, to: 64).text)

    record(.debuggerState, all)
  }

  /// Reports that a handle's result is ready or failed.
  func recordDebugResult(
    _ handle: String, kind: String, size: Int?, reason: String? = nil
  ) {
    var fields: [String: JSONValue] = [
      "state": .string("result"), "handle": .string(handle), "kind": .string(kind),
      "size": .number(Double(size ?? 0)), "error": .bool(size == nil),
    ]

    if let reason { fields["reason"] = .string(reason) }

    record(.debuggerState, fields)
  }

  private func recordDebugStop(_ reason: String, detail: String?, keepsPane: Bool) {
    var fields: [String: JSONValue] = ["state": .string("stopped"), "reason": .string(reason)]

    if let detail {
      fields["detail"] = .string(
        BrowserEventFields.cut(detail, to: BrowserEventLimits.failureBytes).text)
    }

    let stopsPane = keepsPane && reason == "cleanup-failed"

    if stopsPane { debug.stopped = reason }

    record(.debuggerState, fields)

    if stopsPane, !isClosed { delegate?.tabDidChange(self) }
  }

  /// The explicit recovery of a tab whose debugger could not confirm a resume. It clears the pane's
  /// stopped state and reloads the tab as the user asked. Nothing reloads on its own.
  func recoverFromStoppedDebugger() {
    debug.stopped = nil
    _ = reload()
    delegate?.tabDidChange(self)
  }
}

extension BrowserTab {
  /// A page opened a pop-up, so a pause would freeze a page no controller owns. Debugging ends the
  /// way a recovery does, and the controller must start it again.
  func releaseDebuggingForPopup() {
    guard let handle = debug.handle, handle.isActive, handle.isDebugging else { return }

    debug.pause = nil

    enqueueInspector { await handle.recover(reason: "shared-page-group") }
    delegate?.tabDidChange(self)
  }
}

extension BrowserTab {
  /// The user's own navigation, by address, Reload, Back, or Forward. A page a controller paused
  /// would stall it until the deadline, so the page resumes first. The stopped card goes too, since
  /// the user has moved on from the page it explained.
  func yieldDebuggerToUser() {
    if isPausedByDebugger { resumeFromPane() }

    if debug.stopped != nil {
      debug.stopped = nil
      delegate?.tabDidChange(self)
    }
  }
}
