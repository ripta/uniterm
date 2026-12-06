import XCTest

/// Drives the docked command palette in the launched app. Each test proves a contract that only
/// the real window, the field editor, the menu, and a live terminal can show.
@MainActor
final class DockedPaletteUITests: UnitermUITestCase {
  private let docked = ["paletteMode": "docked"]

  private func field(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette-field"]
  }

  private func results(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette-results"]
  }

  private func activate(in app: XCUIApplication) {
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(
      results(in: app).appears(timeout: 5), "the overlay never showed. \(focusReport(app))")
  }

  /// Catches a docked palette that grabs the keyboard before it is activated, a placeholder that
  /// does not name the key, and a toggle that leaves the keyboard in the field. The terminal must
  /// receive the keys typed while the palette is inactive and after it is deactivated.
  func testADockedPaletteTakesNoKeyboardUntilTheHotkeyAndGivesItBack() {
    let app = launchApp(settings: docked)
    let terminal = waitForTerminal(in: app)

    XCTAssertTrue(field(in: app).exists, "a docked palette is always on show")
    XCTAssertEqual(
      field(in: app).placeholderValue, "Search tabs and commands (\u{2318}K)")
    XCTAssertFalse(results(in: app).exists)

    app.typeText("echo typed-while-inactive\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("typed-while-inactive") },
      "the inactive palette took the keyboard")

    activate(in: app)
    app.typeText("split")
    XCTAssertTrue(waitFor(field(in: app), timeout: 5) { $0 == "split" })

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(results(in: app)), "the hotkey did not deactivate the palette")
    XCTAssertTrue(field(in: app).exists)

