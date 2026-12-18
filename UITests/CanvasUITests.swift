import CoreGraphics
import ImageIO
import XCTest

/// A canvas pane in the real app. A restored canvas declares an exec driver, the package tests'
/// perl fixture, read from the source tree. The user runs it and approves it once, and the driver
/// draws two shapes and commits.
///
/// What only the real app shows: the launcher's Canvas row, the drawing on screen, the drag and the
/// wheel reaching the view, a click reaching the driver while a drag sends none, the pane's
/// screenshot, Clear Canvas in its menu and Cmd-Z after it, and the colors in each appearance. The
/// canvas view's accessibility value names its revision, its shapes, its zoom, and its pan, so the
/// tests read state from it, not from pixels. The package tests prove the rules on owners, staging,
/// bounds, and colors.
@MainActor
final class CanvasUITests: UnitermUITestCase {
  /// Two boxes filled with the theme's blue, the second across most of the extent, so a pixel in
  /// the middle of a screenshot is the box's color.
  private static let draw =
    #"{"name":"add","arguments":{"layer":"nodes","shapes":["#
    + #"{"type":"rect","id":"wide","origin":{"x":100,"y":100},"size":{"width":600,"height":400},"#
    + #""style":{"fill":"blue","stroke":"text","stroke-width":4}},"#
    + #"{"type":"circle","id":"dot","center":{"x":120,"y":120},"radius":40,"#
    + #""style":{"fill":"peach"}}]}}"#

  private static let commit = #"{"name":"commit","arguments":{}}"#

  /// The same drawing with the wide box and the dot clickable.
  private static let clickableDraw =
    draw
    .replacingOccurrences(of: #""stroke-width":4}"#, with: #""stroke-width":4,"clickable":true}"#)
    .replacingOccurrences(of: #""fill":"peach"}"#, with: #""fill":"peach","clickable":true}"#)

  /// What the driver sends on its first click on each shape. A click on the wide box adds two
  /// markers and commits, so it shows as revision 2 with four shapes. A click on the dot adds one
  /// and commits, so after nothing else it shows as revision 2 with three shapes. The counts tell
  /// the two apart, so a test sees which click reached the driver first.
  private static let onClick = [
    #"{"on-click":"wide","name":"add","arguments":{"layer":"marks","shapes":["#
      + #"{"type":"circle","id":"wide-1","center":{"x":400,"y":300},"radius":30,"#
      + #""style":{"fill":"red"}},"#
      + #"{"type":"circle","id":"wide-2","center":{"x":500,"y":300},"radius":30,"#
      + #""style":{"fill":"red"}}]}}"#,
    #"{"on-click":"wide","name":"commit","arguments":{}}"#,
    #"{"on-click":"dot","name":"add","arguments":{"layer":"marks","shapes":["#
      + #"{"type":"circle","id":"dot-1","center":{"x":400,"y":400},"radius":30,"#
      + #""style":{"fill":"green"}}]}}"#,
    #"{"on-click":"dot","name":"commit","arguments":{}}"#,
  ]

  /// Two circles fitted to the same label, so their radii match whatever the fonts measure, and a
  /// clickable connector between them with a label 40 units above its middle. The route runs from
  /// one circle's outline to the other's along y 300, so its middle is 400 by 300, and the label's
  /// middle is 400 by 260, past the reach of the connector's stroke. A click on the label adds a
  /// marker and commits, so it shows as revision 2 with four shapes.
  private static let labeledEdge = [
    #"{"name":"add","arguments":{"layer":"n","shapes":["#
      + #"{"type":"circle","id":"a","center":{"x":200,"y":300},"#
      + #""label":{"text":"Node","fit":true},"style":{"fill":"surface0"}},"#
      + #"{"type":"circle","id":"b","center":{"x":600,"y":300},"#
      + #""label":{"text":"Node","fit":true},"style":{"fill":"surface0"}},"#
      + #"{"type":"connector","id":"edge","from":"a","to":"b","end-marker":"arrow","#
      + #""label":{"text":"edge","offset":40,"background":"surface1"},"#
      + #""style":{"clickable":true}}]}}"#,
    commit,
    #"{"on-click":"edge","name":"add","arguments":{"layer":"marks","shapes":["#
      + #"{"type":"circle","id":"mark","center":{"x":400,"y":500},"radius":20,"#
      + #""style":{"fill":"red"}}]}}"#,
    #"{"on-click":"edge","name":"commit","arguments":{}}"#,
  ]

  /// Launches with a planted canvas whose driver draws, runs it, approves it once, and waits for the
  /// drawing of `shapes` shapes. A driver that reacts to clicks makes the wide box clickable, and
  /// redraws on its first click. `messages`, when given, replaces both drawings. Returns the app,
  /// its window, and the canvas view.
  private func launchDrawnCanvas(
    appearance: String = "light", reactsToClicks: Bool = false, messages: [String]? = nil,
    shapes: Int = 2
  ) throws -> (XCUIApplication, XCUIElement, XCUIElement) {
    try launchCanvasDrawing(
      messages
        ?? (reactsToClicks
          ? [Self.clickableDraw, Self.commit] + Self.onClick : [Self.draw, Self.commit]),
      appearance: appearance, shapes: shapes)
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

  /// Catches a click on a clickable shape that never reaches the driver in the real app. The
  /// driver adds a marker and commits when the click arrives, so the view's revision moves to 2.
  ///
  /// Attaches `canvas-clicked`.
  func testAClickOnAShapeReachesTheDriverAndItRedraws() throws {
    let (_, window, canvas) = try launchDrawnCanvas(reactsToClicks: true)

    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    XCTAssertTrue(
      waitFor(canvas, timeout: 10) { $0.hasPrefix("revision 2, 4 shapes") },
      "the click never reached the driver. The canvas says '\(canvas.value as? String ?? "")'")

    keepScreenshot(of: window, named: "canvas-clicked")
  }

  /// Catches a drag that sends a click as well as panning. The drag starts on the wide box, and a
  /// plain click on the dot follows it. The dot's click alone shows as revision 2 with three
  /// shapes. Had the drag sent a click, the wide box's markers would land first, and the canvas
  /// would never show that state.
  func testADragSendsNoClickToTheDriver() throws {
    let (_, _, canvas) = try launchDrawnCanvas(reactsToClicks: true)
    let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 80, dy: 40)))

    XCTAssertTrue(
      waitFor(canvas, timeout: 5) { !$0.contains("pan 0 0") },
      "the drag did not pan. The canvas says '\(canvas.value as? String ?? "nothing")'")

    try scenePoint(x: 120, y: 120, of: canvas).click()

    XCTAssertTrue(
      waitFor(canvas, timeout: 10) { $0.hasPrefix("revision 2, 3 shapes") },
      "the drag sent a click, or the click on the dot never reached the driver. The canvas says "
        + "'\(canvas.value as? String ?? "")'")
  }

