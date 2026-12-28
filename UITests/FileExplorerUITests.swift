import XCTest

/// A File Explorer pane in the launched app.
///
/// What only the real app shows: the launcher's File Explorer row, the pane taking the directory of
/// the shell it was split from, the listing's rows as the accessibility tree has them, a shell split
/// from it starting there, a relaunch bringing the folder back, a browse by the keys, the menu,
/// the path bar, and the tab bar, a drag of rows to another pane, and a refused drag's popover. The
/// package tests prove the states of the folder, what each row holds, what each pick opens, what
/// each tab keeps, and the read-scope rules.
@MainActor
final class FileExplorerUITests: UnitermUITestCase {
  private static let look = "file-explorer-path-bar-and-message"
  private static let tabsLook = "file-explorer-tab-bar"

  private func makeFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-explorer-\(UUID().uuidString.prefix(8))", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  /// Catches an explorer the launcher cannot open, one that ignores the directory it was opened
  /// from, rows whose name, kind, time, or size VoiceOver cannot reach or that come in the wrong
  /// order, a terminal split from it that starts elsewhere, and a relaunch that loses its folder.
  func testAnExplorerFollowsTheShellGivesItsFolderOnAndKeepsItOverARelaunch() throws {
    let folder = try makeFolder()
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("zoo"), withIntermediateDirectories: false)

    for (name, bytes) in [("file10", 5_000), ("file2", 2_000), (".hidden", 0)] {
      try Data(count: bytes).write(to: folder.appendingPathComponent(name))
    }

    // A day long past shows as a date, whenever the test runs.
    let day = try XCTUnwrap(
      Calendar.current.date(from: DateComponents(year: 2020, month: 3, day: 4, hour: 12)))

    for name in ["zoo", "file10", "file2", ".hidden"] {
      try FileManager.default.setAttributes(
        [.modificationDate: day], ofItemAtPath: folder.appendingPathComponent(name).path)
    }

    let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
    let app = launchApp(arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)
    let directory = window.descendants(matching: .any).matching(identifier: "status-applet-0")
      .firstMatch