    app.typeText("echo back-in-the-terminal\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("back-in-the-terminal") },
      "the keyboard did not return to the pane")
  }

  /// Catches a click that does not activate an inactive docked palette, and an activation that
  /// resizes the terminal and so reflows it.
  func testClickingTheDockedPaletteActivatesItWithoutResizingTheTerminal() {
    let app = launchApp(settings: docked)
    let terminal = waitForTerminal(in: app)
    let before = terminal.frame

    field(in: app).click()

    XCTAssertTrue(results(in: app).appears(timeout: 5), "the click did not activate")
    app.typeText("split")
    XCTAssertTrue(waitFor(field(in: app), timeout: 5) { $0 == "split" })
    XCTAssertEqual(terminal.frame, before, "activation resized the terminal")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(results(in: app)))
    XCTAssertEqual(terminal.frame, before, "deactivation resized the terminal")
  }

  /// Defines the deactivating click: it also reaches the terminal under it. The shell turns on
  /// mouse reporting and echoes what it reads with no line buffering, so a press that arrives shows as a report.
  func testTheDeactivatingClickReachesAMouseReportingTerminal() {
    let app = launchApp(settings: docked)
    let terminal = waitForTerminal(in: app)

    app.typeText("stty -icanon -echo; printf \"\\033[?1000h\\033[?1006h\"; cat -v\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("cat -v") })

    field(in: app).click()
    XCTAssertTrue(results(in: app).appears(timeout: 5))

    terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()

    XCTAssertTrue(waitUntilGone(results(in: app)), "the click did not deactivate the palette")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("^[[<0;") },
      "the deactivating click never reached the terminal")
  }

  /// Catches a click on something that takes no keyboard, which would leave the keys going nowhere.
  func testAClickOnTheStatusBarReturnsTheKeyboardToThePane() {
    let app = launchApp(settings: docked)
    let terminal = waitForTerminal(in: app)

    activate(in: app)
    app.descendants(matching: .any)["status-bar"].click()

    XCTAssertTrue(waitUntilGone(results(in: app)))
    app.typeText("echo after-bar-click\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("after-bar-click") },
      "the keyboard did not return to the pane")
  }

  /// Catches a placeholder that keeps naming the default key after a user's App Shortcuts remap.
  func testThePlaceholderNamesARemappedKey() {
    let app = launchApp(
      arguments: ["-NSUserKeyEquivalents", #"{"Show Command Palette"="@$o";}"#], settings: docked)
    _ = waitForTerminal(in: app)

    XCTAssertEqual(
      field(in: app).placeholderValue, "Search tabs and commands (\u{21E7}\u{2318}O)")

    app.typeKey("o", modifierFlags: [.command, .shift])
    XCTAssertTrue(results(in: app).appears(timeout: 5), "the remapped key did not work")
  }

  /// Catches a top-docked palette that sits below the title bar or covers the traffic lights, and
  /// a bottom-docked overlay that opens toward the edge instead of away from it.
  func testTheTopStripSitsInTheTitleBarRowAndTheOverlayOpensAwayFromTheEdge() {
    let top = launchApp(settings: docked)
    _ = waitForTerminal(in: top)

    // The traffic lights end about 70 points from the window's left edge. The title bar row is
    // under 40 points tall.
    let window = mainWindow(in: top).frame
    let palette = field(in: top).frame

    XCTAssertLessThan(palette.maxY, window.minY + 40, "the palette sits below the title bar row")
    XCTAssertGreaterThan(palette.minX, window.minX + 70, "the palette covers the traffic lights")

    activate(in: top)
    XCTAssertGreaterThanOrEqual(results(in: top).frame.minY, palette.maxY)
    top.terminate()

    let bottom = launchApp(settings: ["paletteMode": "docked", "paletteDockEdge": "bottom"])
    _ = waitForTerminal(in: bottom)

    activate(in: bottom)
    XCTAssertLessThanOrEqual(results(in: bottom).frame.maxY, field(in: bottom).frame.minY)
  }

  /// Catches a docked overlay over a split that resizes a pane or moves the divider, lets a drag on
  /// the results reach the divider under them, or sends a click or keys to the wrong pane. The
  /// planted window holds three terminals, with the vertical divider at its middle, and the
  /// palette and the status bar sit at the bottom. The test first checks that the results cover the
  /// divider and two panes, so the frame comparisons prove something. Frames come from
  /// accessibility, and each must match exactly before and after.
  ///
  /// It does not judge the pointer's shape over the results, which no query reads, and it does not
  /// read a terminal's selection.
  func testADockedPaletteOverASplitResizesNothingAndHandsClicksToThePaneUnderIt() throws {
    let shell =
      #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":700},"highWaterMark":5,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shell)}},
      {"weight":0.5,"node":{"kind":"split","id":5,"axis":"column","children":[
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(shell)}},
      {"weight":0.5,"node":{"kind":"pane","id":4,"applet":\(shell)}}]}}]}}]}
      """)

    let app = launchApp(
      settings: [
        "paletteMode": "docked", "paletteDockEdge": "bottom", "statusBarPosition": "bottom",
      ])
    let window = mainWindow(in: app)
    let left = window.groups["pane-1"]
    let upper = window.groups["pane-2"]
    let lower = window.groups["pane-4"]

    for pane in [left, upper, lower] {
      XCTAssertTrue(
        waitFor(pane.textViews["terminal"], timeout: 40) { $0.contains("% ") },
        "\(pane.identifier) never showed a prompt")
    }

    XCTAssertTrue(waitForForeground(app, activating: true))

    let divider = try XCTUnwrap(
      window.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH 'divider-'"))
        .allElementsBoundByIndex.first { $0.frame.height > $0.frame.width },
      "the window has no vertical divider")
    let frames = { [left.frame, upper.frame, lower.frame, divider.frame] }

    left.textViews["terminal"].click()
    XCTAssertTrue(waitFor(left, timeout: 5) { $0 == "focused" })

    let before = frames()

    activate(in: app)

    let card = results(in: app).frame

    XCTAssertTrue(card.intersects(divider.frame), "the results \(card) miss the divider")
    XCTAssertTrue(card.intersects(left.frame), "the results \(card) miss the left pane")
    XCTAssertTrue(card.intersects(lower.frame), "the results \(card) miss the lower-right pane")
    XCTAssertEqual(frames(), before, "activation moved a pane or the divider")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(results(in: app)))
    app.typeText("echo left-kept\n")
    XCTAssertTrue(
      waitFor(left.textViews["terminal"], timeout: 20) { $0.contains("left-kept") },
      "the keys after Escape did not reach the left pane. \(focusReport(app))")

    let origin = window.coordinate(withNormalizedOffset: .zero)

    activate(in: app)

    // Each `frame` read is an accessibility query of about a quarter second, so the pane's frame
    // is read once. Reading it per spot cost 324 queries and ran past the test's allowance.
    let open = results(in: app).frame
    let target = lower.frame
    let spots = stride(from: 0.1, through: 0.9, by: 0.1).flatMap { dx in
      stride(from: 0.1, through: 0.9, by: 0.1).map { dy in
        CGPoint(x: target.minX + target.width * dx, y: target.minY + target.height * dy)
      }
    }
    let spot = try XCTUnwrap(
      spots.first { !open.insetBy(dx: -4, dy: -4).contains($0) },
      "the results \(open) cover the whole lower-right pane")

    origin.withOffset(CGVector(dx: spot.x - window.frame.minX, dy: spot.y - window.frame.minY))
      .click()

    XCTAssertTrue(waitUntilGone(results(in: app)), "the click did not deactivate the palette")
    XCTAssertTrue(
      waitFor(lower, timeout: 10) { $0 == "focused" },
      "the click at \(spot), outside the results \(open), did not focus the lower-right pane "
        + "\(target). \(focusReport(app))")
    XCTAssertEqual(frames(), before)

    app.typeText("echo lower-got\n")
    XCTAssertTrue(
      waitFor(lower.textViews["terminal"], timeout: 20) { $0.contains("lower-got") },
      "the keys did not reach the clicked pane. \(focusReport(app))")

    activate(in: app)
    app.typeText("split down")

    let row = app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(
        matching: NSPredicate(
          format: "label == %@ AND value BEGINSWITH %@", "Split Down", "Command"))

    XCTAssertTrue(row.appears(timeout: 5), "no Split Down row")
    row.click()

    XCTAssertTrue(waitUntilGone(results(in: app)), "the Split Down row left the results up")

    // Pane numbers share one counter with the splits that hold them, so the new pane is found as
    // the pane that is none of the planted ones.
    let planted = ["pane-1", "pane-2", "pane-4"]
    let added = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND NOT (identifier IN %@)", planted)
    ).firstMatch

    XCTAssertTrue(added.appears(timeout: 10), "Split Down opened no pane")

    let addedFrame = added.frame

    XCTAssertTrue(
      before[2].insetBy(dx: -2, dy: -2).contains(addedFrame),
      "the new pane \(addedFrame) is not inside the lower-right pane's place \(before[2])")
    XCTAssertEqual(left.frame, before[0], "Split Down changed the left pane")

    XCTAssertEqual(upper.frame, before[1], "Split Down changed the upper-right pane")

    // Last, since a press on the results may run what it lands on. The press starts on the card
    // where the divider runs underneath, away from every row when the card has room. Only frames
    // of elements known to exist are read, so no query waits on a pane that is gone.
    left.textViews["terminal"].click()
    XCTAssertTrue(waitFor(left, timeout: 5) { $0 == "focused" }, "the left pane took no focus")

    let settledFrames = { [left.frame, upper.frame, added.frame, divider.frame] }
    let settled = settledFrames()

    activate(in: app)

    let shown = results(in: app).frame
    // One snapshot of the card, since reading each row in turn fails when the palette rebuilds
    // its rows between the count and the read.
    var rowFrames: [CGRect] = []
    func collectRows(_ node: XCUIElementSnapshot) {
      if node.identifier == "command-palette-row" { rowFrames.append(node.frame) }
      node.children.forEach(collectRows)
    }
    if let card = try? results(in: app).snapshot() { collectRows(card) }
    let pressY =
      [shown.minY + 3, shown.maxY - 3, shown.midY].first { y in
        !rowFrames.contains { $0.minY <= y && y <= $0.maxY }
      } ?? shown.midY
    let overDivider = origin.withOffset(
      CGVector(dx: divider.frame.midX - window.frame.minX, dy: pressY - window.frame.minY))

    XCTAssertTrue(
      shown.contains(CGPoint(x: divider.frame.midX, y: pressY)),
      "the results \(shown) no longer cover the divider")
    overDivider.press(
      forDuration: 0.3, thenDragTo: overDivider.withOffset(CGVector(dx: 120, dy: 0)))

    XCTAssertEqual(settledFrames(), settled, "a drag on the results moved the divider or a pane")
  }

  /// Catches a Settings row that does not reach the window live, in either direction.
  func testTheSettingsWindowSwitchesTheModeLive() {
    let app = launchApp()
    _ = waitForTerminal(in: app)
    XCTAssertFalse(field(in: app).exists, "a floating palette is hidden")

    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.appears(timeout: 5))

    settings.radioGroups["palette-mode-control"].radioButtons["Docked"].click()
    settings.radioGroups["palette-dock-edge-control"].radioButtons["Bottom"].click()
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(settings, timeout: 5))

    XCTAssertTrue(field(in: app).appears(timeout: 5), "the palette did not dock")
    XCTAssertGreaterThan(
      field(in: app).frame.minY, mainWindow(in: app).frame.midY, "the palette did not move down")
  }

  /// Catches a docked palette that selects a foreign row and outlines nothing, or outlines the
  /// wrong pane. With a terminal focused beside a text viewer, the docked overlay selects the text
  /// viewer's Reload, and the viewer's pane wears the outline while the terminal keeps the focus
  /// marker.
  func testADockedForeignRowOutlinesItsPane() throws {
    let shell =
      #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-docked-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent("notes.md")
    try Data("# Notes\n\nA line.\n".utf8).write(to: file)

    let viewer =
      #"{"type":"text-viewer","version":1,"payload":{"startDirectory":"\#(folder.path)","path":"\#(file.path)"}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shell)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(viewer)}}]}}]}
      """)

    let app = launchApp(settings: ["paletteMode": "docked", "appearance": "light"])
    _ = waitForTerminal(in: app)

    activate(in: app)
    app.typeText("reload")

    let reload = app.descendants(matching: .any).matching(identifier: "command-palette-row")
      .element(
        matching: NSPredicate(
          format: "label == 'Reload' AND value BEGINSWITH 'Text Viewer command'"))

    XCTAssertTrue(reload.appears(timeout: 5), "the viewer's Reload was not listed")
    XCTAssertTrue(pollUntil(timeout: 5) { reload.isSelected }, "the row was not selected")

    let target = mainWindow(in: app).groups["pane-2"]
    let origin = mainWindow(in: app).groups["pane-1"]

    XCTAssertTrue(
      waitFor(target, timeout: 10) { $0.contains("palette target") },
      "the docked palette did not outline the pane: \(String(describing: target.value))")
    XCTAssertEqual(origin.value as? String, "focused")

    guard waitForForeground(app, activating: true) else {
      return XCTFail("uniterm was not frontmost, so no screenshot was taken")
    }

    let shot = mainWindow(in: app).screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = "2-docked-foreign-row-outlined"
    attachment.lifetime = .keepAlways
    add(attachment)

    if let folder = ProcessInfo.processInfo.environment["UNITERM_UI_SHOTS"] {
      try? shot.pngRepresentation.write(
        to: URL(fileURLWithPath: folder).appendingPathComponent("2-docked-foreign-row-outlined.png")
      )
    }

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(results(in: app)))
    XCTAssertTrue(
      waitFor(target, timeout: 10) { !$0.contains("palette target") },
      "deactivating the docked palette left the outline")
  }
}
