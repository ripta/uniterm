import AppKit
import XCTest

/// Drives browser pages from a loopback server in the real app. Each test proves a contract that
/// needs the real window server: a click or a key press that reaches the page, a quit and a
/// relaunch, the web view's own context menu, the status bar, or a page whose content process ends.
///
/// The pages come from `BrowserFixtureServer`, which the terminal's shell starts. Downloads land in
/// the test's scratch folder, never in the developer's Downloads folder, and the store is in memory
/// unless a test names a throwaway one.
@MainActor
final class BrowserPageUITests: UnitermUITestCase {
  private var server: BrowserFixtureServer!

  override func setUpWithError() throws {
    try super.setUpWithError()

    let server = BrowserFixtureServer(scratch: scratch)

    self.server = server
    addTeardownBlock { server.stop() }
  }

  // MARK: Pages

  private static let appLink = """
    <!doctype html><title>App link</title>
    <p><a id=maps href="maps://?q=Example">Open the Maps app</a></p>
    <p><button id=focus>Focus the link in 3 seconds</button></p>
    <p id=state>The link does not have focus.</p>
    <script>
    document.getElementById('focus').addEventListener('click', function () {
      setTimeout(function () {
        document.getElementById('maps').focus();
        document.getElementById('state').textContent =
          'The link has focus. Press Return now, without touching the mouse.';
        fetch('/report?focused=' + (document.activeElement.id || 'none'));
      }, 3000);
    });
    </script>
    """

  private static let downloads = """
    <!doctype html><title>Downloads</title>
    <p><a href="/linked-file.txt">A text file that the browser shows</a></p>
    <p><a href="/slow/uhc-sample-download.bin">Slow download</a></p>
    <p><a href="/slow/uhc-a-very-long-synthetic-download-name.bin">Slow download with a long name</a></p>
    """

  private static let linkedFile =
    "This is a synthetic text file for the Download Linked File hand check.\n"

  private static let imagePage = """
    <!doctype html><title>Image</title>
    <p><img src="/synthetic-image.svg" alt="A synthetic image" width="80" height="60"></p>
    """

  private static let image = """
    <svg xmlns="http://www.w3.org/2000/svg" width="80" height="60">\
    <rect width="80" height="60" fill="#2a6fdb"/></svg>
    """

  private static let stop = """
    <!doctype html><title>Stop fixture</title><p>Stop fixture</p>
    """

  // MARK: Helpers

  private func browser(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["browser"]
  }

  private func addressField(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["browser-address"]
  }

  private func web(in window: XCUIElement) -> XCUIElement {
    window.webViews.firstMatch
  }

  private func statusMessage(in window: XCUIElement) -> XCUIElement {
    window.staticTexts["status-message"]
  }

  /// The applet segments on the status bar. The Loading segment shifts the download segment's
  /// index, so a test matches every applet segment, never one index.
  private func appletSegments(in window: XCUIElement) -> [String] {
    window.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'status-applet-'"))
      .allElementsBoundByIndex
      .compactMap { $0.exists ? ($0.value as? String) ?? $0.label : nil }
  }

  private func waitForSegment(
    in window: XCUIElement, timeout: TimeInterval = 20, _ condition: @escaping (String) -> Bool
  ) -> Bool {
    pollUntil(timeout: timeout) { appletSegments(in: window).contains(where: condition) }
  }

  private func noDownloadSegment(in window: XCUIElement) -> Bool {
    !appletSegments(in: window).contains { $0.contains("uhc-") || $0.hasSuffix(" downloads") }
  }

  /// Launches the app, starts the server from its terminal, and opens a browser pane beside the
  /// terminal at `path`. Returns the window once the server saw the page's request.
  private func launchWithPage(
    _ path: String, environment: [String: String] = [:], settings: [String: String] = [:]
  ) throws -> (app: XCUIApplication, window: XCUIElement, port: String) {
    let app = launchApp(environment: environment, settings: settings)
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let port = try server.start(in: self, app: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "no launcher. \(focusReport(app))")

    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(browser(in: window).appears(timeout: 10), "no browser pane")

    navigate(app, to: "http://127.0.0.1:\(port)\(path)")
    XCTAssertTrue(server.waitForRequest("GET \(path)"), "the page was never requested")

    return (app, window, port)
  }

  private func navigate(_ app: XCUIApplication, to address: String) {
    app.typeKey("l", modifierFlags: .command)
    app.typeText(address + "\n")
  }

