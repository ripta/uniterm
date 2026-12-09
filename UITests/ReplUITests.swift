import XCTest

/// Drives the REPL applet in the launched app, as a user would: from the launcher, typing into the
/// pane. Each test proves a contract that only the real app shows. The REPL's helper runs against
/// the test instance's own listener, and the pane's terminal, key routing, and close dialog are
/// the real ones. The package tests replace the terminal with a fake and the helper with a raw
/// peer, so they cannot show any of it.
///
/// The REPL starts in the home folder and has no capabilities, so nothing here touches a file.
/// A side effect that a restored line could repeat is a pane a script opens.
@MainActor
final class ReplUITests: UnitermUITestCase {
  /// Resumes a REPL that a test left suspended, through the strip's own button.
  ///
  /// A failure ends a test where it stands, since `continueAfterFailure` is off. A test that failed
  /// between its suspend and its resume would otherwise leave the helper's session stopped, and a
  /// stopped `login` cannot act on the pty's hangup when the app ends. Only the app can continue
  /// that session, so the teardown asks it to. Returns whether a suspended REPL was found.
  @discardableResult
  private func resumeASuspendedRepl(in app: XCUIApplication, window: XCUIElement) -> Bool {
    guard app.state != .notRunning else { return false }

    let resume = window.buttons["repl-resume-button"]

    guard resume.exists else { return false }

    // An open menu would take the click.
    app.typeKey(.escape, modifierFlags: [])
    resume.click()

    return waitUntilGone(window.staticTexts["repl-suspended-message"], timeout: 10)
  }

  private func openRepl(in app: XCUIApplication) -> (window: XCUIElement, terminal: XCUIElement) {
    let window = app.windows["main-window"]

    addTeardownBlock { @MainActor [self] in
      resumeASuspendedRepl(in: app, window: window)
    }

    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "Cmd-D showed no launcher")

