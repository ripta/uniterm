import CoreGraphics
import ImageIO
import XCTest

/// A canvas pane in the real app. A restored canvas declares an exec driver, the package tests'
/// perl fixture, read from the source tree. The user runs it and approves it once, and the driver
/// draws two shapes and commits.
///
/// What only the real app shows: the launcher's Canvas row, the drawing on screen, the drag and the
/// wheel reaching the view, the pane's screenshot, Clear Canvas in its menu and Cmd-Z after it, and
/// the colors in each appearance. The canvas view's accessibility value names its revision, its
/// shapes, its zoom, and its pan, so the tests read state from it, not from pixels. The package
/// tests prove the rules on owners, staging, bounds, and colors.
@MainActor
final class CanvasUITests: UnitermUITestCase {
  private static var driverScript: String {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Packages/UnitermKit/Tests/ExecTestSupport/Fixtures/driver.pl").path
  }

  /// Two boxes filled with the theme's blue, the second across most of the extent, so a pixel in
  /// the middle of a screenshot is the box's color.
  private static let draw =
    #"{"name":"add","arguments":{"layer":"nodes","shapes":["#
    + #"{"type":"rect","id":"wide","origin":{"x":100,"y":100},"size":{"width":600,"height":400},"#
    + #""style":{"fill":"blue","stroke":"text","stroke-width":4}},"#
    + #"{"type":"circle","id":"dot","center":{"x":120,"y":120},"radius":40,"#
    + #""style":{"fill":"peach"}}]}}"#

  private static let commit = #"{"name":"commit","arguments":{}}"#

  /// Plants one window whose only pane is an empty canvas with the drawing driver declared.
  private func plantCanvas() throws {
    let control: [String: Any] = [
      "access": "disconnected", "driver": "exec",
      "exec": [
        "argv": [
          "/usr/bin/perl", Self.driverScript, "script", "canvas", "0.0", Self.draw, Self.commit,
        ],
        "environmentKeys": [String](),
      ],
    ]
    let layout: [String: Any] = [
      "version": 3,
      "windows": [
        [
          "frame": ["x": 120, "y": 120, "width": 1000, "height": 640], "highWaterMark": 1,
          "tree": [
            "kind": "pane", "id": 1, "control": control,
            "applet": ["type": "canvas", "version": 1, "payload": [String: Any]()],
          ],
        ]
      ],
    ]

    let data = try JSONSerialization.data(withJSONObject: layout)
    try plantLayout(String(decoding: data, as: UTF8.self))
  }

