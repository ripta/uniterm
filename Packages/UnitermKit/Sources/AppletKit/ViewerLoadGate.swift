import Foundation

/// Bounds how many reads or decodes a viewer's tabs run at once, so a drop of many files never
/// starts them all together. A freed slot goes to the selected tab's waiting request first, then to
/// the oldest.
@MainActor
public final class ViewerLoadGate {
  private struct Waiter {
    var ticket: UInt64
    var isSelected: () -> Bool
    var admitted: () -> Void
  }

  public let limit: Int
  public private(set) var running = 0
  private var waiting: [Waiter] = []
  private var tickets: UInt64 = 0

  /// What ends each suspended `enter` whose task is cancelled, by ticket.
  private var withdrawals: [UInt64: () -> Void] = [:]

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
    tickets += 1

    if running < limit, waiting.isEmpty {
      running += 1
      admitted()

      return
    }

    waiting.append(Waiter(ticket: tickets, isSelected: isSelected, admitted: admitted))
    onWaiting?()
  }

  /// Returns once the caller holds a slot. A caller whose task is cancelled leaves the line, holds
  /// no slot, and gets `CancellationError`.
  public func enter(isSelected: @escaping () -> Bool) async throws {
    try Task.checkCancellation()

    let ticket = tickets + 1

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        withdrawals[ticket] = { continuation.resume(throwing: CancellationError()) }
        request(isSelected: isSelected) { [weak self] in
          self?.withdrawals[ticket] = nil
          continuation.resume()
        }
      }
    } onCancel: {
      Task { @MainActor in self.withdraw(ticket) }
    }

    // Admitted in the moment between the cancel and the withdrawal.
    if Task.isCancelled {
      leave()

      throw CancellationError()
    }
  }

  private func withdraw(_ ticket: UInt64) {
    guard let at = waiting.firstIndex(where: { $0.ticket == ticket }) else { return }

    waiting.remove(at: at)
    withdrawals.removeValue(forKey: ticket)?()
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
