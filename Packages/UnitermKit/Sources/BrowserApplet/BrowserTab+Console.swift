import AppletKit
import BrowserInspector
import Foundation
import OSLog
import WebKit

/// A controller's console watch on one tab. The watch belongs to the web view on screen. A view the
/// tab replaces takes the watch again, and the run's end, a revoked grant, the tab leaving the
/// controller, and the tab closing end it.
///
/// Nothing in a watch is saved. A watch the frontend ended, such as one the user's own inspector
/// replaced, stays ended until the controller asks again.
extension BrowserTab {
  /// Starts or stops the watch. The capability check is synchronous, so a build without the
  /// capability refuses the command. The connection itself finishes later and reports through
  /// page events.
  func watchConsole(_ watch: Bool, gate: PrivateCapabilityGate) throws {
    directGate = gate

    try gate.run(.consoleEvents) {}

    guard watch != directSettings.watchesConsole else { return }

    directSettings.watchesConsole = watch

    if watch {
      consoleLostTotal = 0

      if let current { beginConsole(on: current) }
    } else {
      cutConsole()
    }
  }

  /// Runs `work` after everything queued before it has finished.
  func enqueueInspector(_ work: @escaping @MainActor () async -> Void) {
    let prior = inspectorChain

    inspectorChain = Task { @MainActor in
      await prior?.value
      await work()
    }
  }

  /// Opens the hidden inspector on `view`, after the watch before it has closed.
  func beginConsole(on view: WKWebView) {
    let previous = consoleHandle

    consoleHandle = nil
    consoleEpoch += 1

    let epoch = consoleEpoch
    let built = generation
    let gate = directGate

    enqueueInspector { [weak self, weak view] in
      if let previous { await previous.stop() }

      guard let self, let view, epoch == consoleEpoch, !isClosed, generation == built else {
        return
      }

      do {
        let handle = try await ConsoleWatch.start(
          on: view, gate: gate, session: sharedInspectorSession(for: view),
          onEntry: { [weak self] entry in
            guard let self, epoch == consoleEpoch else { return }

            recordConsole(entry)
          },
          onLoss: { [weak self] reason, count in
            guard let self, epoch == consoleEpoch else { return }

            recordConsoleLoss(reason: reason, count: count)
          },
          onEnd: { [weak self] end in
            guard let self, epoch == consoleEpoch else { return }

            let ended = consoleHandle

            consoleHandle = nil
            consoleEpoch += 1
            directSettings.watchesConsole = false

            if let ended { enqueueInspector { await ended.stop() } }

            recordConsoleStop(end.name, detail: Self.detail(of: end))
          })

        guard epoch == consoleEpoch, !isClosed else {
          await handle.stop()

          return
        }

        consoleHandle = handle

        record(.consoleWatch, ["state": .string("ready")])
      } catch {
        guard epoch == consoleEpoch else { return }

        directSettings.watchesConsole = false

        if let failure = error as? ConsoleStartFailure {
          recordConsoleStop(failure.end.name, detail: Self.detail(of: failure.end))
        } else {
          recordConsoleStop("connect-failed", detail: String(describing: error))
        }
      }
    }
  }

  /// Ends what the watch reports at once. Events that were on their way no longer count. The
  /// frontend closes and the page's developer extras come back a moment later, off this call, and
  /// a watch that starts meanwhile waits for that.
  func cutConsole() {
    consoleEpoch += 1

    guard let handle = consoleHandle else { return }

    consoleHandle = nil

    enqueueInspector { await handle.stop() }
  }

  private func recordConsole(_ entry: ConsoleEntry) {
    var fields: [String: JSONValue] = [:]

    if !entry.level.isEmpty { fields["level"] = .string(entry.level) }

    fields["source"] = .string(entry.source)

    if let type = entry.type { fields["type"] = .string(type) }

    fields["text"] = .string(entry.text)
    fields["truncated"] = .bool(entry.textCut)

    if entry.textCut { fields["bytes"] = .number(Double(entry.textBytes)) }

    if entry.oversized { fields["oversized"] = .bool(true) }

    if let url = entry.url, !url.isEmpty { fields["url"] = .string(url) }

    if let line = entry.line { fields["line"] = .number(Double(line)) }

    if let column = entry.column { fields["column"] = .number(Double(column)) }

    if !entry.arguments.isEmpty {
      fields["args"] = .array(entry.arguments.map { .string($0) })
    }

    if entry.argumentsCut { fields["args-truncated"] = .bool(true) }

    if let worker = entry.worker { fields["worker"] = .string(worker) }

    switch entry.kind {
    case .message:
      record(.consoleMessage, fields)

    case .exception:
      if !entry.frames.isEmpty {
        fields["frames"] = .array(
          entry.frames.map { frame in
            .object([
              "function": .string(frame.function), "url": .string(frame.url),
              "line": .number(Double(frame.line)), "column": .number(Double(frame.column)),
            ])
          })
      }

      record(.uncaughtException, fields)
    }
  }

  func recordConsoleLoss(reason: String, count: Int) {
    consoleLostTotal += count

    record(
      .consoleWatch,
      [
        "state": .string("lost"), "reason": .string(reason), "count": .number(Double(count)),
        "total": .number(Double(consoleLostTotal)),
      ])
  }

  private func recordConsoleStop(_ reason: String, detail: String?) {
    var fields: [String: JSONValue] = ["state": .string("stopped"), "reason": .string(reason)]

    if let detail {
      fields["detail"] = .string(
        BrowserEventFields.cut(detail, to: BrowserEventLimits.failureBytes).text)
    }

    record(.consoleWatch, fields)
  }

  static func detail(of end: InspectorWatchEnd) -> String? {
    switch end {
    case .invalidMessage(let why), .revalidationFailed(let why), .connectFailed(let why): return why
    case .userInspector, .frontendGone, .cleanupFailed: return nil
    }
  }
}
