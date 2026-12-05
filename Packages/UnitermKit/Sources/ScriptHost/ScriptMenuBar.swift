import Foundation
import ScriptWire
import StatusKit

/// The named colors a menu bar icon may take. Each maps to the matching dynamic system color, so a
/// tint follows light and dark menu bars. A script names one and never supplies a color of its own.
public enum MenuBarTint: String, CaseIterable, Sendable {
  case red
  case orange
  case yellow
  case green
  case blue
  case purple

  /// The names a script may use, as the refusal lists them.
  static var spellings: String { allCases.map { ":\($0.rawValue)" }.joined(separator: ", ") }
}

/// What a menu bar icon shows: an SF Symbol and, when the controller tinted it, a named color.
public struct MenuBarIconState: Equatable, Sendable {
  public var symbol: String
  public var tint: MenuBarTint?

  public init(symbol: String, tint: MenuBarTint?) {
    self.symbol = symbol
    self.tint = tint
  }
}

/// The part of the app that owns the status items. The window layer implements it with
/// `NSStatusItem`, and a test replaces it with a recorder. Every call runs on the main actor.
@MainActor
public protocol MenuBarPresenting: AnyObject {
  /// True when the running macOS has a symbol of this name.
  func hasSymbol(_ name: String) -> Bool

  /// Puts up the icon for `icon`, or changes it in place. `label` names the controller in text
  /// uniterm draws, for the tooltip and the accessibility label.
  func show(icon: UInt64, state: MenuBarIconState, label: String)

  /// Takes the icon down at once.
  func remove(icon: UInt64)

  /// Runs with an icon's number when macOS hid an icon uniterm showed. It runs once for each time
  /// the icon goes from visible to hidden.
  var onHidden: ((UInt64) -> Void)? { get set }
}

/// The icons controllers keep in the menu bar. Each run owns at most one. The type holds the caps,
/// the turns an icon's changes spend, and the newest state held while a source is out of turns.
///
/// Putting up an icon and each change spend one turn from the source's bucket. A change past the
/// budget merges into the icon's held state, and the call still succeeds, so the icon always ends
/// on the controller's latest state. A removal applies at once, spends nothing, and drops any held
/// state. Rows and items are not budgeted here.
@MainActor
public final class MenuBarIcons {
  /// The most icons one source holds at once. A source is what the program budgets key by, so a
  /// script that starts many runs puts up no more than this.
  public static let perSourceCap = 3

  /// The most icons the whole app holds at once.
  public static let appCap = 10

  /// The turns a source's bucket holds and the seconds one turn takes to come back. It matches the
  /// program budgets, so every kind of attention a program takes refills at one pace.
  public static let budget = ProgramBudgetKind.size

  public enum Outcome: String, Sendable {
    /// The icon shows the state at once.
    case shown

    /// The source is out of turns. The newest state shows at the next refill.
    case held

    /// The icon came down.
    case removed

    /// A removal found no icon.
    case none
  }

  private struct Icon {
    var source: String
    var label: String

    /// What the presenter shows, or nil when it shows nothing yet.
    var applied: MenuBarIconState?

    /// The newest state waiting for a turn.
    var held: MenuBarIconState?

    /// Where a held state stands in the order held states apply. It is set when the icon first
    /// holds one, and a merge keeps it.
    var heldOrder: UInt64 = 0
  }

  private var icons: [UInt64: Icon] = [:]
  private var buckets: [String: TurnBucket] = [:]
  private var nextHeldOrder: UInt64 = 0
  private var cancelTimer: (() -> Void)?

  private let presenter: any MenuBarPresenting
  private let clock: () -> TimeInterval
  private let timer: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

  /// Runs with an icon's number when macOS hid it.
  public var onHidden: ((UInt64) -> Void)?

  /// `timer` waits the given seconds, then runs its closure, and returns a function that cancels
  /// the wait. Only a test replaces it, so no test sleeps.
  public init(
    presenter: any MenuBarPresenting,
    clock: @escaping () -> TimeInterval = { SystemStatusClock().now },
    timer: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      MenuBarIcons.liveTimer
  ) {
    self.presenter = presenter
    self.clock = clock
    self.timer = timer

    presenter.onHidden = { [weak self] icon in self?.onHidden?(icon) }
  }

  /// The icons that exist: shown, or put up and held.
  public var iconCount: Int { icons.count }

  /// The sources whose bucket is not full. A source with no entry has a full one.
  public var budgetedSourceCount: Int {
    pruneBuckets()

    return buckets.count
  }

  public func hasIcon(_ id: UInt64) -> Bool { icons[id] != nil }

  public func appliedState(of id: UInt64) -> MenuBarIconState? { icons[id]?.applied }

  public func heldState(of id: UInt64) -> MenuBarIconState? { icons[id]?.held }

