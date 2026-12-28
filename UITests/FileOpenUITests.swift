import AppKit
import XCTest

/// Drives File > Open, File > Open With, and a viewer's Open in This Pane in the launched app. The
/// open panel is answered through the app's test hook, so these tests prove what uniterm does with
/// the chosen files: the real menus, the real batch question and Open With chooser, and where each
/// pane lands. `OpenPanelUITests` drives the system's own panel.
///
/// The package tests prove the same rules on fixture windows and injected dialogs. The router's
/// choice of applet for each real file type is proven in `BuiltInAppletsTests`.
@MainActor
final class FileOpenUITests: UnitermUITestCase {
  private let failureWords = ["could not be opened", "has no applet to open it", "were not opened"]

  // MARK: Fixtures

  private func makeFolder(_ label: String = "open") throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  private func write(_ text: String, named name: String, in folder: URL) throws -> URL {
    let file = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: file)
    return file
  }

  private func writePNG(_ name: String, in folder: URL) throws -> URL {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!

    for x in 0..<32 {
      for y in 0..<32 {
        rep.setColor(NSColor(calibratedRed: 0.8, green: 0.1, blue: 0.1, alpha: 1), atX: x, y: y)
      }
    }

    let file = folder.appendingPathComponent(name)
    try rep.representation(using: .png, properties: [:])!.write(to: file)
    return file
  }

  private func writePDF(_ name: String, in folder: URL) throws -> URL {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)

    let consumer = CGDataConsumer(data: data as CFMutableData)!
    let context = CGContext(consumer: consumer, mediaBox: &box, nil)!

    context.beginPDFPage(nil)

    let text = NSAttributedString(
      string: "Letter", attributes: [.font: NSFont.systemFont(ofSize: 24)])
    context.textPosition = CGPoint(x: 72, y: 700)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)

    context.endPDFPage()
    context.closePDF()

    let file = folder.appendingPathComponent(name)
    try (data as Data).write(to: file)
    return file
  }

  private func writeGeoJSON(_ name: String, in folder: URL) throws -> URL {
    try write(
      """
      {"type":"FeatureCollection","features":[{"type":"Feature","properties":{"name":"Park"},
      "geometry":{"type":"Point","coordinates":[-122.48,37.77]}}]}
      """, named: name, in: folder)
  }

  /// One file of every type a built-in viewer owns, with the viewer's accessibility identifier and
  /// its applet menu title. The expectations come from the catalog's declarations, not the router.
  ///
  /// The data viewer and the text viewer put every command in File, Edit, and View, so they have
  /// no applet menu, and `menu` is nil for them.
  private struct Routed {
    let file: URL
    let viewer: String
    let menu: String?
  }

  /// The applet menus the menu bar can show. Only the focused applet's menu is in the bar.
  private let appletMenus = ["Terminal", "Image Viewer", "Map"]

  private func oneOfEachType(in folder: URL) throws -> [Routed] {
    [
      Routed(
        file: try write("city,people\nOslo,700000\n", named: "01-cities.csv", in: folder),
        viewer: "data-viewer", menu: nil),
      Routed(
        file: try write(#"[{"key":"a","value":1}]"#, named: "03-config.json", in: folder),
        viewer: "data-viewer", menu: nil),
      Routed(
        file: try write("# Notes\n\nA line.\n", named: "05-notes.md", in: folder),
        viewer: "text-viewer", menu: nil),
      Routed(
        file: try writePNG("07-red-square.png", in: folder), viewer: "image-viewer",
        menu: "Image Viewer"),
      Routed(
        file: try writeGeoJSON("09-parks.geojson", in: folder), viewer: "map-viewer", menu: "Map"),
      Routed(
        file: try writePDF("11-letter.pdf", in: folder), viewer: "text-viewer",
        menu: nil),
      Routed(
        file: try write(#"{\rtf1\ansi A memo.}"#, named: "12-memo.rtf", in: folder),
        viewer: "text-viewer", menu: nil),
    ]
  }

  // MARK: Queries

  private func panes(in window: XCUIElement) -> XCUIElementQuery {
    window.groups.matching(NSPredicate(format: "identifier MATCHES 'pane-[0-9]+'"))
  }

  private func viewer(_ identifier: String, in element: XCUIElement) -> XCUIElement {
    element.descendants(matching: .any)[identifier]
  }

  private func text(_ value: String, in element: XCUIElement) -> XCUIElement {
    element.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", value, value))
      .firstMatch
  }

  /// The status message, when it names a failed open. Nil when no message says a file failed.
  private func failureMessage(in window: XCUIElement) -> String? {
    let message = window.staticTexts["status-message"]

    guard message.exists else { return nil }

    let shown = (message.value as? String) ?? message.label
    return failureWords.contains { shown.contains($0) } ? shown : nil
  }

  /// Whether a File menu item with this title is on screen. Each viewer declares its own "Open in
  /// This Pane…" and the menu hides the ones for other applets, so only a visible copy counts.
  private func fileMenuShows(_ title: String, in app: XCUIApplication) -> Bool {
    app.menuBars.menuItems.matching(NSPredicate(format: "title == %@", title))
      .allElementsBoundByIndex.contains { $0.isHittable }
  }

  private func openFileMenu(in app: XCUIApplication) {
    app.menuBars.menuBarItems["File"].click()
    XCTAssertTrue(
      waitUntilHittable(app.menuBars.menuItems["New Window"]), "the File menu never opened")
  }

  /// Closes the open File menu and waits until it is gone. A key typed while the menu is still
  /// closing goes to the menu and never reaches the window.
  private func closeMenu(in app: XCUIApplication) {
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 5) { !app.menuBars.menuItems["New Window"].isHittable },
      "the File menu never closed")
  }

  /// The window's pane that is none of `known`. Pane numbers come from the same counter as the
  /// splits that hold them, so the number a routed pane takes cannot be predicted.
  private func newPane(in window: XCUIElement, apartFrom known: [String]) -> XCUIElement {
    panes(in: window).matching(NSPredicate(format: "NOT (identifier IN %@)", known)).firstMatch
  }

  /// Clicks the first pane's terminal, so it holds the keyboard again after a routed pane closed.
  private func focusTerminal(in window: XCUIElement) {
    let first = window.groups["pane-1"]
    first.textViews["terminal"].click()
    XCTAssertTrue(waitFor(first, timeout: 10) { $0 == "focused" }, "the terminal took no focus")
  }

  // MARK: Routing

  /// Catches a File > Open whose chosen file lands anywhere but a new pane beside the terminal in
  /// the same window, a routed pane that leaves the keyboard behind, a file that reaches the wrong
  /// viewer, and a failure message on a file every viewer can read. One file of each viewer's
  /// types opens in turn. The menu bar shows the viewer's applet menu when it has one, and never
  /// the terminal's or another viewer's.
  ///
  /// The router's choice per type is proven against the system's types by `BuiltInAppletsTests`.
  /// This test owns what only the app shows: the pane beside the anchor, its focus, its viewer,
  /// and the applet menu that follows the focus.
  func testCommandOOpensEachTypeBesideTheTerminalInItsViewer() throws {
    let folder = try makeFolder()
    let routes = try oneOfEachType(in: folder)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    for route in routes {
      let name = route.file.lastPathComponent
      let pane = newPane(in: window, apartFrom: ["pane-1"])

      app.typeKey("o", modifierFlags: .command)
      choose(route.file, in: app, window: window)

      XCTAssertTrue(
        viewer(route.viewer, in: pane).appears(timeout: 20),
        "\(name) did not open in a \(route.viewer) beside the terminal")
      XCTAssertEqual(panes(in: window).count, 2, "\(name) did not open as one pane beside")
      XCTAssertFalse(mainWindow(2, in: app).exists, "\(name) opened in a new window")
      XCTAssertTrue(
        waitFor(pane, timeout: 10) { $0 == "focused" },
        "\(name)'s pane did not take the focus. \(focusReport(app))")
      if let menu = route.menu {
        XCTAssertTrue(
          app.menuBars.menuBarItems[menu].appears(timeout: 10), "\(name) shows no \(menu) menu")
      }

      for other in appletMenus where other != route.menu {
        XCTAssertTrue(
          app.menuBars.menuBarItems[other].disappears(timeout: 10),
          "\(name) left the \(other) menu in the bar")
      }

      XCTAssertNil(failureMessage(in: window), name)

      app.typeKey("w", modifierFlags: .command)
      XCTAssertTrue(waitUntilGone(pane, timeout: 10), "Cmd-W did not close \(name)'s pane")
      focusTerminal(in: window)
    }
  }

  // MARK: The open panel's start

  /// Catches an open panel that starts anywhere but the folder the shell reports, one that falls
  /// back to AppKit's remembered folder when that folder is gone, one that leaves the window, and
  /// a cancel that opens something. The shell changes into a folder, and the panel starts there.
  /// The shell then removes its own folder, and the next panel starts in the home folder.
  func testThePanelStartsInTheShellsFolderOrHomeWhenTheFolderIsGone() throws {
    let start = try makeFolder("start")
    let gone = try makeFolder("gone")
    let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)

    let app = launchApp()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    app.typeText("cd \(start.path) && echo \"S:$((2+3)):\"\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.promptFollows("S:5:", in: $0) }, "the cd never ran")

    app.typeKey("o", modifierFlags: .command)
    let first = answerOpenPanel(choosing: [])

    XCTAssertEqual(first?.hangsFromWindow, true, "the panel would not hang from the window")
    XCTAssertEqual(
      first.map { URL(fileURLWithPath: $0.directory).resolvingSymlinksInPath().path },
      start.path, "the panel did not start in the shell's folder")

    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(panes(in: window).count, 1, "a cancelled panel opened a pane")
    XCTAssertFalse(mainWindow(2, in: app).exists, "a cancelled panel opened a window")

    app.typeText("cd \(gone.path) && rmdir \(gone.path) && echo \"G:$((3+4)):\"\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.promptFollows("G:7:", in: $0) }, "the rmdir never ran")

    app.typeKey("o", modifierFlags: .command)
    let second = answerOpenPanel(choosing: [])

    XCTAssertEqual(second?.hangsFromWindow, true)
    XCTAssertEqual(second?.directory, home, "a gone folder did not start the panel at home")
  }

  /// Catches a File > Open that is disabled with no window, a panel that hangs from no window yet
  /// waits for one, one that starts anywhere but the home folder, and a chosen file that opens
  /// nowhere. With the only window closed, the menu item runs the panel on its own, and the file
  /// opens in a new window whose only pane is its viewer.
  func testWithNoWindowOpenRunsThePanelOnItsOwnAndOpensANewWindow() throws {
    let folder = try makeFolder()
    let notes = try write("# Notes\n\nA line.\n", named: "05-notes.md", in: folder)
    let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)

    let app = launchApp()
    _ = waitForTerminal(in: app)

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(mainWindow(in: app), timeout: 15), "the window never closed")
    XCTAssertNotEqual(app.state, .notRunning, "closing the last window quit the app")

    app.menuBars.menuBarItems["File"].click()

    let open = app.menuBars.menuItems["Open\u{2026}"]
    XCTAssertTrue(waitUntilHittable(open), "File has no Open")
    XCTAssertTrue(open.isEnabled, "File > Open is disabled with no window")
    open.click()

    let asked = answerOpenPanel(choosing: [notes])

    XCTAssertEqual(asked?.hangsFromWindow, false, "the panel hung from a window that is gone")
    XCTAssertEqual(asked?.directory, home, "the panel did not start in the home folder")

    let window = mainWindow(2, in: app)
    XCTAssertTrue(
      viewer("text-viewer", in: window).appears(timeout: 20), "the file opened in no new window")
    XCTAssertEqual(panes(in: window).count, 1, "the new window holds more than the routed pane")
    XCTAssertTrue(
      waitFor(panes(in: window).firstMatch, timeout: 10) { $0 == "focused" },
      "the routed pane did not take the focus")
    XCTAssertTrue(waitForForeground(app), "the new window left the app in the background")
  }

  // MARK: A file that is slow to open

  /// Catches a slow open that shows nothing, a banner that takes the keyboard, a File > Open that
  /// holds back other files, and a Cancel that leaves the file to open. The app's test hook stands
  /// in for a drive that stopped answering: the look at one file answers only once the test lets
  /// it, which it does after the Cancel.
  func testASlowFileShowsABannerThatCancelRemovesAndTheTerminalKeepsTheKeyboard() throws {
    let folder = try makeFolder()
    let stalled = try write("never", named: "slow.md", in: folder)

    let app = launchApp(environment: ["UNITERM_TEST_STALLED_OPEN": stalled.path])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    choose(stalled, in: app, window: window)

    let banner = window.descendants(matching: .any)["open-wait-banner"]
    XCTAssertTrue(banner.appears(timeout: 10), "the slow file showed no banner")
    XCTAssertTrue(
      text("Still opening \u{201C}slow.md\u{201D}.", in: banner).exists,
      "the banner does not name the file")

    app.typeText("echo \"K:$((4+4)):\"\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.promptFollows("K:8:", in: $0) },
      "the banner took the keyboard")

    let fine = try write("# healthy\n", named: "fine.md", in: folder)
    app.typeKey("o", modifierFlags: .command)
    choose(fine, in: app, window: window)

    let pane = newPane(in: window, apartFrom: ["pane-1"])
    XCTAssertTrue(
      viewer("text-viewer", in: pane).appears(timeout: 20), "a healthy file waited for the slow one"
    )
    XCTAssertTrue(banner.exists, "another file's open removed the banner")

    window.buttons["open-wait-cancel"].click()

    XCTAssertTrue(banner.disappears(timeout: 10), "Cancel left the banner")

    // The drive comes back. A look that Cancel left running would now open its file.
    try Data().write(to: URL(fileURLWithPath: stalled.path + ".release"))

    XCTAssertFalse(tab(1, in: pane).appears(timeout: 3), "a cancelled file opened")
    XCTAssertEqual(panes(in: window).count, 2, "a cancelled file opened a pane")
    XCTAssertNil(failureMessage(in: window))
  }

  // MARK: Several files

  /// Catches a batch above the threshold that opens without asking, a question with the wrong
  /// words or buttons, a Return that opens the batch, and a batch at the threshold that asks. The
  /// question is the real dialog on the window, and it counts the new panes. Cancel is its default,
  /// so Return opens nothing. Ten files then open with no question, as ten tabs of one new data
  /// viewer pane beside the terminal, with the last selected.
  func testOnlyABatchAboveTenAsksAndReturnCancelsIt() throws {
    let folder = try makeFolder()
    let files = try (1...11).map {
      try write("n\n\($0)\n", named: String(format: "%02d.csv", $0), in: folder)
    }

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: files)

    let question = window.sheets.firstMatch
    XCTAssertTrue(question.appears(timeout: 15), "eleven files opened without a question")
    XCTAssertTrue(text("Open 11 files?", in: question).exists, "the question has the wrong title")
    XCTAssertTrue(
      text("11 open in a new pane.", in: question).exists, "the question has the wrong detail")
    XCTAssertTrue(question.buttons["Cancel"].exists, "the question has no Cancel")
    XCTAssertTrue(question.buttons["Open"].exists, "the question has no Open")
    XCTAssertEqual(question.buttons.count, 2, "the question offers more than Cancel and Open")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 10), "Return left the question up")

    XCTAssertFalse(mainWindow(2, in: app).appears(timeout: 3), "Return opened the batch")
    XCTAssertEqual(panes(in: window).count, 1, "Return opened a pane")

    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: Array(files.prefix(10)))

    let pane = newPane(in: window, apartFrom: ["pane-1"])
    XCTAssertTrue(viewer("data-viewer", in: pane).appears(timeout: 30), "ten files opened no pane")
    XCTAssertFalse(window.sheets.firstMatch.exists, "ten files asked first")
    XCTAssertTrue(
      waitFor(tab(9, in: pane), timeout: 20) { $0 == "selected" }, "the tenth tab is not selected")
    XCTAssertFalse(tab(10, in: pane).exists, "the pane holds more than the ten files")
    XCTAssertEqual(panes(in: window).count, 2, "ten files opened more than one pane")
    XCTAssertFalse(mainWindow(2, in: app).exists, "ten files opened a new window")
  }

  private func tab(_ index: Int, in pane: XCUIElement) -> XCUIElement {
    pane.descendants(matching: .any)["tab-\(index)"]
  }

  /// The window's pane that shows `identifier`'s viewer.
  private func pane(showing identifier: String, in window: XCUIElement) -> XCUIElement {
    panes(in: window).containing(.any, identifier: identifier).firstMatch
  }

  /// Catches a confirmed batch that opens in a new window, gives each file a pane of its own, drops
  /// a file, gives a file the wrong viewer, or says a file failed. Twelve files of every viewer's
  /// types open as tabs, one new pane for each viewer, in the window they came from. The question
  /// counts those panes.
  func testAConfirmedBatchOpensEachViewersFilesAsTabsInOneNewPane() throws {
    let folder = try makeFolder()
    let routes =
      try oneOfEachType(in: folder) + [
        Routed(
          file: try write("sku,item,count\n1,bolt,4\n", named: "02-inventory.csv", in: folder),
          viewer: "data-viewer", menu: nil),
        Routed(
          file: try write(#"[{"id":1}]"#, named: "04-records.json", in: folder),
          viewer: "data-viewer", menu: nil),
        Routed(
          file: try write("# Readme\n", named: "06-readme.md", in: folder), viewer: "text-viewer",
          menu: nil),
        Routed(
          file: try writePNG("08-blue-gradient.png", in: folder), viewer: "image-viewer",
          menu: "Image Viewer"),
        Routed(
          file: try writeGeoJSON("10-route.geojson", in: folder), viewer: "map-viewer", menu: "Map"),
      ]
    XCTAssertEqual(routes.count, 12)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: routes.map(\.file))

    let question = window.sheets.firstMatch
    XCTAssertTrue(question.appears(timeout: 15), "twelve files opened without a question")
    XCTAssertTrue(text("Open 12 files?", in: question).exists, "the question has the wrong title")
    XCTAssertTrue(
      text("12 open in 4 new panes.", in: question).exists, "the question counts the wrong panes")
    question.buttons["Open"].click()
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 10))

    var expected: [String: Int] = [:]
    for route in routes { expected[route.viewer, default: 0] += 1 }

    XCTAssertEqual(expected.count, 4)

    XCTAssertTrue(
      pollUntil(timeout: 60) { self.panes(in: window).count == 1 + expected.count },
      "the window holds \(panes(in: window).count) panes, not the terminal and one per viewer")

    for (identifier, count) in expected {
      let pane = pane(showing: identifier, in: window)

      XCTAssertTrue(
        tab(count - 1, in: pane).appears(timeout: 30), "\(identifier) does not hold \(count) tabs")
      XCTAssertFalse(tab(count, in: pane).exists, "\(identifier) holds more than \(count) tabs")
      XCTAssertEqual(
        window.descendants(matching: .any).matching(identifier: identifier).count, 1,
        "\(identifier) opened in more than one pane")
    }

    XCTAssertFalse(mainWindow(2, in: app).exists, "the batch opened a new window")
    XCTAssertTrue(window.groups["pane-1"].textViews["terminal"].exists, "the terminal went away")
    XCTAssertNil(failureMessage(in: window))
  }

  /// Catches files that split new panes while a pane of their viewer is open, tabs out of order,
  /// a selection that is not the last file, and a batch that walks once for every type. A first
  /// open makes one image viewer and one data viewer. Three images then open as three tabs in the
  /// image viewer, in the order chosen, with the third selected. Two images and two CSV files
  /// then add two tabs to each viewer, and no pane opens.
  func testFilesOpenAsTabsInTheNearestViewerOfTheirType() throws {
    let folder = try makeFolder()
    let seedImage = try writePNG("00-seed.png", in: folder)
    let seedTable = try write("n\n0\n", named: "00-seed.csv", in: folder)
    let images = try ["c-third.png", "a-first.png", "b-second.png"].map {
      try writePNG($0, in: folder)
    }
    let moreImages = try ["d.png", "e.png"].map { try writePNG($0, in: folder) }
    let tables = try ["x.csv", "y.csv"].map { try write("n\n1\n", named: $0, in: folder) }

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: [seedImage, seedTable])

    let imagePane = pane(showing: "image-viewer", in: window)
    let tablePane = pane(showing: "data-viewer", in: window)

    XCTAssertTrue(imagePane.appears(timeout: 20), "the seed image opened no image viewer")
    XCTAssertTrue(tablePane.appears(timeout: 20), "the seed table opened no data viewer")
    XCTAssertEqual(panes(in: window).count, 3)

    focusTerminal(in: window)
    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: images)

    for (offset, image) in images.enumerated() {
      let shown = tab(offset + 1, in: imagePane)

      XCTAssertTrue(shown.appears(timeout: 20), "\(image.lastPathComponent) got no tab")
      XCTAssertEqual(shown.label, image.lastPathComponent, "tab \(offset + 1) is out of order")
    }

    XCTAssertTrue(
      waitFor(tab(3, in: imagePane), timeout: 10) { $0 == "selected" },
      "the third image is not selected")
    XCTAssertTrue(
      waitFor(imagePane, timeout: 10) { $0 == "focused" }, "the image viewer took no focus")
    XCTAssertEqual(panes(in: window).count, 3, "three images opened a pane")

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "routed-images-as-tabs"
    shot.lifetime = .keepAlways
    add(shot)

    focusTerminal(in: window)
    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: [moreImages[0], tables[0], moreImages[1], tables[1]])

    XCTAssertTrue(tab(5, in: imagePane).appears(timeout: 20), "the images added no tabs")
    XCTAssertTrue(tab(2, in: tablePane).appears(timeout: 20), "the tables added no tabs")
    XCTAssertFalse(tab(6, in: imagePane).exists, "the image viewer took a table")
    XCTAssertFalse(tab(3, in: tablePane).exists, "the data viewer took an image")
    XCTAssertEqual(panes(in: window).count, 3, "the mixed batch opened a pane")
    XCTAssertFalse(mainWindow(2, in: app).exists, "a batch opened a new window")
    XCTAssertNil(failureMessage(in: window))
  }

  // MARK: Menus

  /// Catches File menu items that are missing, misnamed, or disabled, a pane-local Open that shows
  /// for the terminal or hides for a viewer, palette rows that read differently from the commands,
  /// and a Cmd-O that a viewer pane takes as its own Open. Cmd-O in the data viewer still asks for
  /// the window's Open, starting in the viewer's folder. The walk starts at the focused viewer, so
  /// the chosen file adds a tab there and the first file keeps its own.
  ///
  /// The key each item carries is proven by `OpenCommandTests` and `SourceOpeningTests` on the
  /// built menu. XCUITest cannot read a menu item's key equivalent.
  func testTheFileMenuAndPaletteNameTheOpensAndCommandOStaysTheWindows() throws {
    let folder = try makeFolder()
    let cities = try write("city,people\nOslo,700000\n", named: "01-cities.csv", in: folder)
    let stock = try write("sku,item,count\n1,bolt,4\n", named: "02-inventory.csv", in: folder)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openFileMenu(in: app)
    for title in ["New Window", "Open\u{2026}", "Open With\u{2026}"] {
      let item = app.menuBars.menuItems[title]
      XCTAssertTrue(item.exists, "File has no \(title)")
      XCTAssertTrue(item.isEnabled, "\(title) is disabled in a terminal")
    }
    XCTAssertFalse(
      fileMenuShows("Open in This Pane\u{2026}", in: app), "the terminal shows a pane-local Open")
    closeMenu(in: app)

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(
      app.descendants(matching: .any)["command-palette"].appears(timeout: 5), "no palette")
    app.typeText("Open File")

    let rows = app.descendants(matching: .any).matching(identifier: "command-palette-row")
    for title in ["Open File or Folder", "Open File or Folder With"] {
      XCTAssertTrue(
        rows.element(matching: NSPredicate(format: "label == %@", title)).appears(timeout: 5),
        "the palette does not list \(title)")
    }
    app.typeKey(.escape, modifierFlags: [])

    app.typeKey("o", modifierFlags: .command)
    choose(cities, in: app, window: window)

    let viewerPane = window.groups["pane-2"]
    XCTAssertTrue(viewer("data-viewer", in: viewerPane).appears(timeout: 20), "no data viewer")
    XCTAssertTrue(waitFor(viewerPane, timeout: 10) { $0 == "focused" }, "the viewer took no focus")

    openFileMenu(in: app)
    XCTAssertTrue(
      fileMenuShows("Open in This Pane\u{2026}", in: app),
      "the data viewer shows no pane-local Open")
    XCTAssertTrue(fileMenuShows("Open\u{2026}", in: app), "the window's Open left the File menu")
    closeMenu(in: app)

    app.typeKey("o", modifierFlags: .command)
    let asked = answerOpenPanel(choosing: [stock])

    XCTAssertEqual(asked?.hangsFromWindow, true)
    XCTAssertEqual(asked?.directory, folder.path, "Cmd-O did not start in the viewer's folder")
    XCTAssertTrue(
      waitFor(tab(1, in: viewerPane), timeout: 20) { $0 == "selected" },
      "Cmd-O in the viewer did not add the file as a selected tab")
    XCTAssertTrue(
      waitFor(viewerPane.staticTexts["data-viewer-file-name"], timeout: 10) {
        $0 == "02-inventory.csv"
      },
      "the viewer does not show the chosen file")
    XCTAssertTrue(tab(0, in: viewerPane).exists, "Cmd-O replaced the first file")
    XCTAssertEqual(panes(in: window).count, 2, "Cmd-O in the viewer opened a pane")
  }

  /// Catches an Open in This Pane that opens a new pane or window, starts anywhere but the
  /// viewer's folder, or does not show the chosen file. The same data viewer pane adds a tab for
  /// the chosen file, selects it, and keeps the first file in its own tab.
  func testOpenInThisPaneAddsATabForTheChosenFileInTheSameViewerPane() throws {
    let folder = try makeFolder()
    let cities = try write("city,people\nOslo,700000\n", named: "01-cities.csv", in: folder)
    let stock = try write(
      "sku,item,count\n1,bolt,4\n2,nut,9\n", named: "02-inventory.csv", in: folder)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    choose(cities, in: app, window: window)

    let pane = window.groups["pane-2"]
    let name = pane.staticTexts["data-viewer-file-name"]
    XCTAssertTrue(waitFor(name, timeout: 20) { $0 == "01-cities.csv" }, "no data viewer")

    app.menuBars.menuBarItems["File"].click()
    let item = app.menuBars.menuItems.matching(
      NSPredicate(format: "title == %@", "Open in This Pane\u{2026}")
    ).allElementsBoundByIndex.first { $0.isHittable }
    XCTAssertNotNil(item, "the data viewer shows no Open in This Pane")
    item?.click()

    let asked = answerOpenPanel(choosing: [stock])

    XCTAssertEqual(asked?.hangsFromWindow, true, "the pane's panel would not hang from the window")
    XCTAssertEqual(asked?.directory, folder.path, "the pane's panel did not start in its folder")

    XCTAssertTrue(
      waitFor(name, timeout: 20) { $0 == "02-inventory.csv" }, "the pane never showed the new file")
    XCTAssertTrue(
      pane.descendants(matching: .any)["tab-1"].appears(timeout: 10), "the file got no second tab")
    XCTAssertTrue(pane.descendants(matching: .any)["tab-0"].exists, "the first file lost its tab")
    let count = window.descendants(matching: .any).matching(identifier: "status-applet-0")
      .firstMatch
    XCTAssertTrue(
      waitFor(count, timeout: 10) { $0 == "2 rows" }, "the pane does not show the new file's rows")
    XCTAssertEqual(panes(in: window).count, 2, "Open in This Pane opened a pane")
    XCTAssertFalse(mainWindow(2, in: app).exists, "Open in This Pane opened a window")
  }

  // MARK: Open With

  /// Catches an Open With chooser that is missing an applet, picks the wrong default, names the
  /// wrong type, or loses a saved pick, and a Clear Saved Choice that does not route by rank
  /// again. The chooser for a GeoJSON file lists the map first. Saving the data viewer sends the
  /// plain Cmd-O open there too, and clearing the pick sends the file back to the map.
  func testOpenWithSavesAPickThatCommandOFollowsAndClearsIt() throws {
    let folder = try makeFolder()
    let parks = try writeGeoJSON("09-parks.geojson", in: folder)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    func chooser() -> XCUIElement {
      app.menuBars.menuBarItems["File"].click()
      app.menuBars.menuItems["Open With\u{2026}"].click()
      choose(parks, in: app, window: window)

      let sheet = window.sheets.firstMatch
      XCTAssertTrue(sheet.appears(timeout: 15), "Open With showed no chooser on the window")
      return sheet
    }

    var sheet = chooser()
    let popUp = sheet.popUpButtons.firstMatch

    XCTAssertTrue(
      text("Open \u{201C}09-parks.geojson\u{201D} with", in: sheet).exists, "wrong chooser title")
    XCTAssertTrue(text("Pick the applet that opens this file.", in: sheet).exists)
    XCTAssertEqual(popUp.value as? String, "Map Viewer", "the map is not the default pick")
    XCTAssertTrue(
      sheet.checkBoxes["Always use this for public.geojson files"].exists, "wrong checkbox")
    XCTAssertTrue(sheet.buttons["Open"].exists)
    XCTAssertTrue(sheet.buttons["Cancel"].exists)
    XCTAssertFalse(sheet.buttons["Clear Saved Choice"].exists, "nothing is saved yet")

    // The pop-up's items join the tree only once its menu is open, a moment after the click.
    popUp.click()
    XCTAssertTrue(
      pollUntil(timeout: 5) { popUp.menuItems.count > 0 }, "the pop-up's menu never opened")
    let choices = popUp.menuItems.allElementsBoundByIndex.map(\.title)
    XCTAssertEqual(choices, ["Map Viewer", "Data Viewer"], "the chooser lists the wrong applets")
    popUp.menuItems["Data Viewer"].click()

    sheet.checkBoxes.firstMatch.click()
    sheet.buttons["Open"].click()

    XCTAssertTrue(
      viewer("data-viewer", in: window.groups["pane-2"]).appears(timeout: 20),
      "the pick did not open the data viewer")

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 10))
    focusTerminal(in: window)

    app.typeKey("o", modifierFlags: .command)
    choose(parks, in: app, window: window)

    let followed = newPane(in: window, apartFrom: ["pane-1"])
    XCTAssertTrue(
      viewer("data-viewer", in: followed).appears(timeout: 20),
      "Cmd-O did not follow the saved pick")

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(followed, timeout: 10))
    focusTerminal(in: window)

    sheet = chooser()
    XCTAssertEqual(
      sheet.popUpButtons.firstMatch.value as? String, "Data Viewer",
      "the chooser does not show the saved pick")

    let clear = sheet.buttons["Clear Saved Choice"]
    XCTAssertTrue(clear.exists, "a saved pick offers no Clear Saved Choice")
    clear.click()

    XCTAssertTrue(
      viewer("map-viewer", in: newPane(in: window, apartFrom: ["pane-1"])).appears(timeout: 20),
      "clearing the pick did not route the file to the map")
    XCTAssertTrue(app.menuBars.menuBarItems["Map"].appears(timeout: 10))
  }

  /// Catches an Open With on a folder that does not offer File Explorer, and a saved pick of it that
  /// folders do not follow. The first folder makes an explorer pane, and the next opens as a tab in
  /// it.
  func testOpenWithSendsFoldersToFileExplorer() throws {
    let folder = try makeFolder()
    let first = folder.appendingPathComponent("first", isDirectory: true)
    let second = folder.appendingPathComponent("second", isDirectory: true)

    for made in [first, second] {
      try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
    }

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.menuBars.menuBarItems["File"].click()
    app.menuBars.menuItems["Open With\u{2026}"].click()
    choose(first, in: app, window: window)

    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.appears(timeout: 15), "Open With showed no chooser on the window")

    let popUp = sheet.popUpButtons.firstMatch
    XCTAssertEqual(popUp.value as? String, "Terminal", "the terminal is not the default pick")

    popUp.click()
    XCTAssertTrue(
      pollUntil(timeout: 5) { popUp.menuItems.count > 0 }, "the pop-up's menu never opened")
    XCTAssertEqual(
      popUp.menuItems.allElementsBoundByIndex.map(\.title),
      ["Terminal", "Image Viewer", "File Explorer"], "the chooser lists the wrong applets")
    popUp.menuItems["File Explorer"].click()

    sheet.checkBoxes.firstMatch.click()
    sheet.buttons["Open"].click()

    let pane = window.groups["pane-2"]
    let explorer = pane.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "the pick did not open File Explorer")
    XCTAssertTrue(
      waitFor(explorer, timeout: 10) { $0 == first.path },
      "the explorer holds \(explorer.value ?? "nothing")")

    app.typeKey("o", modifierFlags: .command)
    choose(second, in: app, window: window)

    XCTAssertTrue(
      pane.descendants(matching: .any)["tab-1"].appears(timeout: 20),
      "the second folder got no tab")
    XCTAssertTrue(
      waitFor(explorer, timeout: 10) { $0 == second.path },
      "the explorer holds \(explorer.value ?? "nothing")")
    XCTAssertEqual(panes(in: window).count, 2, "the second folder opened a pane")
  }

  /// Catches an Open With chooser that hides a stored choice this build cannot read. A number is
  /// stored for GeoJSON, so the chooser offers Clear Saved Choice and says the choice is not used
  /// here. The screenshots show the line at the alert's width for a person to judge.
  func testOpenWithShowsAStoredChoiceItCannotReadLight() throws {
    try checkTheChooserShowsAnUnreadChoice(appearance: "light")
  }

  /// Catches the same regressions as `testOpenWithShowsAStoredChoiceItCannotReadLight`, with the
  /// screenshot in Dark.
  func testOpenWithShowsAStoredChoiceItCannotReadDark() throws {
    try checkTheChooserShowsAnUnreadChoice(appearance: "dark")
  }

  private func checkTheChooserShowsAnUnreadChoice(appearance: String) throws {
    let folder = try makeFolder()
    let parks = try writeGeoJSON("09-parks.geojson", in: folder)

    let stored: [String: Any] = ["openWithChoices": ["public.geojson": 42]]
    let seed = try PropertyListSerialization.data(
      fromPropertyList: stored, format: .xml, options: 0)

    let app = launchApp(
      environment: ["UNITERM_DEFAULTS_SEED_PLIST": String(decoding: seed, as: UTF8.self)],
      settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.menuBars.menuBarItems["File"].click()
    app.menuBars.menuItems["Open With\u{2026}"].click()
    choose(parks, in: app, window: window)

    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.appears(timeout: 15), "Open With showed no chooser on the window")

    let line = sheet.staticTexts.matching(
      NSPredicate(
        format: "value CONTAINS %@ OR label CONTAINS %@",
        "This version of uniterm does not use it.",
        "This version of uniterm does not use it.")
    ).firstMatch
    XCTAssertTrue(line.exists, "the chooser does not say the stored choice is unused")
    XCTAssertTrue(sheet.buttons["Clear Saved Choice"].exists, "an unread choice offers no clear")

    keepForReview(sheet, check: "uterm-073-m1-unused-choice-look", name: "\(appearance)-chooser")

    sheet.buttons["Cancel"].click()
    XCTAssertTrue(waitUntilGone(sheet, timeout: 10), "the chooser stayed after Cancel")
  }

  /// Catches an Open With chooser that offers to save over a whole stored value this build cannot
  /// read, or hides why it cannot. A string is stored in place of the saved choices, so the
  /// checkbox is off and disabled, there is no Clear, and the line says so. The screenshots show
  /// the line at the alert's width for a person to judge.
  func testOpenWithCannotSaveWhileTheSavedChoicesCannotBeReadLight() throws {
    try checkTheChooserShowsAnUnreadableWholeValue(appearance: "light")
  }

  /// Catches the same regressions as `testOpenWithCannotSaveWhileTheSavedChoicesCannotBeReadLight`,
  /// with the screenshot in Dark.
  func testOpenWithCannotSaveWhileTheSavedChoicesCannotBeReadDark() throws {
    try checkTheChooserShowsAnUnreadableWholeValue(appearance: "dark")
  }

  private func checkTheChooserShowsAnUnreadableWholeValue(appearance: String) throws {
    let folder = try makeFolder()
    let parks = try writeGeoJSON("09-parks.geojson", in: folder)

    let stored: [String: Any] = ["openWithChoices": "garbage"]
    let seed = try PropertyListSerialization.data(
      fromPropertyList: stored, format: .xml, options: 0)

    let app = launchApp(
      environment: ["UNITERM_DEFAULTS_SEED_PLIST": String(decoding: seed, as: UTF8.self)],
      settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.menuBars.menuBarItems["File"].click()
    app.menuBars.menuItems["Open With\u{2026}"].click()
    choose(parks, in: app, window: window)

    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.appears(timeout: 15), "Open With showed no chooser on the window")

    let sentence = "No choice can be saved while it is there."
    let line = sheet.staticTexts.matching(
      NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", sentence, sentence)
    ).firstMatch
    XCTAssertTrue(line.exists, "the chooser does not say the saved choices cannot be read")
    XCTAssertFalse(sheet.buttons["Clear Saved Choice"].exists, "no entry can be cleared")

    let checkbox = sheet.checkBoxes["Always use this for public.geojson files"]
    XCTAssertTrue(checkbox.exists, "wrong checkbox")
    XCTAssertFalse(checkbox.isEnabled, "the checkbox can still ask for a save")
    XCTAssertEqual(checkbox.value as? Int, 0, "the checkbox is on")

    keepForReview(
      sheet, check: "uterm-073-m2-unreadable-choices-look", name: "\(appearance)-chooser")

    sheet.buttons["Cancel"].click()
    XCTAssertTrue(waitUntilGone(sheet, timeout: 10), "the chooser stayed after Cancel")
  }

  // MARK: Tab files

  /// A tab-set file whose every tab is `about:blank`, told apart by its title, so no page reaches
  /// the network. The scheme policy refuses `about:blank` with a fragment.
  private func writeTabSet(_ count: Int, selected: Int, named name: String, in folder: URL) throws
    -> URL
  {
    let entries = (0..<count).map { #"{"url": "about:blank", "title": "Tab \#($0)"}"# }

    return try write(
      #"{"type": "dev.uniterm.tabs", "version": 1, "selected": \#(selected), "tabs": ["#
        + entries.joined(separator: ", ") + "]}\n", named: name, in: folder)
  }

  private func browser(in element: XCUIElement) -> XCUIElement {
    element.descendants(matching: .any)["browser"]
  }

  /// Whether a static text in `element` holds `part`.
  private func shows(_ part: String, in element: XCUIElement) -> Bool {
    element.staticTexts.matching(
      NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", part, part)
    ).firstMatch.exists
  }

  /// Catches a tab file that opens anywhere but a new browser pane beside the terminal, a pane
  /// that loses a tab or the file's selection, and a URI list whose comment becomes a tab. A tab
  /// set of three opens with its second tab selected. A URI list of two addresses and a comment
  /// then opens in a second browser pane with its first tab selected.
  func testATabSetAndAURIListEachOpenInANewBrowserPaneBesideTheTerminal() throws {
    let folder = try makeFolder("tabs")
    let set = try writeTabSet(3, selected: 1, named: "work.uniterm-tabs", in: folder)
    let list = try write(
      "# saved\r\nabout:blank\r\nabout:blank\r\n", named: "list.uris", in: folder)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let first = newPane(in: window, apartFrom: ["pane-1"])

    app.typeKey("o", modifierFlags: .command)
    choose(set, in: app, window: window)

    XCTAssertTrue(browser(in: first).appears(timeout: 20), "the tab set opened no browser pane")
    XCTAssertEqual(panes(in: window).count, 2, "the tab set did not open one pane beside")
    XCTAssertFalse(mainWindow(2, in: app).exists, "the tab set opened in a new window")
    XCTAssertTrue(tab(2, in: first).appears(timeout: 10), "the third tab is missing")
    XCTAssertFalse(tab(3, in: first).exists, "the pane holds more tabs than the file")
    XCTAssertTrue(
      waitFor(tab(1, in: first), timeout: 10) { $0 == "selected" }, "the file's selection was lost")
    XCTAssertNil(failureMessage(in: window))

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "tab-set-opened-beside-terminal"
    shot.lifetime = .keepAlways
    add(shot)

    focusTerminal(in: window)

    let known = panes(in: window).allElementsBoundByIndex.map(\.identifier)
    let second = newPane(in: window, apartFrom: known)

    app.typeKey("o", modifierFlags: .command)
    choose(list, in: app, window: window)

    XCTAssertTrue(browser(in: second).appears(timeout: 20), "the URI list opened no browser pane")
    XCTAssertTrue(tab(1, in: second).appears(timeout: 10), "the second address is missing")
    XCTAssertFalse(tab(2, in: second).exists, "the comment became a tab")
    XCTAssertTrue(
      waitFor(tab(0, in: second), timeout: 10) { $0 == "selected" },
      "a URI list did not select its first tab")
  }

  /// Catches a file past the tab threshold that opens without asking, a question that names no file
  /// or count, a pane made before the answer, and a Return that opens the tabs. A file of 16 tabs
  /// asks in a sheet on the window, listing the first addresses and "and 8 more". Cancel is the
  /// default, so Return makes no pane. Confirmed, the 16 tabs open. A file of 15 opens with no
  /// question.
  func testSixteenTabsAskFirstAndACancelMakesNoPaneAndFifteenDoNotAsk() throws {
    let folder = try makeFolder("tab-threshold")
    let sixteen = try writeTabSet(16, selected: 0, named: "sixteen.uniterm-tabs", in: folder)
    let fifteen = try writeTabSet(15, selected: 0, named: "fifteen.uniterm-tabs", in: folder)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    choose(sixteen, in: app, window: window)

    let question = window.sheets.firstMatch

    XCTAssertTrue(question.appears(timeout: 15), "sixteen tabs opened without a question")
    XCTAssertTrue(text("Open 16 tabs?", in: question).exists, "the question has the wrong title")
    XCTAssertTrue(shows("sixteen.uniterm-tabs", in: question), "the question names no file")
    XCTAssertTrue(shows("about:blank", in: question), "the question lists no address")
    XCTAssertTrue(shows("and 8 more", in: question), "the question does not count the rest")
    XCTAssertTrue(question.buttons["Cancel"].exists, "the question has no Cancel")
    XCTAssertTrue(question.buttons["Open 16 Tabs"].exists, "the question has no Open")
    XCTAssertEqual(panes(in: window).count, 1, "a pane exists before the answer")

    let shot = XCTAttachment(screenshot: window.screenshot())

    shot.name = "tab-file-threshold-sheet"
    shot.lifetime = .keepAlways
    add(shot)

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 10), "Return left the question up")
    XCTAssertFalse(browser(in: window).exists, "Return opened the tabs")
    XCTAssertEqual(panes(in: window).count, 1, "a cancel made a pane")

    app.typeKey("o", modifierFlags: .command)
    choose(sixteen, in: app, window: window)

    XCTAssertTrue(question.appears(timeout: 15), "the second open did not ask")
    question.buttons["Open 16 Tabs"].click()

    let opened = newPane(in: window, apartFrom: ["pane-1"])

    XCTAssertTrue(browser(in: opened).appears(timeout: 20), "the confirmed open made no pane")
    XCTAssertTrue(tab(15, in: opened).appears(timeout: 10), "the sixteenth tab is missing")

    focusTerminal(in: window)

    let known = panes(in: window).allElementsBoundByIndex.map(\.identifier)
    let next = newPane(in: window, apartFrom: known)

    app.typeKey("o", modifierFlags: .command)
    choose(fifteen, in: app, window: window)

    XCTAssertTrue(browser(in: next).appears(timeout: 20), "fifteen tabs opened no pane")
    XCTAssertFalse(window.sheets.firstMatch.exists, "fifteen tabs asked first")
    XCTAssertTrue(tab(14, in: next).appears(timeout: 10), "the fifteenth tab is missing")
  }
}
