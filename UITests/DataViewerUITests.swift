import AppKit
import XCTest

/// Drives the data viewer in the launched app. Each test proves a contract that needs the real
/// window server: the launcher entry, the open panel, the router's choice of applet for a CSV
/// file, and a layout that comes back over a relaunch.
///
/// A drop of files adds a tab for each, but XCUITest cannot start a drag from Finder. The package
/// tests prove that rule on the applet's drop entry point.
@MainActor
final class DataViewerUITests: UnitermUITestCase {
  private let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
  private let quitSavesOnly = ["UNITERM_LAYOUT_DEBOUNCE": "3600"]

  private func makeCSV(_ text: String, name: String = "sales.csv") throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-data-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: file)
    return file
  }

  private func plantViewer(path: String, extra: String = "") throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"data-viewer","version":1,
      "payload":{"startDirectory":"\(URL(fileURLWithPath: path).deletingLastPathComponent().path)",
      "path":"\(path)"\(extra)}}}}]}
      """)
  }

  private func viewer(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["data-viewer"]
  }

  private func countText(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(identifier: "status-applet-0").firstMatch
  }

  private func plantTabs(_ files: [URL], selected: Int, filters: [Int: String] = [:]) throws {
    let folder = files[0].deletingLastPathComponent().path
    let tabs = files.enumerated().map { index, file in
      let filter = filters[index].map { ",\"filter\":\"\($0)\"" } ?? ""

      return "{\"startDirectory\":\"\(folder)\",\"path\":\"\(file.path)\"\(filter)}"
    }.joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"data-viewer","version":2,
      "payload":{"tabs":[\(tabs)],"selected":\(selected)}}}}]}
      """)
  }

  /// Catches a click on the one highlighted row a filter leaves that does not forget the hidden
  /// rows. The click changes no selection, and only the running app takes a plain click.
  func testAClickOnTheOneShownRowForgetsTheHighlightedRowsAFilterHid() throws {
    let file = try makeCSV("name\nann\nbob\ncid\n")
    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)
    let table = window.tables["data-viewer-table"]
    let rows = table.tableRows

    XCTAssertTrue(table.appears(timeout: 20), "no table")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "3 rows" })

    table.staticTexts["ann"].click()
    XCUIElement.perform(withKeyModifiers: .command) { table.staticTexts["cid"].click() }
    XCTAssertTrue(rows.element(boundBy: 0).isSelected)
    XCTAssertTrue(rows.element(boundBy: 2).isSelected)

    let filter = window.searchFields["data-viewer-filter"]
    filter.click()
    filter.typeText("ann")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 != "3 rows" })
    XCTAssertTrue(rows.element(boundBy: 0).isSelected)

    table.staticTexts["ann"].click()

    filter.click()
    app.typeKey("a", modifierFlags: .command)
    app.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "3 rows" })

    XCTAssertTrue(rows.element(boundBy: 0).isSelected)
    XCTAssertFalse(rows.element(boundBy: 2).isSelected, "the hidden row came back")
  }

  /// Catches a tab bar that shows nothing, one that is unreadable on a palette, and a second file
  /// that reads as a replaced one. The pane restores three tabs, and the bar and the selected
  /// table go to the review in Light. The test checks that the bar exists and that the selected
  /// tab's rows show. A person reads the capture for contrast and the selected tab's look.
  func testTheTabBarShowsThreeFilesInLight() throws {
    try checkTheTabBar(appearance: "light")
  }

  /// Catches the same regressions as `testTheTabBarShowsThreeFilesInLight`, with the capture in Dark.
  func testTheTabBarShowsThreeFilesInDark() throws {
    try checkTheTabBar(appearance: "dark")
  }

  private func checkTheTabBar(appearance: String) throws {
    let one = try makeCSV("region,amount\neast,3\nwest,5\n", name: "sales.csv")
    let folder = one.deletingLastPathComponent()
    let two = folder.appendingPathComponent("costs.csv")
    let three = folder.appendingPathComponent("a-much-longer-file-name-for-the-third-tab.csv")

    try Data("name\nann\nbob\ncy\n".utf8).write(to: two)
    try Data("sku,count\n1,4\n".utf8).write(to: three)
    try plantTabs([one, two, three], selected: 1)

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    XCTAssertTrue(
      waitFor(window.staticTexts["data-viewer-file-name"], timeout: 5) { $0 == "costs.csv" },
      "the selected tab is not the one that was saved")
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].appears(timeout: 5),
      "the tab bar shows no New Tab")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "3 rows" })

    settleForScreenshot()
    keepForReview(window, check: "data-viewer-tab-bar", name: appearance)
  }

  private func shownFile(in window: XCUIElement) -> XCUIElement {
    window.staticTexts["data-viewer-file-name"]
  }

  /// Catches a tab key that never reaches the viewer through the window's key route. Cmd-T opens
  /// the panel and adds a tab. Ctrl-Tab and Cmd-1 move the selection. Cmd-W closes the selected
  /// tab and the bar hides at one tab. Cmd-Shift-T brings the tab back with its filter.
  func testTheTabKeysAddSelectCloseAndReopenTabs() throws {
    let one = try makeCSV("name,amount\nax,3\nbx,1\ncy,2\ndx,5\n", name: "one.csv")
    let folder = one.deletingLastPathComponent()
    let two = folder.appendingPathComponent("two.csv")
    let three = folder.appendingPathComponent("three.csv")

    try Data("name,amount\nax,3\nbx,1\ncy,2\ndx,5\n".utf8).write(to: two)
    try Data("sku\n1\n".utf8).write(to: three)
    try plantTabs([one, two], selected: 0, filters: [1: "x"])

    let app = launchApp()
    let window = mainWindow(in: app)
    let name = shownFile(in: window)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    XCTAssertTrue(waitFor(name, timeout: 5) { $0 == "one.csv" })

    app.typeKey("t", modifierFlags: .command)
    choose(three, in: app, window: window)

    XCTAssertTrue(waitFor(name, timeout: 10) { $0 == "three.csv" }, "Cmd-T added no tab")
    XCTAssertTrue(window.descendants(matching: .any)["tab-2"].appears(timeout: 5))

    app.typeKey("\t", modifierFlags: .control)
    XCTAssertTrue(
      waitFor(name, timeout: 5) { $0 == "one.csv" }, "Ctrl-Tab did not wrap to the first")

    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(waitFor(name, timeout: 10) { $0 == "two.csv" }, "Cmd-2 did not select tab 2")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "3 of 4 rows" })

    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(waitFor(name, timeout: 5) { $0 == "one.csv" }, "Cmd-1 did not select tab 1")

    app.typeKey("9", modifierFlags: .command)
    XCTAssertTrue(waitFor(name, timeout: 5) { $0 == "three.csv" }, "Cmd-9 did not select the last")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(window.descendants(matching: .any)["tab-2"].disappears(timeout: 10))

    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(waitFor(name, timeout: 5) { $0 == "two.csv" })
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].disappears(timeout: 10),
      "the bar stayed with one tab")

    app.typeKey("t", modifierFlags: [.command, .shift])
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].appears(timeout: 10), "no tab came back")
    XCTAssertTrue(waitFor(name, timeout: 10) { $0 == "two.csv" }, "the wrong tab came back")
    XCTAssertTrue(
      waitFor(countText(in: window), timeout: 10) { $0 == "3 of 4 rows" }, "the filter was lost")
  }

  /// Catches a saved form that changes with the tab count. Three tabs save the list at version 2
  /// with each path. After the pane closes down to one tab, a quit saves version 1, the record of
  /// that one file.
  func testThreeTabsSaveTheListAndOneTabSavesTheSingleForm() throws {
    let one = try makeCSV("name\nax\n", name: "one.csv")
    let folder = one.deletingLastPathComponent()
    let two = folder.appendingPathComponent("two.csv")
    let three = folder.appendingPathComponent("three.csv")

    try Data("name\nbx\n".utf8).write(to: two)
    try Data("name\ncy\n".utf8).write(to: three)
    try plantTabs([one, two, three], selected: 0)

    let first = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)

    XCTAssertTrue(
      mainWindow(in: first).tables["data-viewer-table"].appears(timeout: 20), "no table")
    first.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(first.wait(for: .notRunning, timeout: 15))

    let several = try savedViewer()

    XCTAssertEqual(several.version, 2)
    XCTAssertEqual(
      several.paths.sorted(), [one.path, two.path, three.path].sorted(), "a tab's path was lost")

    let second = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: second)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")

    second.typeKey("w", modifierFlags: .command)
    second.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].disappears(timeout: 10),
      "the bar stayed with one tab")

    second.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(second.wait(for: .notRunning, timeout: 15))

    let single = try savedViewer()

    XCTAssertEqual(single.version, 1)
    XCTAssertEqual(single.paths.count, 1)
  }

  /// The data viewer's saved application version and the paths in its payload, read from the layout
  /// file the last quit wrote.
  private func savedViewer() throws -> (version: Int, paths: [String]) {
    let data = try Data(contentsOf: layoutDirectory.appendingPathComponent("layout.json"))
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let windows = try XCTUnwrap(root["windows"] as? [[String: Any]])
    let tree = try XCTUnwrap(windows.first?["tree"] as? [String: Any])
    let applet = try XCTUnwrap(tree["applet"] as? [String: Any])
    let payload = try XCTUnwrap(applet["payload"] as? [String: Any])

    XCTAssertEqual(applet["type"] as? String, "data-viewer")

    let entries = (payload["tabs"] as? [[String: Any]]) ?? [payload]

    return (
      try XCTUnwrap(applet["version"] as? Int),
      entries.compactMap { $0["path"] as? String }
    )
  }

  /// Catches a launcher without the data viewer, a pane that does not offer to open a file, and an
  /// open panel that does not end in a table. Cmd-D shows the launcher, Cmd-3 picks the data
  /// viewer, and the pane's Open button opens a panel that loads the chosen file.
  func testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAFile() throws {
    let file = try makeCSV("region,amount\neast,3\nwest,5\nnorth,2\n")
    let app = launchApp(realOpenPanel: true)
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    app.typeKey("3", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(viewer(in: window).appears(timeout: 10), "no data viewer pane")

    // A viewer the user picks for a new pane asks for its file at once, and Escape cancels the
    // system's panel and leaves the empty pane with its Open button. Each query while the panel
    // shows takes seconds, so the waits allow 20 s.
    let panel = window.sheets.firstMatch
    XCTAssertTrue(panel.appears(timeout: 20), "the new pane showed no open panel")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(panel, timeout: 20), "Escape left the open panel up")

    let open = window.buttons["data-viewer-open"]
    XCTAssertTrue(open.appears(timeout: 5), "an empty viewer has no Open button")
    open.click()

    choose(file, in: app, window: window)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 10), "no table")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "3 rows" })
  }

  /// Catches a pane that hides which file it shows, or that offers no way to open another without
  /// the File menu. The row beside the filter names the file, and its Open button adds a tab for
  /// the chosen file and shows it, which brings up the tab bar.
  func testTheFileRowNamesTheFileAndItsOpenButtonAddsATab() throws {
    let first = try makeCSV("region,amount\neast,3\n", name: "first.csv")
    let second = try makeCSV("name\nann\nbob\n", name: "second.csv")

    try plantViewer(path: first.path)

    let app = launchApp()
    let window = mainWindow(in: app)
    let name = window.staticTexts["data-viewer-file-name"]

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    XCTAssertTrue(waitFor(name, timeout: 5) { $0 == "first.csv" }, "the row does not name the file")

    let open = window.buttons["data-viewer-open-file"]
    XCTAssertTrue(open.exists, "no Open button beside the filter")
    open.click()

    choose(second, in: app, window: window)

    XCTAssertTrue(waitFor(name, timeout: 10) { $0 == "second.csv" }, "the file was not shown")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "2 rows" })
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].appears(timeout: 5),
      "the first file was replaced and no tab was added")
  }

  /// Catches a File menu without Save Screenshot As, a save that never reaches the save panel, and
  /// a file that is not a PNG. The panel is answered through the debug hook, so the system's panel
  /// never shows. The app writes the file the answer names. The test never runs Copy Screenshot,
  /// since that would replace the developer's clipboard.
  func testSaveScreenshotAsWritesAPNGOfTheTable() throws {
    let file = try makeCSV("region,amount\neast,3\nwest,5\n")
    let target = URL(fileURLWithPath: scratch + "-screenshot.png")
    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")

    app.menuBars.menuBarItems["File"].click()

    let item = app.menuBars.menuItems["Save Screenshot As\u{2026}"]
    XCTAssertTrue(item.appears(timeout: 5), "File has no Save Screenshot As")
    XCTAssertTrue(item.isEnabled, "Save Screenshot As is disabled for the data viewer")
    item.click()

    let asked = waitForFile(savePanelAnswer + ".asked", timeout: 15)
    XCTAssertTrue(
      asked?.hasPrefix("sheet ") ?? false, "the save panel did not hang from the window")
    XCTAssertTrue(asked?.contains("sales") ?? false, "the suggested name is not the tab's title")
    XCTAssertTrue(asked?.hasSuffix(".png\n") ?? false, "the suggested name is not a PNG")

    try (target.path + "\n").write(toFile: savePanelAnswer, atomically: true, encoding: .utf8)

    let deadline = Date().addingTimeInterval(20)

    while Date() < deadline, !FileManager.default.fileExists(atPath: target.path) {
      Thread.sleep(forTimeInterval: 0.25)
    }

    let bytes = try Data(contentsOf: target)
    XCTAssertEqual(Array(bytes.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
  }

  /// Catches Cmd-O routing a CSV file anywhere but the data viewer. The file opens in a new pane
  /// beside the terminal.
  func testCommandORoutesACSVFileToTheDataViewer() throws {
    let file = try makeCSV("region,amount\neast,3\n")
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    choose(file, in: app, window: window)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 15), "no table")
    XCTAssertTrue(window.textViews["terminal"].exists, "the terminal went away")
  }

  /// Catches a restore that loses the file, its sort, or its filter, and one that stores rows. The
  /// saved pane loads again at launch with the filter and the descending sort applied. After a quit
  /// the layout holds the path and the filter and none of the file's cells.
  func testARestoredViewerShowsTheFileWithItsSortAndFilterAndStoresNoRows() throws {
    let file = try makeCSV("name,amount\nax,3\nbx,1\ncy,2\ndx,5\n")

    try plantViewer(
      path: file.path,
      extra:
        #","filter":"x","sort":{"column":{"segments":["amount"],"occurrence":0},"ascending":false}"#
    )

    let app = launchApp(
      environment: quitSavesOnly, arguments: closeWindowsOnQuit, settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "3 of 4 rows" })

    let first = window.tables["data-viewer-table"].cells.element(boundBy: 0)
    XCTAssertTrue(first.staticTexts["dx"].appears(timeout: 5), "the sort did not apply")

    keepLightAndDark(window, check: "uterm-009-m1-table-look", in: app)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    // The layout encoder writes "/" as "\/", which is valid JSON for the same string.
    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8
    ).replacingOccurrences(of: "\\/", with: "/")

    XCTAssertTrue(written.contains(file.path), "the path was not saved: \(written)")
    XCTAssertTrue(written.contains(#""filter":"x""#))

    // A bookmark is base64 that carries the file's inode, so it can spell a short value by chance.
    let saved = written.replacingOccurrences(
      of: #""bookmark":"[^"]*""#, with: "", options: .regularExpression)

    XCTAssertFalse(saved.contains("dx"), "rows were saved in the layout: \(saved)")
  }

  /// Catches a nested JSON cell that does not open. A double click on an array cell opens its
  /// values as a table in a popover over the pane, and the table shows the array's own rows.
  func testADoubleClickOnANestedCellOpensItAsATable() throws {
    let file = try makeCSV(
      #"[{"name":"first","tags":[{"t":"alpha"},{"t":"beta"}]}]"#, name: "items.json")

    try plantViewer(path: file.path)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    let table = window.tables["data-viewer-table"]

    XCTAssertTrue(table.appears(timeout: 20), "no table")

    let nestedCell = table.staticTexts.matching(
      NSPredicate(format: "value BEGINSWITH %@", "\u{25B8} ")
    ).firstMatch

    XCTAssertTrue(nestedCell.appears(timeout: 10), "no nested cell")
    nestedCell.doubleClick()

    let nested = app.descendants(matching: .any)["data-viewer-table-nested"]

    XCTAssertTrue(nested.appears(timeout: 10), "the nested table never opened")
    XCTAssertTrue(nested.staticTexts["alpha"].appears(timeout: 5), "no nested row")
    XCTAssertTrue(nested.staticTexts["beta"].exists, "no second nested row")

    let check = "uterm-009-m2-nested-cell-popover"

    // The popover reaches past the window's edge, so the screenshot takes both.
    settleForScreenshot()
    try keepForReview(window, withPopoverAround: nested, margin: 48, check: check, name: "light")

    // Settings takes the key window, which may close the popover, so the cell opens again in Dark.
    chooseAppearance("Dark", in: app)

    if !nested.exists {
      nestedCell.doubleClick()
    }

    XCTAssertTrue(nested.staticTexts["beta"].appears(timeout: 10), "no nested table in Dark")
    settleForScreenshot()
    try keepForReview(window, withPopoverAround: nested, margin: 48, check: check, name: "dark")
  }

  /// Catches a long text cell that cannot be read past the column's edge. A double click opens the
  /// whole value in a popover with a Copy button. The test does not press Copy, since that writes
  /// to the system clipboard. The package tests prove Copy on a private pasteboard.
  func testADoubleClickOnALongTextCellShowsItsWholeValue() throws {
    let long = String(repeating: "lorem ipsum ", count: 40) + "THE END"
    let file = try makeCSV("id,note\n7,\(long)\n", name: "notes.csv")

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)
    let table = window.tables["data-viewer-table"]

    XCTAssertTrue(table.appears(timeout: 20), "no table")

    let cell = table.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "lorem"))
      .firstMatch

    XCTAssertTrue(cell.appears(timeout: 10), "no long cell")
    cell.doubleClick()

    let text = app.descendants(matching: .any)["data-viewer-value-text"]

    XCTAssertTrue(text.appears(timeout: 10), "the value popover never opened")
    let whole = waitFor(text, timeout: 5) { $0.hasSuffix("THE END") }
    let seen = (text.value as? String) ?? "no string value"

    XCTAssertTrue(
      whole,
      "the popover cut the value: it shows \(seen.count) of \(long.count) characters ending in "
        + "\"\(seen.suffix(12))\", text frame \(text.frame), window \(window.frame), "
        + "popover exists \(app.popovers.firstMatch.exists)")
    XCTAssertTrue(app.buttons["data-viewer-value-copy"].exists, "no Copy button")
  }

  /// Catches a wide table with no quick way to its far edge. A file of 200 keys shows the column
  /// arrows, and the last-column arrow brings the last column's cell into view. Cells exist only
  /// near the visible columns, so that cell is missing until the table scrolls. Five rows show no
  /// row arrows.
  ///
  /// The table stays well under the 1,000-column cap. Every query walks the window's accessibility
  /// tree, and a thousand column headers made each one take up to 20 s on a CI runner.
  func testTheColumnArrowsReachTheFarEdgeOfAWideTable() throws {
    let rows = (0..<5).map { row in
      "{" + (0..<200).map { #""key\#($0)":"v\#(row)-\#($0)""# }.joined(separator: ",") + "}"
    }
    let file = try makeCSV("[" + rows.joined(separator: ",") + "]", name: "wide.json")

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)
    let table = window.tables["data-viewer-table"]

    XCTAssertTrue(table.appears(timeout: 20), "no table")

    let last = window.buttons["data-viewer-jump-last-column"]
    XCTAssertTrue(last.appears(timeout: 10), "no last-column arrow")
    XCTAssertTrue(window.buttons["data-viewer-jump-first-column"].exists, "no first-column arrow")
    XCTAssertFalse(window.buttons["data-viewer-jump-last-row"].exists, "row arrows on five rows")

    last.click()

    let farEdge = table.staticTexts.matching(NSPredicate(format: "value == %@", "v0-199"))
      .firstMatch
    XCTAssertTrue(farEdge.appears(timeout: 5), "the far edge did not come into view")
  }

  /// Catches a missing file that shows an empty table or crashes the restore. The pane says the
  /// file is missing.
  func testARestoredViewerWhoseFileIsGoneSaysSo() throws {
    try plantViewer(path: "/private/tmp/uniterm-no-such-file-\(UUID().uuidString).csv")

    let app = launchApp()
    let window = mainWindow(in: app)
    let message = window.descendants(matching: .any).matching(identifier: "data-viewer-message")
      .firstMatch

    XCTAssertTrue(message.appears(timeout: 20), "no message")
    XCTAssertTrue(
      waitFor(message, timeout: 5) { $0.contains("missing") }, "the message does not say missing")
  }

  // MARK: Workbooks

  /// A workbook with two sheets of text cells, written as a ZIP archive of stored entries. Sales
  /// has two data rows and Costs has one.
  ///
  /// The ZIP writer here is a copy. This target cannot import the package, so it cannot use the
  /// shared writer, `ZipFixture` in the package's `TableTestSupport` test-support target. Keep the
  /// two in step.
  private func makeWorkbook(name: String = "book.xlsx") throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-data-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    func sheet(_ rows: [[String]]) -> String {
      let body = rows.map { cells in
        "<row>" + cells.map { "<c t=\"inlineStr\"><is><t>\($0)</t></is></c>" }.joined() + "</row>"
      }.joined()

      return "<worksheet><sheetData>\(body)</sheetData></worksheet>"
    }

    let parts: [(String, String)] = [
      (
        "_rels/.rels",
        "<Relationships><Relationship Id=\"r\" Type=\"x/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
      ),
      (
        "xl/workbook.xml",
        "<workbook xmlns:r=\"x\"><sheets><sheet name=\"Sales\" r:id=\"r1\"/><sheet name=\"Costs\" r:id=\"r2\"/></sheets></workbook>"
      ),
      (
        "xl/_rels/workbook.xml.rels",
        "<Relationships><Relationship Id=\"r1\" Type=\"x/worksheet\" Target=\"s1.xml\"/><Relationship Id=\"r2\" Type=\"x/worksheet\" Target=\"s2.xml\"/></Relationships>"
      ),
      ("xl/s1.xml", sheet([["region", "amount"], ["east", "3"], ["west", "5"]])),
      ("xl/s2.xml", sheet([["item", "cost"], ["rent", "9"]])),
    ]

    func le(_ value: Int, _ width: Int) -> [UInt8] {
      (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    func crc(_ bytes: [UInt8]) -> Int {
      var value: UInt32 = 0xFFFF_FFFF

      for byte in bytes {
        value ^= UInt32(byte)

        for _ in 0..<8 {
          value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
      }

      return Int(value ^ 0xFFFF_FFFF)
    }

    var archive: [UInt8] = []
    var directory: [UInt8] = []

    for (path, text) in parts {
      let body = Array(text.utf8)
      let name = Array(path.utf8)
      let offset = archive.count

      archive += le(0x0403_4B50, 4) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(crc(body), 4)
      archive += le(body.count, 4) + le(body.count, 4) + le(name.count, 2) + le(0, 2) + name + body

      directory += le(0x0201_4B50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4)
      directory += le(crc(body), 4) + le(body.count, 4) + le(body.count, 4) + le(name.count, 2)
      directory += le(0, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(offset, 4) + name
    }

    let directoryStart = archive.count

    archive += directory
    archive += le(0x0605_4B50, 4) + le(0, 2) + le(0, 2) + le(parts.count, 2) + le(parts.count, 2)
    archive += le(directory.count, 4) + le(directoryStart, 4) + le(0, 2)

    let file = folder.appendingPathComponent(name)
    try Data(archive).write(to: file)
    return file
  }

  /// Catches Cmd-O routing an `.xlsx` file anywhere but the data viewer, a workbook that shows no
  /// sheet picker, and a picker that does not switch the table. The first sheet has two rows, and
  /// choosing Costs shows its one row.
  func testCommandOOpensAWorkbookAndTheSheetPickerSwitchesSheets() throws {
    let file = try makeWorkbook()
    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    choose(file, in: app, window: window)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 15), "no table")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "2 rows" })

    let picker = window.popUpButtons["data-viewer-sheets"]
    XCTAssertTrue(picker.appears(timeout: 5), "no sheet picker")

    picker.click()
    window.menuItems["Costs"].click()

    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "1 rows" })
    XCTAssertTrue(
      window.tables["data-viewer-table"].staticTexts["rent"].appears(timeout: 5),
      "the second sheet's row is not shown")

    keepLightAndDark(window, check: "uterm-009-m4-sheet-picker", in: app)
  }

  /// Keeps the window in Light, then in Dark, under a review id. The test must have launched in
  /// Light. It leaves the app in Dark, so it comes last in a test, or before steps that read no
  /// color.
  private func keepLightAndDark(_ window: XCUIElement, check: String, in app: XCUIApplication) {
    settleForScreenshot()
    keepForReview(window, check: check, name: "light")

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: check, name: "dark")
  }

  /// Catches a relaunch that shows the first sheet again. The saved pane stores the sheet name and
  /// loads that sheet.
  func testTheSelectedSheetComesBackAfterARelaunch() throws {
    let file = try makeWorkbook()

    try plantViewer(path: file.path, extra: #","sheet":"Costs""#)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    XCTAssertTrue(waitFor(countText(in: window), timeout: 10) { $0 == "1 rows" })
    XCTAssertTrue(
      window.tables["data-viewer-table"].staticTexts["rent"].appears(timeout: 5),
      "the stored sheet did not load")
    XCTAssertTrue(
      waitFor(window.popUpButtons["data-viewer-sheets"], timeout: 5) { $0 == "Costs" },
      "the picker does not show the stored sheet")
  }

  // MARK: Find

  private func findCount(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["data-viewer-find-count"]
  }

  private func openFindFile() throws -> (XCUIApplication, XCUIElement) {
    let file = try makeCSV("name,city\nann,rome\nbob,romeo\ncy,oslo\n")

    try plantViewer(path: file.path)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    return (app, window)
  }

  /// Catches a Find submenu that is missing from Edit, or whose items are live with no file to
  /// search. An empty data viewer has Edit > Find, and its items are disabled.
  func testEditFindExistsAndIsDisabledWithNoFile() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    app.typeKey("3", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    // A viewer the user picks for a new pane asks for its file at once, and a cancel leaves the
    // empty pane with its Open button.
    XCTAssertNotNil(answerOpenPanel(choosing: []), "the new pane showed no open panel")

    XCTAssertTrue(window.buttons["data-viewer-open"].appears(timeout: 10))

    let bar = app.menuBars
    bar.menuBarItems["Edit"].click()

    // A menu item with no frame fails the click with a bare "point.x != INFINITY". Waiting for a
    // frame first turns that into a failure that says who held the screen.
    let find = bar.menuItems["Find"]
    XCTAssertTrue(waitUntilHittable(find), "no Edit > Find on screen. \(focusReport(app))")
    find.click()

    for title in ["Find\u{2026}", "Find Next", "Find Previous", "Focus Filter"] {
      let item = bar.menuItems[title]
      XCTAssertTrue(item.appears(timeout: 5), "no \(title) item")
      XCTAssertFalse(item.isEnabled, "\(title) is on with no file")
    }

    app.typeKey(.escape, modifierFlags: [])
    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches a Cmd-F that does not open the find bar, a query that matches nothing, and Cmd-G and
  /// Cmd-Shift-G that do not step. The count line is the match the highlight stands on. It reads
  /// "1 of 2" for the first match, "2 of 2" after Cmd-G, and "1 of 2" again after Cmd-Shift-G. The
  /// cell colors need a screenshot, which this suite does not take.
  func testCommandFHighlightsMatchesAndCommandGStepsBetweenThem() throws {
    let (app, window) = try openFindFile()

    app.typeKey("f", modifierFlags: .command)

    let field = window.searchFields["data-viewer-find"]
    XCTAssertTrue(field.appears(timeout: 5), "Cmd-F did not open the find bar")

    app.typeText("rom")

    let count = findCount(in: window)
    XCTAssertTrue(waitFor(count, timeout: 10) { $0 == "1 of 2 matches" })

    app.typeKey("g", modifierFlags: .command)
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "2 of 2 matches" })

    app.typeKey("g", modifierFlags: [.command, .shift])
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "1 of 2 matches" })
  }

  /// Catches Find keys that a focused filter field swallows. With the keyboard in the filter field,
  /// Cmd-G still steps, and Cmd-F still moves the keyboard to the find bar, so the next typing
  /// lands there and the filter keeps its text.
  func testFindWorksWhileTheFilterFieldHasFocus() throws {
    let (app, window) = try openFindFile()

    app.typeKey("f", modifierFlags: .command)
    app.typeText("rom")

    let count = findCount(in: window)
    XCTAssertTrue(waitFor(count, timeout: 10) { $0 == "1 of 2 matches" })

    let filter = window.searchFields["data-viewer-filter"]
    filter.click()
    app.typeText("o")

    app.typeKey("g", modifierFlags: .command)
    XCTAssertTrue(waitFor(count, timeout: 5) { $0.hasPrefix("2 of 2 matches") })
    XCTAssertEqual(filter.value as? String, "o", "Cmd-G changed the filter text")

    app.typeKey("f", modifierFlags: .command)
    app.typeText("oslo")

    XCTAssertTrue(waitFor(count, timeout: 5) { $0.hasPrefix("1 of 1 matches") })
    XCTAssertEqual(filter.value as? String, "o", "typing after Cmd-F went to the filter")
  }

  /// Catches a filter and a find that look and act alike. The filter row carries its caption and
  /// counts the rows it keeps. The find strip carries its own caption, and its arrow buttons step
  /// and its Done button closes it. The colors need a screenshot, which this suite does not take.
  func testTheFilterAndFindStripCarryTheirOwnControls() throws {
    let (app, window) = try openFindFile()

    XCTAssertTrue(window.staticTexts["data-viewer-filter-caption"].exists, "no FILTER caption")

    window.searchFields["data-viewer-filter"].click()
    app.typeText("rom")

    let rows = window.descendants(matching: .any)["data-viewer-filter-count"]
    XCTAssertTrue(waitFor(rows, timeout: 10) { $0 == "2 of 3 rows" }, "no row count in the filter")

    app.typeKey("f", modifierFlags: .command)
    app.typeText("rom")

    // The filter still hides a row, so each count goes on to say which rows it covers.
    let count = findCount(in: window)
    XCTAssertTrue(waitFor(count, timeout: 10) { $0.hasPrefix("1 of 2 matches") })
    XCTAssertTrue(window.staticTexts["data-viewer-find-caption"].exists, "no FIND caption")

    keepLightAndDark(window, check: "uterm-009-m3-filter-and-find-tints", in: app)

    window.buttons["data-viewer-find-next"].click()
    XCTAssertTrue(waitFor(count, timeout: 5) { $0.hasPrefix("2 of 2 matches") })

    window.buttons["data-viewer-find-previous"].click()
    XCTAssertTrue(waitFor(count, timeout: 5) { $0.hasPrefix("1 of 2 matches") })

    window.buttons["data-viewer-find-done"].click()
    XCTAssertTrue(waitUntilGone(window.searchFields["data-viewer-find"]), "Done left the strip up")
  }
}