  /// Catches a label along a connector that takes no click in the real app, or whose click names
  /// something other than the connector. The click lands on the label, past the reach of the
  /// connector's stroke, and the driver redraws only for a click that names the connector.
  ///
  /// Attaches `canvas-connector-label`.
  func testAClickOnAConnectorLabelReachesTheDriver() throws {
    let (_, window, canvas) = try launchDrawnCanvas(messages: Self.labeledEdge, shapes: 3)

    keepScreenshot(of: window, named: "canvas-connector-label")
    try scenePoint(x: 400, y: 260, of: canvas).click()

    XCTAssertTrue(
      waitFor(canvas, timeout: 10) { $0.hasPrefix("revision 2, 4 shapes") },
      "the click on the label never reached the driver. The canvas says "
        + "'\(canvas.value as? String ?? "")'")
  }

  /// The place on screen that shows a point of the 800 by 600 extent, under the pan the view's
  /// value reports. The zoom must be the fit.
  private func scenePoint(x: Double, y: Double, of canvas: XCUIElement) throws -> XCUICoordinate {
    let value = canvas.value as? String ?? ""
    let parts = try XCTUnwrap(value.range(of: #"pan -?\d+ -?\d+"#, options: .regularExpression))
    let numbers = value[parts].split(separator: " ").dropFirst().compactMap { Double($0) }

    let pan = try XCTUnwrap(numbers.count == 2 ? (numbers[0], numbers[1]) : nil, value)
    let size = canvas.frame.size
    let scale = min(size.width / 800, size.height / 600)
    let left = (size.width - 800 * scale) / 2 + pan.0
    let top = (size.height - 600 * scale) / 2 + pan.1

    XCTAssertTrue(value.contains("zoom 1.00"), value)

    return canvas.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: left + x * scale, dy: top + y * scale))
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

  /// Catches a scene that a quit and a relaunch lose, or that comes back live. The driver draws, the
  /// app quits, and the relaunch over the same layout folder shows the drawing from the canvas's
  /// scene file, with the Earlier run segment, and runs nothing.
  ///
  /// Attaches `canvas-relaunched`.
  func testARelaunchShowsTheSceneAsFromAnEarlierRun() throws {
    let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
    let (app, window, _) = try launchCanvasDrawing(
      [Self.draw, Self.commit], shapes: 2, arguments: closeWindowsOnQuit)

    app.typeKey("q", modifierFlags: .command)

    // A running exec driver does not make a close or a quit ask, as with the map and the image
    // viewer. The quit goes straight through.
    XCTAssertTrue(
      app.wait(for: .notRunning, timeout: 15),
      "the app did not quit. It shows \(window.sheets.count) sheets")

    let relaunched = launchApp(arguments: closeWindowsOnQuit, settings: ["appearance": "light"])
    let restored = mainWindow(in: relaunched)
    let canvas = restored.descendants(matching: .any)["canvas-view"]

    XCTAssertTrue(canvas.appears(timeout: 20), "the relaunch shows no canvas")
    XCTAssertTrue(
      waitFor(canvas, timeout: 10) {
        $0.hasPrefix("revision 1, 2 shapes") && $0.hasSuffix(", from an earlier run")
      },
      "the relaunch lost the scene, or shows it live. The canvas says "
        + "'\(canvas.value as? String ?? "nothing")'")

    keepScreenshot(of: restored, named: "canvas-relaunched")
  }

  /// The check id of the canvas states a person judges by hand.
  private static let canvasLookCheck = "uterm-010-m1-canvas-look"

  /// Catches token colors drawn in one flavor whatever the appearance. The middle of the saved
  /// screenshot is the box's blue, Latte's in light.
  ///
  /// It also keeps the canvas in each Light state a person judges: the drawn scene, an empty canvas,
  /// and a canvas whose scene file this build cannot read, with its warning. Each state asserts what
  /// the view's value or the status bar says before its screenshot. Every launch seeds light, so no
  /// launch can read another appearance from the settings suite.
  func testTokenColorsFollowTheLightAppearance() throws {
    let app = try checkTokenColors(appearance: "light", blue: (0x1E, 0x66, 0xF5))

    app.terminate()

    try keepEmptyCanvasForReview(appearance: "light")

    let sidecar = UUID().uuidString
    let folder = layoutDirectory.appendingPathComponent("canvas", isDirectory: true)

    try plantCanvas(payload: #"{"sidecar":"\#(sidecar)"}"#)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("this is not a scene file\n".utf8).write(
      to: folder.appendingPathComponent("\(sidecar).v2.json"))

    let unread = launchApp(settings: ["appearance": "light"])
    let unreadWindow = mainWindow(in: unread)

    XCTAssertTrue(
      unreadWindow.descendants(matching: .any)["canvas-view"].appears(timeout: 20),
      "a canvas whose scene file cannot be read did not restore as a canvas")
    XCTAssertTrue(
      segment("Scene not loaded", in: unreadWindow).appears(timeout: 10),
      "no Scene not loaded segment")

    settleForScreenshot()
    keepForReview(unreadWindow, check: Self.canvasLookCheck, name: "not-loaded-light")
  }

  /// The same check in dark, where the box is Mocha's blue. It is a test of its own, so its launch
  /// has a settings suite no earlier launch wrote. A launch into a suite another process wrote can
  /// keep reading that process's value. See `makeDefaults` in the app delegate.
  ///
  /// It also keeps the canvas in each Dark state a person judges: the drawn scene, the same scene
  /// relaunched from its scene file with its segment, and an empty canvas. Every launch seeds dark.
  func testTokenColorsFollowTheDarkAppearance() throws {
    let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
    let app = try checkTokenColors(
      appearance: "dark", blue: (0x89, 0xB4, 0xFA), arguments: closeWindowsOnQuit)

    // The scene stays for the relaunch, which shows it from its scene file. A quit writes the file
    // and asks nothing, as in `testARelaunchShowsTheSceneAsFromAnEarlierRun`.
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "the app did not quit")

    let relaunched = launchApp(arguments: closeWindowsOnQuit, settings: ["appearance": "dark"])
    let restored = mainWindow(in: relaunched)
    let earlier = restored.descendants(matching: .any)["canvas-view"]

    XCTAssertTrue(earlier.appears(timeout: 20), "the relaunch shows no canvas")
    XCTAssertTrue(
      waitFor(earlier, timeout: 10) { $0.hasSuffix(", from an earlier run") },
      "the relaunch does not show the scene as from an earlier run. The canvas says "
        + "'\(earlier.value as? String ?? "nothing")'")
    XCTAssertTrue(
      segment("Earlier run", in: restored).appears(timeout: 10), "no Earlier run segment")

    settleForScreenshot()
    keepForReview(restored, check: Self.canvasLookCheck, name: "earlier-run-dark")
    relaunched.terminate()

    try keepEmptyCanvasForReview(appearance: "dark")
  }

