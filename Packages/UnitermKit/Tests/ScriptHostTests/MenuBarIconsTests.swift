import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// A presenter that records what the icons ask of the menu bar, and knows a fixed set of symbols.
@MainActor
final class RecordingMenuBar: MenuBarPresenting {
  enum Event: Equatable {
    case show(UInt64, MenuBarIconState, ControllerNameParts)
    case remove(UInt64)
    case setMenu(UInt64, [MenuBarRow])
    case setStopped(UInt64, Bool, Bool)
  }

  var symbols: Set<String> = ["hammer", "hammer.fill", "bolt", "flame", "leaf", "moon", "star"]
  var events: [Event] = []
  var onHidden: ((UInt64) -> Void)?
  var onChoose: ((UInt64, String, String?) -> Void)?
  var onRevoke: ((UInt64) -> Void)?

  func hasSymbol(_ name: String) -> Bool { symbols.contains(name) }

  func show(icon: UInt64, state: MenuBarIconState, label: ControllerNameParts) {
    events.append(.show(icon, state, label))
  }

  func remove(icon: UInt64) {
    events.append(.remove(icon))
  }

  func setMenu(icon: UInt64, rows: [MenuBarRow]) {
    events.append(.setMenu(icon, rows))
  }

  func setStopped(icon: UInt64, stopped: Bool, hasTerminal: Bool) {
    events.append(.setStopped(icon, stopped, hasTerminal))
  }

  var shows: [(icon: UInt64, state: MenuBarIconState)] {
    events.compactMap {
      if case .show(let icon, let state, _) = $0 { return (icon, state) }

      return nil
    }
  }
}

/// A timer the test fires by hand, so no test waits on a real clock.
@MainActor
final class ManualTimer {
  private(set) var pending: (seconds: TimeInterval, fire: @MainActor () -> Void)?
  private(set) var scheduled = 0

  func schedule(_ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
    scheduled += 1
    pending = (seconds, fire)

    return { [weak self] in self?.pending = nil }
  }

  func fire() {
    guard let pending else { return }

    self.pending = nil
    pending.fire()
  }
}

/// The caps, the bucket, and the held newest state of the menu bar icons, with an injected clock
/// and timer. They prove the bounds the icon keeps, and cannot prove what a real status item shows.
@MainActor
final class MenuBarIconsTests: XCTestCase {
  private var presenter = RecordingMenuBar()
  private var timer = ManualTimer()
  private var now: TimeInterval = 1000
  private var icons: MenuBarIcons!

  override func setUp() async throws {
    presenter = RecordingMenuBar()
    timer = ManualTimer()
    now = 1000

    icons = MenuBarIcons(
      presenter: presenter, clock: { [unowned self] in now },
      timer: { [unowned self] in timer.schedule($0, $1) })
  }

  private func state(_ symbol: String, _ tint: MenuBarTint? = nil) -> MenuBarIconState {
    MenuBarIconState(symbol: symbol, tint: tint)
  }

  @discardableResult
  private func set(_ id: UInt64, _ symbol: String, tint: MenuBarTint? = nil, source: String = "a")
    throws -> MenuBarIcons.Outcome
  {
    try icons.set(icon: id, source: source, state: state(symbol, tint), label: "Run \(id)")
  }

  /// Spends the rest of a source's bucket on changes to icon `id`, which must be up. `spent` is
  /// how many turns the source has spent already. The changes alternate between two symbols, so
  /// each one differs from the state before it.
  private func exhaust(_ id: UInt64, source: String = "a", spent: Int = 1) throws {
    for turn in 0..<(MenuBarIcons.budget.turns - spent) {
      XCTAssertEqual(try set(id, turn % 2 == 0 ? "bolt" : "star", source: source), .shown)
    }
  }

  // MARK: Showing

