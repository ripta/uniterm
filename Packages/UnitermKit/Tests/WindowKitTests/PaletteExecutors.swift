import Foundation
import Synchronization

@testable import WindowKit

/// Runs the palette's worker and its answers inside the call that sent them, so a test that types
/// and then reads the rows sees the finished ranking. It is for the tests that do not care about
/// ordering. Every test of ordering, pending, queued keys, or generations steps instead.
enum InlinePaletteExecutor {
  static func make() -> PaletteWorkExecutor {
    PaletteWorkExecutor(
      toWorker: { work in work() },
      toMain: { work in MainActor.assumeIsolated { work() } })
  }
}

/// Holds each hop of the palette's worker until a test runs it. A test sends, then runs the worker
/// one job at a time, then runs the answers one at a time, so the order is its own. Nothing here
/// sleeps or arms a timer.
final class SteppedPaletteExecutor: Sendable {
  private struct Queues {
    var worker: [@Sendable () -> Void] = []
    var main: [@MainActor @Sendable () -> Void] = []
  }

  private let queues = Mutex(Queues())

  var executor: PaletteWorkExecutor {
    PaletteWorkExecutor(
      toWorker: { [self] work in queues.withLock { $0.worker.append(work) } },
      toMain: { [self] work in queues.withLock { $0.main.append(work) } })
  }

  var pendingWorkerJobs: Int { queues.withLock { $0.worker.count } }
  var pendingAnswers: Int { queues.withLock { $0.main.count } }

  /// Runs the oldest `count` worker jobs.
  func runWorker(_ count: Int = 1) {
    for _ in 0..<count {
      guard let work = queues.withLock({ $0.worker.isEmpty ? nil : $0.worker.removeFirst() })
      else { return }

      work()
    }
  }

  /// Runs the oldest `count` answers on the main actor.
  @MainActor
  func runMain(_ count: Int = 1) {
    for _ in 0..<count {
      guard let work = queues.withLock({ $0.main.isEmpty ? nil : $0.main.removeFirst() })
      else { return }

      work()
    }
  }

  /// Runs jobs and answers until none is left, the way an idle queue would.
  @MainActor
  func drain() {
    while pendingWorkerJobs > 0 || pendingAnswers > 0 {
      runWorker(pendingWorkerJobs)
      runMain(pendingAnswers)
    }
  }
}
