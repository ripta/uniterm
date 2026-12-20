import Foundation

/// What a program's command takes from the user. Each kind has its own budget, so spending one never
/// refuses another.
public enum ProgramBudgetKind: String, Sendable, Hashable, CaseIterable {
  /// A command that moves the keyboard within a pane.
  case keyboard

  /// A command that changes which tab a pane shows.
  case selection

  /// A command that adds a tab, a pane, a layout, or a window.
  case opening

  /// A command that asks the user something.
  case questions

  /// The budget of every kind. One named constant, so a test pins the sums.
  public static let size = ProgramBudgetSize(turns: 6, refill: 10)

  public var size: ProgramBudgetSize { Self.size }

  /// What the refusal says the program ran out of.
  var turnsName: String {
    switch self {
    case .keyboard: return "keyboard"
    case .selection: return "tab selection"
    case .opening: return "opening"
    case .questions: return "question"
    }
  }

  /// What a command with no budget source is told. It is an internal error: every program caller
  /// carries a source, so a missing one is a bug in the host, and the command never runs.
  public static let noSourceText =
    "uniterm could not tell whose budget this command spends, so it did not run it. This is a bug."

  /// The refusal a program reads, as the Janet result, the exec wire's error, and the docs say it.
  public var refusalText: String {
    "This program is out of \(turnsName) turns. Its budget refills over time, one turn every "
      + "\(Int(size.refill)) seconds, so try again later."
  }
}

/// How many turns a kind holds, and how long one turn takes to come back.
public struct ProgramBudgetSize: Sendable, Equatable {
  public let turns: Int
  public let refill: TimeInterval

  public init(turns: Int, refill: TimeInterval) {
    self.turns = turns
    self.refill = refill
  }
}

/// Who spends a budget, as the host established it from the transport. A program never names it.
public struct ProgramBudgetSource: Sendable, Equatable {
  /// Every command with one key spends one budget. It is the status source's key for a program in a
  /// terminal session, and the controller's identity for a controller run outside one.
  public let key: String

  /// What the limit line calls the program.
  public let name: String

  /// The window where the program acts, or nil when it has none yet.
  public let window: UInt64?

  public let pane: UInt64?

  /// Where the user ends the program's spending, which decides what the limit line says.
  public let style: LimitLineStyle

  public init(
    key: String, name: String, window: UInt64?, pane: UInt64?,
    style: LimitLineStyle = .controlBadge
  ) {
    self.key = key
    self.name = name
    self.window = window
    self.pane = pane
    self.style = style
  }

  /// Where the user stops a source that spends its budget.
  public enum LimitLineStyle: Sendable, Equatable {
    /// A program the user can revoke from the control badge of its pane.
    case controlBadge

    /// A terminal session's allowance to open files, which has no program to revoke. The line names
    /// the session's pane, where the user stops the loop.
    case openAllowance

    /// An app that opens files through Launch Services, which has no pane and no badge. The user
    /// ends its allowance by quitting it.
    case sendingApp
  }

  /// The one line that says a program reached its limit. It comes from uniterm, never from the
  /// program's own status budget.
  public func limitLine(for kind: ProgramBudgetKind) -> String {
    let refill = "Its budget refills over time, one turn every \(Int(kind.size.refill)) seconds."

    let head = "\(name) is out of \(kind.turnsName) turns. \(refill)"

    switch style {
    case .openAllowance:
      return "\(head) Stopping the loop or ending the session in that pane ends the opens."

    case .sendingApp:
      return "\(head) Quitting \(name) ends its allowance to open files."

    case .controlBadge:
      return "\(head) Revoke it from the pane's control badge to stop it."
    }
  }
}

/// The budgets of every program source, for the whole app. A budget is a bucket per kind that
/// refills one turn at a time, and it is never saved.
///
/// State stays bounded without forgetting a budget that would refill by it: a budget is dropped only
/// once it is full again, or when its source ends. A full budget carries nothing, so a source with
/// no entry is a full one. A new source is never refused for room.
@MainActor
public final class ProgramBudgets {
  private struct Entry {
    var buckets: [ProgramBudgetKind: TurnBucket] = [:]

