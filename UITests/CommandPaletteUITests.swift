import AppKit
import XCTest

/// Drives the command palette in the launched app. Each test proves a contract that only AppKit's
/// key routing, the real menu, and the field editor can show.
///
/// The App Shortcuts remaps use the `-NSUserKeyEquivalents` launch argument. It lands in the app's
/// argument domain, which AppKit reads for menu items the way it reads a remap saved in System
/// Settings.
@MainActor
final class CommandPaletteUITests: UnitermUITestCase {
  private func palette(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette"]
  }

  private func field(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette-field"]
  }

  private func tab(_ index: Int, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["tab-\(index)"]
  }

  private func showPalette(
    in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(
      palette(in: app).appears(timeout: 5), "the palette never showed", file: file,
      line: line)
  }

  /// Catches a Cmd-K that a focused terminal takes, a palette that does not hide on the
  /// same key, and an Escape that leaves the keyboard in the palette. Keys typed after the hide
  /// must reach the terminal.
  func testTheHotkeyTogglesThePaletteAndEscapeReturnsTheKeyboardToTheTerminal() {
    let app = launchApp()
    let terminal = waitForTerminal(in: app)

    showPalette(in: app)

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(palette(in: app)), "the toggle did not hide the palette")

    showPalette(in: app)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(palette(in: app)), "Escape did not hide the palette")

    app.typeText("echo back-in-terminal\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("back-in-terminal") },
      "the terminal did not get the keyboard back")
  }

  /// Catches Command-Up or Command-Down in the open palette that jumps the terminal behind it, hides
  /// the palette, or no longer moves the field's caret.
  func testCommandUpAndCommandDownStayWithThePalettesField() {
    let app = launchApp()
    let terminal = waitForTerminal(in: app)

    app.typeText("seq 100; echo seq-done\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("\nseq-done") })
    let shown = terminal.value as? String

    showPalette(in: app)
    app.typeText("ear")

    app.typeKey(.upArrow, modifierFlags: .command)
    app.typeText("cl")
    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "clear" },
      "Cmd-Up did not move the caret: \(field(in: app).value ?? "")")

    app.typeKey(.downArrow, modifierFlags: .command)
    app.typeText("!")
    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "clear!" },
      "Cmd-Down did not move the caret: \(field(in: app).value ?? "")")

    XCTAssertTrue(palette(in: app).exists, "a jump key hid the palette")
    XCTAssertEqual(terminal.value as? String, shown, "the terminal scrolled")
    XCTAssertFalse(app.descendants(matching: .any)["terminal-command-jump-target"].exists)
  }

  /// Catches a keyword key that the palette takes from the shell while it is closed, or one that
  /// does not fill in its keyword while it is open. The shell's Control-A moves to the start of the
  /// line, so the `e` typed after it completes `echo`. Its Control-K kills the rest of the line, so
  /// the half-typed word after the caret must never run.
  func testKeywordKeysFillInTheirKeywordOnlyWhileThePaletteIsOpen() {
    let app = launchApp(settings: ["appearance": "light"])
    let terminal = waitForTerminal(in: app)

    // The prompt can show before the line editor reads keys, and Control-A typed ahead of it does
    // not move the caret. A finished command proves the line editor is live.
    app.typeText("echo editor-ready\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("\neditor-ready") })

    app.typeText("cho moved-to-start")
    app.typeKey("a", modifierFlags: .control)
    app.typeText("e\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("\nmoved-to-start") },
      "the shell did not get Control-A")

    let afterControlA = terminal.value.map { "\($0)" } ?? ""
    XCTAssertFalse(afterControlA.contains("not found"), "a command failed: \(afterControlA)")

    app.typeText("echo kept-word dropped-word")
    for _ in 0..<"dropped-word".count {
      app.typeKey(.leftArrow, modifierFlags: [])
    }

    app.typeKey("k", modifierFlags: .control)
    app.typeText("\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("\nkept-word") },
      "the shell did not get Control-K")
    XCTAssertFalse(terminal.value.map { "\($0)".contains("\nkept-word dropped-word") } ?? true)

    showPalette(in: app)
    app.typeText("zsh")
    app.typeKey("k", modifierFlags: .control)

    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "kind:" }, "Control-K did not fill in kind:")
    XCTAssertTrue(suggestion("Tabs", in: app).appears(timeout: 5), "kind: did not list its values")
    keepScreenshot("kind-keyword", of: app)

    app.typeKey("a", modifierFlags: .control)

    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "applet:" },
      "Control-A did not fill in applet:")
    XCTAssertTrue(
      suggestion("Terminal", in: app).appears(timeout: 5), "applet: did not list its values")
    keepScreenshot("applet-keyword", of: app)
  }

  private func suggestion(_ title: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(matching: NSPredicate(format: "label == %@", title))
  }

  /// Catches a palette command that does not run on Enter.
  func testTypingFiltersAndEnterRunsTheCommand() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("split right")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(palette(in: app)))
    XCTAssertTrue(
      launcher(in: mainWindow(in: app)).appears(timeout: 5),
      "Split Right did not open a pane")
  }

  /// Catches an Export as SVG the palette leaves out for a canvas pane, or one that does not run
  /// from it. The canvas's driver draws one box, Enter runs the command, and the file is written.
  func testThePaletteListsExportAsSVGForACanvasPaneAndRunsIt() throws {
    let draw = [
      #"{"name":"add","arguments":{"layer":"n","shapes":[{"type":"rect","id":"box","#
        + #""origin":{"x":100,"y":100},"size":{"width":200,"height":100}}]}}"#,
      #"{"name":"commit","arguments":{}}"#,
    ]
    let (app, window, canvas) = try launchCanvasDrawing(draw, shapes: 1)
    let target = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-palette-\(UUID().uuidString).svg")

    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    canvas.click()
    showPalette(in: app)
    app.typeText("export as svg")

    XCTAssertTrue(
      suggestion("Export as SVG\u{2026}", in: app).appears(timeout: 5),
      "the palette does not list Export as SVG for a canvas")

    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(palette(in: app)))

    try answerCanvasExport(with: target, in: window)

    XCTAssertTrue(try CanvasExportFile(contentsOf: target).parsed, "the exported file is not XML")
  }

  /// Catches a palette that still lists the pane-wide revoke as "Revoke Controller". The command
  /// keeps its ID and reads "Revoke All Controllers", and it shows dimmed with no controller.
  func testThePaneWideRevokeCommandReadsRevokeAllControllers() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("revoke")

    XCTAssertTrue(
      suggestion("Revoke All Controllers", in: app).appears(timeout: 5),
      "the palette did not list Revoke All Controllers")
    XCTAssertFalse(suggestion("Revoke Controller", in: app).exists)
  }

  /// Catches Cmd-W that closes the pane, and so the window, while the field has focus.
  func testCommandWInTheFieldDismissesAndClosesNothing() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitUntilGone(palette(in: app)))
    XCTAssertTrue(mainWindow(in: app).exists, "Cmd-W closed the window")
    XCTAssertTrue(mainWindow(in: app).textViews["terminal"].exists)
  }

  /// Catches Cmd-V and Cmd-Z that reach the pane or the window and not the field.
  func testPasteAndUndoEditTheField() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("ab")
    app.typeKey("a", modifierFlags: .command)
    app.typeKey("c", modifierFlags: .command)
    app.typeKey(.rightArrow, modifierFlags: [])
    app.typeKey("v", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "abab" }, "Cmd-V did not paste into the field")

    app.typeKey("z", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "ab" },
      "Cmd-Z did not undo the field's edit, value: \(String(describing: field(in: app).value))")
    XCTAssertTrue(palette(in: app).exists)
    XCTAssertTrue(mainWindow(in: app).textViews["terminal"].exists)
  }

  /// Catches a binding that runs while the palette holds the keyboard, or runs on the field. Cmd-T
  /// hides the palette and then opens the tab in the terminal.
  func testCommandTAfterDismissOpensATabInThePriorPane() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeKey("t", modifierFlags: .command)

    XCTAssertTrue(waitUntilGone(palette(in: app)))
    XCTAssertTrue(tab(1, in: app).appears(timeout: 10), "Cmd-T did not open a tab")
  }

  /// Catches File > Close that takes another path than Cmd-W. With two tabs it closes the
  /// selected one. With the palette up it only dismisses it, as Cmd-W does.
  func testTheCloseMenuItemRunsTheCommandCommandWRuns() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(tab(1, in: app).appears(timeout: 10))
    XCTAssertTrue(
      waitFor(mainWindow(in: app).textViews["terminal"], timeout: 40) { $0.contains("% ") })

    showPalette(in: app)
    app.menuBars.menuItems["Close"].click()

    XCTAssertTrue(waitUntilGone(palette(in: app)))
    XCTAssertTrue(tab(1, in: app).exists, "the menu item closed a tab with the palette up")

    app.menuBars.menuItems["Close"].click()
    XCTAssertTrue(waitUntilGone(tab(1, in: app), timeout: 15), "File > Close did not close the tab")
  }

  /// Catches a remap that loses to the default binding of another item. Cmd-T is New Tab, and the
  /// remapped palette item must win even with the terminal focused.
  func testARemapOntoAnotherBindingWins() {
    let app = launchApp(arguments: ["-NSUserKeyEquivalents", #"{"Show Command Palette"="@t";}"#])
    _ = waitForTerminal(in: app)

    app.typeKey("t", modifierFlags: .command)

    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the remapped key did not win")
    XCTAssertFalse(tab(1, in: app).exists, "New Tab ran instead")
  }

  /// Catches a remap onto a Control chord that the terminal would take as input.
  func testARemapOntoAControlChordReachesUnitermBeforeTheTerminal() {
    let app = launchApp(arguments: ["-NSUserKeyEquivalents", #"{"Show Command Palette"="^g";}"#])
    _ = waitForTerminal(in: app)

    app.typeKey("g", modifierFlags: .control)

    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the terminal took the key")
  }

  // MARK: Filter chips

  private func chip(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette-chip"]
  }

  private func rows(in app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "command-palette-row")
  }

  /// Saves a picture of the window when the run names a folder for it, so a person can read the
  /// palette in light mode. It proves nothing by itself.
  ///
  /// A window screenshot shows whatever is on screen over the window's rectangle, so the app must be
  /// in front first. When it cannot be, the test fails and keeps nothing, rather than keep pixels
  /// that belong to other applications.
  private func keepScreenshot(_ name: String, of app: XCUIApplication) {
    guard waitForForeground(app, activating: true) else {
      XCTFail("uniterm was not frontmost, so no screenshot was taken: \(name)")
      return
    }

    let shot = mainWindow(in: app).screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)

    guard let folder = ProcessInfo.processInfo.environment["UNITERM_UI_SHOTS"] else { return }

    try? shot.pngRepresentation.write(
      to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
  }

  /// Catches a Tab that the field editor takes as a focus move, a Backspace that never reaches the
  /// chip, and a chip that lets commands through. The unit tests call the field's delegate
  /// directly, so only the real field editor shows these keys arrive.
  func testTypingAFilterMakesAChipAndBackspaceRemovesIt() {
    let app = launchApp(settings: ["appearance": "light"])
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("ap")
    XCTAssertTrue(row("applet:", kind: "Tab to complete", in: app).appears(timeout: 5))
    keepScreenshot("1-hint", of: app)

    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(
      waitFor(field(in: app), timeout: 5) { $0 == "applet:" }, "Tab did not complete the hint")
    keepScreenshot("2-applets", of: app)

    app.typeText("ter")
    app.typeKey(.tab, modifierFlags: [])

    XCTAssertTrue(chip(in: app).appears(timeout: 5), "Tab did not make a chip")
    XCTAssertEqual(chip(in: app).label, "Terminal")
    XCTAssertTrue(rows(in: app).firstMatch.appears(timeout: 5))

    for index in 0..<rows(in: app).count {
      let value = rows(in: app).element(boundBy: index).value as? String

      XCTAssertTrue(
        value?.hasPrefix("Terminal tab, ") == true
          || value?.hasPrefix("Terminal command, ") == true,
        "a row of another type got through the chip: \(String(describing: value))")
    }

    keepScreenshot("3-chip", of: app)

    app.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(chip(in: app)), "Backspace did not remove the chip")
    XCTAssertTrue(palette(in: app).exists)

    app.typeText("kind:co")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(chip(in: app).appears(timeout: 5))
    XCTAssertEqual(chip(in: app).label, "Commands")
    keepScreenshot("4-commands", of: app)
  }

  // MARK: Tab search

  private func row(_ title: String, kind: String = "Terminal", in app: XCUIApplication)
    -> XCUIElement
  {
    app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(
        matching: NSPredicate(format: "label == %@ AND value BEGINSWITH %@", title, kind))
  }

  /// Opens the tab that lands at `index` and waits for its shell to show a prompt.
  ///
  /// Every terminal view carries the same identifier, and the first tab's prompt is on screen until
  /// the new tab takes over. So the wait for the new tab to read selected comes first. From then on
  /// the terminal query can match only the new tab's view.
  private func openTab(_ index: Int, in app: XCUIApplication) {
    app.typeKey("t", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(tab(index, in: app), timeout: 15) { $0 == "selected" },
      "the new tab was never selected")

    let terminal = mainWindow(in: app).textViews["terminal"]
    XCTAssertTrue(terminal.appears(timeout: 15))
    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("% ") }, "the new tab never showed a prompt")
  }

  /// Catches a tab list that misses a background tab, a choice that switches the tab but leaves
  /// the keyboard elsewhere, and a row that does not say it is a tab. The first tab sets its title
  /// and then waits, so its prompt cannot reset the title. After the choice, Control-C ends the
  /// wait and the next line must reach that tab's shell.
  func testChoosingABackgroundTabSelectsItAndTheKeyboardFollows() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    app.typeText("printf \"\\033]0;zzq-title\\007\"; sleep 600\n")
    openTab(1, in: app)
    XCTAssertTrue(tab(1, in: app).appears(timeout: 10))

    showPalette(in: app)
    app.typeText("zzq")

    let entry = row("zzq-title", in: app)
    XCTAssertTrue(entry.appears(timeout: 10), "the background tab was not listed")
    XCTAssertEqual(entry.value as? String, "Terminal tab, enabled")

    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(palette(in: app)))
    XCTAssertTrue(
      waitFor(tab(0, in: app), timeout: 10) { $0 == "selected" }, "the tab was not selected")

    app.typeKey("c", modifierFlags: .control)
    app.typeText("echo reached-first-tab\n")
    XCTAssertTrue(
      waitFor(mainWindow(in: app).textViews["terminal"], timeout: 20) {
        $0.contains("reached-first-tab")
      }, "the keyboard did not follow the chosen tab")
  }

  /// Catches a title that reaches a row with its control and bidi characters, so a program could
  /// pose as a command or reorder the text. The title carries an override and an escape.
  func testAProgramTitleShowsNeutralizedAsATab() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    app.typeText("printf \"\\033]0;New\\342\\200\\256 Window\\007\"; sleep 600\n")
    openTab(1, in: app)

    showPalette(in: app)
    app.typeText("new w")

    let entry = row("New Window", in: app)
    XCTAssertTrue(entry.appears(timeout: 10), "the title was not neutralized")
    XCTAssertEqual(entry.value as? String, "Terminal tab, enabled")
    XCTAssertTrue(
      row("New Window", kind: "Command", in: app).exists,
      "the command and the tab of the same name are not told apart")
  }

  /// Catches a row that vanishes or moves while the user reads the list. The second tab titles
  /// itself and exits after a few seconds. Its row stays where it was while the palette is up, and
  /// the next edit to the query lists the window afresh without it.
  func testATabThatClosesWhileThePaletteShowsKeepsItsRowUntilTheQueryChanges() {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    openTab(1, in: app)
    app.typeText("printf \"\\033]0;yyq-title\\007\"; sleep 8; exit\n")
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(waitFor(tab(0, in: app), timeout: 10) { $0 == "selected" })

    showPalette(in: app)
    app.typeText("yyq")
    XCTAssertTrue(row("yyq-title", in: app).appears(timeout: 10))
    keepScreenshot("hold-1-before-close", of: app)

    XCTAssertTrue(waitUntilGone(tab(1, in: app), timeout: 30), "the second tab never exited")
    keepScreenshot("hold-2-after-close", of: app)
    XCTAssertTrue(row("yyq-title", in: app).exists, "the closed tab's row left the open palette")

    app.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(
      waitUntilGone(row("yyq-title", in: app), timeout: 10),
      "the closed tab stayed after the query changed")
    XCTAssertTrue(palette(in: app).exists)
    keepScreenshot("hold-3-after-edit", of: app)
  }

  /// Catches tab commands that the palette leaves out or runs on another tab. With three tabs and
  /// the middle one selected, Close Tabs to the Right closes one tab and Close Other Tabs closes the
  /// other, leaving the selected tab's shell.
  func testTheTabClosesAreCommandsOnTheSelectedTab() {
    let app = launchApp()
    let terminal = waitForTerminal(in: app)

    app.typeText("echo \"FIRST:$((6*7)):\"\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("FIRST:42:") })

    openTab(1, in: app)
    openTab(2, in: app)
    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(waitFor(tab(1, in: app), timeout: 10) { $0 == "selected" })

    showPalette(in: app)
    app.typeText("close tabs to the right")
    XCTAssertTrue(suggestion("Close Tabs to the Right", in: app).appears(timeout: 5))
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(tab(2, in: app)), "the tab to the right stayed")
    XCTAssertTrue(tab(1, in: app).exists)

    showPalette(in: app)
    app.typeText("close other tabs")
    XCTAssertTrue(suggestion("Close Other Tabs", in: app).appears(timeout: 5))
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(tab(1, in: app)), "Close Other Tabs left a tab")
  }

  // MARK: Foreign commands

  private let shell =
    #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
  private let emptyTextViewer = #"{"type":"text-viewer","version":1,"payload":{}}"#
  private let blankBrowser =
    #"{"type":"browser","version":1,"payload":{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}}"#

  /// A text viewer that holds a small Markdown file, so its Reload can run.
  private func loadedTextViewer() throws -> String {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-palette-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent("notes.md")
    try Data("# Notes\n\nA line.\n".utf8).write(to: file)

    return
      #"{"type":"text-viewer","version":1,"payload":{"startDirectory":"\#(folder.path)","path":"\#(file.path)"}}"#
  }

  /// A data viewer that holds a small CSV file, so its Find can run. It has no web content.
  private func loadedDataViewer() throws -> String {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-palette-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent("sales.csv")
    try Data("region,amount\neast,3\nwest,5\n".utf8).write(to: file)

    return
      #"{"type":"data-viewer","version":1,"payload":{"startDirectory":"\#(folder.path)","path":"\#(file.path)"}}"#
  }

  /// Plants a window of the given panes in one split. Pane IDs run from 1 in the order given, and
  /// the split takes the next ID.
  private func plantPanes(_ panes: [String], axis: String = "row", focused: Int = 1) throws {
    let weight = String(format: "%.4f", 1.0 / Double(panes.count))

    let children = panes.enumerated().map { index, applet in
      #"{"weight":\#(weight),"node":{"kind":"pane","id":\#(index + 1),"applet":\#(applet)}}"#
    }.joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":700},\
      "highWaterMark":\(panes.count + 1),"focusedPane":\(focused),
      "tree":{"kind":"split","id":\(panes.count + 1),"axis":"\(axis)","children":[\(children)]}}]}
      """)
  }

  private func pane(_ id: Int, in app: XCUIApplication) -> XCUIElement {
    mainWindow(in: app).groups["pane-\(id)"]
  }

  /// Waits until the pane's frame says it is the palette's target, or says it is not.
  private func waitForOutline(
    _ id: Int, _ expected: Bool, in app: XCUIApplication, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertTrue(
      waitFor(pane(id, in: app), timeout: 10) { $0.contains("palette target") == expected },
      "pane \(id) \(expected ? "never showed" : "kept") the outline: "
        + "\(String(describing: pane(id, in: app).value))", file: file, line: line)
  }

  private func isSelected(_ element: XCUIElement) -> Bool {
    pollUntil(timeout: 5) { element.exists && element.isSelected }
  }

  /// Presses Down until the row is the selected one.
  private func arrow(to row: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<12 {
      if row.exists && row.isSelected { return }

      app.typeKey(.downArrow, modifierFlags: [])
    }

    XCTAssertTrue(isSelected(row), "Down never reached \(row)")
  }

  /// Catches a walk that outlines nothing, outlines the wrong pane, or leaves the outline up after
  /// the selection leaves the foreign row or the palette hides. With a terminal focused and a text
  /// viewer and a browser beside it, the Reload rows are both foreign. The first choice is the
  /// nearer one, Down moves to the other, and Escape clears the outline.
  func testAForeignRowOutlinesItsPane() throws {
    try plantPanes([shell, try loadedTextViewer(), blankBrowser])

    let app = launchApp(settings: ["appearance": "light"])
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("reload")

    let viewerReload = row("Reload", kind: "Text Viewer command", in: app)
    let browserReload = row("Reload", kind: "Browser command", in: app)

    XCTAssertTrue(viewerReload.appears(timeout: 5))
    XCTAssertTrue(browserReload.appears(timeout: 5))
    XCTAssertTrue(
      (viewerReload.value as? String ?? "").contains("runs in Text Viewer 1 of 1"),
      "the row does not name its pane: \(String(describing: viewerReload.value))")

    arrow(to: viewerReload, in: app)
    waitForOutline(2, true, in: app)
    waitForOutline(3, false, in: app)
    XCTAssertEqual(pane(1, in: app).value as? String, "focused")
    keepScreenshot("1-floating-foreign-row-outlined", of: app)

    app.typeKey(.downArrow, modifierFlags: [])
    waitForOutline(3, true, in: app)
    waitForOutline(2, false, in: app)

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(palette(in: app)))
    waitForOutline(3, false, in: app)
    XCTAssertEqual(pane(1, in: app).value as? String, "focused")
  }

  /// Catches an outline that the floating palette's results panel hides. The text viewer sits above
  /// the terminal, so the panel opens over its top edge, and its outline still shows.
  func testTheOutlineShowsOnAPaneUnderTheFloatingPalette() throws {
    try plantPanes([try loadedTextViewer(), shell], axis: "column", focused: 2)

    let app = launchApp(settings: ["appearance": "light"])
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("reload")

    let viewerReload = row("Reload", kind: "Text Viewer command", in: app)

    XCTAssertTrue(viewerReload.appears(timeout: 5))
    arrow(to: viewerReload, in: app)
    waitForOutline(1, true, in: app)

    let covered = pane(1, in: app).frame.intersection(
      app.descendants(matching: .any)["command-palette-results"].frame)

    XCTAssertFalse(covered.isEmpty, "the results panel does not cover the outlined pane")
    keepScreenshot("3-outlined-pane-partly-under-the-palette", of: app)
  }

  /// Keeps the outline on a foreign row's pane for a person to judge, in Light and Dark, under the
  /// floating palette and the docked one, and in Light with the floating palette's results over
  /// the outlined pane. Each picture is its own launch over a planted layout.
  ///
  /// Catches a selected foreign row that outlines no pane or more than one, a terminal that loses
  /// its focus mark to the outline, and results that no longer reach over the pane above them. It
  /// cannot tell whether the outline is drawn, or how it looks.
  func testTheForeignRowOutlineForReview() throws {
    executionTimeAllowance = 120

    for appearance in ["light", "dark"] {
      try plantPanes([shell, try loadedTextViewer(), blankBrowser])
      try keepOutline(
        named: "\(appearance)-floating", settings: ["appearance": appearance], viewer: 2,
        terminal: 1, others: [3])

      try plantPanes([shell, try loadedTextViewer()])
      try keepOutline(
        named: "\(appearance)-docked",
        settings: ["appearance": appearance, "paletteMode": "docked"], viewer: 2, terminal: 1)
    }

    try plantPanes([try loadedTextViewer(), shell], axis: "column", focused: 2)
    try keepOutline(
      named: "light-under-palette", settings: ["appearance": "light"], viewer: 1, terminal: 2,
      coversViewer: true)
  }

  /// Launches over the planted layout, selects the text viewer's Reload from the focused terminal,
  /// and keeps the window once the viewer's pane says it is the palette's target.
  private func keepOutline(
    named name: String, settings: [String: String], viewer: Int, terminal: Int,
    others: [Int] = [], coversViewer: Bool = false
  ) throws {
    let app = launchApp(settings: settings)
    let results = app.descendants(matching: .any)["command-palette-results"]

    _ = waitForTerminal(in: app)

    // A docked palette is always on show, so only its results say that it took the key.
    let opened = settings["paletteMode"] == "docked" ? results : palette(in: app)

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(opened.appears(timeout: 5), "\(name): the palette never showed")
    app.typeText("reload")

    let viewerReload = row("Reload", kind: "Text Viewer command", in: app)

    XCTAssertTrue(viewerReload.appears(timeout: 5), "\(name): the viewer's Reload was not listed")
    arrow(to: viewerReload, in: app)
    waitForOutline(viewer, true, in: app)

    for other in others {
      waitForOutline(other, false, in: app)
    }

    XCTAssertEqual(
      pane(terminal, in: app).value as? String, "focused",
      "\(name): the terminal lost its focus mark")

    if coversViewer {
      XCTAssertFalse(
        pane(viewer, in: app).frame.intersection(results.frame).isEmpty,
        "\(name): the results panel does not cover the outlined pane")
    }

    XCTAssertTrue(
      waitForForeground(app, activating: true),
      "\(name): uniterm was not frontmost, so no screenshot was taken")
    settleForScreenshot()
    keepForReview(mainWindow(in: app), check: "uterm-061-m1-foreign-row-outline", name: name)

    app.terminate()
  }

  /// Catches a list that does not tell a foreign row, an own-type row, and a row with no pane
  /// apart. The text viewer is focused, so its Reload is the own row. The browser's Reload is the
  /// foreign row, and the image viewer's Reload Folder has no pane, so it says why. Both
  /// appearances are kept for a person.
  func testForeignOwnAndNoPaneRowsReadClearlyInLightAndDark() throws {
    for appearance in ["light", "dark"] {
      try plantPanes([try loadedTextViewer(), shell, blankBrowser])

      let app = launchApp(settings: ["appearance": appearance])
      _ = waitForTerminal(in: app)

      showPalette(in: app)
      app.typeText("reload")

      let own = row("Reload", kind: "Text Viewer command", in: app)
      let foreign = row("Reload", kind: "Browser command", in: app)

      XCTAssertTrue(own.appears(timeout: 5))
      XCTAssertTrue(foreign.appears(timeout: 5))

      let dimmed = rows(in: app).matching(
        NSPredicate(format: "value CONTAINS 'No ' AND value CONTAINS 'pane in this window'")
      ).firstMatch

      XCTAssertTrue(dimmed.appears(timeout: 5), "no row says why it cannot run")
      XCTAssertTrue((dimmed.value as? String ?? "").hasSuffix(", disabled"))
      XCTAssertTrue(
        waitForForeground(app, activating: true),
        "uniterm was not frontmost, so no screenshot was taken")
      keepForReview(
        mainWindow(in: app), check: "uterm-061-m1-palette-rows-look", name: appearance)

      app.terminate()
    }
  }

  /// The rows that can run, top to bottom.
  private func enabledRows(in app: XCUIApplication) -> XCUIElementQuery {
    rows(in: app).matching(NSPredicate(format: "value ENDSWITH ', enabled'"))
  }

  /// A point on the screen over the window, which stays put while the list moves under it.
  private func point(over element: XCUIElement, in app: XCUIApplication) -> XCUICoordinate {
    let window = mainWindow(in: app)

    return window.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(
        dx: element.frame.midX - window.frame.minX, dy: element.frame.midY - window.frame.minY))
  }

  /// Catches a click that runs a row the user never saw selected. The pointer rests over an enabled
  /// row that is not the first, then typing sorts the list afresh under it. The row there is not the
  /// selected one, so a click on it only selects it and runs nothing. The test never runs a row.
  ///
  /// A click selects only a row that can run. "s" and then "sp" keep such a row in the second place in
  /// a window with one terminal. The test checks that before it clicks.
  ///
  /// This layout has no web view on purpose. In earlier runs with a browser or a loaded text viewer
  /// in the window, the pointer's move events went to a `SPRoundedWindow` from
  /// `SafariPlatformSupport.framework` at level 101, and the palette's list never saw them. It is
  /// not yet known whether this happens only under test. M2 asks the user to check it by hand.
  func testAClickRunsOnlyTheSelectedRow() throws {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("s")
    XCTAssertTrue(pollUntil(timeout: 5) { enabledRows(in: app).count >= 3 })

    let target = enabledRows(in: app).element(boundBy: 1)
    let spot = CGPoint(x: target.frame.midX, y: target.frame.midY)
    let resting = point(over: target, in: app)

    resting.hover()
    XCTAssertTrue(
      pollUntil(timeout: 5) { enabledRows(in: app).element(boundBy: 1).isSelected },
      "the pointer did not select the row under it")

    app.typeText("p")
    XCTAssertTrue(
      pollUntil(timeout: 5) { enabledRows(in: app).element(boundBy: 0).isSelected },
      "typing did not select the first choice")

    let under = rows(in: app).allElementsBoundByIndex.first { $0.frame.contains(spot) }

    XCTAssertNotNil(under, "no row sits under the pointer")
    XCTAssertFalse(under?.isSelected ?? true, "the row under the pointer is the selected one")
    XCTAssertTrue(
      (under?.value as? String ?? "").hasSuffix(", enabled"),
      "the row under the pointer cannot run, so a click on it selects nothing")

    resting.click()

    XCTAssertTrue(palette(in: app).exists, "the click ran a row that was never selected")
    XCTAssertTrue(
      pollUntil(timeout: 5) { under?.isSelected == true },
      "the click did not select the row under the pointer")
    XCTAssertTrue(palette(in: app).exists)
  }

  /// Catches a pointer that does not select a foreign row, or leaves its outline up when it moves
  /// off. With a terminal focused beside a data viewer, the pointer over Focus Filter selects it and
  /// outlines the viewer. The pointer over the first row selects that row and clears the outline.
  ///
  /// This layout has no web view on purpose. In earlier runs with a browser or a loaded text viewer
  /// in the window, the pointer's move events went to a `SPRoundedWindow` from
  /// `SafariPlatformSupport.framework` at level 101, and the palette's list never saw them. It is
  /// not yet known whether this happens only under test. M2 asks the user to check it by hand.
  func testHoveringAForeignRowSelectsAndOutlinesItAndMovingOffClearsIt() throws {
    try plantPanes([shell, try loadedDataViewer()])

    let app = launchApp()
    _ = waitForTerminal(in: app)

    showPalette(in: app)
    app.typeText("focus")

    let filter = row("Focus Filter", kind: "Data Viewer command", in: app)
    XCTAssertTrue(filter.appears(timeout: 5))
    XCTAssertFalse(
      filter.isSelected, "the foreign row is the first choice, so the test proves nothing")

    filter.hover()

    XCTAssertTrue(isSelected(filter), "the pointer did not select the row")
    waitForOutline(2, true, in: app)

    let first = enabledRows(in: app).element(boundBy: 0)
    first.hover()

    XCTAssertTrue(isSelected(first), "the pointer did not select the first row")
    XCTAssertFalse(filter.isSelected)
    waitForOutline(2, false, in: app)
    XCTAssertTrue(palette(in: app).exists)
  }

  /// Catches Clear Screen that clears the wrong terminal, or none. With a browser focused and a
  /// terminal on each side, Clear Screen from the palette clears the outlined one, the nearer.
  func testClearScreenFromABrowserClearsTheOutlinedTerminal() throws {
    try plantPanes([shell, shell, blankBrowser])

    let app = launchApp()
    let window = mainWindow(in: app)
    let terminals = window.textViews.matching(identifier: "terminal")

    XCTAssertTrue(terminals.element(boundBy: 1).appears(timeout: 20))
    XCTAssertTrue(waitFor(terminals.element(boundBy: 0), timeout: 40) { $0.contains("% ") })
    XCTAssertTrue(waitFor(terminals.element(boundBy: 1), timeout: 40) { $0.contains("% ") })

    // A synthesized key goes nowhere while the app is in the background. This test sees the
    // prompts with its own waits, so it activates the app as `waitForTerminal` does.
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    pane(1, in: app).click()
    app.typeText("echo far-marker\n")
    XCTAssertTrue(
      waitFor(terminals.element(boundBy: 0), timeout: 20) { $0.contains("\nfar-marker") },
      "the farther terminal never showed its marker. \(terminalReport(terminals, in: app))")

    pane(2, in: app).click()
    app.typeText("echo near-marker\n")
    XCTAssertTrue(
      waitFor(terminals.element(boundBy: 1), timeout: 20) { $0.contains("\nnear-marker") },
      "the nearer terminal never showed its marker. \(terminalReport(terminals, in: app))")

    pane(3, in: app).click()
    showPalette(in: app)
    app.typeText("clear screen")

    let clear = row("Clear Screen", kind: "Terminal command", in: app)
    XCTAssertTrue(clear.appears(timeout: 5))
    XCTAssertTrue(isSelected(clear))
    waitForOutline(2, true, in: app)
    waitForOutline(1, false, in: app)

    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(palette(in: app)))
    XCTAssertTrue(
      waitFor(terminals.element(boundBy: 1), timeout: 10) { !$0.contains("near-marker") },
      "the outlined terminal was not cleared")
    XCTAssertTrue(
      terminals.element(boundBy: 0).value.map { "\($0)".contains("far-marker") } ?? false,
      "the farther terminal was cleared")
  }

  /// Which terminal holds the keyboard and how each one's text ends, for typed text that never
  /// showed. Every terminal shares one identifier, so the shared focus report cannot tell them
  /// apart. The failure then says whether the keys reached the other terminal, reached the right
  /// one and went unechoed, or reached none.
  private func terminalReport(_ terminals: XCUIElementQuery, in app: XCUIApplication) -> String {
    let focused = terminals.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
    let focusedFrame = focused.exists ? focused.frame : nil
    var parts: [String] = []

    for index in 0..<terminals.count {
      let terminal = terminals.element(boundBy: index)

      guard terminal.exists else {
        parts.append("Terminal \(index) is gone.")

        continue
      }

      let text = (terminal.value as? String) ?? ""
      let tail = String(text.suffix(160)).debugDescription
      let focus =
        terminal.frame == focusedFrame ? "holds the keyboard" : "does not hold the keyboard"

      parts.append(
        "Terminal \(index) \(focus) at \(Self.text(terminal.frame)), and its text ends \(tail).")
    }

    return (parts + [focusHolders(in: app), appWindows(), focusReport(app)])
      .joined(separator: " ")
  }

  /// Every element in the app that claims keyboard focus, with its type and frame. In one failure a
  /// `CompletionListTableView`, a class name Safari's frameworks use, held focus while a terminal
  /// claimed it too. Its frame against the terminals' and the browser's says which view it serves.
  private func focusHolders(in app: XCUIApplication) -> String {
    let holders = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).allElementsBoundByIndex
    let browser = app.descendants(matching: .any)["browser"]
    var parts = holders.filter(\.exists).map { element in
      let label = element.label.isEmpty ? "" : " labeled '\(element.label)'"
      return
        "'\(element.identifier)' \(element.elementType.rawValue)\(label) at \(Self.text(element.frame))"
    }

    if parts.isEmpty { parts = ["none"] }

    let browserFrame = browser.exists ? Self.text(browser.frame) : "none"

    return "Focus holders: \(parts.joined(separator: "; ")). The browser is at \(browserFrame)."
  }

  /// uniterm's windows on screen, front first, as name, layer, and frame. A completion list is a
  /// window of its own, so its layer and place show who opened it.
  private func appWindows() -> String {
    guard
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
        as? [[String: Any]]
    else { return "The window list is unreadable." }

    let windows = list.compactMap { info -> String? in
      guard info[kCGWindowOwnerName as String] as? String == "uniterm",
        let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
        let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"],
        let height = bounds["Height"]
      else { return nil }

      let name = info[kCGWindowName as String] as? String ?? ""
      let layer = info[kCGWindowLayer as String] as? Int ?? 0
      let frame = Self.text(CGRect(x: x, y: y, width: width, height: height))

      return "'\(name)' layer \(layer) at \(frame)"
    }

    return
      "uniterm's windows, front first: \(windows.isEmpty ? "none" : windows.joined(separator: "; "))."
  }

  private static func text(_ frame: CGRect) -> String {
    "{\(Int(frame.minX)), \(Int(frame.minY)), \(Int(frame.width)) x \(Int(frame.height))}"
  }
}