  /// Launches the drawn scene in `appearance`, keeps it for review, and checks that the middle of
  /// the saved screenshot is `blue`. Returns the app, still running, for the caller to end.
  private func checkTokenColors(
    appearance: String, blue: (Int, Int, Int), arguments: [String] = []
  ) throws -> XCUIApplication {
    let (app, window, _) = try launchCanvasDrawing(
      [Self.draw, Self.commit], appearance: appearance, shapes: 2, arguments: arguments)
    let target = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-canvas-\(appearance)-\(UUID().uuidString).png")

    defer { try? FileManager.default.removeItem(at: target) }

    settleForScreenshot()
    keepForReview(window, check: Self.canvasLookCheck, name: "drawn-\(appearance)")
    try saveFocusedTabScreenshot(to: target, in: app, window: window)

    let middle = try centerPixel(of: target)

    // The kept log's appearance lines name the setting the app read at launch.
    XCTAssertTrue(
      abs(middle.0 - blue.0) <= 24 && abs(middle.1 - blue.1) <= 24
        && abs(middle.2 - blue.2) <= 24,
      "in \(appearance) the box drew \(middle), not \(blue)")

    return app
  }

  /// Launches an empty canvas in `appearance` and keeps it for review.
  private func keepEmptyCanvasForReview(appearance: String) throws {
    try plantCanvas(payload: "{}")

    let empty = launchApp(settings: ["appearance": appearance])
    let emptyWindow = mainWindow(in: empty)

    XCTAssertTrue(
      emptyWindow.descendants(matching: .any)["canvas-empty"].appears(timeout: 20),
      "the empty canvas does not say how it gets a drawing")

    settleForScreenshot()
    keepForReview(emptyWindow, check: Self.canvasLookCheck, name: "empty-\(appearance)")
    empty.terminate()
  }

