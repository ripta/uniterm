import ControllerPackage
import XCTest

@testable import ScriptHost

/// The timers and turns the icons ask for, which a test fires by hand so none waits on a clock.
@MainActor
final class TimerList {
  struct Entry {
    let seconds: TimeInterval
    let fire: @MainActor () -> Void
    var cancelled = false
  }

  private(set) var entries: [Entry] = []

  var live: [Entry] { entries.filter { !$0.cancelled } }

  func schedule(_ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
    let index = entries.count

    entries.append(Entry(seconds: seconds, fire: fire))

    return { [weak self] in self?.entries[index].cancelled = true }
  }

  /// Fires the live timer that waits the least, and marks it spent.
  func fireNext() {
    guard
      let index = entries.indices.filter({ !entries[$0].cancelled }).min(by: {
        entries[$0].seconds < entries[$1].seconds
      })
    else { return }

    entries[index].cancelled = true
    entries[index].fire()
  }
}

/// The drop-down's layout and the stop dim as the icons keep them: when a layout reaches the
/// presenter, what a script's removal leaves, and how the dim is bounded. The presenter is a
/// recorder, so these prove what the icons ask for and not how a drop-down looks.
@MainActor
final class MenuBarMenuIconsTests: XCTestCase {
  private var presenter = RecordingMenuBar()
  private var timers = TimerList()
  private var turns: [@MainActor () -> Void] = []
  private var now: TimeInterval = 1000
  private var icons: MenuBarIcons!

  override func setUp() async throws {
    presenter = RecordingMenuBar()
    timers = TimerList()
    turns = []
    now = 1000

    icons = MenuBarIcons(
      presenter: presenter, clock: { [unowned self] in now },
      timer: { [unowned self] in timers.schedule($0, $1) },
      nextTurn: { [unowned self] in turns.append($0) })
  }

  private let hammer = MenuBarIconState(symbol: "hammer", tint: nil)

  private func put(_ id: UInt64, source: String = "a") throws {
    _ = try icons.set(icon: id, source: source, state: hammer, label: "Run \(id)")
  }

  private func runTurns() {
    let waiting = turns

    turns = []

    for turn in waiting { turn() }
  }

  private func rows(_ text: String) -> [MenuBarRow] { [.status(text)] }

  private var menus: [(UInt64, [MenuBarRow])] {
    presenter.events.compactMap {
      if case .setMenu(let icon, let rows) = $0 { return (icon, rows) }

      return nil
    }
  }

  private var stoppedCalls: [Bool] {
    presenter.events.compactMap {
      if case .setStopped(_, let stopped, _) = $0 { return stopped }

      return nil
    }
  }

  // MARK: The layout

  /// Catches a tight loop of layouts that reaches the presenter each time, which would stall the
  /// main thread. A hundred calls make no presenter call until the run-loop turn comes, and then
  /// exactly one, with the newest rows.
  func testAHundredLayoutsApplyOnceInTheNextTurnWithTheNewestRows() throws {
    try put(1)

    for count in 0..<100 { icons.setMenu(run: 1, rows: rows("tick \(count)")) }

    XCTAssertEqual(menus.count, 0)
    XCTAssertEqual(turns.count, 1, "one apply is queued, however many layouts came")

    runTurns()

    XCTAssertEqual(menus.count, 1)
    XCTAssertEqual(menus.first?.1, rows("tick 99"))

    icons.setMenu(run: 1, rows: rows("next"))
    runTurns()

    XCTAssertEqual(menus.count, 2, "a later layout applies in a later turn")
  }

  /// Catches a layout that spends the source's turns. Fifty layouts leave the bucket full, so the
  /// next icon change still shows at once.
  func testLayoutsSpendNoTurnsFromTheBucket() throws {
    try put(1)

    for count in 0..<50 {
      icons.setMenu(run: 1, rows: rows("n\(count)"))
      runTurns()
    }

    XCTAssertEqual(icons.budgetedSourceCount, 1, "only the put-up spent a turn")
    XCTAssertEqual(
      try icons.set(
        icon: 1, source: "a", state: MenuBarIconState(symbol: "bolt", tint: nil), label: "Run 1"),
      .shown)
  }