  /// Catches a first call that shows nothing, a change that makes a second item instead of
  /// updating the first, and a tint that never reaches the presenter.
  func testPuttingUpAnIconShowsItAndAChangeUpdatesItInPlace() throws {
    XCTAssertEqual(try set(1, "hammer"), .shown)
    XCTAssertEqual(try set(1, "hammer.fill", tint: .red), .shown)

    XCTAssertEqual(
      presenter.events,
      [
        .show(1, state("hammer"), "Run 1"),
        .show(1, state("hammer.fill", .red), "Run 1"),
      ])
    XCTAssertEqual(icons.iconCount, 1)
  }

  /// Catches a symbol the macOS lacks that reaches the menu bar, or an error that does not name it.
  func testASymbolTheSystemLacksIsRefusedByNameAndShowsNothing() {
    XCTAssertThrowsError(try set(1, "no.such.symbol")) { error in
      XCTAssertEqual(
        (error as? ScriptCallError)?.text,
        "the running macOS has no SF Symbol named \"no.such.symbol\"")
    }

    XCTAssertTrue(presenter.events.isEmpty)
    XCTAssertEqual(icons.iconCount, 0)
  }

  /// Catches a change to the same state that spends a turn, which would let a script's polling
  /// loop empty its bucket while the icon never changes.
  func testSettingTheStateAlreadyShownSpendsNothing() throws {
    try set(1, "hammer")

    for _ in 0..<20 { XCTAssertEqual(try set(1, "hammer"), .shown) }

    XCTAssertEqual(presenter.shows.count, 1)
    XCTAssertEqual(try set(1, "bolt"), .shown)
  }

  /// Catches a new name that never reaches the tooltip and the accessibility label, and one that
  /// costs a turn. The shown icon takes the name with the state it already shows, and the bucket is
  /// as it was.
  func testANewNameReachesTheShownIconAndSpendsNothing() throws {
    try set(1, "hammer")

    for _ in 0..<20 {
      _ = try icons.set(icon: 1, source: "a", state: state("hammer"), label: "Renamed")
    }

    XCTAssertEqual(presenter.events.last, .show(1, state("hammer"), "Renamed"))
    XCTAssertEqual(presenter.shows.count, 2, "the same name was pushed again")

    XCTAssertEqual(try set(1, "bolt"), .shown)
    XCTAssertEqual(try set(1, "star"), .shown, "a rename spent turns")
  }

  // MARK: Caps

  /// Catches a source that puts up more icons than the cap, and an error that does not name the
  /// cap. A stopped run's icon stays in the count, since nothing but a removal frees a slot.
  func testASourcePastItsCapIsRefusedAtOnceAndTheErrorNamesTheCap() throws {
    for id in 1...UInt64(MenuBarIcons.perSourceCap) { try set(id, "hammer") }

    let extra = UInt64(MenuBarIcons.perSourceCap + 1)

    XCTAssertThrowsError(try set(extra, "hammer")) { error in
      XCTAssertEqual(
        (error as? ScriptCallError)?.text,
        "This program is at its limit of \(MenuBarIcons.perSourceCap) menu bar icons. Take one "
          + "down before putting up another.")
    }

    XCTAssertEqual(presenter.shows.count, MenuBarIcons.perSourceCap)

    icons.remove(icon: 1)

    XCTAssertEqual(try set(extra, "hammer"), .shown)
  }

  /// Catches an app that has no total bound, so many sources fill the menu bar.
  func testTheAppWideCapRefusesAnIconFromAnyOtherSource() throws {
    var id: UInt64 = 1

    while icons.iconCount < MenuBarIcons.appCap {
      try set(id, "hammer", source: "source-\((id - 1) / UInt64(MenuBarIcons.perSourceCap))")
      id += 1
    }

    XCTAssertThrowsError(try set(id, "hammer", source: "fresh")) { error in
      XCTAssertEqual(
        (error as? ScriptCallError)?.text,
        "uniterm is at its limit of \(MenuBarIcons.appCap) menu bar icons across all programs. Try "
          + "again after another program takes its icon down.")
    }
  }

