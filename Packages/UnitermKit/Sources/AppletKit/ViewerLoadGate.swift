import Foundation

/// Bounds how many reads or decodes a viewer's tabs run at once, so a drop of many files never
/// starts them all together. A freed slot goes to the selected tab's waiting request first, then to
/// the oldest.
@MainActor
public final class ViewerLoadGate {
  private struct Waiter {
    var isSelected: () -> Bool
    var admitted: () -> Void
  }

  public let limit: Int
  public private(set) var running = 0
  private var waiting: [Waiter] = []

  public init(limit: Int = 4) {
    self.limit = limit
  }

  public var waitingCount: Int { waiting.count }

  /// Called each time a request has to wait, so a test learns that a request reached the gate
  /// without polling for it.
  public var onWaiting: (() -> Void)?

  /// Asks for a slot. `admitted` runs once the caller holds one, at once when one is free. The
  /// caller releases it with `leave`.
  public func request(isSelected: @escaping () -> Bool, admitted: @escaping () -> Void) {
    if running < limit, waiting.isEmpty {
      running += 1
      admitted()

      return
    }

    waiting.append(Waiter(isSelected: isSelected, admitted: admitted))
    onWaiting?()
  }

  /// Returns once the caller holds a slot.
  public func enter(isSelected: @escaping () -> Bool) async {
    await withCheckedContinuation { continuation in
      request(isSelected: isSelected) { continuation.resume() }
    }
  }

  public func leave() {
    running -= 1

    while running < limit, !waiting.isEmpty {
      let at = waiting.firstIndex { $0.isSelected() } ?? 0

      running += 1
      waiting.remove(at: at).admitted()
    }
  }
}