  private func isMapsRunning() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Maps").isEmpty
  }

  // MARK: Links to another app

  /// Catches a real click on a link to another app that the tab does not count as the user's, which
  /// would refuse it with a warning, and a Cancel that opens the app anyway. XCUITest's click goes
  /// through the window server, so the web view sees a real mouse-up. The window's router asks
  /// "Open this link in Maps?", offers Open in Maps and Cancel, and Cancel leaves the page where it
  /// was. The package tests drive the mouse-up handler with a built event, which this replaces.
  func testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing() throws {
    try server.write(page: "app-link.html", Self.appLink)

    let mapsWasRunning = isMapsRunning()
    let (_, window, _) = try launchWithPage("/app-link.html")
    let link = web(in: window).links["Open the Maps app"]

    XCTAssertTrue(link.appears(timeout: 15), "the page shows no link")
    link.click()

    let sheet = window.sheets.firstMatch

    XCTAssertTrue(sheet.appears(timeout: 10), "the click raised no question")
    XCTAssertTrue(
      sheet.staticTexts["Open this link in Maps?"].exists,
      "the question is not about Maps: \(sheet.staticTexts.allElementsBoundByIndex.map(\.value))")
    XCTAssertTrue(
      sheet.staticTexts.matching(
        NSPredicate(format: "value CONTAINS %@", "maps://?q=Example")
      ).firstMatch.exists, "the question does not name the address")
    XCTAssertTrue(sheet.buttons["Open in Maps"].exists, "the question offers no Open")

    // The tab holds WebKit's policy decision for the link while the question waits. The page's
    // process goes on running, so a query of the page answers, and the page stays in reach.
    XCTAssertTrue(link.exists, "the page does not answer while the question waits")

    let cancel = sheet.buttons["Cancel"]

    XCTAssertTrue(cancel.exists, "the question offers no Cancel")
    cancel.click()

    XCTAssertTrue(waitForNoSheet(in: window), "Cancel left the question up")
    XCTAssertTrue(link.exists, "the page left App link after Cancel")
    XCTAssertTrue(
      (addressField(in: window).value as? String ?? "").hasSuffix("/app-link.html"),
      "the address changed after Cancel")

    if !mapsWasRunning {
      XCTAssertFalse(
        pollUntil(timeout: 3) { isMapsRunning() }, "Maps opened after Cancel")
    }
  }

  /// Catches a key press on a focused link that the tab trusts as the user's, which would ask or
  /// open the app, and a refusal that says nothing. The page focuses its link three seconds after a
  /// click, past the one second a click is trusted for, and Return goes through the window server.
  /// No question shows, and the status bar and its history carry the refusal.
  func testReturnOnAFocusedLinkToAnotherAppIsRefusedWithANotice() throws {
    try server.write(page: "app-link.html", Self.appLink)

    let (app, window, _) = try launchWithPage("/app-link.html")
    let button = web(in: window).buttons["Focus the link in 3 seconds"]

    XCTAssertTrue(button.appears(timeout: 15), "the page shows no button")
    button.click()

    XCTAssertTrue(
      server.waitForRequest("GET /report?focused=maps", timeout: 10),
      "the page never focused its link. The server saw \(server.requests)")

    app.typeKey(.return, modifierFlags: [])

    let refusal =
      "Did not open maps://?q=Example. A page can open another app only from a click on its "
      + "link, and this was not one."

    XCTAssertTrue(
      waitFor(statusMessage(in: window), timeout: 10) { $0.contains(refusal) },
      "the status bar never showed the refusal. \(focusReport(app))")
    XCTAssertFalse(window.sheets.firstMatch.exists, "the key press raised a question")

    app.typeKey("m", modifierFlags: [.command, .shift])

    let rows = window.staticTexts.matching(identifier: "history-row")

    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")
    XCTAssertTrue(
      rows.allElementsBoundByIndex.contains { ($0.value as? String ?? "").contains(refusal) },
      "the history holds no refusal")

    app.typeKey("m", modifierFlags: [.command, .shift])
  }

  // MARK: Links in a new tab

  private static let opener = """
    <!doctype html><title>Opener</title>
    <p><a href="/target.html">Open the target page</a></p>
    """

  private static let target = """
    <!doctype html><title>Target</title><p>Target fixture</p>
    """

  private func tab(_ index: Int, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["tab-\(index)"]
  }

  /// Catches a Cmd-click that follows the link in the opener's own tab, opens a window, puts the
  /// new tab at the end of the bar, or leaves it unselected. A blank tab sits after the opener
  /// first, so a tab at the end and a tab right after the opener are different places. XCUITest's
  /// click goes through the window server with Command held, so the web view sees a real mouse-up.
  /// The test cannot tell which of WebKit's two paths, a navigation or a new window request,
  /// carried the click.
  func testACommandClickOnALinkOpensASelectedTabRightAfterItsOpener() throws {
    try server.write(page: "opener.html", Self.opener)
    try server.write(page: "target.html", Self.target)

    let (app, window, _) = try launchWithPage("/opener.html")
    let link = web(in: window).links["Open the target page"]
    let address = addressField(in: window)

    XCTAssertTrue(link.appears(timeout: 15), "the page shows no link")

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(tab(1, in: window), timeout: 10) { $0 == "selected" }, "Cmd-T opened no tab")

    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(tab(0, in: window), timeout: 10) { $0 == "selected" },
      "Cmd-1 did not go back to the opener. \(focusReport(app))")
    XCTAssertTrue(waitUntilHittable(link, timeout: 10), "the opener's link cannot take a click")

    XCUIElement.perform(withKeyModifiers: .command) {
      link.click()
    }

    XCTAssertTrue(
      tab(2, in: window).appears(timeout: 10),
      "the Cmd-click opened no tab. The server saw \(server.requests)")
    XCTAssertTrue(
      server.waitForRequest("GET /target.html"), "the new tab never asked for the target page")
    XCTAssertTrue(
      waitFor(tab(1, in: window), timeout: 10) { $0 == "selected" },
      "the tab right after the opener is not the selected one")
    XCTAssertTrue(
      waitFor(address, timeout: 10) { $0.hasSuffix("/target.html") },
      "the selected tab does not show the target: \(String(describing: address.value))")
    XCTAssertEqual(
      app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main-window'")).count, 1,
      "the Cmd-click opened a window")

    app.typeKey("9", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(tab(2, in: window), timeout: 10) { $0 == "selected" }, "Cmd-9 did not pick the last")
    XCTAssertTrue(
      waitFor(address, timeout: 10) { !$0.hasSuffix("/target.html") },
      "the last tab shows the target, so the new tab went to the end of the bar")

    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(address, timeout: 10) { $0.hasSuffix("/opener.html") },
      "the opener's own tab left its page: \(String(describing: address.value))")
    XCTAssertEqual(
      server.requests("GET /target.html").count, 1, "the target was asked for more than once")
  }

  // MARK: Website data

  /// A throwaway persistent store, the same for every run, so the runs leave one store under the
  /// app's container and never touch the developer's. Each run signs in with its own token, so a
  /// cookie a crashed run left behind cannot pass the test.
  private static let relaunchStore = "5C2B7E19-0D4A-4F63-9B8E-1A6D3C0F7E42"

  /// Catches a browser store that keeps its cookies only in memory, or one a quit does not flush.
  /// The page sets a login cookie, the app quits with Cmd-Q, and the relaunch over the same store
  /// restores the pane, whose request carries this run's token. The package tests prove that the
  /// identifier names the data within one process. Only a relaunch proves that it outlives one.
  func testASiteLoginSurvivesAQuitAndARelaunch() throws {
    let token = "t" + UUID().uuidString.prefix(8).lowercased()
    let environment = ["UNITERM_BROWSER_STORE": Self.relaunchStore]
    let (app, window, port) = try launchWithPage(
      "/login?token=\(token)", environment: environment)

    navigate(app, to: "http://127.0.0.1:\(port)/account")

    XCTAssertTrue(server.waitForRequest("GET /account"), "the account page was never requested")
    XCTAssertEqual(
      server.requests("GET /account").last, "GET /account cookie=uhc_login=\(token)",
      "the cookie never reached the account page")
    XCTAssertTrue(web(in: window).exists)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 20), "Cmd-Q did not quit")

    let relaunched = launchApp(environment: environment)
    let restored = mainWindow(in: relaunched)

    XCTAssertTrue(browser(in: restored).appears(timeout: 20), "no browser pane restored")
    XCTAssertTrue(
      server.waitForRequest("GET /account", count: 2, timeout: 30),
      "the restored pane never asked for the account page. The server saw \(server.requests)")
    XCTAssertEqual(
      server.requests("GET /account").last, "GET /account cookie=uhc_login=\(token)",
      "the login did not survive the relaunch")
    XCTAssertTrue(
      waitFor(addressField(in: restored), timeout: 10) { $0.hasSuffix("/account") },
      "the restored pane shows another address")

    navigate(relaunched, to: "http://127.0.0.1:\(port)/logout")
    XCTAssertTrue(server.waitForRequest("GET /logout"), "the sign-out was never requested")
  }

  // MARK: Downloads

  /// Catches a Download Linked File item that saves nothing, or saves outside the browser's download
  /// handling, which would skip the unique name, the quarantine mark, and the message. A real
  /// right-click opens the web view's menu, which offers new tabs and no new window. The file lands
  /// in the test's downloads folder with its contents and a quarantine mark, the page stays, and
  /// the status bar names the file. Open Link in New Tab then opens a second tab.
  ///
  /// When the file never lands in the test's folder, WebKit may have saved it to the developer's
  /// Downloads folder. The failure says so.
  func testDownloadLinkedFileSavesThroughTheBrowsersDownloads() throws {
    try server.write(page: "downloads.html", Self.downloads)
    try server.write(page: "linked-file.txt", Self.linkedFile)

    let (app, window, _) = try launchWithPage("/downloads.html")
    let link = web(in: window).links["A text file that the browser shows"]

    XCTAssertTrue(link.appears(timeout: 15), "the page shows no link")
    link.rightClick()

    // The page's menu only. The main menu's File > New Window is in `app.menuItems` too.
    let menu = app.menus.containing(
      NSPredicate(
        format: "elementType == %d AND title == %@", XCUIElement.ElementType.menuItem.rawValue,
        "Download Linked File")
    ).firstMatch
    let download = menu.menuItems["Download Linked File"]

    XCTAssertTrue(download.appears(timeout: 5), "the menu has no Download Linked File")
    XCTAssertTrue(menu.menuItems["Open Link in New Tab"].exists, "the menu has no new tab item")
    XCTAssertEqual(
      menu.menuItems.matching(NSPredicate(format: "title CONTAINS %@", "New Window")).count, 0,
      "the page's menu still offers a new window: \(menu.menuItems.allElementsBoundByIndex.map(\.title))"
    )

    download.click()

    let file = downloadsDirectory.appendingPathComponent("linked-file.txt")

    XCTAssertTrue(
      pollUntil(timeout: 20) { FileManager.default.fileExists(atPath: file.path) },
      "no linked-file.txt in the test's downloads folder. The server saw "
        + "\(server.requests("GET /linked-file.txt").count) requests for it, so a count of 1 "
        + "means the download never reached the network.")

    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), Self.linkedFile)
    XCTAssertGreaterThan(
      getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0), 0,
      "the file has no quarantine mark")
    XCTAssertTrue(
      waitFor(statusMessage(in: window), timeout: 10) {
        $0.contains("Downloaded linked-file.txt.")
      },
      "the status bar never named the download")

    XCTAssertTrue(
      (addressField(in: window).value as? String ?? "").hasSuffix("/downloads.html"),
      "the page left Downloads")

    link.rightClick()

    let newTab = app.menuItems["Open Link in New Tab"]

    XCTAssertTrue(newTab.appears(timeout: 5))
    newTab.click()

    XCTAssertTrue(
      window.descendants(matching: .any)["tab-1"].appears(timeout: 10),
      "Open Link in New Tab opened no tab")
    XCTAssertTrue(
      server.waitForRequest("GET /linked-file.txt", count: 2), "the new tab never loaded the file")
  }

  /// Catches a Download Image item that saves nothing, or saves outside the browser's download
  /// handling. A real right-click on an image opens the web view's menu, and the item's download
  /// lands in the test's downloads folder with a quarantine mark and a status message.
  ///
  /// When the file never lands in the test's folder, WebKit may have saved it to the developer's
  /// Downloads folder. The failure says so. It cannot prove anything about an image with a `blob:`
  /// or `data:` address, or one in a frame of another origin.
  func testDownloadImageSavesThroughTheBrowsersDownloads() throws {
    try server.write(page: "image.html", Self.imagePage)
    try server.write(page: "synthetic-image.svg", Self.image)

    let (app, window, _) = try launchWithPage("/image.html")
    let image = web(in: window).images["A synthetic image"]

    XCTAssertTrue(image.appears(timeout: 15), "the page shows no image")
    XCTAssertTrue(server.waitForRequest("GET /synthetic-image.svg"), "the image never loaded")
    // XCTest reports a page's image as not hittable, though it is on screen. A click at its
    // center skips that check.
    image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()

    let download = app.menuItems["Download Image"]

    XCTAssertTrue(
      download.appears(timeout: 5),
      "the menu has no Download Image: \(app.menus.menuItems.allElementsBoundByIndex.map(\.title))")
    download.click()

    let file = downloadsDirectory.appendingPathComponent("synthetic-image.svg")
    let strays = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Downloads/synthetic-image.svg")

    XCTAssertTrue(
      pollUntil(timeout: 20) { FileManager.default.fileExists(atPath: file.path) },
      "no synthetic-image.svg in the test's downloads folder. The server saw "
        + "\(server.requests("GET /synthetic-image.svg").count) requests for it, so a count of 1 "
        + "means the download never reached the network. A copy in the developer's Downloads "
        + "folder: \(FileManager.default.fileExists(atPath: strays.path)).")

    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), Self.image)
    XCTAssertGreaterThan(
      getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0), 0,
      "the file has no quarantine mark")
    XCTAssertTrue(
      waitFor(statusMessage(in: window), timeout: 10) {
        $0.contains("Downloaded synthetic-image.svg.")
      },
      "the status bar never named the download")
  }

  /// Catches a download segment that names the wrong file, shows no percent or a percent that does
  /// not rise, does not count two downloads, cuts a long name in the wrong place, shows for a pane
  /// that is not focused, or stays after the downloads finish. The server sends each slow file a
  /// quarter at a time as the test releases it, so the percent is fixed at each look. Screenshots of
  /// the window go to the review in both appearances.
  ///
  /// Reveal Latest Download is not clicked, since it activates Finder. The package tests prove it
  /// with an injected reveal.
  func testTheDownloadSegmentShowsTheNamePercentAndCountLight() throws {
    try checkTheDownloadSegment(appearance: "light")
  }

  /// Catches the same regressions as `testTheDownloadSegmentShowsTheNamePercentAndCountLight`,
  /// with the screenshots in Dark.
  func testTheDownloadSegmentShowsTheNamePercentAndCountDark() throws {
    try checkTheDownloadSegment(appearance: "dark")
  }

  private func checkTheDownloadSegment(appearance: String) throws {
    let check = "uterm-005-m6-download-status-segment"
    let short = "uhc-sample-download.bin"
    let long = "uhc-a-very-long-synthetic-download-name.bin"

    try server.write(page: "downloads.html", Self.downloads)

    let (_, window, _) = try launchWithPage(
      "/downloads.html", settings: ["appearance": appearance])
    let page = web(in: window)
    let first = page.links["Slow download"]
    let second = page.links["Slow download with a long name"]

    XCTAssertTrue(first.appears(timeout: 15), "the page shows no slow download")
    first.click()

    XCTAssertTrue(
      waitForSegment(in: window) { $0 == "\(short) 25%" },
      "the segment never read \(short) 25%: \(appletSegments(in: window))")
    keepForReview(window, check: check, name: "\(appearance)-one")

    XCTAssertTrue(server.release(short), "the server never sent the second quarter")

    XCTAssertTrue(
      waitForSegment(in: window) { $0 == "\(short) 50%" },
      "the percent did not rise: \(appletSegments(in: window))")

    second.click()

    XCTAssertTrue(
      waitForSegment(in: window) { $0 == "2 downloads" },
      "two downloads were not counted: \(appletSegments(in: window))")
    keepForReview(window, check: check, name: "\(appearance)-two")

    window.groups["pane-1"].textViews["terminal"].click()

    XCTAssertTrue(
      pollUntil(timeout: 10) { noDownloadSegment(in: window) },
      "the segment stayed for the terminal: \(appletSegments(in: window))")

    addressField(in: window).click()

    XCTAssertTrue(
      waitForSegment(in: window) { $0 == "2 downloads" },
      "the segment did not come back with the browser: \(appletSegments(in: window))")

    for _ in 1...3 { XCTAssertTrue(server.release(long), "the server stalled on \(long)") }
    for _ in 1...2 { XCTAssertTrue(server.release(short), "the server stalled on \(short)") }

    XCTAssertTrue(
      waitFor(statusMessage(in: window), timeout: 20) {
        $0.contains("Downloaded \(short).") || $0.contains("Downloaded \(long).")
      }, "no message named a finished download")
    XCTAssertTrue(
      pollUntil(timeout: 20) { noDownloadSegment(in: window) },
      "the segment stayed after both finished: \(appletSegments(in: window))")

    for name in [short, long] {
      XCTAssertTrue(
        FileManager.default.fileExists(
          atPath: downloadsDirectory.appendingPathComponent(name).path),
        "\(name) did not land in the test's downloads folder")
    }

    second.click()

    XCTAssertTrue(
      waitForSegment(in: window) { $0 == "uhc-a-very-long-synthetic-d\u{2026} 25%" },
      "the long name was not cut at 27 characters: \(appletSegments(in: window))")
    keepForReview(window, check: check, name: "\(appearance)-long")

    for _ in 1...3 { XCTAssertTrue(server.release(long), "the server stalled on \(long)") }

    XCTAssertTrue(
      pollUntil(timeout: 20) { noDownloadSegment(in: window) },
      "the segment stayed after the long download finished")
  }

  // MARK: A page that waits in a dialog

  /// Asks with `call` once the server serves `/go.txt`, which the test writes when it is ready. Each
  /// key it hears and the answer go to `/report`, so the test sees a key reach the page without
  /// asking the app.
  private static func asking(_ call: String) -> String {
    """
    <!doctype html><title>Asking</title><p>Asking fixture</p>
    <script>
    document.addEventListener('keydown', function (e) { fetch('/report?key=' + e.key); });
    function poll() {
      fetch('/go.txt').then(function (answer) {
        if (!answer.ok) { setTimeout(poll, 200); return; }
        var said = \(call);
        fetch('/report?answered=' + encodeURIComponent(String(said)));
      });
    }
    poll();
    </script>
    """
  }

  /// Opens a pop-up from a link the user clicks. Once the server serves `/go.txt`, it says so and
  /// calls `alert()` from the background, where its tab waits for the user.
  private static let waiter = """
    <!doctype html><title>Waiter</title>
    <p><a href="/popup.html" target="_blank">Open the pop-up</a></p>
    <script>
    function poll() {
      fetch('/go.txt').then(function (answer) {
        if (!answer.ok) { setTimeout(poll, 200); return; }
        navigator.sendBeacon('/report?asking');
        alert('The synthetic opener asks.');
      });
    }
    poll();
    </script>
    """

  private static let popup = """
    <!doctype html><title>Popup</title><body style="height:4000px"><p>Popup fixture</p>
    <script>
    document.addEventListener('keydown', function (e) { fetch('/report?key=' + e.key); });
    document.addEventListener('mousedown', function () {
      fetch('/report?down=' + navigator.userActivation.isActive);
    });
    addEventListener('wheel', function () { fetch('/report?wheel'); }, { passive: true });
    </script>
    """

  /// Holds a frame of another site, which opens the pop-up and later calls `alert()` itself. The
  /// frame's address names this page's port, which only the page knows.
  private static let framer = """
    <!doctype html><title>Framer</title><p>Framer fixture</p>
    <iframe id=frame style="width:100%;height:200px"></iframe>
    <script>
    document.getElementById('frame').src = 'http://localhost:' + location.port + '/frame.html';
    </script>
    """

  /// Opens the pop-up with `window.open` from the user's click, which keeps the pop-up in the
  /// frame's browsing context group. A link with `target=_blank` implies `noopener` in WebKit, and
  /// its pop-up from another site's frame ran in a process of its own in a probe, which left
  /// nothing for the rule to decide.
  private static let frame = """
    <!doctype html><title>Frame</title>
    <p><a id=open href="#">Open the pop-up from the frame</a></p>
    <script>
    document.getElementById('open').addEventListener('click', function (e) {
      e.preventDefault();
      window.open('/popup.html');
    });
    function poll() {
      fetch('/go.txt').then(function (answer) {
        if (!answer.ok) { setTimeout(poll, 200); return; }
        navigator.sendBeacon('/report?asking');
        alert('The synthetic frame asks.');
      });
    }
    poll();
    </script>
    """

  private var hook: String { scratch + "-browser-hook" }

  /// The identifier of the element in the app with keyboard focus, or nil when none has it. The read
  /// is an accessibility query, so it answers only while every page it reaches answers.
  private func focusedIdentifier(in app: XCUIApplication) -> String? {
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch

    return focused.exists ? focused.identifier : nil
  }

  /// The class of the view that holds the keyboard in the key window, read through the debug hook,
  /// which never asks accessibility.
  private func firstResponder() -> String {
    try? FileManager.default.removeItem(atPath: hook + "/describe-fullscreen.done")
    FileManager.default.createFile(atPath: hook + "/describe-fullscreen", contents: Data())

    let lines = (waitForFile(hook + "/describe-fullscreen.done", timeout: 10) ?? "")
      .split(separator: "\n").map(String.init)

    return lines.first { $0.hasPrefix("first-responder: ") }
      .map { String($0.dropFirst("first-responder: ".count)) } ?? "none"
  }

  /// Whether the hook sees the dialog card on screen. It never asks accessibility either.
  private func cardShows() -> Bool {
    try? FileManager.default.removeItem(atPath: hook + "/describe-fullscreen.done")
    FileManager.default.createFile(atPath: hook + "/describe-fullscreen", contents: Data())

    return (waitForFile(hook + "/describe-fullscreen.done", timeout: 10) ?? "")
      .contains("card: true")
  }

  private static let waitingText =
    "This page waits on a dialog in the tab \u{201C}%@\u{201D}. Select that tab to answer it."

  /// Catches a page that waits in an alert of its own, which leaves every accessibility query of the
  /// app waiting on the page, a card that does not take the keyboard when the pane is focused, and a
  /// keyboard that does not go back to the page after OK. The hook says when the card shows, so no
  /// query reaches the page while it still runs.
  func testAPageWaitingInAnAlertLeavesItsCardToAnswerQueries() throws {
    try checkOwnDialog(call: "alert('Synthetic alert')", focusedOnCard: "browser-dialog-ok")
  }

  /// Catches the same regressions as `testAPageWaitingInAnAlertLeavesItsCardToAnswerQueries`, for a
  /// confirmation.
  func testAPageWaitingInAConfirmationLeavesItsCardToAnswerQueries() throws {
    try checkOwnDialog(
      call: "confirm('Synthetic confirmation')", focusedOnCard: "browser-dialog-ok")
  }

  /// Catches the same regressions as `testAPageWaitingInAnAlertLeavesItsCardToAnswerQueries`, for a
  /// prompt, whose card takes the keyboard in its field.
  func testAPageWaitingInAPromptLeavesItsCardToAnswerQueries() throws {
    try checkOwnDialog(
      call: "prompt('Synthetic prompt', 'draft')", focusedOnCard: "browser-dialog-field")
  }

  private func checkOwnDialog(call: String, focusedOnCard card: String) throws {
    executionTimeAllowance = 120

    try server.write(page: "asking.html", Self.asking(call))

    let (app, window, _) = try launchWithPage(
      "/asking.html", environment: ["UNITERM_TEST_BROWSER_DIR": hook])

    XCTAssertTrue(
      web(in: window).staticTexts["Asking fixture"].appears(timeout: 15), "the page never showed")

    try server.write(page: "go.txt", "go\n")

    XCTAssertTrue(pollUntil(timeout: 20) { cardShows() }, "the card never showed")
    XCTAssertTrue(
      window.descendants(matching: .any)["browser-dialog"].appears(timeout: 10),
      "the card cannot be read while the page waits")
    XCTAssertEqual(focusedIdentifier(in: app), card, "the card does not hold the keyboard")

    app.typeKey("]", modifierFlags: .command)

    XCTAssertTrue(
      pollUntil(timeout: 10) { focusedIdentifier(in: app) != card },
      "Focus Next Pane left the keyboard on the card. \(focusReport(app))")

    app.typeKey("]", modifierFlags: .command)

    XCTAssertTrue(
      pollUntil(timeout: 10) { focusedIdentifier(in: app) == card },
      "focusing the pane did not put the keyboard on the card. \(focusReport(app))")

    window.descendants(matching: .any)["browser-dialog-ok"].click()

    XCTAssertTrue(
      server.waitForRequest("GET /report?answered=", timeout: 15),
      "the answer never reached the page. The server saw \(server.requests)")

    app.typeText("k")

    XCTAssertTrue(
      server.waitForRequest("GET /report?key=k", timeout: 15),
      "the keyboard did not go back to the page. \(focusReport(app))")
  }

  /// Catches a pop-up whose opener waits in an alert in a background tab. The pop-up shows no card,
  /// and it shares its opener's content process, so before the fix every accessibility query of the
  /// app waited on it and never returned. It also catches a keyboard left in the pop-up, a note that
  /// does not name the opener's tab, and a keyboard that does not return to the pop-up once the
  /// opener's tab closes, which dismisses its alert, with the pop-up still selected. The user's click
  /// on the waiting page leaves the keyboard on the note, and WebKit holds it and delivers it with
  /// activation once the alert ends. A wheel on the waiting page is held and delivered the same way.
  /// The wheel follows the click, which puts the pointer on the page. The pop-up's tab bar appears
  /// under a pointer left on the opener's link, and a wheel there never reaches the page.
  ///
  /// The test asks the app nothing between the alert and the moment the hook sees the keyboard on
  /// the note. A query in between could reach the pop-up's page while its process still runs, and
  /// wait on it. Before the fix the keyboard never moves, so that wait fails first.
  func testAPopUpWhoseOpenerWaitsInAnAlertAnswersQueriesAndGetsTheKeyboardBack() throws {
    executionTimeAllowance = 120

    try server.write(page: "waiter.html", Self.waiter)
    try server.write(page: "popup.html", Self.popup)

    let (app, window, _) = try launchWithPage(
      "/waiter.html", environment: ["UNITERM_TEST_BROWSER_DIR": hook])
    let link = web(in: window).links["Open the pop-up"]

    XCTAssertTrue(link.appears(timeout: 15), "the opener shows no link")
    link.click()

    XCTAssertTrue(
      web(in: window).staticTexts["Popup fixture"].appears(timeout: 15), "the pop-up never showed")

    app.typeText("a")

    XCTAssertTrue(
      server.waitForRequest("GET /report?key=a", timeout: 15),
      "the keyboard is not in the pop-up. \(focusReport(app))")

    try server.write(page: "go.txt", "go\n")

    XCTAssertTrue(
      server.waitForRequest("POST /report?asking", timeout: 20),
      "the opener never asked. The server saw \(server.requests)")

    XCTAssertTrue(
      pollUntil(timeout: 10) { firstResponder() == "PageWaitNote" },
      "the keyboard never left the pop-up. It is on \(firstResponder())")

    let note = window.descendants(matching: .any)["browser-page-waits"]

    XCTAssertTrue(addressField(in: window).appears(timeout: 10), "the address bar cannot be read")
    XCTAssertTrue(note.appears(timeout: 10), "the pop-up shows no note while its opener waits")
    XCTAssertEqual(note.value as? String, String(format: Self.waitingText, "Waiter"))
    XCTAssertEqual(
      focusedIdentifier(in: app), "browser-page-waits", "the keyboard did not leave the pop-up")

    // The user's click on the waiting page goes to WebKit, which holds it while the process waits
    // and delivers it, with activation, once the opener's alert ends.
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.7)).click()

    XCTAssertEqual(
      focusedIdentifier(in: app), "browser-page-waits", "the click put the keyboard in the page")

    sendWheel(deltaY: -60, at: note, in: window)

    let opener = window.descendants(matching: .any)["tab-close-0"]

    XCTAssertTrue(opener.appears(timeout: 10), "the opener's tab has no close button")
    opener.click()

    XCTAssertTrue(note.disappears(timeout: 10), "the note stayed after the opener's alert ended")
    XCTAssertTrue(
      web(in: window).staticTexts["Popup fixture"].appears(timeout: 10),
      "the pop-up's page is not back in reach")

    app.typeText("b")

    XCTAssertTrue(
      server.waitForRequest("GET /report?key=b", timeout: 15),
      "the keyboard did not go back to the pop-up. \(focusReport(app))")
    XCTAssertTrue(
      server.waitForRequest("GET /report?down=true", timeout: 15),
      "the click on the waiting page never reached it with activation after the answer. The server "
        + "saw \(server.requests)")
    XCTAssertTrue(
      server.waitForRequest("GET /report?wheel", timeout: 15),
      "the wheel on the waiting page never reached it after the answer. The server saw "
        + "\(server.requests)")
  }

  /// Catches a pop-up whose opener's cross-site frame waits in an alert. The frame shares the
  /// opener's content process, so the pop-up leaves the accessibility tree by the process rule. If
  /// WebKit puts the frame in a process of its own, the rule misses the pop-up, and the queries hang.
  func testAPopUpOfAFrameThatWaitsInAnAlertAnswersQueries() throws {
    executionTimeAllowance = 120

    try server.write(page: "framer.html", Self.framer)
    try server.write(page: "frame.html", Self.frame)
    try server.write(page: "popup.html", Self.popup)

    let (app, window, _) = try launchWithPage(
      "/framer.html", environment: ["UNITERM_TEST_BROWSER_DIR": hook])
    let link = web(in: window).links["Open the pop-up from the frame"]

    XCTAssertTrue(link.appears(timeout: 15), "the frame shows no link")
    link.click()

    XCTAssertTrue(
      web(in: window).staticTexts["Popup fixture"].appears(timeout: 15), "the pop-up never showed")

    app.typeText("a")

    XCTAssertTrue(
      server.waitForRequest("GET /report?key=a", timeout: 15),
      "the keyboard is not in the pop-up. \(focusReport(app))")

    try server.write(page: "go.txt", "go\n")

    XCTAssertTrue(
      server.waitForRequest("POST /report?asking", timeout: 20),
      "the frame never asked. The server saw \(server.requests)")

    XCTAssertTrue(
      pollUntil(timeout: 10) { firstResponder() == "PageWaitNote" },
      "the keyboard never left the pop-up. It is on \(firstResponder())")

    let note = window.descendants(matching: .any)["browser-page-waits"]

    XCTAssertTrue(addressField(in: window).appears(timeout: 10), "the address bar cannot be read")
    XCTAssertTrue(note.appears(timeout: 10), "the pop-up shows no note while the frame waits")
    XCTAssertEqual(note.value as? String, String(format: Self.waitingText, "Framer"))
  }

  // MARK: Pages that could not connect securely

  /// Opens a browser pane beside the terminal from the launcher, as `launchWithPage` does, with no
  /// address typed yet.
  private func openBrowserBesideTheTerminal(in app: XCUIApplication, window: XCUIElement) {
    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "no launcher. \(focusReport(app))")

    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(browser(in: window).appears(timeout: 10), "no browser pane")
  }

  /// Narrows the browser pane to about 250 points by dragging the divider, as the stopped page's
  /// test does.
  private func narrowTheBrowser(in window: XCUIElement) {
    let pane = browser(in: window)
    let divider = window.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'divider-'")).firstMatch

    XCTAssertTrue(divider.appears(timeout: 5), "no divider")

    let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    grip.press(
      forDuration: 0.2, thenDragTo: grip.withOffset(CGVector(dx: pane.frame.width - 250, dy: 0)))

    XCTAssertEqual(pane.frame.width, 250, accuracy: 30, "the drag did not narrow the pane")
  }

  /// Keeps the pane that offers Load over HTTP in Light and Dark, wide and narrow, for a person to
  /// judge. It also catches a scheme-less address the browser does not try over HTTPS first, a
  /// failed HTTPS load that offers nothing, and a Load over HTTP that does not load the page.
  ///
  /// The address is `[::ffff:7f00:1]`, the IPv4-mapped form of 127.0.0.1. The browser's loopback
  /// rule takes only `localhost`, 127.0.0.0/8 in four decimal parts, and `[::1]`, so this address
  /// takes HTTPS, and WebKit writes it back the same way, so the failure names the typed server.
  /// A typed 127.0.0.1 would load over HTTP at once and never offer. The loopback server answers a
  /// TLS handshake by closing the connection, as a server that speaks no TLS does, and serves the
  /// page over plain HTTP.
  func testALoadThatCannotConnectSecurelyShowsTheOffer() throws {
    let check = "uterm-005-m4-load-over-http-offer"
    let probe = LoopbackSchemeServer(scratch: scratch, mode: .plain)

    addTeardownBlock { probe.stop() }

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let port = try probe.start(in: self, app: app)

    openBrowserBesideTheTerminal(in: app, window: window)
    navigate(app, to: "[::ffff:7f00:1]:\(port)/offer.html")

    let heading = window.staticTexts["browser-error-title"]
    let offer = window.buttons["browser-load-over-http"]
    let reload = window.buttons["browser-error-reload"]
    let status = statusMessage(in: window)

    XCTAssertTrue(
      waitFor(heading, timeout: 30) { $0.hasPrefix("Could not connect securely to ") },
      "no offer. The server saw \(probe.requests). The status bar reads "
        + "'\(status.exists ? status.value as? String ?? "" : "nothing")'")
    XCTAssertTrue(waitUntilHittable(offer), "the offer has no Load over HTTP button")
    XCTAssertFalse(reload.exists && reload.isHittable, "a Reload shows beside the offer")
    XCTAssertTrue(
      probe.requests.contains("tls"),
      "the browser's HTTPS attempt never reached the loopback server through the mapped address, "
        + "so the offer came from a connection that failed elsewhere: \(probe.requests)")
    XCTAssertFalse(
      probe.requests.contains { $0.hasPrefix("GET ") },
      "the server saw a plain request before the user chose: \(probe.requests)")

    settleForScreenshot()
    keepForReview(window, check: check, name: "light-offer")

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: check, name: "dark-offer")

    narrowTheBrowser(in: window)

    let area = browser(in: window).frame

    XCTAssertTrue(area.contains(offer.frame), "Load over HTTP \(offer.frame) leaves \(area)")
    XCTAssertTrue(waitUntilHittable(offer), "Load over HTTP cannot take a click in a narrow pane")

    settleForScreenshot()
    keepForReview(window, check: check, name: "dark-offer-narrow")

    chooseAppearance("Light", in: app)
    settleForScreenshot()
    keepForReview(window, check: check, name: "light-offer-narrow")

    offer.click()

    XCTAssertTrue(
      probe.waitForRequest("GET /offer.html"),
      "Load over HTTP never asked for the page. The server saw \(probe.requests)")
    XCTAssertTrue(waitUntilGone(heading), "the offer stayed after Load over HTTP")
    XCTAssertTrue(
      web(in: window).staticTexts["Plain fixture"].appears(timeout: 15),
      "the page never showed over HTTP")
  }

  /// Keeps the pane for a server whose certificate is not trusted, in Light and Dark, for a person
  /// to judge. It also catches a self-signed server that loads, that gets no message, or whose
  /// message offers Load over HTTP or Reload.
  ///
  /// The loopback server's certificate is self-signed, made by `openssl` when the server starts,
  /// for a synthetic name. The browser overrides no trust, so the handshake fails.
  func testASelfSignedServerShowsTheCertificateMessage() throws {
    let check = "uterm-005-m4-certificate-error-pane"
    let probe = LoopbackSchemeServer(scratch: scratch, mode: .tls)

    addTeardownBlock { probe.stop() }

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    let port = try probe.start(in: self, app: app)

    openBrowserBesideTheTerminal(in: app, window: window)
    navigate(app, to: "https://127.0.0.1:\(port)/")

    let heading = window.staticTexts["browser-error-title"]
    let detail = window.staticTexts["browser-error-detail"]
    let offer = window.buttons["browser-load-over-http"]
    let reload = window.buttons["browser-error-reload"]

    XCTAssertTrue(
      waitFor(heading, timeout: 30) { $0 == "The certificate for 127.0.0.1 is not trusted" },
      "no certificate message. The server saw \(probe.requests). The heading reads "
        + "'\(heading.exists ? heading.value as? String ?? "" : "nothing")'")
    XCTAssertTrue(
      (detail.value as? String ?? "").hasPrefix(
        "The browser did not connect, because the site could not prove who it is."),
      "the paragraph reads \(detail.value as? String ?? "")")
    XCTAssertFalse(offer.exists && offer.isHittable, "a certificate failure offers Load over HTTP")
    XCTAssertFalse(reload.exists && reload.isHittable, "a certificate failure offers Reload")
    XCTAssertFalse(
      probe.requests.contains { $0.hasPrefix("GET ") },
      "a request crossed the untrusted handshake: \(probe.requests)")

    settleForScreenshot()
    keepForReview(window, check: check, name: "light-certificate")

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: check, name: "dark-certificate")
  }

  // MARK: Web content failure

  /// Asks the app's debug hook for the state of every web view in the window, and attaches it with
  /// a screenshot. A failed test calls it before it fails, so the report shows what the browser held.
  private func attachWebViewState(_ window: XCUIElement, name: String) {
    let directory = scratch + "-browser-hook"

    try? FileManager.default.removeItem(atPath: directory + "/describe-web-views.done")
    FileManager.default.createFile(atPath: directory + "/describe-web-views", contents: Data())

    let state = waitForFile(directory + "/describe-web-views.done", timeout: 10) ?? "no answer"
    let text = XCTAttachment(string: state)

    text.name = "\(name)-web-views.txt"
    text.lifetime = .keepAlways
    add(text)

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "\(name)-window.png"
    shot.lifetime = .keepAlways
    add(shot)

    print("[web-views] \(name):\n\(state)")
  }

  /// Catches a stopped page that shows nothing, shows the wrong words or a Load over HTTP offer,
  /// posts to the bar, loses the toolbar's address, or clips its Reload button in a narrow pane,
  /// and a Reload that does not bring the page back. The app's debug hook sends SIGKILL to the
  /// page's content process, which WebKit reports as a crash. Screenshots of the window, wide and
  /// with the browser pane about 250 points wide, go to the review in both appearances.
  func testAStoppedPageShowsItsMessageWideAndNarrowAndReloadsLight() throws {
    try checkTheStoppedPage(appearance: "light")
  }

  /// Catches the same regressions as `testAStoppedPageShowsItsMessageWideAndNarrowAndReloadsLight`,
  /// with the screenshots in Dark.
  func testAStoppedPageShowsItsMessageWideAndNarrowAndReloadsDark() throws {
    try checkTheStoppedPage(appearance: "dark")
  }

  private func checkTheStoppedPage(appearance: String) throws {
    try server.write(page: "stop.html", Self.stop)

    let (_, window, _) = try launchWithPage(
      "/stop.html", environment: ["UNITERM_TEST_BROWSER_DIR": scratch + "-browser-hook"],
      settings: ["appearance": appearance])
    let pane = browser(in: window)
    let heading = window.staticTexts["browser-error-title"]
    let detail = window.staticTexts["browser-error-detail"]
    let reload = window.buttons["browser-error-reload"]

    XCTAssertTrue(
      web(in: window).staticTexts["Stop fixture"].appears(timeout: 15), "the page never showed")

    let before = statusMessage(in: window).exists ? statusMessage(in: window).value as? String : nil
    let answer = killShownPage()

    XCTAssertTrue(answer?.hasPrefix("killed ") ?? false, "the hook did not kill: \(answer ?? "")")
    XCTAssertTrue(
      waitFor(heading, timeout: 15) { $0 == "This page stopped" }, "no stopped message")
    XCTAssertEqual(
      detail.value as? String,
      "The process that ran this page ended, so the browser cannot show it. Reload loads it again "
        + "with the tab's history. Anything typed into the page is lost.")
    XCTAssertTrue(reload.exists, "the message has no Reload")
    let offer = window.buttons["browser-load-over-http"]

    XCTAssertFalse(offer.exists && offer.isHittable, "a Load over HTTP shows")
    XCTAssertTrue(
      (addressField(in: window).value as? String ?? "").hasSuffix("/stop.html"),
      "the toolbar lost the address")

    let after = statusMessage(in: window).exists ? statusMessage(in: window).value as? String : nil

    XCTAssertEqual(after, before, "the stop posted to the bar")
    keepForReview(window, check: "uterm-005-m7-stopped-message-look", name: "\(appearance)-wide")

    let divider = window.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'divider-'")).firstMatch

    XCTAssertTrue(divider.appears(timeout: 5), "no divider")

    let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    grip.press(
      forDuration: 0.2, thenDragTo: grip.withOffset(CGVector(dx: pane.frame.width - 250, dy: 0)))

    XCTAssertEqual(pane.frame.width, 250, accuracy: 30, "the drag did not narrow the pane")

    let area = pane.frame

    XCTAssertTrue(area.contains(detail.frame), "the paragraph \(detail.frame) leaves \(area)")
    XCTAssertTrue(area.contains(reload.frame), "Reload \(reload.frame) leaves \(area)")
    XCTAssertTrue(waitUntilHittable(reload), "Reload cannot take a click in a narrow pane")
    keepForReview(window, check: "uterm-005-m7-stopped-narrow-pane", name: "\(appearance)-narrow")

    reload.click()

    if !server.waitForRequest("GET /stop.html", count: 2) {
      attachWebViewState(window, name: "\(appearance)-after-reload")
      XCTFail(
        "Reload never asked for the page again. The heading "
          + (heading.exists ? "still shows" : "is gone") + ".")
    }
    XCTAssertTrue(waitUntilGone(heading), "the message stayed after Reload")
    XCTAssertTrue(
      web(in: window).staticTexts["Stop fixture"].appears(timeout: 15), "the page never came back")
  }
}

