import AppKit
import AppletKit
import Foundation
import LookupWire
import ScriptHost
import SourceAccess

/// A type with a preparation was asked to open through a path that skips it. The text is already a
/// sentence.
struct NeedsPreparation: LocalizedError {
  let file: URL

  var errorDescription: String? {
    "\u{201C}\(file.lastPathComponent)\u{201D} must be read before its pane opens."
  }
}

/// What a file's preparation and its question came to.
enum PrepareOutcome {
  /// The file was read and any question was confirmed. The factory takes this.
  case ready(PreparedSource)

  /// The preparation refused the file. The text names it.
  case refused(String)

  /// The file could not be looked at again, so nothing is known of it. The text says why.
  case unchecked(String)

  /// The user cancelled the question. Nothing is made and nothing is posted.
  case cancelled

  /// The user moved on while the file was read, so the question waits in the banner.
  case deferred
}

/// What reading a file for its applet came to.
enum SourceRead: Sendable {
  case read(PreparedSource)

  /// The file could not be read or is not what the applet takes. The text names it.
  case refused(String)

  /// The file could not be looked at again. The text says why.
  case unchecked(String)
}

/// A serial queue for each drive, for reads of files a helper opened. A read on a drive that stopped
/// answering holds that drive's one thread, none of Swift's shared ones, and no other drive's read.
private final class PreparationQueues: @unchecked Sendable {
  static let shared = PreparationQueues()

  private let lock = NSLock()
  private var queues: [UInt64: DispatchQueue] = [:]

  func queue(for device: UInt64) -> DispatchQueue {
    lock.withLock {
      let queue = queues[device] ?? DispatchQueue(label: "uniterm.open.reading")
      queues[device] = queue

      return queue
    }
  }
}

/// One read that waits on a drive's queue. It resumes its caller once, with nil when the caller
/// cancelled, and a cancelled read that has not started is never made.
private final class QueuedRead<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value?, Never>?
  private var isCancelled = false

  func run(on queue: DispatchQueue, _ body: @escaping @Sendable () -> Value) async -> Value? {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let cancelled = lock.withLock {
          if !isCancelled { self.continuation = continuation }

          return isCancelled
        }

        guard !cancelled else { return continuation.resume(returning: nil) }

        queue.async { [self] in
          guard lock.withLock({ !isCancelled }) else { return }

          resume(body())
        }
      }
    } onCancel: {
      lock.withLock { isCancelled = true }
      resume(nil)
    }
  }

  private func resume(_ value: Value?) {
    let waiting = lock.withLock {
      let waiting = continuation
      continuation = nil

      return waiting
    }

    waiting?.resume(returning: value)
  }
}

/// Keeps an open's question from coming up over a user who moved on.
struct QuestionGate {
  let context: OpenContext

  /// Keeps what was read until the user asks for the question.
  let later: @MainActor (PreparedSource) -> Void
}

extension RoutedOpener {
  /// True when the applet type opens a file only through its preparation.
  func prepares(_ typeID: String) -> Bool {
    preparations[typeID] != nil
  }

  /// Reads the file through the type's preparation, from the file that was checked for this open.
  /// It has no effect. Nil from a cancelled caller, whose answer nothing uses.
  func read(_ source: SourceFile, type: String, typeID: String) async -> SourceRead? {
    let url = source.url
    let name = url.lastPathComponent

    guard let preparation = preparations[typeID] else {
      return .refused(NoAppletForFile(file: url).text)
    }

    do {
      // A file that may not be read, or that is no longer there, has nothing to open.
      guard let checked = try await source.take() else {
        return .refused("\u{201C}\(name)\u{201D} could not be read.")
      }

      let prepare = preparation.prepare
      let device = checked.identity.device
      let result = await QueuedRead<Result<PreparedSource, PrepareFailure>>().run(
        on: PreparationQueues.shared.queue(for: device)
      ) {
        prepare(url, type, checked)
      }

      switch result {
      case .success(let prepared): return .read(prepared)
      case .failure(let failure): return .refused(failure.message)
      case nil: return nil
      }
    } catch let error as SourceUncheckedError {
      return .unchecked(error.reason)
    } catch {
      return .refused(error.localizedDescription)
    }
  }

  /// Asks the question of a file that was read, in a sheet on `window`, or app-modal when there is
  /// none. Every answer waits for the sheet to leave, so the pane placed next sees a window with no
  /// sheet.
  ///
  /// With a `gate`, whether the user moved on is decided after the read, as the sheet would go up. A
  /// key press or a move of the pane, field, or window since the open was asked for holds the
  /// question back. The answer to a question that was shown does not count as moving on, and nothing
  /// else is exempt.
  ///
  /// Only an open that goes ahead runs the preparation's `complete` step, off the main thread.
  func confirm(
    _ read: SourceRead, of file: URL, typeID: String, over window: NSWindow?,
    gate: QuestionGate? = nil
  ) async -> PrepareOutcome {
    let prepared: PreparedSource

    switch read {
    case .refused(let message): return .refused(message)
    case .unchecked(let reason): return .unchecked(reason)
    case .read(let source): prepared = source
    }

    gate?.context.didRead = true

    if let question = prepared.question {
      if let gate, !isUntouched(gate.context) {
        gate.later(prepared)

        return .deferred
      }

      let confirmed = await ask(question, about: file, over: window)

      if let gate { answered(gate.context, wasUntouched: true) }

      guard confirmed else { return .cancelled }
    }

    return .ready(await complete(prepared, typeID: typeID))
  }

