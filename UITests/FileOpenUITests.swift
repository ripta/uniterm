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

  // MARK: Several files

  /// Catches a batch above the threshold that opens without asking, a question with the wrong
  /// words or buttons, a Return that opens the batch, and a batch at the threshold that asks. The
  /// question is the real dialog on the window. Cancel is its default, so Return opens nothing.
  /// Ten files then open at once in a new window, with no question.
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
      text("uniterm opens one pane for each of the 11 files.", in: question).exists,
      "the question has the wrong detail")
    XCTAssertTrue(question.buttons["Cancel"].exists, "the question has no Cancel")
    XCTAssertTrue(question.buttons["Open"].exists, "the question has no Open")
    XCTAssertEqual(question.buttons.count, 2, "the question offers more than Cancel and Open")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 10), "Return left the question up")

    XCTAssertFalse(mainWindow(2, in: app).appears(timeout: 3), "Return opened the batch")
    XCTAssertEqual(panes(in: window).count, 1, "Return opened a pane")

    app.typeKey("o", modifierFlags: .command)
    answerOpenPanel(choosing: Array(files.prefix(10)))

    let batch = mainWindow(2, in: app)
    XCTAssertTrue(batch.appears(timeout: 30), "ten files opened no new window")
    XCTAssertFalse(window.sheets.firstMatch.exists, "ten files asked first")
  }

  /// Catches a confirmed batch that opens in the window it came from, drops a file, gives a file
  /// the wrong viewer, or says a file failed. Twelve files of every viewer's types open one pane
  /// each in new windows, and the first window keeps only its terminal.
  func testAConfirmedBatchOpensOnePanePerFileInNewWindows() throws {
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
    question.buttons["Open"].click()
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 10))

    XCTAssertTrue(mainWindow(2, in: app).appears(timeout: 30), "the batch opened no new window")

    var expected: [String: Int] = [:]
    for route in routes { expected[route.viewer, default: 0] += 1 }

    func counts() -> (panes: Int, viewers: [String: Int]) {
      var panesSeen = 0
      var viewers: [String: Int] = [:]

      for number in 2...6 where mainWindow(number, in: app).exists {
        let batch = mainWindow(number, in: app)
        panesSeen += panes(in: batch).count

        for identifier in expected.keys {
          viewers[identifier, default: 0] +=
            batch.descendants(matching: .any).matching(identifier: identifier).count
        }
      }

      return (panesSeen, viewers)
    }

    XCTAssertTrue(
      pollUntil(timeout: 60) { counts().panes == 12 && counts().viewers == expected },
      "the batch windows hold \(counts()), not 12 panes of \(expected)")

    XCTAssertEqual(panes(in: window).count, 1, "the first window gained a pane")
    XCTAssertTrue(window.groups["pane-1"].textViews["terminal"].exists, "the terminal went away")

    for number in 1...6 where mainWindow(number, in: app).exists {
      XCTAssertNil(failureMessage(in: mainWindow(number, in: app)), "window \(number)")
    }
  }

  // MARK: Menus

  /// Catches File menu items that are missing, misnamed, or disabled, a pane-local Open that shows
  /// for the terminal or hides for a viewer, palette rows that read differently from the commands,
  /// and a Cmd-O that a viewer pane takes as its own Open. Cmd-O in the data viewer still asks for
  /// the window's Open, starting in the viewer's folder, and the chosen file opens a further pane.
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
      viewer("data-viewer", in: newPane(in: window, apartFrom: ["pane-1", "pane-2"]))
        .appears(timeout: 20),
      "Cmd-O in the viewer did not route a new pane")
    XCTAssertTrue(
      waitFor(viewerPane.staticTexts["data-viewer-file-name"], timeout: 5) {
        $0 == "01-cities.csv"
      },
      "Cmd-O replaced the viewer's file")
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
}
