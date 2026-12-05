import AppKit
import AppletKit
import PaneModel
import ScriptHost
import ScriptWire
import StatusKit
import XCTest

@testable import WindowKit

/// The window layer's opening and selecting calls against a program's budget, through the real
/// window set and fake applets. They prove what each call spends and refuses. They cannot prove the
/// keyboard, since a package test cannot make a window key.
@MainActor
final class ProgramOpeningBudgetTests: XCTestCase {
  private let program = ProgramBudgetSource(
    key: "session:1:1:1", name: "Terminal session in Pane 1", window: nil, pane: nil)

  private func makeFixture() -> ScriptingFixture {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func drain(
    _ fixture: ScriptingFixture, _ kind: ProgramBudgetKind, turns: Int = 6
  ) {
    for _ in 0..<turns { fixture.windows.programBudgets.spend(kind, for: program.key) }
  }

  /// Proves a call spent exactly one turn of its kind. Five more spends leave none, and the other
  /// kinds are whole.
  private func assertOneTurnSpent(
    _ fixture: ScriptingFixture, _ kind: ProgramBudgetKind, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    drain(fixture, kind, turns: 5)

    let budgets = fixture.windows.programBudgets

    XCTAssertFalse(budgets.canSpend(kind, for: program.key), "\(kind)", file: file, line: line)

    for other in ProgramBudgetKind.allCases where other != kind {
      XCTAssertTrue(budgets.canSpend(other, for: program.key), "\(other)", file: file, line: line)
    }
  }

  private func assertRateLimited(
    _ kind: ProgramBudgetKind, file: StaticString = #filePath, line: UInt = #line,
    _ body: () async throws -> Any
  ) async {
    do {
      let value = try await body()
      XCTFail("the call succeeded with \(value)", file: file, line: line)
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .rateLimited, error.text, file: file, line: line)
      XCTAssertEqual(error.text, kind.refusalText, file: file, line: line)
    } catch {
      XCTFail("the call threw \(error)", file: file, line: line)
    }
  }

  private func twoDisplays() -> (audience: NSRect, display: PresenterDisplays) {
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)
    let audience = primary.offsetBy(dx: 1200, dy: 0)