/// A loopback server for the pages that could not connect securely. Like `BrowserFixtureServer`,
/// it runs from the terminal's shell, since the sandboxed UI test runner accepts no connection from
/// the app, and it leaves the shell's session so a quit does not end it. It exits when `stop` asks
/// or its lifetime runs out.
///
/// In `plain` mode it closes any connection whose first byte starts a TLS handshake, as a server
/// that speaks no TLS does, and logs `tls`. Any other request gets a page that reads Plain fixture,
/// logged as `METHOD TARGET`. In `tls` mode it speaks TLS with a self-signed certificate that
/// `openssl` makes at start for the synthetic name `uniterm-fixture.invalid`. It logs `handshake
/// failed` when the client refuses the certificate, and `METHOD TARGET` for a request that crossed.
private struct LoopbackSchemeServer {
  enum Mode: String {
    case plain
    case tls
  }

  let root: String
  let mode: Mode
  let portFile: String
  let log: String

  init(scratch: String, mode: Mode) {
    self.mode = mode
    root = scratch + "-scheme-\(mode.rawValue)"
    portFile = root + "/port"
    log = root + "/requests.log"
  }

  private static let script = #"""
    use strict;
    use warnings;
    use IO::Socket::INET;
    use IO::Select;
    use POSIX qw(setsid);

