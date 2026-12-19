import AppKit
import XCTest

/// Drives the Pane Inspector in the launched app. Each test proves a contract that only the real
/// window server, the real menu, and a real terminal can show: the panel never takes the keyboard
/// from the pane it inspects, it follows focus across windows, and it shows over a full-screen
/// window.
///
/// The panel exposes `inspector-value-<field>` for each value, `inspector-copy-<field>` for each
/// Copy control, and `inspector-section-<section>` for each heading.
///
/// A remap uses the `-NSUserKeyEquivalents` launch argument, as `ShortcutOwnershipUITests` does.
@MainActor
final class PaneInspectorUITests: UnitermUITestCase {
  private func anyElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func panel(in app: XCUIApplication) -> XCUIElement {
    anyElement("inspector-section-pane", in: app)
  }

  /// Clicks an element of the panel's scrolling content, whose sections can run past its visible
  /// part.
  private func clickInPanel(_ element: XCUIElement, in app: XCUIApplication) {
    let shown = app.windows["pane-inspector"]

    clickInScrollView(element, scroller: shown.scrollViews.firstMatch, in: shown)
  }

  private func value(_ field: String, in app: XCUIApplication) -> String {
    let element = anyElement("inspector-value-\(field)", in: app)

    return element.exists ? (element.value as? String ?? element.label) : ""
  }

  private func waitForValue(_ field: String, in app: XCUIApplication, _ test: (String) -> Bool)
    -> Bool
  {
    pollUntil(timeout: 10) { test(self.value(field, in: app)) }
  }

  private func openFromWindowMenu(in app: XCUIApplication) {
    app.menuBars.menuBarItems["Window"].click()
    app.menuBars.menuItems["Pane Inspector"].click()
  }

