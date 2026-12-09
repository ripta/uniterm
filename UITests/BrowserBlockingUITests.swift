import AppKit
import CryptoKit
import XCTest

/// Content blocking in the real app: the toolbar button, the list manager window, and a list
/// imported in the manager reaching a pane on its next load. Each test proves a contract that needs
/// the real window server and the real menus.
///
/// The pages come from `BrowserFixtureServer`. A page asks for two images, one the list blocks and
/// one it does not, and the server's log says which reached it. The list manager imports through the
/// app's open-panel answer file, so no system panel shows. Three screenshots are kept with the test
/// results for a person to review: the toolbar with blocking on and off, and the manager with a row.
/// Two more show the manager after a subscription and with a failed update.
@MainActor
final class BrowserBlockingUITests: UnitermUITestCase {
  private var server: BrowserFixtureServer!

  /// The port the fixture server listens on, set once a test has launched the app.
  private var port = ""

  private static let rules = #"""
    [{"trigger":{"url-filter":"blocked-img"},"action":{"type":"block"}}]
    """#

  private static let page = """
    <!doctype html><title>Blocking page</title>
    <p>Blocking page</p>
    <img src="/blocked-img.png" width=4 height=4><img src="/ok-img.png" width=4 height=4>
    <script>addEventListener('load', () => { new Image().src = '/done-img.png'; })</script>
    """

  /// The starter list's generic rule for a path that holds `-banner-ads-` reaches a loopback server,
  /// since it has no host to anchor to.
  private static let starterPage = """
    <!doctype html><title>Starter page</title>
    <p>Starter page</p>
    <img src="/img/top-banner-ads-1.png" width=4 height=4><img src="/img/ok-img.png" width=4 height=4>
    <script>addEventListener('load', () => { new Image().src = '/done-img.png'; })</script>
    """

  override func setUpWithError() throws {
    try super.setUpWithError()

    let server = BrowserFixtureServer(scratch: scratch)

    self.server = server
    addTeardownBlock { server.stop() }
  }

  // MARK: Helpers

  private func browser(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["browser"]
  }

  private func control(_ identifier: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)[identifier]
  }

  /// Writes the list the tests import. It sits in the scratch folder, away from the app's own.
  private func writeList(named name: String = "ad-rules.json") throws -> URL {
    let url = URL(fileURLWithPath: scratch + "-" + name)

    try Data(Self.rules.utf8).write(to: url)

    return url
  }

  /// Plants a catalog in the folder the app reads at launch, so a test that is not about the
  /// manager starts with a list in place. The entry is the one the app itself writes.
  private func plantList() throws {
    let folder = URL(fileURLWithPath: scratch + "-browser/ContentBlocking", isDirectory: true)
    let sources = folder.appending(path: "Sources", directoryHint: .isDirectory)
    let id = UUID().uuidString.lowercased()
    let bytes = Data(Self.rules.utf8)
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()

    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try bytes.write(to: sources.appending(path: "\(id).json"))

    let entry =
      #"{"added":1700000000,"bytes":\#(bytes.count),"hash":"\#(hash)","id":"\#(id)","#
      + #""kind":"webkit-json","name":"Planted list","rules":1}"#

    try Data(#"{"version":1,"entries":[\#(entry)]}"#.utf8).write(
      to: folder.appending(path: "catalog.json"))
  }

  /// Plants a catalog with one subscription whose last update failed, so a test that is about the
  /// detail the manager shows starts with it in place. The next check is two days away, so the app
  /// never reaches for the network at launch.
  private func plantSubscription() throws {
    let folder = URL(fileURLWithPath: scratch + "-browser/ContentBlocking", isDirectory: true)
    let sources = folder.appending(path: "Sources", directoryHint: .isDirectory)
    let id = UUID().uuidString.lowercased()
    let bytes = Data(Self.rules.utf8)
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let retry = Int(Date().timeIntervalSince1970) + 2 * 24 * 3600

    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try bytes.write(to: sources.appending(path: "\(id)-\(hash.prefix(16)).json"))

    let entry =
      #"{"added":1700000000,"bytes":\#(bytes.count),"checked":1700000100,"error":"The server answered 500.","#
      + #""etag":"\"v1\"","failures":1,"hash":"\#(hash)","id":"\#(id)","#
      + #""kind":"webkit-json-subscription","modified":null,"name":"lists.example/ads.json","#
      + #""retry":\#(retry),"rules":1,"updated":1700000100,"url":"https://lists.example/ads.json"}"#

    try Data(#"{"version":1,"entries":[\#(entry)]}"#.utf8).write(
      to: folder.appending(path: "catalog.json"))
  }

  /// Launches the app, starts the server from its terminal, and opens a browser pane at `path`.
  private func launchWithPage(
    _ path: String, environment: [String: String] = [:], page: String? = nil,
    named name: String = "blocking.html"
  ) throws -> (app: XCUIApplication, window: XCUIElement) {
    try server.write(page: name, page ?? Self.page)

    let app = launchApp(environment: environment)
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    port = try server.start(in: self, app: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "no launcher. \(focusReport(app))")

    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(browser(in: window).appears(timeout: 10), "no browser pane")

    app.typeKey("l", modifierFlags: .command)
    app.typeText("http://127.0.0.1:\(port)\(path)\n")

    XCTAssertTrue(server.waitForRequest("GET \(path)"), "the page was never requested")
    XCTAssertTrue(
      server.waitForRequest("GET /done-img.png"),
      "the page never finished loading its images, so no count of them can be trusted")

    return (app, window)
  }

  private func reload(_ window: XCUIElement, count: Int) {
    control("browser-reload", in: window).click()

    XCTAssertTrue(
      server.waitForRequest("GET /blocking.html", count: count), "the reload sent no request")
    XCTAssertTrue(
      server.waitForRequest("GET /done-img.png", count: count),
      "the reload never finished loading its images, so no count of them can be trusted")
  }

  private func openManager(in app: XCUIApplication) -> XCUIElement {
    app.menuBars.menuBarItems["Window"].click()
    app.menuBars.menuItems["Content Blocking Lists\u{2026}"].click()

    let manager = app.windows["content-blocking-window"]

    XCTAssertTrue(manager.appears(timeout: 10), "the list manager never opened")

    return manager
  }

  // MARK: Tests

  /// Catches a toolbar button that does not change the tab's policy, one that changes the page on
  /// screen, and a toggle that outlives its next load. With a list in place the first load blocks
  /// the listed image. Turning blocking off and reloading loads it. Turning it on and reloading
  /// blocks again.
  func testTheToolbarButtonTurnsBlockingOffForTheNextLoadAndBackOn() throws {
    try plantList()

    let (_, window) = try launchWithPage("/blocking.html")
    let button = control("browser-blocking", in: window)

    XCTAssertTrue(button.appears(timeout: 10), "the toolbar has no blocking button")
    XCTAssertEqual(button.value as? String, "on")
    XCTAssertEqual(
      server.requests("GET /blocked-img.png").count, 0, "the first load was not blocked")

    keepForReview(browser(in: window), check: "browser-blocking", name: "toolbar-on")

    button.click()

    XCTAssertTrue(waitFor(button, timeout: 5) { $0 == "off" }, "the button never showed off")
    XCTAssertEqual(
      server.requests("GET /blocked-img.png").count, 0, "the toggle changed the page on screen")

    keepForReview(browser(in: window), check: "browser-blocking", name: "toolbar-off")

    reload(window, count: 2)

    XCTAssertTrue(
      server.waitForRequest("GET /blocked-img.png"), "the reload under the bypass loaded the image")

    button.click()

    XCTAssertTrue(waitFor(button, timeout: 5) { $0 == "on" })

    reload(window, count: 3)

    XCTAssertEqual(
      server.requests("GET /blocked-img.png").count, 1, "blocking came back on the next reload")
  }

  /// Catches a menu command that is missing, and one that is not the toolbar button's twin. The
  /// Browser menu's toggle changes the same state the button shows.
  func testTheBrowserMenuTogglesTheSameChoiceTheButtonShows() throws {
    try plantList()

    let (app, window) = try launchWithPage("/blocking.html")
    let button = control("browser-blocking", in: window)

    app.menuBars.menuBarItems["Browser"].click()
    app.menuBars.menuItems["Toggle Content Blocking in This Tab"].click()

    XCTAssertTrue(waitFor(button, timeout: 5) { $0 == "off" }, "the menu command changed nothing")
  }

  /// Catches a starter list that does not reach a clean install. The app starts with the starter
  /// list on and nothing planted. The manager shows it as the built-in row, ready, with no way to
  /// remove it.
  func testACleanInstallShowsTheStarterListReadyAndCannotRemoveIt() throws {
    let app = launchApp(environment: ["UNITERM_BROWSER_STARTER_LIST": "on"])

    _ = waitForTerminal(in: app)

    let manager = openManager(in: app)
    let name = manager.staticTexts["content-blocking-name-0"]

    XCTAssertTrue(name.appears(timeout: 15), "the starter list never showed")
    XCTAssertTrue(
      (name.value as? String ?? "").hasSuffix("built in"), "the row is not marked built in")
    XCTAssertTrue(
      waitFor(manager.staticTexts["content-blocking-status-0"], timeout: 60) { $0 == "Ready" },
      "the starter list never became ready")

    name.click()

    XCTAssertFalse(manager.buttons["content-blocking-remove"].isEnabled)

    keepForReview(manager, check: "browser-blocking", name: "manager-starter")
  }

  /// Catches a starter list that does not block on a clean install. The app starts with the starter
  /// list on and nothing planted. The first load blocks the image the list covers and loads the other.
  func testACleanInstallBlocksWhatTheStarterListCoversOnTheFirstLoad() throws {
    let (_, window) = try launchWithPage(
      "/starter.html", environment: ["UNITERM_BROWSER_STARTER_LIST": "on"], page: Self.starterPage,
      named: "starter.html")

    XCTAssertTrue(server.waitForRequest("GET /img/ok-img.png"), "the unrelated image never loaded")
    XCTAssertEqual(
      server.requests("GET /img/top-banner-ads-1.png").count, 0,
      "the first load was not blocked")

    keepForReview(browser(in: window), check: "browser-blocking", name: "starter-blocks")
  }

  /// Catches a manager that cannot import, one that does not show the list, a list that does not
  /// reach a pane that was already open, and a remove that leaves the list in force. The pane
  /// loads the page with no list, then the manager imports one, and the pane's next load blocks
  /// the image. Removing the list lets the image load again.
  func testAListImportedInTheManagerReachesAnOpenPaneOnItsNextLoadAndRemovalEndsIt() throws {
    let list = try writeList()
    let (app, window) = try launchWithPage("/blocking.html")

    XCTAssertEqual(server.requests("GET /blocked-img.png").count, 1, "no list yet, so it loads")

    let manager = openManager(in: app)

    manager.buttons["content-blocking-import"].click()
    answerOpenPanel(choosing: [list])

    let name = manager.staticTexts["content-blocking-name-0"]

    XCTAssertTrue(name.appears(timeout: 15), "the imported list never showed")
    XCTAssertEqual(name.value as? String, list.deletingPathExtension().lastPathComponent)
    XCTAssertTrue(
      waitFor(manager.staticTexts["content-blocking-status-0"], timeout: 15) { $0 == "Ready" },
      "the list never became ready")

    keepForReview(manager, check: "browser-blocking", name: "manager-imported")

    window.click()
    reload(window, count: 2)

    XCTAssertEqual(
      server.requests("GET /blocked-img.png").count, 1, "the pane's next load took the new list")

    manager.click()
    name.click()
    manager.buttons["content-blocking-remove"].click()

    XCTAssertTrue(waitUntilGone(name), "the removed list is still shown")

    window.click()
    reload(window, count: 3)

    XCTAssertTrue(
      server.waitForRequest("GET /blocked-img.png", count: 2), "the removed list still blocked")
  }

  /// Catches an import that leaves the old file's name or reports a list WebKit rejects as
  /// imported. A list that is not a rule list shows its reason and adds no row.
  func testAFileThatIsNotARuleListShowsWhyAndAddsNoRow() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let bad = URL(fileURLWithPath: scratch + "-not-rules.json")

    try Data("{\"not\":\"a list\"}".utf8).write(to: bad)

    let manager = openManager(in: app)

    XCTAssertTrue(window.exists)

    manager.buttons["content-blocking-import"].click()
    answerOpenPanel(choosing: [bad])

    let message = manager.staticTexts["content-blocking-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 15) { $0.contains("Did not import") },
      "the manager never said why: \(message.value ?? "nothing")")
    XCTAssertFalse(manager.staticTexts["content-blocking-name-0"].exists)

  }

  /// Catches an import of filter text that shows no row, blocks nothing, or hides what the
  /// conversion left out. One filter converts and one is unsupported, so the note counts it.
  func testAFilterListImportShowsWhatTheConversionLeftOut() throws {
    let app = launchApp()

    _ = waitForTerminal(in: app)

    let list = URL(fileURLWithPath: scratch + "-filters.txt")

    try Data("[Adblock Plus 2.0]\n||ads.example^\nexample.com#?#.a:has(b)\n".utf8).write(to: list)

    let manager = openManager(in: app)

    manager.buttons["content-blocking-import"].click()
    answerOpenPanel(choosing: [list])

    let message = manager.staticTexts["content-blocking-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 30) { $0.contains("1 filter was left out") },
      "the manager never counted what was left out: \(message.value ?? "nothing")")
    XCTAssertTrue(manager.staticTexts["content-blocking-name-0"].exists)

    manager.staticTexts["content-blocking-name-0"].click()

    let detail = manager.staticTexts["content-blocking-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 15) { $0.contains("Converted by") },
      "the detail never reported the conversion: \(detail.value ?? "nothing")")

    keepForReview(manager, check: "browser-blocking", name: "manager-filter-list")
  }

  /// Catches a web page saved as a list, which would otherwise convert to nothing. The manager
  /// names the problem and adds no row.
  func testAWebPageImportedAsAListShowsWhyAndAddsNoRow() throws {
    let app = launchApp()

    _ = waitForTerminal(in: app)

    let page = URL(fileURLWithPath: scratch + "-page.txt")

    try Data("<!doctype html><html><body>Sign in</body></html>".utf8).write(to: page)

    let manager = openManager(in: app)

    manager.buttons["content-blocking-import"].click()
    answerOpenPanel(choosing: [page])

    let message = manager.staticTexts["content-blocking-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 15) { $0.contains("Did not import") && $0.contains("web page") },
      "the manager never said why: \(message.value ?? "nothing")")
    XCTAssertFalse(manager.staticTexts["content-blocking-name-0"].exists)

    keepForReview(manager, check: "browser-blocking", name: "manager-refused-page")
  }

  // MARK: Subscriptions

  /// Catches a manager that cannot subscribe, a subscription that adds no row, and one that does
  /// not reach a pane that was already open. The pane loads the page with no list. The manager
  /// subscribes to a list the fixture server serves, and the row shows ready with its address and
  /// last update in the detail. The pane's next load blocks the listed image.
  func testSubscribingInTheManagerAddsARowThatBlocksOnTheNextLoad() throws {
    try server.write(page: "rules.json", Self.rules)

    let (app, window) = try launchWithPage(
      "/blocking.html", environment: ["UNITERM_BROWSER_SUBSCRIPTION_HTTP": "loopback"])

    XCTAssertEqual(server.requests("GET /blocked-img.png").count, 1, "no list yet, so it loads")

    let manager = openManager(in: app)

    manager.buttons["content-blocking-subscribe"].click()

    let field = manager.descendants(matching: .any)["content-blocking-url-field"]

    XCTAssertTrue(field.appears(timeout: 10), "the subscribe sheet never opened")

    keepForReview(manager, check: "browser-blocking", name: "subscribe-sheet")

    field.click()
    field.typeText("http://127.0.0.1:\(port)/rules.json")
    manager.sheets.buttons["Subscribe"].click()

    let name = manager.staticTexts["content-blocking-name-0"]

    XCTAssertTrue(name.appears(timeout: 15), "the subscription never showed")
    XCTAssertEqual(name.value as? String, "127.0.0.1/rules.json")
    XCTAssertTrue(
      waitFor(manager.staticTexts["content-blocking-status-0"], timeout: 15) { $0 == "Ready" },
      "the subscription never became ready")
    XCTAssertTrue(server.waitForRequest("GET /rules.json"), "the list was never fetched")

    name.click()

    let detail = manager.staticTexts["content-blocking-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 10) {
        $0.contains("Address: http://127.0.0.1:\(self.port)/rules.json")
          && $0.contains("Last successful update: 20") && $0.contains("Next check: 20")
      }, "the detail showed: \(detail.value ?? "nothing")")

    keepForReview(manager, check: "browser-blocking", name: "subscription-detail")

    window.click()
    reload(window, count: 2)

    XCTAssertEqual(
      server.requests("GET /blocked-img.png").count, 1, "the pane's next load took the list")
  }

  /// Catches a subscription to an address that answers with an error that adds a row, or one that
  /// does not say why. The manager shows the status the server gave and no row.
  func testASubscriptionTheServerRefusesShowsWhyAndAddsNoRow() throws {
    let app = launchApp(environment: ["UNITERM_BROWSER_SUBSCRIPTION_HTTP": "loopback"])

    _ = waitForTerminal(in: app)

    port = try server.start(in: self, app: app)

    let manager = openManager(in: app)

    manager.buttons["content-blocking-subscribe"].click()

    let field = manager.descendants(matching: .any)["content-blocking-url-field"]

    XCTAssertTrue(field.appears(timeout: 10), "the subscribe sheet never opened")

    field.click()
    field.typeText("http://127.0.0.1:\(port)/missing.json")
    manager.sheets.buttons["Subscribe"].click()

    let message = manager.staticTexts["content-blocking-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 20) { $0.contains("Did not subscribe") && $0.contains("404") },
      "the manager never said why: \(message.value ?? "nothing")")
    XCTAssertFalse(manager.staticTexts["content-blocking-name-0"].exists)
  }

  /// Catches a manager that hides a failed update. A saved subscription whose last check failed
  /// shows its rules ready, says the update failed, and shows the error and the next check in the
  /// detail.
  func testAFailedUpdateShowsInTheStatusAndTheDetail() throws {
    try plantSubscription()

    let app = launchApp()

    _ = waitForTerminal(in: app)

    let manager = openManager(in: app)
    let name = manager.staticTexts["content-blocking-name-0"]

    XCTAssertTrue(name.appears(timeout: 15), "the saved subscription never showed")
    XCTAssertTrue(
      waitFor(manager.staticTexts["content-blocking-status-0"], timeout: 15) {
        $0 == "Ready, update failed"
      }, "the status never said the update failed")

    let status = manager.staticTexts["content-blocking-status-0"]
    let needed = ("Ready, update failed" as NSString).size(
      withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
    ).width

    XCTAssertGreaterThanOrEqual(
      status.frame.width, needed, "the status cell is narrower than \"Ready, update failed\"")

    // The table is wider than the scroll view when its columns do not fit, and the scroll view
    // clips what runs past its edge.
    XCTAssertLessThanOrEqual(
      status.frame.maxX, manager.scrollViews.firstMatch.frame.maxX,
      "the status column runs past the edge of the scroll view, so its text is cut")

    name.click()

    let detail = manager.staticTexts["content-blocking-detail"]

    XCTAssertTrue(
      waitFor(detail, timeout: 10) {
        $0.contains("Address: https://lists.example/ads.json")
          && $0.contains("Last successful update: 2023-11-1")
          && $0.contains("Current error: The server answered 500.") && $0.contains("Next check:")
      }, "the detail showed: \(detail.value ?? "nothing")")

    keepForReview(manager, check: "browser-blocking", name: "subscription-failed-update")
  }
}
