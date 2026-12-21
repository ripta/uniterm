import AppKit
import XCTest

/// A Janet controller drives a browser pane in the real app: a layout seeds the pane with a
/// loopback page, the controller opens a second tab, which is selected as the user's New Tab
/// would be, and reads it back. Both pages come from a small server on the loopback interface, so
/// nothing leaves the machine.
///
/// The server runs from the terminal's shell, not from the test. The UI test runner is sandboxed
/// with the network client entitlement alone, so a listener in the runner accepts no connection
/// from the app.
///
/// What only the real app shows is the pane's control badge standing clear of the browser's
/// profile button, and the opened tab loading in the pane. The package tests prove the permission
/// rules, ownership, and the refusals one by one. The capture holds synthetic pages only.
@MainActor
final class BrowserRemoteUITests: UnitermUITestCase {
  /// Catches a seed that loads nothing, an opened tab that never loads, a read that does not
  /// answer with the tab's address, and a control badge that covers the profile button or the
  /// tab bar.
  func testAControllerSeedsABrowserPaneOpensATabAndReadsItAndTheBadgeStaysClear() throws {
    let command = try bundledCommand()

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let template = scratch + "-browser.template"
    let script = scratch + "-browser.janet"
    let shell = scratch + "-browser.sh"
    let errors = scratch + "-browser.err"
    let status = scratch + "-browser.status"
    let server = scratch + "-browser.server.pl"
    let portFile = scratch + "-browser.port"
    let requests = scratch + "-browser.requests"

    try write(RequestLogServer.script, to: server)
    try write(
      """
      (declare-permissions {:name "Synthetic Browser Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def source (me :pane-id))

      (def layout
        (uniterm/request-layout
          source
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled
                       :url "http://127.0.0.1:__PORT__/seeded"}]}))

      (def [_ placed] (layout :panes))
      (def browser (placed :pane-id))
      (def opened
        (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:__PORT__/second"}))
      (def page (uniterm/send-command (opened :tab-id) :browser 0 :read {}))

      (print (page :url))
      """, to: template)

    try write(
      """
      /usr/bin/perl "\(server)" "\(portFile)" "\(requests)" &
      serving=$!
      waited=0
      while [ ! -s "\(portFile)" ] && [ $waited -lt 100 ]; do
        waited=$((waited + 1))
        sleep 0.1
      done
      sed "s/__PORT__/$(cat "\(portFile)")/g" "\(template)" > "\(script)"
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).out" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      waited=0
      while [ $waited -lt 300 ]; do
        grep -q '^/seeded$' "\(requests)" 2>/dev/null && grep -q '^/second$' "\(requests)" \
          2>/dev/null && break
        waited=$((waited + 1))
        sleep 0.1
      done
      kill $serving
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    defer {
      for path in [
        template, script, shell, errors, status, status + ".out", server, portFile, requests,
      ] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the script")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)

    let port = try String(contentsOfFile: portFile, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let printed = try String(contentsOfFile: status + ".out", encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: " ").map(String.init)

    XCTAssertEqual(printed.count, 1, "the script printed \(printed)")
    XCTAssertEqual(
      printed[0], "http://127.0.0.1:\(port)/second", "read did not answer with the tab")

    let members = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND identifier != 'pane-1'"))

    XCTAssertTrue(members.firstMatch.waitForExistence(timeout: 40), "the layout opened no pane")

    let pane = String(members.firstMatch.identifier.dropFirst("pane-".count))

    let seen = (try? String(contentsOfFile: requests, encoding: .utf8)) ?? ""
    let paths = seen.split(separator: "\n").map(String.init)

    XCTAssertTrue(
      paths.contains("/seeded") && paths.contains("/second"),
      "the pages were not both requested. The server saw \(paths)")

    let badge = window.buttons["pane-control-\(pane)"]
    let browser = window.groups["pane-\(pane)"].descendants(matching: .any)["browser"]
    let profile = browser.buttons["browser-profile"]

    XCTAssertTrue(badge.appears(timeout: 10), "the browser pane has no control badge")
    XCTAssertTrue(profile.appears(timeout: 10), "the browser pane has no profile button")
    XCTAssertTrue(
      badge.frame.intersection(profile.frame).isNull,
      "the badge \(badge.frame) covers the profile button \(profile.frame)")

    let attachment = XCTAttachment(screenshot: window.screenshot())

    attachment.name = "Browser pane with its control badge beside the profile button"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // MARK: Private capabilities

  private static let loggingPage = """
    <!doctype html><title>Logging</title><p>logging</p>
    <script>
    var n = 0;
    setInterval(function () { console.log('uniterm-ui-log ' + (n++)); }, 300);
    </script>
    """

  /// The private capabilities the shipped compatibility record passes on the macOS build this test
  /// runs on, or nil when the record has no entry for it. A capability the record fails on a build
  /// stays off there, so the test expects it off.
  private static func capabilitiesTheRecordPasses() -> Set<String>? {
    let description = ProcessInfo.processInfo.operatingSystemVersionString

    guard let range = description.range(of: "(Build "),
      let end = description[range.upperBound...].firstIndex(of: ")")
    else { return nil }

    let build = String(description[range.upperBound..<end])
    let record = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(
        "Packages/UnitermKit/Sources/BrowserInspector/Resources/webkit-compatibility.json")

    guard let data = try? Data(contentsOf: record),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let entries = root["entries"] as? [[String: Any]],
      let entry = entries.first(where: { $0["macOSBuild"] as? String == build }),
      let capabilities = entry["capabilities"] as? [String: [String: Any]]
    else { return nil }

    return Set(capabilities.filter { $0.value["result"] as? String == "pass" }.map(\.key))
  }

  /// Catches private capabilities that stay off in the running app, a console watch that delivers
  /// nothing, and a run-script that needs browser input or opens a pop-up when only browser
  /// script is granted. The package tests run these paths in test hosts. Only the real app shows
  /// the capabilities listed and the watch delivering. The script exits with 3 when this macOS
  /// build has no passing compatibility record, and the test skips.
  func testPrivateCapabilitiesAreListedAndAConsoleWatchAndAPlainScriptRunInTheRealApp() throws {
    let command = try bundledCommand()

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    try server.write(page: "logging.html", Self.loggingPage)
    try server.write(page: "seed.html", "<!doctype html><title>Seed</title><p>seed</p>")

    let port = try server.start(in: self, app: app)
    let script = scratch + "-private.janet"
    let shell = scratch + "-private.sh"
    let errors = scratch + "-private.err"
    let status = scratch + "-private.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Private Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read}
        {:kind :browser-console}
        {:kind :browser-script})

      (import uniterm)
      (import uniterm/browser)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled
                       :url "http://127.0.0.1:\(port)/seed.html"}]}))
      (def [_ placed] (layout :panes))
      (def browser (placed :pane-id))

      (def caps (browser/capabilities browser))
      (def names [:browser/console :browser/network-read :browser/network-control
                  :browser/debugger :browser/raw-inspector :browser/gesture-script])
      (each name names
        (print "cap " name " " (if (get caps name) "yes" "no")))
      (unless (find |(get caps $) names) (os/exit 3))

      (def opened
        (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:\(port)/logging.html"}))
      (def tab (opened :tab-id))
      (def reader (browser/events browser tab))

      (browser/watch-console tab)
      (def message (browser/wait-for reader "console-message" 30000))
      (print "log " (message :text))

      (def handle
        (browser/run-script tab "var w = window.open('about:blank'); return w === null" :world :page))
      (print "popup-blocked " (browser/await-result reader handle 20000))
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).out" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, errors, status, status + ".out"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the script")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""
    let printed = (try? String(contentsOfFile: status + ".out", encoding: .utf8)) ?? ""

    if result == "exit=3\n" {
      throw XCTSkip("this macOS build has no passing compatibility record: \(printed)")
    }

    XCTAssertEqual(result, "exit=0\n", "\(errorText)\n\(printed)")

    let lines = printed.split(separator: "\n").map(String.init)

    let passing = try XCTUnwrap(
      Self.capabilitiesTheRecordPasses(), "the shipped record has no entry for this macOS build")

    for name in [
      "console", "network-read", "network-control", "debugger", "raw-inspector", "gesture-script",
    ] {
      let expected = passing.contains("browser/\(name)") ? "yes" : "no"

      XCTAssertTrue(
        lines.contains("cap browser/\(name) \(expected)"),
        "\(name) should be \(expected) on this build, as the record says, in \(lines)")
    }

    XCTAssertTrue(lines.contains { $0.hasPrefix("log uniterm-ui-log ") }, "no page log in \(lines)")
    XCTAssertTrue(
      lines.contains("popup-blocked true"), "run-script with browser script alone: \(lines)")
  }

  // MARK: A paused page

  private static let tickingPage = """
    <!doctype html><title>Ticking</title><p id=t>0</p>
    <script>
    var count = 0;
    setInterval(function () { count++; document.getElementById('t').textContent = count; }, 100);
    </script>
    """

  /// Starts a controller that pauses a ticking page and holds the pause for about a minute. With
  /// `background` it opens a second tab afterward, which puts the paused one behind. The script
  /// exits with 3 when this build's browser has no debugger capability, and the tests skip.
  private func startPausedPage(
    appearance: String, background: Bool
  ) throws -> (app: XCUIApplication, window: XCUIElement) {
    let command = try bundledCommand()

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)
    try server.write(page: "ticking.html", Self.tickingPage)
    try server.write(page: "second.html", "<!doctype html><title>Second</title><p>second</p>")

    let port = try server.start(in: self, app: app)
    let script = scratch + "-paused.janet"
    let shell = scratch + "-paused.sh"
    let errors = scratch + "-paused.err"
    let status = scratch + "-paused.status"
    let second =
      background
      ? "(uniterm/send-command browser :browser 0 :open {:url \"http://127.0.0.1:\(port)/second.html\"})"
      : ""

    try write(
      """
      (declare-permissions {:name "Synthetic Debug Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read}
        {:kind :browser-debug})

      (import uniterm)
      (import uniterm/browser)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled
                       :url "http://127.0.0.1:\(port)/second.html"}]}))
      (def [_ placed] (layout :panes))
      (def browser (placed :pane-id))

      (def caps (browser/capabilities browser))
      (unless (get caps :browser/debugger) (os/exit 3))

      (def opened
        (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:\(port)/ticking.html"}))
      (def tab (opened :tab-id))

      (os/sleep 2)
      (browser/watch-debugger tab)
      (os/sleep 3)
      (browser/pause tab)
      (os/sleep 3)
      \(second)
      (for i 0 60 (os/sleep 1))
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).out" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, errors, status, status + ".out"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    return (app, window)
  }

  private func skipWhenTheScriptExited() throws {
    let text = try? String(contentsOfFile: scratch + "-paused.status", encoding: .utf8)

    if text == "exit=3\n" { throw XCTSkip("this build's browser has no debugger capability") }
  }

  /// Catches a pause card that never covers the paused page, one without Resume and Stop, and a
  /// Resume that leaves the card up. The screenshots show the card in each appearance. It also
  /// catches a paused page taken out of the accessibility tree: a page paused in the debugger still
  /// answers, so its text stays in reach.
  func testAPausedPageShowsACardAndResumeClearsIt() throws {
    try checkThePauseCard(appearance: "light")
  }

  func testAPausedPageShowsACardAndResumeClearsItDark() throws {
    try checkThePauseCard(appearance: "dark")
  }

  private func checkThePauseCard(appearance: String) throws {
    let (_, window) = try startPausedPage(appearance: appearance, background: false)
    let card = window.descendants(matching: .any)["browser-paused"]
    let resume = window.descendants(matching: .any)["browser-paused-resume"]
    let stop = window.descendants(matching: .any)["browser-paused-stop"]

    guard card.appears(timeout: 35) else {
      try skipWhenTheScriptExited()

      return XCTFail("the pause card never appeared")
    }

    XCTAssertTrue(resume.appears(timeout: 5), "no Resume button")
    XCTAssertTrue(stop.appears(timeout: 5), "no Stop button")
    XCTAssertTrue(
      window.descendants(matching: .any)["browser-paused-controller"].exists,
      "the card does not say a controller paused the page")
    XCTAssertTrue(
      window.webViews.firstMatch.staticTexts.firstMatch.exists,
      "the paused page's text is out of reach")

    keepForReview(window, check: "browser-pause-card", name: "\(appearance)-paused")

    resume.click()

    XCTAssertTrue(waitUntilGone(card, timeout: 15), "Resume left the pause card up")

    keepForReview(window, check: "browser-pause-card", name: "\(appearance)-resumed")
  }

  /// Catches a paused page in a background tab that shows nothing in the tab bar. The marker is the
  /// only sign of a pause the user is not looking at.
  func testAPausedBackgroundTabShowsAMarkerInTheTabBar() throws {
    let (_, window) = try startPausedPage(appearance: "light", background: true)
    let marker = window.descendants(matching: .any)
      .matching(
        NSPredicate(format: "identifier BEGINSWITH 'tab-' AND identifier CONTAINS '-marker-paused'")
      ).firstMatch

    guard marker.appears(timeout: 35) else {
      try skipWhenTheScriptExited()

      return XCTFail("the paused background tab shows no marker")
    }

    let card = window.descendants(matching: .any)["browser-paused"]

    XCTAssertTrue(
      waitUntilGone(card, timeout: 25),
      "the second tab never covered the paused one, so it is not behind")
    XCTAssertTrue(marker.exists, "the marker left with the pause card")

    keepForReview(window, check: "browser-pause-marker", name: "light-background")
  }

  // MARK: A program's keys

  /// Catches a program's key that reaches the app menu. WebKit sends a key the page leaves unhandled
  /// back through the application, where a plain letter can match an item, such as the Edit menu's own
  /// Start Dictation and Emoji & Symbols. The page has no field, so it handles no letter. It reports
  /// each key as it comes up, and WebKit has answered for a key before it sends the next one. The log
  /// holds the menu items the test itself ran, which shows that it records.
  func testAProgramsKeyThatThePageLeavesUnhandledReachesNoMenuItem() throws {
    let command = try bundledCommand()

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let hook = scratch + "-browser-hook"
    let app = launchApp(environment: ["UNITERM_TEST_BROWSER_DIR": hook])
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)
    try server.write(
      page: "keys.html",
      """
      <!doctype html><title>Keys</title><p>No field here</p>
      <script>
      document.addEventListener('keyup', function (e) { fetch('/report?up=' + e.key); });
      fetch('/report?loaded');
      </script>
      """)

    let port = try server.start(in: self, app: app)
    let script = scratch + "-keys.janet"
    let shell = scratch + "-keys.sh"

    try write(
      """
      (declare-permissions {:name "Synthetic Typing Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read}
        {:kind :browser-input})

      (import uniterm)
      (import uniterm/browser)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled
                       :url "http://127.0.0.1:\(port)/missing.html"}]}))
      (def [_ placed] (layout :panes))
      (def opened
        (uniterm/send-command (placed :pane-id) :browser 0 :open
          {:url "http://127.0.0.1:\(port)/keys.html"}))

      (os/sleep 3)
      (browser/type-text (opened :tab-id) "adez")
      (os/sleep 20)
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(script).out" 2>&1
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, script + ".out"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertTrue(
      server.waitForRequest("GET /report?up=z", timeout: 40),
      "the keys never reached the page. \(server.requests) \(text(of: script + ".out"))")

    let ran = text(of: hook + "/menu-actions").split(separator: "\n").map(String.init)

    XCTAssertFalse(ran.isEmpty, "the log recorded none of the test's own menu items")
    XCTAssertFalse(
      ran.contains { $0.contains("Dictation") || $0.contains("Emoji") },
      "a program's key ran a menu item. \(ran)")
  }

  // MARK: A dialog in a controller's tab

  private static let confirmMessage = "Delete the synthetic draft?"

  /// The page asks only once the server serves `/go.txt`, which the test writes when it is ready.
  /// It paints first, so the card sits over a page and not over a blank tab.
  private static let confirmPage = """
    <!doctype html><title>Confirm</title><p>Confirm fixture</p>
    <script>
    function ask() {
      requestAnimationFrame(function () {
        requestAnimationFrame(function () { confirm('\(confirmMessage)'); });
      });
    }
    function poll() {
      fetch('/go.txt').then(function (answer) {
        if (answer.ok) { ask(); } else { setTimeout(poll, 200); }
      });
    }
    poll();
    </script>
    """

  /// A browser pane beside the source pane, seeded with a loopback page, as Janet source that
  /// binds the pane to `browser`.
  private func browserLayoutSource(port: String) -> String {
    """
    (def me (get (uniterm/list-windows) 0))
    (def layout
      (uniterm/request-layout
        (me :pane-id)
        {:split :row
         :children [{:pane-id (me :pane-id)}
                    {:open :browser :control :remote-controlled
                     :url "http://127.0.0.1:\(port)/seed.html"}]}))
    (def [_ placed] (layout :panes))
    (def browser (placed :pane-id))
    """
  }

  private func text(of path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
  }

  /// Keeps a screenshot for the review of a controller's tab while its page waits on a
  /// confirmation, with the controller holding browser script. That is the state in which the card
  /// carries its controller note. Catches a dialog in such a tab that never reaches its controller,
  /// or reaches it already answered, which the script reads from its `dialog-opened` event.
  ///
  /// It also catches a page under its own dialog that stays in the accessibility tree. Its content
  /// process answers nothing while it waits, so an accessibility snapshot of the app never returned,
  /// and one query cost XCTest's whole 65 second wait. The test reads the card's controller note and
  /// the element with keyboard focus while the page waits. The controller hears of the dialog only
  /// after the app holds it, so no query reaches the page while it still runs. The capture is the
  /// window's rectangle of a screen capture.
  func testADialogInAControllersTabShowsTheControllerNoteLight() throws {
    try checkTheControllerNote(appearance: "light")
  }

  /// Catches the same regressions as `testADialogInAControllersTabShowsTheControllerNoteLight`,
  /// with the screenshot in Dark.
  func testADialogInAControllersTabShowsTheControllerNoteDark() throws {
    try checkTheControllerNote(appearance: "dark")
  }

  private func checkTheControllerNote(appearance: String) throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)
    try server.write(page: "seed.html", "<!doctype html><title>Seed</title><p>seed</p>")
    try server.write(page: "confirm.html", Self.confirmPage)

    let port = try server.start(in: self, app: app)

    // The note shows only while the tab's owner holds its powers, so the run outlives the test.
    let run = try startScript(
      """
      (declare-permissions {:name "Synthetic Dialog Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-script})

      (import uniterm)
      (import uniterm/browser)

      \(browserLayoutSource(port: port))

      (def opened
        (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:\(port)/confirm.html"}))
      (def reader (browser/events browser (opened :tab-id) :cursor (opened :cursor)))
      (def dialog (browser/wait-for reader "dialog-opened" 60000))

      (print "dialog " (dialog :type) " answered=" (dialog :answered) " " (dialog :message))
      (flush)

      (for i 0 120 (os/sleep 1))
      """, named: "dialog", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertTrue(
      server.waitForRequest("GET /go.txt"),
      "the controller's tab never loaded its page. The script's status: "
        + "\(text(of: run.status)) \(text(of: run.errors))")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let frame = window.frame

    try server.write(page: "go.txt", "go\n")

    XCTAssertTrue(
      pollUntil(timeout: 35) { text(of: run.output).hasSuffix("\n") },
      "the controller never saw the dialog open. The script's status: "
        + "\(text(of: run.status)) \(text(of: run.errors))")
    XCTAssertEqual(
      text(of: run.output), "dialog confirm answered=false \(Self.confirmMessage)\n")

    let note = window.descendants(matching: .any)["browser-dialog-controller"]

    XCTAssertTrue(note.appears(timeout: 10), "the card's controller note cannot be read")
    XCTAssertEqual(
      note.value as? String, "A controller drives this tab. It can answer this dialog for you.")

    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch

    XCTAssertNotEqual(
      focused.exists ? focused.identifier : nil, "browser-web",
      "the waiting page holds the keyboard")

    settleForScreenshot()

    try keepScreenRegionForReview(
      frame, check: "uterm-019-m3-dialog-controller-note", name: "\(appearance)-confirm")
  }

  /// Keeps the part of the main screen that `frame` covers, under the name a review screenshot
  /// has. `frame` is a window's frame, read while the app still answered accessibility queries.
  /// It stands in for `keepForReview` where no element can be resolved. The capture is of the
  /// screen, as an element's is, so the app that was frontmost is kept beside it.
  private func keepScreenRegionForReview(_ frame: CGRect, check: String, name: String) throws {
    let screen = try XCTUnwrap(NSScreen.screens.first, "no screen").frame.size

    XCTAssertTrue(
      CGRect(origin: .zero, size: screen).contains(frame),
      "the window \(frame) is not whole on the main screen, which is \(screen)")

    let capture = try XCTUnwrap(
      XCUIScreen.main.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      "the screen capture could not be read")
    let scale = CGFloat(capture.width) / screen.width
    let region = CGRect(
      x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale,
      height: frame.height * scale
    ).integral
    let cropped = try XCTUnwrap(capture.cropping(to: region), "the capture holds no window")
    let attachment = XCTAttachment(image: NSImage(cgImage: cropped, size: frame.size))

    attachment.name = "review--\(check)--\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)

    let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
    let record = XCTAttachment(string: "Review capture \(check)--\(name): frontmost \(frontmost)")

    record.name = "review-frontmost--\(check)--\(name).txt"
    record.lifetime = .keepAlways
    add(record)
  }

  // MARK: Page output

  private static let needlePage = """
    <!doctype html><title>Needle</title>
    <h1>Page output fixture</h1><p>The text uniterm-needle sits in this page.</p>
    """

  /// Catches a `pdf` whose bytes are not a PDF once they cross the script wire, and a `find` that
  /// answers the same for text the page holds and text it does not. The package tests prove both
  /// commands in a test host. Only the real app shows the bytes and the answer reaching a
  /// controller's script. The test cannot prove what the PDF shows.
  func testAControllerReadsAPagesPDFHeaderAndAFindResult() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)
    try server.write(page: "seed.html", "<!doctype html><title>Seed</title><p>seed</p>")
    try server.write(page: "needle.html", Self.needlePage)

    let port = try server.start(in: self, app: app)
    let run = try startScript(
      """
      (declare-permissions {:name "Synthetic Page Output Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read}
        {:kind :pane-capture})

      (import uniterm)
      (import uniterm/browser)

      \(browserLayoutSource(port: port))

      (def opened
        (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:\(port)/needle.html"}))
      (def tab (opened :tab-id))
      (def reader (browser/events browser tab :cursor (opened :cursor)))

      (browser/wait-for reader "navigation-finished" 30000)

      (def document (browser/await-bytes reader (browser/pdf tab) 30000))
      (print "pdf-header " (string/slice document 0 (min 5 (length document))))

      (def present (browser/await-find reader (browser/find-text tab "uniterm-needle") 30000))
      (print "present " (get present "match-found"))

      (def absent (browser/await-find reader (browser/find-text tab "uniterm-absent") 30000))
      (print "absent " (get absent "match-found"))
      """, named: "page-output", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(run.status), "the script never ended")
    let lines = text(of: run.output).split(separator: "\n").map(String.init)

    XCTAssertEqual(result, "exit=0\n", "\(text(of: run.errors))\n\(lines)")
    XCTAssertTrue(
      lines.contains("pdf-header %PDF-"), "the PDF's bytes do not start a PDF: \(lines)")
    XCTAssertTrue(lines.contains("present true"), "find missed text the page holds: \(lines)")
    XCTAssertTrue(lines.contains("absent false"), "find matched text the page lacks: \(lines)")
  }

  /// A page about 6,000 points tall with a word near its end. It reports its scroll offset and its
  /// selection to the server whenever either changes. Its title turns to Go once the server serves
  /// `/go.txt`, which the test writes after its first screenshot.
  private static let tallPage = """
    <!doctype html><title>Tall</title>
    <h1>Top of the tall fixture</h1>
    <div style="height:6000px"></div>
    <p>The word uniterm-far-needle sits near the end.</p>
    <div style="height:200px"></div>
    <script>
    function report() {
      fetch('/report?y=' + Math.round(window.scrollY) + '&sel='
        + encodeURIComponent(String(window.getSelection())));
    }
    window.addEventListener('scroll', report);
    document.addEventListener('selectionchange', report);
    function poll() {
      fetch('/go.txt').then(function (answer) {
        if (answer.ok) { document.title = 'Go'; } else { setTimeout(poll, 200); }
      });
    }
    poll();
    </script>
    """

  /// Keeps a controller's tab before and after its find, for a person to judge. Catches a find that
  /// answers without the match, that leaves the page at its top, or that selects nothing. The page
  /// reports its scroll offset and selection to the server, so the test reads both from the log,
  /// and the matched paragraph must sit inside the pane once the find answers.
  ///
  /// The script waits after the page loads until the page's title turns to Go, which the test sets
  /// off after the first screenshot. The selection's color is WebKit's own.
  func testAControllersFindScrollsToItsMatchAndSelectsIt() throws {
    let check = "uterm-019-m4-find-on-screen"

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)
    try server.write(page: "seed.html", "<!doctype html><title>Seed</title><p>seed</p>")
    try server.write(page: "tall.html", Self.tallPage)

    let port = try server.start(in: self, app: app)
    let run = try startScript(
      """
      (declare-permissions {:name "Synthetic Find Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read}
        {:kind :pane-capture})

      (import uniterm)
      (import uniterm/browser)

      \(browserLayoutSource(port: port))

      (def opened
        (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:\(port)/tall.html"}))
      (def tab (opened :tab-id))
      (def reader (browser/events browser tab :cursor (opened :cursor)))

      (browser/wait-for reader "navigation-finished" 30000)
      (print "loaded")
      (flush)

      (var waited 0)

      (while (and (not= ((uniterm/send-command tab :browser 0 :read {}) :title) "Go")
                  (< waited 600))
        (os/sleep 0.1)
        (++ waited))

      (def found (browser/await-find reader (browser/find-text tab "uniterm-far-needle") 30000))
      (print "present " (get found "match-found"))
      """, named: "far-find", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertEqual(
      waitForFile(run.output, timeout: 40), "loaded\n",
      "the controller's tab never loaded. The script's status: "
        + "\(text(of: run.status)) \(text(of: run.errors))")

    let pane = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND identifier != 'pane-1'")
    ).firstMatch
    let page = window.webViews.firstMatch
    // An exact match, since a CONTAINS predicate throws on any element of the page whose value is a
    // number.
    let needle = page.staticTexts["The word uniterm-far-needle sits near the end."]

    XCTAssertTrue(pane.appears(timeout: 10), "the layout opened no pane")
    XCTAssertTrue(
      page.staticTexts["Top of the tall fixture"].appears(timeout: 15), "the page never showed")

    settleForScreenshot()
    keepForReview(pane, check: check, name: "light-before")

    try server.write(page: "go.txt", "go\n")

    let result = try XCTUnwrap(waitForFile(run.status), "the script never ended")

    XCTAssertEqual(result, "exit=0\n", "\(text(of: run.errors))\n\(text(of: run.output))")
    XCTAssertEqual(text(of: run.output), "loaded\npresent true\n", "find missed the far word")

    // The page reports its state on every scroll and every selection change. The reports can reach
    // the log out of order, so the test looks for one that holds both the scroll and the match.
    func scrolledToTheSelectedMatch(_ line: String) -> Bool {
      guard let offset = firstMatch(#"y=(-?\d+)"#, in: line).flatMap({ Int($0) }) else {
        return false
      }

      let selection = firstMatch(#"sel=([^ &]*)"#, in: line)?.removingPercentEncoding ?? ""

      return offset > 3000 && selection == "uniterm-far-needle"
    }

    XCTAssertTrue(
      pollUntil(timeout: 15) {
        server.requests("GET /report?y=").contains { scrolledToTheSelectedMatch($0) }
      },
      "the find did not scroll to its match and select it. The page's reports: "
        + "\(server.requests("GET /report?"))")
    XCTAssertTrue(needle.exists, "the page has no matched paragraph")
    XCTAssertTrue(
      pane.frame.contains(CGPoint(x: needle.frame.midX, y: needle.frame.midY)),
      "the matched paragraph \(needle.frame) is outside the pane \(pane.frame)")

    settleForScreenshot()
    keepForReview(pane, check: check, name: "light-match")
  }

  // MARK: Saving tabs

  /// The source of a controller that holds pane control alone, makes a browser pane beside its
  /// own, and runs `body` with the pane's identity bound to `browser`. The pane loads nothing.
  private func saveControllerSource(_ body: String) -> String {
    """
    (declare-permissions {:name "Synthetic Save Controller"}
      {:kind :pane-control})

    (import uniterm)
    (import uniterm/browser)

    (def me (get (uniterm/list-windows) 0))
    (def layout
      (uniterm/request-layout
        (me :pane-id)
        {:split :row
         :children [{:pane-id (me :pane-id)}
                    {:open :browser :control :remote-controlled}]}))
    (def [_ placed] (layout :panes))
    (def browser (placed :pane-id))

    \(body)
    """
  }

  /// Catches a program's save that shows no panel, another panel than the user's, or a wait that
  /// does not report the file the user saved. A controller with pane control alone asks to save
  /// its browser pane's tabs. The user's Save Tabs As panel shows as a sheet with its format
  /// control at the tab set, the user saves, and the controller reads saved with the path.
  func testAControllersSaveTabsShowsTheUsersPanelAndWaitSaveReportsThePath() throws {
    try FileManager.default.createDirectory(
      at: downloadsDirectory, withIntermediateDirectories: true)
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      saveControllerSource(
        """
        (def handle (browser/save-tabs browser))
        (def outcome (browser/wait-save browser handle))
        (print (outcome :outcome) " " (outcome :path))
        """), named: "program-save", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let panel = window.sheets.firstMatch

    XCTAssertTrue(panel.appears(timeout: 30), "save-tabs never showed a save panel")

    let format = panel.popUpButtons.matching(NSPredicate(format: "value == 'uniterm Tab Set'"))
      .firstMatch

    XCTAssertTrue(format.appears(timeout: 20), "the panel shows no format control at the tab set")

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "browser-program-save-panel"
    shot.lifetime = .keepAlways
    add(shot)

    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitForNoSheet(in: window, timeout: 20), "the panel never closed")

    let result = try XCTUnwrap(waitForFile(run.status), "the script never ended")
    let saved = downloadsDirectory.appendingPathComponent("Tabs.uniterm-tabs").path
    let printed = text(of: run.output).trimmingCharacters(in: .whitespacesAndNewlines)

    XCTAssertEqual(result, "exit=0\n", text(of: run.errors))
    XCTAssertTrue(printed.hasPrefix("saved "), printed)

    // The panel may spell the folder through `/private`, so both paths are resolved.
    XCTAssertEqual(
      URL(fileURLWithPath: String(printed.dropFirst("saved ".count))).resolvingSymlinksInPath()
        .path,
      URL(fileURLWithPath: saved).resolvingSymlinksInPath().path)
    XCTAssertTrue(
      waitForFile(saved, timeout: 20)?.contains("\"dev.uniterm.tabs\"") ?? false,
      "no tab set at \(saved)")
  }

  /// Catches a discard that leaves the panel up or writes a file, and a freed handle that still
  /// answers. The controller discards its handle at once, and its wait on the freed handle is
  /// not found. No sheet stays on the window, and nothing is written.
  func testAControllersDiscardSaveDismissesThePanelAndWritesNothing() throws {
    try FileManager.default.createDirectory(
      at: downloadsDirectory, withIntermediateDirectories: true)
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      saveControllerSource(
        """
        (def handle (browser/save-tabs browser))
        (browser/discard-save browser handle)
        (def [ok failure] (protect (browser/wait-save browser handle)))
        (print "discarded " ok " " (failure :kind))
        """), named: "program-discard", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(run.status), "the script never ended")

    XCTAssertEqual(result, "exit=0\n", text(of: run.errors))
    XCTAssertEqual(
      text(of: run.output).trimmingCharacters(in: .whitespacesAndNewlines),
      "discarded false not-found")
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 20), "the discarded panel stayed up")
    XCTAssertEqual(
      (try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? [], [],
      "a discarded save wrote a file")

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "browser-program-save-discarded"
    shot.lifetime = .keepAlways
    add(shot)
  }
}