  /// The status bar segment that reads `text`.
  private func segment(_ text: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH 'status-applet-' AND (value == %@ OR label == %@)", text,
        text)
    ).firstMatch
  }

  /// Plants one window whose only pane is a canvas with no driver, at description version 2 with
  /// `payload`.
  private func plantCanvas(payload: String) throws {
    try plantLayout(
      """
      {"version":3,"windows":[{"frame":{"x":120,"y":120,"width":1000,"height":640},\
      "highWaterMark":1,"focusedPane":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"canvas","version":2,"payload":\(payload)}}}]}
      """)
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

  /// Catches an Export as SVG missing from the Canvas menu, a panel that suggests another name, a
  /// file that is not written, and a label's markup that reaches the file as markup. The label
  /// holds `</text><script>`, and the written file parses with no script element and the label as
  /// its text.
  func testExportAsSVGFromTheCanvasMenuWritesTheFile() throws {
    let (app, window, canvas) = try launchDrawnCanvas(messages: Self.markupDraw, shapes: 1)
    let target = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-canvas-\(UUID().uuidString).svg")

    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    canvas.click()
    app.menuBars.menuBarItems["Canvas"].click()

    let item = app.menuBars.menuItems["Export as SVG\u{2026}"]

    XCTAssertTrue(item.appears(timeout: 5), "the Canvas menu has no Export as SVG")
    XCTAssertTrue(item.isEnabled, "Export as SVG is off with a drawing on the canvas")
    item.click()

    try answerCanvasExport(with: target, in: window)

    let file = try CanvasExportFile(contentsOf: target)

    XCTAssertTrue(file.parsed, "the exported file is not XML")
    XCTAssertFalse(file.elements.contains("script"), "the label's markup became an element")
    XCTAssertTrue(file.texts.contains(Self.markup), "the label's text is not in the file")
  }

  /// A 300 by 200 scene on a translucent teal background, with every shape type. A red box and a
  /// green circle overlap, the circle on top. A blue ellipse and an amber triangle stand alone. A
  /// circle clips a label too long for it, a box fits its label, and a connector from the box to
  /// the ellipse has a dot, an arrow, and a label with a background. No shape touches the extent's
  /// edge, so the background shows along all four.
  private static let svgScene: [String] = [
    #"{"name":"set-extent","arguments":{"width":300,"height":200}}"#,
    ##"{"name":"set-background","arguments":{"color":"#2a9d8f80"}}"##,
    #"{"name":"add","arguments":{"layer":"scene","shapes":["#
      + svgShapes.joined(separator: ",") + "]}}",
    commit,
  ]

  /// The shapes of `svgScene`, in draw order, each as the driver sends it.
  private static let svgShapes: [String] = [
    #"{"type":"rect","id":"r","origin":{"x":20,"y":20},"size":{"width":100,"height":70},"#
      + ##""style":{"fill":"#c84040","stroke":"#202020","stroke-width":2}}"##,
    #"{"type":"circle","id":"c","center":{"x":130,"y":80},"radius":35,"#
      + ##""style":{"fill":"#3c9a3c"}}"##,
    #"{"type":"ellipse","id":"e","center":{"x":235,"y":45},"radius-x":45,"radius-y":25,"#
      + ##""style":{"fill":"#4062c8"}}"##,
    #"{"type":"path","id":"p","segments":[{"type":"move","to":{"x":200,"y":120}},"#
      + #"{"type":"line","to":{"x":285,"y":120}},{"type":"line","to":{"x":242,"y":185}},"#
      + ##"{"type":"close"}],"style":{"fill":"#d0a030"}}"##,
    #"{"type":"line","id":"l","from":{"x":140,"y":190},"to":{"x":185,"y":160},"#
      + ##""style":{"stroke":"#202020","stroke-width":2}}"##,
    #"{"type":"text","id":"t","anchor":{"x":20,"y":190},"text":"Plain text","#
      + #""font":{"size":11}}"#,
    #"{"type":"circle","id":"clip","center":{"x":45,"y":135},"radius":22,"#
      + #""label":{"text":"A long clipped label"},"style":{"fill":"surface1"}}"#,
    #"{"type":"rect","id":"fit","origin":{"x":85,"y":130},"#
      + #""label":{"text":"Fitted","fit":true},"style":{"fill":"surface0"}}"#,
    #"{"type":"connector","id":"k","from":"r","to":"e","start-marker":"dot","#
      + #""end-marker":"arrow","label":{"text":"edge","background":"surface1"}}"#,
  ]

  /// Points of `svgScene` with an opaque literal fill and nothing drawn over them, and the color
  /// each must show. The overlap's green proves the circle draws above the box.
  private static let svgSamples: [(name: String, x: Double, y: Double, color: (Int, Int, Int))] = [
    ("the box alone", 40, 35, (0xC8, 0x40, 0x40)),
    ("the circle alone", 150, 95, (0x3C, 0x9A, 0x3C)),
    ("the overlap", 110, 70, (0x3C, 0x9A, 0x3C)),
    ("the ellipse", 235, 45, (0x40, 0x62, 0xC8)),
    ("the triangle", 242, 145, (0xD0, 0xA0, 0x30)),
  ]

  /// `#2a9d8f` at alpha `0x80` blended over the appearance's mantle, Latte's `#e6e9ef` and Mocha's
  /// `#181825`. The pane and the file both paint this opaque blend.
  private static let svgBackground: [String: (Int, Int, Int)] = [
    "light": (136, 195, 191), "dark": (33, 91, 90),
  ]

  private static let shellApplet: [String: Any] = [
    "type": "terminal", "version": 1,
    "payload": ["mode": "shell", "tabs": [["workingDirectory": NSNull()]], "selectedTab": 0],
  ]

  private static let blankBrowserApplet: [String: Any] = [
    "type": "browser", "version": 1,
    "payload": ["tabs": [["url": "about:blank", "title": "Blank"]], "selected": 0],
  ]

  /// Keeps a scene and the SVG file it exports, opened in a browser pane, in Light for a person to
  /// judge. See `checkExportedSVG(appearance:)`.
  func testAnExportedSVGDrawsAsThePaneDoesInLight() throws {
    try checkExportedSVG(appearance: "light")
  }

  /// The Dark half of `testAnExportedSVGDrawsAsThePaneDoesInLight`. It is a test of its own, so its
  /// one launch seeds a settings suite no Light launch wrote. A Dark launch after a Light one in the
  /// same suite read `light` in CI.
  func testAnExportedSVGDrawsAsThePaneDoesInDark() throws {
    try checkExportedSVG(appearance: "dark")
  }

  /// Keeps a scene and the SVG file it exports, opened in a browser pane, in `appearance` for a
  /// person to judge. It also catches a file whose fills, z-order, or extent differ from the pane's.
  /// Both captures show the extent, found by its background color, with the proportions the scene
  /// declares, and each sample point shows its shape's color in both.
  ///
  /// The file is written into the loopback fixture server's folder and loaded from there, since the
  /// browser refuses `file:` addresses. The server starts from the terminal beside the canvas. The
  /// test cannot judge text, markers, or strokes, which the review does.
  private func checkExportedSVG(appearance: String) throws {
    let check = "uterm-010-m4-svg-matches-pane"
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    let (app, window, canvas) = try launchCanvasDrawing(
      Self.svgScene, appearance: appearance, shapes: 9,
      beside: [Self.shellApplet, Self.blankBrowserApplet])
    let canvasPane = window.groups["pane-1"]
    let browserPane = window.groups["pane-3"]
    let paneShot = URL(fileURLWithPath: scratch + "-svg-pane-\(appearance).png")
    let browserShot = URL(fileURLWithPath: scratch + "-svg-browser-\(appearance).png")
    let name = "scene-\(appearance).svg"

    addTeardownBlock {
      try? FileManager.default.removeItem(at: paneShot)
      try? FileManager.default.removeItem(at: browserShot)
    }

    let terminal = window.groups["pane-2"].textViews["terminal"]

    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("% ") }, "the shell never showed a prompt")
    terminal.click()

    let address = try server.start(in: self, app: app)

    canvas.click()
    settleForScreenshot()
    keepForReview(canvasPane, check: check, name: "pane-\(appearance)")
    try saveFocusedTabScreenshot(to: paneShot, in: app, window: window)

    canvas.click()
    app.menuBars.menuBarItems["Canvas"].click()

    let item = app.menuBars.menuItems["Export as SVG\u{2026}"]

    XCTAssertTrue(item.appears(timeout: 5), "the Canvas menu has no Export as SVG")
    item.click()

    try answerCanvasExport(
      with: URL(fileURLWithPath: server.root + "/pages/" + name), in: window)

    let field = browserPane.descendants(matching: .any)["browser-address"]

    XCTAssertTrue(field.appears(timeout: 10), "the browser pane has no address field")
    field.click()
    app.typeKey("a", modifierFlags: .command)
    app.typeText("http://127.0.0.1:\(address)/\(name)\n")

    XCTAssertTrue(server.waitForRequest("GET /\(name)"), "the browser never asked for the file")
    XCTAssertTrue(
      waitFor(field, timeout: 15) { $0.hasSuffix("/\(name)") },
      "the browser does not show the file's address")
    XCTAssertTrue(
      pollUntil(timeout: 20) { !self.segment("Loading", in: window).exists },
      "the browser never finished loading the file")

    settleForScreenshot()
    keepForReview(browserPane, check: check, name: "browser-\(appearance)")
    try saveFocusedTabScreenshot(to: browserShot, in: app, window: window)

    try expectTheSameDrawing(in: paneShot, and: browserShot, appearance: appearance)

    app.terminate()
  }

  /// Finds the extent in each capture by the background's color, and checks its proportions, a
  /// background point, and each of `svgSamples` against colors computed from the scene.
  private func expectTheSameDrawing(in pane: URL, and file: URL, appearance: String) throws {
    let background = try XCTUnwrap(Self.svgBackground[appearance])

    for (source, url) in [("the pane", pane), ("the file", file)] {
      let image = try SampledImage(contentsOf: url)
      let extent = try XCTUnwrap(
        image.bounds(near: background),
        "in \(appearance), no pixel of \(source)'s capture is the background \(background)")

      XCTAssertEqual(
        extent.width / extent.height, 1.5, accuracy: 0.05,
        "in \(appearance), \(source) draws the 300 by 200 extent as \(extent)")

      func check(_ what: String, x: Double, y: Double, _ expected: (Int, Int, Int)) {
        let point = (
          x: Int(extent.minX + CGFloat(x) / 300 * extent.width),
          y: Int(extent.minY + CGFloat(y) / 200 * extent.height)
        )
        let drawn = image.pixel(x: point.x, y: point.y)

        XCTAssertTrue(
          SampledImage.isClose(drawn, expected),
          "in \(appearance), \(source) shows \(what) at \(point) as \(drawn), not \(expected)")
      }

      check("the background", x: 270, y: 100, background)

      for sample in Self.svgSamples {
        check(sample.name, x: sample.x, y: sample.y, sample.color)
      }
    }
  }

  /// A label that holds markup a reader must never run.
  private static let markup = "</text><script>alert(1)</script>"

  /// One box whose label holds `markup`, and a commit.
  private static let markupDraw = [
    #"{"name":"add","arguments":{"layer":"nodes","shapes":["#
      + #"{"type":"rect","id":"box","origin":{"x":100,"y":100},"size":{"width":600,"height":400},"#
      + #""label":{"text":"</text><script>alert(1)</script>"},"style":{"fill":"surface0"}}]}}"#,
    commit,
  ]

  /// Keeps a screenshot of uniterm's own element, never of the screen.
  private func keepScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

