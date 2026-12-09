import Foundation

/// Starts the loads of a budget's sessions, a few at a time.
///
/// A load is a blocking read of a whole file on a pool thread. Twenty dropped files would start
/// twenty such reads, and the selected tab's sort and search would queue behind them. The gate
/// starts at most `loads` at once and lets the selected sessions go first. A load that starts again
/// after a pressure stop is a resume, and at most `resumes` of those run at once, so a level that
/// flips back to normal does not bring every stopped file back in one burst.
@MainActor
public final class TableLoadGate {
  /// One request to start a load. The session finishes it when the load ends or is dropped.
  public final class Ticket {
    fileprivate enum State {
      case waiting
      case running
      case done
    }

    fileprivate var state = State.waiting
    fileprivate let isResume: Bool
    fileprivate let isSelected: @MainActor () -> Bool
    fileprivate let start: @MainActor () -> Void

    fileprivate init(
      isResume: Bool, isSelected: @escaping @MainActor () -> Bool,
      start: @escaping @MainActor () -> Void
    ) {
      self.isResume = isResume
      self.isSelected = isSelected
      self.start = start
    }
  }

  private let loads: Int
  private let resumes: Int
  private var queue: [Ticket] = []
  private var running: [Ticket] = []

  nonisolated init(loads: Int, resumes: Int) {
    self.loads = max(1, loads)
    self.resumes = max(1, resumes)
  }

  /// How many loads wait for a place.
  public var waiting: Int { queue.count }

  /// How many loads hold a place.
  public var active: Int { running.count }

  /// Asks to start a load. `start` runs at once when a place is free, and later otherwise.
  public func request(
    isResume: Bool = false, isSelected: @escaping @MainActor () -> Bool,
    start: @escaping @MainActor () -> Void
  ) -> Ticket {
    let ticket = Ticket(isResume: isResume, isSelected: isSelected, start: start)

    queue.append(ticket)
    pump()

    return ticket
  }

  /// Gives the ticket's place back, or withdraws it before it started. Safe to call twice.
  public func finish(_ ticket: Ticket) {
    switch ticket.state {
    case .waiting:
      queue.removeAll { $0 === ticket }

    case .running:
      running.removeAll { $0 === ticket }

    case .done:
      return
    }

    ticket.state = .done
    pump()
  }

  private func pump() {
    while running.count < loads, let next = nextToStart() {
      queue.removeAll { $0 === next }
      next.state = .running
      running.append(next)
      next.start()
    }
  }

  /// The selected waiting load first, and the oldest otherwise. A resume waits while the resume
  /// lane is full.
  private func nextToStart() -> Ticket? {
    let resuming = running.filter(\.isResume).count
    let eligible = queue.filter { !$0.isResume || resuming < resumes }

    return eligible.first(where: { $0.isSelected() }) ?? eligible.first
  }
}