  /// Launches with the planted canvas, runs its driver, approves it once, and waits for the drawing.
  /// Returns the app, its window, and the canvas view.
  private func launchDrawnCanvas(appearance: String = "light") throws -> (
    XCUIApplication, XCUIElement, XCUIElement
  ) {
    try plantCanvas()

    let app = launchApp(settings: ["appearance": appearance])

    XCTAssertTrue(waitForForeground(app, activating: true))

    let window = mainWindow(in: app)
    let run = window.buttons["pane-exec-run-1"]
    let canvas = window.descendants(matching: .any)["canvas-view"]

    XCTAssertTrue(run.appears(timeout: 20), "the restored canvas shows no Run")
    XCTAssertTrue(canvas.appears(timeout: 10), "the restored pane is not a canvas")
    XCTAssertTrue(
      waitFor(canvas, timeout: 5) { $0.hasPrefix("revision 0, 0 shapes") },
      "the restored canvas drew something before its driver ran")

    run.click()

    let status = window.staticTexts["pane-exec-status-1"]

    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("waits for approval") },
      "the run did not wait for approval")

    approveFromPanel(in: app)

    XCTAssertTrue(
      waitFor(canvas, timeout: 20) { $0.hasPrefix("revision 1, 2 shapes") },
      "the driver never drew. The canvas says '\(canvas.value as? String ?? "nothing")'")

    return (app, window, canvas)
  }

  /// Approves the pending launch once from the Pending Requests panel, opened from the Window menu.
  private func approveFromPanel(in app: XCUIApplication) {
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

  /// Catches a canvas the launcher does not offer, or one that opens as something else. The row
  /// opens an empty canvas, which says how it gets a drawing.
  ///
  /// Attaches `canvas-empty`.
  func testTheLauncherOpensAnEmptyCanvas() throws {
    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    XCTAssertTrue(waitForForeground(app, activating: true))

    app.typeKey("d", modifierFlags: [.command, .shift])

    let pane = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND value == 'focused'")
    ).firstMatch
    let row = pane.buttons["launcher-canvas"]

    XCTAssertTrue(row.appears(timeout: 5), "the launcher shows no Canvas row")
    row.click()
    pane.typeKey(.return, modifierFlags: [])

    let canvas = window.descendants(matching: .any)["canvas-view"]

    XCTAssertTrue(canvas.appears(timeout: 10), "no canvas opened")
    XCTAssertTrue(
      window.descendants(matching: .any)["canvas-empty"].appears(timeout: 5),
      "the empty canvas does not say how it gets a drawing")

    keepScreenshot(of: window, named: "canvas-empty")
  }

  /// Catches a driver whose drawing never reaches the screen, a drag that does not pan, and a wheel
  /// that does not zoom. The view's value carries the pan and the zoom.
  ///
  /// Attaches `canvas-drawn` and `canvas-panned-zoomed`.
  func testADriverDrawsAndTheUserPansAndZooms() throws {
    let (_, window, canvas) = try launchDrawnCanvas()

    keepScreenshot(of: window, named: "canvas-drawn")

    let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let end = start.withOffset(CGVector(dx: 80, dy: 40))

    start.click(forDuration: 0.2, thenDragTo: end)

    XCTAssertTrue(
      waitFor(canvas, timeout: 5) { !$0.contains("pan 0 0") },
      "the drag did not pan. The canvas says '\(canvas.value as? String ?? "nothing")'")

    sendWheel(deltaY: 40, at: canvas, in: window)

    XCTAssertTrue(
      waitFor(canvas, timeout: 5) { !$0.contains("zoom 1.00") },
      "the wheel did not zoom. The canvas says '\(canvas.value as? String ?? "nothing")'")

    keepScreenshot(of: window, named: "canvas-panned-zoomed")
  }

  /// Catches a canvas whose screenshot is refused, blank, or missing its drawing. The saved PNG is
  /// not one flat color.
  func testThePaneScreenshotHoldsTheDrawing() throws {
    let (app, window, _) = try launchDrawnCanvas()
    let target = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-canvas-\(UUID().uuidString).png")

    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    try saveFocusedTabScreenshot(to: target, in: app, window: window)

    let saved = try readSavedScreenshot(at: target)

    XCTAssertGreaterThan(saved.width, 0)
    XCTAssertFalse(saved.isOneFlatColor, "the screenshot holds no drawing")
  }

  /// Catches a Clear Canvas missing from its menu, one that leaves the drawing, and one Cmd-Z
  /// cannot bring back.
  ///
  /// Attaches `canvas-cleared`.
  func testClearCanvasEmptiesTheSceneAndUndoBringsItBack() throws {
    let (app, window, canvas) = try launchDrawnCanvas()

    canvas.click()
    app.menuBars.menuBarItems["Canvas"].click()

    let item = app.menuBars.menuItems["Clear Canvas"]

    XCTAssertTrue(item.appears(timeout: 5), "the Canvas menu has no Clear Canvas")
    XCTAssertTrue(item.isEnabled, "Clear Canvas is off with a drawing on the canvas")
    item.click()

    XCTAssertTrue(
      waitFor(canvas, timeout: 5) { $0.hasPrefix("revision 2, 0 shapes") },
      "Clear Canvas left the drawing. The canvas says '\(canvas.value as? String ?? "nothing")'")

    keepScreenshot(of: window, named: "canvas-cleared")

    app.typeKey("z", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(canvas, timeout: 5) { $0.hasPrefix("revision 3, 2 shapes") },
      "undo did not bring the drawing back. The canvas says '\(canvas.value as? String ?? "")'")
  }

  /// Catches token colors drawn in one flavor whatever the appearance. The middle of the saved
  /// screenshot is the box's blue, Latte's in light and Mocha's in dark.
  ///
  /// Attaches `canvas-light` and `canvas-dark`.
  func testTokenColorsFollowTheAppearance() throws {
    let expected: [(appearance: String, blue: (Int, Int, Int))] = [
      ("light", (0x1E, 0x66, 0xF5)), ("dark", (0x89, 0xB4, 0xFA)),
    ]

    for (appearance, blue) in expected {
      let (app, window, _) = try launchDrawnCanvas(appearance: appearance)
      let target = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("uniterm-canvas-\(appearance)-\(UUID().uuidString).png")

      defer { try? FileManager.default.removeItem(at: target) }

      keepScreenshot(of: window, named: "canvas-\(appearance)")
      try saveFocusedTabScreenshot(to: target, in: app, window: window)

      let middle = try centerPixel(of: target)

      XCTAssertTrue(
        abs(middle.0 - blue.0) <= 24 && abs(middle.1 - blue.1) <= 24
          && abs(middle.2 - blue.2) <= 24,
        "in \(appearance) the box drew \(middle), not \(blue)")

      app.terminate()
    }
  }

  /// The color at the middle of a saved PNG.
  private func centerPixel(of url: URL) throws -> (Int, Int, Int) {
    let data = try Data(contentsOf: url)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var pixel = [UInt8](repeating: 0, count: 4)

    pixel.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

      context.draw(
        image,
        in: CGRect(
          x: -(image.width / 2), y: -(image.height / 2), width: image.width,
          height: image.height))
    }

    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
  }

  /// Keeps a screenshot of uniterm's own element, never of the screen.
  private func keepScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