/// What the canvas tests and the palette's canvas test share: a canvas whose driver draws, and the
/// save panel an export asks through.
extension UnitermUITestCase {
  private static var canvasDriverScript: String {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Packages/UnitermKit/Tests/ExecTestSupport/Fixtures/driver.pl").path
  }

  /// Plants one window whose first pane is an empty canvas with a driver that sends `messages`,
  /// launches, runs the driver, approves it once, and waits for the drawing of `shapes` shapes.
  /// Returns the app, its window, and the canvas view. `arguments` go to the app's launch.
  ///
  /// Each applet description in `beside` becomes a pane to the canvas's right, in a row of equal
  /// widths, numbered from 2. With none, the canvas is the window's only pane.
  func launchCanvasDrawing(
    _ messages: [String], appearance: String = "light", shapes: Int, arguments: [String] = [],
    beside: [[String: Any]] = []
  ) throws -> (XCUIApplication, XCUIElement, XCUIElement) {
    let control: [String: Any] = [
      "access": "disconnected", "driver": "exec",
      "exec": [
        "argv": ["/usr/bin/perl", Self.canvasDriverScript, "script", "canvas", "0.0"] + messages,
        "environmentKeys": [String](),
      ],
    ]
    let canvasPane: [String: Any] = [
      "kind": "pane", "id": 1, "control": control,
      "applet": ["type": "canvas", "version": 1, "payload": [String: Any]()],
    ]
    let panes =
      [canvasPane]
      + beside.enumerated().map { index, applet in
        ["kind": "pane", "id": index + 2, "applet": applet] as [String: Any]
      }
    let tree: [String: Any] =
      beside.isEmpty
      ? canvasPane
      : [
        "kind": "split", "id": panes.count + 1, "axis": "row",
        "children": panes.map {
          ["weight": 1.0 / Double(panes.count), "node": $0] as [String: Any]
        },
      ]
    let layout: [String: Any] = [
      "version": 3,
      "windows": [
        [
          "frame": ["x": 120, "y": 120, "width": 1000, "height": 640],
          "highWaterMark": beside.isEmpty ? 1 : panes.count + 1, "tree": tree,
        ]
      ],
    ]

    let data = try JSONSerialization.data(withJSONObject: layout)
    try plantLayout(String(decoding: data, as: UTF8.self))

    let app = launchApp(arguments: arguments, settings: ["appearance": appearance])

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

    approveLaunchFromPanel(in: app)

    // The view's value names one shape in the singular.
    let drawn = shapes == 1 ? "revision 1, 1 shape," : "revision 1, \(shapes) shapes,"

    XCTAssertTrue(
      waitFor(canvas, timeout: 20) { $0.hasPrefix(drawn) },
      "the driver never drew. The canvas says '\(canvas.value as? String ?? "nothing")'")

    return (app, window, canvas)
  }

