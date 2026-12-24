import AppKit
import XCTest

/// Drives the browser in the launched app. Each test proves a contract that needs the real window
/// server: the launcher entry, a pane restored from a saved layout by its description type, and the
/// keys that reach the browser's tabs through the menu.
///
/// The tab bar exposes each tab as `tab-N` with the value `selected` or `unselected`, as the
/// terminal's does.
///
/// No test loads a page from the network. A restored `about:blank` loads without a server, and
/// the screenshot tests load their pages from `BrowserFixtureServer` on the loopback interface.
@MainActor
final class BrowserUITests: UnitermUITestCase {
  private func plantBrowser(payload: String, version: Int = 1) throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"browser","version":\(version),
      "payload":\(payload)}}}]}
      """)
  }

  private func browser(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["browser"]
  }

  private func addressField(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["browser-address"]
  }

  private func tab(_ index: Int, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["tab-\(index)"]
  }

  private func waitForGone(_ element: XCUIElement, timeout: TimeInterval = 15) -> Bool {
    element.disappears(timeout: timeout)
  }

  private func isSelected(_ element: XCUIElement) -> Bool {
    waitFor(element, timeout: 10) { $0 == "selected" }
  }

  /// Opens a browser pane from the launcher and waits for it.
  private func openBrowser(in app: XCUIApplication) -> XCUIElement {
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(browser(in: window).appears(timeout: 10), "no browser pane")

    return window
  }

  /// Catches a launcher without the browser, a row that opens something else, and a new browser
  /// pane with no toolbar. Cmd-D shows the launcher, Cmd-5 picks the browser, and Return opens it.
  /// The pane shows its buttons and an empty address bar, with back and forward off.
  func testLauncherOpensABrowserWithItsToolbar() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    XCTAssertTrue(
      window.descendants(matching: .any)["launcher-browser"].appears(timeout: 5),
      "the launcher has no browser row")

    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(browser(in: window).appears(timeout: 10), "no browser pane")

    let toolbar = browser(in: window)

    XCTAssertTrue(toolbar.buttons["browser-back"].exists)
    XCTAssertTrue(toolbar.buttons["browser-forward"].exists)
    XCTAssertTrue(toolbar.buttons["browser-reload"].exists)
    XCTAssertFalse(toolbar.buttons["browser-back"].isEnabled)
    XCTAssertFalse(toolbar.buttons["browser-forward"].isEnabled)
    XCTAssertEqual(addressField(in: window).value as? String ?? "", "")
  }

  /// Catches a restore that does not pick the browser by its description type, which would show a
  /// placeholder. A planted layout holds a browser at `about:blank`, and the pane comes back as a
  /// browser with an empty address bar. Only this layer proves that the host's restorer maps the
  /// type to the browser applet. The package tests build the applet directly and never reach it.
  func testALayoutWithABrowserRestoresABrowserPane() throws {
    try plantBrowser(payload: #"{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}"#)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(browser(in: window).appears(timeout: 15), "no browser pane restored")
    XCTAssertTrue(addressField(in: window).exists)
    XCTAssertEqual(addressField(in: window).value as? String ?? "", "")
  }

  /// Catches a description from a newer build restored as a browser, which would drop its fields.
  /// The window opens and holds no browser pane. Whether the layout keeps the bytes is the layout
  /// tests' to prove.
  func testADescriptionFromANewerVersionIsNotRestoredAsABrowser() throws {
    // The UI test target cannot read the current version, so this one is far past any it reaches.
    try plantBrowser(
      payload: #"{"tabs":[{"url":"about:blank"}],"selected":0}"#, version: 1_000_000)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(window.appears(timeout: 15))
    XCTAssertFalse(browser(in: window).appears(timeout: 3))
  }

  /// Proves the real NSMenu wiring of the full page commands: a browser pane's File menu holds
  /// the full page pair and the common screenshot items, each enabled. It does not prove a
  /// capture, which the package tests do. The test clicks none of them, so no capture runs and
  /// the clipboard is untouched.
  func testTheFileMenuOffersFullPageScreenshotsForABrowserOnly() throws {
    let app = launchApp()
    let window = openBrowser(in: app)
    let fullPage = ["Copy Full Page Screenshot", "Save Full Page Screenshot As\u{2026}"]
    let common = ["Copy Screenshot", "Save Screenshot As\u{2026}", "Copy Pane Screenshot"]

    app.menuBars.menuBarItems["File"].click()

    for title in fullPage + common {
      let item = app.menuBars.menuItems[title]

      XCTAssertTrue(item.appears(timeout: 5), "File has no \(title)")
      XCTAssertTrue(item.isEnabled, "\(title) is disabled for the browser")
    }

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(browser(in: window).exists)
  }

  /// Catches Save Tabs As offered for a pane that is not a browser, missing from a browser pane's
  /// File menu, a save panel with no format control or a missing format, and a bookmark save whose
  /// name does not end in `.html`.
  ///
  /// The panel is the system's own. The browser's save never goes through the screenshot panel's
  /// debug hook.
  ///
  /// The restored browser tab stores `about:blank`, which gives the bookmark file a link.
  func testSaveTabsAsShowsTheSavePanelWithItsFormatControl() throws {
    try FileManager.default.createDirectory(
      at: downloadsDirectory, withIntermediateDirectories: true)

    let shell =
      #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
    let page =
      #"{"type":"browser","version":1,"payload":{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shell)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(page)}}]}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)
    XCTAssertTrue(browser(in: window).appears(timeout: 15), "no browser pane restored")

    let item = app.menuBars.menuItems["Save Tabs As\u{2026}"]

    app.menuBars.menuBarItems["File"].click()
    XCTAssertTrue(app.menuBars.menuItems["Save Screenshot As\u{2026}"].appears(timeout: 5))
    XCTAssertFalse(item.exists, "a terminal pane offers Save Tabs As")
    app.typeKey(.escape, modifierFlags: [])

    addressField(in: window).click()
    XCTAssertTrue(
      waitFor(window.groups["pane-2"], timeout: 10) { $0 == "focused" },
      "the browser was not focused")

    app.menuBars.menuBarItems["File"].click()
    XCTAssertTrue(item.appears(timeout: 5), "a browser pane's File menu has no Save Tabs As")
    XCTAssertTrue(item.isEnabled)
    item.click()

    let panel = window.sheets.firstMatch
    XCTAssertTrue(panel.appears(timeout: 20), "Save Tabs As never showed a save panel")

    let format = panel.popUpButtons.matching(NSPredicate(format: "value == 'uniterm Tab Set'"))
      .firstMatch

    XCTAssertTrue(format.appears(timeout: 20), "the panel shows no format control at the tab set")

    let shot = XCTAttachment(screenshot: window.screenshot())
    shot.name = "browser-save-tabs-panel"
    shot.lifetime = .keepAlways
    add(shot)

    format.click()

    for name in ["uniterm Tab Set", "URI List", "Bookmark File (HTML)"] {
      XCTAssertTrue(format.menuItems[name].appears(timeout: 10), "the control has no \(name)")
    }

    format.menuItems["Bookmark File (HTML)"].click()
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitForNoSheet(in: window, timeout: 20), "the panel never closed")

    let saved = waitForFile(
      downloadsDirectory.appendingPathComponent("Tabs.html").path, timeout: 20)

    XCTAssertTrue(
      saved?.hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file-1>") ?? false,
      "no bookmark file named Tabs.html. The folder holds "
        + "\((try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? [])"
    )
  }

  /// Catches a tab bar that shows for one tab, and tab keys that do not reach the browser through
  /// the menu. A new pane has no bar. Cmd-T adds a tab and selects it. Ctrl-Shift-Tab and Ctrl-Tab
  /// step through the tabs, Cmd-1 and Cmd-2 pick one, and Cmd-9 picks the last.
  func testTheTabKeysOpenAndSwitchBrowserTabs() {
    let app = launchApp()
    let window = openBrowser(in: app)

    XCTAssertFalse(tab(0, in: window).exists, "a single tab showed the bar")

    app.typeKey("t", modifierFlags: .command)

    XCTAssertTrue(tab(1, in: window).appears(timeout: 10), "Cmd-T opened no tab")
    XCTAssertTrue(isSelected(tab(1, in: window)))

    app.typeKey(.tab, modifierFlags: [.control, .shift])
    XCTAssertTrue(isSelected(tab(0, in: window)), "Ctrl-Shift-Tab did not go back")

    app.typeKey(.tab, modifierFlags: .control)
    XCTAssertTrue(isSelected(tab(1, in: window)), "Ctrl-Tab did not go forward")

    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(isSelected(tab(0, in: window)), "Cmd-1 did not pick the first tab")

    app.typeKey("9", modifierFlags: .command)
    XCTAssertTrue(isSelected(tab(1, in: window)), "Cmd-9 did not pick the last tab")
  }

  /// Catches Cmd-W that closes the pane while the browser has several tabs, and a reopen that loses
  /// the tab. Cmd-W closes the current tab and hides the bar again. Cmd-Shift-T brings the tab back.
  func testCommandWClosesTheTabAndCommandShiftTReopensIt() {
    let app = launchApp()
    let window = openBrowser(in: app)

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(tab(1, in: window).appears(timeout: 10))

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitForGone(tab(1, in: window)), "Cmd-W left the second tab")
    XCTAssertTrue(waitForGone(tab(0, in: window)), "the bar stayed with one tab")
    XCTAssertTrue(browser(in: window).exists, "Cmd-W closed the pane")

    app.typeKey("t", modifierFlags: [.command, .shift])

    XCTAssertTrue(tab(1, in: window).appears(timeout: 10), "Cmd-Shift-T brought no tab")
    XCTAssertTrue(isSelected(tab(1, in: window)))
  }

  /// Catches Cmd-L that does not reach the address bar. After Cmd-T moves the keyboard to the new
  /// tab's bar, Cmd-L still focuses it, and typed text lands there.
  func testCommandLFocusesTheAddressBar() {
    let app = launchApp()
    let window = openBrowser(in: app)

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(tab(1, in: window).appears(timeout: 10))

    app.typeKey("l", modifierFlags: .command)
    app.typeText("about:blank")

    XCTAssertTrue(
      waitFor(addressField(in: window), timeout: 10) { $0 == "about:blank" },
      "Cmd-L did not focus the address bar")
  }

  /// Catches a Settings window with no search engine row, or a stored engine that left the list
  /// showing as the default with no word about it. The seeded value is not an engine. The row
  /// selects DuckDuckGo and says the stored one was replaced, and choosing an engine clears that.
  func testSettingsShowsAStoredSearchEngineThatLeftTheListAsReplaced() {
    let app = launchApp(settings: ["searchEngine": "altavista"])
    XCTAssertTrue(app.windows["main-window"].appears(timeout: 10))

    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.appears(timeout: 5))

    let control = settings.radioGroups["search-engine-control"]
    XCTAssertTrue(control.appears(timeout: 5))
    XCTAssertEqual(control.radioButtons.count, 5)
    XCTAssertEqual(control.radioButtons["DuckDuckGo"].value as? Int, 1)

    let note = settings.staticTexts["search-engine-control-note"]
    XCTAssertTrue(note.appears(timeout: 5), "no note about the replaced engine")
    XCTAssertTrue((note.value as? String ?? "").contains("altavista"))
    XCTAssertTrue((note.value as? String ?? "").contains("DuckDuckGo"))

    control.radioButtons["Kagi"].click()

    XCTAssertTrue(waitForGone(note), "the note stayed after a valid choice")
    XCTAssertEqual(control.radioButtons["Kagi"].value as? Int, 1)
  }

  /// Catches a browser pane that hides which profile it uses. Every pane shows a profile button at
  /// the end of its toolbar. Clicking it shows a popover that names the default profile, and Escape
  /// dismisses it.
  ///
  /// It judges nothing about where the button sits. A person reads that in the screenshots it keeps
  /// under the review id `uterm-005-m5-profile-button-place`.
  func testEveryBrowserPaneShowsItsProfile() throws {
    try showProfile(in: "light")
  }

  /// As `testEveryBrowserPaneShowsItsProfile`, in dark.
  func testEveryBrowserPaneShowsItsProfileDark() throws {
    try showProfile(in: "dark")
  }

  private func showProfile(in appearance: String) throws {
    let check = "uterm-005-m5-profile-button-place"
    let app = launchApp(settings: ["appearance": appearance])
    let window = openBrowser(in: app)
    let button = window.descendants(matching: .any)["browser-profile"]
    let name = app.descendants(matching: .any)["browser-profile-name"]

    XCTAssertTrue(button.appears(timeout: 10), "the pane shows no profile button")
    XCTAssertEqual(button.label, "Profile: Default Profile")
    XCTAssertFalse(name.exists, "the profile popover shows before the click")

    settleForScreenshot()
    keepForReview(window, check: check, name: "\(appearance)-toolbar")

    button.click()

    XCTAssertTrue(name.appears(timeout: 5), "the click shows no profile name")
    XCTAssertEqual(name.value as? String, "Default Profile")

    // The popover reaches past the window's edge, so the screenshot takes both. The note is the
    // popover's widest line.
    let note = app.descendants(matching: .any)["browser-profile-note"]

    XCTAssertTrue(note.appears(timeout: 5), "the popover shows no note")
    settleForScreenshot()
    try keepForReview(
      window, withPopoverAround: note, margin: 64, check: check, name: "\(appearance)-popover")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(waitForGone(name, timeout: 5), "Escape does not dismiss the profile popover")
  }

  /// Catches a toolbar that crowds its address field. The real window shows the toolbar at its full
  /// height with the field inside it and the page starting below. The test attaches a screenshot of
  /// the window, named "browser-toolbar", so the rendering can be read from the result bundle.
  func testTheToolbarKeepsItsPaddingAndTheFieldIsNotClipped() {
    let app = launchApp()
    let window = openBrowser(in: app)
    let toolbar = window.descendants(matching: .any)["browser-toolbar"]
    let field = addressField(in: window)

    XCTAssertTrue(toolbar.appears(timeout: 10), "the pane has no toolbar")

    let attachment = XCTAttachment(screenshot: window.screenshot())

    attachment.name = "browser-toolbar"
    attachment.lifetime = .keepAlways
    add(attachment)

    let bar = toolbar.frame
    let entry = field.frame

    // Accessibility reports the field a point larger than its layout frame. `BrowserToolbarLayoutTests`
    // owns the exact padding, and the clipped toolbar this catches measured 0.
    XCTAssertGreaterThanOrEqual(entry.minY - bar.minY, 4, "no padding above the field")
    XCTAssertGreaterThanOrEqual(bar.maxY - entry.maxY, 4, "no padding below the field")
  }

  /// Catches a layout that restores every tab as the first one, or a selection that is lost. Three
  /// tabs are planted with the second selected. The bar shows all three and selects the second. No
  /// page loads from the network.
  func testALayoutWithSeveralTabsRestoresThemAndTheSelectedOne() throws {
    try plantBrowser(
      payload: """
        {"tabs":[{"url":"about:blank","title":"One"},{"url":"about:blank","title":"Two"},
        {"url":"about:blank","title":"Three"}],"selected":1}
        """)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(browser(in: window).appears(timeout: 15), "no browser pane restored")
    XCTAssertTrue(tab(2, in: window).appears(timeout: 10), "the third tab is missing")
    XCTAssertTrue(isSelected(tab(1, in: window)), "the saved selection was lost")
    XCTAssertFalse(waitFor(tab(0, in: window), timeout: 1) { $0 == "selected" })
  }

  /// Catches a Settings window with no Clear Website Data action, a click that does nothing or
  /// reports nothing, and a note that leaves out what open tabs keep. The in-memory store of the UI
  /// tests makes the click safe. The status line says it cleared. Only this layer proves that the
  /// Settings window is wired to the browser's own store and to the window's status line. The
  /// package tests prove what clearing removes.
  func testSettingsClearsWebsiteDataAndSaysOpenTabsKeepTheirSession() {
    let app = launchApp()
    XCTAssertTrue(app.windows["main-window"].appears(timeout: 10))

    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.appears(timeout: 5))

    let button = settings.buttons["clear-website-data-button"]
    XCTAssertTrue(button.appears(timeout: 5), "no Clear Website Data button")

    let note = settings.staticTexts["clear-website-data-note"]
    XCTAssertTrue(note.appears(timeout: 5))
    XCTAssertTrue((note.value as? String ?? "").contains("keep their current session"))

    button.click()

    let status = settings.staticTexts["clear-website-data-status"]

    XCTAssertTrue(status.appears(timeout: 10), "the click reported nothing")
    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("Cleared") }, "the status never said cleared")
    XCTAssertTrue(button.isEnabled)
  }

  /// Catches a Browser menu with no Reveal Latest Download, and one that offers it with nothing
  /// downloaded. A new pane has no finished download, so the item is there and disabled. The enabled
  /// case, the reveal, and a moved file are proved by the package tests with an injected folder and
  /// reveal, since a reveal in a UI test would activate Finder.
  func testRevealLatestDownloadIsInTheBrowserMenuAndDisabledWithNoDownload() {
    let app = launchApp()
    _ = openBrowser(in: app)

    app.menuBars.menuBarItems["Browser"].click()

    let reveal = app.menuBars.menuItems["Reveal Latest Download"]

    XCTAssertTrue(reveal.appears(timeout: 5), "the Browser menu has no Reveal item")
    XCTAssertFalse(reveal.isEnabled, "Reveal was offered with nothing downloaded")

    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches a walked Open Location that moves focus after the run, so the page's web view takes
  /// the keyboard from the address bar. With a terminal focused beside a loaded browser page, the
  /// palette's Open Location focuses the browser first and then focuses the bar, so typed text
  /// lands in the address field.
  func testAWalkedOpenLocationLeavesTheKeyboardInTheAddressBar() throws {
    let shell =
      #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
    let page =
      #"{"type":"browser","version":1,"payload":{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shell)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(page)}}]}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)
    XCTAssertTrue(browser(in: window).appears(timeout: 15), "no browser pane restored")

    let palette = app.descendants(matching: .any)["command-palette"]
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
    app.typeText("open location")

    let row = app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(
        matching: NSPredicate(
          format: "label == 'Open Location' AND value BEGINSWITH 'Browser command'"))

    XCTAssertTrue(row.appears(timeout: 5), "the browser's Open Location was not listed")
    XCTAssertTrue(pollUntil(timeout: 5) { row.isSelected })

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(palette))
    XCTAssertTrue(
      waitFor(window.groups["pane-2"], timeout: 10) { $0 == "focused" },
      "the browser was not focused"
    )

    app.typeText("zq-typed")

    XCTAssertTrue(
      waitFor(addressField(in: window), timeout: 10) { $0.contains("zq-typed") },
      "the typed text did not reach the address bar: "
        + "\(String(describing: addressField(in: window).value))")
  }

  // MARK: Screenshots

  private static let paintedPage = """
    <!doctype html><title>Painted</title>
    <body style="margin:0;background:#ffffff">
    <p>Painted fixture</p>
    <div style="height:120px;background:#2a6fdb"></div>
    </body>
    """

  /// Taller than the 16384 pixels one side of a full page image may hold, at any display scale.
  private static let longPage = """
    <!doctype html><title>Long</title>
    <body style="margin:0;background:#ffffff">
    <p>Long fixture</p>
    <div style="height:20000px;background:linear-gradient(#2a6fdb,#db6f2a)"></div>
    </body>
    """

  /// Catches an opened tab file that loads every tab at once, or never loads the next one. Three
  /// tabs that name loopback pages open from File > Open with the second selected. Only the second
  /// page is requested. Selecting the third requests it, and the first is still never requested.
  func testAnOpenedTabFileLoadsOnlyTheSelectedTabAndTheRestOnSelect() throws {
    let app = launchApp()
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    for name in ["a", "b", "c"] {
      try server.write(page: "\(name).html", "<html><body><p>Page \(name)</p></body></html>")
    }

    let port = try server.start(in: self, app: app)
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-tab-load-\(UUID().uuidString.prefix(8))", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let entries = ["a", "b", "c"].map {
      #"{"url": "http://127.0.0.1:\#(port)/\#($0).html", "title": "Page \#($0)"}"#
    }
    let file = folder.appendingPathComponent("pages.uniterm-tabs")

    try Data(
      (#"{"type": "dev.uniterm.tabs", "version": 1, "selected": 1, "tabs": ["#
        + entries.joined(separator: ", ") + "]}\n").utf8
    ).write(to: file)

    app.typeKey("o", modifierFlags: .command)
    choose(file, in: app, window: window)

    XCTAssertTrue(browser(in: window).appears(timeout: 20), "the tab file opened no browser pane")
    XCTAssertTrue(isSelected(tab(1, in: window)), "the file's selection was lost")
    XCTAssertTrue(server.waitForRequest("GET /b.html"), "the selected tab never loaded")
    XCTAssertTrue(server.requests("GET /a.html").isEmpty, "a tab that is not selected loaded")
    XCTAssertTrue(server.requests("GET /c.html").isEmpty, "a tab that is not selected loaded")

    tab(2, in: window).click()

    XCTAssertTrue(server.waitForRequest("GET /c.html"), "the third tab did not load on select")
    XCTAssertTrue(server.requests("GET /a.html").isEmpty, "the first tab loaded unselected")

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "browser-opened-tab-file"
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// Launches the app, starts the fixture server from its terminal, opens a browser pane, and
  /// loads `html` there. Returns once the page shows `text`.
  private func openBrowser(
    showing html: String, text: String
  ) throws -> (app: XCUIApplication, window: XCUIElement) {
    let app = launchApp()
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    try server.write(page: "page.html", html)

    let port = try server.start(in: self, app: app)
    let window = openBrowser(in: app)

    app.typeKey("l", modifierFlags: .command)
    app.typeText("http://127.0.0.1:\(port)/page.html\n")

    XCTAssertTrue(server.waitForRequest("GET /page.html"), "the page was never requested")
    XCTAssertTrue(
      window.webViews.firstMatch.staticTexts[text].appears(timeout: 15),
      "the page never showed. \(focusReport(app))")

    return (app, window)
  }

  /// Catches a Save Screenshot As that writes nothing for a browser tab, writes an image of another
  /// size than the page area, or writes a blank one, as a view capture of a web view is. The panel
  /// is answered through the debug hook. The test never runs Copy Screenshot, since that would
  /// replace the developer's clipboard. It cannot prove the image shows the page as the screen did.
  func testSaveScreenshotAsWritesAPNGOfThePage() throws {
    let target = URL(fileURLWithPath: scratch + "-screenshot.png")
    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    let (app, window) = try openBrowser(showing: Self.paintedPage, text: "Painted fixture")
    let page = window.webViews.firstMatch.frame
    let scale = pixelsPerPoint(of: window)

    let saved = try saveScreenshot(
      "Save Screenshot As\u{2026}", to: target, in: app, window: window)

    XCTAssertEqual(CGFloat(saved.image.pixelsWide), page.width * scale, accuracy: 2)
    XCTAssertEqual(CGFloat(saved.image.pixelsHigh), page.height * scale, accuracy: 2)
    XCTAssertFalse(isOneFlatColor(saved.image), "the screenshot is one flat color")
    XCTAssertFalse(saved.message.contains("too large"), "a page that fits was reported as cut")
  }

  /// Catches a full page image of a very long page that is saved as a plain success, with no word
  /// that it was cut, and one that is not cut at the limits. The page is 20000 points tall, past
  /// the 16384 pixels a side may hold. The message is a warning in the status bar, and the image
  /// stops at the side limit or at the 50 million pixel area limit, whichever comes first. The test
  /// cannot prove the message shows in the warning style.
  func testSaveFullPageScreenshotAsOfAVeryLongPageSaysItWasCut() throws {
    let target = URL(fileURLWithPath: scratch + "-full-page.png")
    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    let (app, window) = try openBrowser(showing: Self.longPage, text: "Long fixture")

    let saved = try saveScreenshot(
      "Save Full Page Screenshot As\u{2026}", to: target, in: app, window: window)

    XCTAssertTrue(
      saved.message.contains(
        "The page was too large to capture whole, so the image stops where the limit was reached."
      ), "the message does not say the page was cut: \(saved.message)")
    XCTAssertEqual(
      saved.image.pixelsHigh, min(16384, 50_000_000 / saved.image.pixelsWide),
      "the image is not cut at the limits")
    XCTAssertGreaterThan(
      CGFloat(saved.image.pixelsHigh), window.frame.height * pixelsPerPoint(of: window),
      "the image holds no more than the window shows")
    XCTAssertFalse(isOneFlatColor(saved.image), "the screenshot is one flat color")
  }
}

/// What the screenshot tests of every applet share. `TextViewerUITests` uses these too.
extension UnitermUITestCase {
  /// Chooses `title` in the File menu, answers the save panel through the debug hook with `target`,
  /// and returns the PNG the app wrote with the status bar's message about it. The system's panel
  /// never shows. The app asks where to save only once the capture is done, and a capture has at
  /// most 10 seconds.
  func saveScreenshot(
    _ title: String, to target: URL, in app: XCUIApplication, window: XCUIElement,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> (image: NSBitmapImageRep, message: String) {
    app.menuBars.menuBarItems["File"].click()

    let item = app.menuBars.menuItems[title]

    XCTAssertTrue(item.appears(timeout: 5), "File has no \(title)", file: file, line: line)
    XCTAssertTrue(item.isEnabled, "\(title) is disabled", file: file, line: line)
    item.click()

    let status = window.staticTexts["status-message"]
    let asked = waitForFile(savePanelAnswer + ".asked", timeout: 15)

    XCTAssertTrue(
      asked?.hasPrefix("sheet ") ?? false,
      "the save panel did not hang from the window. The app asked \(asked ?? "nothing"), and the "
        + "status bar reads \(status.exists ? String(describing: status.value) : "nothing").",
      file: file, line: line)
    XCTAssertTrue(
      asked?.hasSuffix(".png\n") ?? false, "the suggested name is not a PNG", file: file,
      line: line)

    try (target.path + "\n").write(toFile: savePanelAnswer, atomically: true, encoding: .utf8)

    let saved = "Saved a screenshot as \u{201C}\(target.lastPathComponent)\u{201D}."

    XCTAssertTrue(
      waitFor(status, timeout: 20) { $0.contains(saved) },
      "the status bar never said the screenshot was saved", file: file, line: line)

    let bytes = try Data(contentsOf: target)

    XCTAssertEqual(
      Array(bytes.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
      "the file is not a PNG", file: file, line: line)

    let image = try XCTUnwrap(
      NSBitmapImageRep(data: bytes), "the PNG does not decode", file: file, line: line)

    return (image, status.value as? String ?? "")
  }

  /// The display's pixels per point, read from a screenshot of the window.
  func pixelsPerPoint(of window: XCUIElement) -> CGFloat {
    guard
      let image = window.screenshot().image.cgImage(
        forProposedRect: nil, context: nil, hints: nil), window.frame.width > 0
    else { return 0 }

    return (CGFloat(image.width) / window.frame.width).rounded()
  }

  /// Whether every sampled pixel of the image has one color. The samples are a grid of 64 by 64, so
  /// a mark thinner than a grid cell can go unseen.
  func isOneFlatColor(_ image: NSBitmapImageRep) -> Bool {
    let first = image.colorAt(x: 0, y: 0)

    for y in stride(from: 0, to: image.pixelsHigh, by: max(1, image.pixelsHigh / 64)) {
      for x in stride(from: 0, to: image.pixelsWide, by: max(1, image.pixelsWide / 64)) {
        if image.colorAt(x: x, y: y) != first { return false }
      }
    }

    return true
  }
}
