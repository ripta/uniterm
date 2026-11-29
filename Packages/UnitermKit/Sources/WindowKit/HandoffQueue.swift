import AppKit
import AppletKit

/// Shows a hand-off question and says what the user answered. The question ends as a cancel when
/// the lifetime does, so an answer never reaches an origin that is gone. Tests replace it.
public typealias HandoffConfirmer =
  @MainActor (
    _ request: CloseConfirmation, _ window: NSWindow?, _ lifetime: LinkLifetime?
  ) async -> Bool

/// Lets one hand-off question at a time ask on a window. A second question waits its turn, and a
/// question whose origin ended while it waited never shows. AppKit would otherwise queue the second
/// sheet where its origin could not reach it.
@MainActor
final class HandoffQueue {
  private struct Waiter {
    let id = UUID()
    let resume: CheckedContinuation<Bool, Never>
  }

  private var busy = false
  private var waiters: [Waiter] = []

  var isIdle: Bool { !busy && waiters.isEmpty }

  /// True when the caller holds the turn, and must call `release` after. False when the lifetime
  /// ended first.
  func acquire(lifetime: LinkLifetime?) async -> Bool {
    if lifetime?.hasEnded == true { return false }

    guard busy else {
      busy = true
      return true
    }

    var handler: UUID?

    let granted = await withCheckedContinuation {
      (continuation: CheckedContinuation<Bool, Never>) in
      let waiter = Waiter(resume: continuation)

      waiters.append(waiter)

      handler = lifetime?.onEnd { [weak self] in
        guard let self, let index = waiters.firstIndex(where: { $0.id == waiter.id }) else {
          return
        }

        waiters.remove(at: index).resume.resume(returning: false)
      }
    }

    lifetime?.removeHandler(handler)

    return granted
  }

  func release() {
    guard !waiters.isEmpty else {
      busy = false
      return
    }

    waiters.removeFirst().resume.resume(returning: true)
  }
}