  /// Approves the pending launch once from the Pending Requests panel, opened from the Window menu.
  private func approveLaunchFromPanel(in app: XCUIApplication) {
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

  /// Waits for the save panel an export asks for, checks it suggests Canvas.svg from the pane's
  /// window, answers it with `target`, and waits for the status bar to name the written file.
  func answerCanvasExport(with target: URL, in window: XCUIElement) throws {
    let asked = savePanelAnswer + ".asked"
    let request = try XCTUnwrap(
      waitForFile(asked, timeout: 15), "the app never asked for a save panel")

    // The hook never removes this file, so a later export in the same test would read a stale one.
    try FileManager.default.removeItem(atPath: asked)

    XCTAssertTrue(request.hasPrefix("sheet "), "the save panel did not hang from the window")
    XCTAssertTrue(
      request.hasSuffix("\nCanvas.svg\n"), "the panel suggests another name: \(request)")

    try (target.path + "\n").write(toFile: savePanelAnswer, atomically: true, encoding: .utf8)

    let message = window.staticTexts["status-message"]
    let exported = "Exported the canvas as \u{201C}\(target.lastPathComponent)\u{201D}"

    XCTAssertTrue(
      waitFor(message, timeout: 20) { $0.contains(exported) },
      "the status bar never said the canvas was exported. It says "
        + "'\(message.exists ? message.value as? String ?? "" : "nothing")'")
  }
}

/// An exported SVG file read back: whether it parses, its element names, and each text element's
/// text.
struct CanvasExportFile {
  let parsed: Bool
  let elements: [String]
  let texts: [String]

