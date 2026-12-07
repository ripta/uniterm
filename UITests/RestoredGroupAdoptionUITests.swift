import XCTest

/// A controller that runs again after a relaunch asks to take back the group its earlier run left.
/// The real app saves the layout on quit, restores it, and shows the request in Pending Requests.
///
/// The same script file runs both times, so its version matches the group's record. It asks to adopt
/// the group, and lays out the adopted pane when the user allows, or a new pane when the user
/// denies. What only the real app shows is the request's row, the badge's line while it waits, and
/// the panes on screen after each answer. The package tests prove the rules.
@MainActor
final class RestoredGroupAdoptionUITests: UnitermUITestCase {
  private let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]

  /// The script prints each failure's kind and message, so a failed run names its cause. A fresh
  /// layout beside a group nested in the restored one splits the pane's slice of the row again, so
  /// it stacks the new pane in a column. A row would leave the first pane under its minimum width.
  private static let source = """
    (declare-permissions {:name "Adopt Check"}
      {:kind :pane-control})

    (import uniterm)

    (defn failure [what problem]
      (error
        (if (struct? problem)
          (string what " failed: " (get problem :kind) ": " (get problem :message))
          (string what " failed: " problem))))

    (def me (get (uniterm/list-windows) 0))
    (def [adopt-ok adopted] (protect (uniterm/adopt-group)))

    (unless adopt-ok (failure "adopt-group" adopted))

    (print "outcome " (adopted :outcome))

    (def members (get adopted :members))

    (def children
      (if (= (adopted :outcome) "allowed")
        [{:pane-id (me :pane-id)} {:pane-id ((get members 0) :pane-id) :weight 2}]
        [{:pane-id (me :pane-id)} {:open :text-viewer :control :remote-controlled}]))

    (def axis (if (= (adopted :outcome) "allowed") :row :column))

    (def [layout-ok layout]
      (protect (uniterm/request-layout (me :pane-id) {:split axis :children children})))

    (unless layout-ok (failure "request-layout" layout))

    (print "panes " (length (layout :panes)))
    (flush)
    """

  private func paneCount(in window: XCUIElement) -> Int {
    window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'")).count
  }

  private func errorText(_ run: ScriptRun) -> String {
    (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"
  }

  private func output(_ run: ScriptRun) -> String {
    (try? String(contentsOfFile: run.output, encoding: .utf8)) ?? ""
  }

  /// Runs the script once in a fresh app, so it lays out a group beside the first pane, then quits.
  private func leaveAGroupBehind() throws {
    let app = launchApp(arguments: closeWindowsOnQuit)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(Self.source, named: "adopt-first", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertTrue(output(run).contains("outcome none-waiting"), output(run))

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
  }

  /// Relaunches over the saved layout and starts the script again from the first pane, which the
  /// user enables as a restored pane needs.
  private func runAgain() throws -> (app: XCUIApplication, run: ScriptRun) {
    let app = launchApp(arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)

    XCTAssertTrue(window.appears(timeout: 20))
    XCTAssertTrue(waitForPaneCount(2, in: window), "the restored layout lost its panes")

    let terminal = waitForTerminal(in: app)

    terminal.click()
    enableRemoteControl(pane: 1, in: app)

    return (app, try startScript(Self.source, named: "adopt-second", in: app))
  }

  private func waitForPaneCount(_ count: Int, in window: XCUIElement, timeout: TimeInterval = 20)
    -> Bool
  {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if paneCount(in: window) == count { return true }

      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }

    return paneCount(in: window) == count
  }

  /// Opens the restored pane's badge menu until it holds the line that says a request waits, keeps a
  /// capture of the menu for a person to read, and closes it. The request is filed once the script
  /// runs, so the menu is read again until the line shows.
  private func showWaitingLine(in app: XCUIApplication, window: XCUIElement) -> Bool {
    let restored = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND identifier != 'pane-1'")
    ).firstMatch

    guard restored.appears(timeout: 10) else { return false }

    let badge = window.buttons["pane-control-" + restored.identifier.dropFirst("pane-".count)]
    let deadline = Date().addingTimeInterval(40)

    while Date() < deadline {
      if badge.exists, badge.isHittable {
        badge.click()

        let line = app.menuItems["pane-control-adoption-waiting"]

        if line.appears(timeout: 2) {
          let menu = app.menus.containing(
            .menuItem, identifier: "pane-control-adoption-waiting"
          ).firstMatch

          guard pollUntil(timeout: 5, { menu.exists && !menu.frame.isEmpty }) else {
            return false
          }

          keepElementScreenshot(menu, named: "restored-group-waiting-line")
          app.typeKey(.escape, modifierFlags: [])

          return true
        }

        app.typeKey(.escape, modifierFlags: [])
      }

      RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    return false
  }

  /// Catches an adoption that opens a second pane beside the restored one, a request the user
  /// cannot see, or an Allow that leaves the layout refused. After the relaunch the script asks, the
  /// user allows, and the layout places the restored pane. The window keeps its two panes.
  func testARelaunchedScriptAdoptsItsGroupAndLaysItOutWithNoNewPane() throws {
    try leaveAGroupBehind()

    let (app, run) = try runAgain()
    let window = mainWindow(in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")
    XCTAssertTrue(showWaitingLine(in: app, window: window), "no badge showed the waiting request")
    answerFirstReview(in: app, pressing: "pending-requests-allow-once")

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertTrue(output(run).contains("outcome allowed"), output(run))
    XCTAssertTrue(output(run).contains("panes 2"), output(run))
    XCTAssertEqual(paneCount(in: window), 2, "the layout opened a second pane")

    keepElementScreenshot(window, named: "restored-group-adopted")
  }

  /// Catches a denial that adopts anyway, or that stops the script's own layout. The group stays
  /// with no owner, and the layout the script falls back to opens a new pane beside it.
  func testADeniedRequestLeavesTheGroupAndTheScriptOpensANewPane() throws {
    try leaveAGroupBehind()

    let (app, run) = try runAgain()
    let window = mainWindow(in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")
    answerFirstReview(in: app, pressing: "Deny")

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertTrue(output(run).contains("outcome denied"), output(run))
    XCTAssertTrue(waitForPaneCount(3, in: window), "the layout did not open a new pane")

    keepElementScreenshot(window, named: "restored-group-denied")
  }
}