  /// Catches a held put-up that shows past a cap, or one that does not count until it shows. A
  /// put-up that is held takes its slot at the call.
  func testAHeldPutUpTakesItsCapSlotAtTheCall() throws {
    try set(1, "hammer")
    try exhaust(1)

    XCTAssertEqual(try set(2, "bolt"), .held)
    XCTAssertEqual(try set(3, "bolt"), .held)

    XCTAssertEqual(icons.iconCount, MenuBarIcons.perSourceCap)
    XCTAssertThrowsError(try set(4, "bolt"))
    XCTAssertNil(icons.appliedState(of: 2))
    XCTAssertEqual(icons.heldState(of: 2), state("bolt"))

    icons.remove(icon: 2)

    XCTAssertEqual(try set(4, "bolt"), .held)
  }

  // MARK: The bucket

  /// Pins the budget at the program budgets' size, so one number sets how fast every kind of
  /// attention a program takes comes back.
  func testTheBudgetIsTheProgramBudgetSize() {
    XCTAssertEqual(MenuBarIcons.budget, ProgramBudgetKind.size)
    XCTAssertEqual(MenuBarIcons.budget, ProgramBudgetSize(turns: 6, refill: 10))
  }

  /// Catches a burst that shows every state, one that refuses past the budget, and a refill that
  /// shows an older state than the newest. Every call in the burst succeeds.
  func testABurstShowsOnlyItsNewestStateAtTheNextRefill() throws {
    try set(1, "hammer")

    let names = ["bolt", "flame", "leaf", "moon", "star"]

    for name in names { XCTAssertEqual(try set(1, name), .shown) }

    XCTAssertEqual(try set(1, "hammer.fill", tint: .green), .held)
    XCTAssertEqual(try set(1, "bolt", tint: .red), .held)
    XCTAssertEqual(try set(1, "flame", tint: .orange), .held)

    XCTAssertEqual(icons.appliedState(of: 1), state("star"))
    XCTAssertEqual(icons.heldState(of: 1), state("flame", .orange))

    let shown = presenter.shows.count

    now += MenuBarIcons.budget.refill - 0.5
    timer.fire()

    XCTAssertEqual(presenter.shows.count, shown, "applied before a turn came back")

    now += 0.5
    timer.fire()

    XCTAssertEqual(presenter.shows.count, shown + 1)
    XCTAssertEqual(icons.appliedState(of: 1), state("flame", .orange))
    XCTAssertNil(icons.heldState(of: 1))
  }

  /// Catches two runs of one source sharing one held state, which would lose one run's newest, and
  /// a refill that applies them out of the order they arrived in.
  func testTwoRunsFromOneSourceEachEndOnTheirOwnNewestState() throws {
    try set(1, "hammer")
    try set(2, "hammer")
    try exhaust(1, spent: 2)

    XCTAssertEqual(try set(2, "bolt"), .held)
    XCTAssertEqual(try set(1, "flame"), .held)
    XCTAssertEqual(try set(2, "leaf"), .held)

    now += MenuBarIcons.budget.refill * 2
    timer.fire()

    let tail = presenter.shows.suffix(2)

    XCTAssertEqual(tail.map(\.icon), [2, 1], "the older hold applied first")
    XCTAssertEqual(icons.appliedState(of: 2), state("leaf"))
    XCTAssertEqual(icons.appliedState(of: 1), state("flame"))
  }

  /// Catches a change to a held icon that jumps the queue, or loses the icon's place by taking a
  /// new one. A merge keeps the order the first hold made.
  func testAMergeIntoAHeldStateKeepsTheIconsPlaceInTheOrder() throws {
    try set(1, "hammer")
    try set(2, "hammer")
    try exhaust(1, spent: 2)

    try set(1, "flame")
    try set(2, "leaf")
    try set(1, "moon")

    now += MenuBarIcons.budget.refill * 2
    timer.fire()

    XCTAssertEqual(presenter.shows.suffix(2).map(\.icon), [1, 2])
    XCTAssertEqual(icons.appliedState(of: 1), state("moon"))
  }

