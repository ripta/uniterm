import AppKit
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
  private static let externalReview = "uterm-069-m2-external-sheet-and-badge"

  /// What a started outside program leaves for the test. It prints its outcome to `output`, and the
  /// shell writes `status` once it has exited. Each of `gates` is a file the test creates to let
  /// the program read one more line of standard input.
  private struct OutsideProgram {
    let output: String
    let status: String
    let gates: [String]
  }

  /// A declared file that asks for pane control and opens one terminal as its first pane. With
  /// `waitsFirst` it reads a line before it opens. With `stays` it reads one after, so it is
  /// still running while the test reads the pane's badge.
  ///
  /// A declared file runs with no file access, so it cannot watch for a file. It reads standard
  /// input instead, and the shell feeds it a line for each gate file the test creates.
  private static func paneOpener(waitsFirst: Bool = false, stays: Bool = false) -> String {
    """
    (declare-permissions {:name "Synthetic Outside Program"}
      {:kind :pane-control})

    (import uniterm)

    \(waitsFirst ? "(file/read stdin :line)" : "")

    (def made
      (uniterm/open-pane :terminal :own-window :control :remote-controlled))
    (def windows (uniterm/list-windows))

    (print "opened " (length windows))
    (flush)

    \(stays ? "(file/read stdin :line)" : "")

    """
  }

  /// Starts the bundled command on `arguments` outside every pane, from the terminal. The files are
  /// removed when the test ends.
  ///
  /// The subshell runs the command only once the shell that started it is gone. Until then the
  /// command would still descend from the terminal's session, and be bound to its pane. The
  /// subshell ignores a hangup, so closing the terminal's window does not end the program.
  ///
  /// Every wait in the shell also ends when its own file is gone, so a test that fails before it
  /// opens a gate leaves nothing running.
  private func startOutside(
    _ name: String, arguments: String, gates count: Int = 0, removing extra: [String] = [],
    in app: XCUIApplication
  ) throws -> OutsideProgram {
    let command = try bundledCommand()
    let shell = scratch + "-\(name).sh"
    let output = scratch + "-\(name).out"
    let status = scratch + "-\(name).status"
    let gates = (0..<count).map { scratch + "-\(name).gate-\($0)" }
    var feed = ""

    if !gates.isEmpty {
      let files = gates.map { "\"\($0)\"" }.joined(separator: " ")

      feed =
        "for gate in \(files); do until [ -e \"$gate\" ] || [ ! -e \"\(shell)\" ]; "
        + "do sleep 0.1; done; echo go; done | "
    }

    try write(
      """
      (
        trap '' HUP
        while kill -0 $$ 2> /dev/null && [ -e "\(shell)" ]; do sleep 0.1; done
        \(feed)"\(command)" \(arguments) > "\(output)" 2> "\(output).err"
        echo "exit=$?" > "\(status)"
      ) < /dev/null > /dev/null 2>&1 &
      """, to: shell)

    addTeardownBlock {
      for path in [shell, output, output + ".err", status] + gates + extra {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    return OutsideProgram(output: output, status: status, gates: gates)
  }

  /// Starts a declared file outside every pane. See `paneOpener` and `startOutside`.
  private func startOutsideProgram(
    _ name: String, source: String? = nil, gates: Int = 0, in app: XCUIApplication
  ) throws -> OutsideProgram {
    let fixture = scratch + "-\(name).janet"

    try write(source ?? Self.paneOpener(), to: fixture)

    return try startOutside(
      name, arguments: "run --socket \"\(testSocket)\" \"\(fixture)\"", gates: gates,
      removing: [fixture], in: app)
  }

  /// Lets the program read its next line of standard input.
  private func open(gate: Int, of program: OutsideProgram) throws {
    try write("", to: program.gates[gate])
  }

  /// What the program printed, once it has exited.
  private func outcome(of program: OutsideProgram) -> String? {
    guard waitForFile(program.status) != nil else { return nil }

    return try? String(contentsOfFile: program.output, encoding: .utf8)
  }

  private func mainWindows(in app: XCUIApplication) -> XCUIElementQuery {
    app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main-window'"))
  }

  private func panes(in window: XCUIElement) -> XCUIElementQuery {
    window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'"))
  }

  private var frontmostBundle: String? {
    NSWorkspace.shared.frontmostApplication?.bundleIdentifier
  }

  /// Brings Finder forward, so uniterm is in the background for what follows.
  private func bringFinderForward() {
    XCUIApplication(bundleIdentifier: "com.apple.finder").activate()

    XCTAssertTrue(
      pollUntil(timeout: 10) { frontmostBundle == "com.apple.finder" }, "Finder never came forward")
  }

  /// Closes the Pending Requests panel, so it covers nothing and takes no keys.
  private func close(_ panel: XCUIElement) {
    let button = panel.buttons[XCUIIdentifierCloseWindow]

    if panel.exists {
      XCTAssertTrue(waitUntilHittable(button), "the panel's close button cannot take a click")
      button.click()
    }

    XCTAssertTrue(waitUntilGone(panel, timeout: 5), "the Pending Requests panel stayed open")
  }

  /// Waits for the outside program's request, and answers it with Allow for This Run.
  private func allowForThisRun(in app: XCUIApplication) {
    let indicator = mainWindow(in: app).descendants(matching: .any)[
      "status-window-pending-permissions"]

    XCTAssertTrue(indicator.appears(timeout: 30), "the window never showed the request")

    let panel = openPendingRequests(in: app)

    selectRequest(in: panel, of: app)
    panel.buttons["pending-requests-allow-session"].click()

    XCTAssertTrue(waitUntilGone(indicator, timeout: 10), "the indicator stayed after the answer")
    close(panel)
  }

  /// Opens the control badge's menu on a pane, and returns its Owner line.
  private func openBadgeMenu(of badge: XCUIElement, in app: XCUIApplication) -> XCUIElement {
    XCTAssertTrue(
      waitUntilHittable(badge), "the badge cannot take a click. \(focusReport(app))")
    badge.click()

    let owner = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Owner: '"))
      .firstMatch

    XCTAssertTrue(owner.appears(timeout: 5), "the badge's menu shows no owner")
    XCTAssertTrue(
      pollUntil(timeout: 5) { owner.exists && !owner.frame.isEmpty },
      "the badge's menu has no frame")

    return owner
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

  /// Keeps the Pending Requests panel with an outside program's review, the window with the badge
  /// menu of the pane that program opened, and the panel with the review of a `uniterm ask` run
  /// outside every tab, for a person to judge the wording as a whole.
  ///
  /// It also catches a review that loses one of the lines the user decides on, one that offers a
  /// choice other than Allow Once, Allow for This Run, and Deny, and a badge menu with no Owner
  /// or Started line. It makes no judgment of how the text reads.
  func testTheExternalSheetsAndBadgeForReview() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let program = try startOutsideProgram(
      "review", source: Self.paneOpener(stays: true), gates: 1, in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(indicator.appears(timeout: 30), "the window never showed the request")

    let panel = openPendingRequests(in: app)

    selectRequest(in: panel, of: app)

    let detail = panel.staticTexts["pending-requests-detail"]

    for line in [
      "Synthetic Outside Program", "Path: ", "Process: ", "Not traced to a uniterm tab",
      "Control panes it may address",
      "It starts with no reach, and reaches only the panes it opens. Its first open may make a "
        + "new window.",
    ] {
      XCTAssertTrue(
        waitFor(detail, timeout: 5) { $0.contains(line) },
        "the program's review does not say \"\(line)\"")
    }

    for title in ["Allow Once", "Allow for This Run", "Deny"] {
      XCTAssertTrue(panel.buttons[title].exists, "the program's review offers no \(title)")
    }

    XCTAssertFalse(panel.buttons["Grant Access\u{2026}"].exists, "Grant Access is still offered")
    XCTAssertFalse(panel.popUpButtons["pending-requests-pane"].exists, "the sheet offers a pane")
    keepForReview(panel, check: Self.externalReview, name: "program-sheet")

    panel.buttons["pending-requests-allow-session"].click()

    XCTAssertEqual(waitForFile(program.output)?.hasPrefix("opened "), true)
    close(panel)

    let badge = window.buttons["pane-control-2"]

    XCTAssertTrue(badge.appears(timeout: 30), "the program's pane never showed its badge")

    let owner = openBadgeMenu(of: badge, in: app)
    let started = app.menuItems["Started: Not traced to a uniterm tab"]

    XCTAssertTrue(
      owner.title.contains("Synthetic Outside Program") && owner.title.contains("External")
        && owner.title.contains("PID"), "the Owner line reads \"\(owner.title)\"")
    XCTAssertTrue(started.exists, "the badge's menu does not say where the program started")
    keepForReview(window, check: Self.externalReview, name: "pane-badge-menu")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(started, timeout: 5), "the badge's menu stayed open")

    let terminal = window.groups["pane-1"].textViews["terminal"]

    terminal.click()
    XCTAssertTrue(
      waitFor(window.groups["pane-1"], timeout: 10) { $0 == "focused" },
      "the first terminal did not take focus. \(focusReport(app))")

    let question = try startOutside(
      "review-ask", arguments: "ask text --socket \"\(testSocket)\" \"Name?\"", in: app)

    XCTAssertTrue(indicator.appears(timeout: 30), "the window never showed the question's review")

    let again = openPendingRequests(in: app)

    selectRequest(in: again, of: app)

    for line in [
      "Questions: ", "uniterm ask", "runs in no uniterm tab",
      "It only shows you questions and reads your answers.",
      "Its first form is its first pane, and may open in a new window.",
    ] {
      XCTAssertTrue(
        waitFor(again.staticTexts["pending-requests-detail"], timeout: 5) { $0.contains(line) },
        "the question's review does not say \"\(line)\"")
    }

    keepForReview(again, check: Self.externalReview, name: "question-sheet")
    again.buttons["Deny"].click()

    XCTAssertEqual(outcome(of: question), "", "a denied question still printed an answer")
    XCTAssertNotEqual(
      try String(contentsOfFile: question.status, encoding: .utf8), "exit=0\n",
      "a denied question exited as answered")
  }

  /// Catches an outside program's first pane that opens a window of its own while one is open, and
  /// a badge on that pane that reads as the user's own or says nothing of where the program
  /// started. The program stays running, since a badge names no owner that is gone.
  ///
  /// With one pane open it cannot prove which pane the new one lands beside. The package tests
  /// prove that with several.
  func testAnOutsideProgramsFirstPaneLandsInTheOpenWindowAndItsBadgeSaysWhereItStarted() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let program = try startOutsideProgram(
      "beside", source: Self.paneOpener(stays: true), gates: 1, in: app)

    allowForThisRun(in: app)

    XCTAssertEqual(waitForFile(program.output)?.hasPrefix("opened "), true)
    XCTAssertTrue(
      pollUntil(timeout: 20) { panes(in: window).count == 2 },
      "the first window holds \(panes(in: window).count) panes, not the two expected")
    XCTAssertEqual(mainWindows(in: app).count, 1, "the first pane opened a window of its own")

    let badge = window.buttons["pane-control-2"]

    XCTAssertTrue(badge.appears(timeout: 30), "the program's pane never showed its badge")
    XCTAssertTrue(
      waitFor(badge, timeout: 10) {
        $0.contains("owned by") && $0.contains("Synthetic Outside Program")
      }, "the badge reads \(String(describing: badge.value))")

    _ = openBadgeMenu(of: badge, in: app)

    let started = app.menuItems["Started: Not traced to a uniterm tab"]

    XCTAssertTrue(started.exists, "the badge's menu does not say where the program started")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(started, timeout: 5), "the badge's menu stayed open")
  }

  /// Catches a first pane that brings uniterm forward. The program is approved, and waits. Finder
  /// comes forward, and only then does the program open its pane. The pane lands in the open
  /// window, and Finder is still the frontmost app.
  ///
  /// It cannot prove that the window was not made key, which no other app can read. The package
  /// tests prove that.
  func testAnOutsideProgramsFirstPaneOpensWithoutBringingUnitermForward() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let program = try startOutsideProgram(
      "background", source: Self.paneOpener(waitsFirst: true, stays: true), gates: 2, in: app)

    allowForThisRun(in: app)

    bringFinderForward()

    XCTAssertEqual(panes(in: window).count, 1, "the program opened before its gate")
    try open(gate: 0, of: program)

    XCTAssertEqual(waitForFile(program.output)?.hasPrefix("opened "), true)
    XCTAssertTrue(
      pollUntil(timeout: 20) { panes(in: window).count == 2 },
      "the first window holds \(panes(in: window).count) panes, not the two expected")
    XCTAssertEqual(mainWindows(in: app).count, 1, "the first pane opened a window of its own")
    XCTAssertEqual(
      frontmostBundle, "com.apple.finder", "the program's first pane brought uniterm forward")
  }

  /// Catches a first pane with no window to land in that brings uniterm forward with its new
  /// window. The program is approved, and waits. Every window closes, Finder comes forward, and
  /// only then does the program open its pane. A new window holds it, and Finder is still the
  /// frontmost app.
  ///
  /// It cannot prove that the new window was not made key. The package tests prove that.
  func testAnOutsideProgramsFirstPaneOpensAWindowWithoutBringingUnitermForward() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    let program = try startOutsideProgram(
      "background-window", source: Self.paneOpener(waitsFirst: true, stays: true), gates: 2,
      in: app)

    allowForThisRun(in: app)

    terminal.click()
    XCTAssertTrue(
      waitFor(window.groups["pane-1"], timeout: 10) { $0 == "focused" },
      "the terminal did not take focus. \(focusReport(app))")
    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitUntilGone(window, timeout: 15), "the window never closed")
    bringFinderForward()

    XCTAssertEqual(mainWindows(in: app).count, 0, "a window is open before the program's gate")
    try open(gate: 0, of: program)

    XCTAssertEqual(
      waitForFile(program.output)?.hasPrefix("opened "), true,
      (try? String(contentsOfFile: program.output + ".err", encoding: .utf8)) ?? "")

    let made = mainWindow(2, in: app)

    XCTAssertTrue(made.appears(timeout: 20), "the program's first pane opened no window")
    XCTAssertTrue(
      pollUntil(timeout: 20) { panes(in: made).count == 1 },
      "the new window holds \(panes(in: made).count) panes, not the program's one")
    XCTAssertEqual(mainWindows(in: app).count, 1, "the first pane opened more than one window")
    XCTAssertEqual(
      frontmostBundle, "com.apple.finder", "the program's new window brought uniterm forward")
  }
}
