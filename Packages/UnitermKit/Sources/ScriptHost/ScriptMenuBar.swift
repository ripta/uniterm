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

/// The parts of the name pane chrome gives a controller: the name its script chose, the kind of
/// program, its verified ID, and its PID. A drop-down draws the parts bounded, so a long script name
/// or file name cannot make it wider than a system drop-down. The full text names the controller
/// where width does not matter, such as a tooltip and an accessibility label.
public struct ControllerNameParts: Equatable, Sendable {
  /// The name the script chose. It proves nothing, so it is bounded hardest.
  public var name: String

  /// The kind word, such as `declared file` or `external declared file`. It is never cut.
  public var kind: String?

  /// The verified ID, when the program has one.
  public var id: String?
  public var pid: Int32?

  /// The longest script-chosen name the drop-down draws, in unicode scalars.
  public static let maxNameScalars = 24

  /// The longest verified ID the drop-down draws. An ordinary ID, such as a reverse-DNS name, is
  /// well inside it and is drawn whole. The two bounds keep the worst case under the palette's
  /// 120 scalars, so the kind word and the PID are never cut by the later neutralizing.
  public static let maxIDScalars = 52

  public init(name: String, kind: String? = nil, id: String? = nil, pid: Int32? = nil) {
    self.name = name
    self.kind = kind
    self.id = id
    self.pid = pid
  }

  /// The name as pane chrome words it, in full.
  public var full: String {
    var text = name

    if let kind {
      text += ", " + kind + (id.map { " " + $0 } ?? "")
    }

    if let pid { text += " (PID \(pid))" }

    return text
  }

  /// The name as a drop-down draws it. The name and the ID are cut in the middle past their
  /// bounds. The kind word and the PID always stay.
  public var drawn: String {
    var text = Self.middle(name, keeping: Self.maxNameScalars)

    if let kind {
      text += ", " + kind + (id.map { " " + Self.middle($0, keeping: Self.maxIDScalars) } ?? "")
    }

    if let pid { text += " (PID \(pid))" }

    return text
  }

  /// `text` cut in the middle with an ellipsis so that it holds at most `limit` scalars.
  static func middle(_ text: String, keeping limit: Int) -> String {
    let scalars = Array(text.unicodeScalars)

    guard scalars.count > limit, limit > 1 else { return text }

    let head = limit / 2
    let tail = limit - 1 - head
    var result = String.UnicodeScalarView()

    result.append(contentsOf: scalars.prefix(head))
    result.append("\u{2026}")
    result.append(contentsOf: scalars.suffix(tail))

    return String(result)
  }
}

extension ControllerNameParts: ExpressibleByStringInterpolation {
  /// A plain name with no kind, ID, or PID. A caller with only a string, and a test, use it.
  public init(stringLiteral value: String) {
    self.init(name: value)
  }

  public init(stringInterpolation: DefaultStringInterpolation) {
    self.init(name: String(stringInterpolation: stringInterpolation))
  }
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
  func show(icon: UInt64, state: MenuBarIconState, label: ControllerNameParts)

  /// Takes the icon down at once, with its drop-down.
  func remove(icon: UInt64)

  /// Replaces the script's whole part of the icon's drop-down. uniterm's own lines stay where they
  /// are, whether the drop-down is closed or open. Nothing happens for an icon that is not up.
  func setMenu(icon: UInt64, rows: [MenuBarRow])

  /// Dims the icon and swaps the script's part of the drop-down for a line that says the controller
  /// is stopped, or puts both back. `hasTerminal` says whether the run has a terminal to resume it
  /// in. The dim stays over any later symbol or tint.
  func setStopped(icon: UInt64, stopped: Bool, hasTerminal: Bool)

  /// Runs with an icon's number, a command, and the chosen entry's value, when the user chooses a
  /// row of the script's part. The value is nil for an action.
  var onChoose: ((UInt64, String, String?) -> Void)? { get set }

  /// Runs with an icon's number when the user chooses uniterm's Revoke line.
  var onRevoke: ((UInt64) -> Void)? { get set }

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
    var label: ControllerNameParts

    /// What the presenter shows, or nil when it shows nothing yet.
    var applied: MenuBarIconState?

    /// The newest state waiting for a turn.
    var held: MenuBarIconState?