    $SIG{PIPE} = 'IGNORE';

    my ($mode, $root, $portfile, $log, $lifetime) = @ARGV;

    defined(my $pid = fork) or die "no fork: $!";
    exit 0 if $pid;
    setsid();
    open STDIN, '<', '/dev/null';
    open STDOUT, '>', '/dev/null';
    open STDERR, '>>', "$log.err";
    $SIG{CHLD} = 'IGNORE';

    my $listener;

    if ($mode eq 'tls') {
      require IO::Socket::SSL;
      $listener = IO::Socket::SSL->new(
        Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1,
        SSL_server => 1, SSL_cert_file => "$root/cert.pem", SSL_key_file => "$root/key.pem",
        SSL_startHandshake => 0
      ) or die "no listener: $IO::Socket::SSL::SSL_ERROR";
    } else {
      $listener = IO::Socket::INET->new(
        Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1
      ) or die "no listener: $!";
    }

    open my $out, '>', "$portfile.tmp" or die;
    print $out $listener->sockport, "\n";
    close $out;
    rename "$portfile.tmp", $portfile;

    my $deadline = time + $lifetime;
    my $select = IO::Select->new($listener);

    while (time < $deadline && -e $portfile) {
      next unless $select->can_read(0.5);
      my $client = $listener->accept or next;
      my $child = fork;
      if (!defined $child || $child) { close $client; next; }
      close $listener;
      $mode eq 'tls' ? secure($client) : plain($client);
      exit 0;
    }

