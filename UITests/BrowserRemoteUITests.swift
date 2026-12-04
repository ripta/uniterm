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

    for name in [
      "console", "network-read", "network-control", "debugger", "raw-inspector", "gesture-script",
    ] {
      XCTAssertTrue(lines.contains("cap browser/\(name) yes"), "\(name) is off in \(lines)")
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
  /// Resume that leaves the card up. The screenshots show the card in each appearance.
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
}