  /// Reads a file for its applet, and waits no longer than a look may take. A read that takes longer
  /// waits in the banner, and `late` gets what it read once it comes. Cancel there, and the window's
  /// close, end the wait with nothing opened.
  ///
  /// Nil for a read that now waits, and then the context holds the task that ends with it.
  func readInTime(
    _ source: SourceFile, type: String, typeID: String, for context: OpenContext,
    late: @escaping @MainActor (SourceRead) async -> Void
  ) async -> SourceRead? {
    let pending = PendingLook(source.url) { [weak self] in
      await self?.read(source, type: type, typeID: typeID)
    }

    await settle([pending])

    if let read = pending.read { return read }

    let held = hold([pending], for: context)

    if let task = follow(
      held, for: context,
      land: { look in
        if let read = look.read { await late(read) }
      })
    {
      context.reading.append(task)
    }

    return nil
  }

  /// Asks a preparation's question in a sheet on `window`, or app-modal when there is none, and
  /// waits for the sheet to leave, so the pane placed next sees a window with no sheet.
  func ask(_ question: OpenQuestion, about file: URL, over window: NSWindow?) async -> Bool {
    let confirmed = await confirmPrepared(Self.confirmation(for: question, file: file), window)

    await Self.waitForSheetToDetach(from: window, sleeper: sheetSleeper)

    return confirmed
  }

  /// Runs the preparation's `complete` step off the main thread, for an open that goes ahead.
  func complete(_ prepared: PreparedSource, typeID: String) async -> PreparedSource {
    guard let preparation = preparations[typeID] else { return prepared }

    return await Self.complete(preparation.complete, prepared)
  }

  @concurrent
  private static func complete(
    _ complete: AppletSourcePreparation.Complete, _ prepared: PreparedSource
  ) async -> PreparedSource {
    complete(prepared)
  }

  /// Prepares every file whose applet has a preparation, in order, and asks each one's question.
  /// A refused file becomes a failure, and a cancelled one leaves the open with no message. A group
  /// left with no file is dropped.
  ///
  /// A file whose read takes longer than a look may leaves its group and waits in the banner. `late`
  /// gets its group once it is read and confirmed.
  func prepared(
    _ groups: [WalkGroup], over anchor: RouteAnchor?, report: inout RoutedOpenReport,
    context: OpenContext, gate: @escaping (_ typeID: String, _ item: WalkItem) -> QuestionGate,
    late: @escaping @MainActor (WalkGroup, inout RoutedOpenReport) -> [Task<Void, Never>]
  ) async -> [WalkGroup] {
    var kept: [WalkGroup] = []

    for group in groups {
      let typeID = group.appletTypeID

      guard prepares(typeID) else {
        kept.append(group)
        continue
      }

      var files: [WalkItem] = []

      for var item in group.files {
        let read = await readInTime(
          item.source, type: item.type, typeID: typeID, for: context
        ) { [weak self, item] read in
          var adds: [Task<Void, Never>] = []

          await context.asking.take {
            guard let self else { return }

            var report = RoutedOpenReport()
            var item = item
            let window =
              OpenWalk.origin(for: anchor, in: self.windows, caller: .user)?.controller.window

            let outcome = await self.confirm(
              read, of: item.file, typeID: typeID, over: window, gate: gate(typeID, item))

            self.placing(context) {
              switch outcome {
              case .ready(let prepared):
                item.prepared = prepared
                adds = late(WalkGroup(appletTypeID: typeID, files: [item]), &report)

              case .refused(let message):
                report.failures.append(message)
                adds = late(WalkGroup(appletTypeID: typeID, files: []), &report)

              case .unchecked(let reason):
                report.failures.append(
                  self.couldNotCheck(item.file, reason: reason, for: context))
                self.showUnchecked(for: context)
                adds = late(WalkGroup(appletTypeID: typeID, files: []), &report)

              case .cancelled:
                if let home = context.home { self.discardIfUnused(home) }

              case .deferred:
                break
              }
            }
          }

          for add in adds { await add.value }
        }

        guard let read else { continue }

        let asked = item
        var outcome = PrepareOutcome.cancelled

        await context.asking.take { [self] in
          let window =
            OpenWalk.origin(for: anchor, in: windows, caller: .user)?.controller.window

          outcome = await confirm(
            read, of: asked.file, typeID: typeID, over: window, gate: gate(typeID, asked))
        }

        switch outcome {
        case .ready(let prepared):
          item.prepared = prepared
          files.append(item)

        case .refused(let message):
          report.failures.append(message)

        case .unchecked(let reason):
          report.failures.append(couldNotCheck(item.file, reason: reason, for: context))
          showUnchecked(for: context)

        case .cancelled, .deferred:
          break
        }
      }

      if !files.isEmpty { kept.append(WalkGroup(appletTypeID: typeID, files: files)) }
    }

    return kept
  }

  /// The dialog for a preparation's question. A file and its listed items are untrusted text: each
  /// item is shortened, then every control, format, and separator character in it and in the file's
  /// name is written out as its code point, as the open approvals write a path.
  ///
  /// The question's detail continues a sentence whose subject is the file's name.
  static func confirmation(for question: OpenQuestion, file: URL) -> CloseConfirmation {
    let name = OpenApprovalText.display(file.lastPathComponent)

    return CloseConfirmation(
      title: question.title, detail: "\u{201C}\(name)\u{201D} \(question.detail)",
      labels: question.items.map { OpenApprovalText.display(shortened($0)) },
      confirmTitle: question.confirmTitle, cancelTitle: question.cancelTitle,
      unlisted: question.unlistedCount)
  }
}