    exit 0;

    sub logline {
      open my $fh, '>>', $log or return;
      print $fh "$_[0]\n";
      close $fh;
    }

    sub respond {
      my ($client, $request) = @_;
      my ($method, $target) = $request =~ m{^(\S+)\s+(\S+)} or return;
      logline("$method $target");
      my $body = "<!doctype html><title>Plain</title><p>Plain fixture</p>";
      print $client "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
        . "Cache-Control: no-store\r\nContent-Length: " . length($body)
        . "\r\nConnection: close\r\n\r\n$body";
    }

    sub plain {
      my $client = shift;
      my $request = '';
      sysread($client, $request, 4096) or return;

      if (substr($request, 0, 1) eq "\x16") {
        logline('tls');
        close $client;
        return;
      }

      while ($request !~ /\r\n\r\n/) {
        my $more = '';
        sysread($client, $more, 4096) or last;
        $request .= $more;
      }

      respond($client, $request);
      close $client;
    }

    sub secure {
      my $client = shift;

      unless ($client->accept_SSL) {
        logline('handshake failed');
        return;
      }

      my $request = <$client> // '';
      respond($client, $request);
      close $client;
    }
    """#

  /// Starts the server from the terminal of `app`, which must show a prompt, and returns its port.
  @MainActor
  func start(
    in test: UnitermUITestCase, app: XCUIApplication, lifetime: Int = 600,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> String {
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    try test.write(Self.script, to: root + "/server.pl")

    let certificate =
      mode == .tls
      ? """
      /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
        -subj "/CN=uniterm-fixture.invalid" \
        -keyout "\(root)/key.pem" -out "\(root)/cert.pem" 2>> "\(log).err"

