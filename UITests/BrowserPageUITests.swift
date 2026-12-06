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

  // MARK: Web content failure

  /// Ends the content process of the page on show through the app's debug hook, and returns the
  /// hook's answer. The runner cannot signal the app's processes.
  private func killShownPage() -> String? {
    let directory = scratch + "-browser-hook"

    try? FileManager.default.removeItem(atPath: directory + "/kill-web-content.done")
    FileManager.default.createFile(atPath: directory + "/kill-web-content", contents: Data())

    return waitForFile(directory + "/kill-web-content.done", timeout: 10)
  }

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