  /// Puts up the icon of run `id`, or changes it. `source` is the key its caps and bucket use.
  /// A symbol the running macOS lacks and a run past a cap are refused before anything changes.
  public func set(
    icon id: UInt64, source: String, state: MenuBarIconState, label: String
  ) throws -> Outcome {
    guard presenter.hasSymbol(state.symbol) else {
      throw ScriptCallError.badArgument(
        "the running macOS has no SF Symbol named \"\(state.symbol)\"")
    }

    drain()

    guard var icon = icons[id] else {
      try checkCaps(for: source)

      return place(Icon(source: source, label: label), id: id, state: state)
    }

    let renamed = icon.label != label

    icon.label = label

    let newest = icon.held ?? icon.applied

    if newest == state {
      icons[id] = icon

      if renamed { relabel(icon, id: id) }

      return icon.held == nil ? .shown : .held
    }

    let outcome = place(icon, id: id, state: state)

    if renamed, outcome == .held, let placed = icons[id] { relabel(placed, id: id) }

    return outcome
  }

  /// Gives the shown icon its new name, with the state it already shows. A rename spends no turn,
  /// since the icon does not change.
  private func relabel(_ icon: Icon, id: UInt64) {
    guard let applied = icon.applied else { return }

    presenter.show(icon: id, state: applied, label: icon.label)
  }

  /// Takes the icon of run `id` down at once. It spends nothing, and drops a held state.
  @discardableResult
  public func remove(icon id: UInt64) -> Outcome {
    guard let icon = icons.removeValue(forKey: id) else { return .none }

    if icon.applied != nil { presenter.remove(icon: id) }

    rescheduleDrain()

    return .removed
  }

  /// Takes every icon down. Nothing is kept.
  public func removeAll() {
    for id in Array(icons.keys) { remove(icon: id) }

    buckets = [:]
  }

  /// Applies every held state whose source has a turn now, oldest hold first. A source out of
  /// turns never keeps another source's icon waiting.
  public func drain() {
    let now = clock()

    for id in icons.filter({ $0.value.held != nil }).sorted(by: {
      $0.value.heldOrder < $1.value.heldOrder
    }).map(\.key) {
      guard var icon = icons[id], let held = icon.held else { continue }

      if held == icon.applied {
        icon.held = nil
        icons[id] = icon

        continue
      }

      guard bucket(for: icon.source).canSpend(at: now) else { continue }

      spend(source: icon.source, at: now)
      icon.applied = held
      icon.held = nil
      icons[id] = icon
      presenter.show(icon: id, state: held, label: icon.label)
    }

    rescheduleDrain()
  }

  // MARK: Placing a state

  /// Shows `state` when the source has a turn, and holds it when not. A new icon that is held takes
  /// its cap slot now, since it is in `icons`.
  private func place(_ icon: Icon, id: UInt64, state: MenuBarIconState) -> Outcome {
    var icon = icon
    let now = clock()

    if bucket(for: icon.source).canSpend(at: now), icon.held == nil {
      spend(source: icon.source, at: now)
      icon.applied = state
      icons[id] = icon
      presenter.show(icon: id, state: state, label: icon.label)
      rescheduleDrain()

      return .shown
    }

    if icon.held == nil {
      icon.heldOrder = nextHeldOrder
      nextHeldOrder += 1
    }

    icon.held = state
    icons[id] = icon
    rescheduleDrain()

    return .held
  }

  private func checkCaps(for source: String) throws {
    let own = icons.values.filter { $0.source == source }.count

    guard own < Self.perSourceCap else {
      throw ScriptCallError.refused(
        "This program is at its limit of \(Self.perSourceCap) menu bar icons. Take one down "
          + "before putting up another.")
    }

    guard icons.count < Self.appCap else {
      throw ScriptCallError.refused(
        "uniterm is at its limit of \(Self.appCap) menu bar icons across all programs. Try again "
          + "after another program takes its icon down.")
    }
  }

  // MARK: The bucket

  private func bucket(for source: String) -> TurnBucket {
    buckets[source]
      ?? TurnBucket(turns: Self.budget.turns, refill: Self.budget.refill)
  }

  private func spend(source: String, at now: TimeInterval) {
    var bucket = bucket(for: source)

    bucket.spend(at: now)
    buckets[source] = bucket
  }

  private func pruneBuckets() {
    let now = clock()

    buckets = buckets.filter { !$0.value.isFull(at: now) }
  }

  /// Waits for the first turn a held state needs, and drains then. One timer serves every held
  /// state.
  private func rescheduleDrain() {
    cancelTimer?()
    cancelTimer = nil
    pruneBuckets()

    let now = clock()

    let due = icons.values.filter { $0.held != nil }.map {
      bucket(for: $0.source).eligibleAt
    }

    guard let first = due.min() else { return }

    cancelTimer = timer(max(0, first - now)) { [weak self] in
      self?.cancelTimer = nil
      self?.drain()
    }
  }

  public nonisolated static func liveTimer(
    _ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))

      guard !Task.isCancelled else { return }

      fire()
    }

    return { task.cancel() }
  }
}
