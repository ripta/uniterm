import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import Preferences
import ScriptHost
import StatusKit
import XCTest

@testable import WindowKit

/// The app-wide gate a program's moves pass through, against real windows. The clock is the test's.
@MainActor
final class ProgramBudgetWindowTests: XCTestCase {
  private let testDefaults = TestDefaults(prefix: "uniterm-program-budget-test")
  private var windows: WindowSet!
  private var clock = LineClockBox(1_000)

  override func setUp() async throws {
    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          directories: .testing(), makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      })

    windows.programBudgets.clock = { [clock] in clock.now }
  }

  override func tearDown() async throws {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    windows = nil
  }

  private func history(_ controller: MainWindowController) -> [String] {
    controller.statusCenter.history.map(\.text)
  }

  private func source(
    _ key: String, window: UInt64? = nil, name: String = "deploy"
  ) -> ProgramBudgetSource {
    ProgramBudgetSource(key: key, name: name, window: window, pane: 1)
  }

  private func spendAll(_ source: ProgramBudgetSource, kind: ProgramBudgetKind = .keyboard) throws {
    for _ in 0..<6 { XCTAssertTrue(try windows.takeTurn(kind, for: source) { true }) }
  }

  /// Catches a refusal that tells the user nothing, and one that tells them on every call. The
  /// first refusal of a stretch posts one line in the window where the program acts, from uniterm.
  /// A second refusal in the same stretch posts nothing, and a refusal after the budget is whole
  /// again posts a new line.
  func testTheFirstRefusalOfAStretchPostsOneLineInTheProgramsWindow() throws {
    let first = try windows.open()
    let second = try windows.open()
    let program = source("session:1:1:1", window: first.scriptWindowID)

    XCTAssertEqual(windows.activeController === second, true, "the program's window is not active")

    try spendAll(program)

    for _ in 0..<4 {
      XCTAssertThrowsError(try windows.takeTurn(.keyboard, for: program) { true }) {
        let error = $0 as? AppletCommandError

        XCTAssertEqual(error?.code, .rateLimited)
        XCTAssertEqual(error?.message, ProgramBudgetKind.keyboard.refusalText)
      }
    }

    XCTAssertEqual(history(first), [program.limitLine(for: .keyboard)])
    XCTAssertEqual(history(second), [])

    clock.now += 60
    try spendAll(program)

    XCTAssertThrowsError(try windows.takeTurn(.keyboard, for: program) { true })
    XCTAssertEqual(history(first).count, 2, "a new stretch posts a new line")
  }

  /// Catches a note that spends a turn, one that posts on every call, one that posts for a source
  /// with nothing spent, and a query that posts. A refusal the applet carried out itself, such as a
  /// page that was kept from fullscreen, tells the user once for the stretch, and costs nothing.
  func testANotedRefusalPostsOncePerStretchAndSpendsNothing() throws {
    let controller = try windows.open()
    let program = source("session:1:1:2", window: controller.scriptWindowID)

    windows.noteRefusal(.opening, for: program)

    XCTAssertEqual(history(controller), [], "a source with every turn has nothing to be refused of")

    try spendAll(program, kind: .opening)

    XCTAssertEqual(windows.secondsUntilTurn(.opening, for: program), 10)
    XCTAssertEqual(history(controller), [], "asking how long to wait posts nothing")

    windows.noteRefusal(.opening, for: program)
    windows.noteRefusal(.opening, for: program)

    XCTAssertEqual(history(controller), [program.limitLine(for: .opening)])

    clock.now += 10

    XCTAssertNil(windows.secondsUntilTurn(.opening, for: program))

    windows.noteRefusal(.opening, for: program)

    XCTAssertTrue(
      try windows.takeTurn(.opening, for: program) { true },
      "the turn that came back was never spent by the note")
    XCTAssertEqual(windows.secondsUntilTurn(.opening, for: program), 10)

    XCTAssertEqual(windows.secondsUntilTurn(.opening, for: nil), .infinity)
  }

  /// Catches the app's fold of repeated refusal lines hiding a second program. Two programs refused
  /// within the fold's interval each get a line that names them.
  func testASecondProgramsFirstRefusalIsNeverHidden() throws {
    let controller = try windows.open()
    let one = source("session:1:1:1", name: "alpha")
    let two = source("session:2:2:2", name: "beta")

    try spendAll(one)
    try spendAll(two)

    XCTAssertThrowsError(try windows.takeTurn(.keyboard, for: one) { true })
    XCTAssertThrowsError(try windows.takeTurn(.keyboard, for: two) { true })

    let lines = history(controller)

    XCTAssertEqual(lines.count, 2)
    XCTAssertTrue(lines[0].hasPrefix("alpha is out"), lines[0])
    XCTAssertTrue(lines[1].hasPrefix("beta is out"), lines[1])
  }

  /// Catches a move that runs when refused, a spend for a move that did not happen, and a program
  /// caller with no source that passes. A command with no source is an internal error, and its move
  /// never runs.
  func testTheGateRunsTheMoveOnlyWithinBudgetAndSpendsOnlyWhenItHappened() throws {
    _ = try windows.open()

    let program = source("session:3:3:3")

    for _ in 0..<20 { XCTAssertFalse(try windows.takeTurn(.selection, for: program) { false }) }

    XCTAssertEqual(windows.programBudgets.sourceCount, 0)

    try spendAll(program, kind: .selection)

    var ran = false

    XCTAssertThrowsError(
      try windows.takeTurn(.selection, for: program) {
        ran = true
        return true
      })
    XCTAssertFalse(ran)

    XCTAssertTrue(try windows.takeTurn(.keyboard, for: program) { true }, "another kind is whole")

    XCTAssertThrowsError(try windows.takeTurn(.keyboard, for: nil) { true }) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .failed)
      XCTAssertEqual(($0 as? AppletCommandError)?.message, ProgramBudgetKind.noSourceText)
    }
  }

  /// Catches a session's budget that outlives the session. Ending the source drops it, so the
  /// session's key never refills a budget another session would find.
  func testEndingASessionSourceDropsItsBudget() throws {
    let controller = try windows.open()
    let program = source("session:4:4:4", window: controller.scriptWindowID)

    try spendAll(program)

    windows.endScriptSource(window: controller.scriptWindowID, key: program.key)

    XCTAssertEqual(windows.programBudgets.sourceCount, 0)
    XCTAssertTrue(try windows.takeTurn(.keyboard, for: program) { true })
  }

  // MARK: Check, spend, and pay

  /// Catches a check that spends, and a refusal that posts on every call. The check alone refuses a
  /// source with no turn, posts one line for the stretch, and never takes a turn from one that has
  /// some.
  func testTheCheckAloneNeverSpendsAndPostsOneLinePerStretch() throws {
    let controller = try windows.open()
    let program = source("session:5:5:5", window: controller.scriptWindowID)

    for _ in 0..<20 { try windows.refuseIfSpent(.opening, for: program) }

    XCTAssertEqual(windows.programBudgets.sourceCount, 0, "a check spent a turn")

    try spendAll(program, kind: .opening)

    for _ in 0..<3 {
      XCTAssertThrowsError(try windows.refuseIfSpent(.opening, for: program)) {
        XCTAssertEqual(($0 as? ScriptCallError)?.kind, .rateLimited)
        XCTAssertEqual(($0 as? ScriptCallError)?.text, ProgramBudgetKind.opening.refusalText)
      }
    }

    XCTAssertEqual(history(controller), [program.limitLine(for: .opening)])
  }

  /// Catches a spend that charges for a move that threw or made nothing, and one that runs the move
  /// with no turn. The move's own error passes through and costs nothing. A move that made nothing
  /// costs nothing. A move that made something costs one turn.
  func testTheThrowingSpendChargesOnlyForAMoveThatMadeSomething() throws {
    _ = try windows.open()

    let program = source("session:6:6:6")

    struct Boom: Error {}

    XCTAssertThrowsError(
      try windows.spend(.opening, for: program) { () throws -> Int? in throw Boom() }
    ) { XCTAssertTrue($0 is Boom) }

    XCTAssertNil(try windows.spend(.opening, for: program) { () throws -> Int? in nil })
    XCTAssertEqual(windows.programBudgets.sourceCount, 0)

    XCTAssertEqual(try windows.spend(.opening, for: program) { () throws -> Int? in 7 }, 7)

    for _ in 0..<5 { windows.programBudgets.spend(.opening, for: program.key) }

    var ran = false

    XCTAssertThrowsError(
      try windows.spend(.opening, for: program) { () throws -> Int? in
        ran = true
        return 1
      })
    XCTAssertFalse(ran, "a move ran with no turn left")
  }

  /// Catches a payment that spends twice or not at all. Paying takes exactly one turn and answers
  /// the proof that the later step carries. With no turn it refuses and posts.
  func testPayingATurnSpendsOnceAndRefusesWithNoneLeft() throws {
    _ = try windows.open()

    let program = source("session:7:7:7")
    let paid = try windows.payTurn(.opening, for: program)

    XCTAssertEqual(paid.kind, .opening)
    XCTAssertEqual(paid.source, program)

    for _ in 0..<4 { _ = try windows.payTurn(.opening, for: program) }

    _ = try windows.payTurn(.opening, for: program)

    XCTAssertThrowsError(try windows.payTurn(.opening, for: program)) {
      XCTAssertEqual(($0 as? ScriptCallError)?.kind, .rateLimited)
    }
  }

  /// Catches a budget kept per window, which would give a source fresh turns in each window it
  /// acts in. The same source in two windows spends from one budget of each kind.
  func testASourceActingInTwoWindowsSpendsOneBudgetForEachKind() throws {
    let first = try windows.open()
    let second = try windows.open()
    let inFirst = source("session:8:8:8", window: first.scriptWindowID)
    let inSecond = source("session:8:8:8", window: second.scriptWindowID)

    for _ in 0..<3 { _ = try windows.payTurn(.opening, for: inFirst) }
    for _ in 0..<3 { _ = try windows.payTurn(.opening, for: inSecond) }

    XCTAssertThrowsError(try windows.payTurn(.opening, for: inFirst))
    XCTAssertThrowsError(try windows.payTurn(.opening, for: inSecond))

    XCTAssertNoThrow(try windows.payTurn(.questions, for: inFirst), "another kind is whole")
    XCTAssertNoThrow(try windows.payTurn(.selection, for: inSecond), "another kind is whole")
  }
}
