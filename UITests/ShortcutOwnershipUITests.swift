import XCTest

/// Drives who owns a shortcut in the launched app. Each test proves a contract that only AppKit's
/// key routing, the real menu, and App Shortcuts remaps can show.
///
/// A remap uses the `-NSUserKeyEquivalents` launch argument, which lands in the app's argument
/// domain the way a remap saved in System Settings does.
@MainActor
final class ShortcutOwnershipUITests: UnitermUITestCase {
  private func palette(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette"]
  }

  private func tab(_ index: Int, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["tab-\(index)"]
  }

  private func message(in app: XCUIApplication) -> XCUIElement {
    mainWindow(in: app).staticTexts["status-message"]
  }

  /// Catches a terminal command that sits in uniterm's menus. Close is File > Close whatever the tab
  /// count, text size is in View, New Tab is in File, and Clear Screen has the terminal's menu.
  func testTerminalCommandsSitInTheirHomes() {
    let app = launchApp()
    _ = waitForTerminal(in: app)
    let bar = app.menuBars

    XCTAssertTrue(bar.menuBarItems["Terminal"].exists, "no terminal menu")

    bar.menuBarItems["File"].click()
    XCTAssertTrue(bar.menuItems["Close"].exists)
    XCTAssertFalse(bar.menuItems["Close Pane"].exists)
    XCTAssertTrue(bar.menuItems["New Tab"].exists)
    app.typeKey(.escape, modifierFlags: [])

    func items(of menu: String) -> XCUIElementQuery {
      bar.menuBarItems[menu].menus.menuItems
    }

    bar.menuBarItems["View"].click()
    XCTAssertTrue(items(of: "View")["Bigger Text"].exists)
    XCTAssertFalse(items(of: "View")["Clear Screen"].exists, "Clear Screen is in View")
    app.typeKey(.escape, modifierFlags: [])

    bar.menuBarItems["Terminal"].click()
    XCTAssertTrue(items(of: "Terminal")["Clear Screen"].exists)
    XCTAssertTrue(items(of: "Terminal")["Jump to Previous Prompt"].exists)
    XCTAssertTrue(items(of: "Terminal")["Copy Command Line"].exists)
    XCTAssertTrue(items(of: "Terminal")["Copy Command Output"].exists)
    XCTAssertTrue(items(of: "Terminal")["Jump to Next Prompt"].exists)
    app.typeKey(.escape, modifierFlags: [])

    bar.menuBarItems["Edit"].click()
    XCTAssertTrue(items(of: "Edit")["Cut"].exists)
    XCTAssertTrue(items(of: "Edit")["Redo"].exists)
    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches an applet menu that shows while a pane that is not that applet has focus. The launcher
  /// has no terminal items.
  func testTheTerminalMenuIsGoneWhileTheLauncherHasFocus() {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    XCTAssertFalse(app.menuBars.menuBarItems["Terminal"].exists, "the terminal menu stayed")
  }

  /// Catches Cmd-W that closes the pane while the terminal has two tabs. The first Cmd-W closes the
  /// tab, the second closes the pane.
  func testCommandWClosesTheTabThenThePane() {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(window.groups["pane-2"].textViews["terminal"].appears(timeout: 20))

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(tab(1, in: app).appears(timeout: 10))
    XCTAssertTrue(
      waitFor(window.groups["pane-2"].textViews["terminal"], timeout: 40) { $0.contains("% ") })

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(tab(1, in: app), timeout: 15))
    XCTAssertTrue(window.groups["pane-2"].exists, "the pane closed with a tab left")

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15))
  }

  /// Catches Cmd-Shift-T that does not reach uniterm while the terminal is focused, or a closed tab
  /// that does not return. A second tab opens and closes with Cmd-W. Cmd-Shift-T brings it back
  /// with a fresh shell, and the tab bar shows again.
  func testCommandShiftTReopensAClosedTab() {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(tab(1, in: app).appears(timeout: 10))
    XCTAssertTrue(waitFor(window.textViews["terminal"], timeout: 40) { $0.contains("% ") })

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(tab(1, in: app), timeout: 15))

    app.typeKey("t", modifierFlags: [.command, .shift])

    XCTAssertTrue(tab(1, in: app).appears(timeout: 10), "the closed tab never came back")
    XCTAssertTrue(waitFor(window.textViews["terminal"], timeout: 40) { $0.contains("% ") })
  }

  /// Catches a remap that does not take its reservation. Cmd-T is New Tab until the user puts the
  /// palette on it. Then Cmd-T opens the palette with the terminal focused, the old palette key no
  /// longer does, and the one warning names the applet, the command, and the key.
  func testARemapOntoAnAppletKeyWinsAndWarnsOnce() {
    let app = launchApp(arguments: ["-NSUserKeyEquivalents", #"{"Show Command Palette"="@t";}"#])
    _ = waitForTerminal(in: app)

    let warning = message(in: app)
    XCTAssertTrue(warning.appears(timeout: 10))
    let text = (warning.value as? String) ?? warning.label
    XCTAssertTrue(text.contains("Terminal"), text)
    XCTAssertTrue(text.contains("New Tab"), text)
    XCTAssertTrue(text.contains("\u{2318}T"), text)

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the remapped key did not win")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(palette(in: app)))

    app.typeKey("k", modifierFlags: .command)
    XCTAssertFalse(palette(in: app).appears(timeout: 2), "the old default still works")
  }

  /// Catches a remap of an applet item that loses to the default of a window command. Cmd-W is
  /// Close, and the user's remap of Clear Screen onto it must win with the terminal focused.
  func testARemapOfAnAppletItemOntoAWindowKeyWins() {
    let app = launchApp(arguments: ["-NSUserKeyEquivalents", #"{"Clear Screen"="@w";}"#])
    let terminal = waitForTerminal(in: app)

    app.typeText("echo \"C:$((40+2)):\"\n")
    XCTAssertTrue(waitFor(terminal, timeout: 40) { $0.contains("C:42:") })

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitFor(terminal, timeout: 10) { !$0.contains("C:42:") })
    XCTAssertTrue(mainWindow(in: app).exists, "Close ran instead")
  }

  /// Catches a remapped jump key that keeps the rule of other remaps, which holds a key back from
  /// the program though the jump cannot run, or that passes it on with no word off the alternate
  /// screen.
  func testARemappedJumpKeyReachesAFullScreenProgramAndSaysWhyElsewhere() throws {
    // The shell marks no prompt, so off the alternate screen the jump has a reason to give.
    try write("export PS1=\"% \"; exec /bin/sh\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(
      arguments: ["-NSUserKeyEquivalents", #"{"Jump to Previous Prompt"="@~^j";}"#])
    let terminal = waitForTerminal(in: app)
    let remapped: XCUIElement.KeyModifierFlags = [.command, .option, .control]

    // The program takes the alternate screen and the kitty keyboard protocol until Return, and the
    // terminal driver echoes what it is sent.
    app.typeText(
      "printf \"\\033[?1049h\\033[>1uready\"; head -n 1 >/dev/null; "
        + "printf \"\\033[<u\\033[?1049l\"; echo back\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("ready") && !$0.contains("printf") })

    app.typeKey("j", modifierFlags: remapped)
    XCTAssertTrue(
      waitFor(terminal, timeout: 10) { $0.contains("[106;") },
      "the remapped key never reached the program: \(terminal.value ?? "")")

    let warning = message(in: app)
    XCTAssertFalse(
      warning.exists && ((warning.value as? String) ?? warning.label).contains("Jump to"),
      "the key was remarked on")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("\nback") })

    app.typeKey("j", modifierFlags: remapped)
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        warning.exists
          && ((warning.value as? String) ?? warning.label).contains("This shell has sent no prompt")
      },
      "nothing said why off the alternate screen")
  }

  /// Catches a remapped jump key that a full screen program should get, and that runs uniterm's
  /// default on the same key instead. Command-D is Split Right.
  func testAJumpRemappedOntoAUnitermKeyRunsNothingOfUnitermsOnAFullScreenProgram() {
    let app = launchApp(
      arguments: ["-NSUserKeyEquivalents", #"{"Jump to Previous Prompt"="@d";}"#])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    app.typeText(
      "printf \"\\033[?1049h\\033[>1uready\"; head -n 1 >/dev/null; "
        + "printf \"\\033[<u\\033[?1049l\"; echo back\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("ready") && !$0.contains("printf") })

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(terminal, timeout: 10) { $0.contains("[100;9u") },
      "the key never reached the program: \(terminal.value ?? "")")
    XCTAssertFalse(window.groups["pane-2"].exists, "Split Right ran")
  }

  /// Catches an App Shortcuts remap of Undo or Redo that stops matching. App Shortcuts match a menu
  /// item by title, so Edit > Undo and Edit > Redo keep their built titles while a field holds an
  /// edit. A remap must undo the field's edit, and a remap of Redo must redo it.
  ///
  /// XCUITest cannot read the key equivalent a menu item shows, and an open menu reports an empty
  /// frame, so it cannot be captured. The test proves the keys, not the label beside the item.
  func testARemapOfUndoAndRedoWorksWhileAFieldHoldsAnEdit() {
    let app = launchApp(arguments: [
      "-NSUserKeyEquivalents", #"{"Undo"="@~^u";"Redo"="@~^r";}"#,
    ])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let remapped: XCUIElement.KeyModifierFlags = [.command, .option, .control]
    let edit = app.menuBars.menuBarItems["Edit"]

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    let field = window.textFields["launcher-filter"]
    XCTAssertTrue(field.appears(timeout: 5))

    app.typeText("zzz")
    XCTAssertTrue(waitFor(field, timeout: 5) { $0 == "zzz" })

    // The menu retitles Undo when it opens, so the remap is tried after the menu has shown the item.
    edit.click()
    let undoItem = app.menuBars.menuItems["undo:"]
    XCTAssertTrue(waitUntilHittable(undoItem), "the Edit menu never showed Undo")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(pollUntil(timeout: 5) { !undoItem.isHittable }, "the Edit menu never closed")

    app.typeKey("u", modifierFlags: remapped)
    XCTAssertTrue(
      waitFor(field, timeout: 5) { $0.isEmpty },
      "the remapped key did not undo while the field held an edit. \(focusReport(app))")

    app.typeKey("r", modifierFlags: remapped)
    XCTAssertTrue(
      waitFor(field, timeout: 5) { $0 == "zzz" },
      "the remapped key did not redo the undone edit. \(focusReport(app))")

    edit.click()
    let undo = app.menuBars.menuItems["Undo"]
    let redo = app.menuBars.menuItems["Redo"]
    XCTAssertTrue(waitUntilHittable(undo), "Undo lost its built title")
    XCTAssertTrue(undo.isEnabled, "Undo is disabled with an edit to undo")
    XCTAssertTrue(redo.exists, "Redo lost its built title")
    XCTAssertFalse(redo.isEnabled, "Redo is enabled with nothing to redo")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(pollUntil(timeout: 5) { !undo.isHittable }, "the Edit menu never closed")
  }

  /// Catches Cut, Copy, Paste, and Select All that work in the terminal but not in the launcher's
  /// fields. The text is cut from the filter field and pasted back.
  func testEditKeysWorkInTheLauncherField() {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    let field = window.textFields["launcher-filter"]
    XCTAssertTrue(field.appears(timeout: 5))

    app.typeText("zzq")
    app.typeKey("a", modifierFlags: .command)
    app.typeKey("x", modifierFlags: .command)
    XCTAssertTrue(waitFor(field, timeout: 5) { $0.isEmpty })

    app.typeKey("v", modifierFlags: .command)
    XCTAssertTrue(waitFor(field, timeout: 5) { $0 == "zzq" })
  }

  // MARK: A controller's keys

  /// Clicks the middle of the viewer pane, which is the Markdown page and gives it the keyboard.
  /// The page's own accessibility element reports a point at the pane's edge, so a click on it
  /// lands on the pane's gutter and moves no keyboard.
  private func clickPage(in window: XCUIElement) {
    window.descendants(matching: .any)["text-viewer"]
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
  }

  private func errorText(_ run: ScriptRun) -> String {
    (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"
  }

  /// Starts a controller that binds the right arrow, the letter j, and Control-Option-Y, with a
  /// terminal member beside the viewer, and answers its review. The test types into the real panes.
  private func startKeyController(
    named name: String, commands: String? = nil, in app: XCUIApplication
  ) throws -> ScriptRun {
    let run = try startScript(
      keyControllerSource(
        commands: commands
          ?? """
          {:name :next :title "Next Slide" :keys [:right]}
                      {:name :letter :title "Letter" :keys [:j]}
                      {:name :done :title "Done" :keys [:ctrl-opt-y]}
          """,
        names: ["next", "letter", "done"], stop: "done",
        extraPanes: "{:open :terminal :control :remote-controlled}"),
      named: name, in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    return run
  }

  /// Catches a letter bound by a controller that reaches it from a terminal member or from the
  /// viewer's find field. The terminal member keeps the letter and shows it, the find field takes
  /// it, and only the page's own keys reach the controller. A member's page still gives the right
  /// arrow and the Control-Option chord.
  func testAControllersLetterNeverReachesItFromATerminalMemberOrAFindField() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startKeyController(named: "keys-letter", in: app)
    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the page never showed. \(errorText(run))")

    let terminals = window.textViews.matching(identifier: "terminal")

    XCTAssertTrue(
      pollUntil(timeout: 20) { terminals.count == 2 }, "the member terminal never opened")

    let member = terminals.allElementsBoundByIndex.max { $0.frame.minX < $1.frame.minX }!

    member.click()
    app.typeText("echo marker-j\n")
    XCTAssertTrue(
      waitFor(member, timeout: 20) { $0.contains("marker-j") }, "the member terminal lost its keys")

    clickPage(in: window)
    app.typeKey("f", modifierFlags: .command)

    let find = window.descendants(matching: .any)["text-viewer-find"]

    XCTAssertTrue(find.appears(timeout: 10), "Cmd-F did not open the find field")
    app.typeText("j")
    XCTAssertTrue(waitFor(find, timeout: 5) { $0 == "j" }, "the find field lost its letter")

    app.typeKey(.escape, modifierFlags: [])
    clickPage(in: window)
    app.typeKey(.rightArrow, modifierFlags: [])
    app.typeKey("y", modifierFlags: [.control, .option])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8), "next right\ndone ctrl-opt-y\n",
      "a letter reached the controller from a pane that takes typed text")
  }

  /// Catches a controller's right arrow that beats a user's remap onto the plain arrow. With Show
  /// Command Palette remapped onto the right arrow, the arrow opens the palette from the page, the
  /// controller gets nothing, and the status bar names the controller and the key once.
  func testARemapOntoAPlainArrowWinsOverTheControllersKey() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(arguments: [
      "-NSUserKeyEquivalents", #"{"Show Command Palette"="\UF703";}"#,
    ])
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startKeyController(named: "keys-remap", in: app)
    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the page never showed. \(errorText(run))")
    clickPage(in: window)
    app.typeKey(.rightArrow, modifierFlags: [])

    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the remapped arrow did not win")

    let warning = message(in: app)

    XCTAssertTrue(
      waitFor(warning, timeout: 10) {
        $0.contains("Synthetic Keys") && $0.contains("Show Command Palette")
      }, "the dropped key was not reported: \(String(describing: warning.value))")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(palette(in: app)))
    clickPage(in: window)
    app.typeKey("y", modifierFlags: [.control, .option])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8), "done ctrl-opt-y\n",
      "the controller got the arrow that a remap holds")
  }

  /// Catches the viewer's own keys losing to a controller's, and a remap that does not free a key.
  /// Cmd-R is Reload, which is disabled on an inline page, and it still keeps the key from the
  /// controller. With Find remapped off Cmd-F, the controller's Cmd-F reaches it.
  func testTheViewersKeyHoldsWhileDisabledAndAFreedKeyReachesTheController() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(arguments: ["-NSUserKeyEquivalents", #"{"Find…"="@~^f";}"#])
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startKeyController(
      named: "keys-viewer",
      commands: """
        {:name :next :title "Next Slide" :keys [:cmd-r]}
                    {:name :letter :title "Letter" :keys [:cmd-f]}
                    {:name :done :title "Done" :keys [:ctrl-opt-y]}
        """, in: app)
    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the page never showed. \(errorText(run))")
    clickPage(in: window)
    app.typeKey("r", modifierFlags: .command)
    app.typeKey("f", modifierFlags: .command)
    app.typeKey("y", modifierFlags: [.control, .option])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8), "letter cmd-f\ndone ctrl-opt-y\n",
      "a disabled Reload gave up Cmd-R, or the freed Cmd-F did not reach the controller")
  }
}
