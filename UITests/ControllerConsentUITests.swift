import CryptoKit
import XCTest

/// The startup review and Controllers & Permissions in the real app. A controller package that
/// declares pane control runs from the first pane's terminal with the bundled command. Its review
/// waits in the Pending Requests panel, the panel answers it, and the Controllers & Permissions
/// window shows and revokes the remembered approval.
///
/// The package tests prove each rule of consent and trust. These prove that the panel and the
/// window reach those rules, and that a user can read them. Every capture holds synthetic
/// names only.
@MainActor
final class ControllerConsentUITests: UnitermUITestCase {
  private func attach(_ element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())

    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Writes a package that declares pane control. Its Janet entry prints a line unless the test
  /// gives it another.
  private func writePackage(main source: String = "(print \"consent fixture ran\")\n") throws
    -> String
  {
    let package = scratch + "-consent-package"
    let main = Data(source.utf8)
    let digest = SHA256.hash(data: main).map { String(format: "%02x", $0) }.joined()

    try FileManager.default.createDirectory(atPath: package, withIntermediateDirectories: true)
    try main.write(to: URL(fileURLWithPath: package + "/main.janet"))
    try write(
      """
      {
        "format": 0,
        "id": "dev.uniterm.uitest.consent",
        "name": "Synthetic Consent Fixture",
        "entry": {"kind": "janet", "path": "main.janet"},
        "files": {"main.janet": "sha256:\(digest)"},
        "permissions": [{"kind": "pane-control"}]
      }

      """, to: package + "/controller.json")

    return package
  }

  /// Runs the package from the terminal and returns the status file the shell writes.
  private func startRun(
    _ package: String, named name: String, allow: [String] = [], in app: XCUIApplication
  ) throws -> String {
    let command = try bundledCommand()
    let shell = scratch + "-\(name).sh"
    let status = scratch + "-\(name).status"
    let flags = allow.map { "--allow \($0)" }.joined(separator: " ")

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" \(flags) "\(package)" > "\(status).out" 2> "\(status).err"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      echo "exit=$code" > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [shell, status, status + ".out", status + ".err"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    try focusTerminal(in: app)
    runInTerminal(shell, in: app)

    return status
  }

  /// What the command and its shell left behind, for a failure message. A review that never shows
  /// is either a run that never started or a run the app refused, and the status says which.
  private func runReport(_ status: String) -> String {
    func read(_ path: String) -> String {
      (try? String(contentsOfFile: path, encoding: .utf8)) ?? "none"
    }

    return "The shell wrote \(read(status)). Standard output: \(read(status + ".out")) "
      + "Standard error: \(read(status + ".err"))"
  }

  /// What a script run left behind, for a failure message. An empty status is a run still waiting
  /// or one that never started.
  private func report(_ run: ScriptRun) -> String {
    func read(_ path: String) -> String {
      (try? String(contentsOfFile: path, encoding: .utf8)) ?? "none"
    }

    return "The shell wrote \(read(run.status)). Standard error: \(read(run.errors))"
  }

  /// What the panel shows, for a failure message: its rows and the selected row's detail.
  private func panelReport(_ panel: XCUIElement) -> String {
    let rows = panel.tables["pending-requests-table"].tableRows.count
    let detail = panel.staticTexts["pending-requests-detail"].value as? String ?? "none"

    return "The panel lists \(rows) rows. Its detail reads: \(detail)"
  }

  /// Gives the main window's terminal the keys. A panel the test opened would take them
  /// otherwise, and every key it cannot use beeps. The panels can cover the terminal, so they
  /// close first, and the test stops rather than type anywhere else.
  ///
  /// Controllers & Permissions opens after Pending Requests and can cover its close button, so the
  /// panels close in the reverse of the order the tests open them. A close button that something
  /// still covers stops the test instead of clicking whatever lies on top.
  private func focusTerminal(in app: XCUIApplication) throws {
    for identifier in ["controllers-window", "pending-requests-window"] {
      let panel = app.windows[identifier]

      guard panel.exists else { continue }

      let close = panel.buttons[XCUIIdentifierCloseWindow]

      guard close.isHittable else {
        XCTFail("\(identifier)'s close button is covered")

        throw TerminalNotFocused()
      }

      close.click()

      guard waitUntilGone(panel, timeout: 5) else {
        XCTFail("\(identifier) did not close")

        throw TerminalNotFocused()
      }
    }

    let terminal = mainWindow(in: app).textViews["terminal"]

    terminal.click()

    let focused = NSPredicate(format: "hasKeyboardFocus == true")

    guard pollUntil(timeout: 5, { focused.evaluate(with: terminal) }) else {
      XCTFail("the terminal did not take the keys, so typing would beep")

      throw TerminalNotFocused()
    }
  }

