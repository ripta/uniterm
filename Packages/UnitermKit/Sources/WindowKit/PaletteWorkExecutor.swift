import Dispatch
import Foundation

/// Where the palette's worker runs, and how its answers come back to the main actor.
///
/// Production runs the worker on one serial queue, so messages apply in the order they were sent.
/// A test injects an executor that runs both hops at once, or one that holds each hop until the test
/// steps it, so ordering and pending states are driven without a timer or a sleep.
public struct PaletteWorkExecutor: Sendable {
  public var toWorker: @Sendable (@escaping @Sendable () -> Void) -> Void
  public var toMain: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

  public init(
    toWorker: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
    toMain: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
  ) {
    self.toWorker = toWorker
    self.toMain = toMain
  }

  /// One serial queue for the worker, and the main queue for the answers.
  public static func production() -> PaletteWorkExecutor {
    let queue = DispatchQueue(label: "dev.uniterm.palette-index", qos: .userInitiated)

    return PaletteWorkExecutor(
      toWorker: { work in queue.async(execute: work) },
      toMain: { work in
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
      })
  }
}
