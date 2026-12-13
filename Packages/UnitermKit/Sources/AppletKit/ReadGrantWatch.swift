/// The read grant a command was delivered under, for work the command starts that still reads
/// after `perform` returns, such as a folder that is still loading.
///
/// Dispatch makes one only for a caller whose read grant can end while its run goes on, which is an
/// exec driver's. A controller's access shrinks only as its run ends, so its commands carry none,
/// and nothing it started changes.
///
/// The work asks `isLive` before each read. Dispatch also checks every watch whenever the window
/// says a grant may have ended, and runs the work's `onEnd` handlers then. So work that waits on a
/// slow disk or on a helper stops at once, not at its next read.
@MainActor
public final class ReadGrantWatch: Equatable {
  private let current: @MainActor () -> UInt64?
  private let started: UInt64
  private var handlers: [@MainActor () -> Void] = []

  /// True once dispatch found the grant ended. It never turns back, since a later grant is another.
  private(set) var hasEnded = false

  init(started: UInt64, current: @escaping @MainActor () -> UInt64?) {
    self.started = started
    self.current = current
  }

  /// True while the grant the command was delivered under still stands.
  public var isLive: Bool { !hasEnded && current() == started }

  /// Runs `handler` once, when dispatch finds the grant ended. A handler added after that never
  /// runs, so the work checks `isLive` too.
  public func onEnd(_ handler: @escaping @MainActor () -> Void) {
    guard !hasEnded else { return }

    handlers.append(handler)
  }

  /// Runs the handlers once the grant no longer stands.
  func recheck() {
    guard !hasEnded, current() != started else { return }

    hasEnded = true

    let ready = handlers

    handlers = []

    for handler in ready { handler() }
  }

  nonisolated public static func == (lhs: ReadGrantWatch, rhs: ReadGrantWatch) -> Bool {
    lhs === rhs
  }
}
