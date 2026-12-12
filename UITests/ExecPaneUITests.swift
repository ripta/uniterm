import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Drives an exec pane in the real app, with the hosted fixtures a debug build registers behind
/// `UNITERM_TEST_APPLETS`. The layout plants a slides pane that declares a driver, so every run
/// starts from a restore, the way an exec pane comes back after a relaunch.
///
/// The driver is the package tests' perl fixture, read from the source tree. What only the real
/// app shows is the Run strip, the values sheet, the Pending Requests panel's launch row and its
/// buttons, its declaration row for a driver's commands, the palette row that follows, the applet
/// changing under the driver's commands, the user's event reaching the driver, the driver's stderr
/// in the history, and a window shortcut while the driver stalls. The package tests prove the
/// wire, the bounds, and the authority rules.
@MainActor
final class ExecPaneUITests: UnitermUITestCase {
  private static var driverScript: String {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Packages/UnitermKit/Tests/ExecTestSupport/Fixtures/driver.pl").path
  }

  private static let command =
    #"{"name":"set-deck","arguments":{"titles":["Intro","Results","Close"]}}"#

  /// The saved slides fixture with no deck, which most tests plant.
  private static var slides: [String: Any] {
    ["type": "fixture-slides", "version": 1, "payload": ["titles": [String](), "index": -1]]
  }

  /// Plants one window whose only pane runs `applet`, a slides fixture unless a test names
  /// another, with a driver declared in `mode`. The driver's hello names `type` and `schema`.
  private func plantExecPane(
    mode: String, keys: [String], rest: [String]? = nil, access: String = "disconnected",
    type: String = "fixture-slides", schema: String = "0", applet: [String: Any] = slides
  ) throws {
    let control: [String: Any] = [
      "access": access, "driver": "exec",
      "exec": [
        "argv": [
          "/usr/bin/perl", Self.driverScript, mode, type, schema,
        ] + (rest ?? [Self.command]),
        "environmentKeys": keys,
      ],
    ]
    let layout: [String: Any] = [
      "version": 3,
      "windows": [
        [
          "frame": ["x": 120, "y": 120, "width": 1000, "height": 640], "highWaterMark": 1,
          "tree": ["kind": "pane", "id": 1, "control": control, "applet": applet],
        ]
      ],
    ]

    let data = try JSONSerialization.data(withJSONObject: layout)
    try plantLayout(String(decoding: data, as: UTF8.self))
  }

  private func launchWithFixtures(settings: [String: String] = [:]) -> XCUIApplication {
    let app = launchApp(environment: ["UNITERM_TEST_APPLETS": "1"], settings: settings)
    XCTAssertTrue(waitForForeground(app, activating: true))
    return app
  }

  /// Opens the Pending Requests panel from the Window menu.
  private func openPendingRequests(in app: XCUIApplication) -> XCUIElement {
    let window = mainWindow(in: app)
    let stateBeforeMenu = app.state

    act("open the Window menu", app) { app.menuBars.menuBarItems["Window"].click() }

    let item = app.menuBars.menuItems["Pending Requests\u{2026}"]
    XCTAssertTrue(item.appears(timeout: 5), "the Window menu has no Pending Requests item")
    XCTAssertTrue(item.isEnabled, "the Pending Requests item is disabled")
    act("click Pending Requests", app) { item.click() }

    let panel = app.windows["pending-requests-window"]
    XCTAssertTrue(
      panel.appears(timeout: 5),
      "the Pending Requests panel never opened. The windows were: "
        + app.windows.allElementsBoundByIndex.map(\.identifier).joined(separator: ", ")
        + ". The app's state was \(stateBeforeMenu.rawValue) before the menu and "
        + "\(app.state.rawValue) after. The main window can be hit: \(window.isHittable)")

    return panel
  }