    app.typeText("repl")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(launcher(in: window), timeout: 10), "Return left the launcher")

    let terminal = window.groups["pane-2"].textViews["terminal"]

    XCTAssertTrue(terminal.appears(timeout: 20), "the REPL pane never showed a terminal")
    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("repl:1:> ") },
      "the REPL never showed its prompt")

    return (window, terminal)
  }

  /// True when some line of the terminal's text is exactly `line`.
  private func hasLine(_ line: String, in text: String) -> Bool {
    text.split(separator: "\n", omittingEmptySubsequences: false).contains {
      $0.trimmingCharacters(in: .whitespaces) == line
    }
  }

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

  /// The terminal of whichever pane holds a REPL prompt, wherever the pane sits.
  private func replTerminal(in window: XCUIElement) -> XCUIElement? {
    window.textViews.matching(identifier: "terminal").allElementsBoundByIndex.first {
      ($0.value as? String)?.contains("repl:") == true
    }
  }

  /// Catches a Ctrl-Z that does not suspend the helper, one that leaks into the pty, and a suspension
  /// that takes the REPL's context or accepts input. The real key goes to the real pane. The REPL
  /// holds a definition, then suspends. Its strip says it is suspended and that page code keeps
  /// running, the window slot shows, and a typed line never appears. A second Ctrl-Z resumes it,
  /// and a form that uses the definition still sees it.
  ///
  /// This test has not been run by the agent that wrote it.
  func testCtrlZSuspendsTheReplKeepsItsContextAndTakesNoInputUntilResumed() {
    let app = launchApp()
    let (window, terminal) = openRepl(in: app)

    terminal.click()
    app.typeText("(def kept 41)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("repl:2:> ") }, "the definition never ran")

    app.typeKey("z", modifierFlags: .control)

    let message = window.staticTexts["repl-suspended-message"]

    XCTAssertTrue(message.appears(timeout: 20), "Ctrl-Z showed no suspended message")

    let text = message.value as? String ?? ""

    XCTAssertTrue(text.contains("suspended"), text)
    XCTAssertTrue(text.contains("Page code it loaded keeps running"), text)

    let slot = window.descendants(matching: .any)["status-window-suspended-controllers"]

    XCTAssertTrue(slot.appears(timeout: 10), "the window slot never showed the suspension")

    keepElementScreenshot(window, named: "suspended-repl")

    app.typeText("(def typedwhilesuspended 7)\n")

    // Cost: this 1 s wait proves a negative. A pane that takes no input shows nothing, and no
    // event marks the keys that never arrived.
    Thread.sleep(forTimeInterval: 1)

    XCTAssertFalse(
      (terminal.value as? String ?? "").contains("typedwhilesuspended"),
      "a suspended REPL took typed input")

    app.typeKey("z", modifierFlags: .control)

    XCTAssertTrue(
      waitUntilGone(message, timeout: 20), "the second Ctrl-Z did not resume the REPL")
    XCTAssertTrue(waitUntilGone(slot, timeout: 10), "the slot stayed after the resume")

    app.typeText("(+ kept 1)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("42", in: $0) },
      "the definition was lost across the suspension")
    XCTAssertFalse((terminal.value as? String ?? "").contains("typedwhilesuspended"))
  }

  /// Catches a Suspend item that sits apart from the REPL helper's Revoke item, or that does nothing
  /// from the tab menu. With remote control on in the REPL's pane, the helper acts from it, so the
  /// badge's menu and the tab's menu both name it. Each lists Suspend right after Revoke. Choosing
  /// Suspend from the tab menu suspends the helper, and the badge then offers Resume beside Revoke.
  /// Choosing that resumes it.
  func testTheReplHelpersSuspendItemSitsBesideItsRevokeInTheBadgeAndTheTabMenu() throws {
    let app = launchApp()
    let (window, terminal) = openRepl(in: app)

    enableRemoteControl(pane: 2, in: app)
    terminal.click()
    app.typeText("(+ 1 1)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("2", in: $0) }, "the REPL never answered")

    let badge = window.buttons["pane-control-2"]

    XCTAssertTrue(badge.appears(timeout: 20), "the REPL pane showed no control badge")
    badge.click()

    let suspend = app.menuItems["pane-control-suspend-0"]
    let menu = app.menus.containing(.menuItem, identifier: "pane-control-suspend-0").firstMatch

    XCTAssertTrue(suspend.appears(timeout: 10), "the badge's menu offered no Suspend")

    let titles = menu.menuItems.allElementsBoundByIndex.map(\.title)
    let revoke = try XCTUnwrap(
      titles.firstIndex { $0.hasPrefix("Revoke ") && $0 != "Revoke All Controllers" })

    XCTAssertTrue(
      titles[revoke + 1].hasPrefix("Suspend "), "Suspend is not beside Revoke: \(titles)")
    keepElementScreenshot(menu, named: "badge-menu-suspend-beside-revoke")
    app.typeKey(.escape, modifierFlags: [])

    let pane = window.groups["pane-2"]
    let marker = pane.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH 'pane-marker-' OR identifier ENDSWITH '-marker-authority'")
    ).firstMatch

    XCTAssertTrue(
      marker.appears(timeout: 10), "the REPL's tab shows no marker to open its menu from")
    marker.rightClick()

    let tabSuspend = app.menuItems.matching(
      NSPredicate(format: "identifier BEGINSWITH 'tab-menu-suspend'")
    ).firstMatch

    XCTAssertTrue(tabSuspend.appears(timeout: 10), "the tab's menu offered no Suspend")

    let tabMenu = app.menus.containing(.menuItem, identifier: tabSuspend.identifier).firstMatch
    let tabTitles = tabMenu.menuItems.allElementsBoundByIndex.map(\.title)
    let tabRevoke = try XCTUnwrap(tabTitles.firstIndex { $0.hasPrefix("Revoke ") })

    XCTAssertTrue(
      tabTitles[tabRevoke + 1].hasPrefix("Suspend "), "Suspend is not beside Revoke: \(tabTitles)")
    keepElementScreenshot(tabMenu, named: "tab-menu-suspend-beside-revoke")

    tabSuspend.click()

    let message = window.staticTexts["repl-suspended-message"]

    XCTAssertTrue(
      message.appears(timeout: 20), "Suspend in the tab's menu did not suspend the REPL")

    badge.click()

    let resume = app.menuItems["pane-control-resume-0"]

    XCTAssertTrue(resume.appears(timeout: 10), "the badge offered no Resume")
    resume.click()

    XCTAssertTrue(waitUntilGone(message, timeout: 20), "Resume in the badge did not resume it")
  }

  /// Catches a teardown that cannot resume a REPL its test left suspended. The test suspends with
  /// a real Ctrl-Z, runs the teardown's own resume, and expects the strip and the window slot to
  /// go. It cannot show that the teardown runs after a failure, which no passing test reaches.
  func testTheTeardownsResumeEndsASuspendedRepl() {
    let app = launchApp()
    let (window, terminal) = openRepl(in: app)

    terminal.click()
    app.typeKey("z", modifierFlags: .control)

    let message = window.staticTexts["repl-suspended-message"]

    XCTAssertTrue(message.appears(timeout: 20), "Ctrl-Z showed no suspended message")
    XCTAssertTrue(resumeASuspendedRepl(in: app, window: window), "the resume left the REPL stopped")
    XCTAssertFalse(message.exists, "the strip stayed after the resume")
    XCTAssertFalse(
      resumeASuspendedRepl(in: app, window: window), "the resume found a suspension to end twice")
  }

  // MARK: A suspended REPL, for review

  private static let suspendedLook = "uterm-043-m1-suspended-repl-look"
  private static let suspendedNarrow = "uterm-043-m1-suspended-narrow-pane"
  private static let pageCodeSentence =
    "Page code it loaded keeps running. Closing the tab stops it."

  /// Keeps a suspended REPL's window and its badge's menu, in Light, for a person to judge. It also
  /// catches a strip that drops the sentence about page code, a slot that does not count the one
  /// suspension, a badge menu whose Resume sits apart from the REPL's Revoke, and a Resume button
  /// that leaves the REPL suspended.
  ///
  /// The slot's own menu is left to a hand check. It opens inside the click's mouse-down, and a
  /// synthesized click left no menu open in two runs.
  func testASuspendedReplForReview() throws {
    try checkASuspendedRepl(appearance: "light")
  }

  /// Keeps the same two pictures in Dark, and catches the same regressions.
  func testASuspendedReplForReviewDark() throws {
    try checkASuspendedRepl(appearance: "dark")
  }

  /// Keeps a suspended REPL in the narrowest pane its window allows, in Light, for a person to
  /// judge whether the strip's sentence wraps whole. It also catches a window that stops anywhere
  /// but two panes' minimum, and a narrow strip whose text no longer holds the sentence about page
  /// code. It cannot tell a wrapped sentence from a cut one, since both read the same.
  func testASuspendedReplInANarrowPaneForReview() {
    checkASuspendedReplInANarrowPane(appearance: "light")
  }

  /// Keeps the same picture in Dark, and catches the same regressions.
  func testASuspendedReplInANarrowPaneForReviewDark() {
    checkASuspendedReplInANarrowPane(appearance: "dark")
  }

  /// Opens a REPL in `appearance` with remote control on in its pane, and has it answer one form.
  /// The helper then acts from the pane, so the pane's badge names it.
  private func openControlledRepl(appearance: String) -> (
    app: XCUIApplication, window: XCUIElement, terminal: XCUIElement
  ) {
    let app = launchApp(settings: ["appearance": appearance])
    let (window, terminal) = openRepl(in: app)

    enableRemoteControl(pane: 2, in: app)
    terminal.click()
    app.typeText("(+ 1 1)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("2", in: $0) }, "the REPL never answered")

    return (app, window, terminal)
  }

  /// Suspends the REPL with a real Ctrl-Z and returns the strip's message.
  private func suspendRepl(
    in app: XCUIApplication, window: XCUIElement, terminal: XCUIElement
  ) -> XCUIElement {
    terminal.click()
    app.typeKey("z", modifierFlags: .control)

    let message = window.staticTexts["repl-suspended-message"]

    XCTAssertTrue(message.appears(timeout: 20), "Ctrl-Z showed no suspended message")

    let text = message.value as? String ?? ""

    XCTAssertTrue(text.contains("suspended"), text)
    XCTAssertTrue(text.contains(Self.pageCodeSentence), text)

    return message
  }

  private func checkASuspendedRepl(appearance: String) throws {
    let (app, window, terminal) = openControlledRepl(appearance: appearance)
    let message = suspendRepl(in: app, window: window, terminal: terminal)
    let slot = window.descendants(matching: .any)["status-window-suspended-controllers"]

    XCTAssertTrue(
      waitFor(slot, timeout: 10) { $0 == "1 suspended" },
      "the window slot never counted the one suspension")
    XCTAssertTrue(window.buttons["repl-resume-button"].exists, "the strip has no Resume button")

    settleForScreenshot()
    keepForReview(window, check: Self.suspendedLook, name: "\(appearance)-window")

    let badge = window.buttons["pane-control-2"]

    XCTAssertTrue(badge.appears(timeout: 20), "the REPL pane showed no control badge")
    badge.click()

    let resume = app.menuItems["pane-control-resume-0"]
    let badgeMenu = app.menus.containing(.menuItem, identifier: "pane-control-resume-0").firstMatch

    XCTAssertTrue(resume.appears(timeout: 10), "the badge's menu offered no Resume")

    let badgeTitles = badgeMenu.menuItems.allElementsBoundByIndex.map(\.title)
    let revoke = try XCTUnwrap(
      badgeTitles.firstIndex { $0.hasPrefix("Revoke ") && $0 != "Revoke All Controllers" },
      "the badge's menu has no Revoke for the REPL: \(badgeTitles)")

    XCTAssertTrue(
      badgeTitles.dropFirst(revoke + 1).first?.hasPrefix("Resume ") == true,
      "Resume is not beside Revoke: \(badgeTitles)")

    settleForScreenshot()
    keepForReview(badgeMenu, check: Self.suspendedLook, name: "\(appearance)-badge-menu")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(resume, timeout: 10), "Escape left the badge's menu open")

    window.buttons["repl-resume-button"].click()

    XCTAssertTrue(waitUntilGone(message, timeout: 20), "the strip's Resume did not resume the REPL")
  }

  private func checkASuspendedReplInANarrowPane(appearance: String) {
    let (app, window, terminal) = openControlledRepl(appearance: appearance)

    resize(window, toWidth: 0)
    XCTAssertEqual(
      window.frame.width, 2 * 200 + 5, accuracy: 2, "the window did not reach its minimum")

    let divider = app.descendants(matching: .any)["divider-1-2"]

    XCTAssertTrue(divider.appears(timeout: 5), "the window shows no divider between its panes")

    let center = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: 150, dy: 0)))

    XCTAssertEqual(
      window.groups["pane-2"].frame.width, 200, accuracy: 2,
      "the REPL's pane is not at a pane's minimum width")

    let message = suspendRepl(in: app, window: window, terminal: terminal)

    XCTAssertTrue(window.buttons["repl-resume-button"].exists, "the strip has no Resume button")

    settleForScreenshot()
    keepForReview(window, check: Self.suspendedNarrow, name: "\(appearance)-narrow")

    window.buttons["repl-resume-button"].click()

    XCTAssertTrue(waitUntilGone(message, timeout: 20), "the strip's Resume did not resume the REPL")
  }

  /// Catches a Save Screenshot As that is disabled for a REPL pane, a save panel that does not hang
  /// from the window or suggests a name other than the REPL's title, and a capture that writes no
  /// PNG. The REPL's terminal is drawn by libghostty, so its capture takes a route no other
  /// applet's test reaches. The test reads the PNG's signature alone, so it cannot prove the image
  /// shows the terminal's text.
  func testSaveScreenshotAsWritesAPNGOfTheReplPane() throws {
    let target = URL(fileURLWithPath: scratch + "-repl-screenshot.png")
    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    let app = launchApp()
    let (_, terminal) = openRepl(in: app)

    app.typeText("(+ 40 2)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("42", in: $0) }, "the REPL never answered")

    app.menuBars.menuBarItems["File"].click()

    let item = app.menuBars.menuItems["Save Screenshot As\u{2026}"]

    XCTAssertTrue(item.appears(timeout: 5), "File has no Save Screenshot As")
    XCTAssertTrue(item.isEnabled, "Save Screenshot As is disabled for the REPL")
    item.click()

    let asked = waitForFile(savePanelAnswer + ".asked", timeout: 15)

    XCTAssertTrue(
      asked?.hasPrefix("sheet ") ?? false, "the save panel did not hang from the window")
    XCTAssertTrue(asked?.contains("REPL") ?? false, "the suggested name is not the REPL's title")
    XCTAssertTrue(asked?.hasSuffix(".png\n") ?? false, "the suggested name is not a PNG")

    try (target.path + "\n").write(toFile: savePanelAnswer, atomically: true, encoding: .utf8)

    let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    XCTAssertTrue(
      pollUntil(timeout: 20) {
        (try? Data(contentsOf: target)).map { Array($0.prefix(8)) == signature } ?? false
      },
      "no PNG of the REPL pane reached \(target.path)")
  }

  /// Catches a REPL that does not evaluate what is typed, one whose host calls do not reach the
  /// app, and one whose results never reach the screen. A sum prints, a status post reaches the
  /// status bar, and a listing through the host API counts the one pane the REPL may control: its
  /// own, once the user enables it. The shell's pane beside it is not the REPL's.
  func testTypingAnExpressionShowsItsResultAndHostCallsTakeEffect() {
    let app = launchApp()
    let (window, terminal) = openRepl(in: app)

    enableRemoteControl(pane: 2, in: app)
    terminal.click()

    app.typeText("(+ 1 2)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("3", in: $0) }, "the sum never printed")

    app.typeText("(uniterm/post-status :info \"hi from the repl\")\n")

    let message = window.staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 20) { $0.contains("hi from the repl") },
      "the status bar never showed the REPL's message")

    app.typeText("(length (uniterm/list-panes ((first (uniterm/list-windows)) :window-id)))\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("1", in: $0) },
      "the listing through the host API never printed")
  }

  /// Catches a find query that never reaches the app from a typed REPL form. The REPL's own pane
  /// is the one pane it may act on, so a query for its applet type finds exactly it. A query in
  /// the retired boolean spelling is refused with the text that names the replacement.
  func testAFindQueryTypedInTheReplAnswersAndARetiredKeyIsRefusedByName() {
    let app = launchApp()
    let (_, terminal) = openRepl(in: app)

    enableRemoteControl(pane: 2, in: app)
    terminal.click()

    app.typeText("(length (uniterm/find-panes {:applet :repl}))\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("1", in: $0) },
      "the find query through the host API never printed one pane")

    app.typeText("(uniterm/find-panes {:mine true})\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("retired") },
      "the retired :mine key was not refused by name")
  }

  /// Catches a close that asks about a REPL sitting at its prompt. Cmd-W closes the pane at once,
  /// with no sheet.
  func testClosingAtAnIdlePromptDoesNotAsk() {
    let app = launchApp()
    let (window, _) = openRepl(in: app)

    app.typeText("(+ 1 1)\n")
    XCTAssertTrue(
      waitFor(window.groups["pane-2"].textViews["terminal"], timeout: 20) {
        self.hasLine("2", in: $0)
      })

    app.typeKey("w", modifierFlags: .command)

    XCTAssertFalse(window.sheets.firstMatch.appears(timeout: 2), "closing asked")
    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15), "the pane never closed")
  }

  /// Catches Ctrl-C that does not stop a loop, and a REPL that does not report its evaluation to
  /// the app. While `(while true)` runs, Cmd-W asks first, and Cancel keeps the pane. Ctrl-C stops
  /// the loop and the prompt returns with the earlier definition. Cmd-W then closes with no
  /// question.
  func testCtrlCStopsARunningEvaluationAndTheCloseAsksOnlyWhileItRuns() {
    // A debug helper then writes `[sigint evaluating]` or `[sigint idle]` for each SIGINT it gets.
    // The failure message shows the screen, so it says whether the signal arrived at all.
    let app = launchApp(environment: ["UNITERM_REPL_TRACE_SIGINT": "1"])
    let (window, terminal) = openRepl(in: app)

    app.typeText("(def kept 41)\n")
    app.typeText("(while true)\n")

    // The loop never ends, so two seconds is long enough for the app to have heard of it.
    Thread.sleep(forTimeInterval: 2)

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(
      window.sheets.firstMatch.appears(timeout: 10),
      "closing a running evaluation did not ask")

    let cancel = window.sheets.firstMatch.buttons["Cancel"]

    XCTAssertTrue(cancel.exists, "the close question has no Cancel button")
    cancel.click()
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 10), "Cancel left the question up")
    XCTAssertTrue(window.groups["pane-2"].exists, "Cancel closed the pane")

    window.groups["pane-2"].textViews["terminal"].click()
    app.typeKey("c", modifierFlags: .control)

    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("interrupted") },
      "Ctrl-C never stopped the loop. Screen: \(terminal.value as? String ?? "")")

    app.typeText("(+ kept 1)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("42", in: $0) },
      "the prompt did not return with its definitions")

    app.typeKey("w", modifierFlags: .command)

    XCTAssertFalse(window.sheets.firstMatch.appears(timeout: 2), "an idle close asked")
    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15))
  }

  /// Catches a form stuck in a C call that nothing can end. `(file/read stdin 1)` waits on the
  /// terminal in one C call, which Janet's interrupt flag never reaches. The first Ctrl-C leaves it
  /// running. A second, a second later, ends the helper. The pane stays open with the reason and a
  /// Restart button, under no "Press any key" text, since no key closes it. Restart starts a fresh
  /// helper that recalls the line that was stuck.
  func testASecondCtrlCEndsAFormStuckInACallThatIgnoresTheFirst() {
    let app = launchApp()
    let (window, _) = openRepl(in: app)

    app.typeText("(file/read stdin 1)\n")

    // The app must have heard that the form runs, and the first press must come well before the
    // second, since a double tap is read as one.
    Thread.sleep(forTimeInterval: 2)
    app.typeKey("c", modifierFlags: .control)
    Thread.sleep(forTimeInterval: 1.5)

    let message = window.staticTexts["repl-ended-message"]

    XCTAssertFalse(message.exists, "one Ctrl-C ended a REPL that was stuck in a C call")

    app.typeKey("c", modifierFlags: .control)

    XCTAssertTrue(message.appears(timeout: 20), "the second Ctrl-C did not end the REPL")
    XCTAssertTrue(
      waitFor(message, timeout: 5) { $0.contains("Ctrl-C twice") },
      "the pane gave another reason: \(message.value as? String ?? "")")
    XCTAssertTrue(window.groups["pane-2"].exists, "the pane closed")

    let terminal = window.groups["pane-2"].textViews["terminal"]

    XCTAssertFalse(
      (terminal.value as? String ?? "").contains("Press any key"),
      "the pane promised a close that no key makes")

    let restart = window.buttons["repl-restart-button"]

    XCTAssertTrue(restart.exists, "the pane offered no restart")
    XCTAssertFalse(
      waitUntilGone(message, timeout: 3), "the REPL restarted without the user pressing Restart")

    restart.click()

    XCTAssertTrue(waitUntilGone(message, timeout: 15), "Restart left the message up")
    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("repl:1:> ") },
      "the restarted REPL never showed its prompt")

    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("repl:1:> (file/read stdin 1)") },
      "the restarted REPL did not keep the history")
  }

  /// Catches a history that does not survive close and undo, a restore that runs a saved line, and
  /// a restored REPL that cannot recall. The user enables the REPL's pane, and the first line opens
  /// a pane beside it through the host API. A repeat would make a fourth. After Cmd-W and Cmd-Shift-T the
  /// REPL is back with a fresh helper, no pane was opened again, and Up Arrow recalls the newest line.
  func testHistorySurvivesCloseAndUndoWithoutRunningAgain() throws {
    let app = launchApp()
    let (window, terminal) = openRepl(in: app)

    enableRemoteControl(pane: 2, in: app)
    terminal.click()

    app.typeText(
      "(uniterm/open-pane :text-viewer ((first (uniterm/list-panes ((first (uniterm/list-windows)) :window-id))) :pane-id))\n"
    )
    XCTAssertTrue(waitForPaneCount(3, in: window), "the script's pane never opened")

    window.groups["pane-2"].click()

    app.typeText("(+ 40 2)\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { self.hasLine("42", in: $0) })

    app.typeKey("w", modifierFlags: .command)
    XCTAssertFalse(window.sheets.firstMatch.appears(timeout: 2), "closing asked")
    XCTAssertTrue(waitForPaneCount(2, in: window), "the REPL pane never closed")

    app.typeKey("t", modifierFlags: [.command, .shift])
    XCTAssertTrue(waitForPaneCount(3, in: window), "undo never reopened the REPL")

    let restored = try XCTUnwrap(
      waitForRestoredRepl(in: window), "the restored REPL never showed its prompt")

    XCTAssertFalse(
      waitForPaneCount(4, in: window, timeout: 4), "a restored line opened another pane")

    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(
      waitFor(restored, timeout: 20) { $0.contains("repl:1:> (+ 40 2)") },
      "Up Arrow did not recall the newest line")

    app.typeKey(.upArrow, modifierFlags: [])

    // The editor draws one row and scrolls it to keep the cursor at the line's end. A pane
    // narrower than the recalled line shows its tail, so the check looks for the tail.
    XCTAssertTrue(
      waitFor(restored, timeout: 20) { $0.contains(":pane-id))") },
      "Up Arrow did not recall the older line")
    XCTAssertTrue(waitForPaneCount(3, in: window), "recalling a line ran it")
  }

  private func waitForRestoredRepl(in window: XCUIElement) -> XCUIElement? {
    let deadline = Date().addingTimeInterval(40)

    while Date() < deadline {
      if let terminal = replTerminal(in: window),
        (terminal.value as? String)?.contains("repl:1:> ") == true
      {
        return terminal
      }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return nil
  }

  /// Catches a REPL pane that stays after the user ends the REPL, and one that waits for a key
  /// first. `(os/exit 0)` ends the helper, and its pane closes on its own, the way a shell's does.
  func testOsExitClosesTheReplPane() {
    let app = launchApp()
    let (window, _) = openRepl(in: app)

    app.typeText("(os/exit 0)\n")

    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 20), "the REPL pane stayed")
    XCTAssertTrue(window.groups["pane-1"].exists, "the first pane went away too")
  }

  /// Catches the same for Ctrl-D at an empty prompt, the other way a user ends the REPL.
  func testCtrlDClosesTheReplPane() {
    let app = launchApp()
    let (window, _) = openRepl(in: app)

    app.typeKey("d", modifierFlags: .control)

    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 20), "the REPL pane stayed")
    XCTAssertTrue(window.groups["pane-1"].exists, "the first pane went away too")
  }
}
