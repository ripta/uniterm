import XCTest

/// Drives a program outside every uniterm pane through the Pending Requests panel, as a user would.
///
/// A program run from the app's terminal descends from that terminal's session, so it is bound to
/// its pane. The shell script here starts the program in a subshell and exits at once. The subshell
/// is then a child of launchd, outside every pane, so the program is external. Its declared file
/// waits on the controller sheet until the user answers.
///
/// What only the real app shows is the panel, the menu and the window's indicator that open it, the
/// sheet's lines for an external program, and an approval letting the program open its first pane.
/// The package tests prove each way an approval ends.
@MainActor
final class PendingRequestsUITests: UnitermUITestCase {
  /// Starts the outside program from the terminal. It prints its outcome to `output`, and writes
  /// `status` once it has exited. The files are removed when the test ends.
  private func startOutsideProgram(_ name: String, in app: XCUIApplication) throws -> (
    output: String, status: String
  ) {
    let command = try bundledCommand()
    let fixture = scratch + "-\(name).janet"
    let shell = scratch + "-\(name).sh"
    let output = scratch + "-\(name).out"
    let status = scratch + "-\(name).status"

    try write(
      """
      (declare-permissions {:name "Synthetic Outside Program"}
        {:kind :pane-control})

      (import uniterm)

      (def made
        (uniterm/open-pane :terminal {:own-window true} :control :remote-controlled))
      (def windows (uniterm/list-windows))

      (print "opened " (length windows))
      """, to: fixture)

    try write(
      """
      (
        sleep 1
        "\(command)" run --socket "\(testSocket)" "\(fixture)" > "\(output)" 2> "\(output).err"
        echo "exit=$?" > "\(status)"
      ) < /dev/null > /dev/null 2>&1 &
      """, to: shell)

    addTeardownBlock {
      for path in [fixture, shell, output, output + ".err", status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    app.typeText("sh \(shell)\n")

    return (output, status)
  }

  /// What the program printed, once it has exited.
  private func outcome(of program: (output: String, status: String)) -> String? {
    guard waitForFile(program.status) != nil else { return nil }

    return try? String(contentsOfFile: program.output, encoding: .utf8)
  }

  private func openPendingRequests(in app: XCUIApplication) -> XCUIElement {
    app.menuBars.menuBarItems["Window"].click()
    app.menuBars.menuItems["Pending Requests\u{2026}"].click()

    let panel = app.windows["pending-requests-window"]

    XCTAssertTrue(panel.appears(timeout: 5), "the Pending Requests panel never opened")

    return panel
  }

  /// Opens the panel by clicking the window's indicator, as a user who notices it would.
  private func openPendingRequests(from indicator: XCUIElement, in app: XCUIApplication)
    -> XCUIElement
  {
    indicator.click()

    let panel = app.windows["pending-requests-window"]

    XCTAssertTrue(panel.appears(timeout: 5), "the indicator did not open the panel")

    return panel
  }

  /// Keeps a screenshot with the test's results, so a reviewer sees the indicator as the user does.
  /// The shot is of the window alone, so it covers nothing but uniterm's own UI.
  private func keepScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Selects the panel's first row once the outside program's request reaches it.
  private func selectRequest(in panel: XCUIElement, of app: XCUIApplication) {
    let table = panel.tables["pending-requests-table"]
    let row = table.tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the request never reached the panel")

    // The one failure here was a bare "Unable to find hit point" from the click. Waiting for the
    // row to take a click first turns that into a failure that says who held the screen.
    XCTAssertTrue(
      waitUntilHittable(row), "the request's row cannot take a click. \(focusReport(app))")
    row.click()
  }

  /// Catches an outside program that acts without the user, a request that never reaches the panel
  /// or the window's indicator, an indicator without a count or that does not open the panel, a
  /// sheet that offers a pane to choose or says nothing of where the program started, and an
  /// approval that does not let the program's run go on.
  func testAnOutsideProgramAsksOnTheSheetAndItsApprovalLetsItRun() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let program = try startOutsideProgram("approved", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(indicator.appears(timeout: 30), "the window never showed the request")
    XCTAssertTrue(
      waitFor(indicator, timeout: 30) { $0 == "1 request" },
      "the indicator never counted the one request")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: program.status), "the program ended before an answer")

    keepScreenshot(of: window, named: "pending-indicator")

    let panel = openPendingRequests(from: indicator, in: app)

    selectRequest(in: panel, of: app)

    let detail = panel.staticTexts["pending-requests-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains("Not traced to a uniterm tab") },
      "the sheet never said where the program started")
    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains("first open may make a new window") },
      "the sheet never said the first open may make a window")
    XCTAssertFalse(panel.buttons["Grant Access\u{2026}"].exists, "Grant Access is still offered")
    XCTAssertFalse(panel.popUpButtons["pending-requests-pane"].exists, "the sheet offers a pane")

    panel.buttons["pending-requests-allow-session"].click()

    XCTAssertEqual(outcome(of: program)?.hasPrefix("opened "), true)
    XCTAssertTrue(waitUntilGone(indicator, timeout: 10), "the indicator stayed after the answer")
  }

  /// Catches a denial that the program does not hear, and an indicator that stays. The command
  /// ends with a refusal that says the user denied it.
  func testADenialReachesTheProgramAndClearsTheIndicator() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let program = try startOutsideProgram("denied", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(indicator.appears(timeout: 30), "the window never showed the request")

    let panel = openPendingRequests(in: app)

    selectRequest(in: panel, of: app)
    panel.buttons["Deny"].click()

    XCTAssertEqual(outcome(of: program), "")

    let refusal = try String(contentsOfFile: program.output + ".err", encoding: .utf8)

    XCTAssertTrue(refusal.contains("denied"), refusal)
    XCTAssertTrue(waitUntilGone(indicator, timeout: 10), "the indicator stayed after the denial")
  }
}
