import XCTest

/// Hovers and clicks a path printed in the app's own terminal, with Command held, and checks what
/// the window server and AppKit show. The package tests prove the rules that decide what a click
/// may open. What only the real app shows is the overlay at the bottom left of the pane, the
/// pointer reaching libghostty with the modifier, and the routed pane landing beside the clicked one.
///
/// A folder is the target of the path tests. A folder routed to the terminal opens a new terminal
/// there, so no viewer is needed to see the open. The web tests print an address of the loopback
/// fixture server beside a browser pane, and the server's log proves the click loaded it.
@MainActor
final class TerminalLinkUITests: UnitermUITestCase {
  /// Launches a terminal beside a browser pane, starts the fixture server from the terminal, and
  /// returns the address of a page it serves.
  private func launchBesideABrowser(settings: [String: String] = [:]) throws -> (
    app: XCUIApplication, window: XCUIElement, terminal: XCUIElement,
    server: BrowserFixtureServer, link: String
  ) {
    let shell =
      #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
    let page =
      #"{"type":"browser","version":1,"payload":{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1300,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shell)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(page)}}]}}]}
      """)

    let app = launchApp(settings: settings)
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    XCTAssertTrue(
      waitFor(window.groups["pane-1"], timeout: 10) { $0 == "focused" },
      "the terminal did not hold the focus. \(focusReport(app))")

    try server.write(
      page: "linked.html", "<!doctype html><title>Linked</title><p>Linked fixture</p>")

    let port = try server.start(in: self, app: app)

    return (app, window, terminal, server, "http://127.0.0.1:\(port)/linked.html")
  }

  /// Waits for the click's page to load in a new selected tab of the browser pane, which takes the
  /// focus, with no question about another app.
  private func assertOpenedInTheBrowser(
    _ window: XCUIElement, _ server: BrowserFixtureServer, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let pane = window.groups["pane-2"]
    let opened = pane.descendants(matching: .any)["tab-1"]

    XCTAssertTrue(
      server.waitForRequest("GET /linked.html"),
      "no tab asked for the page. The server saw \(server.requests)", file: file, line: line)
    XCTAssertTrue(
      opened.appears(timeout: 10), "the browser pane has no new tab", file: file, line: line)
    XCTAssertTrue(
      waitFor(opened, timeout: 10) { $0 == "selected" }, "the new tab is not the selected one",
      file: file, line: line)
    XCTAssertTrue(
      waitFor(pane, timeout: 10) { $0 == "focused" }, "the browser pane did not take focus",
      file: file, line: line)
    XCTAssertFalse(
      window.sheets.firstMatch.exists, "the click asked about another app", file: file, line: line)
  }

  private func makeFolder() throws -> URL {
    let name = "uniterm-click-\(UUID().uuidString.prefix(8))"
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent(name, isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder.resolvingSymlinksInPath()
  }

  /// Clears the screen and prints the text on the first row, so the test knows where it is. The
  /// command has no quote or backslash, since the typed events mangle both. A typed apostrophe
  /// reaches the shell as a control key sequence.
  private func printText(_ text: String, in app: XCUIApplication, terminal: XCUIElement) {
    app.typeText("clear; echo \(text)\n")

    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.hasPrefix(String(text.prefix(20))) },
      "the text never reached the first row. Screen: \(terminal.value as? String ?? "")")
  }

  /// A point inside the first row's text, a few cells in.
  private func firstRow(of terminal: XCUIElement) -> XCUICoordinate {
    terminal.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 12))
  }

  /// A point in the empty lower part of the terminal, where no link is.
  private func emptyArea(of terminal: XCUIElement) -> XCUICoordinate {
    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
  }

  /// Brings the pointer onto the point from the empty area, with Command already held, so the
  /// terminal sees real movement across cells. The system pointer stays where the last test left
  /// it, and a hover to that same spot sends no move at all. libghostty drops a move of under one
  /// pixel as well, so a repeated hover to one spot never reports a link. Without a move, it has no
  /// pointer position, and neither the hover nor the click finds the link.
  private func moveOnto(_ point: XCUICoordinate, from empty: XCUICoordinate) {
    empty.hover()
    point.hover()
    point.withOffset(CGVector(dx: 8, dy: 0)).hover()
    point.hover()
  }

  /// Catches a hover that shows no target, a click that opens nothing, and a routed pane that lands
  /// in another window or takes no place beside the clicked pane. With Command held over the path
  /// the overlay names it. A Command-click then opens a new terminal beside the first.
  func testCommandHoverShowsTheTargetAndCommandClickOpensItBesideThePane() throws {
    let folder = try makeFolder()
    let app = launchApp()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    XCTAssertFalse(window.groups["pane-2"].exists)

    printText(folder.path, in: app, terminal: terminal)

    let preview = window.staticTexts["terminal-link-preview"]
    let point = firstRow(of: terminal)

    XCTAssertFalse(preview.exists, "the overlay showed with no link under the pointer")

    XCUIElement.perform(withKeyModifiers: .command) {
      moveOnto(point, from: emptyArea(of: terminal))

      XCTAssertTrue(
        preview.appears(timeout: 10), "no overlay with Command held over the path")
      XCTAssertEqual(preview.value as? String, folder.path)

      let shot = XCTAttachment(screenshot: window.screenshot())

      shot.name = "link-overlay"
      shot.lifetime = .keepAlways
      add(shot)

      point.click()
    }

    XCTAssertTrue(
      window.groups["pane-2"].textViews["terminal"].appears(timeout: 20),
      "the click opened no pane beside the first")
    XCTAssertFalse(app.windows["main-window-2"].exists, "the folder opened in a new window")
  }

  /// Catches a click on a relative path that opens something, or fails without a word. The text is
  /// the kind a remote `ls` prints. No overlay shows, no pane opens, and the status bar says why.
  func testCommandClickOnARelativePathOpensNothingAndSaysWhy() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    printText("notes/readme.txt", in: app, terminal: terminal)

    let point = firstRow(of: terminal)

    XCUIElement.perform(withKeyModifiers: .command) {
      moveOnto(point, from: emptyArea(of: terminal))

      XCTAssertFalse(
        window.staticTexts["terminal-link-preview"].appears(timeout: 2),
        "a relative path showed a target")

      point.click()
    }

    let message = window.staticTexts["status-message"]

    XCTAssertTrue(message.appears(timeout: 10), "the refusal never reached the status bar")
    XCTAssertTrue(
      waitFor(message, timeout: 5) { $0.contains("Not opened: a relative path") },
      "the message does not say why. It reads \(message.value as? String ?? "")")
    XCTAssertFalse(window.groups["pane-2"].exists, "a relative path opened a pane")
  }

  /// Catches a Command-click on a web address that does nothing, asks about another app, or opens
  /// it anywhere but the browser pane beside the terminal. The overlay names the address with no
  /// notice, since the output is local, and the click opens it as a new selected tab there. The
  /// package tests prove the walk that picks the pane. Only the real app shows libghostty finding
  /// the address and the tab loading it.
  func testCommandClickOnAWebAddressOpensItInTheBrowserPaneBesideTheTerminal() throws {
    let (app, window, terminal, server, link) = try launchBesideABrowser()

    printText(link, in: app, terminal: terminal)

    let preview = window.staticTexts["terminal-link-preview"]
    let point = firstRow(of: terminal)

    XCUIElement.perform(withKeyModifiers: .command) {
      moveOnto(point, from: emptyArea(of: terminal))

      XCTAssertTrue(preview.appears(timeout: 10), "no overlay with Command held over the address")
      XCTAssertEqual(preview.value as? String, link)
      XCTAssertFalse(
        window.staticTexts["terminal-link-notice"].exists, "local output showed the notice")

      let shot = XCTAttachment(screenshot: window.screenshot())

      shot.name = "web-link-overlay"
      shot.lifetime = .keepAlways
      add(shot)

      point.click()
    }

    assertOpenedInTheBrowser(window, server)
  }

  /// Catches a remote marker that turns off web links, and a local address from remote output that
  /// opens with no word. An OSC 7 naming another host marks the tab remote. The overlay then names
  /// the loopback address and says it resolves on this Mac, and the click still opens it, as it
  /// must under an `ssh -L` forward.
  ///
  /// It keeps the overlay with its notice in Light and in Dark for a person to judge. The first
  /// hover lets Command go without a click, and the second, in Dark, clicks.
  func testOnRemoteOutputALoopbackAddressShowsTheNoticeAndStillOpens() throws {
    let check = "uterm-018-m4-remote-notice-look"
    let (app, window, terminal, server, link) = try launchBesideABrowser(
      settings: ["appearance": "light"])
    let script = scratch + "-remote.sh"

    addTeardownBlock { try? FileManager.default.removeItem(atPath: script) }

    try write(
      """
      printf '\\033]7;file://remote.example.invalid/tmp\\007'
      printf '\\033[H\\033[2J'
      echo \(link)

      """, to: script)
    runInTerminal(script, in: app)

    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.hasPrefix(String(link.prefix(20))) },
      "the address never reached the first row. Screen: \(terminal.value as? String ?? "")")

    let preview = window.staticTexts["terminal-link-preview"]
    let notice = window.staticTexts["terminal-link-notice"]
    let point = firstRow(of: terminal)

    func hoverAndKeep(_ appearance: String, thenClick click: Bool) {
      XCUIElement.perform(withKeyModifiers: .command) {
        moveOnto(point, from: emptyArea(of: terminal))

        XCTAssertTrue(
          notice.appears(timeout: 10),
          "in \(appearance), no notice with Command held over the address")
        XCTAssertEqual(preview.value as? String, link)
        XCTAssertTrue(
          (notice.value as? String ?? "").contains("resolves on this Mac"),
          "the notice reads \(notice.value as? String ?? "")")

        settleForScreenshot()
        keepForReview(window, check: check, name: appearance)

        if click { point.click() }
      }
    }

    hoverAndKeep("light", thenClick: false)

    chooseAppearance("Dark", in: app)
    XCTAssertTrue(
      waitFor(window.groups["pane-1"], timeout: 10) { $0 == "focused" },
      "the terminal lost the focus to Settings. \(focusReport(app))")

    hoverAndKeep("dark", thenClick: true)

    assertOpenedInTheBrowser(window, server)
  }
}
