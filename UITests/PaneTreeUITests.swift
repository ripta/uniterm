import XCTest

/// Drives the pane tree in the launched app. Each test proves a contract that only AppKit's views,
/// the window server, and real key routing can show.
///
/// Every shell comes from the shared launch helper, so none reads the developer's dotfiles.
@MainActor
final class PaneTreeUITests: UnitermUITestCase {
  /// Catches a split that does not nest and place panes: Cmd-D puts a second pane to the right of
  /// the first, and Cmd-Shift-D puts a third one below the second. Each pane runs its own shell.
  func testSplitsNestAndEachPaneRunsAShell() {
    let app = launchApp(settings: ["appearance": "light"])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: window))
    openPane(in: app, keys: "d", modifiers: [.command, .shift])
    XCTAssertTrue(waitForPaneCount(3, in: window))

    let panes = panesInReadingOrder(in: window)
    let one = panes[0].frame
    let two = panes[1].frame
    let three = panes[2].frame

    XCTAssertGreaterThanOrEqual(two.minX, one.maxX, "the second pane is not right of the first")
    XCTAssertGreaterThanOrEqual(three.minY, two.maxY - 1, "the third pane is not below the second")
    XCTAssertEqual(three.minX, two.minX, accuracy: 2)
    XCTAssertEqual(window.textViews.matching(identifier: "terminal").count, 3)

    for pane in panes {
      XCTAssertTrue(
        waitFor(pane.textViews["terminal"], timeout: 40) { $0.contains("% ") },
        "a pane never showed a prompt")
    }

    // A person judges the focus ring and the dividers in these two screenshots.
    let check = "uterm-001-m3-focus-ring-dividers"

    settleForScreenshot()
    keepForReview(window, check: check, name: "light-nested-panes")

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: check, name: "dark-nested-panes")
  }

  /// Catches a Zoom Pane key that ignores the user's remapped menu key, a zoom that leaves the
  /// other pane on screen, and an unzoom that leaves the panes at other frames. Zoom uses the
  /// remapped menu key and restores the original pane frames.
  func testZoomPaneRemapHidesAndRestoresTheOtherPane() {
    let app = launchApp(arguments: [
      "-NSUserKeyEquivalents", #"{"Zoom Pane"="@~^j";}"#,
    ])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: window))

    let first = window.groups["pane-1"]
    let second = window.groups["pane-2"]
    let initialWidth = second.frame.width
    let zoomMark = window.descendants(matching: .any)["status-other-panes-hidden"]
    let remapped: XCUIElement.KeyModifierFlags = [.command, .option, .control]

    app.typeKey("j", modifierFlags: remapped)
    XCTAssertTrue(zoomMark.appears(timeout: 5))
    XCTAssertTrue(waitUntilGone(first))
    XCTAssertGreaterThan(second.frame.width, initialWidth)

    app.typeKey("j", modifierFlags: remapped)
    XCTAssertTrue(waitUntilGone(zoomMark))
    XCTAssertTrue(first.appears(timeout: 5))
    XCTAssertEqual(second.frame.width, initialWidth, accuracy: 1)
  }

  /// Catches a controller zoom that leaves the keyboard in a pane it hid, when the zoom lands as
  /// the user answers the script's review. A script opens two terminals, so the second holds the
  /// keyboard, then zooms the first. The review panel is usually the key window at that moment, so
  /// the main window gives the zoomed pane the keyboard when it becomes key again. The first fills
  /// the window, the others are hidden, and a line typed afterwards runs in the first.
  func testAControllerZoomThatLandsDuringTheReviewGivesTheZoomedPaneTheKeyboard() throws {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      """
      (declare-permissions {:name "Zoom Probe"}
        {:kind :pane-control}
        {:kind :pane-zoom})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :terminal :control :remote-controlled}
                      {:open :terminal :control :remote-controlled}]}))

      (def [_ zoomed _] (layout :panes))

      (print (get (uniterm/zoom-pane (zoomed :pane-id)) :outcome))
      """, named: "zoom-probe", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errors)
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "zoomed", errors)

    try expectKeyboardInTheZoomedPane(in: app, after: errors)
  }

  /// Catches a controller zoom that lands under a sheet and never gives the zoomed pane the
  /// keyboard once the sheet is answered, and a sheet whose answer goes missing when a zoom hides
  /// the pane it asked about.
  ///
  /// A script opens two terminals and waits for a file. The second terminal runs a program, and
  /// Cmd-W on it raises the close question as a sheet. The test writes the file only then, so the
  /// zoom of the first terminal cannot land before the sheet is up. Close Pane closes the hidden
  /// second terminal, the zoom stays, and a line typed afterwards runs in the first.
  ///
  /// A zoomed window hides its other panes from accessibility, so the close is read after the test
  /// ends the zoom. It cannot prove the order of the sheet's end and the close.
  func testAControllerZoomThatLandsUnderASheetGivesTheZoomedPaneTheKeyboard() throws {
    let release = scratch + "-zoom-release"

    addTeardownBlock { try? FileManager.default.removeItem(atPath: release) }

    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    // A declared file reads no disk without the capability. The loop is the script's poll for the
    // test's signal, as `pollUntil` is the test's.
    let run = try startScript(
      """
      (declare-permissions {:name "Zoom Probe"}
        {:kind :pane-control}
        {:kind :pane-zoom}
        {:kind :capability :name :fs-read})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :terminal :control :remote-controlled}
                      {:open :terminal :control :remote-controlled}]}))

      (def [_ zoomed _] (layout :panes))

      (while (nil? (os/stat "\(release)")) (os/sleep 0.05))

      (print (get (uniterm/zoom-pane (zoomed :pane-id)) :outcome))
      """, named: "zoom-sheet", allowing: ["fs-read"], in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    func errors() -> String {
      (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"
    }

    XCTAssertTrue(
      waitForPaneCount(3, in: window), "the layout opened another number of panes. \(errors())")

    let panes = panesInReadingOrder(in: window)
    let zoomedID = panes[1].identifier
    let closingID = panes[2].identifier
    let closing = window.groups[closingID].textViews["terminal"]

    XCTAssertTrue(
      waitFor(closing, timeout: 40) { $0.contains("% ") }, "the second terminal has no prompt")
    XCTAssertTrue(
      waitFor(window.groups[zoomedID].textViews["terminal"], timeout: 40) { $0.contains("% ") },
      "the first terminal has no prompt")

    closing.click()
    XCTAssertTrue(waitForValue("focused", of: window.groups[closingID]))

    // The program prints the marker itself, so the marker shows only once it runs in the
    // foreground, and the close has something to ask about.
    app.typeText("sh -c \"echo ready-$((40+2)); exec sleep 300\"\n")
    XCTAssertTrue(
      waitFor(closing, timeout: 20) { $0.contains("ready-42") },
      "the program never started. \(focusReport(app))")

    app.typeKey("w", modifierFlags: .command)

    let sheet = window.sheets.firstMatch

    XCTAssertTrue(sheet.appears(timeout: 10), "closing a pane with a running program never asked")
    XCTAssertTrue(sheet.buttons["Close Pane"].exists, "the sheet is not the close question")
    XCTAssertFalse(
      window.descendants(matching: .any)["status-other-panes-hidden"].exists,
      "the zoom landed before the sheet was up")

    try write("go\n", to: release)

    let zoomMark = window.descendants(matching: .any)["status-other-panes-hidden"]

    XCTAssertTrue(
      zoomMark.appears(timeout: 20), "the zoom never landed under the sheet. \(errors())")
    XCTAssertTrue(sheet.exists, "the zoom took the sheet down")
    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errors())
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "zoomed", errors())

    sheet.buttons["Close Pane"].click()
    XCTAssertTrue(waitForNoSheet(in: window), "the sheet stayed after its answer")

    try expectKeyboardInTheZoomedPane(in: app, after: errors())
    XCTAssertEqual(paneGroups(in: window).firstMatch.identifier, zoomedID)

    app.menuBars.menuBarItems["View"].click()
    app.menuBars.menuItems["Zoom Pane"].click()

    XCTAssertTrue(waitUntilGone(zoomMark), "Zoom Pane did not end the zoom")
    XCTAssertTrue(
      waitForPaneCount(2, in: window),
      "Close Pane did not close exactly the pane it asked about. The window holds "
        + "\(paneGroups(in: window).allElementsBoundByIndex.map(\.identifier))")
    XCTAssertFalse(window.groups[closingID].exists, "the pane the sheet asked about stayed open")
    XCTAssertTrue(window.groups[zoomedID].exists, "the zoomed pane closed")
    XCTAssertTrue(window.groups["pane-1"].exists, "the source pane closed")
  }

  /// Starts a declared script as the shared `startScript` does, with `--allow` for each capability
  /// in `capabilities`. The file must declare each one.
  private func startScript(
    _ source: String, named name: String, allowing capabilities: [String], in app: XCUIApplication
  ) throws -> ScriptRun {
    let command = try bundledCommand()
    let script = scratch + "-\(name).janet"
    let shell = scratch + "-\(name).sh"
    let run = ScriptRun(
      status: scratch + "-\(name).status", output: scratch + "-\(name).out",
      errors: scratch + "-\(name).err")
    let flags = capabilities.map { "--allow \($0) " }.joined()

    try write(source, to: script)
    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run \(flags)--socket "\(testSocket)" "\(script)" > "\(run.output)" 2> "\(run.errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(run.status)"
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, run.status, run.output, run.errors] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    return run
  }

  /// Catches a controller zoom that leaves the keyboard in a pane it hid, when the main window is
  /// key. A script opens a terminal and a text viewer and declares a key. The user clicks the
  /// viewer, so it holds the keyboard, and presses the key. The script zooms the terminal. The
  /// viewer is hidden, and a line typed afterwards runs in the terminal.
  func testAControllerZoomInTheKeyWindowTakesTheKeyboardFromTheViewer() throws {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      """
      (declare-permissions {:name "Zoom Probe"}
        {:kind :pane-control}
        {:kind :pane-zoom}
        {:kind :controller-commands
         :commands [{:name :zoom :title "Zoom Terminal" :keys [:ctrl-opt-y]}]})

      (import uniterm)

      (def reader (uniterm/command-events))
      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :terminal :control :remote-controlled}
                      {:open :text-viewer :control :remote-controlled}]}))

      (def [_ terminal viewer] (layout :panes))

      (uniterm/send-command
        (viewer :tab-id) :text-viewer [0 0] :show-markdown {:text "# Probe\\n\\nBody.\\n"})

      (defn zoom [event]
        (print (get (uniterm/zoom-pane (terminal :pane-id)) :outcome))
        (flush))

      (uniterm/each-command reader {:zoom zoom} :zoom)
      """, named: "zoom-key", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"
    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the page never showed. \(errors)")
    XCTAssertTrue(waitForPaneCount(3, in: window), "the layout opened another number of panes")

    window.descendants(matching: .any)["text-viewer"]
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    app.typeKey("y", modifierFlags: [.control, .option])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errors)
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "zoomed", errors)

    try expectKeyboardInTheZoomedPane(in: app, after: errors)
  }

  /// Expects the zoom mark, a window that shows one pane that has the focus mark, and a typed line
  /// that runs in that pane's shell.
  private func expectKeyboardInTheZoomedPane(in app: XCUIApplication, after errors: String) throws {
    let window = app.windows["main-window"]
    let zoomMark = window.descendants(matching: .any)["status-other-panes-hidden"]

    XCTAssertTrue(zoomMark.appears(timeout: 10), "the zoom never showed. \(errors)")
    XCTAssertTrue(waitUntilGone(window.groups["pane-1"]), "the source pane stayed on screen")
    XCTAssertTrue(waitForPaneCount(1, in: window), "a hidden pane stayed on screen")

    let pane = paneGroups(in: window).firstMatch

    XCTAssertTrue(
      waitForValue("focused", of: pane), "the zoomed pane never took focus. \(focusReport(app))")

    app.typeText("echo \"K:$((6*7)):\"\n")
    XCTAssertTrue(
      waitFor(pane.textViews["terminal"], timeout: 40) { $0.contains("K:42:") },
      "the line typed after the zoom never reached the zoomed pane. \(focusReport(app))")
  }

  /// Catches focus that does not follow the keyboard: the new pane is focused, Cmd-Option-Left
  /// and Cmd-Option-Right move between panes, Cmd-[ and Cmd-] walk the order, and typed text
  /// reaches only the focused pane's shell.
  func testFocusMovesWithTheKeyboardAndInputReachesOnlyTheFocusedPane() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    let one = window.groups["pane-1"]
    let two = window.groups["pane-2"]
    XCTAssertTrue(two.appears(timeout: 20))
    XCTAssertTrue(waitFor(two.textViews["terminal"], timeout: 40) { $0.contains("% ") })
    XCTAssertEqual(two.value as? String, "focused")
    XCTAssertEqual(one.value as? String, "unfocused")

    app.typeKey(.leftArrow, modifierFlags: [.command, .option])
    XCTAssertTrue(waitForValue("focused", of: one))
    XCTAssertTrue(waitForValue("unfocused", of: two))

    app.typeText("echo \"L:$((6*7)):\"\n")
    XCTAssertTrue(
      waitFor(one.textViews["terminal"], timeout: 20) { $0.contains("L:42:") },
      "the typed line never reached the focused pane. \(focusReport(app))")
    XCTAssertFalse((two.textViews["terminal"].value as? String ?? "").contains("L:42:"))

    app.typeKey(.rightArrow, modifierFlags: [.command, .option])
    XCTAssertTrue(waitForValue("focused", of: two))

    app.typeKey("[", modifierFlags: .command)
    XCTAssertTrue(waitForValue("focused", of: one))

    app.typeKey("]", modifierFlags: .command)
    XCTAssertTrue(waitForValue("focused", of: two))
  }

  /// Catches the vertical focus keys not reaching uniterm while a terminal is focused. After
  /// Cmd-Shift-D the new pane is below the first. Cmd-Option-Up moves focus to the first pane and
  /// Cmd-Option-Down moves it back. The horizontal keys and Cmd-[ and Cmd-] are covered above.
  func testVerticalFocusKeysReachUnitermFromAFocusedTerminal() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: [.command, .shift])
    let one = window.groups["pane-1"]
    let two = window.groups["pane-2"]
    XCTAssertTrue(two.appears(timeout: 20))
    XCTAssertTrue(waitFor(two.textViews["terminal"], timeout: 40) { $0.contains("% ") })
    XCTAssertTrue(waitForValue("focused", of: two))

    app.typeKey(.upArrow, modifierFlags: [.command, .option])
    XCTAssertTrue(waitForValue("focused", of: one))

    app.typeKey(.downArrow, modifierFlags: [.command, .option])
    XCTAssertTrue(waitForValue("focused", of: two))
  }

  /// Catches a click that does not move the focus mark: clicking the first pane's terminal
  /// focuses it.
  func testClickingAPaneFocusesIt() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    let one = window.groups["pane-1"]
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20))
    XCTAssertTrue(waitForValue("unfocused", of: one))

    one.textViews["terminal"].click()

    XCTAssertTrue(waitForValue("focused", of: one))
  }

  /// Catches a divider that cannot be dragged: dragging it 100 points right grows pane 1 by about
  /// 100 and shrinks pane 2 by the same amount.
  func testDraggingADividerResizesThePanesOnBothSides() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20))

    let divider = app.descendants(matching: .any)["divider-1-2"]
    XCTAssertTrue(divider.appears(timeout: 5))

    let before1 = window.groups["pane-1"].frame.width
    let before2 = window.groups["pane-2"].frame.width

    let center = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: 100, dy: 0)))

    XCTAssertEqual(window.groups["pane-1"].frame.width - before1, 100, accuracy: 8)
    XCTAssertEqual(before2 - window.groups["pane-2"].frame.width, 100, accuracy: 8)
  }

  /// Catches a close that leaves a hole or kills the window: Cmd-W closes the focused pane, the
  /// window stays, and the first pane takes the whole width again.
  func testClosingAPaneGivesItsSpaceToTheNeighbor() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    let whole = window.groups["pane-1"].frame.width

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20))
    XCTAssertLessThan(window.groups["pane-1"].frame.width, whole - 100)
    XCTAssertTrue(
      waitFor(window.groups["pane-2"].textViews["terminal"], timeout: 40) { $0.contains("% ") })

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(window.groups["pane-2"].disappears(timeout: 15))
    XCTAssertTrue(window.exists)
    XCTAssertEqual(window.groups["pane-1"].frame.width, whole, accuracy: 2)
  }

  /// Catches an undo that does not reopen the pane where it was: after Cmd-W closes the second
  /// pane, no segment promises a kept session, and Cmd-Shift-T opens a new pane beside pane 1. The
  /// old ID is retired, so the reopened pane is pane 4, and it runs a fresh shell.
  func testReopenBringsBackTheClosedPaneFromItsDescription() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(
      window.groups["pane-2"].appears(timeout: 20),
      "the split never opened a second pane. \(focusReport(app))")
    XCTAssertTrue(
      waitFor(window.groups["pane-2"].textViews["terminal"], timeout: 40) { $0.contains("% ") })

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15))
    XCTAssertFalse(window.staticTexts["status-grace"].exists)

    app.typeKey("t", modifierFlags: [.command, .shift])

    XCTAssertTrue(
      window.groups["pane-4"].appears(timeout: 15), "Cmd-Shift-T never reopened it")
    XCTAssertFalse(window.groups["pane-2"].exists, "the retired ID came back")
    XCTAssertTrue(waitForPaneCount(2, in: window))
    XCTAssertGreaterThan(window.groups["pane-4"].frame.minX, window.groups["pane-1"].frame.minX)
    XCTAssertTrue(
      waitFor(window.groups["pane-4"].textViews["terminal"], timeout: 40) { $0.contains("% ") })
  }

  /// Catches a Cmd-Z that still reopens panes. After Cmd-W closes the second pane, Cmd-Z leaves it
  /// closed. Cmd-Shift-T then brings it back, so the pane was there to reopen all along.
  func testCommandZLeavesAClosedPaneClosed() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20))

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15))

    app.typeKey("z", modifierFlags: .command)

    XCTAssertFalse(
      window.groups["pane-4"].appears(timeout: 3), "Cmd-Z reopened the closed pane")
    XCTAssertTrue(waitForPaneCount(1, in: window))

    app.typeKey("t", modifierFlags: [.command, .shift])

    XCTAssertTrue(window.groups["pane-4"].appears(timeout: 15))
  }

  /// Catches a window that can shrink past its panes. With three panes in a row the minimum is
  /// 3 * 200 + 2 * 5 = 610 wide. A drag that asks for far less stops there, and no pane is
  /// narrower than 200.
  func testShrinkingTheWindowStopsAtTheTreesMinimum() {
    let app = launchApp()
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: window))
    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(3, in: window))

    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(
      CGVector(dx: -2, dy: -2))
    corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: -700, dy: 0)))

    XCTAssertEqual(window.frame.width, 610, accuracy: 2)
    for pane in panesInReadingOrder(in: window) {
      XCTAssertGreaterThanOrEqual(pane.frame.width, 199, "a pane is narrower than its minimum")
    }
  }

  /// Catches a split that is refused silently: with three panes in a row, a fourth does not fit.
  /// The status bar says so, and no launcher opens.
  func testASplitThatDoesNotFitIsRefusedWithAMessage() {
    let app = launchApp(settings: ["appearance": "light"])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: window))
    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(3, in: window))

    app.typeKey("d", modifierFlags: .command)

    let message = window.staticTexts["status-message"]
    XCTAssertTrue(waitFor(message, timeout: 5) { $0.contains("not enough room") })

    // The message leaves after about 5 seconds, so the screenshot is taken at once.
    keepForReview(window, check: "uterm-001-m9-split-refused-warning", name: "light-split-refused")

    XCTAssertFalse(launcher(in: window).exists)
    XCTAssertEqual(paneGroups(in: window).count, 3)
  }

  // MARK: Helpers

  private func paneGroups(in window: XCUIElement) -> XCUIElementQuery {
    window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'"))
  }

  /// Waits for the number of pane groups, never for an ID. The allocator numbers splits too, so
  /// the third pane of a window is pane 4. Only the first split is certain to make pane 2.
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

  /// The pane groups from left to right, and top to bottom where they share a left edge.
  private func panesInReadingOrder(in window: XCUIElement) -> [XCUIElement] {
    paneGroups(in: window).allElementsBoundByIndex.sorted {
      let a = $0.frame
      let b = $1.frame
      return (a.minX.rounded(), a.minY.rounded()) < (b.minX.rounded(), b.minY.rounded())
    }
  }

  private func waitForValue(_ expected: String, of element: XCUIElement) -> Bool {
    pollUntil(timeout: 10) { (element.value as? String) == expected }
  }
}
