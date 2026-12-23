import XCTest

/// Drives the launched app with a real zsh, and reads the command stripes beside its terminal as
/// VoiceOver does. Each test proves what only the app can: that a real shell's marks reach the
/// stripes on screen, and follow them as the view moves.
///
/// It cannot prove what a stripe looks like, which the package tests read from a screenshot and a
/// person judges. The tests type no apostrophes, as `TerminalUITests` explains.
@MainActor
final class CommandMarksUITests: UnitermUITestCase {
  /// Catches a stripe that is missing, or that says the wrong command, code, or duration, for a
  /// command that succeeded, failed, or still runs. It also catches a stripe drawn over the grid.
  func testEachCommandHasAStripeThatSaysHowItWent() throws {
    let (app, window, terminal) = try launchShell()

    run("true", in: app)
    run("sh -c \"sleep 3; exit 7\"", in: app)
    app.typeText("read x\n")

    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("true, exit code 0, ran ") },
      "no stripe for a success. \(labels(in: window))")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.contains("exit code 7, ran 3.") },
      "no stripe for a failure. \(labels(in: window))")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("read x, running for ") },
      "no stripe for a running command. \(labels(in: window))")
    XCTAssertEqual(
      stripes(in: window).count, 3, "the idle prompt has a stripe: \(labels(in: window))")

    for stripe in stripes(in: window).allElementsBoundByIndex {
      XCTAssertLessThanOrEqual(stripe.frame.maxX, terminal.frame.minX + 0.5)
    }

    keepElementScreenshot(window, named: "command-stripes-light")
    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepElementScreenshot(window, named: "command-stripes-dark")

    app.typeText("\n")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("read x, exit code 0, ran ") },
      "the stripe did not change when its command ended. \(labels(in: window))")
  }

  /// Catches a stripe left where its command was: after the output scrolls it away, after the wheel
  /// brings it back, after a resize, after a text size change, and after `clear`. It also catches a
  /// command that ends while the view is scrolled away and keeps its running stripe.
  func testAStripeFollowsItsCommand() throws {
    let (app, window, terminal) = try launchShell()
    let first = "true, exit code 0"

    run("true", in: app)
    XCTAssertTrue(waitForStripe(in: window) { $0.hasPrefix(first) })

    run("seq 100", in: app)
    XCTAssertTrue(
      waitForNoStripe(in: window) { $0.hasPrefix(first) },
      "a stripe stayed after its command left the view. \(labels(in: window))")

    // The command runs until the test writes this file, so it cannot end before the view leaves it.
    let done = scratch + "-done"

    addTeardownBlock { try? FileManager.default.removeItem(atPath: done) }

    app.typeText("sh -c \"while [ ! -e ${UT_SCRATCH}-done ]; do sleep 0.1; done; exit 3\"\n")
    XCTAssertTrue(waitForStripe(in: window) { $0.contains("running for") })

    scroll(up: true, terminal, in: window)
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix(first) },
      "no stripe after the wheel brought its command back. \(labels(in: window))")

    // The command ends while its rows are out of view. The status bar says when.
    try write("", to: done)

    let code = window.descendants(matching: .any)["status-applet-1"]

    XCTAssertTrue(
      waitFor(code, timeout: 20) { $0 == "3" },
      "the status bar never showed the code. \(code.exists ? code.debugDescription : "no segment")")
    scroll(up: false, terminal, in: window)
    XCTAssertTrue(
      waitForStripe(in: window) { $0.contains("exit code 3, ran ") },
      "the command that ended out of view reads wrong. \(labels(in: window))")

    // `clear` takes its own rows out of view, so only the next command's stripe can say it ran.
    app.typeText("clear\n")
    run("true", in: app)
    XCTAssertTrue(waitForStripe(in: window) { $0.hasPrefix(first) })
    XCTAssertTrue(
      waitForNoStripe(in: window) { $0.contains("exit code 3") },
      "a stripe stayed after clear. \(labels(in: window))")

    let stripe = stripes(in: window).firstMatch
    let height = stripe.frame.height

    app.typeKey("+", modifierFlags: .command)
    app.typeKey("+", modifierFlags: .command)
    app.typeKey("+", modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) { stripe.frame.height > height },
      "the stripe kept its height as the text grew: \(stripe.frame.height)")

    let top = stripes(in: window).firstMatch.frame.minY

    resize(window, toWidth: window.frame.width - 200)
    XCTAssertTrue(waitForStripe(in: window) { $0.hasPrefix(first) })
    XCTAssertEqual(stripes(in: window).firstMatch.frame.minY, top, accuracy: 1)
    XCTAssertLessThanOrEqual(stripes(in: window).firstMatch.frame.maxX, terminal.frame.minX + 0.5)
  }

  /// Catches a file of marks that adds a stripe in a tab whose shell has its token, and a full
  /// screen program with stripes left beside it.
  func testOnlyTheShellsOwnMarksMakeStripes() throws {
    let (app, window, _) = try launchShell()
    let forged = "\u{1B}]133;D;9\u{07}\u{1B}]133;A\u{07}fake \u{1B}]133;C\u{07}forged\n"

    try write(forged, to: scratch + "-shell/forged")

    run("true", in: app)
    run("cat \"${UT_SCRATCH}-shell/forged\"", in: app)
    XCTAssertTrue(waitForStripe(in: window) { $0.contains("forged") })
    XCTAssertEqual(stripes(in: window).count, 2, "\(labels(in: window))")
    XCTAssertFalse(labels(in: window).contains { $0.contains("exit code 9") })

    app.typeText("tput smcup; read x; tput rmcup\n")
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.stripes(in: window).count == 0 },
      "stripes stayed beside the alternate screen. \(labels(in: window))")

    app.typeText("\n")
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.stripes(in: window).count == 3 },
      "the stripes did not come back. \(labels(in: window))")
  }

  // MARK: Helpers

  /// Launches with a `.zshrc` of this class's own, whose short prompt the tests find on screen.
  private func launchShell() throws -> (XCUIApplication, XCUIElement, XCUIElement) {
    try write("PROMPT=\"%% \"\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let terminal = waitForTerminal(in: app)

    return (app, mainWindow(in: app), terminal)
  }

  /// Runs a command and waits for its stripe to say it ended. The stripe's label starts with the
  /// command line as typed.
  private func run(_ command: String, in app: XCUIApplication) {
    app.typeText(command + "\n")

    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix(command + ", exit code ") },
      "\(command) never ended. \(labels(in: window))")
  }

  private func stripes(in window: XCUIElement) -> XCUIElementQuery {
    window.descendants(matching: .any).matching(identifier: "terminal-command-stripe")
  }

  private func labels(in window: XCUIElement) -> [String] {
    stripes(in: window).allElementsBoundByIndex.map(\.label)
  }

  private func waitForStripe(
    in window: XCUIElement, _ matches: @escaping (String) -> Bool
  ) -> Bool {
    pollUntil(timeout: 20) { self.labels(in: window).contains(where: matches) }
  }

  private func waitForNoStripe(
    in window: XCUIElement, _ matches: @escaping (String) -> Bool
  ) -> Bool {
    pollUntil(timeout: 20) { !self.labels(in: window).contains(where: matches) }
  }

  /// Wheels far enough to reach the top or the bottom of the scrollback. Which way a wheel moves
  /// follows the machine's scroll direction, so the other way is tried when nothing moved.
  private func scroll(up: Bool, _ terminal: XCUIElement, in window: XCUIElement) {
    let screen = { terminal.value as? String ?? "" }
    let reached = { screen().contains("% true") == up }

    for delta in [10_000.0, -10_000.0] {
      sendWheel(deltaY: up ? delta : -delta, at: terminal, in: window)

      if pollUntil(timeout: 3, reached) { return }
    }

    XCTFail("the view never scrolled \(up ? "up" : "down"): \(screen())")
  }
}