  /// Answers the values sheet, then approves the launch once from the panel. The panel's detail
  /// must show the exact inputs before the user allows them.
  private func approveOnce(in app: XCUIApplication, value: String?) {
    let window = mainWindow(in: app)

    if let value {
      let field = window.secureTextFields["exec-value-SYNTHETIC_TOKEN"]
      XCTAssertTrue(field.appears(timeout: 10), "the values sheet never showed")
      act("click the value field", app) { field.click() }
      act("type the value", app) { field.typeText(value) }
      act("click Continue", app) { window.sheets.buttons["Continue"].click() }
    }

    let status = window.staticTexts["pane-exec-status-1"]
    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("waits for approval") },
      "the run did not wait for approval")

    let panel = openPendingRequests(in: app)

    let row = panel.tables["pending-requests-table"].tableRows.firstMatch
    XCTAssertTrue(row.appears(timeout: 10), "the launch never reached the panel")
    act("select the launch", app) { row.click() }

    let detail = panel.staticTexts["pending-requests-detail"]
    let token = value.map { "SYNTHETIC_TOKEN=\($0)" }

    XCTAssertTrue(
      waitFor(detail, timeout: 5) {
        $0.contains("argv[0] /usr/bin/perl") && (token.map($0.contains) ?? true)
      },
      "the panel did not show the launch's argv and its value")

    keepScreenshot(of: panel, named: "pending-launch")

    act("click Allow Once", app) { panel.buttons["pending-requests-allow-once"].click() }
    act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }
  }

  /// Catches a restored exec pane that runs by itself, a Run that skips the values or the
  /// approval, a driver whose commands never reach the applet, a user event that never reaches
  /// the driver, and driver stderr that never reaches the history.
  func testARestoredExecPaneRunsOnlyAfterValuesAndApprovalThenDrivesTheApplet() throws {
    try plantExecPane(mode: "script", keys: ["SYNTHETIC_TOKEN"])

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]
    let title = window.staticTexts["fixture-slides-title"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")
    XCTAssertEqual(title.value as? String, "No slide", "the restored pane ran its driver")

    keepScreenshot(of: window, named: "restored-exec-pane")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: "synthetic-value")

    XCTAssertTrue(waitFor(title, timeout: 20) { $0 == "Intro" }, "the driver never set the deck")

    act("click Next", app) { window.buttons["fixture-slides-button"].click() }

    XCTAssertTrue(
      waitFor(title, timeout: 10) { $0 == "Results" }, "the driver never answered the event")

    act("open the history", app) { window.groups["status-bar"].click() }

    let rows = window.staticTexts.matching(identifier: "history-row")
    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")

    let deadline = Date().addingTimeInterval(10)
    var values: [String] = []
    var found = false

    while Date() < deadline, !found {
      values = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }
      found = values.contains {
        $0.contains("got event advance-requested") && $0.hasPrefix("info")
      }

      if !found { Thread.sleep(forTimeInterval: 0.25) }
    }

    keepScreenshot(of: window, named: "exec-pane-running")
    XCTAssertTrue(
      found,
      "the driver's stderr never reached the history as info. The rows were: "
        + values.joined(separator: " | "))
  }

  /// A script driver package in a temporary folder: the perl fixture as its script, run by the
  /// interpreter command `perl`. The descriptor's digest is computed here, apart from the app.
  private func makeScriptPackage() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-ui-script-\(UUID().uuidString.prefix(8))", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let script = try Data(contentsOf: URL(fileURLWithPath: Self.driverScript))
    let digest = SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()

    try script.write(to: folder.appendingPathComponent("driver.pl"))
    try Data(
      """
      {"format": 0, "id": "dev.uniterm.ui.script", "name": "UI Script Driver", "role": "driver",
       "entry": {"kind": "interpreter", "path": "driver.pl", "command": "perl",
                 "suggested-path": "/usr/bin/perl"},
       "files": {"driver.pl": "sha256:\(digest)"}, "permissions": []}
      """.utf8
    ).write(to: folder.appendingPathComponent("controller.json"))

    return folder
  }

  /// Catches a first launch of a script driver that runs with no interpreter chosen, a field that
  /// does not show the descriptor's suggestion, buttons that answer with a path that is not
  /// absolute, and a launch that never reaches the driver once a path is typed. The prompt names
  /// what stays unverified.
  ///
  /// Attaches `script-driver-prompt`.
  func testTheFirstLaunchOfAScriptDriverAsksForTheInterpreterWithTheSuggestionFilledIn() throws {
    let package = try makeScriptPackage()
    let layout: [String: Any] = [
      "version": 4,
      "windows": [
        [
          "frame": ["x": 120, "y": 120, "width": 1000, "height": 640], "highWaterMark": 1,
          "tree": [
            "kind": "pane", "id": 1,
            "control": [
              "access": "disconnected", "driver": "exec",
              "exec": [
                "package": package.path,
                "argv": ["script", "fixture-slides", "0", Self.command],
                "environmentKeys": [String](),
              ],
            ],
            "applet": [
              "type": "fixture-slides", "version": 1,
              "payload": ["titles": [String](), "index": -1],
            ],
          ],
        ]
      ],
    ]

    try plantLayout(
      String(decoding: try JSONSerialization.data(withJSONObject: layout), as: UTF8.self))

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]
    let title = window.staticTexts["fixture-slides-title"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")
    act("click Run", app) { run.click() }

    let status = window.staticTexts["pane-exec-status-1"]
    XCTAssertTrue(
      waitFor(status, timeout: 20) { $0.contains("waits for approval") },
      "the run did not wait for approval")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 10), "the launch never reached the panel")
    act("select the launch", app) { row.click() }

    let detail = panel.staticTexts["pending-requests-detail"]
    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains("Runs: the interpreter you choose below") },
      "the prompt did not ask for an interpreter")
    XCTAssertTrue(
      (detail.value as? String)?.contains("Not verified: the interpreter and its install") == true)

    let path = panel.textFields["pending-requests-interpreter-path"]
    let allow = panel.buttons["pending-requests-allow-once"]

    XCTAssertTrue(path.appears(timeout: 5), "the panel shows no interpreter field")
    XCTAssertEqual(path.value as? String, "/usr/bin/perl", "the suggestion was not filled in")
    XCTAssertTrue(allow.isEnabled)

    keepScreenshot(of: panel, named: "script-driver-prompt")

    act("click the field", app) { path.click() }
    act("select the text", app) { path.typeKey("a", modifierFlags: .command) }
    act("type a relative path", app) { path.typeText("perl") }

    XCTAssertFalse(allow.isEnabled, "Allow Once was live for a path that is not absolute")

    act("select the text again", app) { path.typeKey("a", modifierFlags: .command) }
    act("type the path", app) { path.typeText("/usr/bin/perl") }

    XCTAssertTrue(allow.isEnabled)

    act("click Allow Once", app) { allow.click() }
    act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }

    XCTAssertTrue(waitFor(title, timeout: 20) { $0 == "Intro" }, "the script never drove the pane")
  }

  /// Catches a stalled driver that takes the window's shortcuts: while the driver neither reads
  /// nor writes, and the applet floods it with events, Cmd-D still splits the pane.
  func testWindowShortcutsWorkWhileTheDriverStalls() throws {
    try plantExecPane(mode: "stall", keys: [])

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    let status = window.staticTexts["pane-exec-status-1"]
    XCTAssertTrue(waitFor(status, timeout: 10) { $0.contains("is running") })

    let next = window.buttons["fixture-slides-button"]

    act("click Next 30 times", app) { for _ in 0..<30 { next.click() } }

    act("press Cmd-D", app) { app.typeKey("d", modifierFlags: .command) }

    XCTAssertTrue(
      launcher(in: window).appears(timeout: 5),
      "Cmd-D did nothing while the driver stalled. \(focusReport(app))")
  }

  /// Catches a suspended driver that still answers, and a suspension that cannot be undone from the
  /// pane's strip. The driver sets a deck at once and answers the user's Next with a second call.
  /// The user suspends it, presses Next, and types into a terminal of their own. The driver does
  /// nothing while they type and after a wait, and no pane of its own opens or changes. Resume then
  /// lets the event through, and the second call lands.
  ///
  /// The driver acts on its own pane only. A driver's first layout needs its pane's number, which
  /// the exec hello does not carry yet, so the real app cannot run one from a restored pane.
  ///
  /// This test has not been run by the agent that wrote it.
  func testASuspendedDriverAnswersNothingWhileTheUserTypesAndThenResumes() throws {
    try plantExecPane(mode: "script", keys: [])

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]
    let title = window.staticTexts["fixture-slides-title"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    XCTAssertTrue(waitFor(title, timeout: 20) { $0 == "Intro" }, "the driver never set the deck")

    act("choose Suspend Controller", app) {
      app.menuBars.menuItems["Suspend Controller"].click()
    }

    let status = window.staticTexts["pane-exec-status-1"]

    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("suspended") && $0.contains("Page code") },
      "the strip never said the driver is suspended")
    XCTAssertEqual(run.title, "Resume")

    keepScreenshot(of: window, named: "suspended-driver")

    act("click Next", app) { window.buttons["fixture-slides-button"].click() }

    openPane(in: app, keys: "d", modifiers: .command)

    let terminal = window.textViews["terminal"]

    XCTAssertTrue(terminal.appears(timeout: 15), "the user's terminal never opened")
    XCTAssertEqual(window.groups.matching(identifier: "pane-2").count, 1)

    act("type into the terminal", app) { app.typeText("echo \"S:$((6*7)):\"\n") }

    XCTAssertTrue(
      waitFor(terminal, timeout: 15) { $0.contains("S:42:") },
      "the typing did not reach the user's terminal")

    // Cost: this 2 s wait proves a negative. A stopped driver answers nothing, and no event marks
    // the slide change that never came.
    Thread.sleep(forTimeInterval: 2)

    XCTAssertEqual(title.value as? String, "Intro", "a suspended driver answered the user's Next")

    act("click Resume", app) { run.click() }

    XCTAssertTrue(
      waitFor(title, timeout: 20) { $0 == "Results" },
      "the held event never reached the driver after Resume")
  }

  private static let suspendedLook = "uterm-043-m1-suspended-driver-look"

  /// Keeps a suspended driver's pane, wide and at its narrowest, in Light, for a person to judge.
  /// It also catches a strip that does not say the driver is suspended, a strip whose button is
  /// not Resume, a window slot that does not count the suspension, and a window that stops
  /// anywhere but two panes' minimum.
  ///
  /// The narrow strip's text is attached as `suspended-driver-narrow-status`. The test makes no
  /// claim about whether the narrow strip shows its whole sentence.
  func testASuspendedDriversStripForReview() throws {
    try checkASuspendedDriversStrip(appearance: "light")
  }

  /// Keeps the same two pictures in Dark, and catches the same regressions.
  func testASuspendedDriversStripForReviewDark() throws {
    try checkASuspendedDriversStrip(appearance: "dark")
  }

  private func checkASuspendedDriversStrip(appearance: String) throws {
    try plantExecPane(mode: "script", keys: [])

    let app = launchWithFixtures(settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]
    let title = window.staticTexts["fixture-slides-title"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    XCTAssertTrue(waitFor(title, timeout: 20) { $0 == "Intro" }, "the driver never set the deck")

    act("choose Suspend Controller", app) {
      app.menuBars.menuItems["Suspend Controller"].click()
    }

    let status = window.staticTexts["pane-exec-status-1"]

    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("is suspended") },
      "the strip never said the driver is suspended")
    XCTAssertEqual(run.title, "Resume")

    let slot = window.descendants(matching: .any)["status-window-suspended-controllers"]

    XCTAssertTrue(
      waitFor(slot, timeout: 10) { $0 == "1 suspended" },
      "the window slot never counted the one suspension")

    settleForScreenshot()
    keepForReview(window, check: Self.suspendedLook, name: "\(appearance)-wide")

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 20), "the split never opened a pane")

    resize(window, toWidth: 0)
    XCTAssertEqual(
      window.frame.width, 2 * 200 + 5, accuracy: 2, "the window did not reach its minimum")

    let divider = app.descendants(matching: .any)["divider-1-2"]

    XCTAssertTrue(divider.appears(timeout: 5), "the window shows no divider between its panes")

    let center = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    act("drag the divider", app) {
      center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: -150, dy: 0)))
    }

    XCTAssertEqual(
      window.groups["pane-1"].frame.width, 200, accuracy: 2,
      "the driver's pane is not at a pane's minimum width")
    XCTAssertTrue(status.exists, "the narrow pane lost its strip")
    XCTAssertEqual(run.title, "Resume")

    let narrow = XCTAttachment(string: status.value as? String ?? "(no value)")

    narrow.name = "suspended-driver-narrow-status"
    narrow.lifetime = .keepAlways
    add(narrow)

    settleForScreenshot()
    keepForReview(window, check: Self.suspendedLook, name: "\(appearance)-narrow")
  }

  private static let declaration =
    #"{"commands":[{"name":"rerun","title":"Rerun Fixture","keys":["shift-cmd-g"]}]}"#

  /// Catches a declaration that never reaches the panel, a panel row that offers an answer the run
  /// cannot keep, a driver's command that the palette lists with no name for its driver, a choice
  /// that never reaches the driver, and a revocation that leaves the driver unaware.
  ///
  /// The driver declares one command with a key. The panel offers Allow for This Run and Deny, and
  /// no Allow Once. Once the user allows it, the palette lists the command as a controller row. The
  /// choice reaches the driver as an invocation for the driver's own pane, with no key. Revoke All
  /// Controllers from a pane that belongs to no group ends the commands, and the driver hears it.
  ///
  /// The slides fixture does not opt in to controller keys. This test proves the palette path, and
  /// the package tests prove the key path. The palette row's driver name, with its PID, shows only
  /// in the screenshot, since the row's accessibility value carries its kind and not its detail.
  ///
  /// Attaches `driver-commands-panel`, `driver-commands-palette`, `driver-commands-revoke`, and
  /// `driver-commands-history`.
  func testADriverDeclaresCommandsTheUserAllowsRunsFromThePaletteAndRevokes() throws {
    try plantExecPane(mode: "declare", keys: [], rest: [Self.declaration])

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 20), "the declaration never reached the panel")
    act("select the declaration", app) { row.click() }

    let detail = panel.staticTexts["pending-requests-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains("Rerun Fixture (rerun): cmd-shift-g") },
      "the panel did not list the command and its key")
    XCTAssertTrue(
      (detail.value as? String)?.contains(", PID ") == true,
      "the panel did not name the driver by its PID")

    let allow = panel.buttons["pending-requests-allow-session"]

    XCTAssertTrue(allow.exists, "the panel offers no Allow for This Run")
    XCTAssertEqual(allow.title, "Allow for This Run")
    XCTAssertTrue(panel.buttons["Deny"].exists, "the panel offers no Deny")
    XCTAssertFalse(
      panel.buttons["pending-requests-allow-once"].exists, "the panel offers Allow Once")
    XCTAssertFalse(
      panel.buttons["pending-requests-allow-in-pane"].exists, "the panel offers Allow in Pane")

    keepScreenshot(of: panel, named: "driver-commands-panel")

    act("click Allow for This Run", app) { allow.click() }
    act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }

    let palette = app.descendants(matching: .any)["command-palette"]
    let rerun = app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(matching: NSPredicate(format: "label == %@", "Rerun Fixture"))

    app.typeKey("k", modifierFlags: .command)

    XCTAssertTrue(
      palette.appears(timeout: 5), "the palette never showed. \(focusReport(app))")

    app.typeText("Rerun Fixture")

    XCTAssertTrue(
      rerun.appears(timeout: 5), "the palette lists no row for the driver's command")
    XCTAssertEqual(rerun.value as? String, "Controller, enabled")

    keepElementScreenshot(window, named: "driver-commands-palette")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(palette.disappears(timeout: 5), "the palette stayed after the choice")

    app.typeKey("k", modifierFlags: .command)

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed again")

    app.typeText("Revoke All Controllers")
    keepElementScreenshot(window, named: "driver-commands-revoke")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(palette.disappears(timeout: 5), "the palette stayed after the revoke")

    app.typeKey("k", modifierFlags: .command)

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed a third time")

    app.typeText("Rerun Fixture")
    XCTAssertTrue(
      pollUntil(timeout: 5) { !rerun.exists }, "the palette still lists the revoked command")
    app.typeKey(.escape, modifierFlags: [])

    act("open the history", app) { window.groups["status-bar"].click() }

    let rows = window.staticTexts.matching(identifier: "history-row")
    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")

    let expected = [
      "got invocation rerun", "invocation own pane: yes", #"invocation input: {"kind":"palette"}"#,
      "commands state: ended revoked",
    ]
    let deadline = Date().addingTimeInterval(10)
    var values: [String] = []
    var missing = expected

    while Date() < deadline, !missing.isEmpty {
      values = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }
      missing = expected.filter { line in !values.contains { $0.contains(line) } }

      if !missing.isEmpty { Thread.sleep(forTimeInterval: 0.25) }
    }

    keepElementScreenshot(window, named: "driver-commands-history")
    XCTAssertTrue(
      missing.isEmpty,
      "the driver's stderr never showed: " + missing.joined(separator: " | ")
        + ". The rows were: " + values.joined(separator: " | "))
  }

  /// Catches a read request that never reaches the panel with its directory and the note on what the
  /// grant governs, a grant that stands after the user revokes, and a driver that is never told. The
  /// package tests prove each answer the driver gets. Only this shows the row in the panel and the
  /// revoke through the palette.
  ///
  /// Attaches `driver-read-panel` and `driver-read-history`.
  func testADriverAsksToReadAFolderTheUserAllowsAndRevokes() throws {
    let folder = "/Users/Shared"

    try plantExecPane(
      mode: "declare", keys: [],
      rest: [#"request:{"type":"request-read","directories":["\#(folder)"]}"#])

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 20), "the read request never reached the panel")
    act("select the request", app) { row.click() }

    let detail = panel.staticTexts["pending-requests-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains(folder) },
      "the panel did not list the directory")
    XCTAssertTrue(
      (detail.value as? String)?.contains("does not limit what the driver itself can read") == true,
      "the panel did not say what the grant governs")
    XCTAssertTrue(panel.buttons["pending-requests-allow-session"].exists)
    XCTAssertFalse(panel.buttons["pending-requests-allow-once"].exists)

    keepScreenshot(of: panel, named: "driver-read-panel")

    act("click Allow for This Run", app) {
      panel.buttons["pending-requests-allow-session"].click()
    }
    act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }

    let palette = app.descendants(matching: .any)["command-palette"]

    app.typeKey("k", modifierFlags: .command)

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed. \(focusReport(app))")

    app.typeText("Revoke All Controllers")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(palette.disappears(timeout: 5), "the palette stayed after the revoke")

    act("open the history", app) { window.groups["status-bar"].click() }

    let rows = window.staticTexts.matching(identifier: "history-row")

    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")

    let expected = ["read directories: " + folder, "read state: ended revoked"]
    let deadline = Date().addingTimeInterval(10)
    var values: [String] = []
    var missing = expected

    while Date() < deadline, !missing.isEmpty {
      values = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }
      missing = expected.filter { line in !values.contains { $0.contains(line) } }

      if !missing.isEmpty { Thread.sleep(forTimeInterval: 0.25) }
    }

    keepElementScreenshot(window, named: "driver-read-history")
    XCTAssertTrue(
      missing.isEmpty,
      "the driver's stderr never showed: " + missing.joined(separator: " | ")
        + ". The rows were: " + values.joined(separator: " | "))
  }

  /// Writes a PNG of a solid color, `width` by `height`, into `folder`.
  private func writePNG(
    _ name: String, in folder: URL, red: CGFloat, width: Int = 600, height: Int = 400
  ) throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

    context.setFillColor(red: red, green: 0.4, blue: 1 - red, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let data = NSMutableData()
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))

    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    CGImageDestinationFinalize(destination)

    try (data as Data).write(to: folder.appendingPathComponent(name))
  }

  /// Catches a driver's read grant that never reaches an image pane in the real app, with the real
  /// signed helper. The pane restores empty with a driver declared, the user runs it, and the
  /// driver asks to read a folder of two images. The user allows it for the run. The driver shows
  /// the folder in its own pane, waits for the listing to end, and steps to the second image. The
  /// history shows both waits answered with the image's path, its index, and the count. The second
  /// answer names the second image as shown, so the pane settled on it. The test asserts only that
  /// an image viewer pane is on screen, and the screenshot shows which image it holds.
  ///
  /// The package tests prove the scope, the redaction, the tab rule, and the end of the grant.
  ///
  /// Attaches `driver-image-read-panel` and `driver-image-pane`.
  func testADriverAsksToReadAFolderTheUserAllowsAndItStepsAnImagePane() throws {
    let made = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-driver-images-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: made) }

    // The pane reports real paths. A temporary folder under `/var` is not one, and
    // `resolvingSymlinksInPath` keeps `/var`, so the folder is named by its real path throughout.
    let folder = URL(
      fileURLWithPath: try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) }),
      isDirectory: true)

    try writePNG("a.png", in: folder, red: 1)
    try writePNG("b.png", in: folder, red: 0)

    let show = #"settle:{"name":"show","arguments":{"path":"\#(folder.path)"}}"#

    try plantExecPane(
      mode: "declare", keys: [],
      rest: [
        #"request:{"type":"request-read","directories":["\#(folder.path)"]}"#, show, "listed",
        #"settle:{"name":"next","arguments":{}}"#,
      ],
      type: "image-viewer", schema: "0.0",
      applet: [
        "type": "image-viewer", "version": 1,
        "payload": ["startDirectory": folder.path, "sort": "name"],
      ])

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 20), "the read request never reached the panel")
    act("select the request", app) { row.click() }

    let detail = panel.staticTexts["pending-requests-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains(folder.path) },
      "the panel did not list the folder")

    keepScreenshot(of: panel, named: "driver-image-read-panel")

    act("click Allow for This Run", app) {
      panel.buttons["pending-requests-allow-session"].click()
    }
    act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }

    // The key, not a click on the status bar, since an image pane's segments sit on the bar.
    act("open the history", app) { app.typeKey("m", modifierFlags: [.command, .shift]) }

    let rows = window.staticTexts.matching(identifier: "history-row")

    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")

    let expected = [
      #""index":0,"outside-scope":false,"partial":"#, #""path":"\#(folder.path)/a.png""#,
      #"{"count":2,"index":1,"outside-scope":false,"partial":false,"path":"\#(folder.path)/b.png","state":"shown"}"#,
    ]
    let deadline = Date().addingTimeInterval(20)
    var values: [String] = []
    var missing = expected

    while Date() < deadline, !missing.isEmpty {
      values = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }
      missing = expected.filter { part in
        // A history row starts with its level and source, so the driver's line sits after them.
        !values.contains { $0.contains("): settled: ") && $0.contains(part) }
      }

      if !missing.isEmpty { Thread.sleep(forTimeInterval: 0.25) }
    }

    XCTAssertTrue(
      missing.isEmpty,
      "the driver's waits never answered with the images: " + missing.joined(separator: " | ")
        + ". The rows were: " + values.joined(separator: " | "))

    act("close the history", app) { app.typeKey("m", modifierFlags: [.command, .shift]) }

    XCTAssertTrue(
      window.descendants(matching: .any)["image-viewer"].appears(timeout: 10),
      "no image viewer pane")

    keepScreenshot(of: window, named: "driver-image-pane")
  }

  /// Catches a driver's full-page capture of a tab its layout opened that never reaches the panel,
  /// whose row hides what a capture reads, and whose PNG is not the image the reply describes. A
  /// real web view stands behind the browser member, which the package tests cannot make. The driver
  /// opens a browser pane on a 3000 point page from a loopback server, asks to capture its full page,
  /// and the user allows the navigation and the capture for the run.
  /// It then reads the PNG back chunk by chunk, and the history shows the joined bytes are a PNG of
  /// the reported size, with the density the PNG's own pHYs chunk records equal to the reply's scale.
  ///
  /// The image must be taller than the window, which only a full-page capture gives. The driver
  /// sends the capture again while the page has nothing to show yet, and the test allows the
  /// capture only once the page shows. A clamped capture's scale is proven by a package test,
  /// which clamps through a fixture.
  ///
  /// Attaches `driver-capture-panel` and `driver-capture-history`.
  func testADriverCapturesTheFullPageOfABrowserTabItsLayoutOpenedAndReadsThePNG() throws {
    // The fixture server starts from a terminal pane, and it outlives the app. So the app runs once
    // with its default terminal to start the server, quits, and comes back with the planted layout.
    let first = launchApp()

    _ = waitForTerminal(in: first)

    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    try server.write(
      page: "tall.html",
      "<!doctype html><title>Tall</title><body style=\"margin:0\">"
        + "<div style=\"height:3000px;background:linear-gradient(red,blue)\">tall</div></body>")

    let port = try server.start(in: self, app: first, lifetime: 900)

    first.terminate()

    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled","url":"http://127.0.0.1:\#(port)/tall.html"}]}"#

    try plantExecPane(mode: "layout-capture", keys: [], rest: [layout], access: "remote-controlled")

    let app = launchWithFixtures()
    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    // A restored pane comes back disconnected, whatever its saved mode, so the layout the driver
    // sends is refused until the user enables remote control.
    enableRemoteControl(pane: 1, in: app)
    act("click Run", app) { run.click() }
    approveOnce(in: app, value: nil)

    // The layout's url asks for the browser navigation power, and then the capture asks for its
    // own. Each row is answered in turn from the panel, which stays open.
    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch
    let detail = panel.staticTexts["pending-requests-detail"]
    var sawCapture = false

    for _ in 0..<3 where !sawCapture {
      if !row.appears(timeout: 30) {
        act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }
        keepHistory(of: window, named: "driver-capture-missing-row-history")
        XCTFail("a request never reached the panel")

        return
      }

      act("select the request", app) { row.click() }

      let text = (detail.value as? String) ?? ""

      if text.contains("the full page of a tab") {
        sawCapture = true

        XCTAssertTrue(
          text.contains("reads whatever the pane shows"),
          "the panel did not say a capture reads whatever the pane shows")
        XCTAssertTrue(panel.buttons["pending-requests-allow-once"].exists)
        keepScreenshot(of: panel, named: "driver-capture-panel")

        // The capture runs when it is allowed. Allowed while the page still loads, it takes the
        // blank document the tab shows, one viewport tall, as CI saw. The page's text shows once
        // the tall page has laid out.
        XCTAssertTrue(
          window.webViews.firstMatch.staticTexts["tall"].appears(timeout: 30),
          "the tall page never showed")
      }

      act("click Allow for This Run", app) {
        panel.buttons["pending-requests-allow-session"].click()
      }
    }

    XCTAssertTrue(sawCapture, "the capture's own row never reached the panel")
    act("close the panel", app) { panel.buttons[XCUIIdentifierCloseWindow].click() }

    act("open the history", app) { window.groups["status-bar"].click() }

    let rows = window.staticTexts.matching(identifier: "history-row")

    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")

    let deadline = Date().addingTimeInterval(60)
    var values: [String] = []

    while Date() < deadline {
      values = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }

      if values.contains(where: { $0.contains("after discard done") }) { break }

      Thread.sleep(forTimeInterval: 0.25)
    }

    keepElementScreenshot(window, named: "driver-capture-history")
    keepHistory(of: window, named: "driver-capture-history-text")

    let joined = values.first { $0.contains("joined ") }
    let result = values.first { $0.contains("capture result: ") }
    let density = values.first { $0.contains("png density: ") }

    XCTAssertTrue(joined?.hasSuffix("png ok") == true, "the PNG did not join: \(values)")

    let height = values.first { $0.contains("png size: ") }.flatMap { text -> Int? in
      guard let size = text.components(separatedBy: "png size: ").last else { return nil }

      return size.components(separatedBy: "x").last.flatMap { Int($0) }
    }

    XCTAssertGreaterThan(
      height ?? 0, Int(window.frame.height),
      "a full-page image should be taller than the window: \(String(describing: height))")
    XCTAssertTrue(
      server.requests("GET /tall.html").count >= 1, "the page was never fetched from the server")

    let scale = result.flatMap { text -> Double? in
      guard let range = text.range(of: #""scale":"#) else { return nil }

      return Double(text[range.upperBound...].prefix { "0123456789.".contains($0) })
    }
    let recorded = density.flatMap {
      Double($0.components(separatedBy: "png density: ").last ?? "")
    }

    XCTAssertNotNil(scale, "the reply carried no scale: \(String(describing: result))")
    XCTAssertNotNil(recorded, "the PNG recorded no density: \(String(describing: density))")
    XCTAssertEqual(scale ?? -1, recorded ?? -2, accuracy: 0.01)
    XCTAssertTrue(
      values.contains { $0.contains("got error not-found") },
      "a read after the discard did not answer not-found: \(values)")
  }

  /// What each interaction found: the app's state before and after it, and how long it took. A
  /// failure carries the trail, so a click that did not land says whether uniterm was frontmost
  /// and whether the app stayed busy after it.
  private var trail: [String] = []

  private func act(_ name: String, _ app: XCUIApplication, _ body: () -> Void) {
    let before = app.state
    let started = Date()

    body()

    let seconds = String(format: "%.2f", Date().timeIntervalSince(started))
    trail.append("\(name): state \(before.rawValue) then \(app.state.rawValue), \(seconds) s")
  }

  override func setUpWithError() throws {
    try super.setUpWithError()
    trail = []
  }

  override func record(_ issue: XCTIssue) {
    var described = issue
    described.compactDescription += ". Trail: " + trail.joined(separator: "; ")
    super.record(described)
  }

  /// Attaches the history's rows as text, so a failure shows the driver's frames. It opens the
  /// history from the status bar when it is not open.
  private func keepHistory(of window: XCUIElement, named name: String) {
    let rows = window.staticTexts.matching(identifier: "history-row")

    if !rows.firstMatch.exists { window.groups["status-bar"].click() }

    _ = rows.firstMatch.appears(timeout: 5)

    let text = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }
      .joined(separator: "\n")
    let attachment = XCTAttachment(string: text.isEmpty ? "(the history had no rows)" : text)

    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Keeps a screenshot of uniterm's own element, never of the screen.
  private func keepScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