  init(contentsOf url: URL) throws {
    let collector = Collector()
    let parser = XMLParser(data: try Data(contentsOf: url))

    parser.delegate = collector
    parser.shouldResolveExternalEntities = false
    parsed = parser.parse()
    elements = collector.elements
    texts = collector.texts
  }

  private final class Collector: NSObject, XMLParserDelegate {
    var elements: [String] = []
    var texts: [String] = []
    private var inText = false

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
      elements.append(elementName)
      inText = elementName == "text"

      if inText { texts.append("") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      guard inText, !texts.isEmpty else { return }

      texts[texts.count - 1] += string
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName qName: String?
    ) {
      inText = false
    }
  }
}

/// A saved PNG's pixels as sRGB, read row by row from the top left, so a test samples a capture by
/// its own coordinates.
private struct SampledImage {
  let width: Int
  let height: Int
  private let pixels: [UInt8]

  init(contentsOf url: URL) throws {
    let data = try Data(contentsOf: url)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let columns = image.width
    let rows = image.height
    var buffer = [UInt8](repeating: 0, count: columns * rows * 4)

    let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
      guard
        let context = CGContext(
          data: raw.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
          bytesPerRow: columns * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }

      context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))

      return true
    }

    XCTAssertTrue(drawn, "\(url.lastPathComponent) could not be drawn to read its pixels")

    width = columns
    height = rows
    pixels = buffer
  }

  /// The color at a pixel, or black for a point outside the image.
  func pixel(x: Int, y: Int) -> (Int, Int, Int) {
    guard (0..<width).contains(x), (0..<height).contains(y) else { return (0, 0, 0) }

    let at = (y * width + x) * 4

    return (Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2]))
  }

  /// The smallest rectangle that holds every pixel close to `color`, or nil when none is.
  func bounds(near color: (Int, Int, Int)) -> CGRect? {
    var minX = width
    var minY = height
    var maxX = -1
    var maxY = -1

    for y in 0..<height {
      for x in 0..<width where Self.isClose(pixel(x: x, y: y), color) {
        minX = min(minX, x)
        minY = min(minY, y)
        maxX = max(maxX, x)
        maxY = max(maxY, y)
      }
    }

    guard maxX >= minX, maxY >= minY else { return nil }

    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
  }

  /// Within 24 of each other on every channel, the margin the canvas's color tests allow for
  /// color matching between the screen and the file.
  static func isClose(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
    abs(a.0 - b.0) <= 24 && abs(a.1 - b.1) <= 24 && abs(a.2 - b.2) <= 24
  }
}
