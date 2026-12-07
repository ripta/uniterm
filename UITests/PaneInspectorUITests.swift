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
    pasteboard: NSPasteboard? = nil, arguments: [String] = []
  ) -> XCUIApplication {
    var environment: [String: String] = [:]

    if let pasteboard {
      environment["UNITERM_TEST_INSPECTOR_PASTEBOARD"] = pasteboard.name.rawValue
    }

    return launchApp(environment: environment, arguments: arguments)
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

    anyElement("inspector-label-title", in: app).click()
    note("clicked")

    let scroller = app.windows["pane-inspector"].scrollViews.firstMatch
    XCTAssertTrue(scroller.appears(timeout: 5))
    sendWheel(deltaY: -200, at: scroller, in: app.windows["pane-inspector"])
    note("scrolled")

    let node = value("node", in: app)
    anyElement("inspector-copy-node", in: app).click()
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
}