  /// Catches a script's removal that throws away the drop-down. The layout belongs to the run, so
  /// the next icon shows the same rows, and only the end of the run's authority drops it.
  func testAScriptsRemovalKeepsTheLayoutAndTheEndOfTheRunDropsIt() throws {
    try put(1)
    icons.setMenu(run: 1, rows: rows("kept"))
    runTurns()

    icons.remove(icon: 1)

    XCTAssertEqual(icons.layout(of: 1), rows("kept"))

    presenter.events = []
    try put(1)

    XCTAssertEqual(menus.map(\.1), [rows("kept")], "the new icon is given the run's drop-down")

    icons.end(run: 1)

    XCTAssertNil(icons.layout(of: 1))

    presenter.events = []
    try put(1)

    XCTAssertEqual(menus.count, 0)
  }

  /// Catches a layout set before any icon that is lost. It shows when the icon goes up, including
  /// an icon that was held and goes up at the refill.
  func testALayoutSetBeforeTheIconShowsWhenTheIconGoesUp() throws {
    icons.setMenu(run: 1, rows: rows("early"))
    runTurns()

    XCTAssertEqual(menus.count, 0, "no icon, so no drop-down to give it")

    try put(1)

    XCTAssertEqual(menus.map(\.1), [rows("early")])
  }

  /// Catches a pending layout that lands after the run ended.
  func testALayoutPendingWhenTheRunEndsDoesNothing() throws {
    try put(1)
    icons.setMenu(run: 1, rows: rows("late"))
    icons.end(run: 1)
    runTurns()

    XCTAssertEqual(menus.count, 0)
  }

  // MARK: The stop dim

  /// Catches a dim that shows at the first sight of a stop, or one that spends turns. The stop must
  /// hold for the dwell, the presenter is told once, and the source's bucket is not touched.
  func testAStopDimsOnlyAfterTheDwellAndSpendsNoTurn() throws {
    try put(1)

    let spent = icons.budgetedSourceCount

    icons.noteStop(run: 1, stopped: true, hasTerminal: true)

    XCTAssertEqual(stoppedCalls, [], "the stop has not held yet")
    XCTAssertEqual(timers.live.map(\.seconds), [MenuBarIcons.stopDwell])

    now += MenuBarIcons.stopDwell
    timers.fireNext()

    XCTAssertEqual(stoppedCalls, [true])
    XCTAssertTrue(icons.isDimmed(1))
    XCTAssertEqual(icons.budgetedSourceCount, spent)
  }

  /// Catches a process that stops and continues itself dimming, or flipping more than once each
  /// interval. A stop that ends within the dwell never dims. A dim that has shown clears at the
  /// earliest at the flip bound.
  func testAFlickerNeverDimsAndTheDimFlipsAtMostOncePerInterval() throws {
    try put(1)

    icons.noteStop(run: 1, stopped: true, hasTerminal: true)
    now += MenuBarIcons.stopDwell / 2
    icons.noteStop(run: 1, stopped: false, hasTerminal: true)

    XCTAssertEqual(timers.live.count, 0, "the dim timer is cancelled with the stop")
    XCTAssertEqual(stoppedCalls, [])

    icons.noteStop(run: 1, stopped: true, hasTerminal: true)
    now += MenuBarIcons.stopDwell
    timers.fireNext()

    XCTAssertEqual(stoppedCalls, [true])

    now += 1
    icons.noteStop(run: 1, stopped: false, hasTerminal: true)

    XCTAssertEqual(stoppedCalls, [true], "a flip inside the interval waits")
    XCTAssertEqual(timers.live.map(\.seconds), [MenuBarIcons.dimFlipInterval - 1])

    now += MenuBarIcons.dimFlipInterval - 1
    timers.fireNext()

    XCTAssertEqual(stoppedCalls, [true, false])
  }

