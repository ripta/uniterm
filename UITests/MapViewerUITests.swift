import AppKit
import XCTest

/// Drives the map viewer in the launched app. Each test proves a contract that needs the real window
/// server: the launcher entry, the View menu's style commands, and a layout that keeps the style and
/// the region over a relaunch.
///
/// The map itself is MapKit's, and XCUITest sees little of it. The pane's status segment names the
/// style, and the map's accessibility value holds the style and the saved center.
@MainActor
final class MapViewerUITests: UnitermUITestCase {
  private let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
  private let quitSavesOnly = ["UNITERM_LAYOUT_DEBOUNCE": "3600"]

  private func plantMap(payload: String) throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"map-viewer","version":1,
      "payload":\(payload)}}}]}
      """)
  }

  private func map(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["map-viewer"]
  }

  private func styleText(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(identifier: "status-applet-0").firstMatch
  }

  private func chooseStyle(_ title: String, in app: XCUIApplication) {
    let view = app.menuBars.menuBarItems["View"]
    view.click()

    let item = view.menus.menuItems[title]
    XCTAssertTrue(item.appears(timeout: 5), "the View menu has no \(title)")
    item.click()
  }

  /// Catches a launcher without the map viewer, a pane that shows no map, and a style command that
  /// does not reach the pane. Cmd-D shows the launcher, Cmd-4 picks the map viewer, and each style
  /// in the View menu shows in the status bar and in the map's accessibility value. Cmd-2 and Cmd-3
  /// then reach the style commands, not the terminal's tab keys.
  func testLauncherOpensAMapAndTheViewMenuSwitchesItsStyle() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    app.typeKey("4", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(map(in: window).appears(timeout: 10), "no map pane")
    XCTAssertTrue(waitFor(styleText(in: window), timeout: 10) { $0 == "Standard" })

    chooseStyle("Satellite Map", in: app)
    XCTAssertTrue(waitFor(styleText(in: window), timeout: 10) { $0 == "Satellite" })
    XCTAssertTrue(waitFor(map(in: window), timeout: 5) { $0.hasPrefix("satellite") })

    chooseStyle("Hybrid Map", in: app)
    XCTAssertTrue(waitFor(styleText(in: window), timeout: 10) { $0 == "Hybrid" })

    chooseStyle("Standard Map", in: app)
    XCTAssertTrue(waitFor(styleText(in: window), timeout: 10) { $0 == "Standard" })

    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(styleText(in: window), timeout: 10) { $0 == "Satellite" },
      "Cmd-2 did not reach the map's style command")

    app.typeKey("3", modifierFlags: .command)
    XCTAssertTrue(waitFor(styleText(in: window), timeout: 10) { $0 == "Hybrid" })
  }

  /// Catches a click on the map that leaves the focus mark on another pane. A map opens beside a
  /// terminal, a click moves focus to the terminal, and a click on the map brings it back.
  func testClickingTheMapFocusesItsPane() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("4", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(map(in: window).appears(timeout: 10), "no map pane")

    let terminalPane = window.groups["pane-1"]
    let mapPane = window.groups["pane-2"]

    terminalPane.textViews["terminal"].click()
    XCTAssertTrue(waitFor(terminalPane, timeout: 10) { $0 == "focused" })
    XCTAssertTrue(waitFor(mapPane, timeout: 10) { $0 == "unfocused" })

    window.descendants(matching: .any)["map-viewer-map"].click()
    XCTAssertTrue(
      waitFor(mapPane, timeout: 10) { $0 == "focused" }, "a click on the map left it unfocused")
  }

  /// Catches a place field the launcher never shows, a Cmd-L that does not reach the map, and a
  /// search that Escape cannot close. Nothing is typed, so the search sends nothing, and the UI
  /// tests turn off place names.
  func testThePlaceFieldShowsInTheLauncherAndCmdLOpensItOverTheMap() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("4", modifierFlags: .command)

    let launcherField = launcher(in: window).textFields["place-search-field"]
    XCTAssertTrue(launcherField.appears(timeout: 5), "no place field in the launcher")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(map(in: window).appears(timeout: 10), "no map pane")

    app.typeKey("l", modifierFlags: .command)
    let search = map(in: window).descendants(matching: .any)["place-search"]
    XCTAssertTrue(search.appears(timeout: 5), "Cmd-L showed no place search")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(search), "Escape left the place search over the map")
  }

  /// Catches a restore that drops the stored style or region. A planted layout names the hybrid
  /// style and a region over San Francisco, and the pane shows both.
  func testAPlantedStyleAndRegionComeBack() throws {
    try plantMap(
      payload:
        #"{"style":"hybrid","region":{"center":{"latitude":37.5,"longitude":-122.25},"span":{"latitudeDelta":0.5,"longitudeDelta":0.75}}}"#
    )

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(map(in: window).appears(timeout: 20), "no map pane")
    XCTAssertTrue(waitFor(styleText(in: window), timeout: 10) { $0 == "Hybrid" })
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 5) { $0 == "hybrid 37.50,-122.25" },
      "the map does not hold the stored region")
  }

  /// Catches a style that is chosen but not saved, and a stored style that this build does not
  /// know showing anything but the standard map. A satellite choice survives a quit and a relaunch,
  /// and a planted unknown style shows the standard map.
  func testTheStyleSurvivesARelaunchAndAnUnknownStyleShowsStandard() throws {
    try plantMap(payload: #"{"style":"standard"}"#)

    let first = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let firstWindow = mainWindow(in: first)

    XCTAssertTrue(map(in: firstWindow).appears(timeout: 20), "no map pane")

    chooseStyle("Satellite Map", in: first)
    XCTAssertTrue(waitFor(styleText(in: firstWindow), timeout: 10) { $0 == "Satellite" })

    first.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(first.wait(for: .notRunning, timeout: 15))

    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8)

    XCTAssertTrue(written.contains(#""style":"satellite""#), "the style was not saved: \(written)")

    let second = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let secondWindow = mainWindow(in: second)

    XCTAssertTrue(map(in: secondWindow).appears(timeout: 20), "no map pane")
    XCTAssertTrue(waitFor(styleText(in: secondWindow), timeout: 10) { $0 == "Satellite" })

    second.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(second.wait(for: .notRunning, timeout: 15))

    try plantMap(payload: #"{"style":"terrain"}"#)

    let third = launchApp()
    let thirdWindow = mainWindow(in: third)

    XCTAssertTrue(map(in: thirdWindow).appears(timeout: 20), "no map pane")
    XCTAssertTrue(waitFor(styleText(in: thirdWindow), timeout: 10) { $0 == "Standard" })
  }

  // MARK: Tabs

  /// Catches a tab bar that shows nothing, one that is unreadable on a palette, and a restore that
  /// shows the wrong tab. The pane restores three map files, and the bar goes to the review in
  /// Light. The test checks each tab's title and that the selected tab's pins show. A person reads
  /// the capture for contrast and the selected tab's look.
  func testTheTabBarShowsThreeMapsInLight() throws {
    try checkTheTabBar(appearance: "light")
  }

  /// Catches the same regressions as `testTheTabBarShowsThreeMapsInLight`, with the capture in Dark.
  func testTheTabBarShowsThreeMapsInDark() throws {
    try checkTheTabBar(appearance: "dark")
  }

  private func checkTheTabBar(appearance: String) throws {
    let titles = [
      "harbor.geojson", "market.geojson", "a-much-longer-name-for-the-third-map.geojson",
    ]
    let files = try titles.map { try makeGeoJSON(name: $0) }
    let tabs = files.map {
      #"{"startDirectory":"\#($0.deletingLastPathComponent().path)","path":"\#($0.path)"}"#
    }.joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"map-viewer","version":2,
      "payload":{"tabs":[\(tabs)],"selected":1}}}}]}
      """)

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)

    XCTAssertTrue(map(in: window).appears(timeout: 20), "no map pane")
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 15) { $0.hasSuffix("pins=3") },
      "the selected tab's pins did not load")
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].appears(timeout: 5),
      "the tab bar shows no New Tab")

    for (index, title) in titles.enumerated() {
      let tab = window.descendants(matching: .any)["tab-\(index)"]

      XCTAssertTrue(tab.appears(timeout: 5), "tab \(index) is missing")
      XCTAssertEqual(tab.label, title, "tab \(index) shows the wrong title")
    }

    settleForScreenshot()
    keepForReview(window, check: "map-viewer-tab-bar", name: appearance)
  }

  // MARK: Pins from a file

  private func makeGeoJSON(name: String = "places.geojson") throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-map-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent(name)
    let text = """
      {"type":"FeatureCollection","features":[
      {"type":"Feature","properties":{"name":"Ferry Building"},
       "geometry":{"type":"Point","coordinates":[-122.3935,37.7955]}},
      {"type":"Feature","properties":{"name":"Pair","marker-color":"#d20f39"},
       "geometry":{"type":"MultiPoint","coordinates":[[-122.41,37.77],[-122.42,37.78]]}},
      {"type":"Feature","properties":{},
       "geometry":{"type":"LineString","coordinates":[[-122.4,37.7],[-122.5,37.8]]}}]}
      """
    try Data(text.utf8).write(to: file)
    return file
  }

  /// Catches Cmd-O routing a GeoJSON file anywhere but the map, and a map that shows no pins for
  /// it. The file opens in a new pane beside the terminal, with three pins and a segment that says
  /// so. The line in the file is skipped.
  func testCommandORoutesAGeoJSONFileToTheMapAndShowsItsPins() throws {
    let file = try makeGeoJSON()
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("o", modifierFlags: .command)
    choose(file, in: app, window: window)

    XCTAssertTrue(map(in: window).appears(timeout: 15), "no map pane")
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 15) { $0.hasSuffix("pins=3") }, "the pins did not load")
    XCTAssertTrue(window.textViews["terminal"].exists, "the terminal went away")
  }

  /// Catches a restore that loses the file's pins, and a clear that does not stick. A planted
  /// layout names the file, and its pins load at launch. File > Clear File Pins removes them and
  /// drops the path, so the next launch shows an empty map and the layout holds no path.
  func testARestoredFileLoadsAndClearingItSticksOverARelaunch() throws {
    let file = try makeGeoJSON()

    try plantMap(
      payload:
        #"{"startDirectory":"\#(file.deletingLastPathComponent().path)","path":"\#(file.path)"}"#)

    let first = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let firstWindow = mainWindow(in: first)

    XCTAssertTrue(map(in: firstWindow).appears(timeout: 20), "no map pane")
    XCTAssertTrue(
      waitFor(map(in: firstWindow), timeout: 15) { $0.hasSuffix("pins=3") },
      "the restored pins did not load")

    let fileMenu = first.menuBars.menuBarItems["File"]
    fileMenu.click()

    let clear = fileMenu.menus.menuItems["Clear File Pins"]
    XCTAssertTrue(clear.appears(timeout: 5), "the File menu has no Clear File Pins")
    clear.click()

    XCTAssertTrue(waitFor(map(in: firstWindow), timeout: 10) { !$0.contains("pins=") })

    first.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(first.wait(for: .notRunning, timeout: 15))

    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8)

    XCTAssertFalse(written.contains("places.geojson"), "the path stayed in the layout: \(written)")

    let second = launchApp()
    let secondWindow = mainWindow(in: second)

    XCTAssertTrue(map(in: secondWindow).appears(timeout: 20), "no map pane")
    XCTAssertTrue(waitFor(map(in: secondWindow), timeout: 5) { !$0.contains("pins=") })
  }

  /// Catches pin editing that never reaches the file, an undo that does not reach the map, and a
  /// close that drops unsaved pins without asking. A right-click adds a pin, Cmd-Z takes it back,
  /// a second add and Cmd-S write it beside the file's line, and Cmd-W on an edited map asks.
  func testRightClickAddsAPinThatUndoesAndSaves() throws {
    let file = try makeGeoJSON()
    try plantMap(
      payload:
        #"{"startDirectory":"\#(file.deletingLastPathComponent().path)","path":"\#(file.path)"}"#)

    let app = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    let mapView = window.descendants(matching: .any)["map-viewer-map"]

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=3") }, "the pins did not load")

    func addPin() {
      mapView.rightClick()
      let add = app.menuItems["Add Pin Here"]
      XCTAssertTrue(add.appears(timeout: 5), "no Add Pin Here in the context menu")
      add.click()
    }

    addPin()
    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })

    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=3") }, "Cmd-Z did not undo")

    addPin()
    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })

    app.typeKey("w", modifierFlags: .command)
    let question =
      app.dialogs["unsaved-confirmation"].exists
      ? app.dialogs["unsaved-confirmation"] : window.sheets.firstMatch
    XCTAssertTrue(question.appears(timeout: 5), "closing an edited map asked nothing")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 5))

    app.typeKey("s", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4") }, "Cmd-S left it edited")

    let written = try String(contentsOf: file, encoding: .utf8)
    XCTAssertTrue(written.contains("LineString"), written)
    XCTAssertTrue(written.contains("Ferry Building"), written)
  }

  /// Catches an Open in This Pane that replaces an edited map, or asks to discard its changes. The
  /// open adds a tab, asks nothing, and the edited tab keeps its pin and its edit.
  func testOpeningAFileOverAnEditedMapAddsATabAndAsksNothing() throws {
    let old = try makeGeoJSON(name: "a.geojson")
    let next = try makeGeoJSON(name: "b.geojson")

    try plantMap(
      payload:
        #"{"startDirectory":"\#(old.deletingLastPathComponent().path)","path":"\#(old.path)"}"#)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=3") }, "the pins did not load")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    window.descendants(matching: .any)["map-viewer-map"].rightClick()

    let add = app.menuItems["Add Pin Here"]
    XCTAssertTrue(add.appears(timeout: 5), "no Add Pin Here in the context menu")
    add.click()

    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })
    XCTAssertTrue(
      pollUntil(timeout: 5) { self.statusTexts(in: window).contains("Edited") },
      "the status bar never said Edited: \(statusTexts(in: window))")

    let fileMenu = app.menuBars.menuBarItems["File"]
    fileMenu.click()
    fileMenu.menus.menuItems["Open in This Pane\u{2026}"].click()
    choose(next, in: app, window: window)

    XCTAssertTrue(
      window.descendants(matching: .any)["tab-1"].appears(timeout: 10),
      "opening a file did not add a tab")
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 15) { $0.hasSuffix("pins=3") },
      "the new tab did not show its own pins")
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 2), "opening over an edited map asked")

    window.descendants(matching: .any)["tab-0"].click()

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") },
      "the edited tab lost its pin: \(map(in: window).value ?? "")")
  }

  /// Catches a quit that drops unsaved pins when nothing is running. A map with a pin added by
  /// right-click sits beside no terminal activity, and Cmd-Q must ask whether to save. Cancel
  /// leaves the app running with the edit intact.
  func testQuittingAnEditedMapAsksEvenWhenNothingRuns() throws {
    let file = try makeGeoJSON()
    try plantMap(
      payload:
        #"{"startDirectory":"\#(file.deletingLastPathComponent().path)","path":"\#(file.path)"}"#)

    let app = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    let mapView = window.descendants(matching: .any)["map-viewer-map"]

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=3") }, "the pins did not load")

    mapView.rightClick()
    let add = app.menuItems["Add Pin Here"]
    XCTAssertTrue(add.appears(timeout: 5), "no Add Pin Here in the context menu")
    add.click()
    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })

    app.typeKey("q", modifierFlags: .command)

    let question =
      app.dialogs["unsaved-confirmation"].exists
      ? app.dialogs["unsaved-confirmation"] : window.sheets.firstMatch
    XCTAssertTrue(question.appears(timeout: 5), "quitting an edited map asked nothing")
    XCTAssertTrue(app.staticTexts["Save changes before quitting?"].exists)
    XCTAssertEqual(app.state, .runningForeground, "the app quit past the question")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 5))
    XCTAssertEqual(app.state, .runningForeground, "Cancel did not keep the app running")
    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })
  }

  /// Catches a quit that drops pins a save is still writing, or asks about them as if the save
  /// were not running, and a Quit and Stop Saving that lets the write reach the file. The write is
  /// held open. Cmd-Q waits for it, Cancel keeps the app, and a second Cmd-Q stops the save and
  /// quits with the file as it was.
  ///
  /// It judges nothing about the sheet's look. A person reads that in the screenshot it keeps under
  /// the review id `uterm-083-m1-save-wait-sheet-look`.
  func testQuitWaitsForAHeldSaveAndCanStopIt() throws {
    let file = try makeGeoJSON()
    try plantMap(
      payload:
        #"{"startDirectory":"\#(file.deletingLastPathComponent().path)","path":"\#(file.path)"}"#)

    let release = file.deletingLastPathComponent().appendingPathComponent("release-write")
    let held = release.path + ".held"
    addTeardownBlock {
      try? FileManager.default.removeItem(at: release)
      try? FileManager.default.removeItem(atPath: held)
    }

    let original = try Data(contentsOf: file)
    var environment = quitSavesOnly
    environment["UNITERM_TEST_HOLD_MAP_WRITE"] = release.path

    let app = launchApp(environment: environment, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=3") }, "the pins did not load")

    window.descendants(matching: .any)["map-viewer-map"].rightClick()
    let addPin = app.menuItems["Add Pin Here"]
    XCTAssertTrue(addPin.appears(timeout: 5), "no Add Pin Here in the context menu")
    addPin.click()
    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })

    app.typeKey("s", modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) { FileManager.default.fileExists(atPath: held) },
      "the save never reached its write")

    app.typeKey("q", modifierFlags: .command)

    let waiting = app.staticTexts["Waiting for \u{201C}\(file.lastPathComponent)\u{201D} to save"]
    XCTAssertTrue(waiting.appears(timeout: 10), "quit did not wait for the save")

    window.sheets.firstMatch.buttons["Cancel"].click()
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 5))
    XCTAssertEqual(app.state, .runningForeground, "Cancel did not keep the app running")

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(waiting.appears(timeout: 10), "the second quit did not wait")

    keepForReview(window, check: "uterm-083-m1-save-wait-sheet-look", name: "quit-waits-for-a-save")

    window.sheets.firstMatch.buttons["Quit and Stop Saving"].click()

    XCTAssertTrue(app.wait(for: .notRunning, timeout: 30), "Quit and Stop Saving did not quit")
    XCTAssertEqual(try Data(contentsOf: file), original, "the stopped save reached the file")
  }

  /// Two maps in one pane, the first selected.
  private func plantTwoMaps(_ files: [URL]) throws {
    let tabs = files.map {
      #"{"startDirectory":"\#($0.deletingLastPathComponent().path)","path":"\#($0.path)"}"#
    }.joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"map-viewer","version":2,
      "payload":{"tabs":[\(tabs)],"selected":0}}}}]}
      """)
  }

  private func addPinByRightClick(in app: XCUIApplication, window: XCUIElement) {
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=3") }, "the pins did not load")

    window.descendants(matching: .any)["map-viewer-map"].rightClick()
    let add = app.menuItems["Add Pin Here"]
    XCTAssertTrue(add.appears(timeout: 5), "no Add Pin Here in the context menu")
    add.click()

    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })
  }

  /// A launch whose map writes are held, and the file that lets them go.
  private func holdingWrites(beside file: URL) -> (release: URL, environment: [String: String]) {
    let release = file.deletingLastPathComponent().appendingPathComponent("release-write")
    addTeardownBlock {
      for suffix in ["", ".held", ".written"] {
        try? FileManager.default.removeItem(atPath: release.path + suffix)
      }
    }

    var environment = quitSavesOnly
    environment["UNITERM_TEST_HOLD_MAP_WRITE"] = release.path

    return (release, environment)
  }

  /// Lets the held write go, and returns once it has returned.
  private func releaseWrite(_ release: URL) {
    XCTAssertTrue(FileManager.default.createFile(atPath: release.path, contents: Data()))
    XCTAssertTrue(
      pollUntil(timeout: 10) { FileManager.default.fileExists(atPath: release.path + ".written") },
      "the held write never returned")
  }

  private func saveUpToTheHeldWrite(_ release: URL, in app: XCUIApplication) {
    app.typeKey("s", modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) { FileManager.default.fileExists(atPath: release.path + ".held") },
      "the save never reached its write")
  }

  private func waitTitle(_ file: URL, in app: XCUIApplication) -> XCUIElement {
    app.staticTexts["Waiting for \u{201C}\(file.lastPathComponent)\u{201D} to save"]
  }

  /// Catches a tab close in the app that drops unsaved pins without asking, or does nothing at all.
  /// Cmd-W on an edited map tab beside another asks, and Don't Save closes the tab.
  func testClosingAnEditedMapTabAsks() throws {
    let files = try ["a.geojson", "b.geojson"].map { try makeGeoJSON(name: $0) }
    try plantTwoMaps(files)

    let app = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    addPinByRightClick(in: app, window: window)

    app.typeKey("w", modifierFlags: .command)

    let question = window.sheets.firstMatch
    XCTAssertTrue(question.appears(timeout: 10), "closing an edited map tab asked nothing")
    question.buttons["Don\u{2019}t Save"].click()

    XCTAssertTrue(
      waitUntilGone(window.descendants(matching: .any)["tab-1"]), "the edited tab stayed open")
  }

  /// Catches a tab close in the app that waits for a save with nothing to show for it, and a Close
  /// and Stop Saving that lets the write reach the file. The write is held open.
  func testATabCloseWaitsForAHeldSaveAndCanStopIt() throws {
    let files = try ["a.geojson", "b.geojson"].map { try makeGeoJSON(name: $0) }
    try plantTwoMaps(files)
    let original = try Data(contentsOf: files[0])
    let (release, environment) = holdingWrites(beside: files[0])

    let app = launchApp(environment: environment, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    addPinByRightClick(in: app, window: window)
    saveUpToTheHeldWrite(release, in: app)

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(
      waitTitle(files[0], in: app).appears(timeout: 10), "the tab close showed no wait")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(window.sheets.firstMatch), "Escape did not cancel the close")
    XCTAssertTrue(window.descendants(matching: .any)["tab-1"].exists, "Escape closed the tab")

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(
      waitTitle(files[0], in: app).appears(timeout: 10), "the second close showed no wait")

    window.sheets.firstMatch.buttons["Close and Stop Saving"].click()

    XCTAssertTrue(
      waitUntilGone(window.descendants(matching: .any)["tab-1"]), "the tab stayed open")
    releaseWrite(release)
    XCTAssertEqual(try Data(contentsOf: files[0]), original, "the stopped save reached the file")
  }

  /// Catches a Clear File Pins in the app that waits for a save with nothing to show for it, and a
  /// Stop Saving that lets the write reach the file. The write is held open. Cancel at the discard
  /// question that follows keeps the unsaved pin.
  func testClearingFilePinsWaitsForAHeldSaveAndCanStopIt() throws {
    let file = try makeGeoJSON()
    try plantMap(
      payload:
        #"{"startDirectory":"\#(file.deletingLastPathComponent().path)","path":"\#(file.path)"}"#)
    let original = try Data(contentsOf: file)
    let (release, environment) = holdingWrites(beside: file)

    let app = launchApp(environment: environment, arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    addPinByRightClick(in: app, window: window)
    saveUpToTheHeldWrite(release, in: app)

    let fileMenu = app.menuBars.menuBarItems["File"]
    fileMenu.click()
    fileMenu.menus.menuItems["Clear File Pins"].click()
    XCTAssertTrue(waitTitle(file, in: app).appears(timeout: 10), "the clear showed no wait")

    window.sheets.firstMatch.buttons["Stop Saving"].click()

    let discard = app.staticTexts[
      "Discard your changes to \u{201C}\(file.lastPathComponent)\u{201D}?"]
    XCTAssertTrue(discard.appears(timeout: 10), "the stopped edits were not asked about")
    window.sheets.firstMatch.buttons["Cancel"].click()
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 5))

    releaseWrite(release)
    XCTAssertEqual(try Data(contentsOf: file), original, "the stopped save reached the file")
    XCTAssertTrue(waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") })
  }

  // MARK: Pins from a program

  private static var driverScript: String {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Packages/UnitermKit/Tests/ExecTestSupport/Fixtures/driver.pl").path
  }

  /// Plants an exec map as pane 1. With `beside`, a terminal pane 2 sits next to it, so closing the map
  /// leaves a pane to reopen it beside.
  ///
  /// With `fromFile`, the commands go into a file the driver reads, and the argv names only that
  /// file. The approval shows the argv, and a long one pushes the panel's buttons off the screen,
  /// which is that panel's bug and not the map's.
  private func plantExecMap(
    commands: [String], beside terminal: Bool = false, payload: [String: Any] = [:],
    fromFile: Bool = false
  ) throws {
    var argv = ["/usr/bin/perl", Self.driverScript, "script", "map-viewer", "0.0"] + commands

    if fromFile {
      let folder = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("uniterm-map-\(UUID().uuidString)", isDirectory: true)
        .resolvingSymlinksInPath()
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

      let file = folder.appendingPathComponent("commands.jsonl")
      try Data((commands.joined(separator: "\n") + "\n").utf8).write(to: file)

      argv = [
        "/usr/bin/perl", Self.driverScript, "script-from-file", "map-viewer", "0.0", file.path,
      ]
    }

    let control: [String: Any] = [
      "access": "disconnected", "driver": "exec",
      "exec": [
        "argv": argv,
        "environmentKeys": [String](),
      ],
    ]
    let mapPane: [String: Any] = [
      "kind": "pane", "id": 1, "control": control,
      "applet": ["type": "map-viewer", "version": 1, "payload": payload],
    ]
    let tree: [String: Any] =
      terminal
      ? [
        "kind": "split", "id": 3, "axis": "row",
        "children": [
          ["weight": 0.5, "node": mapPane],
          [
            "weight": 0.5,
            "node": [
              "kind": "pane", "id": 2,
              "applet": [
                "type": "terminal", "version": 1,
                "payload": [
                  "mode": "shell", "tabs": [["workingDirectory": NSNull()]], "selectedTab": 0,
                ] as [String: Any],
              ] as [String: Any],
            ] as [String: Any],
          ],
        ],
      ]
      : mapPane
    let layout: [String: Any] = [
      "version": 3,
      "windows": [
        [
          "frame": ["x": 120, "y": 120, "width": 1000, "height": 640],
          "highWaterMark": terminal ? 3 : 1, "focusedPane": 1, "tree": tree,
        ]
      ],
    ]

    let data = try JSONSerialization.data(withJSONObject: layout)
    try plantLayout(String(decoding: data, as: UTF8.self))
  }

  /// Clicks Run on a restored exec map and allows the launch once from the Pending Requests panel.
  private func approveRun(
    of run: XCUIElement, in app: XCUIApplication, window: XCUIElement, pane: String = "1"
  ) {
    run.click()

    let status = window.staticTexts["pane-exec-status-\(pane)"]
    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("waits for approval") },
      "the run did not wait for approval")

    app.menuBars.menuBarItems["Window"].click()

    let item = app.menuBars.menuItems["Pending Requests\u{2026}"]
    XCTAssertTrue(item.appears(timeout: 5), "the Window menu has no Pending Requests item")
    item.click()

    let panel = app.windows["pending-requests-window"]
    XCTAssertTrue(panel.appears(timeout: 5), "the Pending Requests panel never opened")

    let row = panel.tables["pending-requests-table"].tableRows.firstMatch
    XCTAssertTrue(row.appears(timeout: 10), "the launch never reached the panel")
    row.click()
    panel.buttons["pending-requests-allow-once"].click()
    panel.buttons[XCUIIdentifierCloseWindow].click()
  }

  /// Opens the history from the status bar and waits until a row's value satisfies `condition`.
  /// Returns every row's value at the end, so a failure message can show them.
  private func historyRows(
    in window: XCUIElement, timeout: TimeInterval = 10,
    until condition: @escaping ([String]) -> Bool
  ) -> (matched: Bool, values: [String]) {
    let rows = window.staticTexts.matching(identifier: "history-row")
    var values: [String] = []

    let held = pollUntil(timeout: timeout) {
      values = rows.allElementsBoundByIndex.map { ($0.value as? String) ?? "(no value)" }
      return condition(values)
    }

    return (held, values)
  }

  private func statusSegment(_ index: Int, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(identifier: "status-applet-\(index)").firstMatch
  }

  /// Catches a driver whose set-pins never reaches a real map pane's document, and a restored exec
  /// map that runs by itself. The layout plants a map that declares the fixture driver. Run asks for
  /// approval in the Pending Requests panel, and the map's accessibility value then counts the
  /// pins and says the map is edited, since a driver's pins are unsaved edits. The pins draw as
  /// MapKit draws them, which this test cannot judge.
  func testADriverRunFromAnExecMapPlacesPins() throws {
    let pins =
      #"[{"id":"trucks/a","coordinate":{"latitude":37.77,"longitude":-122.42},"label":"A"},"#
      + #"{"id":"trucks/b","coordinate":{"latitude":37.80,"longitude":-122.27},"label":"B"}]"#

    try plantExecMap(commands: [
      #"{"name":"set-pins","arguments":{"prefix":"trucks","pins":\#(pins)}}"#,
      #"{"name":"set-region","arguments":{"center":{"latitude":37.78,"longitude":-122.35},"span":{"latitude-delta":0.4,"longitude-delta":0.4}}}"#,
    ])

    let app = launchApp()
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")
    XCTAssertFalse(
      (map(in: window).value as? String)?.contains("pins=") == true,
      "the restored map ran its driver")

    approveRun(of: run, in: app, window: window)

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=2 edited") },
      "the driver's pins never reached the map's document")

    let capture = XCTAttachment(screenshot: window.screenshot())
    capture.name = "driver-pins"
    capture.lifetime = .keepAlways
    add(capture)
  }

  /// Catches a driver's pins that the user could lose without being asked, and a relaunch that
  /// says anything about them. A driver's pins are unsaved edits. Closing the map pane asks, and
  /// Cancel keeps the pins. Quitting asks too, and Don't Save lets the app quit. The relaunched map
  /// shows no pins, and the history holds no notice about program layers, since none exist.
  func testADriversPinsAreUnsavedEditsThatCloseAndQuitAskAbout() throws {
    let pins =
      #"[{"id":"trucks/a","coordinate":{"latitude":37.77,"longitude":-122.42},"label":"A"},"#
      + #"{"id":"trucks/b","coordinate":{"latitude":37.80,"longitude":-122.27},"label":"B"}]"#

    try plantExecMap(
      commands: [
        #"{"name":"set-pins","arguments":{"prefix":"trucks","pins":\#(pins)}}"#,
        #"{"name":"set-region","arguments":{"center":{"latitude":37.78,"longitude":-122.35},"span":{"latitude-delta":0.4,"longitude-delta":0.4}}}"#,
      ], beside: true)

    let first = launchApp(environment: quitSavesOnly, arguments: closeWindowsOnQuit)
    XCTAssertTrue(waitForForeground(first, activating: true))

    let firstWindow = mainWindow(in: first)
    let run = firstWindow.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    approveRun(of: run, in: first, window: firstWindow)

    XCTAssertTrue(
      waitFor(map(in: firstWindow), timeout: 20) { $0.hasSuffix("pins=2 edited") },
      "the driver's pins never reached the map")
    XCTAssertTrue(
      pollUntil(timeout: 5) { self.statusTexts(in: firstWindow).contains("Edited") },
      "the status bar never said Edited: \(statusTexts(in: firstWindow))")

    func question(in app: XCUIApplication, window: XCUIElement) -> XCUIElement {
      app.dialogs["unsaved-confirmation"].exists
        ? app.dialogs["unsaved-confirmation"] : window.sheets.firstMatch
    }

    firstWindow.groups["pane-1"].click()
    first.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(
      question(in: first, window: firstWindow).appears(timeout: 5),
      "closing a map holding a driver's pins asked nothing")
    first.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: firstWindow, timeout: 5))
    XCTAssertTrue(
      waitFor(map(in: firstWindow), timeout: 10) { $0.hasSuffix("pins=2 edited") },
      "Cancel dropped the driver's pins")

    first.typeKey("q", modifierFlags: .command)

    let quitting = question(in: first, window: firstWindow)
    XCTAssertTrue(quitting.appears(timeout: 5), "quitting asked nothing about the driver's pins")

    let reopened = XCTAttachment(screenshot: firstWindow.screenshot())
    reopened.name = "driver-pins-quit-question"
    reopened.lifetime = .keepAlways
    add(reopened)

    quitting.buttons["Don\u{2019}t Save"].click()
    XCTAssertTrue(first.wait(for: .notRunning, timeout: 15))

    let second = launchApp()
    let secondWindow = mainWindow(in: second)

    XCTAssertTrue(map(in: secondWindow).appears(timeout: 20), "no map pane after relaunch")
    XCTAssertTrue(
      secondWindow.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-exec-run-'"))
        .firstMatch.appears(timeout: 20),
      "the relaunched map shows no Run")
    XCTAssertFalse(
      (map(in: secondWindow).value as? String)?.contains("pins=") == true,
      "the relaunched map shows the driver's pins")

    secondWindow.groups["status-bar"].click()

    let history = historyRows(in: secondWindow, timeout: 3) { _ in false }

    XCTAssertFalse(
      history.values.contains { $0.contains("held pins last session") },
      "the relaunch spoke of program layers. The rows were: "
        + history.values.joined(separator: " | "))
    XCTAssertFalse(
      statusTexts(in: secondWindow).contains("From an earlier run"),
      "the relaunched map says its pins are from an earlier run")
  }

  /// Catches a click on the empty map that never reaches the driver as a map-clicked event, such
  /// as a chrome match that rejects the map's own surface. The driver logs each event it gets to
  /// stderr, and the history shows it. The click lands where no pin, control, or label is.
  func testAClickOnTheEmptyMapReachesTheDriver() throws {
    let pin =
      #"[{"id":"trucks/a","coordinate":{"latitude":37.77,"longitude":-122.42},"label":"A"}]"#

    try plantExecMap(commands: [
      #"{"name":"set-pins","arguments":{"prefix":"trucks","pins":\#(pin)}}"#,
      #"{"name":"set-region","arguments":{"center":{"latitude":37.78,"longitude":-122.35},"span":{"latitude-delta":0.4,"longitude-delta":0.4}}}"#,
    ])

    let app = launchApp()
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    approveRun(of: run, in: app, window: window)

    // The map drops events until the driver's hello is accepted. A pin from its set-pins proves
    // the driver is connected, so the click cannot land before it.
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=1 edited") },
      "the driver never connected")

    map(in: window).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).click()

    window.groups["status-bar"].click()

    let rows = window.staticTexts.matching(identifier: "history-row")
    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")

    let history = historyRows(in: window) { $0.contains { $0.contains("got event map-clicked") } }
    let found = history.matched
    let values = history.values

    XCTAssertTrue(
      found,
      "the driver never got map-clicked. The rows were: " + values.joined(separator: " | "))
  }

  // MARK: Pins and callouts on the live map
  /// The map's own surface. MapKit exposes each single pin under it as a button labeled with the
  /// pin's label, each cluster as an image labeled with its count, and a selected pin's callout.
  private func surface(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["map-viewer-map"]
  }

  private func marker(_ label: String, in window: XCUIElement) -> XCUIElement {
    surface(in: window).buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  /// Every element under `element`, read from one snapshot of the tree, depth first. MapKit
  /// rebuilds its markers and callout while a test reads them. A query that counts elements and
  /// then reads each one fails the test outright when one vanishes between the two, so every read
  /// of the map's changing parts goes through a snapshot. An element that is gone gives none.
  private func snapshotTree(of element: XCUIElement) -> [XCUIElementSnapshot] {
    guard let root = try? element.snapshot() else { return [] }

    var found: [XCUIElementSnapshot] = []

    func walk(_ node: XCUIElementSnapshot) {
      found.append(node)
      node.children.forEach(walk)
    }

    walk(root)
    return found
  }

  /// The map's surface, as one snapshot of the window. Nil when the surface is not in the tree.
  private func surfaceTree(in window: XCUIElement) -> [XCUIElementSnapshot] {
    let tree = snapshotTree(of: window)

    guard let index = tree.firstIndex(where: { $0.identifier == "map-viewer-map" }) else {
      return []
    }

    return snapshotTree(of: tree[index])
  }

  private func snapshotTree(of node: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
    [node] + node.children.flatMap { snapshotTree(of: $0) }
  }

  /// The single pins on the map, with their labels and frames.
  private func pinMarkers(in window: XCUIElement) -> [(label: String, frame: CGRect)] {
    surfaceTree(in: window).filter { $0.elementType == .button && !$0.label.isEmpty }
      .map { ($0.label, $0.frame) }
  }

  /// The clusters on the map, each with the member count its label names and its frame. MapKit
  /// decides which pins merge, so a test reads the counts it got rather than expecting exact ones.
  private func clusters(in window: XCUIElement) -> [(count: Int, frame: CGRect)] {
    surfaceTree(in: window).compactMap { node in
      guard node.label.hasSuffix(" pins"),
        let count = Int(node.label.dropLast(" pins".count))
      else { return nil }

      return (count, node.frame)
    }
  }

  /// Clicks a point on the screen, given in the same coordinates as an element's frame.
  private func click(at point: CGPoint, in window: XCUIElement) {
    let origin = window.frame.origin
    window.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: point.x - origin.x, dy: point.y - origin.y)).click()
  }

  /// MapKit's callout for the selected pin. Its identifier is MapKit's, not uniterm's.
  private func callout(in window: XCUIElement) -> XCUIElement {
    surface(in: window).descendants(matching: .any)["MKCalloutView"]
  }

  /// The lines the callout shows, top to bottom, or none when no callout shows.
  private func calloutLines(in window: XCUIElement) -> [String] {
    let tree = surfaceTree(in: window)

    guard let callout = tree.first(where: { $0.identifier == "MKCalloutView" }) else { return [] }

    return snapshotTree(of: callout).filter { $0.elementType == .staticText }
      .compactMap { $0.value as? String }
  }

  /// The callout's Edit button. XCUITest reports a button's text as its title, not its label,
  /// and the button may carry uniterm's identifier, so any of the three finds it.
  private func calloutEdit(in window: XCUIElement) -> XCUIElement {
    callout(in: window).buttons.matching(
      NSPredicate(format: "title == 'Edit' OR label == 'Edit' OR identifier == 'map-pin-edit'")
    ).firstMatch
  }

  /// Every label under the map's surface, for a failure message.
  private func surfaceLabels(in window: XCUIElement) -> String {
    surfaceTree(in: window).map(\.label).filter { !$0.isEmpty }.joined(separator: " | ")
  }

  /// The texts the status bar's applet segments show now.
  private func statusTexts(in window: XCUIElement) -> [String] {
    snapshotTree(of: window).filter { $0.identifier.hasPrefix("status-applet-") }
      .compactMap { $0.value as? String }
  }

  /// Clicks the pin labeled `label` and waits for its callout to name it.
  ///
  /// The pin's frame comes from a snapshot and the click goes to that screen point, so the click
  /// never resolves a marker MapKit is rebuilding.
  private func select(_ label: String, in window: XCUIElement) {
    var found: CGRect?
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        found = self.pinMarkers(in: window).first { $0.label == label }?.frame
        return found != nil
      },
      "no pin labeled \(label) on the map")

    guard let frame = found else { return }

    click(at: CGPoint(x: frame.midX, y: frame.midY), in: window)
    XCTAssertTrue(
      pollUntil(timeout: 5) { self.calloutLines(in: window).first == label },
      "the callout for \(label) shows \(calloutLines(in: window))")
  }

  /// Clicks a spot on the map's top edge, where the fixtures put no pin, so the selection clears.
  private func clickEmptyMap(in window: XCUIElement) {
    var found: CGRect?
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        found = self.snapshotTree(of: window).first { $0.identifier == "map-viewer-map" }?.frame
        return found != nil
      },
      "the map is not in the window")

    guard let map = found else { return }

    click(at: CGPoint(x: map.midX, y: map.minY + map.height * 0.06), in: window)
    XCTAssertTrue(
      pollUntil(timeout: 5) { self.calloutLines(in: window).isEmpty }, "the callout stayed open")
  }

  /// Switches the app's appearance in Settings and waits until the window takes the flavor.
  private func setAppearance(
    _ button: String, flavor: String, in app: XCUIApplication, window: XCUIElement
  ) {
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.appears(timeout: 5), "Settings never opened")
    settings.radioGroups["appearance-control"].radioButtons[button].click()
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(settings, timeout: 5))
    XCTAssertTrue(
      waitFor(window.groups["content-area"], timeout: 10) { $0 == flavor },
      "the window never took \(flavor)")
  }

  private func writeGeoJSON(_ text: String, name: String = "pins.geojson") throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-map-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: file)
    return file
  }

  /// Plants one map pane that names `file` and a region. A restore loads the file's pins and keeps
  /// the planted region, so the test knows where each pin sits.
  private func plantFileMap(
    _ file: URL?, latitude: Double, longitude: Double, span: Double
  ) throws {
    var payload: [String: Any] = [
      "style": "standard",
      "region": [
        "center": ["latitude": latitude, "longitude": longitude],
        "span": ["latitudeDelta": span, "longitudeDelta": span],
      ],
    ]

    if let file {
      payload["startDirectory"] = file.deletingLastPathComponent().path
      payload["path"] = file.path
    }

    let layout: [String: Any] = [
      "version": 1,
      "windows": [
        [
          "frame": ["x": 100, "y": 100, "width": 1000, "height": 700], "highWaterMark": 1,
          "tree": [
            "kind": "pane", "id": 1,
            "applet": ["type": "map-viewer", "version": 1, "payload": payload],
          ] as [String: Any],
        ] as [String: Any]
      ],
    ]

    let data = try JSONSerialization.data(withJSONObject: layout)
    try plantLayout(String(decoding: data, as: UTF8.self))
  }

  /// The pins of the pin-look fixture: one per accent the review names, a two-character glyph, an
  /// unnamed point, and a two-point MultiPoint that shares one label.
  private static let fewPins = """
    {"type":"FeatureCollection","features":[
    {"type":"Feature","properties":{"name":"Lantern Cafe","uniterm:accent":"red","uniterm:glyph":"cup.and.saucer.fill"},
     "geometry":{"type":"Point","coordinates":[-122.4194,37.7749]}},
    {"type":"Feature","properties":{"name":"Harbor Kiosk","uniterm:accent":"green","uniterm:glyph":"ferry.fill"},
     "geometry":{"type":"Point","coordinates":[-122.3990,37.7930]}},
    {"type":"Feature","properties":{"name":"Quill Library","uniterm:accent":"mauve","uniterm:glyph":"Q"},
     "geometry":{"type":"Point","coordinates":[-122.4330,37.7840]}},
    {"type":"Feature","properties":{"name":"North Gate","uniterm:accent":"yellow","uniterm:glyph":"A1"},
     "geometry":{"type":"Point","coordinates":[-122.4100,37.8020]}},
    {"type":"Feature","properties":{"name":"Orchard Steps","uniterm:accent":"teal"},
     "geometry":{"type":"Point","coordinates":[-122.4450,37.7650]}},
    {"type":"Feature","properties":{"name":"Plain Marker"},
     "geometry":{"type":"Point","coordinates":[-122.4020,37.7700]}},
    {"type":"Feature","properties":{},
     "geometry":{"type":"Point","coordinates":[-122.4250,37.7950]}},
    {"type":"Feature","properties":{"name":"Twin Benches","uniterm:accent":"peach","uniterm:glyph":"B"},
     "geometry":{"type":"MultiPoint","coordinates":[[-122.4380,37.7720],[-122.4290,37.7660]]}}]}
    """

  /// Keeps the file pins for review in Light and Dark, and proves what a person need not judge:
  /// every pin is on the map with its label, and each callout names its pin. Catches a pin missing
  /// from the live map, a callout with another pin's label, an unnamed pin whose callout is not its
  /// coordinate, a MultiPoint whose second point loses its label, and a click on the empty map that
  /// leaves the callout open. Tiles may not load, which the review ignores.
  func testFilePinsAndTheirCalloutsInBothFlavors() throws {
    let file = try writeGeoJSON(Self.fewPins)
    try plantFileMap(file, latitude: 37.784, longitude: -122.42, span: 0.07)

    let app = launchApp(settings: ["appearance": "light"])
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=9") }, "the pins did not load")
    XCTAssertTrue(
      waitFor(statusSegment(1, in: window), timeout: 10) { $0 == "9 pins" },
      "the status bar does not count the pins")

    let unnamed = "37.79500, -122.42500"

    for label in [
      "Lantern Cafe", "Harbor Kiosk", "Quill Library", "North Gate", "Orchard Steps",
      "Plain Marker", unnamed,
    ] {
      XCTAssertTrue(marker(label, in: window).appears(timeout: 10), "no pin labeled \(label)")
    }

    func twins() -> [CGRect] {
      pinMarkers(in: window).filter { $0.label == "Twin Benches" }.map(\.frame)
    }

    XCTAssertTrue(
      pollUntil(timeout: 10) { twins().count == 2 }, "the MultiPoint shows \(twins().count)")
    let twinFrames = twins()

    let check = "uterm-008-m2-pin-look-flavors"
    let calloutCheck = "uterm-008-m2-pin-callout-label"

    keepForReview(window, check: check, name: "light")

    select("Lantern Cafe", in: window)
    keepForReview(window, check: calloutCheck, name: "light-named")
    clickEmptyMap(in: window)

    select(unnamed, in: window)
    clickEmptyMap(in: window)

    for (index, frame) in twinFrames.enumerated() {
      click(at: CGPoint(x: frame.midX, y: frame.midY), in: window)
      XCTAssertTrue(
        pollUntil(timeout: 5) { self.calloutLines(in: window).first == "Twin Benches" },
        "Twin Benches point \(index + 1) shows \(calloutLines(in: window))")
      clickEmptyMap(in: window)
    }

    setAppearance("Dark", flavor: "mocha", in: app, window: window)

    XCTAssertTrue(
      pollUntil(timeout: 5) {
        self.pinMarkers(in: window).contains { $0.label == "Lantern Cafe" } && twins().count == 2
      },
      "the switch to Dark took pins off the map")
    keepForReview(window, check: check, name: "dark")

    select("Lantern Cafe", in: window)
    keepForReview(window, check: calloutCheck, name: "dark-named")
  }

  /// Keeps uniterm's cluster markers for review in Light and Dark. The fixture stacks 120 pins and
  /// 5 close pins on two spots, so MapKit merges each stack, and one single pin stands apart. Catches
  /// a cluster that loses its count label, a click on a cluster that opens a callout, and a click
  /// that does not fit the map to that cluster's members.
  func testClustersInBothFlavorsAndAClickFitsTheMapToTheirMembers() throws {
    var features: [String] = []

    for index in 0..<120 {
      let latitude = 37.80 + Double(index % 12) * 0.00002
      let longitude = -122.45 + Double(index / 12) * 0.00002
      features.append(
        #"{"type":"Feature","properties":{"name":"Lamp \#(index)"},"geometry":{"type":"Point","coordinates":[\#(longitude),\#(latitude)]}}"#
      )
    }

    for index in 0..<5 {
      let latitude = 37.70 + Double(index) * 0.004
      features.append(
        #"{"type":"Feature","properties":{"name":"Bench \#(index)"},"geometry":{"type":"Point","coordinates":[-122.30,\#(latitude)]}}"#
      )
    }

    features.append(
      #"{"type":"Feature","properties":{"name":"Lone Tree"},"geometry":{"type":"Point","coordinates":[-122.38,37.75]}}"#
    )

    let file = try writeGeoJSON(
      #"{"type":"FeatureCollection","features":["# + features.joined(separator: ",") + "]}")
    try plantFileMap(file, latitude: 37.75, longitude: -122.375, span: 0.3)

    let app = launchApp(settings: ["appearance": "light"])
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=126") }, "the pins did not load")

    // MapKit decides which pins merge and how many each cluster holds, so the test asks only for
    // some cluster. That guards the fixture: without one, the screenshots show nothing to judge.
    // The benches lie east of everything else, so the eastmost cluster holds benches only.
    func benches() -> CGRect? {
      clusters(in: window).max { $0.frame.midX < $1.frame.midX }?.frame
    }

    XCTAssertTrue(
      pollUntil(timeout: 15) { !self.clusters(in: window).isEmpty },
      "no cluster formed. The map holds: \(surfaceLabels(in: window))")
    XCTAssertTrue(marker("Lone Tree", in: window).exists, "the lone pin is not on the map")

    let check = "uterm-008-m2-cluster-look-flavors"
    keepForReview(window, check: check, name: "light")

    setAppearance("Dark", flavor: "mocha", in: app, window: window)
    XCTAssertFalse(clusters(in: window).isEmpty, "the switch to Dark took clusters off the map")
    keepForReview(window, check: check, name: "dark")

    let east = try XCTUnwrap(benches(), "the clusters went away")
    let lone = try XCTUnwrap(
      pinMarkers(in: window).first { $0.label == "Lone Tree" }, "the lone pin went away")
    XCTAssertTrue(
      east.midX > lone.frame.midX,
      "the eastmost cluster lies west of the lone pin, so it is not the benches")
    click(at: CGPoint(x: east.midX, y: east.midY), in: window)

    // The fit spans the cluster's benches, 0.004 degrees apart, so they show as single pins. The
    // lamps lie outside it. The test reads the pins the fit shows, not the saved region.
    func pins(_ prefix: String) -> Int {
      pinMarkers(in: window).filter { $0.label.hasPrefix(prefix) }.count
    }

    XCTAssertTrue(
      pollUntil(timeout: 10) { pins("Bench ") >= 2 },
      "a click on the cluster did not fit the map to its members: \(surfaceLabels(in: window))")
    XCTAssertEqual(pins("Lamp "), 0, "the fit still shows lamps")
    XCTAssertTrue(calloutLines(in: window).isEmpty, "a click on a cluster opened a callout")
  }

  /// The program pins of the review fixtures: two ID prefixes and one pin of its own. Every pin
  /// takes the file's default accent, since a pin belongs to no layer. One truck names sky.
  private static let programPinCommands: [String] = {
    func pin(_ id: String, _ latitude: Double, _ longitude: Double, _ extra: String = "") -> String
    {
      #"{"id":"\#(id)","coordinate":{"latitude":\#(latitude),"longitude":\#(longitude)}\#(extra)}"#
    }

    let trucks = [
      pin("trucks/t1", 37.7990, -122.4370, #","label":"Truck Alder""#),
      pin("trucks/t2", 37.7700, -122.4400, #","label":"Truck Birch","glyph":"car.fill""#),
      pin("trucks/t3", 37.7620, -122.4150, #","label":"Truck Cedar","glyph":"T""#),
      pin("trucks/t4", 37.8050, -122.4100, #","label":"Truck Dogwood","accent":"sky""#),
      pin("trucks/t5", 37.7860, -122.4520),
    ]
    let drones = [
      pin("drones/d1", 37.7930, -122.3990, #","label":"Drone Echo""#),
      pin("drones/d2", 37.7780, -122.3950, #","label":"Drone Fir","glyph":"airplane""#),
      pin("drones/d3", 37.7660, -122.4000, #","label":"Drone Gale","glyph":"7""#),
      pin("drones/d4", 37.8080, -122.4300, #","label":"Drone Holly""#),
    ]

    return [
      #"{"name":"set-pins","arguments":{"prefix":"trucks","pins":[\#(trucks.joined(separator: ","))]}}"#,
      #"{"name":"set-pins","arguments":{"prefix":"drones","pins":[\#(drones.joined(separator: ","))]}}"#,
      #"{"name":"add-pin","arguments":\#(pin("beacon/1", 37.7840, -122.4220, #","label":"Beacon Iris","glyph":"star.fill""#))}"#,
      #"{"name":"set-region","arguments":{"center":{"latitude":37.785,"longitude":-122.42},"span":{"latitude-delta":0.07,"longitude-delta":0.07}}}"#,
    ]
  }()

  private static let programRegion: [String: Any] = [
    "region": [
      "center": ["latitude": 37.785, "longitude": -122.42],
      "span": ["latitudeDelta": 0.07, "longitudeDelta": 0.07],
    ]
  ]

  /// Keeps a driver's pins and a program pin's callout for review in Light and Dark. Catches a
  /// program pin missing from the map, a callout with another label, an unlabeled program pin whose
  /// callout is not its coordinate, and a program pin's callout that lacks Edit, since a program's
  /// pin is one of the document's pins.
  func testProgramPinsAndTheirCalloutsInBothFlavors() throws {
    try plantExecMap(
      commands: Self.programPinCommands, payload: Self.programRegion, fromFile: true)

    let app = launchApp(settings: ["appearance": "light"])
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]
    XCTAssertTrue(run.appears(timeout: 20), "the restored pane shows no Run")

    approveRun(of: run, in: app, window: window)

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=10 edited") },
      "the driver's pins never reached the map")

    let unlabeled = "37.78600, -122.45200"

    for label in [
      "Truck Alder", "Truck Birch", "Truck Cedar", "Truck Dogwood", unlabeled, "Drone Echo",
      "Drone Fir", "Drone Gale", "Drone Holly", "Beacon Iris",
    ] {
      XCTAssertTrue(marker(label, in: window).appears(timeout: 10), "no pin labeled \(label)")
    }

    let check = "uterm-040-m2-program-pin-look"
    keepForReview(window, check: check, name: "light")

    select("Truck Birch", in: window)
    XCTAssertTrue(
      waitUntilHittable(calloutEdit(in: window)), "a program pin's callout offers no Edit")
    keepForReview(window, check: check, name: "light-callout")
    clickEmptyMap(in: window)

    select(unlabeled, in: window)
    clickEmptyMap(in: window)

    setAppearance("Dark", flavor: "mocha", in: app, window: window)
    keepForReview(window, check: check, name: "dark")

    select("Truck Birch", in: window)
    keepForReview(window, check: check, name: "dark-callout")
  }

  // MARK: Editing pins on the live map

  /// The editing fixture. Every coordinate has two decimal places, so the map's accessibility value
  /// names a pin's place exactly once the map centers on it. The unnamed pin has five.
  private static let editPins = """
    {"type":"FeatureCollection","features":[
    {"type":"Feature","properties":{"name":"Kite Field"},
     "geometry":{"type":"Point","coordinates":[-122.42,37.78]}},
    {"type":"Feature","properties":{"name":"Bell Tower","uniterm:accent":"green","uniterm:glyph":"star.fill"},
     "geometry":{"type":"Point","coordinates":[-122.40,37.79]}},
    {"type":"Feature","properties":{"name":"Fern Corner","uniterm:accent":"mauve","uniterm:glyph":"F"},
     "geometry":{"type":"Point","coordinates":[-122.44,37.77]}},
    {"type":"Feature","properties":{},
     "geometry":{"type":"Point","coordinates":[-122.412,37.765]}},
    {"type":"Feature","properties":{"name":"Shore Path"},
     "geometry":{"type":"LineString","coordinates":[[-122.44,37.79],[-122.40,37.795]]}}]}
    """

  private func editor(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["pin-editor"]
  }

  /// Selects the pin and opens its editor with the callout's Edit button. A menu bar click was
  /// not reliable here: XCUITest reported the Map menu's item not hittable and retried after the
  /// menu closed. The Edit button reaches the same editor, and the package tests cover the Map
  /// menu's Edit Pin command's wiring to it.
  private func openEditor(on label: String, in window: XCUIElement, app: XCUIApplication) {
    select(label, in: window)

    let edit = calloutEdit(in: window)
    XCTAssertTrue(waitUntilHittable(edit), "the callout of \(label) has no Edit to press")
    edit.click()
    XCTAssertTrue(editor(in: app).appears(timeout: 5), "Edit opened no editor on \(label)")
  }

  /// Keeps a file pin's callout with its Edit button for review in Light and Dark, and proves the
  /// button works. Catches a file pin's callout without Edit, an Edit that opens no editor or one
  /// with another pin's values, and a Cancel that edits the pin.
  func testAFilePinsCalloutEditButtonOpensTheEditorOnThatPin() throws {
    let file = try writeGeoJSON(Self.editPins)
    try plantFileMap(file, latitude: 37.78, longitude: -122.42, span: 0.06)

    let app = launchApp(settings: ["appearance": "light"])
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=4") }, "the pins did not load")

    let check = "uterm-016-m2-callout-edit-button"

    select("Fern Corner", in: window)
    XCTAssertTrue(calloutEdit(in: window).appears(timeout: 5), "the callout has no Edit")
    keepForReview(window, check: check, name: "light")

    calloutEdit(in: window).click()

    let popover = editor(in: app)
    XCTAssertTrue(popover.appears(timeout: 5), "Edit opened no editor")
    XCTAssertEqual(popover.textFields["pin-editor-label"].value as? String, "Fern Corner")
    XCTAssertEqual(popover.popUpButtons["pin-editor-accent"].value as? String, "Mauve")
    XCTAssertEqual(popover.buttons["pin-editor-glyph"].value as? String, "F")

    popover.buttons["Cancel"].click()
    XCTAssertTrue(waitUntilGone(popover, timeout: 5), "Cancel left the editor open")
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 5) { $0.hasSuffix("pins=4") }, "Cancel edited the pin")

    setAppearance("Dark", flavor: "mocha", in: app, window: window)

    select("Fern Corner", in: window)
    XCTAssertTrue(calloutEdit(in: window).appears(timeout: 5), "the callout has no Edit in Dark")
    keepForReview(window, check: check, name: "dark")
  }

  /// Keeps the pin editor and its glyph picker for review in Light and Dark, and proves what they
  /// write. Catches an editor that opens on other values, a Done that changes nothing on the map
  /// or leaves the pane clean, and an Escape that keeps an edit. The package tests prove what Done
  /// writes to the file.
  func testThePinEditorAndItsGlyphPickerInBothFlavors() throws {
    let file = try writeGeoJSON(Self.editPins)
    try plantFileMap(file, latitude: 37.78, longitude: -122.42, span: 0.06)

    let app = launchApp(settings: ["appearance": "light"])
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=4") }, "the pins did not load")

    let check = "uterm-016-m2-edit-popover-look"
    let popover = editor(in: app)

    openEditor(on: "Kite Field", in: window, app: app)
    XCTAssertEqual(popover.textFields["pin-editor-label"].value as? String, "Kite Field")
    XCTAssertEqual(popover.popUpButtons["pin-editor-accent"].value as? String, "Default")
    XCTAssertEqual(popover.buttons["pin-editor-glyph"].value as? String, "None")
    keepForReview(window, check: check, name: "light-editor")
    keepForReview(popover, check: check, name: "light-editor-close")

    let accent = popover.popUpButtons["pin-editor-accent"]
    accent.click()

    let peach = accent.menuItems["Peach"]
    XCTAssertTrue(peach.appears(timeout: 5), "the Color menu has no Peach")
    XCTAssertEqual(
      snapshotTree(of: accent).filter { $0.elementType == .menuItem }.map(\.title),
      ["Default"] + [
        "Rosewater", "Flamingo", "Pink", "Mauve", "Red", "Maroon", "Peach", "Yellow", "Green",
        "Teal", "Sky", "Sapphire", "Blue", "Lavender",
      ])
    keepForReview(window, check: check, name: "light-color-menu")
    peach.click()

    popover.buttons["pin-editor-glyph"].click()

    let picker = app.descendants(matching: .any)["glyph-picker"]
    XCTAssertTrue(picker.appears(timeout: 5), "the glyph picker never opened")
    keepForReview(window, check: check, name: "light-picker")

    let filter = picker.descendants(matching: .any)["glyph-picker-filter"]
    filter.click()
    filter.typeText("house")

    // A tile is a push-on-push-off button, which XCUITest may report as a toggle, so the tile is
    // found by the label uniterm gives it, whatever its type.
    let house = picker.descendants(matching: .any).matching(
      NSPredicate(format: "label == 'house.fill'")
    ).firstMatch
    XCTAssertTrue(house.appears(timeout: 5), "the filter shows no house.fill")
    house.click()

    XCTAssertTrue(waitUntilGone(picker, timeout: 5), "a pick left the picker open")
    XCTAssertEqual(popover.buttons["pin-editor-glyph"].value as? String, "house.fill")

    let label = popover.textFields["pin-editor-label"]
    label.click()
    label.typeKey("a", modifierFlags: .command)
    label.typeText("Kite Meadow")
    XCTAssertEqual(label.value as? String, "Kite Meadow", "the typing did not reach the label")

    // In an earlier run XCUITest found Done not hittable here and clicked its center anyway, and
    // Done's action never ran. Done sits where the glyph picker showed, so the test waits for
    // Done to be hittable, and keeps the window for diagnosis when it is not.
    let done = popover.buttons["pin-editor-done"]
    if !waitUntilHittable(done) {
      let shot = XCTAttachment(screenshot: window.screenshot())
      shot.name = "done-not-hittable"
      shot.lifetime = .keepAlways
      add(shot)
      XCTFail("something covers Done after the glyph picker closed")
    }
    done.click()

    XCTAssertTrue(waitUntilGone(popover, timeout: 5), "Done left the editor open")
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") },
      "Done left the pane clean")
    XCTAssertTrue(marker("Kite Meadow", in: window).appears(timeout: 10), "the label did not land")
    XCTAssertTrue(
      waitFor(statusSegment(1, in: window), timeout: 5) { $0 == "Edited" },
      "the status bar shows no Edited segment")

    clickEmptyMap(in: window)
    openEditor(on: "Bell Tower", in: window, app: app)
    XCTAssertEqual(popover.popUpButtons["pin-editor-accent"].value as? String, "Green")
    XCTAssertEqual(popover.buttons["pin-editor-glyph"].value as? String, "star.fill")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(popover, timeout: 5), "Escape left the editor open")
    clickEmptyMap(in: window)

    setAppearance("Dark", flavor: "mocha", in: app, window: window)

    openEditor(on: "Kite Meadow", in: window, app: app)
    keepForReview(window, check: check, name: "dark-editor")
    keepForReview(popover, check: check, name: "dark-editor-close")

    popover.buttons["pin-editor-glyph"].click()
    XCTAssertTrue(picker.appears(timeout: 5), "the glyph picker never opened in Dark")
    keepForReview(window, check: check, name: "dark-picker")

    app.typeKey(.escape, modifierFlags: [])
    app.typeKey(.escape, modifierFlags: [])
  }

  /// Drags file pins with real pointer events. Catches a drag that pans the map instead of moving
  /// the pin, a move that is not one Cmd-Z step, an unnamed pin whose label stays at its old place,
  /// and a Cmd-S that leaves the pane edited. MapKit runs the drag gesture. The package tests prove
  /// what uniterm does when it ends, and the press area around the ring.
  ///
  /// A third drag, pressed just outside a pin's ring, could not select its pin reliably through
  /// XCUITest, since the previous pin's callout can cover it. That case stays a package test.
  func testDraggingAFilePinMovesItAsOneUndoStep() throws {
    let file = try writeGeoJSON(Self.editPins)
    try plantFileMap(file, latitude: 37.78, longitude: -122.42, span: 0.06)

    let app = launchApp()
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=4") }, "the pins did not load")

    // Every frame and label comes from one snapshot of the map, and every press goes to a screen
    // point, so no step resolves a marker that MapKit is rebuilding.
    func frame(of label: String) -> CGRect? {
      pinMarkers(in: window).first { $0.label == label }?.frame
    }

    // MapKit drags a selected pin. A press and drag on an unselected pin edited nothing in an
    // earlier run, so each drag clicks the pin first. The wait reads the callout's first line,
    // since the callout of the pin selected before can still show.
    func drag(_ label: String, from offset: CGVector = .zero, by delta: CGVector) throws {
      let home = try XCTUnwrap(frame(of: label), "no pin labeled \(label) to drag")
      click(at: CGPoint(x: home.midX, y: home.midY), in: window)
      XCTAssertTrue(
        pollUntil(timeout: 5) { self.calloutLines(in: window).first == label },
        "\(label) did not take the selection. The callout shows \(calloutLines(in: window))")

      let origin = window.frame.origin
      let start = window.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: home.midX - origin.x + offset.dx, dy: home.midY - origin.y + offset.dy))
      start.press(forDuration: 0.5, thenDragTo: start.withOffset(delta))
    }

    XCTAssertTrue(
      pollUntil(timeout: 10) { frame(of: "Kite Field") != nil }, "no Kite Field on the map")
    let home = try XCTUnwrap(frame(of: "Kite Field"))

    try drag("Kite Field", by: CGVector(dx: 120, dy: 0))

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") },
      "the drag did not edit the pin")
    XCTAssertTrue(
      pollUntil(timeout: 5) {
        guard let moved = frame(of: "Kite Field") else { return false }
        return abs(moved.midX - (home.midX + 120)) < 20
      },
      "Kite Field is not where it was dropped")
    XCTAssertTrue(
      pollUntil(timeout: 5) { self.statusTexts(in: window).contains("Edited") },
      "the status bar shows no Edited segment")

    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4") }, "Cmd-Z left it edited")
    XCTAssertTrue(
      pollUntil(timeout: 5) {
        guard let back = frame(of: "Kite Field") else { return false }
        return abs(back.midX - home.midX) < 4
      },
      "Cmd-Z did not put Kite Field back")

    app.typeKey("z", modifierFlags: [.command, .shift])
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4 edited") },
      "Cmd-Shift-Z did not redo the move")

    let unnamed = "37.76500, -122.41200"

    func coordinatePins() -> [(label: String, frame: CGRect)] {
      pinMarkers(in: window).filter { $0.label.hasPrefix("37.") }
    }

    let unnamedHome = try XCTUnwrap(frame(of: unnamed), "no unnamed pin on the map")

    try drag(unnamed, by: CGVector(dx: 0, dy: -80))

    // The one coordinate-labeled pin must have moved up, which tells a drag that did not happen
    // apart from a move whose label stayed behind.
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        coordinatePins().contains { $0.frame.midY < unnamedHome.midY - 40 }
      },
      "the drag did not move the unnamed pin")
    XCTAssertTrue(
      pollUntil(timeout: 10) {
        let labels = coordinatePins().map(\.label)
        return labels.count == 1 && labels.first != unnamed
      },
      "the unnamed pin moved and its label did not follow it: \(coordinatePins().map(\.label))")

    app.typeKey("s", modifierFlags: .command)
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.hasSuffix("pins=4") }, "Cmd-S left it edited")
    XCTAssertTrue(
      pollUntil(timeout: 5) { !self.statusTexts(in: window).contains("Edited") },
      "Cmd-S left the Edited segment")
  }

  // MARK: The pin list

  private func pinList(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["map-pin-list"]
  }

  /// Keeps the pin list for review in Light and Dark, and proves how it behaves. Catches an empty
  /// list with no hint, rows missing a pin or holding the line, a row without its coordinate, a
  /// Remove that is on with nothing selected, a filter that misses or leaves no hint, a row that
  /// does not move the map to its pin, a pin clicked on the map that the list does not follow, and
  /// Cmd-Shift-L that does not hide the list.
  func testThePinListFiltersFollowsTheMapAndTakesTheFlavor() throws {
    let file = try writeGeoJSON(Self.editPins)
    try plantFileMap(nil, latitude: 37.70, longitude: -122.30, span: 0.2)

    let app = launchApp(settings: ["appearance": "light"])
    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    XCTAssertTrue(map(in: window).appears(timeout: 20), "no map pane")

    surface(in: window).click()
    app.typeKey("l", modifierFlags: [.command, .shift])

    let list = pinList(in: window)
    XCTAssertTrue(list.appears(timeout: 5), "Cmd-Shift-L showed no pin list")
    XCTAssertTrue(
      list.staticTexts["No pins yet. Right-click the map, or press Add Pin."].appears(timeout: 5),
      "the empty list gives no hint")

    let check = "uterm-016-m3-pin-sidebar-flavors"
    keepForReview(window, check: check, name: "light-empty")

    let fileMenu = app.menuBars.menuBarItems["File"]
    fileMenu.click()
    fileMenu.menus.menuItems["Open in This Pane\u{2026}"].click()
    choose(file, in: app, window: window)

    XCTAssertTrue(
      waitFor(map(in: window), timeout: 20) { $0.hasSuffix("pins=4") }, "the pins did not load")
    XCTAssertTrue(list.exists, "opening a file hid the pin list")

    let table = list.tables["map-pin-table"]
    let unnamed = "37.76500, -122.41200"

    // Each row holds two texts, the label and the coordinate line, so the text count is twice the
    // row count. The rows' own elements are not counted, since the row view nests a row of its own.
    let texts = table.staticTexts

    XCTAssertTrue(
      pollUntil(timeout: 10) { texts.count == 8 }, "the list holds \(texts.count / 2) rows")

    for (label, place) in [
      ("Kite Field", "37.7800, -122.4200"), ("Bell Tower", "37.7900, -122.4000"),
      ("Fern Corner", "37.7700, -122.4400"), (unnamed, "37.7650, -122.4120"),
    ] {
      XCTAssertTrue(table.staticTexts[label].exists, "no row for \(label)")
      XCTAssertTrue(table.staticTexts[place].exists, "no coordinate line \(place)")
    }

    XCTAssertFalse(table.staticTexts["Shore Path"].exists, "the line has a row")

    let remove = list.buttons["map-pin-remove"]
    XCTAssertTrue(list.buttons["map-pin-add"].exists, "the list has no Add Pin")
    XCTAssertFalse(remove.isEnabled, "Remove is on with no row selected")
    XCTAssertTrue(list.descendants(matching: .any)["map-pin-filter"].exists, "no filter field")

    keepForReview(window, check: check, name: "light")

    let filter = list.descendants(matching: .any)["map-pin-filter"]
    filter.click()
    filter.typeText("fern")
    XCTAssertTrue(
      pollUntil(timeout: 5) { texts.count == 2 && table.staticTexts["Fern Corner"].exists },
      "fern left \(texts.count / 2) rows")

    filter.typeKey("a", modifierFlags: .command)
    filter.typeText("zzz")
    XCTAssertTrue(pollUntil(timeout: 5) { texts.count == 0 }, "zzz left \(texts.count / 2) rows")
    XCTAssertTrue(list.staticTexts["No pins match."].appears(timeout: 5), "no hint for no match")

    filter.typeKey("a", modifierFlags: .command)
    filter.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(pollUntil(timeout: 5) { texts.count == 8 }, "clearing the filter did not")

    table.staticTexts["Bell Tower"].click()
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 10) { $0.contains(" 37.79,-122.40 ") },
      "the row did not move the map to Bell Tower: \(map(in: window).value ?? "")")
    XCTAssertTrue(
      pollUntil(timeout: 5) { self.calloutLines(in: window).first == "Bell Tower" },
      "the row did not select Bell Tower")
    XCTAssertTrue(remove.isEnabled, "Remove is off with a row selected")

    // Kite Field sits 0.02 degrees west and 0.01 south of Bell Tower, inside the narrowed map.
    select("Kite Field", in: window)

    func kiteRowSelected() -> Bool {
      snapshotTree(of: table).contains { row in
        row.elementType == .tableRow && row.isSelected
          && snapshotTree(of: row).contains { ($0.value as? String) == "Kite Field" }
      }
    }

    XCTAssertTrue(
      pollUntil(timeout: 5) { kiteRowSelected() },
      "the list did not follow the map's selection")
    XCTAssertTrue(
      waitFor(map(in: window), timeout: 5) { $0.contains(" 37.79,-122.40 ") },
      "the list moved the map back when it followed")

    keepForReview(window, check: check, name: "light-selected")

    setAppearance("Dark", flavor: "mocha", in: app, window: window)
    XCTAssertTrue(list.exists, "the switch to Dark hid the list")
    keepForReview(window, check: check, name: "dark")

    surface(in: window).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).click()
    app.typeKey("l", modifierFlags: [.command, .shift])
    XCTAssertTrue(waitUntilGone(list, timeout: 5), "Cmd-Shift-L did not hide the list")
  }
}