      """ : ""

    try test.write(
      """
      \(certificate)/usr/bin/perl "\(root)/server.pl" \(mode.rawValue) "\(root)" "\(portFile)" \
      "\(log)" \(lifetime)
      printf '\\033[H\\033[2J\\033[3J'
      """, to: root + "/start.sh")

    test.runInTerminal(root + "/start.sh", in: app)

    let port = try XCTUnwrap(
      test.waitForFile(portFile, timeout: 30),
      "the \(mode.rawValue) server never listened. Its error output: "
        + ((try? String(contentsOfFile: log + ".err", encoding: .utf8)) ?? "none"),
      file: file, line: line)

    return port.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The logged lines, oldest first.
  var requests: [String] {
    ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  /// Waits until a logged line starts with `prefix`.
  @MainActor
  func waitForRequest(_ prefix: String, timeout: TimeInterval = 20) -> Bool {
    pollUntil(timeout: timeout) { requests.contains { $0.hasPrefix(prefix) } }
  }

  /// Tells the server to exit and removes its folder, without waiting for the exit. The server runs
  /// only while its port file exists, and it checks twice a second.
  ///
  /// The port file goes first, so a folder that cannot be removed whole still ends the server. A
  /// file that is gone stays gone, so a server slow to check cannot miss it.
  func stop() {
    try? FileManager.default.removeItem(atPath: portFile)
    try? FileManager.default.removeItem(atPath: root)
  }
}
