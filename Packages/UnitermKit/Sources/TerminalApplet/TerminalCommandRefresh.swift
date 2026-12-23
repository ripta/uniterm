import AppletKit
import Foundation

/// Gathers the tabs whose commands changed, so each is asked at most once a frame however fast its
/// output scrolls. The first change after a quiet frame is answered at once, and the last change is
/// never dropped.
///
/// It uses a timer rather than a display link, since a display link stops for a hidden pane, whose
/// tabs still report their exit codes.
@MainActor
final class TerminalCommandRefresh {
  var interval: @MainActor () -> Duration = { .nanoseconds(16_666_667) }

  var now: @MainActor () -> SuspendingClock.Instant = { SuspendingClock.now }

  /// Runs the work after the delay, on a later turn of the main actor.
  var schedule: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { delay, work in
    let (seconds, attoseconds) = delay.components

    DispatchQueue.main.asyncAfter(
      deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18
    ) {
      MainActor.assumeIsolated(work)
    }
  }

  /// Asks each of these tabs for its commands.
  var flush: @MainActor (Set<AppletTabID>) -> Void = { _ in }

  private var pending: Set<AppletTabID> = []
  private var lastFlush: SuspendingClock.Instant?
  private var waiting = false

  func request(_ tab: AppletTabID) {
    pending.insert(tab)

    if !waiting { flushWhenDue() }
  }

  /// Answers what is pending without waiting for the frame to end, as before a screenshot.
  func flushNow() {
    guard !pending.isEmpty else { return }

    let due = pending
    pending = []
    lastFlush = now()
    flush(due)
  }

  private func flushWhenDue() {
    guard !pending.isEmpty else { return }

    let remaining = lastFlush.map { interval() - $0.duration(to: now()) } ?? .zero

    guard remaining > .zero else {
      flushNow()
      return
    }

    waiting = true
    schedule(remaining) { [weak self] in
      self?.waiting = false
      self?.flushWhenDue()
    }
  }
}