    /// Where a held state stands in the order held states apply. It is set when the icon first
    /// holds one, and a merge keeps it.
    var heldOrder: UInt64 = 0
  }

  /// How long a stop holds before the icon dims. A process that stops and continues at once never
  /// dims.
  public static let stopDwell: TimeInterval = 1

  /// The least time between two flips of one icon's dim.
  public static let dimFlipInterval: TimeInterval = 5

  /// What uniterm observes of a run's stop, and what the icon shows of it. The dim has bounds of
  /// its own and spends none of the run's turns.
  private struct StopState {
    var observed = false
    var hasTerminal = false
    var observedAt: TimeInterval = 0
    var shown = false
    var lastFlip: TimeInterval?
    var cancel: (() -> Void)?
  }

  private var icons: [UInt64: Icon] = [:]
  private var buckets: [String: TurnBucket] = [:]
  private var nextHeldOrder: UInt64 = 0
  private var cancelTimer: (() -> Void)?

  /// The script's part of each run's drop-down. It belongs to the run, so a script's removal of its
  /// icon keeps it and only the end of the run's authority drops it.
  private var layouts: [UInt64: [MenuBarRow]] = [:]
  private var layoutsPending: Set<UInt64> = []
  private var stops: [UInt64: StopState] = [:]

  private let presenter: any MenuBarPresenting
  private let clock: () -> TimeInterval
  private let timer: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
  private let nextTurn: (@escaping @MainActor () -> Void) -> Void

  /// Runs with an icon's number when macOS hid it.
  public var onHidden: ((UInt64) -> Void)?

  /// Runs with an icon's number, a command, and an entry's value when the user chooses a row.
  public var onChoose: ((UInt64, String, String?) -> Void)?

  /// Runs with an icon's number when the user chooses the Revoke line.
  public var onRevoke: ((UInt64) -> Void)?

  /// `timer` waits the given seconds, then runs its closure, and returns a function that cancels
  /// the wait. `nextTurn` runs its closure on a later turn of the main run loop. Only a test
  /// replaces either, so no test sleeps.
  public init(
    presenter: any MenuBarPresenting,
    clock: @escaping () -> TimeInterval = { SystemStatusClock().now },
    timer: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      MenuBarIcons.liveTimer,
    nextTurn: @escaping (@escaping @MainActor () -> Void) -> Void = MenuBarIcons.liveNextTurn
  ) {
    self.presenter = presenter
    self.clock = clock
    self.timer = timer
    self.nextTurn = nextTurn

    presenter.onHidden = { [weak self] icon in self?.onHidden?(icon) }
    presenter.onChoose = { [weak self] icon, command, value in
      self?.onChoose?(icon, command, value)
    }
    presenter.onRevoke = { [weak self] icon in self?.onRevoke?(icon) }
  }

  /// The icons that exist: shown, or put up and held.
  public var iconCount: Int { icons.count }

  /// The sources whose bucket is not full. A source with no entry has a full one.
  public var budgetedSourceCount: Int {
    pruneBuckets()

    return buckets.count
  }

  public func hasIcon(_ id: UInt64) -> Bool { icons[id] != nil }

  /// True when the running macOS has an SF Symbol of this name.
  public func hasSymbol(_ name: String) -> Bool { presenter.hasSymbol(name) }

  public func appliedState(of id: UInt64) -> MenuBarIconState? { icons[id]?.applied }

  public func heldState(of id: UInt64) -> MenuBarIconState? { icons[id]?.held }

  /// Puts up the icon of run `id`, or changes it. `source` is the key its caps and bucket use.
  /// A symbol the running macOS lacks and a run past a cap are refused before anything changes.
  public func set(
    icon id: UInt64, source: String, state: MenuBarIconState, label: ControllerNameParts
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

  /// Takes the icon of run `id` down at once, as the script asks. It spends nothing, and drops a
  /// held state. The run's layout stays, so the next icon shows the same drop-down.
  @discardableResult
  public func remove(icon id: UInt64) -> Outcome {
    guard let icon = icons.removeValue(forKey: id) else { return .none }

    if icon.applied != nil { presenter.remove(icon: id) }

    rescheduleDrain()

    return .removed
  }

  /// Takes every icon down. Nothing is kept.
  public func removeAll() {
    for id in Set(icons.keys).union(layouts.keys).union(stops.keys) { end(run: id) }

    buckets = [:]
  }

  /// The run's authority ended. Its icon, its layout, and its stop state go at once, and a change
  /// that was waiting does nothing.
  public func end(run id: UInt64) {
    remove(icon: id)
    layouts[id] = nil
    layoutsPending.remove(id)
    stops.removeValue(forKey: id)?.cancel?()
  }

  /// Sets the script's part of run `id`'s drop-down. The newest layout applies at most once for
  /// each run-loop turn, so a script that sends layouts in a tight loop never stalls the main
  /// thread. It spends no turns from the bucket, since the user sees a drop-down only once opened.
  public func setMenu(run id: UInt64, rows: [MenuBarRow]) {
    layouts[id] = rows

    guard layoutsPending.insert(id).inserted else { return }

    nextTurn { [weak self] in self?.applyLayout(of: id) }
  }

  public func layout(of id: UInt64) -> [MenuBarRow]? { layouts[id] }

  private func applyLayout(of id: UInt64) {
    layoutsPending.remove(id)

    guard let rows = layouts[id], icons[id]?.applied != nil else { return }

    presenter.setMenu(icon: id, rows: rows)
  }

  // MARK: The stop dim

  /// Takes one reading of whether run `id`'s process is stopped. The icon dims once the stop has
  /// held for `stopDwell`, and flips at most once every `dimFlipInterval`. Neither spends a turn
  /// from a bucket. A run that has neither an icon nor a layout is not tracked.
  public func noteStop(run id: UInt64, stopped: Bool, hasTerminal: Bool) {
    guard icons[id] != nil || layouts[id] != nil || stops[id] != nil else { return }

    var state = stops[id] ?? StopState()

    if state.observed != stopped { state.observedAt = clock() }

    state.observed = stopped
    state.hasTerminal = hasTerminal
    stops[id] = state

    evaluateDim(of: id)
  }

  public func isDimmed(_ id: UInt64) -> Bool { stops[id]?.shown == true }

  private func evaluateDim(of id: UInt64) {
    guard var state = stops[id] else { return }

    state.cancel?()
    state.cancel = nil

    let now = clock()

    guard state.observed != state.shown else {
      stops[id] = state

      return
    }

    var due = state.lastFlip.map { $0 + Self.dimFlipInterval } ?? now

    if state.observed { due = max(due, state.observedAt + Self.stopDwell) }

    guard now >= due else {
      state.cancel = timer(due - now) { [weak self] in self?.evaluateDim(of: id) }
      stops[id] = state

      return
    }

    state.shown = state.observed
    state.lastFlip = now
    stops[id] = state
    pushStopped(id, state)
  }

  private func pushStopped(_ id: UInt64, _ state: StopState) {
    guard icons[id]?.applied != nil else { return }

    presenter.setStopped(icon: id, stopped: state.shown, hasTerminal: state.hasTerminal)
  }

  /// What a presenter that was just handed a new icon is given besides the symbol: the run's
  /// drop-down and its dim.
  private func finishPlacing(_ id: UInt64) {
    if let rows = layouts[id] { presenter.setMenu(icon: id, rows: rows) }

    if let state = stops[id], state.shown {
      presenter.setStopped(icon: id, stopped: true, hasTerminal: state.hasTerminal)
    }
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

      let isNew = icon.applied == nil

      spend(source: icon.source, at: now)
      icon.applied = held
      icon.held = nil
      icons[id] = icon
      presenter.show(icon: id, state: held, label: icon.label)

      if isNew { finishPlacing(id) }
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
      let isNew = icon.applied == nil

      spend(source: icon.source, at: now)
      icon.applied = state
      icons[id] = icon
      presenter.show(icon: id, state: state, label: icon.label)

      if isNew { finishPlacing(id) }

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

  /// Runs `fire` on a later turn of the main run loop, in every common mode, so it runs while a menu
  /// is open and tracking.
  public nonisolated static func liveNextTurn(_ fire: @escaping @MainActor () -> Void) {
    RunLoop.main.perform(inModes: [.common]) {
      MainActor.assumeIsolated { fire() }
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