  /// Catches a held state that undoes the dim when it applies. A stop that shows, then a change
  /// past the budget that drains later, leaves the dim as it was, and no new call undims it.
  func testAHeldStateThatAppliesWhileStoppedKeepsTheDim() throws {
    try put(1)
    icons.noteStop(run: 1, stopped: true, hasTerminal: false)
    now += MenuBarIcons.stopDwell
    timers.fireNext()

    for turn in 0..<MenuBarIcons.budget.turns {
      _ = try icons.set(
        icon: 1, source: "a",
        state: MenuBarIconState(symbol: turn % 2 == 0 ? "bolt" : "star", tint: .red),
        label: "Run 1")
    }

    XCTAssertNotNil(icons.heldState(of: 1))

    now += MenuBarIcons.budget.refill * Double(MenuBarIcons.budget.turns)
    icons.drain()

    XCTAssertNil(icons.heldState(of: 1))
    XCTAssertTrue(icons.isDimmed(1))
    XCTAssertEqual(stoppedCalls, [true], "nothing undid the dim")
  }

  /// Catches an icon put up while the run is stopped that shows undimmed, or a stop of a run with
  /// no icon that leaves state behind. A new icon is given the dim along with its symbol.
  func testAnIconThatGoesUpWhileDimmedIsGivenTheDim() throws {
    try put(1)
    icons.noteStop(run: 1, stopped: true, hasTerminal: true)
    now += MenuBarIcons.stopDwell
    timers.fireNext()
    icons.remove(icon: 1)

    presenter.events = []
    try put(1)

    XCTAssertEqual(presenter.events.last, .setStopped(1, true, true))

    icons.noteStop(run: 99, stopped: true, hasTerminal: true)

    XCTAssertEqual(timers.live.count, 0, "a run with no icon and no layout is not tracked")
  }

  /// Catches the end of a run leaving a dim timer that fires later.
  func testTheEndOfARunCancelsItsDimTimer() throws {
    try put(1)
    icons.noteStop(run: 1, stopped: true, hasTerminal: true)

    XCTAssertEqual(timers.live.count, 1)

    icons.end(run: 1)

    XCTAssertEqual(timers.live.count, 0)
  }

  /// Catches a long name that widens the drop-down, and a bound that cuts what must stay. An
  /// ordinary reverse-DNS ID is drawn whole. A long script name and a very long ID are cut in the
  /// middle. The kind word and the PID always stay, and the full text keeps everything.
  func testTheDrawnNameBoundsTheNameAndOnlyAVeryLongIDAndKeepsTheKindAndPID() {
    let ordinary = ControllerNameParts(
      name: "Build Watcher", kind: "declared file", id: "dev.example.watcher", pid: 4242)

    XCTAssertEqual(ordinary.drawn, ordinary.full)
    XCTAssertEqual(ordinary.drawn, "Build Watcher, declared file dev.example.watcher (PID 4242)")

    let longName = ControllerNameParts(
      name: String(repeating: "n", count: 200), kind: "declared file", id: "dev.example.watcher",
      pid: 7)

    XCTAssertTrue(longName.drawn.contains("\u{2026}"))
    XCTAssertTrue(longName.drawn.hasSuffix(", declared file dev.example.watcher (PID 7)"))
    XCTAssertEqual(
      longName.drawn.unicodeScalars.count,
      ControllerNameParts.maxNameScalars + ", declared file dev.example.watcher (PID 7)".count)
    XCTAssertTrue(longName.full.hasPrefix(String(repeating: "n", count: 200)))

    let id = String(repeating: "a", count: 40) + String(repeating: "z", count: 100)
    let longID = ControllerNameParts(name: "W", kind: "external declared file", id: id, pid: 9)
    let shown = longID.drawn

    XCTAssertTrue(shown.hasPrefix("W, external declared file aaaa"), shown)
    XCTAssertTrue(shown.contains("\u{2026}"), shown)
    XCTAssertTrue(shown.hasSuffix("zzzz (PID 9)"), shown)
    XCTAssertEqual(
      shown.unicodeScalars.count,
      "W, external declared file ".count + ControllerNameParts.maxIDScalars + " (PID 9)".count)
    XCTAssertTrue(longID.full.contains(id))

    let worst = ControllerNameParts(
      name: String(repeating: "n", count: 500), kind: "external declared file",
      id: String(repeating: "i", count: 500), pid: Int32.max)

    XCTAssertLessThanOrEqual(worst.drawn.unicodeScalars.count, 120)
    XCTAssertTrue(worst.drawn.hasSuffix(" (PID \(Int32.max))"))
  }
}
