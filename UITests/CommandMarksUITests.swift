import AppKit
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

  /// Catches a relaunch that brings back a terminal's commands without their stripes, out of reach
  /// of the jump or the copies, or without the last failed exit code in the status bar.
  func testARestoredTabKeepsItsCommands() throws {
    let board = makePasteboard()
    let (app, _, _) = try launchShell(copyingTo: board)

    run("echo kept", in: app)
    run("sh -c \"exit 7\"", in: app)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp(
      environment: ["UNITERM_TEST_TERMINAL_PASTEBOARD": board.name.rawValue])
    let terminal = waitForTerminal(in: relaunched)
    let window = mainWindow(in: relaunched)

    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("echo kept, exit code 0") },
      "\(labels(in: window))")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("sh -c \"exit 7\", exit code 7") },
      "\(labels(in: window))")

    let code = window.descendants(matching: .any)["status-applet-1"]
    XCTAssertTrue(waitFor(code, timeout: 20) { $0 == "7" }, "the status bar lost the failed code")

    XCTAssertTrue(waitFor(terminal, timeout: 40) { $0.contains("% ") })
    relaunched.typeKey(.upArrow, modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        self.target(in: window).exists
          && self.target(in: window).label.hasPrefix("Jump target, sh -c \"exit 7\", ")
      })
    choose("Copy Command Line", in: relaunched)
    assertPasteboard(board, holds: "sh -c \"exit 7\"")

    relaunched.typeKey(.upArrow, modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        self.target(in: window).exists
          && self.target(in: window).label.hasPrefix("Jump target, echo kept, ")
      })
    choose("Copy Command Output", in: relaunched)
    assertPasteboard(board, holds: "kept")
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

  /// Catches a jump that does not reach the app from its key, the menu, or the palette, one that
  /// marks no target or the wrong prompt, and a mark left once the view moved off it. It also
  /// catches a jump that moves the keyboard or types into the shell.
  func testTheJumpsMoveFromPromptToPrompt() throws {
    let (app, window, terminal) = try launchShell()

    run("true", in: app)
    run("seq 200", in: app)
    run("seq 100", in: app)

    func waitForTarget(_ command: String, _ what: String) {
      XCTAssertTrue(
        pollUntil(timeout: 10) {
          self.target(in: window).exists
            && self.target(in: window).label.hasPrefix("Jump target, \(command), ")
        },
        "\(what): \(target(in: window).exists ? target(in: window).label : "no target")")
    }

    XCTAssertFalse(target(in: window).exists)

    app.typeKey(.upArrow, modifierFlags: .command)
    waitForTarget("seq 100", "Cmd-Up from the bottom")

    app.typeKey(.upArrow, modifierFlags: .command)
    waitForTarget("seq 200", "a second Cmd-Up")
    XCTAssertEqual(
      target(in: window).frame.minY, terminal.frame.minY, accuracy: 4,
      "the prompt is not at the top of the view")

    keepElementScreenshot(window, named: "command-jump-target")

    app.typeKey(.downArrow, modifierFlags: .command)
    waitForTarget("seq 100", "Cmd-Down")

    app.menuBars.menuBarItems["Terminal"].click()
    app.menuBars.menuItems["Jump to Previous Prompt"].click()
    waitForTarget("seq 200", "the menu item")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(app.descendants(matching: .any)["command-palette"].appears(timeout: 5))
    app.typeText("jump to next")
    XCTAssertTrue(paletteRow("Jump to Next Prompt", in: app).appears(timeout: 5))
    app.typeKey(.return, modifierFlags: [])
    waitForTarget("seq 100", "the palette row")

    // The palette gave the keyboard back, and no jump takes it or writes to the shell. A line that
    // held anything else would not read as the command typed.
    app.typeKey(.upArrow, modifierFlags: .command)
    waitForTarget("seq 200", "Cmd-Up after the palette")

    // The target sits at the top of the view, so a wheel toward the bottom takes it out. Which way
    // a wheel moves follows the machine's scroll direction, so the other way is tried too.
    for delta in [-10_000.0, 10_000.0] where target(in: window).exists {
      sendWheel(deltaY: delta, at: terminal, in: window)
      _ = pollUntil(timeout: 3) { !self.target(in: window).exists }
    }

    XCTAssertFalse(target(in: window).exists, "the mark stayed after its prompt left the view")

    run("echo after", in: app)
  }

  /// Catches a first Command-Up that finds nothing when every command is still on screen.
  func testCommandUpReachesACommandOnScreen() throws {
    let (app, window, _) = try launchShell()

    run("true", in: app)
    run("echo two", in: app)

    for command in ["echo two", "true"] {
      app.typeKey(.upArrow, modifierFlags: .command)
      XCTAssertTrue(
        pollUntil(timeout: 10) {
          self.target(in: window).exists
            && self.target(in: window).label.hasPrefix("Jump target, \(command), ")
        },
        "\(command): \(target(in: window).exists ? target(in: window).label : "no target")")
    }

    // A command that starts ends the target, though its prompt is still in view.
    run("echo three", in: app)
    XCTAssertFalse(target(in: window).exists, "the target outlived a newer command")
  }

  /// Catches a jump in a tab with no marks that is silent, or a palette row that dims with no word
  /// why.
  func testAJumpSaysWhyATabWithNoMarksHasNone() throws {
    let (app, window) = try launchShellWithoutMarks()
    let message = window.staticTexts["status-message"]
    let reason = "This shell has sent no prompt marks."

    app.typeKey(.upArrow, modifierFlags: .command)

    XCTAssertTrue(message.appears(timeout: 10), "nothing said why")
    let text = (message.value as? String) ?? message.label
    XCTAssertTrue(
      text.contains("Jump to Previous Prompt") && text.contains(reason), "the message: \(text)")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(app.descendants(matching: .any)["command-palette"].appears(timeout: 5))
    app.typeText("jump to")

    let row = paletteRow("Jump to Next Prompt", in: app)
    XCTAssertTrue(row.appears(timeout: 5))
    let value = row.value as? String ?? ""
    XCTAssertTrue(value.contains(reason), "the row: \(value)")
    XCTAssertFalse(value.hasSuffix("enabled"), "the row: \(value)")
    app.typeKey(.escape, modifierFlags: [])

    app.menuBars.menuBarItems["Terminal"].click()
    let item = app.menuBars.menuItems["Jump to Previous Prompt"]
    XCTAssertTrue(item.appears(timeout: 5))
    XCTAssertFalse(item.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches copies that do not reach the app from the menu or the palette, and ones that act on a
  /// command other than the last finished one, or the jump's target while the view stays on it.
  func testTheCopiesTakeTheLastCommandOrTheJumpTarget() throws {
    let board = makePasteboard()
    let (app, window, _) = try launchShell(copyingTo: board)

    run("echo one", in: app)
    run("echo two", in: app)

    choose("Copy Command Output", in: app)
    assertPasteboard(board, holds: "two")

    app.typeKey(.upArrow, modifierFlags: .command)
    app.typeKey(.upArrow, modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        self.target(in: window).exists
          && self.target(in: window).label.hasPrefix("Jump target, echo one, ")
      }, "no target on the first command")

    chooseInPalette("Copy Command Line", typing: "copy command line", in: app)
    assertPasteboard(board, holds: "echo one")

    chooseInPalette("Copy Command Output", typing: "copy command output", in: app)
    assertPasteboard(board, holds: "one")
  }

  /// Catches a right-click on a command's row or its stripe that opens no menu, one with more or
  /// fewer than the two copies, or one that copies another command, and a menu where there is no
  /// command.
  func testARightClickOnACommandCopiesIt() throws {
    let board = makePasteboard()
    let (app, window, terminal) = try launchShell(copyingTo: board)

    run("echo one", in: app)
    run("echo two", in: app)

    let first = stripe(of: "echo one", in: window)
    let lineItem = app.menuItems["terminal-context-copy-line"]
    let outputItem = app.menuItems["terminal-context-copy-output"]

    terminal.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 120, dy: first.frame.midY - terminal.frame.minY))
      .rightClick()

    XCTAssertTrue(outputItem.appears(timeout: 5), "no menu on the command's row")
    let menu = app.menus.containing(.menuItem, identifier: "terminal-context-copy-line").firstMatch
    XCTAssertEqual(menu.menuItems.count, 2, menu.debugDescription)
    keepElementScreenshot(menu, named: "command-context-menu")
    outputItem.click()
    assertPasteboard(board, holds: "one")

    stripe(of: "echo two", in: window).rightClick()
    XCTAssertTrue(lineItem.appears(timeout: 5), "no menu on the stripe")
    lineItem.click()
    assertPasteboard(board, holds: "echo two")

    // Nothing is on the terminal's lowest row.
    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.95)).rightClick()
    XCTAssertFalse(lineItem.appears(timeout: 2), "a menu opened beside no command")
  }

  /// Catches copies that are silent, or dim with no word why, in a tab with no marks and in one on
  /// the alternate screen.
  func testACopySaysWhyATabHasNothingToCopy() throws {
    let (app, window) = try launchShellWithoutMarks()

    assertTheCopyRowSays("This shell has sent no prompt marks.", in: app)

    app.typeText("printf \"\\033[?1049h\"; read x\n")
    let terminal = window.textViews["terminal"]
    XCTAssertTrue(waitFor(terminal, timeout: 20) { !$0.contains("printf") })
    assertTheCopyRowSays("A full-screen program is using this tab.", in: app)
  }

  /// Catches Command-Up and Command-Down held back from a full screen program, or remarked on, in a
  /// tab whose shell marks its prompts.
  func testAFullScreenProgramGetsTheJumpKeys() throws {
    let (app, window, _) = try launchShell()

    run("true", in: app)
    assertAFullScreenProgramGetsTheJumpKeys(app, window)
  }

  /// Catches the same keys held back in a tab with no marks, where the jumps have a reason of
  /// their own to give.
  func testAFullScreenProgramGetsTheJumpKeysWithoutMarks() throws {
    let (app, window) = try launchShellWithoutMarks()

    assertAFullScreenProgramGetsTheJumpKeys(app, window)
  }

  /// Keeps the screenshots a person judges the stripes, the jump's mark, the menu, and a restored
  /// tab from, in light. It catches a state that no longer comes up to be judged, and judges
  /// nothing about how one looks.
  func testCommandResultsForReviewInLight() throws {
    try keepLooks(in: "light")
  }

  /// As `testCommandResultsForReviewInLight`, in dark.
  func testCommandResultsForReviewInDark() throws {
    try keepLooks(in: "dark")
  }

  // MARK: Helpers

  /// One launch and one relaunch, since only a relaunch brings back a command with no exit code:
  /// the one still running at the quit.
  private func keepLooks(in mode: String) throws {
    let (app, window, terminal) = try launchShell(settings: ["appearance": mode])

    run("true", in: app)
    run("sleep 2", in: app)
    run("sh -c \"sleep 3; exit 7\"", in: app)
    run("sh -c \"exit 2\"", in: app)
    app.typeText("read x\n")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("read x, running for ") }, "\(labels(in: window))")
    keepLook(window, "stripes", in: mode)

    stripe(of: "true", in: window).rightClick()

    let lineItem = app.menuItems["terminal-context-copy-line"]

    XCTAssertTrue(lineItem.appears(timeout: 5), "no menu on the stripe")
    XCTAssertTrue(app.menuItems["terminal-context-copy-output"].exists)
    keepLook(window, "context-menu", in: mode)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(lineItem, timeout: 5))

    for (name, label) in [
      ("target-on-running", "Jump target, read x, running for "),
      ("target-on-failure", "Jump target, sh -c \"exit 2\", exit code 2, "),
    ] {
      app.typeKey(.upArrow, modifierFlags: .command)
      XCTAssertTrue(
        pollUntil(timeout: 10) {
          self.target(in: window).exists && self.target(in: window).label.hasPrefix(label)
        },
        "\(name): \(target(in: window).exists ? target(in: window).label : "no target")")
      keepLook(window, name, in: mode)
    }

    app.typeText("\n")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("read x, exit code 0, ran ") },
      "\(labels(in: window))")
    app.typeText("read y\n")
    XCTAssertTrue(
      waitForStripe(in: window) { $0.hasPrefix("read y, running for ") }, "\(labels(in: window))")

    // The replay brings back every prompt on screen here, and the new shell adds one.
    let prompts = promptCount(on: terminal)

    app.typeKey("q", modifierFlags: .command)

    let sheet = window.sheets.firstMatch

    XCTAssertTrue(sheet.appears(timeout: 10), "quit never asked")
    sheet.buttons["Quit"].click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp(settings: ["appearance": mode])
    let restored = waitForTerminal(in: relaunched)
    let restoredWindow = mainWindow(in: relaunched)

    let kept = [
      "true, exit code 0, ",
      "sh -c \"exit 2\", exit code 2, ",
      "read y, no exit code, ",
    ]

    for prefix in kept {
      XCTAssertTrue(
        waitForStripe(in: restoredWindow) { $0.hasPrefix(prefix) },
        "no restored stripe \(prefix): \(labels(in: restoredWindow))")
    }

    XCTAssertTrue(
      pollUntil(timeout: 40) { self.promptCount(on: restored) > prompts },
      "the new shell never showed a prompt: \(restored.value ?? "")")
    keepLook(restoredWindow, "restored", in: mode)

    relaunched.typeText("read z\n")
    XCTAssertTrue(
      waitForStripe(in: restoredWindow) { $0.hasPrefix("read z, running for ") },
      "\(labels(in: restoredWindow))")
    keepLook(restoredWindow, "four-stripes", in: mode)
  }

  private func keepLook(_ window: XCUIElement, _ name: String, in mode: String) {
    settleForScreenshot()
    keepForReview(window, check: "uterm-085-m6-command-results-look", name: "\(mode)-\(name)")
  }

  private func promptCount(on terminal: XCUIElement) -> Int {
    (terminal.value as? String ?? "").components(separatedBy: "% ").count - 1
  }

  /// The program takes the alternate screen, asks for the kitty keyboard protocol, which is how a
  /// program reads a Command key, and shows what it is sent.
  private func assertAFullScreenProgramGetsTheJumpKeys(
    _ app: XCUIApplication, _ window: XCUIElement
  ) {
    let terminal = window.textViews["terminal"]

    app.typeText("printf \"\\033[?1049h\\033[>1uready\"; cat -v\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("ready") && !$0.contains("printf") })

    for (key, sent) in [(XCUIKeyboardKey.upArrow, "[1;9A"), (.downArrow, "[1;9B")] {
      app.typeKey(key, modifierFlags: .command)
      XCTAssertTrue(
        waitFor(terminal, timeout: 10) { $0.contains(sent) },
        "the program never got \(sent): \(terminal.value ?? "")")
    }

    let message = window.staticTexts["status-message"]
    XCTAssertFalse(
      message.exists && ((message.value as? String) ?? message.label).contains("Jump to"),
      "a jump key was remarked on")
  }

  private func assertTheCopyRowSays(_ reason: String, in app: XCUIApplication) {
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(app.descendants(matching: .any)["command-palette"].appears(timeout: 5))
    app.typeText("copy command output")

    let row = paletteRow("Copy Command Output", in: app)
    XCTAssertTrue(row.appears(timeout: 5))
    let value = row.value as? String ?? ""
    XCTAssertTrue(value.contains(reason), "the row: \(value)")
    XCTAssertFalse(value.hasSuffix("enabled"), "the row: \(value)")
    app.typeKey(.escape, modifierFlags: [])

    app.menuBars.menuBarItems["Terminal"].click()
    let item = app.menuBars.menuItems["Copy Command Output"]
    XCTAssertTrue(item.appears(timeout: 5))
    XCTAssertFalse(item.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
  }

  /// A pasteboard of the test's own, which the app's terminals write through
  /// `UNITERM_TEST_TERMINAL_PASTEBOARD`. No test reads or writes the general pasteboard.
  private func makePasteboard() -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))

    addTeardownBlock { board.releaseGlobally() }

    return board
  }

  private func assertPasteboard(_ board: NSPasteboard, holds text: String) {
    XCTAssertTrue(
      pollUntil(timeout: 10) { board.string(forType: .string) == text },
      "the pasteboard holds \(board.string(forType: .string) ?? "nothing"), not \(text)")
  }

  private func choose(_ item: String, in app: XCUIApplication) {
    app.menuBars.menuBarItems["Terminal"].click()
    app.menuBars.menuItems[item].click()
  }

  private func chooseInPalette(_ title: String, typing text: String, in app: XCUIApplication) {
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(app.descendants(matching: .any)["command-palette"].appears(timeout: 5))
    app.typeText(text)
    XCTAssertTrue(paletteRow(title, in: app).appears(timeout: 5))
    app.typeKey(.return, modifierFlags: [])
  }

  private func stripe(of command: String, in window: XCUIElement) -> XCUIElement {
    stripes(in: window).matching(NSPredicate(format: "label BEGINSWITH %@", command + ", "))
      .firstMatch
  }

  private func target(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["terminal-command-jump-target"]
  }

  private func paletteRow(_ title: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(matching: NSPredicate(format: "label == %@", title))
  }

  /// Launches into `/bin/sh`, which gets no shell integration, so it marks no prompt.
  private func launchShellWithoutMarks() throws -> (XCUIApplication, XCUIElement) {
    try write("export PS1=\"% \"; exec /bin/sh\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    _ = waitForTerminal(in: app)

    return (app, mainWindow(in: app))
  }

  /// Launches with a `.zshrc` of this class's own, whose short prompt the tests find on screen.
  private func launchShell(
    copyingTo board: NSPasteboard? = nil, settings: [String: String] = [:]
  ) throws -> (XCUIApplication, XCUIElement, XCUIElement) {
    try write("PROMPT=\"%% \"\n", to: scratch + "-shell/.zshrc")

    var environment: [String: String] = [:]

    if let board { environment["UNITERM_TEST_TERMINAL_PASTEBOARD"] = board.name.rawValue }

    let app = launchApp(environment: environment, settings: settings)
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
    commandStripeLabels(in: window) ?? []
  }

  private func waitForStripe(
    in window: XCUIElement, _ matches: @escaping (String) -> Bool
  ) -> Bool {
    pollUntil(timeout: 20) { self.labels(in: window).contains(where: matches) }
  }

  private func waitForNoStripe(
    in window: XCUIElement, _ matches: @escaping (String) -> Bool
  ) -> Bool {
    pollUntil(timeout: 20) {
      commandStripeLabels(in: window).map { !$0.contains(where: matches) } ?? false
    }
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