    return (
      audience,
      PresenterDisplays(frames: [audience, primary], mirrored: false, separateSpaces: false)
    )
  }

  // MARK: Open

  /// Catches an open-pane that spends nothing, or a refused one that still splits. One open spends
  /// one Opening turn. With none left, the call is refused as `rate-limited` and the tree is as it
  /// was.
  func testOpenPaneSpendsOneOpeningTurnAndIsRefusedWithNoneLeft() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    _ = try await fixture.scripting.openPane(
      kind: "terminal", beside: fixture.target(pane), axis: nil, directory: nil,
      access: .remoteControlled, caller: fixture.caller, budget: program, stillAllowed: {},
      windowOpened: { _ in })

    XCTAssertEqual(controller.paneIDs.count, 2)

    assertOneTurnSpent(fixture, .opening)

    let before = controller.paneArea.tree

    await assertRateLimited(.opening) {
      try await fixture.scripting.openPane(
        kind: "terminal", beside: fixture.target(pane), axis: nil, directory: nil,
        access: .remoteControlled, caller: fixture.caller, budget: self.program, stillAllowed: {},
        windowOpened: { _ in })
    }

    XCTAssertEqual(controller.paneArea.tree, before)
  }

  /// Catches an open-pane refusal that spends. A bad kind and a missing directory fail before the
  /// gate, so every turn stays whole.
  func testAnOpenPaneThatFailsBeforeTheGateSpendsNothing() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()

    do {
      _ = try await fixture.scripting.openPane(
        kind: "no-such-kind", beside: fixture.target(pane), axis: nil, directory: nil,
        access: .remoteControlled, caller: fixture.caller, budget: program, stillAllowed: {},
        windowOpened: { _ in })
      XCTFail("an unknown kind opened")
    } catch is ScriptCallError {
    }

    XCTAssertEqual(fixture.windows.programBudgets.sourceCount, 0)
  }

  /// Catches an open-window that builds applets or a window with no turn. It spends one Opening
  /// turn when it opens. Without one it is refused, builds nothing, and opens no window.
  func testOpenWindowSpendsOneOpeningTurnAndPastItBuildsNothing() async throws {
    let fixture = makeFixture()
    let (_, _) = try fixture.openWindow()
    let displays = twoDisplays()
    let layout = #"{"open":"terminal","control":"remote-controlled"}"#

    fixture.windows.presenterDisplays = { displays.display }
    drain(fixture, .opening)

    let made = fixture.made.count

    await assertRateLimited(.opening) {
      try await fixture.scripting.openWindow(
        layout: layout, caller: fixture.caller, powers: { [] }, budget: self.program,
        stillAllowed: {})
    }

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(fixture.made.count, made, "a refused window built an applet")

    fixture.windows.programBudgets.end(source: program.key)

    _ = try await fixture.scripting.openWindow(
      layout: layout, caller: fixture.caller, powers: { [] }, budget: program, stillAllowed: {})

    XCTAssertEqual(fixture.windows.controllers.count, 2)

    assertOneTurnSpent(fixture, .opening)
  }

  // MARK: Place and zoom

  /// Catches a place-window loop that pulls the window back each time the user moves it. A call
  /// that moves the window spends an Opening turn. A call that finds it already there spends
  /// nothing. With no turn, a window that needs to move stays where it is.
  func testPlaceWindowSpendsOnlyWhenTheWindowMoves() async throws {
    let fixture = makeFixture()
    let (source, _) = try fixture.openWindow()
    let window = try XCTUnwrap(source.window)
    let displays = twoDisplays()

    fixture.windows.presenterDisplays = { displays.display }
    drain(fixture, .opening)

    let before = window.frame

    await assertRateLimited(.opening) {
      try await fixture.scripting.placeWindow(
        caller: fixture.caller, budget: self.program, stillAllowed: {})
    }

    XCTAssertEqual(window.frame, before, "a refused place moved the window")

    fixture.windows.programBudgets.end(source: program.key)

    _ = try await fixture.scripting.placeWindow(
      caller: fixture.caller, budget: program, stillAllowed: {})

    XCTAssertEqual(window.frame, displays.audience)

    for _ in 0..<4 {
      _ = try await fixture.scripting.placeWindow(
        caller: fixture.caller, budget: program, stillAllowed: {})
    }

    assertOneTurnSpent(fixture, .opening)
  }

  /// Catches a turn lost to a placement that moved nothing. The window is in full screen, and the
  /// transition out fails with the window still in full screen. Nothing moved, so the turn comes
  /// back and every budget is whole.
  func testAPlacementWhoseFirstTransitionLeavesTheWindowWhereItWasSpendsNothing() async throws {
    let fixture = makeFixture()
    let (source, _) = try fixture.openWindow()
    _ = try XCTUnwrap(source.window)
    let displays = twoDisplays()

    fixture.windows.presenterDisplays = { displays.display }
    fixture.scripting.isInFullScreen = { _ in true }

    fixture.scripting.togglePresenterFullScreen = { _, _ in
      throw ScriptCallError.refused("the transition did not settle")
    }

    do {
      _ = try await fixture.scripting.placeWindow(
        caller: fixture.caller, budget: program, stillAllowed: {})
      XCTFail("the placement succeeded")
    } catch {
    }

    XCTAssertEqual(
      fixture.windows.programBudgets.sourceCount, 0, "a placement that moved nothing spent a turn")
  }

  /// Catches a zoom that hides the user's panes with no turn, or one that spends when it changes
  /// nothing. A zoom that changes the window spends a Selection turn. A refused one leaves the
  /// panes shown, and a zoom of what is already zoomed spends nothing.
  func testZoomSpendsASelectionTurnOnlyWhenItChangesWhatIsShown() async throws {
    let fixture = makeFixture()
    let (controller, source) = try fixture.openWindow()
    let opened = try record(
      try await fixture.openPane(
        kind: "terminal", beside: source, axis: nil, directory: nil, access: .remoteControlled))
    let pane = try XCTUnwrap(fixture.pane(of: opened["pane-id"]))
    let target = fixture.target(ScriptPaneReference(window: source.window, pane: pane.rawValue))

    drain(fixture, .selection)

    XCTAssertThrowsError(
      try fixture.scripting.setPaneZoom(
        true, target: target, caller: fixture.caller, budget: program)
    ) {
      XCTAssertEqual(($0 as? ScriptCallError)?.kind, .rateLimited)
    }

    XCTAssertNil(controller.paneArea.zoom, "a refused zoom hid the user's panes")

    fixture.windows.programBudgets.end(source: program.key)

    _ = try fixture.scripting.setPaneZoom(
      true, target: target, caller: fixture.caller, budget: program)

    XCTAssertNotNil(controller.paneArea.zoom)

    let again = try fixture.scripting.setPaneZoom(
      true, target: target, caller: fixture.caller, budget: program)

    XCTAssertEqual(try record(again)["outcome"], .string("already-zoomed"))

    assertOneTurnSpent(fixture, .selection)
  }

  private func record(_ value: ScriptValue) throws -> [String: ScriptValue] {
    guard case .record(let fields) = value else {
      throw ScriptCallError.failed("not a record: \(value)")
    }

    return fields
  }
}
