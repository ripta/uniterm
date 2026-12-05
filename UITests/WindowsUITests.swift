import XCTest

/// Drives several windows in the launched app. Each test proves a contract that only real window
/// ordering, key routing, and the app's lifecycle can show.
///
/// The first window is `main-window`. A later one takes `main-window-2`, `main-window-3`, and so
/// on, and a number is never reused.
@MainActor
final class WindowsUITests: UnitermUITestCase {
  private static let errorText = "ui test error"

  /// Catches a new-window key that does nothing, or a second window that shares the first's shell.
  /// Cmd-N opens a second window with its own prompt. Text typed into it reaches its shell and not
  /// the first window's.
  func testCommandNOpensASecondWindowWithItsOwnShell() {
    let app = launchApp()
    let first = waitForTerminal(in: app)

    app.typeKey("n", modifierFlags: .command)
    let second = waitForTerminal(in: app, window: 2)

    app.typeText("echo \"W:$((6*7)):\"\n")

    XCTAssertTrue(waitFor(second, timeout: 20) { $0.contains("W:42:") }, "the new shell never ran")
    XCTAssertFalse(
      (first.value as? String ?? "").contains("W:42:"), "the first window got the text")
  }

  /// Catches a Pop Out that restarts the shell, leaves the pane behind, drops its ID, or sends the
  /// keyboard to the old window. The second pane moves to a window of its own with its shell, the
  /// variable that shell set, and its pane number. The new window takes the keyboard, and the first
  /// window keeps its pane. The shell's `exit` then closes the new window like any window. The test
  /// attaches a screenshot of the screen with both windows open.
  ///
  /// The prompt is short on purpose. The move widens the terminal, and zsh redraws its prompt after
  /// a resize by moving up the rows the prompt took at the old width. A long prompt that wrapped in
  /// the half-width pane takes fewer rows after the reflow, so the redraw erases the output above.
  func testPopOutPaneMovesTheLiveShellToAWindowOfItsOwn() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let one = mainWindow(1, in: app)
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)

    let moving = one.groups["pane-2"]
    XCTAssertTrue(moving.appears(timeout: 20))
    XCTAssertTrue(waitFor(moving.textViews["terminal"], timeout: 40) { $0.contains("% ") })

    app.typeText("ut_popout=retained; echo \"before:${ut_popout}:\"\n")
    XCTAssertTrue(
      waitFor(moving.textViews["terminal"], timeout: 20) { $0.contains("before:retained:") })

    app.menuBars.menuBarItems["View"].click()
    app.menuBars.menuItems["Pop Out Pane"].click()

    let two = mainWindow(2, in: app)
    XCTAssertTrue(two.appears(timeout: 20), "Pop Out Pane opened no window")
    XCTAssertTrue(two.groups["pane-2"].appears(timeout: 10), "the pane lost its number")
    XCTAssertTrue(waitForPaneCount(1, in: one), "the first window kept the moved pane")
    XCTAssertFalse(one.groups["pane-2"].exists)

    let moved = two.textViews["terminal"]
    let screenKept = waitFor(moved, timeout: 20) { $0.contains("before:retained:") }

    if !screenKept {
      attachLostScreen(of: moved, in: app)
    }

    XCTAssertTrue(screenKept, "the moved shell lost its screen")

    app.typeText("echo \"after:${ut_popout}:\"\n")
    XCTAssertTrue(
      waitFor(moved, timeout: 20) { $0.contains("after:retained:") },
      "the moved shell lost its variable, or the keyboard stayed in the first window")
    XCTAssertFalse(
      (one.textViews["terminal"].value as? String ?? "").contains("after:"),
      "the first window got the text")

    let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screen.name = "pop-out-two-windows"
    screen.lifetime = .keepAlways
    add(screen)

    app.typeText("exit\n")
    XCTAssertTrue(waitUntilGone(two), "the new window stayed after its shell ended")
    XCTAssertTrue(one.exists, "the first window closed with it")
  }

  /// Records what a moved terminal shows when its screen is missing, with every window's terminals
  /// and a screenshot. CI has lost the screen once and local runs never have, so the attachments
  /// show whether the shell restarted, the text scrolled out of view, or the screen was cleared.
  private func attachLostScreen(of moved: XCUIElement, in app: XCUIApplication) {
    var lines = ["moved terminal exists: \(moved.exists)"]
    lines.append("moved terminal value:\n\(moved.value as? String ?? "<no value>")")

    let terminals = app.textViews.matching(identifier: "terminal").allElementsBoundByIndex

    for (index, terminal) in terminals.enumerated() {
      let value = terminal.value as? String ?? "<no value>"
      lines.append("terminal \(index) frame \(terminal.frame):\n\(value)")
    }

    let text = XCTAttachment(string: lines.joined(separator: "\n\n"))
    text.name = "pop-out-lost-screen.txt"
    text.lifetime = .keepAlways
    add(text)

    let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screen.name = "pop-out-lost-screen"
    screen.lifetime = .keepAlways
    add(screen)
  }

  /// Catches a Pop Out of a window's only pane that ends its shell, or leaves the emptied window
  /// open. The shell keeps its variable in the new window, the old window closes, and the shell's
  /// `exit` closes the new one.
  ///
  /// The package tests prove the move and the close with a fake applet. None can prove that a real
  /// terminal outlives the close of the window it left, since a fake holds no surface or shell for
  /// the close to take down. Only the launched app shows that.
  func testPopOutOfTheOnlyPaneMovesTheShellAndClosesTheEmptiedWindow() {
    let app = launchApp()
    let original = waitForTerminal(in: app)

    app.typeText("ut_popout=retained; echo \"before:${ut_popout}:\"\n")
    XCTAssertTrue(waitFor(original, timeout: 20) { $0.contains("before:retained:") })

    app.menuBars.menuBarItems["View"].click()
    app.menuBars.menuItems["Pop Out Pane"].click()

    let moved = waitForTerminal(in: app, window: 2)
    XCTAssertTrue(waitUntilGone(mainWindow(1, in: app)), "the emptied window stayed open")

    app.typeText("echo \"after:${ut_popout}:\"\n")
    XCTAssertTrue(waitFor(moved, timeout: 20) { $0.contains("after:retained:") })

    app.typeText("exit\n")
    XCTAssertTrue(waitUntilGone(mainWindow(2, in: app)))
  }

  /// Catches a menu action that lands in the wrong window. With the second window key, Cmd-D
  /// splits it, and the first window keeps its one pane.
  func testPaneActionsGoToTheKeyWindowOnly() {
    let app = launchApp()
    _ = waitForTerminal(in: app)
    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)
    let one = mainWindow(1, in: app)
    let two = mainWindow(2, in: app)

    openPane(in: app, window: 2, keys: "d", modifiers: .command)

    XCTAssertTrue(waitForPaneCount(2, in: two), "the second window never split")
    XCTAssertEqual(paneGroups(in: one).count, 1, "the split reached the first window")
    XCTAssertFalse(launcher(in: one).exists)
  }

  /// Catches a status message that shows in every window. The error posted at launch belongs to the
  /// first window. The second window's bar shows none of it, and has no unseen-error indicator.
  func testAMessageInOneWindowNeverAppearsInAnother() {
    let app = launchApp(environment: ["UNITERM_DEBUG_POST_ERROR": Self.errorText])
    _ = waitForTerminal(in: app)
    let first = mainWindow(1, in: app)
    XCTAssertTrue(
      waitFor(first.staticTexts["status-message"], timeout: 5) { $0.contains(Self.errorText) })

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)
    let second = mainWindow(2, in: app)

    XCTAssertTrue(second.groups["status-bar"].appears(timeout: 10))
    XCTAssertFalse(
      ((second.staticTexts["status-message"].value as? String) ?? "").contains(Self.errorText),
      "the second bar shows the first window's error")
    XCTAssertFalse(second.descendants(matching: .any)["status-unseen-error"].exists)
    XCTAssertTrue(first.descendants(matching: .any)["status-unseen-error"].exists)
  }

  /// Catches a dock setting that moves one window's bar and leaves the other behind. Both bars sit
  /// above their terminals after the change, and below them after the change back.
  func testChangingTheDockPositionMovesEveryWindow() {
    let app = launchApp()
    _ = waitForTerminal(in: app)
    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    chooseStatusBarPosition("Top", in: app)
    for number in [1, 2] {
      XCTAssertTrue(waitForBar(above: true, window: number, in: app), "window \(number) kept it")
    }

    chooseStatusBarPosition("Bottom", in: app)
    for number in [1, 2] {
      XCTAssertTrue(
        waitForBar(above: false, window: number, in: app), "window \(number) never moved back")
    }
  }

  /// Catches an app that quits with its last window, or a new-window key that is dead without one.
  /// Closing the only window leaves the app running, and Cmd-N opens a window with a working shell.
  func testClosingTheLastWindowKeepsTheAppRunningAndCommandNOpensAgain() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(mainWindow(1, in: app), timeout: 15))
    XCTAssertTrue(waitForForeground(app), "the app left the foreground")

    app.typeKey("n", modifierFlags: .command)
    let terminal = waitForTerminal(in: app, window: 2)

    app.typeText("echo \"A:$((6*7)):\"\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("A:42:") })
  }

  /// Catches a window close that takes down the other windows. Cmd-W closes the key window only.
  /// The first window keeps its shell.
  func testCommandWClosesOnlyTheKeyWindow() {
    let app = launchApp()
    let first = waitForTerminal(in: app)
    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitUntilGone(mainWindow(2, in: app), timeout: 15))
    XCTAssertTrue(mainWindow(1, in: app).exists)
    XCTAssertTrue(waitForForeground(app), "the app left the foreground")

    mainWindow(1, in: app).click()
    app.typeText("echo \"K:$((6*7)):\"\n")
    XCTAssertTrue(
      waitFor(first, timeout: 20) { $0.contains("K:42:") },
      "the typed line never reached the first window. \(focusReport(app))")
  }

  // MARK: Helpers

  private func paneGroups(in window: XCUIElement) -> XCUIElementQuery {
    window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'"))
  }

  private func waitForPaneCount(_ count: Int, in window: XCUIElement, timeout: TimeInterval = 20)
    -> Bool
  {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if paneGroups(in: window).count == count { return true }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return false
  }

  /// Waits for the bar to sit above the terminal, or below it when `above` is false.
  private func waitForBar(above expected: Bool, window number: Int, in app: XCUIApplication)
    -> Bool
  {
    let window = mainWindow(number, in: app)
    let bar = window.groups["status-bar"]
    let terminal = window.textViews["terminal"]
    let deadline = Date().addingTimeInterval(10)

    while Date() < deadline {
      if bar.exists, terminal.exists {
        let above = bar.frame.maxY <= terminal.frame.minY + 1
        let below = bar.frame.minY >= terminal.frame.maxY - 1
        if expected ? above : below { return true }
      }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return false
  }
}