    app.typeText("cd '\(folder.path)'\n")
    XCTAssertTrue(
      waitFor(directory, timeout: 15) { $0 == folder.lastPathComponent },
      "the status bar never showed the folder. The terminal shows \(terminal.value ?? "nothing")")

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "Cmd-D showed no launcher")

    app.typeText("file")
    app.typeKey(.return, modifierFlags: [])

    let explorer = window.groups["pane-2"].descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 10), "no File Explorer pane opened")
    XCTAssertTrue(
      waitFor(explorer, timeout: 10) { $0 == folder.path },
      "the explorer holds \(explorer.value ?? "nothing")")

    let status = explorer.staticTexts["file-explorer-status"]
    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0 == "4 items in \(folder.lastPathComponent)" },
      "the status line reads \(status.value ?? "nothing")")

    let rows = explorer.tables["file-explorer-table"].tableRows.allElementsBoundByIndex
    let read = rows.map { row in
      let texts = row.cells.allElementsBoundByIndex.map { cell in
        cell.staticTexts.allElementsBoundByIndex.compactMap { $0.value as? String }.joined()
      }

      return [row.images.firstMatch.label] + texts
    }
    XCTAssertEqual(
      read,
      [
        ["folder", "zoo", "2020-03-04", ""],
        ["file", ".hidden", "2020-03-04", "Zero KB"],
        ["file", "file2", "2020-03-04", "2 KB"],
        ["file", "file10", "2020-03-04", "5 KB"],
      ])

    keepElementScreenshot(window, named: "file-explorer-listing")

    openPane(in: app, keys: "d", modifiers: .command)
    app.typeKey(.return, modifierFlags: [])

    let focused = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND value == 'focused'")
    ).firstMatch
    let beside = focused.textViews["terminal"]
    XCTAssertTrue(beside.appears(timeout: 20), "no terminal opened beside the explorer")
    XCTAssertTrue(
      waitFor(directory, timeout: 30) { $0 == folder.lastPathComponent },
      "the terminal beside the explorer did not start in its folder")

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(
      app.wait(for: .notRunning, timeout: 15),
      "the app did not quit. It shows \(window.sheets.count) sheets")

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    let restored = mainWindow(in: relaunched).descendants(matching: .any)["file-explorer-view"]

    XCTAssertTrue(restored.appears(timeout: 20), "the relaunch shows no File Explorer pane")
    XCTAssertTrue(
      waitFor(restored, timeout: 10) { $0 == folder.path },
      "the relaunch lost the folder. The pane holds \(restored.value ?? "nothing")")

    keepElementScreenshot(mainWindow(in: relaunched), named: "file-explorer-relaunched")
  }

  /// Catches type-select, Return, Cmd-Up, or a double-click that never reaches the table, a Back
  /// missing from the File Explorer menu, a path bar or a message button that cannot be clicked, a
  /// picked row lost on the way back, and a file that opens in no pane. It keeps the path bar, wide
  /// and narrow, and the message in Light and Dark, for a person to judge.
  func testAnExplorerMovesBetweenFoldersByKeysMenuAndPathBarAndOpensAFile() throws {
    let folder = try makeFolder()
    let alpha = folder.appendingPathComponent("alpha-reports-for-the-year", isDirectory: true)
    let locked = folder.appendingPathComponent("locked", isDirectory: true)

    for made in [alpha, locked] {
      try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
    }

    try Data("region,amount\neast,3\n".utf8).write(to: alpha.appendingPathComponent("sales.csv"))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    addTeardownBlock {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},
      "highWaterMark":1,"tree":{"kind":"pane","id":1,"applet":{"type":"file-explorer",
      "version":1,"payload":{"tabs":[{"folder":"\(folder.path)"}],"selected":0}}}}]}
      """)

    let app = launchApp(
      arguments: ["-NSQuitAlwaysKeepsWindows", "NO"], settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let status = explorer.staticTexts["file-explorer-status"]
    let current = explorer.staticTexts["file-explorer-current-folder"]
    let table = explorer.tables["file-explorer-table"]

    func row(_ name: String) -> XCUIElement {
      table.tableRows.containing(NSPredicate(format: "value == %@", name)).firstMatch
    }

    // A row itself is not hittable, so a double-click goes to its name.
    func doubleClick(_ name: String) {
      row(name).staticTexts[name].doubleClick()
    }

    func assertShows(_ shown: URL, _ step: String) {
      XCTAssertTrue(
        waitFor(explorer, timeout: 10) { $0 == shown.path },
        "\(step): the explorer holds \(explorer.value ?? "nothing")")
    }

    func assertPicked(_ name: String, _ step: String) {
      XCTAssertTrue(row(name).appears(timeout: 10), "\(step): no row \(name)")
      XCTAssertTrue(row(name).isSelected, "\(step): \(name) is not picked")
    }

    XCTAssertTrue(waitFor(status, timeout: 10) { $0.hasPrefix("2 items") })
    // The click lands below the last row, and must leave the keyboard on the listing.
    explorer.click()

    app.typeText("al")
    assertPicked(alpha.lastPathComponent, "type-select")
    app.typeKey(.return, modifierFlags: [])
    assertShows(alpha, "Return")
    XCTAssertTrue(waitFor(current, timeout: 5) { $0 == alpha.lastPathComponent })

    app.menuBars.menuBarItems["File Explorer"].click()
    app.menuBars.menuBarItems["File Explorer"].menuItems["Back"].click()
    assertShows(folder, "Back in the menu")
    assertPicked(alpha.lastPathComponent, "Back")

    app.typeKey(.return, modifierFlags: [])
    assertShows(alpha, "Return after Back")
    app.typeKey(.upArrow, modifierFlags: .command)
    assertShows(folder, "Cmd-Up")
    assertPicked(alpha.lastPathComponent, "Cmd-Up")

    doubleClick(alpha.lastPathComponent)
    assertShows(alpha, "a double-click")

    let crumbs = explorer.buttons.matching(identifier: "file-explorer-crumb")
    let last = crumbs.element(boundBy: crumbs.count - 1)
    XCTAssertTrue(waitUntilHittable(last), "no crumb of the enclosing folder")
    keepForReview(window, check: Self.look, name: "light-path-bar-wide")
    last.click()
    assertShows(folder, "a breadcrumb")

    doubleClick("locked")
    assertShows(locked, "the unreadable folder")
    let message = explorer.staticTexts["file-explorer-message"]
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.hasSuffix("could not be read: Permission denied.") },
      "the message reads \(message.value ?? "nothing")")
    settleForScreenshot()
    keepForReview(window, check: Self.look, name: "light-message")

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.look, name: "dark-message")

    explorer.buttons["file-explorer-message-enclosing-button"].click()
    assertShows(folder, "the message's Enclosing Folder")
    assertPicked("locked", "the message's Enclosing Folder")

    doubleClick(alpha.lastPathComponent)
    assertShows(alpha, "into the folder of the file")
    XCTAssertTrue(row("sales.csv").appears(timeout: 10))
    doubleClick("sales.csv")

    XCTAssertTrue(
      window.descendants(matching: .any)["data-viewer"].appears(timeout: 20),
      "the file opened in no data viewer")

    // The data viewer opened beside the explorer, which is the narrow pane now.
    settleForScreenshot()
    keepForReview(window, check: Self.look, name: "dark-path-bar-split")

    resize(window, toWidth: 400)
    settleForScreenshot()
    keepForReview(window, check: Self.look, name: "dark-path-bar-narrow")
    XCTAssertTrue(explorer.buttons["file-explorer-more-folders"].appears(timeout: 5))
    XCTAssertTrue(current.isHittable, "the narrow bar lost the current folder")

    chooseAppearance("Light", in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.look, name: "light-path-bar-narrow")
  }

  /// Catches rows that cannot be dragged, a drag that carries another file or loses one of several
  /// picked, a drop that does something in a pane that takes no files, a listing left held after a
  /// drag, and a click that picks differently now that a row can be dragged. It drags only between
  /// panes of the app's own window, so it shows nothing of a drag to another app.
  func testRowsDragFromTheListingToAViewerAndNotToATerminal() throws {
    let folder = try makeFolder()
    let listed = folder.appendingPathComponent("listed", isDirectory: true)
    try FileManager.default.createDirectory(at: listed, withIntermediateDirectories: false)

    let first = folder.appendingPathComponent("first.csv")
    let made = [first] + ["a.csv", "b.csv", "c.csv"].map { listed.appendingPathComponent($0) }

    for file in made {
      try Data("region,amount\neast,3\n".utf8).write(to: file)
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":500},
      "highWaterMark":4,"focusedPane":1,"tree":{"kind":"split","id":4,"axis":"row","children":[
      {"weight":0.34,"node":{"kind":"pane","id":1,"applet":{"type":"file-explorer","version":1,
      "payload":{"tabs":[{"folder":"\(listed.path)"}],"selected":0}}}},
      {"weight":0.33,"node":{"kind":"pane","id":2,"applet":{"type":"data-viewer","version":1,
      "payload":{"startDirectory":"\(folder.path)","path":"\(first.path)"}}}},
      {"weight":0.33,"node":{"kind":"pane","id":3,"applet":{"type":"terminal","version":1,
      "payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}}}]}}]}
      """)

    let app = launchApp(arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let table = explorer.tables["file-explorer-table"]
    let viewer = window.groups["pane-2"]
    let terminal = waitForTerminal(in: app)

    func row(_ name: String) -> XCUIElement {
      table.tableRows.containing(NSPredicate(format: "value == %@", name)).firstMatch
    }

    func name(_ name: String) -> XCUIElement { row(name).staticTexts[name] }

    // By coordinate, since a drag from one element to another released away from the target's middle.
    func drag(_ dragged: String, onto target: XCUIElement) {
      let middle = CGVector(dx: 0.5, dy: 0.5)

      name(dragged).coordinate(withNormalizedOffset: middle)
        .click(forDuration: 0.2, thenDragTo: target.coordinate(withNormalizedOffset: middle))
    }

    func assertPicked(_ names: [String], _ step: String) {
      for file in ["a.csv", "b.csv", "c.csv"] {
        XCTAssertTrue(
          pollUntil(timeout: 5) { row(file).isSelected == names.contains(file) },
          "\(step): \(file)")
      }
    }

    func assertViewerTabs(_ titles: [String], _ step: String) {
      for (index, title) in titles.enumerated() {
        let tab = viewer.descendants(matching: .any)["tab-\(index)"]
        XCTAssertTrue(tab.appears(timeout: 20), "\(step): the viewer has no tab \(index)")
        XCTAssertEqual(tab.label, title, "\(step): tab \(index)")
      }

      XCTAssertFalse(
        viewer.descendants(matching: .any)["tab-\(titles.count)"].exists, "\(step): too many tabs")
    }

    XCTAssertTrue(name("c.csv").appears(timeout: 10), "no listing")

    name("a.csv").click()
    XCUIElement.perform(withKeyModifiers: .shift) { name("c.csv").click() }
    assertPicked(["a.csv", "b.csv", "c.csv"], "a Shift-click")
    XCUIElement.perform(withKeyModifiers: .command) { name("b.csv").click() }
    assertPicked(["a.csv", "c.csv"], "a Command-click")
    name("c.csv").click()
    assertPicked(["c.csv"], "a click on one of the picked rows")

    drag("a.csv", onto: viewer)
    assertViewerTabs(["first.csv", "a.csv"], "a row that was not picked")
    assertPicked(["c.csv"], "a drag of a row that was not picked")

    name("b.csv").click()
    XCUIElement.perform(withKeyModifiers: .shift) { name("c.csv").click() }
    drag("c.csv", onto: viewer)
    assertViewerTabs(["first.csv", "a.csv", "b.csv", "c.csv"], "two picked rows")

    let message = window.staticTexts["status-message"]
    let shown = terminal.value as? String
    let said = message.exists ? message.value as? String : nil
    let panes = window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'"))
    XCTAssertEqual(panes.count, 3)

    drag("a.csv", onto: terminal)

    // The new file's row shows that the drag was over and the listing let its rows go.
    try Data().write(to: listed.appendingPathComponent("d.csv"))
    XCTAssertTrue(name("d.csv").appears(timeout: 10), "the listing stayed as it was at the drag")

    XCTAssertEqual(panes.count, 3, "the drop made a pane")
    XCTAssertEqual(window.sheets.count, 0, "the drop asked something")
    XCTAssertEqual(terminal.value as? String, shown, "the drop typed into the terminal")
    XCTAssertEqual(message.exists ? message.value as? String : nil, said, "the drop said something")
  }

  /// Catches a drag of many picked rows that ends the app. AppKit converts each dragged row's frame
  /// on several threads at once, and every view above the table is asked for its orientation there.
  /// It drops on a data viewer, whose new tabs are the only sign that says the drag started. A drag
  /// refused for any reason adds none.
  func testADragOfManyPickedRowsLeavesTheAppRunning() throws {
    let planted = try pickEveryRow(of: 500)
    let (table, viewer, status) = (planted.table, planted.viewer, planted.status)

    drag(planted.top, onto: viewer)

    XCTAssertTrue(
      viewer.descendants(matching: .any)["tab-1"].appears(timeout: 60),
      "the drag never started. The status line reads \(status.value ?? "nothing")")

    // The new file's row shows that the app still runs and that the listing let its rows go.
    try Data().write(to: planted.listed.appendingPathComponent("added"))
    XCTAssertTrue(
      table.staticTexts["added"].appears(timeout: 20),
      "the listing stayed as it was, or the app is gone: \(planted.app.state.rawValue)")
  }

  /// Catches a drag over the limit that starts, carries part of the pick, or says nothing, and a
  /// refused drag that changes the pick.
  func testADragOverTheLimitIsRefusedAndKeepsThePick() throws {
    let planted = try pickEveryRow(of: 501)
    let (table, viewer, status) = (planted.table, planted.viewer, planted.status)
    let refusal = "Nothing was dragged. A drag carries at most 500 items, and this one had 501"

    func row(_ name: String) -> XCUIElement {
      table.tableRows.containing(NSPredicate(format: "value == %@", name)).firstMatch
    }

    drag(planted.top, onto: viewer)

    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0 == refusal },
      "the status line reads \(status.value ?? "nothing")")
    XCTAssertTrue(row("file0").isSelected, "the refused drag changed the pick")
    XCTAssertTrue(row("file15").isSelected, "the refused drag changed the pick")
    XCTAssertFalse(
      viewer.descendants(matching: .any)["tab-1"].exists, "the drag carried part of the pick")
  }

  private func drag(_ row: XCUIElement, onto pane: XCUIElement) {
    let middle = CGVector(dx: 0.5, dy: 0.5)

    row.coordinate(withNormalizedOffset: middle)
      .click(forDuration: 0.2, thenDragTo: pane.coordinate(withNormalizedOffset: middle))
  }

  /// An explorer with every one of its `count` files picked, beside a data viewer with one tab.
  ///
  /// Each lookup of an element reads every row of the listing, which took 2 to 3 seconds on a slow
  /// runner. One drag and its checks took 52 seconds there, so a test does one drag, and may take
  /// two minutes.
  ///
  /// The app looks at the files before a drag starts, and waits half a second for them. This raises
  /// that wait, so a loaded machine refuses no drag a test expects to start.
  private func pickEveryRow(of count: Int) throws -> (
    app: XCUIApplication, listed: URL, table: XCUIElement, top: XCUIElement, viewer: XCUIElement,
    status: XCUIElement
  ) {
    executionTimeAllowance = 120

    let folder = try makeFolder()
    let listed = folder.appendingPathComponent("listed", isDirectory: true)
    try FileManager.default.createDirectory(at: listed, withIntermediateDirectories: false)

    let first = folder.appendingPathComponent("first.csv")
    try Data("region,amount\neast,3\n".utf8).write(to: first)

    for index in 0..<count {
      try Data().write(to: listed.appendingPathComponent("file\(index)"))
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":500},
      "highWaterMark":3,"focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":{"type":"file-explorer","version":1,
      "payload":{"tabs":[{"folder":"\(listed.path)"}],"selected":0}}}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":{"type":"data-viewer","version":1,
      "payload":{"startDirectory":"\(folder.path)","path":"\(first.path)"}}}}]}}]}
      """)

    let app = launchApp(
      environment: ["UNITERM_TEST_DRAG_PATIENCE": "30"],
      arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let table = explorer.tables["file-explorer-table"]
    let top = table.staticTexts["file0"]
    XCTAssertTrue(top.appears(timeout: 20), "no listing")

    top.click()
    app.typeKey("a", modifierFlags: .command)

    return (
      app, listed, table, top, window.groups["pane-2"],
      explorer.staticTexts["file-explorer-status"]
    )
  }

  /// Catches a drag that starts while the drive of its files does not answer, or that holds the app
  /// until it does, one refused with no reason, and a drag still refused once the helper that was
  /// stuck has been ended. The app's own lookup helper is stopped to stand in for the drive.
  func testADragWhoseHelperDoesNotAnswerIsRefusedAndTheNextOneStarts() throws {
    let folder = try makeFolder()
    let listed = folder.appendingPathComponent("listed", isDirectory: true)
    try FileManager.default.createDirectory(at: listed, withIntermediateDirectories: false)

    let first = folder.appendingPathComponent("first.csv")

    for file in [first, listed.appendingPathComponent("a.csv")] {
      try Data("region,amount\neast,3\n".utf8).write(to: file)
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":500},
      "highWaterMark":3,"focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":{"type":"file-explorer","version":1,
      "payload":{"tabs":[{"folder":"\(listed.path)"}],"selected":0}}}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":{"type":"data-viewer","version":1,
      "payload":{"startDirectory":"\(folder.path)","path":"\(first.path)"}}}}]}}]}
      """)

    // Long enough that a loaded machine does not refuse the drag that is expected to start.
    let app = launchApp(
      environment: ["UNITERM_TEST_DRAG_PATIENCE": "3"],
      arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let row = explorer.tables["file-explorer-table"].staticTexts["a.csv"]
    XCTAssertTrue(row.appears(timeout: 20), "no listing")

    let viewer = window.groups["pane-2"]
    let middle = CGVector(dx: 0.5, dy: 0.5)

    func dragToTheViewer() {
      row.coordinate(withNormalizedOffset: middle)
        .click(forDuration: 0.2, thenDragTo: viewer.coordinate(withNormalizedOffset: middle))
    }

    let helpers = lookupHelpersOfTheAppUnderTest()
    XCTAssertEqual(helpers.count, 1, "the app's lookup helpers")
    let helper = try XCTUnwrap(helpers.first)
    let started = try XCTUnwrap(startOfProcess(helper))

    // Registered before the helper is stopped, and signalling only the process that was stopped.
    addTeardownBlock { [self] in
      if startOfProcess(helper) == started { _ = kill(helper, SIGKILL) }
    }
    XCTAssertEqual(kill(helper, SIGSTOP), 0, "errno \(errno)")

    dragToTheViewer()

    let reason = app.staticTexts["file-explorer-drag-refusal-reason"]
    XCTAssertTrue(reason.appears(timeout: 20), "the drag was not refused")
    XCTAssertEqual(reason.value as? String, "listed has not answered in time.")
    XCTAssertFalse(app.buttons["file-explorer-drag-refusal-deselect"].exists)
    XCTAssertEqual(
      explorer.staticTexts["file-explorer-status"].value as? String,
      "Nothing was dragged, since listed has not answered in time")
    XCTAssertFalse(viewer.descendants(matching: .any)["tab-1"].exists, "the drag started")

    settleForScreenshot()
    try keepForReview(
      window, withPopoverAround: reason, margin: 60, check: "file-explorer-drag-refusal",
      name: "unanswered")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(reason, timeout: 5), "Escape left the popover")

    // Nobody waits on the stopped helper any more, so the app ends it and starts another for the
    // folder's watch.
    XCTAssertTrue(
      pollUntil(timeout: 30) {
        let helpers = lookupHelpersOfTheAppUnderTest()
        return !helpers.isEmpty && !helpers.contains(helper)
      },
      "the stopped helper was not replaced")

    dragToTheViewer()
    XCTAssertTrue(
      viewer.descendants(matching: .any)["tab-1"].appears(timeout: 20),
      "the next drag never started")
  }

  /// When a process that still runs was started, or nil when none has the number.
  private func startOfProcess(_ process: pid_t) -> Int? {
    var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
    var found = kinfo_proc()
    var length = MemoryLayout<kinfo_proc>.stride

    guard sysctl(&query, 4, &found, &length, nil, 0) == 0, length > 0 else { return nil }

    return found.kp_proc.p_starttime.tv_sec &* 1_000_000 + Int(found.kp_proc.p_starttime.tv_usec)
  }

  /// Catches a refused drag with no popover, or one that goes as the button is released, that
  /// Escape does not close, that loses the pick, or that leaves the keyboard off the listing. It is
  /// kept for a person to judge. The drag is one of too many files, the refusal a real disk allows.
  func testARefusedDragShowsAPopoverInTheDarkThemeThatEscapeCloses() throws {
    let refused = try refuseADragOfTooManyFiles(appearance: "Dark")
    let (app, table, reason) = (refused.app, refused.table, refused.reason)

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(reason, timeout: 5), "Escape left the popover")

    let second = table.tableRows.containing(NSPredicate(format: "value == %@", "file1")).firstMatch
    XCTAssertTrue(second.isSelected, "closing the popover changed the pick")

    // An arrow moves the pick only with the keyboard on the listing.
    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(pollUntil(timeout: 5) { !second.isSelected }, "the keyboard left the listing")
  }

  /// Catches a popover that becomes the key window, which leaves the menus with no pane to act on.
  /// Close is then dead. It is in the light theme, and kept for a person to judge too.
  func testARefusedDragShowsAPopoverInTheLightThemeThatLeavesCloseWorking() throws {
    let refused = try refuseADragOfTooManyFiles(appearance: "Light")

    refused.app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(
      refused.other.appears(timeout: 10), "Close did not close the tab while the popover showed")
    XCTAssertTrue(waitUntilGone(refused.reason, timeout: 5), "the popover outlived its tab")
  }

  /// An explorer with a second tab, whose first tab refused a drag of too many files and shows the
  /// popover that says so. `other` is the second tab's one row.
  private func refuseADragOfTooManyFiles(appearance: String) throws -> (
    app: XCUIApplication, table: XCUIElement, reason: XCUIElement, other: XCUIElement
  ) {
    let folder = try makeFolder()
    let second = try makeFolder()
    try Data().write(to: second.appendingPathComponent("other"))

    // One more than a drag carries.
    for index in 0...500 {
      try Data().write(to: folder.appendingPathComponent("file\(index)"))
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":500},
      "highWaterMark":1,"focusedPane":1,"tree":{"kind":"pane","id":1,"applet":{
      "type":"file-explorer","version":1,
      "payload":{"tabs":[{"folder":"\(folder.path)"},{"folder":"\(second.path)"}],
      "selected":0}}}}]}
      """)

    // Set at launch, since choosing it in Settings looks up elements beside the long listing.
    let app = launchApp(
      arguments: ["-NSQuitAlwaysKeepsWindows", "NO"],
      settings: ["appearance": appearance.lowercased()])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let table = explorer.tables["file-explorer-table"]
    let top = table.staticTexts["file0"]
    XCTAssertTrue(top.appears(timeout: 20), "no listing")
    top.click()
    app.typeKey("a", modifierFlags: .command)

    // Dropped within the listing, since the refusal comes as soon as the pointer moves.
    let start = top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 300, dy: 100)))

    let title = app.staticTexts["file-explorer-drag-refusal-title"]
    let reason = app.staticTexts["file-explorer-drag-refusal-reason"]
    XCTAssertTrue(reason.appears(timeout: 10), "no popover once the button was released")
    XCTAssertEqual(title.value as? String, "Nothing was dragged")
    XCTAssertEqual(
      reason.value as? String, "A drag carries at most 500 items, and this one had 501.")
    XCTAssertFalse(app.buttons["file-explorer-drag-refusal-deselect"].exists)

    settleForScreenshot()
    try keepForReview(
      window, withPopoverAround: reason, margin: 60, check: "file-explorer-drag-refusal",
      name: appearance.lowercased())

    return (app, table, reason, table.staticTexts["other"])
  }

  /// Catches a listing that does not follow its folder in the launched app: an entry added, written,
  /// renamed, or removed by another process, and the folder itself removed. Nothing clicks or types
  /// meanwhile, so only the folder's watch can show each change, never a focus.
  func testAnExplorersListingFollowsItsFolderWithNoClickOrKey() throws {
    let folder = try makeFolder()
    let watched = folder.appendingPathComponent("watched", isDirectory: true)
    try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: false)

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":500},
      "highWaterMark":1,"tree":{"kind":"pane","id":1,"applet":{"type":"file-explorer",
      "version":1,"payload":{"tabs":[{"folder":"\(watched.path)"}],"selected":0}}}}]}
      """)

    let app = launchApp(arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let explorer = mainWindow(in: app).descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let status = explorer.staticTexts["file-explorer-status"]
    let table = explorer.tables["file-explorer-table"]

    func assertStatus(_ line: String, _ step: String) {
      XCTAssertTrue(
        waitFor(status, timeout: 10) { $0 == line },
        "\(step): the status line reads \(status.value ?? "nothing")")
    }

    func cell(_ text: String) -> XCUIElement {
      table.staticTexts.matching(NSPredicate(format: "value == %@", text)).firstMatch
    }

    assertStatus("0 items in watched", "at launch")

    let first = watched.appendingPathComponent("first")
    try Data(count: 2_000).write(to: first)
    assertStatus("1 item in watched", "an added file")
    XCTAssertTrue(cell("2 KB").appears(timeout: 10), "no size of the added file")

    let handle = try FileHandle(forWritingTo: first)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(count: 3_000))
    try handle.close()
    XCTAssertTrue(cell("5 KB").appears(timeout: 10), "a write left the size as it was")

    let second = watched.appendingPathComponent("second")
    try FileManager.default.moveItem(at: first, to: second)
    XCTAssertTrue(cell("second").appears(timeout: 10), "a renamed file kept its name")
    XCTAssertTrue(waitUntilGone(cell("first")), "the old name stayed")

    try FileManager.default.removeItem(at: second)
    assertStatus("0 items in watched", "a removed file")

    try FileManager.default.removeItem(at: watched)
    let message = explorer.staticTexts["file-explorer-message"]
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("watched") },
      "the removed folder shows no message")
  }

  /// Catches a listing that stops following its folder once the helper that watched it is gone.
  /// Nothing clicks or types after the helper is ended.
  func testAnExplorersListingFollowsItsFolderAfterItsHelperDies() throws {
    let folder = try makeFolder()
    try plantExplorer(on: folder)

    let app = launchApp(arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let explorer = mainWindow(in: app).descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let status = explorer.staticTexts["file-explorer-status"]
    let name = folder.lastPathComponent

    func assertStatus(_ count: String, _ step: String) {
      XCTAssertTrue(
        waitFor(status, timeout: 20) { $0 == "\(count) in \(name)" },
        "\(step): the status line reads \(status.value ?? "nothing")")
    }

    assertStatus("0 items", "at launch")
    try Data().write(to: folder.appendingPathComponent("first"))
    assertStatus("1 item", "an added file")

    let helpers = lookupHelpersOfTheAppUnderTest()
    XCTAssertEqual(helpers.count, 1, "the app's lookup helpers")
    let helper = try XCTUnwrap(helpers.first)

    XCTAssertEqual(kill(helper, SIGKILL), 0, "errno \(errno)")
    try Data().write(to: folder.appendingPathComponent("second"))
    assertStatus("2 items", "a file added as the helper died")

    try Data().write(to: folder.appendingPathComponent("third"))
    assertStatus("3 items", "a file added under the new helper")
    XCTAssertFalse(lookupHelpersOfTheAppUnderTest().contains(helper))
  }

  /// The lookup helpers that are children of the app this run built. No other app's helper can
  /// match, so a test may signal these. The runner's sandbox lets it read the process table this
  /// way, and not by the path of each process.
  private func lookupHelpersOfTheAppUnderTest() -> [pid_t] {
    var products = Bundle(for: Self.self).bundleURL

    while products.pathComponents.count > 1, products.pathExtension != "app" {
      products.deleteLastPathComponent()
    }

    products.deleteLastPathComponent()

    let built = products.appendingPathComponent("uniterm.app").resolvingSymlinksInPath().path
    let apps = NSWorkspace.shared.runningApplications
      .filter { $0.bundleURL?.resolvingSymlinksInPath().path == built }
      .map(\.processIdentifier)

    var table: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
    var length = 0

    guard sysctl(&table, 3, nil, &length, nil, 0) == 0 else { return [] }

    let stride = MemoryLayout<kinfo_proc>.stride
    var processes = [kinfo_proc](repeating: kinfo_proc(), count: length / stride + 16)
    length = processes.count * stride

    guard sysctl(&table, 3, &processes, &length, nil, 0) == 0 else { return [] }

    return processes.prefix(length / stride).compactMap { process in
      var process = process
      let name = withUnsafeBytes(of: &process.kp_proc.p_comm) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }

      guard name == "LookupHelper", apps.contains(process.kp_eproc.e_ppid) else { return nil }

      return process.kp_proc.p_pid
    }
  }

  private func plantExplorer(on folder: URL) throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":500},
      "highWaterMark":1,"tree":{"kind":"pane","id":1,"applet":{"type":"file-explorer",
      "version":1,"payload":{"tabs":[{"folder":"\(folder.path)"}],"selected":0}}}}]}
      """)
  }

  /// Catches an app whose helper is missing from its bundle or cannot be reached, so a link never
  /// takes its kind, and one that does not exit while a helper it used still runs.
  func testALinkTakesItsKindFromALookupHelperAndTheAppStillQuits() throws {
    let folder = try makeFolder()
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("sub"), withIntermediateDirectories: false)
    try Data(count: 10).write(to: folder.appendingPathComponent("notes"))
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("zlink").path, withDestinationPath: "sub")
    try plantExplorer(on: folder)

    let app = launchApp(arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let explorer = mainWindow(in: app).descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")

    // The link moves up among the folders once it is known to lead to one.
    let rows = explorer.tables["file-explorer-table"].tableRows
    let second = rows.element(boundBy: 1)
    XCTAssertTrue(
      second.staticTexts.matching(NSPredicate(format: "value == %@", "zlink")).firstMatch
        .appears(timeout: 20), "the link never moved among the folders")
    XCTAssertEqual(second.images.firstMatch.label, "folder")

    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "the app did not quit")
  }

  /// Catches a pane that shows an empty folder, or home, when no lookup helper can start, and one
  /// that offers no way to try again. It keeps the message for a person to judge.
  func testAnExplorerWithNoHelperSaysSoAndOffersAnotherTry() throws {
    let folder = try makeFolder()
    try plantExplorer(on: folder)

    let app = launchApp(
      environment: ["UNITERM_LOOKUP_HELPER": folder.appendingPathComponent("none").path],
      arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")

    let message = explorer.staticTexts["file-explorer-message"]
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("could not start. Relaunch uniterm.") },
      "the message reads \(message.value ?? "nothing")")
    XCTAssertEqual(explorer.value as? String, folder.path, "the pane left its folder")

    let retry = explorer.buttons["file-explorer-message-retry-button"]
    XCTAssertTrue(retry.appears(timeout: 5), "no Try Again button")

    settleForScreenshot()
    keepForReview(window, check: "file-explorer-could-not-be-checked", name: "no-helper")

    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")
    retry.click()
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("could not start. Relaunch uniterm.") },
      "the message went away")

    let view = app.menuBars.menuBarItems["View"]
    view.click()
    let reload = view.menuItems["Reload Folder"]
    XCTAssertTrue(reload.appears(timeout: 5), "the View menu has no Reload Folder")
    XCTAssertTrue(reload.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches two folders of one name that read alike in the tab bar, a New Tab, Select Tab, tab
  /// menu, or Reopen Closed Tab that never reaches the explorer, picked folders that open in no
  /// tabs, and a relaunch that loses a tab or the selection. It keeps the tab bar, wide and narrow,
  /// in Light and Dark, for a person to judge.
  func testAnExplorersTabsOpenCloseReopenAndComeBackAfterARelaunch() throws {
    let folder = try makeFolder()
    let mine = folder.appendingPathComponent("uniterm/spec", isDirectory: true)
    let notes = folder.appendingPathComponent("notes/spec", isDirectory: true)

    for made in [
      mine.appendingPathComponent("adr"), mine.appendingPathComponent("bugs"), notes,
    ] {
      try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":500},
      "highWaterMark":1,"tree":{"kind":"pane","id":1,"applet":{"type":"file-explorer",
      "version":1,"payload":{"tabs":[{"folder":"\(mine.path)"},{"folder":"\(notes.path)"}],
      "selected":1}}}}]}
      """)

    let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
    let app = launchApp(arguments: closeWindowsOnQuit, settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    let explorer = window.descendants(matching: .any)["file-explorer-view"]

    func tab(_ index: Int) -> XCUIElement { window.descendants(matching: .any)["tab-\(index)"] }

    func assertTabs(_ titles: [String], selected: Int, _ step: String) {
      for (index, title) in titles.enumerated() {
        XCTAssertTrue(tab(index).appears(timeout: 10), "\(step): no tab \(index)")
        XCTAssertEqual(tab(index).label, title, "\(step): tab \(index)")
      }

      XCTAssertTrue(waitUntilGone(tab(titles.count)), "\(step): more than \(titles.count) tabs")
      XCTAssertTrue(
        waitFor(tab(selected), timeout: 5) { $0 == "selected" },
        "\(step): tab \(selected) is not selected")
    }

    func assertShows(_ shown: URL, _ step: String) {
      XCTAssertTrue(
        waitFor(explorer, timeout: 10) { $0 == shown.path },
        "\(step): the explorer holds \(explorer.value ?? "nothing")")
    }

    XCTAssertTrue(explorer.appears(timeout: 20), "no File Explorer pane")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")
    assertTabs(["uniterm/spec", "notes/spec"], selected: 1, "at launch")
    assertShows(notes, "at launch")
    explorer.click()

    app.typeKey("1", modifierFlags: .command)
    assertTabs(["uniterm/spec", "notes/spec"], selected: 0, "Cmd-1")
    assertShows(mine, "Cmd-1")

    app.typeKey("t", modifierFlags: .command)
    assertTabs(["uniterm/spec", "uniterm/spec", "notes/spec"], selected: 1, "Cmd-T")
    assertShows(mine, "Cmd-T")

    settleForScreenshot()
    keepForReview(window, check: Self.tabsLook, name: "light-wide")
    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.tabsLook, name: "dark-wide")

    resize(window, toWidth: 400)
    settleForScreenshot()
    keepForReview(window, check: Self.tabsLook, name: "dark-narrow")
    chooseAppearance("Light", in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.tabsLook, name: "light-narrow")

    tab(2).rightClick()
    let closeOthers = app.menuItems["Close Other Tabs"]
    XCTAssertTrue(closeOthers.appears(timeout: 5), "the tab's menu never opened")
    closeOthers.click()

    XCTAssertTrue(waitUntilGone(tab(0)), "the bar stayed with one tab")
    assertShows(notes, "Close Other Tabs")

    app.typeKey("t", modifierFlags: [.command, .shift])
    app.typeKey("t", modifierFlags: [.command, .shift])
    assertTabs(["uniterm/spec", "uniterm/spec", "notes/spec"], selected: 1, "Reopen twice")
    assertShows(mine, "Reopen twice")

    // Type-select picks the first folder, and Shift-Down adds the second.
    XCTAssertTrue(
      explorer.tables["file-explorer-table"].tableRows.firstMatch.appears(timeout: 10))
    app.typeText("ad")
    app.typeKey(.downArrow, modifierFlags: .shift)
    app.typeKey(.return, modifierFlags: [])

    let after = ["uniterm/spec", "uniterm/spec", "adr", "bugs", "notes/spec"]
    assertTabs(after, selected: 3, "two picked folders")
    assertShows(mine.appendingPathComponent("bugs"), "two picked folders")

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "the app did not quit")

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    let restored = mainWindow(in: relaunched)

    for (index, title) in after.enumerated() {
      let element = restored.descendants(matching: .any)["tab-\(index)"]
      XCTAssertTrue(element.appears(timeout: 20), "the relaunch lost tab \(index)")
      XCTAssertEqual(element.label, title, "after the relaunch, tab \(index)")
    }

    XCTAssertTrue(
      waitFor(restored.descendants(matching: .any)["tab-3"], timeout: 5) { $0 == "selected" },
      "the relaunch lost the selection")
    XCTAssertTrue(
      waitFor(restored.descendants(matching: .any)["file-explorer-view"], timeout: 10) {
        $0 == mine.appendingPathComponent("bugs").path
      }, "the relaunch lost the selected tab's folder")
  }
}