  /// A pasteboard of the test's own, which the app writes through `UNITERM_TEST_INSPECTOR_PASTEBOARD`.
  /// No test reads or writes the general pasteboard.
  private func makePasteboard() -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))

    addTeardownBlock { board.releaseGlobally() }

    return board
  }

  private func launchInspecting(
    pasteboard: NSPasteboard? = nil, arguments: [String] = [],
    environment extra: [String: String] = [:]
  ) -> XCUIApplication {
    var environment = extra

    if let pasteboard {
      environment["UNITERM_TEST_INSPECTOR_PASTEBOARD"] = pasteboard.name.rawValue
    }

    return launchApp(environment: environment, arguments: arguments)
  }

  /// Opens the panel with the main window narrowed until the panel covers none of it. The panel
  /// opens at the screen's top right, and on CI's 1024-point screen it covers the right half of the
  /// window. XCUITest then sends a click aimed at a pane there to the panel instead, so a test that
  /// clicks a pane under it never reaches the pane.
  ///
  /// The window's resize corner lies under the panel too, so the panel is closed while the window
  /// narrows, then opened again where it was.
  private func openPanelClearOf(_ window: XCUIElement, in app: XCUIApplication) {
    let shown = app.windows["pane-inspector"]

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the menu item did not open the panel")

    let placed = shown.frame

    guard window.frame.intersects(placed) else { return }

    openFromWindowMenu(in: app)
    XCTAssertTrue(waitUntilGone(panel(in: app)), "the menu item did not close the panel")

    resize(window, toWidth: placed.minX - window.frame.minX - 8)
    XCTAssertTrue(
      pollUntil(timeout: 5) { !window.frame.intersects(placed) },
      "the window \(window.frame) still reaches under the panel's place \(placed)")

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the menu item did not reopen the panel")
    XCTAssertFalse(
      window.frame.intersects(shown.frame),
      "the panel reopened at \(shown.frame), over the window \(window.frame)")
  }

  /// Catches a menu item that does not open the panel, one whose title changes with the panel's
  /// state, and a palette command that is missing or does not toggle. Both routes open and close the
  /// one panel. The item keeps its title either way, since a user's App Shortcuts remap matches the
  /// title.
  func testTheWindowMenuAndThePaletteOpenAndCloseThePanel() {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)

    XCTAssertFalse(panel(in: app).exists, "the panel showed before it was asked for")

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the menu item did not open the panel")
    XCTAssertEqual(value("type", in: app), "terminal")

    app.menuBars.menuBarItems["Window"].click()
    XCTAssertTrue(
      app.menuBars.menuItems["Pane Inspector"].exists, "the item's title changed while open")
    app.menuBars.menuItems["Pane Inspector"].click()
    XCTAssertTrue(waitUntilGone(panel(in: app)), "the menu item did not close the panel")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(anyElement("command-palette", in: app).appears(timeout: 5))
    app.typeText("Pane Inspector")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the palette did not open the panel")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(anyElement("command-palette", in: app).appears(timeout: 5))
    app.typeText("Pane Inspector")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(panel(in: app)), "the palette did not close the panel")
  }

  /// Catches a command that has a default key, and a remap that does not reach the menu item while a
  /// terminal or a web view has the keyboard. With no remap, the chord does nothing. With the item
  /// remapped, the chord opens and closes the panel from a focused terminal, and again from a
  /// focused web view.
  func testARemapOpensThePanelFromATerminalAndFromAWebView() {
    let app = launchInspecting(arguments: [
      "-NSUserKeyEquivalents", #"{"Pane Inspector"="@~^i";}"#,
    ])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let chord: XCUIElement.KeyModifierFlags = [.command, .option, .control]

    app.typeKey("i", modifierFlags: chord)
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the remap did not open the panel")
    app.typeKey("i", modifierFlags: chord)
    XCTAssertTrue(waitUntilGone(panel(in: app)), "the remap did not close the panel")

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(launcher(in: window)))

    let pane = window.groups["pane-2"]
    XCTAssertTrue(pane.appears(timeout: 15), "no browser pane")
    pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).click()

    app.typeKey("i", modifierFlags: chord)
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the remap did not open from a web view")
    XCTAssertEqual(value("type", in: app), "browser")
  }

  /// Catches a panel that stays on the pane it opened on. Opening a pane moves focus to it, and the
  /// panel shows its node ID. Cmd-[ moves focus back and the panel follows. A second window then
  /// takes the keyboard, and the panel shows that window.
  func testThePanelFollowsFocusWithinAWindowAndAcrossWindows() {
    let app = launchInspecting()
    let first = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    let firstPane = value("node", in: app)
    let firstWindow = value("window", in: app)
    XCTAssertFalse(firstPane.isEmpty)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(first.groups["pane-2"].appears(timeout: 20))
    XCTAssertTrue(waitForValue("node", in: app) { $0 != firstPane && !$0.isEmpty }, "no follow")

    let secondPane = value("node", in: app)

    app.typeKey("[", modifierFlags: .command)
    XCTAssertTrue(waitForValue("node", in: app) { $0 == firstPane }, "no follow back")

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)
    XCTAssertTrue(
      waitForValue("window", in: app) { $0 != firstWindow && !$0.isEmpty },
      "the panel stayed on the first window")

    XCTAssertNotEqual(secondPane, firstPane)
  }

  /// Catches a panel that takes the keyboard from the inspected terminal. The terminal program asks
  /// for focus reports with `CSI ? 1004 h` and logs every byte it reads. A typed marker orders what
  /// the terminal heard before the test began. The panel opens, takes a
  /// click on a label, scrolls, and its Copy control copies the node ID onto the test's own
  /// pasteboard. Then a second window opens, which must make the terminal's window resign key and
  /// send exactly one focus-out. That last step is the positive control: the log holds the focus-out
  /// and nothing before it, so a focus event sent by the panel would sit ahead of it.
  func testOpeningClickingScrollingAndCopyingSendNoFocusChangeToTheTerminal() throws {
    let log = scratch + "-focus-log"
    let ready = scratch + "-focus-ready"
    let board = makePasteboard()

    try write(
      """
      printf '\\033[?1004h'
      stty raw -echo
      echo ready > \(ready)
      while :; do dd bs=1 count=1 2>/dev/null | od -An -c >> \(log); done
      """, to: scratch + "-focus.sh")

    let app = launchInspecting(pasteboard: board)
    _ = waitForTerminal(in: app)

    runInTerminal(scratch + "-focus.sh", in: app)
    XCTAssertNotNil(waitForFile(ready), "the focus recorder never started")

    var steps: [String] = []

    func note(_ step: String) {
      let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""

      steps.append(
        "\(step): [\(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))]")
    }

    // The terminal may report the focus it already has as soon as it enables the mode. A typed
    // marker orders every byte before it, so only what follows the marker counts.
    app.typeText("x")
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").contains("x")
      }, "the recorder never read the marker")
    note("marked")

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))
    note("opened")

    clickInPanel(anyElement("inspector-label-title", in: app), in: app)
    note("clicked")

    let scroller = app.windows["pane-inspector"].scrollViews.firstMatch
    XCTAssertTrue(scroller.appears(timeout: 5))
    sendWheel(deltaY: -200, at: scroller, in: app.windows["pane-inspector"])
    note("scrolled")

    let node = value("node", in: app)
    clickInPanel(anyElement("inspector-copy-node", in: app), in: app)
    XCTAssertTrue(
      pollUntil(timeout: 10) { board.string(forType: .string) == node },
      "Copy did not put the node ID on the test's pasteboard")
    note("copied")

    app.typeKey("n", modifierFlags: .command)

    let recorded = pollUntil(timeout: 20) {
      ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").contains("O")
    }
    XCTAssertTrue(
      recorded, "the control never produced a focus-out, so the recorder proves nothing")

    let bytes = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    let normalized = bytes.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let afterMarker = normalized.components(separatedBy: " x ").last ?? normalized

    XCTAssertEqual(
      afterMarker, "033 [ O",
      "the terminal heard a focus change besides the control's. \(steps.joined(separator: "; "))")
  }

  /// Catches a panel that does not join a full-screen window's Space. The window goes full screen,
  /// a remapped key opens the panel, and the panel is on screen with a frame inside the screen.
  func testThePanelShowsOverAFullScreenWindow() {
    let app = launchInspecting(arguments: [
      "-NSUserKeyEquivalents", #"{"Pane Inspector"="@~^i";}"#,
    ])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    window.buttons[XCUIIdentifierFullScreenWindow].click()
    XCTAssertTrue(
      pollUntil(timeout: 20) { window.frame.size.width >= (NSScreen.main?.frame.width ?? 1) - 2 },
      "the window never went full screen")

    app.typeKey("i", modifierFlags: [.command, .option, .control])

    let shown = app.windows["pane-inspector"]
    XCTAssertTrue(shown.appears(timeout: 10), "the panel did not show over the full-screen window")
    XCTAssertTrue(shown.isHittable, "the panel is covered")
    XCTAssertTrue(window.frame.insetBy(dx: -2, dy: -2).intersects(shown.frame))

    keepForReview(shown, check: "pane-inspector", name: "over-full-screen-window")
  }

  /// Keeps a capture of the panel beside a terminal pane, and another beside a browser pane with
  /// two tabs, for a person to judge. The test makes no judgment of the look. It asserts only that
  /// the panel lists the second tab.
  func testReviewCapturesBesideATerminalAndABrowserWithTwoTabs() {
    let app = launchInspecting()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    let shown = app.windows["pane-inspector"]

    keepForReview(shown, check: "pane-inspector", name: "terminal-panel")
    keepForReview(window, check: "pane-inspector", name: "terminal-window")

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(waitForValue("type", in: app) { $0 == "browser" })

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.hasSection(withPrefix: "Tab 2", in: app) },
      "the panel did not list the second tab")

    keepForReview(shown, check: "pane-inspector", name: "browser-two-tabs-panel")
    keepForReview(window, check: "pane-inspector", name: "browser-two-tabs-window")
  }

  private func hasSection(withPrefix prefix: String, in app: XCUIApplication) -> Bool {
    app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", prefix)
    ).firstMatch.exists
  }

  // MARK: Pick mode

  private func pickButton(in app: XCUIApplication) -> XCUIElement {
    anyElement("inspector-pick", in: app)
  }

  private func isPicking(in app: XCUIApplication) -> Bool {
    pickButton(in: app).value as? String == "on"
  }

  private func waitForPicking(_ on: Bool, in app: XCUIApplication) -> Bool {
    pollUntil(timeout: 10) { self.isPicking(in: app) == on }
  }

  private func targetLine(in app: XCUIApplication) -> String {
    let element = anyElement("inspector-target", in: app)

    return element.exists ? (element.value as? String ?? element.label) : ""
  }

  private func section(withPrefix prefix: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
      .firstMatch
  }

  private func tab(_ index: Int, in app: XCUIApplication) -> XCUIElement {
    anyElement("tab-\(index)", in: app)
  }

  private func openTab(_ index: Int, in app: XCUIApplication) {
    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(tab(index, in: app).appears(timeout: 15), "tab \(index) never opened")
    XCTAssertTrue(
      pollUntil(timeout: 20) { self.tab(index, in: app).value as? String == "selected" })
  }

  private func read(_ path: String) -> String {
    ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// What a program that reads its terminal byte by byte heard. A typed marker orders the log.
  private func startRecorder(
    in app: XCUIApplication, modes: String, name: String
  ) throws -> (log: String, marker: (String) -> Bool) {
    let log = scratch + "-\(name)-log"
    let ready = scratch + "-\(name)-ready"

    try write(
      """
      printf '\(modes)'
      stty raw -echo
      echo ready > \(ready)
      while :; do dd bs=1 count=1 2>/dev/null | od -An -c >> \(log); done
      """, to: scratch + "-\(name).sh")

    runInTerminal(scratch + "-\(name).sh", in: app)
    XCTAssertNotNil(waitForFile(ready), "the recorder never started")

    let marker: (String) -> Bool = { text in
      app.typeText(text)

      return pollUntil(timeout: 10) {
        self.read(log).split(separator: " ").contains(Substring(text))
      }
    }

    return (log, marker)
  }

  /// Catches a target button that does nothing, a pick that focuses or follows, and a follow toggle
  /// that does not bring the focused pane back. Two panes, with the second focused. Picking the
  /// first shows it, leaves it unfocused, and turns the pick mode off. The toggle then shows the
  /// focused pane and disables itself.
  func testClickingAPanePicksItWithoutFocusingItAndFollowBringsFocusBack() {
    let app = launchInspecting()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    let firstNode = value("node", in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20))
    XCTAssertTrue(waitForValue("node", in: app) { $0 != firstNode && !$0.isEmpty })

    let secondNode = value("node", in: app)

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app), "the target button did not enter pick mode")

    window.groups["pane-1"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    XCTAssertTrue(waitForValue("node", in: app) { $0 == firstNode }, "the pick did not show pane 1")
    XCTAssertTrue(waitForPicking(false, in: app), "one pick did not end pick mode")
    XCTAssertEqual(value("focused", in: app), "no", "the pick focused the pane")
    XCTAssertEqual(targetLine(in: app), "Showing the picked pane")

    keepForReview(app.windows["pane-inspector"], check: "pane-inspector", name: "after-a-pick")

    let follow = anyElement("inspector-follow", in: app)

    XCTAssertTrue(follow.isEnabled)
    follow.click()

    XCTAssertTrue(
      waitForValue("node", in: app) { $0 == secondNode }, "following did not bring focus back")
    XCTAssertFalse(follow.isEnabled)
    XCTAssertTrue(targetLine(in: app).hasPrefix("Following"))
  }

  /// Catches a tab pick that selects the tab, closes it, or opens its menu. Three tabs with the
  /// third selected. In pick mode a right-click on the first tab opens no menu and leaves pick mode
  /// on, and a click on its close button picks it and closes nothing. The first tab then shows
  /// expanded and picked in the panel, and the selection has not moved.
  func testPickingABackgroundTabExpandsItWithoutSelectingOrClosingIt() {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)
    openTab(1, in: app)
    openTab(2, in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    tab(0, in: app).rightClick()
    XCTAssertFalse(
      app.menuItems["Close Other Tabs"].appears(timeout: 2), "pick mode let the tab's menu open")
    XCTAssertTrue(isPicking(in: app), "a right-click ended pick mode")
    XCTAssertEqual(targetLine(in: app).hasPrefix("Following"), true, "a right-click picked")

    anyElement("tab-close-0", in: app).click()

    XCTAssertTrue(waitForPicking(false, in: app))
    XCTAssertTrue(tab(0, in: app).exists, "the click on the close button closed the tab")
    XCTAssertTrue(tab(2, in: app).exists)
    XCTAssertEqual(targetLine(in: app), "Showing the picked tab")

    let picked = section(withPrefix: "Tab 1 (picked)", in: app)

    XCTAssertTrue(picked.appears(timeout: 10), "the panel did not mark the picked tab")
    XCTAssertEqual(picked.value as? String, "expanded")
    XCTAssertEqual(tab(0, in: app).value as? String, "unselected", "the pick selected the tab")
    XCTAssertEqual(tab(2, in: app).value as? String, "selected")
    XCTAssertEqual(
      section(withPrefix: "Tab 3 (selected)", in: app).value as? String, "expanded")

    keepForReview(
      app.windows["pane-inspector"], check: "pane-inspector", name: "picked-background-tab")
  }

  /// Catches pointer motion, a scroll, a press, or a release that reaches a terminal with mouse
  /// reporting on while pick mode runs. The terminal asks for any-motion reports. Between two typed
  /// markers the pointer hovers, the wheel turns, a right-click lands, and a click-and-drag picks.
  /// The log holds no report. After the pick, hovering and clicking do report, which is the
  /// positive control.
  func testNoMotionScrollPressOrReleaseReachesAMouseReportingTerminalInPickMode() throws {
    let app = launchInspecting()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)
    let recorder = try startRecorder(in: app, modes: #"\033[?1003h\033[?1006h"#, name: "mouse")

    openPanelClearOf(window, in: app)
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    XCTAssertTrue(recorder.marker("z"))

    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).hover()
    sendWheel(deltaY: -200, at: terminal, in: window)
    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    XCTAssertTrue(isPicking(in: app), "a right-click ended pick mode")

    XCTAssertTrue(recorder.marker("p"))

    let before =
      read(recorder.log).components(separatedBy: " z ").last?
      .components(separatedBy: " p").first ?? ""

    XCTAssertFalse(
      before.contains("<"), "motion, a scroll, or a click reached the terminal: \(before)")

    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).press(
      forDuration: 0.2,
      thenDragTo: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)))
    XCTAssertTrue(waitForPicking(false, in: app), "the drag did not end pick mode")
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.targetLine(in: app) == "Showing the picked pane" },
      "the drag did not pick. The panel says: \(targetLine(in: app))")

    XCTAssertTrue(recorder.marker("w"))

    // Pick mode ends with the press. Motion after the release is the pointer moving about with
    // no button down, so only a press, a drag, or a release of the picking click would be wrong.
    let after =
      read(recorder.log).components(separatedBy: " p ").last?
      .components(separatedBy: " w").first ?? ""

    XCTAssertFalse(
      after.contains("< 0 ;"), "the press or the release reached the terminal: \(after)")
    XCTAssertFalse(
      after.contains("< 3 2 ;"), "a drag of the picking click reached the terminal: \(after)")

    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7)).hover()
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.read(recorder.log).contains("< 3 5 ;") },
      "motion never reached the terminal after the pick, so the recorder proves nothing")

    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7)).click()
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.read(recorder.log).contains("< 0 ;") },
      "a click never reached the terminal after the pick")
  }

  /// Catches an Esc that reaches the terminal in pick mode, or one that picks. The button reads on,
  /// Esc turns it off, the target stays as it was, and the terminal read no byte. After it, an Esc
  /// outside pick mode reaches the terminal, which is the positive control.
  func testEscLeavesPickModeAndTheTerminalReadsNoKey() throws {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)

    let recorder = try startRecorder(in: app, modes: "", name: "esc")

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    let node = value("node", in: app)

    XCTAssertTrue(recorder.marker("x"))
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(waitForPicking(false, in: app), "Esc did not leave pick mode")
    XCTAssertEqual(value("node", in: app), node)
    XCTAssertTrue(targetLine(in: app).hasPrefix("Following"), "Esc picked")
    XCTAssertTrue(recorder.marker("y"))

    let between =
      read(recorder.log).components(separatedBy: " x ").last?
      .components(separatedBy: " y").first ?? ""

    XCTAssertFalse(between.contains("033"), "Esc reached the terminal: \(between)")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.read(recorder.log).hasSuffix("033") },
      "Esc outside pick mode never reached the terminal, so the recorder proves nothing")
  }

  /// Catches a pick click that raises or keys the window under it. Two overlapping windows, the
  /// second key and running a program that asks for focus reports. In pick mode a click on the part
  /// of the first window the second leaves bare picks the first window and sends the second no
  /// focus-out. The second keeps the keyboard and stays in front. The panel shows the first window,
  /// which is a pick in another window. The same click outside pick mode keys the first window and
  /// the second logs a focus-out, which is the positive control.
  func testAPickClickOnAWindowThatIsNotKeyLeavesItUnkeyedAndBehind() throws {
    let app = launchInspecting()
    let first = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    let firstWindow = value("window", in: app)

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)
    XCTAssertTrue(waitForValue("window", in: app) { $0 != firstWindow && !$0.isEmpty })

    let second = mainWindow(2, in: app)
    let recorder = try startRecorder(in: app, modes: #"\033[?1004h"#, name: "focus")

    XCTAssertTrue(recorder.marker("x"))

    let bare = second.frame.minX - first.frame.minX

    XCTAssertGreaterThan(bare, 8, "the second window leaves no bare strip of the first")

    let strip = first.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: bare / 2, dy: first.frame.height / 2))

    let overlapPoint = CGPoint(x: second.frame.midX, y: second.frame.midY)
    let beforeClick = frontmostWindowFrame(of: app, at: overlapPoint)

    XCTAssertEqual(
      beforeClick.frame?.minX ?? -1, second.frame.minX, accuracy: 3,
      "the second window starts in front: \(beforeClick.all)")

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    strip.click()

    XCTAssertTrue(waitForPicking(false, in: app), "the click did not pick")
    XCTAssertTrue(
      waitForValue("window", in: app) { $0 == firstWindow },
      "the pick did not show the first window")

    XCTAssertTrue(recorder.marker("y"))

    let between =
      read(recorder.log).components(separatedBy: " x ").last?
      .components(separatedBy: " y").first ?? ""

    XCTAssertFalse(between.contains("O"), "the second window lost the keyboard: \(between)")
    XCTAssertTrue(hasKeyboardFocus(second, in: app), "the second window is no longer key")

    let overlap = CGPoint(x: second.frame.midX, y: second.frame.midY)
    let front = frontmostWindowFrame(of: app, at: overlap)

    XCTAssertNotNil(front.frame, "no window of the app at the overlap: \(front.all)")
    XCTAssertEqual(
      front.frame?.minX ?? -1, second.frame.minX, accuracy: 3,
      "the first window came forward: \(front.all)")
    XCTAssertEqual(front.frame?.minY ?? -1, second.frame.minY, accuracy: 3)

    strip.click()
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.read(recorder.log).hasSuffix("033 [ O") },
      "a plain click on the first window never keyed it, so the recorder proves nothing")
  }

  private func hasKeyboardFocus(_ window: XCUIElement, in app: XCUIApplication) -> Bool {
    window.textViews["terminal"].value(forKey: "hasKeyboardFocus") as? Bool == true
  }

  /// The frame of the front window of the app that holds `point`, and every window there for a
  /// failure message. The list is front first, as owner, layer, and frame.
  private func frontmostWindowFrame(of app: XCUIApplication, at point: CGPoint) -> (
    frame: CGRect?, all: [String]
  ) {
    guard
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
        as? [[String: Any]]
    else { return (nil, []) }

    var found: CGRect?
    var all: [String] = []

    for info in list {
      guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
        let x = (bounds["X"] as? NSNumber)?.doubleValue,
        let y = (bounds["Y"] as? NSNumber)?.doubleValue,
        let width = (bounds["Width"] as? NSNumber)?.doubleValue,
        let height = (bounds["Height"] as? NSNumber)?.doubleValue
      else { continue }

      let frame = CGRect(x: x, y: y, width: width, height: height)

      guard frame.contains(point) else { continue }

      let owner = info[kCGWindowOwnerName as String] as? String ?? "unknown"
      let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1

      all.append("\(owner) layer \(layer) \(frame)")

      if found == nil, layer == 0, owner.lowercased() == "uniterm" { found = frame }
    }

    return (found, all)
  }

  /// Catches an overlay that does not join a full-screen window's Space. In a full-screen window,
  /// pick mode puts a second window of the app over the first at the same frame, and a click on the
  /// pane picks it.
  func testPickModeCoversAFullScreenWindowAndPicksInIt() {
    let app = launchInspecting(arguments: [
      "-NSUserKeyEquivalents", #"{"Pane Inspector"="@~^i";}"#,
    ])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    window.buttons[XCUIIdentifierFullScreenWindow].click()
    XCTAssertTrue(
      pollUntil(timeout: 20) { window.frame.size.width >= (NSScreen.main?.frame.width ?? 1) - 2 },
      "the window never went full screen")

    app.typeKey("i", modifierFlags: [.command, .option, .control])
    XCTAssertTrue(panel(in: app).appears(timeout: 10))
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    let point = CGPoint(x: window.frame.midX, y: window.frame.midY)
    let covering = frontmostWindowFrame(of: app, at: point).all.filter {
      $0.hasPrefix("uniterm layer 0")
    }

    XCTAssertGreaterThanOrEqual(
      covering.count, 2, "no overlay covers the full-screen window: \(covering)")

    window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    XCTAssertTrue(waitForPicking(false, in: app), "a click in the full-screen window did not pick")
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.targetLine(in: app) == "Showing the picked pane" })
  }

  /// Catches an applet's own event monitor acting on a pick click. The map holds a monitor that
  /// focuses its pane on a click and opens its menu on a right-click, and local monitors run in no
  /// promised order. With a terminal focused beside a map, a right-click on the map in pick mode
  /// opens no menu, and a click picks the map and leaves focus on the terminal and the map
  /// unedited.
  func testAMapsOwnMonitorNeverSeesAPickClick() {
    let app = launchInspecting()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("4", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    let mapView = window.descendants(matching: .any)["map-viewer-map"]
    let terminalPane = window.groups["pane-1"]
    let mapPane = window.groups["pane-2"]

    XCTAssertTrue(mapView.appears(timeout: 15), "no map pane")
    terminalPane.textViews["terminal"].click()
    XCTAssertTrue(waitFor(terminalPane, timeout: 10) { $0 == "focused" })

    openPanelClearOf(window, in: app)
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    mapView.rightClick()
    XCTAssertFalse(
      app.menuItems["Add Pin Here"].appears(timeout: 2), "the map's menu opened in pick mode")
    XCTAssertTrue(isPicking(in: app), "a right-click ended pick mode")

    mapView.click()

    XCTAssertTrue(waitForPicking(false, in: app))
    XCTAssertTrue(waitForValue("type", in: app) { $0 == "map-viewer" }, "the map was not picked")
    XCTAssertEqual(terminalPane.value as? String, "focused", "the pick moved focus")
    XCTAssertEqual(mapPane.value as? String, "unfocused", "the map took focus")
    XCTAssertFalse(
      (window.descendants(matching: .any)["map-viewer"].value as? String ?? "").contains("edited"),
      "a click edited the map")
  }

  /// Catches a click in the panel that pick mode takes, and a click on a window with no pane that
  /// picks something. A section heading in the panel toggles in pick mode, and the Controllers
  /// window, which holds no pane, picks nothing and leaves pick mode on.
  func testThePanelStaysLiveInPickModeAndAPanelessWindowPicksNothing() {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    let heading = anyElement("inspector-section-description", in: app)

    XCTAssertTrue(heading.exists)

    app.menuBars.menuBarItems["Window"].click()
    app.menuBars.menuItems["Controllers & Permissions\u{2026}"].click()

    let controllers = app.windows["Controllers & Permissions"]

    XCTAssertTrue(controllers.appears(timeout: 10), "the Controllers window never opened")
    controllers.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    XCTAssertTrue(isPicking(in: app), "a click on a window with no pane ended pick mode")
    XCTAssertTrue(targetLine(in: app).hasPrefix("Following"), "a paneless window picked")

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(false, in: app), "the panel's own button did not answer")
  }

  /// Catches a pick mode that outlives what should end it. The app going inactive ends it. So does
  /// closing the panel. So does closing the window under the pointer.
  func testPickModeEndsWhenTheAppDeactivatesThePanelClosesOrTheWindowUnderThePointerCloses() throws
  {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    try bringOtherAppForward()
    XCTAssertTrue(
      pollUntil(timeout: 20) { app.state == .runningBackground }, "the app never went inactive")

    app.activate()
    XCTAssertTrue(waitForForeground(app, activating: true))
    XCTAssertTrue(panel(in: app).appears(timeout: 10), "the panel did not return")
    XCTAssertTrue(waitForPicking(false, in: app), "pick mode survived the app going inactive")

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))

    app.windows["pane-inspector"].buttons[XCUIIdentifierCloseWindow].click()
    XCTAssertTrue(waitUntilGone(panel(in: app)))
    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))
    XCTAssertTrue(waitForPicking(false, in: app), "pick mode survived the panel closing")

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    let second = mainWindow(2, in: app)

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))
    second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).hover()
    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitUntilGone(second, timeout: 15), "the second window stayed open")
    XCTAssertTrue(
      waitForPicking(false, in: app), "pick mode survived the window under the pointer closing")
  }

  /// Catches a picked pane that moves the panel to another when it closes, and a picked tab that
  /// takes its pane with it. Picking the focused second pane and closing it shows it gone, with the
  /// target unchanged. Picking a background tab and closing it shows the tab gone, and the pane's
  /// own fields stay.
  func testAPickedPaneOrTabThatClosesShowsAsGone() {
    let app = launchInspecting()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    openPanelClearOf(window, in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20))

    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))
    window.groups["pane-2"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    XCTAssertTrue(waitForPicking(false, in: app))

    app.typeKey("w", modifierFlags: .command)

    let state = anyElement("inspector-state", in: app)

    XCTAssertTrue(state.appears(timeout: 15), "the closed pane did not show as gone")
    XCTAssertTrue((state.value as? String ?? "").hasPrefix("The inspected pane is gone"))
    XCTAssertEqual(targetLine(in: app), "Showing the picked pane")
    XCTAssertEqual(value("node", in: app), "", "the panel moved to another pane")

    anyElement("inspector-follow", in: app).click()
    XCTAssertTrue(waitForValue("type", in: app) { $0 == "terminal" })
    XCTAssertTrue(
      waitFor(terminal, timeout: 10) { $0.contains("% ") }, "the surviving pane lost its prompt")

    openTab(1, in: app)
    pickButton(in: app).click()
    XCTAssertTrue(waitForPicking(true, in: app))
    tab(0, in: app).click()
    XCTAssertTrue(waitForPicking(false, in: app))
    XCTAssertTrue(section(withPrefix: "Tab 1 (picked)", in: app).appears(timeout: 10))

    anyElement("tab-close-0", in: app).click()

    let gone = anyElement("inspector-value-picked-tab-gone-note", in: app)

    XCTAssertTrue(gone.appears(timeout: 15), "a closed picked tab did not show as gone")
    XCTAssertEqual(gone.value as? String, "The picked tab is gone")
    XCTAssertEqual(value("type", in: app), "terminal", "the pane's fields went with the tab")
  }

  // MARK: Applet sections

  /// The cell of an applet's value. A tab-level value has the tab's section in its identifier, so
  /// the test matches the end of it.
  private func appletCell(_ suffix: String, tab: Bool, in app: XCUIApplication) -> XCUIElement {
    let predicate =
      tab
      ? NSPredicate(
        format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "inspector-value-tab-",
        "-applet-\(suffix)")
      : NSPredicate(format: "identifier == %@", "inspector-value-applet-\(suffix)")

    return app.descendants(matching: .any).matching(predicate).firstMatch
  }

  private func appletValue(_ suffix: String, tab: Bool = true, in app: XCUIApplication) -> String {
    let element = appletCell(suffix, tab: tab, in: app)

    return element.exists ? (element.value as? String ?? element.label) : ""
  }

  /// Scrolls the panel to its end, where the tab sections are, so a capture shows them.
  private func scrollPanelToEnd(in app: XCUIApplication) {
    let shown = app.windows["pane-inspector"]
    let scroller = shown.scrollViews.firstMatch

    XCTAssertTrue(scroller.appears(timeout: 5))

    for _ in 0..<4 { sendWheel(deltaY: -2000, at: scroller, in: shown) }
  }

  /// Catches a terminal tab whose process, directory, and failed exit code the panel does not show,
  /// or shows once and never follows. The process ID shows, `cd` moves the directory the shell
  /// reported, and a failed command shows its code within the poll. A review capture keeps the
  /// look.
  func testATerminalTabShowsItsProcessItsDirectoryAndItsFailedExitCode() {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    XCTAssertTrue(
      pollUntil(timeout: 15) { Int(self.appletValue("terminal-pid", in: app)) != nil },
      "the panel shows no process ID: [\(appletValue("terminal-pid", in: app))]")

    app.typeText("cd /tmp\n")
    XCTAssertTrue(
      pollUntil(timeout: 15) { self.appletValue("terminal-osc7", in: app).hasSuffix("/tmp") },
      "the shell's directory never reached the panel: [\(appletValue("terminal-osc7", in: app))]")

    app.typeText("false\n")
    XCTAssertTrue(
      pollUntil(timeout: 15) { self.appletValue("terminal-exit-code", in: app) == "1" },
      "the failed exit code never showed: [\(appletValue("terminal-exit-code", in: app))]")

    XCTAssertEqual(appletValue("terminal-mode", tab: false, in: app), "shell")

    scrollPanelToEnd(in: app)
    keepForReview(
      app.windows["pane-inspector"], check: "pane-inspector", name: "terminal-applet-section")
  }

  /// Catches a collapsed tab whose values wait for the next poll. A second terminal tab is opened,
  /// which leaves the first one collapsed. Expanding the first shows its process cell.
  func testExpandingACollapsedTerminalTabShowsItsProcess() {
    let app = launchInspecting()
    _ = waitForTerminal(in: app)

    openTab(1, in: app)
    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    let cells = app.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "inspector-value-tab-",
        "-applet-terminal-pid"))

    XCTAssertTrue(
      pollUntil(timeout: 15) { cells.count == 1 }, "only the selected tab shows its process")

    let header = section(withPrefix: "Tab 1", in: app)

    XCTAssertEqual(header.value as? String, "collapsed")
    clickInPanel(header, in: app)

    XCTAssertTrue(
      pollUntil(timeout: 5) { cells.count == 2 }, "the expanded tab shows no process cell")
  }

  /// Catches a browser tab whose address and load state the panel does not show. A page loads from
  /// the fixture server, and the current address names it. A review capture keeps the look.
  func testABrowserTabShowsItsAddressAndLoadState() throws {
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }
    try server.write(page: "inspect.html", "<!doctype html><title>Inspect</title><p>inspect</p>")

    let app = launchInspecting()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let port = try server.start(in: self, app: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(launcher(in: window)))

    app.typeKey("l", modifierFlags: .command)
    app.typeText("http://127.0.0.1:\(port)/inspect.html\n")
    XCTAssertTrue(server.waitForRequest("GET /inspect.html"))

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    XCTAssertTrue(
      pollUntil(timeout: 15) {
        self.appletValue("browser-url", in: app).hasSuffix("/inspect.html")
      }, "the address never showed: [\(appletValue("browser-url", in: app))]")
    XCTAssertTrue(
      pollUntil(timeout: 10) { self.appletValue("browser-load-state", in: app) == "loading" })

    scrollPanelToEnd(in: app)
    keepForReview(
      app.windows["pane-inspector"], check: "pane-inspector", name: "browser-applet-section")
  }

  /// Catches an applet value with no working Copy control. Copy puts the terminal's mode on the
  /// test's own pasteboard.
  func testCopyingAnAppletValueWritesItToThePasteboard() {
    let board = makePasteboard()
    let app = launchInspecting(pasteboard: board)
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    clickInPanel(anyElement("inspector-copy-applet-terminal-mode", in: app), in: app)

    XCTAssertTrue(
      pollUntil(timeout: 10) { board.string(forType: .string) == "shell" },
      "Copy did not write the applet value to the test's pasteboard")
  }

  /// Catches a launcher whose typed filter the panel never shows. The filter is not saved, so the
  /// panel is the only place it shows.
  func testTheLauncherFilterShowsInThePanel() {
    let app = launchInspecting()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeText("ima")

    XCTAssertTrue(
      pollUntil(timeout: 15) { self.appletValue("launcher-filter", tab: false, in: app) == "ima" },
      "the filter never showed: [\(appletValue("launcher-filter", tab: false, in: app))]")
  }

  // MARK: Markers

  /// Plants a window whose one pane is the marked fixture, with `tabs` tabs, and opens it with the
  /// panel showing. The fixture's second tab, or its only tab, carries the run-end marker.
  private func openMarkedFixtureInspecting(tabs: Int) throws -> XCUIApplication {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"fixture-marked","version":1,
      "payload":{"tabs":\(tabs)}}}}]}
      """)

    let app = launchInspecting(environment: ["UNITERM_TEST_APPLETS": "1"])

    XCTAssertTrue(
      mainWindow(in: app).groups["pane-1"].waitForExistence(timeout: 15),
      "the marked fixture never opened")

    openFromWindowMenu(in: app)
    XCTAssertTrue(panel(in: app).appears(timeout: 10))

    return app
  }

  private func markerCells(_ suffix: String, in app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH 'inspector-value-tab-' AND identifier ENDSWITH %@",
        "-marker-\(suffix)"))
  }

  /// Catches a tab's markers that the panel does not list, list in the wrong tab, or keep after the
  /// tab drops them. The second tab of the marked fixture carries the run-end kind. Its section
  /// lists the kind and its action as raw words once expanded, and Rebuild Tab from the bar's menu
  /// removes them without a poll's help. The capture shows the section.
  func testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem() throws {
    let app = try openMarkedFixtureInspecting(tabs: 2)
    let header = section(withPrefix: "Tab 2", in: app)

    XCTAssertTrue(header.appears(timeout: 10))
    XCTAssertEqual(header.value as? String, "collapsed")
    XCTAssertEqual(markerCells("runEnded", in: app).count, 0, "a collapsed tab drew its markers")

    clickInPanel(header, in: app)

    XCTAssertTrue(
      pollUntil(timeout: 10) { self.markerCells("runEnded", in: app).count == 1 },
      "the marker never listed")
    XCTAssertEqual(markerCells("runEnded", in: app).firstMatch.value as? String, "runEnded")
    XCTAssertTrue(
      (markerCells("runEnded-actions", in: app).firstMatch.value as? String ?? "")
        .contains("rebuildTab"))

    scrollPanelToEnd(in: app)
    keepForReview(app.windows["pane-inspector"], check: "pane-inspector", name: "tab-markers")

    anyElement("tab-1", in: app).rightClick()
    app.menuItems["Rebuild Tab"].click()

    XCTAssertTrue(
      pollUntil(timeout: 10) { self.markerCells("runEnded", in: app).count == 0 },
      "the panel kept a marker the tab dropped")
  }

  /// Catches a one-tab pane whose pane-level markers the panel does not list. The marker beside the
  /// badge shows in the "Markers beside the badge" section as raw state.
  func testThePaneLevelMarkerShowsInItsOwnSection() throws {
    let app = try openMarkedFixtureInspecting(tabs: 1)

    XCTAssertTrue(
      anyElement("inspector-value-pane-level-marker-runEnded", in: app).appears(timeout: 10),
      "the pane-level marker never listed")
    XCTAssertEqual(value("pane-level-marker-runEnded", in: app), "runEnded")
    XCTAssertTrue(value("pane-level-marker-runEnded-actions", in: app).contains("rebuildTab"))
  }
}
