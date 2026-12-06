import AppKit
import AppletKit
import BrowserTestSupport
import StatusKit
import XCTest

@testable import BrowserApplet

/// The browser's opening, selecting, and loading commands against the program's budget. Each
/// command spends the kind of its one main effect, and only when that effect happens. The tests
/// cannot prove a real user's focus feel. They prove the gate's counts with a clock the test owns.
@MainActor
final class BrowserBudgetTests: XCTestCase {
  private static let program = ProgramBudgetSource(
    key: "session:1:2:3", name: "Terminal session in Pane 1", window: 1, pane: 1)

  private let powers: Set<AppletCommandPermission> = [.browserNavigation]

  private final class Elsewhere: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  private func make() async throws -> (BrowserHarness, ControllerDriver) {
    let harness = try await BrowserHarness.make(hosting: .window)

    addTeardownBlock { @MainActor in harness.stop() }

    let clock = 1_000.0

    harness.host.recording.budgets.clock = { clock }

    let driver = ControllerDriver(harness)

    driver.powers = powers
    driver.budget = Self.program

    return (harness, driver)
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  private func takeKeyboardAway(_ harness: BrowserHarness) throws {
    let elsewhere = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    harness.applet.content.addSubview(elsewhere)

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(elsewhere))
  }

  private func url(_ harness: BrowserHarness, _ path: String) -> JSONValue {
    .string(harness.server.url(path).absoluteString)
  }

  /// Catches an open that also spends the keyboard turn its own focus moves would take, or one
  /// that is not bounded at all. Six opens go through. The seventh is refused at once as
  /// `rate-limited` and builds no tab. Every Keyboard turn is still whole after the opens.
  func testAnOpenSpendsOneOpeningTurnAndNoKeyboardTurn() async throws {
    let (harness, driver) = try await make()

    for index in 0..<6 {
      XCTAssertNil(
        refusal(driver.send("open", ["url": url(harness, "/a\(index)")])), "open \(index)")
    }

    let count = harness.applet.tabCount
    let error = try XCTUnwrap(refusal(driver.send("open", ["url": url(harness, "/late")])))

    XCTAssertEqual(error.code, .rateLimited)
    XCTAssertEqual(error.message, ProgramBudgetKind.opening.refusalText)
    XCTAssertEqual(harness.applet.tabCount, count, "a refused open built a tab")
    XCTAssertEqual(harness.count("GET", "/late"), 0)

    let budgets = harness.host.recording.budgets

    XCTAssertTrue(budgets.canSpend(.keyboard, for: Self.program.key))
    XCTAssertTrue(budgets.canSpend(.selection, for: Self.program.key))
    XCTAssertFalse(budgets.canSpend(.opening, for: Self.program.key))
  }

  /// Catches a select that spends when it moves nothing, or one that is not bounded. A change of
  /// the selection spends a Selection turn. Selecting the tab already shown spends nothing, so it
  /// is never refused. Opening is a kind of its own, so spent opens never refuse a select.
  func testSelectingATabSpendsSelectionOnlyWhenTheSelectionChanges() async throws {
    let (harness, driver) = try await make()
    let (first, _) = try driver.open("/a")
    let (second, _) = try driver.open("/b")

    for index in 0..<6 {
      let target = index.isMultiple(of: 2) ? first : second

      XCTAssertNil(refusal(driver.send("select", on: target)), "select \(index)")
    }

    let shown = harness.applet.selectedTabIndex
    let error = try XCTUnwrap(refusal(driver.send("select", on: shown == 0 ? second : first)))

    XCTAssertEqual(error.code, .rateLimited)
    XCTAssertEqual(error.message, ProgramBudgetKind.selection.refusalText)
    XCTAssertEqual(harness.applet.selectedTabIndex, shown, "a refused select moved the selection")

    let current = shown == 0 ? first : second

    for _ in 0..<3 {
      XCTAssertNil(refusal(driver.send("select", on: current)), "the shown tab costs nothing")
    }
  }

  /// Catches a load that takes the keyboard without a turn. A load into the shown tab while
  /// another view holds the keyboard spends a Keyboard turn. Past the sixth it is refused and the
  /// page never loads. A load into a tab that already holds the keyboard spends nothing.
  func testANavigateThatTakesTheKeyboardSpendsKeyboardAndOnlyThen() async throws {
    let (harness, driver) = try await make()
    let (tab, owned) = try driver.open("/start")

    await harness.host.until("the first page loads") { !owned.isLoading }

    for index in 0..<6 {
      try takeKeyboardAway(harness)

      XCTAssertNil(
        refusal(driver.send("navigate", ["url": url(harness, "/n\(index)")], on: tab)),
        "navigate \(index)")
      XCTAssertTrue(harness.window?.firstResponder === owned.webView)

      await harness.host.until("page \(index) loads") { !owned.isLoading }
    }

    try takeKeyboardAway(harness)

    let held = try XCTUnwrap(harness.window).firstResponder
    let error = try XCTUnwrap(
      refusal(driver.send("navigate", ["url": url(harness, "/refused")], on: tab)))

    XCTAssertEqual(error.code, .rateLimited)
    XCTAssertEqual(error.message, ProgramBudgetKind.keyboard.refusalText)
    XCTAssertTrue(harness.window?.firstResponder === held, "the keyboard did not move")
    XCTAssertEqual(harness.count("GET", "/refused"), 0, "a refused navigate loaded the page")

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(owned.webView))

    for index in 0..<3 {
      XCTAssertNil(
        refusal(driver.send("navigate", ["url": url(harness, "/free\(index)")], on: tab)),
        "a tab that holds the keyboard spends nothing")

      await harness.host.until("free page \(index) loads") { !owned.isLoading }
    }
  }
}