  /// Catches a source that is out of turns holding up another source, which has its own bucket.
  func testASourceOutOfTurnsNeverKeepsAnotherSourcesIconWaiting() throws {
    try set(1, "hammer", source: "a")
    try exhaust(1, source: "a")

    now += 5

    try set(2, "hammer", source: "b")
    try exhaust(2, source: "b")

    try set(2, "star", source: "b")
    try set(1, "star", source: "a")

    now += 5.5
    timer.fire()

    XCTAssertEqual(icons.appliedState(of: 1), state("star"), "source a had a turn back")
    XCTAssertNotEqual(icons.appliedState(of: 2), state("star"), "source b had none yet")
    XCTAssertEqual(icons.heldState(of: 2), state("star"))

    now += 5
    timer.fire()

    XCTAssertEqual(icons.appliedState(of: 2), state("star"))
  }

  /// Catches a remove-and-put-up loop that gets around the bound. After the burst, each refill
  /// shows at most one put-up, and a removal in between spends nothing.
  func testAPutUpRemovePutUpBurstShowsAtMostOnePutUpPerRefill() throws {
    for _ in 0..<(MenuBarIcons.budget.turns + 4) {
      try set(1, "hammer")
      icons.remove(icon: 1)
    }

    let shown = presenter.shows.count

    XCTAssertEqual(shown, MenuBarIcons.budget.turns)

    try set(1, "star")

    XCTAssertEqual(icons.appliedState(of: 1), nil)
    XCTAssertEqual(icons.heldState(of: 1), state("star"))

    now += MenuBarIcons.budget.refill
    timer.fire()

    XCTAssertEqual(presenter.shows.count, shown + 1)
  }

  /// Catches a new run from a source that has already spent its turns getting a fresh bucket.
  func testANewRunFromTheSameSourceDrawsOnTheSameBucket() throws {
    try set(1, "hammer")
    try exhaust(1)
    icons.remove(icon: 1)

    XCTAssertEqual(try set(2, "bolt"), .held)
  }

  /// Catches a bucket table that keeps a source after its turns have all come back.
  func testASourceWithAFullBucketLeavesNoState() throws {
    try set(1, "hammer")

    XCTAssertEqual(icons.budgetedSourceCount, 1)

    now += MenuBarIcons.budget.refill

    XCTAssertEqual(icons.budgetedSourceCount, 0)
  }

  // MARK: Removal

  /// Catches a removal that waits for a turn, one that spends one, and one that leaves a held
  /// put-up to show later.
  func testARemovalIsImmediateSpendsNothingAndCancelsAHeldPutUp() throws {
    try set(1, "hammer")
    try exhaust(1)
    try set(2, "bolt")

    XCTAssertEqual(icons.remove(icon: 1), .removed)
    XCTAssertEqual(icons.remove(icon: 2), .removed)
    XCTAssertEqual(icons.remove(icon: 2), MenuBarIcons.Outcome.none)
    XCTAssertEqual(icons.iconCount, 0)
    XCTAssertEqual(presenter.events.last, .remove(1))
    XCTAssertFalse(presenter.events.contains(.remove(2)), "a held put-up was never shown")

    let shown = presenter.shows.count

    now += 100
    timer.fire()

    XCTAssertEqual(presenter.shows.count, shown, "a cancelled put-up showed")
    XCTAssertNil(timer.pending, "a timer is left waiting for nothing")
  }

  /// Catches a held state that survives the end of the run's authority and shows later. The host
  /// takes the icon down through the same removal.
  func testEndingAnIconDropsItsHeldStateAndFreesItsSlot() throws {
    try set(1, "hammer")
    try exhaust(1)
    try set(1, "star")

    XCTAssertNotNil(icons.heldState(of: 1))

    icons.remove(icon: 1)

    now += 100
    timer.fire()

    XCTAssertFalse(icons.hasIcon(1))
    XCTAssertEqual(presenter.events.last, .remove(1))
  }

  /// Catches the hide report not reaching whoever posts the status line.
  func testAHiddenIconIsReportedWithItsNumber() throws {
    var hidden: [UInt64] = []

    icons.onHidden = { hidden.append($0) }

    try set(7, "hammer")
    presenter.onHidden?(7)

    XCTAssertEqual(hidden, [7])
  }
}