    /// The kinds whose limit line was posted and whose budget is not yet whole again.
    var noted: Set<ProgramBudgetKind> = []
  }

  private var entries: [String: Entry] = [:]

  /// The time, in seconds, that every refill reads. A test replaces it.
  public var clock: () -> TimeInterval

  public init(clock: @escaping () -> TimeInterval = { SystemStatusClock().now }) {
    self.clock = clock
  }

  /// The sources that hold a budget which is not full, which is the whole of the store's state.
  public var sourceCount: Int {
    prune()

    return entries.count
  }

  /// True when the source may take one turn of the kind now.
  public func canSpend(_ kind: ProgramBudgetKind, for key: String) -> Bool {
    prune()

    guard let bucket = entries[key]?.buckets[kind] else { return true }

    return bucket.canSpend(at: clock())
  }

  /// How long until the source may take a turn of the kind, or nil when it may now. It reads the
  /// budget and changes nothing, so a caller can ask as often as it likes.
  public func secondsUntilTurn(_ kind: ProgramBudgetKind, for key: String) -> TimeInterval? {
    prune()

    guard let bucket = entries[key]?.buckets[kind] else { return nil }

    let wait = bucket.eligibleAt - clock()

    return wait > 1e-9 ? wait : nil
  }

  /// Takes one turn. The caller checked `canSpend` first, in the same turn of the main actor.
  public func spend(_ kind: ProgramBudgetKind, for key: String) {
    prune()

    let now = clock()
    var entry = entries[key] ?? Entry()
    var bucket = entry.buckets[kind] ?? TurnBucket(turns: kind.size.turns, refill: kind.size.refill)

    bucket.spend(at: now)
    entry.buckets[kind] = bucket
    entries[key] = entry
  }

  /// Gives back one turn that was spent for a move that never happened.
  public func refund(_ kind: ProgramBudgetKind, for key: String) {
    prune()

    guard var entry = entries[key], var bucket = entry.buckets[kind] else { return }

    bucket.refund()
    entry.buckets[kind] = bucket
    entries[key] = entry

    prune()
  }

  /// What one gated move came to.
  public enum Outcome: Equatable {
    /// The move happened, and took one turn.
    case moved

    /// The move did not happen, and took nothing.
    case notMoved

    /// The budget has no turn, so the move never ran. `first` is true for the first refusal of a
    /// stretch.
    case refused(first: Bool)
  }

  /// Checks the budget, makes the move, and spends only when it happened, in one call with no
  /// suspension point. The main actor runs the whole of it, so nothing spends between the check
  /// and the spend. A move that throws costs nothing, and a refused move never runs.
  public func take<Failure: Error>(
    _ kind: ProgramBudgetKind, for key: String, move: () throws(Failure) -> Bool
  ) throws(Failure) -> Outcome {
    guard canSpend(kind, for: key) else { return .refused(first: noteRefusal(kind, for: key)) }

    guard try move() else { return .notMoved }

    spend(kind, for: key)

    return .moved
  }

  /// Records a refusal, and says whether it is the first of its stretch. A stretch ends when the
  /// kind's budget is whole again, so the next refusal after that is a first one.
  public func noteRefusal(_ kind: ProgramBudgetKind, for key: String) -> Bool {
    prune()

    guard var entry = entries[key], !entry.noted.contains(kind) else { return false }

    entry.noted.insert(kind)
    entries[key] = entry

    return true
  }

  /// Drops a source's budgets at once, full or not. Its key never recurs, as a terminal session's
  /// does not after its generation ends.
  public func end(source key: String) {
    entries[key] = nil
  }

  private func prune() {
    let now = clock()

    for (key, var entry) in entries {
      for (kind, bucket) in entry.buckets where bucket.isFull(at: now) {
        entry.buckets[kind] = nil
        entry.noted.remove(kind)
      }

      entries[key] = entry.buckets.isEmpty ? nil : entry
    }
  }
}