  /// Opens the Window menu and clicks one of its items once the item can take a click. A click
  /// sent before the menu has opened has no point to land on, and XCUITest raises on it.
  private func clickWindowMenuItem(_ title: String, in app: XCUIApplication) {
    app.menuBars.menuBarItems["Window"].click()

    let item = app.menuBars.menuItems[title]

    XCTAssertTrue(waitUntilHittable(item), "the Window menu never showed \(title)")
    item.click()
  }

  private func openPendingRequests(in app: XCUIApplication) -> XCUIElement {
    clickWindowMenuItem("Pending Requests\u{2026}", in: app)

    let panel = app.windows["pending-requests-window"]

    XCTAssertTrue(panel.appears(timeout: 5), "the Pending Requests panel never opened")

    return panel
  }

  private func openControllers(in app: XCUIApplication) -> XCUIElement {
    clickWindowMenuItem("Controllers & Permissions\u{2026}", in: app)

    let window = app.windows["controllers-window"]

    XCTAssertTrue(window.appears(timeout: 5), "Controllers & Permissions never opened")

    return window
  }

  /// Catches a review that never reaches the panel, a panel that hides the requested power or
  /// offers identity trust for an unsigned package, help that does not say what the offered
  /// choices cover, and Trust This Version that does not let the same version run again without a
  /// review.
  func testThePanelTrustsAVersionThatThenRunsWithoutAsking() throws {
    let package = try writePackage()
    let app = launchApp()
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: package) }

    _ = waitForTerminal(in: app)

    let first = try startRun(package, named: "consent-first", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(first))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    let trustVersion = panel.buttons["pending-requests-trust-version"]

    XCTAssertTrue(
      trustVersion.appears(timeout: 5),
      "the panel offers no version trust. \(panelReport(panel))")
    XCTAssertFalse(
      panel.buttons["pending-requests-trust-identity"].exists,
      "an unsigned package was offered identity trust")
    XCTAssertTrue(
      waitFor(panel.staticTexts["pending-requests-detail"], timeout: 5) {
        $0.contains("Control panes it may address")
      }, "the panel does not show the requested power")

    XCTAssertTrue(
      panel.buttons["Allow for This Run"].exists, "the review does not name its per-run choice")
    XCTAssertFalse(panel.buttons["Allow for This Session"].exists)

    attach(panel, named: "pending-requests-review")

    let help = panel.buttons["pending-requests-help"]
    let helpText = app.descendants(matching: .staticText)["pending-requests-help-text"]

    XCTAssertTrue(help.exists, "the panel offers no help for the review")
    help.click()
    XCTAssertTrue(
      waitFor(helpText, timeout: 5) {
        $0.contains("Trust This Version remembers them") && !$0.contains("Trust This Identity")
          && $0.contains("Allow for This Run") && !$0.contains("This Session")
      }, "the help does not describe exactly the offered choices")

    attach(panel, named: "pending-requests-help")
    help.click()
    XCTAssertTrue(waitUntilGone(helpText, timeout: 5), "the help button did not close the help")
    trustVersion.click()

    XCTAssertEqual(waitForFile(first), "exit=0\n")
    XCTAssertEqual(
      try String(contentsOfFile: first + ".out", encoding: .utf8), "consent fixture ran\n")
    XCTAssertTrue(waitUntilGone(indicator, timeout: 10), "the indicator stayed after the review")

    let second = try startRun(package, named: "consent-second", in: app)

    XCTAssertEqual(waitForFile(second), "exit=0\n", "the trusted version asked again")
  }

  /// Catches a panel whose Allow Once and Deny do nothing for a startup review, and an Allow Once
  /// that is remembered for the next run.
  func testThePanelAllowsOnceAndDeniesAReview() throws {
    let package = try writePackage()
    let app = launchApp()
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: package) }

    _ = waitForTerminal(in: app)

    let first = try startRun(package, named: "panel-once", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(first))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()
    panel.buttons["pending-requests-allow-once"].click()

    XCTAssertEqual(waitForFile(first), "exit=0\n")
    XCTAssertEqual(
      try String(contentsOfFile: first + ".out", encoding: .utf8), "consent fixture ran\n")

    let second = try startRun(package, named: "panel-deny", in: app)

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the second review never showed, or the run was remembered. \(runReport(second))")

    let open = openPendingRequests(in: app)
    let next = open.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(next.appears(timeout: 30), "the second review never reached the panel")
    next.click()
    open.buttons["Deny"].click()

    XCTAssertNotEqual(waitForFile(second), "exit=0\n", "a denied review still ran")
  }

  /// Catches a question row that does not name the process asking. A run allowed once asks again
  /// for its pane call, and that row's PID column shows the run's PID, as its review row did.
  func testAPaneCallQuestionShowsTheRunsPID() throws {
    let package = try writePackage(
      main: "(import uniterm)\n(print (length (uniterm/list-windows)))\n")
    let app = launchApp()
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: package) }

    _ = waitForTerminal(in: app)

    let status = try startRun(package, named: "question-pid", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(status))")

    let panel = openPendingRequests(in: app)
    let table = panel.tables["pending-requests-table"]
    let review = table.tableRows.firstMatch

    XCTAssertTrue(review.appears(timeout: 30), "the review never reached the panel")
    review.click()
    panel.buttons["pending-requests-allow-once"].click()

    let question = table.tableRows.containing(
      NSPredicate(format: "value == %@", "Control panes it may address")
    ).firstMatch

    XCTAssertTrue(question.appears(timeout: 30), "the pane call never asked")

    let pid = question.descendants(matching: .any).matching(
      NSPredicate(format: "value MATCHES %@", "^[0-9]+$")
    ).firstMatch

    attach(panel, named: "pane-call-question")
    XCTAssertTrue(pid.exists, "the question row shows no PID")

    question.click()
    XCTAssertTrue(
      panel.buttons["Allow for This Run"].appears(timeout: 5),
      "the question does not name its per-run choice")
    attach(panel, named: "pane-call-question-selected")
    panel.buttons["pending-requests-allow-once"].click()

    XCTAssertEqual(waitForFile(status), "exit=0\n")
  }

  /// Catches a plain script's question calling its per-run choice by the connection's name. The
  /// script declares nothing, so it runs in unsafe mode, and its review comes before its clipboard
  /// question. Allow and Ask Each Use keeps the question a plain script has always had.
  func testAPlainScriptsQuestionNamesItsRun() throws {
    let script = scratch + "-plain-question.janet"

    try write("(import uniterm)\n(print (get (protect (uniterm/read-clipboard)) 0))\n", to: script)

    let app = launchApp(settings: ["scriptFileMode": "unsafe"])
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: script) }

    _ = waitForTerminal(in: app)

    let status = try startRun(script, named: "plain-question", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(status))")

    let panel = openPendingRequests(in: app)
    let review = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(review.appears(timeout: 30), "the review never reached the panel")
    review.click()

    let ask = panel.buttons["pending-requests-allow-once"]

    XCTAssertTrue(ask.appears(timeout: 5), "the review offers no Allow and Ask Each Use")
    ask.click()

    let question = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(question.appears(timeout: 30), "the clipboard call never asked")
    question.click()
    XCTAssertTrue(
      panel.buttons["Allow for This Run"].appears(timeout: 5),
      "the plain script's question does not name its per-run choice")
    XCTAssertFalse(panel.buttons["Allow for This Connection"].exists)

    attach(panel, named: "plain-script-question")
    panel.buttons["Deny"].click()

    XCTAssertEqual(waitForFile(status), "exit=0\n")
  }

  /// Catches an undeclared script whose review never reaches the panel, one that offers anything
  /// but the three unsafe choices, one that offers trust, one that omits the `--allow`
  /// capabilities or the way to make the script trustable, and Allow Everything that does not let
  /// the clipboard call through without a question. The script ran no code until the panel
  /// answered.
  func testAnUnsafeReviewOffersThreeChoicesAndNoTrust() throws {
    let script = scratch + "-unsafe-review.janet"
    let marker = scratch + "-unsafe-review.marker"

    try write(
      "(import uniterm)\n(spit \"\(marker)\" \"ran\")\n(print (uniterm/read-clipboard))\n",
      to: script)

    let app = launchApp(settings: ["scriptFileMode": "unsafe"])
    let window = mainWindow(in: app)

    defer {
      for path in [script, marker] { try? FileManager.default.removeItem(atPath: path) }
    }

    _ = waitForTerminal(in: app)

    let status = try startRun(script, named: "unsafe-review", allow: ["fs-write"], in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(status))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    XCTAssertTrue(
      waitFor(panel.staticTexts["pending-requests-detail"], timeout: 5) {
        $0.contains("Undeclared script file") && $0.contains("--allow fs-write")
          && $0.contains("(declare-permissions ...)") && $0.contains("this run only")
      }, "the panel does not show the undeclared file, its --allow capabilities, and the way out")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: marker), "the script ran before the answer")

    XCTAssertTrue(panel.buttons["Reject"].appears(timeout: 5))
    XCTAssertTrue(panel.buttons["Allow and Ask Each Use"].exists)
    XCTAssertTrue(panel.buttons["Allow Everything"].exists)

    for trust in ["pending-requests-trust-version", "pending-requests-trust-identity"] {
      XCTAssertFalse(panel.buttons[trust].exists, "an undeclared file was offered trust")
    }

    attach(panel, named: "unsafe-review")
    panel.buttons["Allow Everything"].click()

    // A clipboard call that asked would leave the script waiting for the user, so a script that
    // finishes proves Allow Everything let the call through.
    XCTAssertEqual(waitForFile(status), "exit=0\n")
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker))
  }

  /// Catches a declared script file whose review never reaches the panel, one that lists powers
  /// the file did not declare or omits one, one titled as a controller, and a remembered file
  /// approval that the window hides or that survives Revoke. The file ran no code until the panel
  /// answered, and runs without a review once its version is trusted.
  func testADeclaredFilesReviewAndApprovalReachThePanelAndTheWindow() throws {
    let script = scratch + "-declared-file.janet"

    try write(
      """
      (declare-permissions {:name "Synthetic Tidy"}
        {:kind :pane-control}
        {:kind :clipboard-read})

      (print "declared file ran")

      """, to: script)

    let app = launchApp()
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: script) }

    _ = waitForTerminal(in: app)

    let first = try startRun(script, named: "declared-first", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(first))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    XCTAssertTrue(
      waitFor(panel.staticTexts["pending-requests-detail"], timeout: 5) {
        $0.contains("Script file: Synthetic Tidy") && $0.contains("Control panes it may address")
          && $0.contains("Read the clipboard") && !$0.contains("Replace the clipboard")
      }, "the panel does not show the file and exactly the powers it declared")
    XCTAssertFalse(FileManager.default.fileExists(atPath: first), "the file ran before the answer")

    let trustVersion = panel.buttons["pending-requests-trust-version"]

    XCTAssertTrue(
      trustVersion.appears(timeout: 5),
      "the panel offers no version trust. \(panelReport(panel))")
    XCTAssertFalse(
      panel.buttons["pending-requests-trust-identity"].exists,
      "an unsigned file was offered identity trust")
    XCTAssertTrue(panel.buttons["Allow for This Run"].exists)

    attach(panel, named: "declared-file-review")
    trustVersion.click()

    XCTAssertEqual(waitForFile(first), "exit=0\n")
    XCTAssertEqual(
      try String(contentsOfFile: first + ".out", encoding: .utf8), "declared file ran\n")

    let second = try startRun(script, named: "declared-second", in: app)

    XCTAssertEqual(waitForFile(second), "exit=0\n", "the trusted file version asked again")

    let controllers = openControllers(in: app)
    let approval = controllers.tables["controllers-table"].tableRows.firstMatch

    XCTAssertTrue(approval.appears(timeout: 10), "the file approval is not listed")
    approval.click()
    XCTAssertTrue(
      waitFor(controllers.staticTexts["controllers-detail"], timeout: 5) {
        $0.contains("Trusted version of a script file")
      }, "the detail does not name a script file approval")

    attach(controllers, named: "controllers-and-permissions-file-approval")
    controllers.buttons["controllers-revoke"].click()

    XCTAssertTrue(waitUntilGone(approval, timeout: 10), "the file approval stayed after Revoke")
  }

  private static let browserPowers = "uterm-019-m6-browser-powers-review"

  /// The entry each declared power gets under `Asks for:`. The review sorts them its own way.
  private static let browserPowerEntries = [
    "Control panes it may address",
    "Open and navigate browser tabs, with network access signed in as you, whatever its "
      + "sandbox allows, and change those tabs' user agent, zoom, and print-media rendering",
    "Read the addresses and titles of the browser tabs it opened",
    "Run JavaScript in the browser tabs it opened, answer their dialogs, and read and change "
      + "anything their pages show, signed in as you. It also sees each dialog's message in the "
      + "page events, and the frames a page embeds, with their origins, in the page events and "
      + "the frame list, even with no browser read",
    "Send mouse clicks, scrolling, and key presses to the browser tabs it opened, as if you "
      + "made them, which lets a page open pop-ups, write the clipboard, enter fullscreen, and "
      + "play sound. A click counts as yours for downloads and for links to other apps. With "
      + "browser script it can also run script that the page treats as started by your own "
      + "click or key press",
    "Read and write the cookies of the sites its browser tabs have loaded, session cookies and "
      + "HttpOnly ones included",
    "Take an image of what a pane or tab it controls shows, including the tab it runs in with "
      + "the output of earlier commands, and a file of yours only where it may read that file. "
      + "Also write a browser tab it opened as a PDF, and find text in it",
  ]

  /// The paragraph the review adds for each browser power, in the order the review shows them.
  /// They are written out here, so a change to the app's wording fails the test.
  private static let browserPowerParagraphs = [
    "Browser navigation is network access signed in as you. It reaches whatever the browser can, "
      + "whatever this controller's own sandbox allows. It can also change a tab's user agent, "
      + "which every site it loads there sees, its zoom, and whether the page renders as print "
      + "media.",
    "Browser read returns the addresses of tabs it opened, and follows what those tabs do: loads, "
      + "redirects, failures, a page process that stopped, and the frames a page embeds, with "
      + "their origins. An address may carry a token.",
    "Browser script runs JavaScript in the tabs it opened. It can read and change anything a page "
      + "shows, signed in as you. It answers a page's dialogs. It also sees each dialog's message, "
      + "and the frames a page embeds with their origins, through page events and the frame list, "
      + "even with no browser read. The page sees none of your activation from its scripts. On a "
      + "build whose WebKit uniterm has not checked, running a script also needs browser input, "
      + "since the page then sees your activation, and browser script alone is refused.",
    "Browser input sends mouse clicks, scrolling, and key presses to the browser tabs it opened, "
      + "as if you made them. A click moves keyboard focus to the tab. The page sees real input "
      + "from you, which unlocks what pages allow only after a user's act: opening pop-up windows, "
      + "writing to your clipboard, entering fullscreen, and playing sound. Text it types into a "
      + "form field is entered as if you typed it. Held with browser script, it also runs script "
      + "that the page treats as started by your own click or key press. A click it makes counts "
      + "as yours for the browser's own checks, so a click on a download link saves the file with "
      + "no question, and a click on a link to another app hands the link on as yours would. It "
      + "sends no window or menu key.",
    "Browser cookies returns session cookies, HttpOnly ones included, which work outside uniterm "
      + "and sign in as you. It reaches only the sites that tabs it opened have loaded. Held with "
      + "browser navigation, browser script, or browser input, it reaches every site, since those "
      + "can load any site. It can also write cookies. A cookie it writes goes into the browser's "
      + "own store and stays after the run ends. It also changes what your own tabs on that site "
      + "send, including your sign-in.",
    "Pane capture takes an image of what a pane or tab it controls shows. An image of the tab it "
      + "runs in shows everything visible there, including the output of earlier commands. Any "
      + "other tab must be one it opened. It never shows a file of yours outside the paths it may "
      + "read. In a browser tab it opened it can also write the whole page as a PDF, and search "
      + "the page for text, which selects and scrolls to a match. Searches reveal any text the "
      + "page holds. Held with browser navigation, a capture or a PDF shows any site you are "
      + "signed in to, since navigation can load any site.",
  ]

  /// Keeps the Pending Requests panel with the review of a script that asks for pane control and
  /// every browser power, at the detail's top and at its end, for a person to judge how that much
  /// text sits in the window.
  ///
  /// It also catches a review that drops a power's entry or its paragraph, one that words either
  /// differently, one that shows the paragraphs out of order, and a detail that cannot scroll to
  /// its last line. It makes no judgment of the wrapping.
  func testAReviewOfEveryBrowserPowerForReviewLight() throws {
    try reviewEveryBrowserPower(appearance: "light")
  }

  /// The same review in Dark. See `testAReviewOfEveryBrowserPowerForReviewLight`.
  func testAReviewOfEveryBrowserPowerForReviewDark() throws {
    try reviewEveryBrowserPower(appearance: "dark")
  }

  private func reviewEveryBrowserPower(appearance: String) throws {
    let script = scratch + "-browser-powers.janet"

    try write(
      """
      (declare-permissions {:name "Synthetic Browser Driver"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read}
        {:kind :browser-script}
        {:kind :browser-input}
        {:kind :browser-cookies}
        {:kind :pane-capture})

      (print "browser powers file ran")

      """, to: script)

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: script) }

    _ = waitForTerminal(in: app)

    let run = try startRun(script, named: "browser-powers", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(run))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    let detail = panel.staticTexts["pending-requests-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) {
        $0.contains("Script file: Synthetic Browser Driver") && $0.contains("Version: ")
      }, "the panel does not show the file. \(panelReport(panel))")

    let text = detail.value as? String ?? ""
    let asks = try XCTUnwrap(text.range(of: "\nAsks for:\n"), "the review lists no powers")
    var from = asks.upperBound

    for entry in Self.browserPowerEntries {
      XCTAssertNotNil(
        text.range(of: "  " + entry + "\n", range: asks.upperBound..<text.endIndex),
        "the review lists no entry \"\(entry)\". It reads: \(text)")
    }

    for paragraph in Self.browserPowerParagraphs {
      let found = text.range(of: paragraph, range: from..<text.endIndex)

      XCTAssertNotNil(found, "the review does not go on with \"\(paragraph)\". It reads: \(text)")
      from = found?.upperBound ?? from
    }

    for title in ["Allow Once", "Allow for This Run", "Deny"] {
      XCTAssertTrue(panel.buttons[title].isHittable, "the review hides \(title)")
    }

    keepForReview(panel, check: Self.browserPowers, name: "\(appearance)-top")

    // The detail's frame is the whole text, and the scroll view's is the part that shows. So the
    // text is at its end once its bottom edge is inside the scroll view.
    let area = panel.scrollViews.containing(.staticText, identifier: "pending-requests-detail")
      .firstMatch

    func atEnd() -> Bool { detail.frame.maxY <= area.frame.maxY + 1 }

    func report() -> String { "The detail is \(detail.frame), inside \(area.frame)." }

    XCTAssertTrue(area.exists, "the detail sits in no scroll view")
    XCTAssertGreaterThan(
      detail.frame.height, area.frame.height, "the detail is no longer than its area. \(report())")
    XCTAssertFalse(atEnd(), "the detail started at its end. \(report())")

    // Which way a wheel turns the text follows the system's scroll direction, which the test does
    // not read or change. A wheel the wrong way leaves the text at its top, and the other follows.
    sendWheel(deltaY: -20000, at: area, in: panel, context: report())

    if !pollUntil(timeout: 2, atEnd) {
      sendWheel(deltaY: 20000, at: area, in: panel, context: report())
    }

    XCTAssertTrue(pollUntil(timeout: 5, atEnd), "the detail never scrolled to its end. \(report())")

    for title in ["Allow Once", "Allow for This Run", "Deny"] {
      XCTAssertTrue(panel.buttons[title].isHittable, "the scrolled review hides \(title)")
    }

    keepForReview(panel, check: Self.browserPowers, name: "\(appearance)-end")
    panel.buttons["Deny"].click()

    XCTAssertNotEqual(waitForFile(run), "exit=0\n", "a denied review still ran")
  }

  /// Shows the review of a script file that declares reading paths under the home folder, which
  /// lies around protected locations. The test attaches the panel for a person to read and denies
  /// the review. It proves only that the review reaches the panel.
  func testAPathReadingFilesReviewShowsItsDirectoriesForReading() throws {
    let script = scratch + "-path-read-file.janet"

    try write(
      """
      (declare-permissions {:name "Synthetic Reader"}
        {:kind :path-read :directories ["\(NSHomeDirectory())"]})

      (print "path reading file ran")

      """, to: script)

    let app = launchApp()
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: script) }

    _ = waitForTerminal(in: app)

    let run = try startRun(script, named: "path-read", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(run))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    XCTAssertTrue(
      waitFor(panel.staticTexts["pending-requests-detail"], timeout: 5) {
        $0.contains("Synthetic Reader")
      }, "the panel does not show the file")

    attach(panel, named: "path-read-review")
    panel.buttons["Deny"].click()

    XCTAssertNotEqual(waitForFile(run), "exit=0\n", "a denied review still ran")
  }

  /// Catches a review that names a folder grant for one kind of input and not another. A script
  /// that takes an input file asks for the folder of a PDF, or the image folder itself, and the
  /// sheet says the text viewer may show images and PDF pages from it for either kind. The sheet
  /// never names the input-file mark. Each review is denied, so no script runs.
  ///
  /// The denied row keeps the panel open, so the terminal takes the keys back before each run.
  ///
  /// Attaches `input-pdf-review` and `input-folder-review`.
  func testTheSheetNamesTheFolderGrantForAPDFInputAndAFolderInput() throws {
    let app = launchApp()

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-input-review-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    try Data("%PDF-1.4".utf8).write(to: folder.appendingPathComponent("talk.pdf"))

    let source = """
      (declare-permissions {:name "Synthetic Deck Reader"}
        {:kind :input-file})

      (import uniterm)

      (print (uniterm/input-kind))
      """

    let cases = [
      ("input-pdf", folder.appendingPathComponent("talk.pdf").path, "input-pdf-review"),
      ("input-folder", folder.path, "input-folder-review"),
    ]

    for (pass, (name, argument, shot)) in cases.enumerated() {
      try focusTerminal(in: app)

      let run = try startScript(source, named: name, arguments: [argument], in: app)
      let panel = openPendingRequests(in: app)
      let rows = panel.tables["pending-requests-table"].tableRows

      // Each earlier pass left a denied row, and a waiting review sorts above them. The review has
      // arrived once the table holds one row more than the earlier passes left.
      XCTAssertTrue(
        rows.element(boundBy: pass).appears(timeout: 30),
        "\(name): the review never reached the panel. \(panelReport(panel)) \(report(run))")
      rows.firstMatch.click()

      XCTAssertTrue(
        waitFor(panel.staticTexts["pending-requests-detail"], timeout: 5) {
          $0.contains("Synthetic Deck Reader")
            && $0.contains("Let the text viewer show images and PDF pages from \(folder.path)")
            && !$0.contains("input-file")
        },
        "\(name): the sheet does not name the folder grant. \(panelReport(panel)) \(report(run))")

      attach(panel, named: shot)
      panel.buttons["Deny"].click()

      XCTAssertNotEqual(waitForFile(run.status), "exit=0\n", "\(name): a denied review still ran")
      XCTAssertEqual((try? String(contentsOfFile: run.output, encoding: .utf8)) ?? "", "")
    }
  }

  /// Catches a signed script file whose review omits the signer or hides Trust This Identity, and an
  /// identity approval that the window does not list. The signature is made here with a throwaway
  /// key over the file's bytes under the script-file domain line, as the signer writes it.
  func testASignedFilesReviewOffersTrustThisIdentity() throws {
    let script = scratch + "-signed-file.janet"
    let source = Data(
      """
      (declare-permissions {:id "dev.uniterm.uitest.signed" :name "Synthetic Signed Tidy"}
        {:kind :pane-control})

      (print "signed file ran")

      """.utf8)
    let key = Curve25519.Signing.PrivateKey()
    let signature = try key.signature(for: Data("uniterm script file 1\n".utf8) + source)
    let fingerprint = SHA256.hash(data: key.publicKey.rawRepresentation)
      .map { String(format: "%02x", $0) }.joined()

    try source.write(to: URL(fileURLWithPath: script))
    try write(
      """
      {
        "format": 1,
        "algorithm": "ed25519",
        "public-key": "\(key.publicKey.rawRepresentation.base64EncodedString())",
        "signature": "\(signature.base64EncodedString())"
      }

      """, to: script + ".sig")

    let app = launchApp()
    let window = mainWindow(in: app)

    defer {
      try? FileManager.default.removeItem(atPath: script)
      try? FileManager.default.removeItem(atPath: script + ".sig")
    }

    _ = waitForTerminal(in: app)

    let first = try startRun(script, named: "signed-first", in: app)
    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(
      indicator.appears(timeout: 30),
      "the window never showed the review. \(runReport(first))")

    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    XCTAssertTrue(
      waitFor(panel.staticTexts["pending-requests-detail"], timeout: 5) {
        $0.contains("Script file: Synthetic Signed Tidy (dev.uniterm.uitest.signed)")
          && $0.contains("Signed by key: \(fingerprint)")
      }, "the panel does not show the signed file and its signer's key")

    let trustIdentity = panel.buttons["pending-requests-trust-identity"]

    XCTAssertTrue(trustIdentity.appears(timeout: 5), "a signed file was not offered it")
    attach(panel, named: "signed-file-review")
    trustIdentity.click()

    XCTAssertEqual(waitForFile(first), "exit=0\n")

    let second = try startRun(script, named: "signed-second", in: app)

    XCTAssertEqual(waitForFile(second), "exit=0\n", "the trusted identity asked again")
  }

  /// Catches a Controllers & Permissions window that hides a remembered approval, and a Revoke
  /// that leaves it covering the next run.
  func testControllersAndPermissionsShowsAndRevokesTheApproval() throws {
    let package = try writePackage()
    let app = launchApp()
    let window = mainWindow(in: app)

    defer { try? FileManager.default.removeItem(atPath: package) }

    _ = waitForTerminal(in: app)

    let first = try startRun(package, named: "consent-trust", in: app)
    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    let trustVersion = panel.buttons["pending-requests-trust-version"]

    XCTAssertTrue(
      trustVersion.appears(timeout: 5),
      "the panel offers no version trust. \(panelReport(panel))")
    trustVersion.click()
    XCTAssertEqual(waitForFile(first), "exit=0\n")

    let controllers = openControllers(in: app)
    let approval = controllers.tables["controllers-table"].tableRows.firstMatch

    XCTAssertTrue(approval.appears(timeout: 10), "the approval is not listed")
    approval.click()

    let detail = controllers.staticTexts["controllers-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) { $0.contains("Trusted version of dev.uniterm.uitest.consent") },
      "the detail does not name the selector")

    attach(controllers, named: "controllers-and-permissions")
    controllers.buttons["controllers-revoke"].click()

    XCTAssertTrue(waitUntilGone(approval, timeout: 10), "the approval stayed after Revoke")

    _ = try startRun(package, named: "consent-after-revoke", in: app)

    let indicator = window.descendants(matching: .any)["status-window-pending-permissions"]

    XCTAssertTrue(indicator.appears(timeout: 30), "a revoked approval still covered a run")
  }

  /// Writes a policy file in the current format before launch. `entries` are the entries' own
  /// text, so a test can plant one this build cannot read.
  private func seedPolicy(_ entries: [String]) throws {
    let folder = scratch + "-controller-policy"

    try FileManager.default.createDirectory(
      atPath: folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try write(
      "{\"format\": 3, \"policies\": [\n\(entries.joined(separator: ",\n"))\n]}\n",
      to: folder + "/policy.json")
  }

  private static func approvalText(
    id: String, digest: String, name: String, edition: Int = 0, artifact: String = "package"
  ) -> String {
    """
    {"approved": "2026-11-01T10:00:00Z", "artifact": "\(artifact)", "name": "\(name)", \
    "scopes": [{"edition": \(edition), "kind": "pane-control"}], \
    "selector": {"controller": "\(id)", "kind": "version", "version": "\(digest)"}, \
    "versionOf": "\(id)"}
    """
  }

  /// Catches a window that hides the approvals this build cannot read. The policy file holds one
  /// readable approval and one at an edition no build here knows. The window lists the readable one
  /// and shows one line with the count, saying the other does not apply here and a newer uniterm
  /// may read it.
  func testControllersAndPermissionsCountsTheApprovalsItCannotRead() throws {
    try seedPolicy([
      Self.approvalText(
        id: "dev.uniterm.uitest.readable", digest: String(repeating: "a", count: 64),
        name: "Readable Fixture"),
      Self.approvalText(
        id: "dev.uniterm.uitest.later", digest: String(repeating: "b", count: 64),
        name: "Later Fixture", edition: 9),
    ])

    let app = launchApp()

    _ = waitForTerminal(in: app)

    let controllers = openControllers(in: app)

    XCTAssertTrue(
      controllers.tables["controllers-table"].tableRows.firstMatch.appears(timeout: 10),
      "the readable approval is not listed")

    let line = controllers.staticTexts["controllers-unreadable"]

    XCTAssertTrue(
      waitFor(line, timeout: 10) {
        $0.contains("1 approval") && $0.contains("does not apply here")
          && $0.contains("A newer uniterm may read it")
      }, "the window does not count the approval it cannot read")
    XCTAssertFalse((line.value as? String ?? "").lowercased().contains("wrote"))

    attach(controllers, named: "controllers-and-permissions-unreadable")
  }

  /// Catches a prompt that gives no choice about the older approvals of the thing being trusted.
  /// The policy file holds a version approval of the package at an older version. A run of a new
  /// version asks. The prompt names the older approval, says a live run of it ends, and offers to
  /// keep both with the replace choice on. Trusting replaces it, so one approval remains.
  func testTrustingANewVersionOffersToReplaceTheOlderApproval() throws {
    let package = try writePackage()

    defer { try? FileManager.default.removeItem(atPath: package) }

    try seedPolicy([
      Self.approvalText(
        id: "dev.uniterm.uitest.consent", digest: String(repeating: "a", count: 64),
        name: "Older Consent Fixture")
    ])

    let app = launchApp()

    _ = waitForTerminal(in: app)

    let first = try startRun(package, named: "consent-replace", in: app)
    let panel = openPendingRequests(in: app)
    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    row.click()

    let detail = panel.staticTexts["pending-requests-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 5) {
        $0.contains("replaces 1 older approval of dev.uniterm.uitest.consent")
          && $0.contains("Older Consent Fixture")
          && $0.contains("A live run of a replaced version ends")
      }, "the prompt does not name what it replaces. \(panelReport(panel))")

    let replace = panel.checkBoxes["pending-requests-replace-older"]

    XCTAssertTrue(replace.appears(timeout: 5), "the prompt offers no keep-both choice")
    XCTAssertEqual(replace.value as? Int, 1, "replacing is not the default")

    attach(panel, named: "pending-requests-replace-older")
    panel.buttons["pending-requests-trust-version"].click()
    XCTAssertEqual(waitForFile(first), "exit=0\n")

    let controllers = openControllers(in: app)

    XCTAssertTrue(
      controllers.tables["controllers-table"].tableRows.firstMatch.appears(timeout: 10),
      "the new approval is not listed")
    XCTAssertEqual(
      controllers.tables["controllers-table"].tableRows.count, 1,
      "the older approval stayed after the user chose to replace it")
  }
}

/// The terminal could not be given the keys, so the test stops before it types.
private struct TerminalNotFocused: Error {}
