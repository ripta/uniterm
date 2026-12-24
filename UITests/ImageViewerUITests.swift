import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Drives the image viewer in the launched app, with the real signed and sandboxed helper. Each
/// test proves a contract that needs the real window server: the launcher entry, the open panel,
/// the pane's layout, a layout that comes back over a relaunch, and a close that never asks.
///
/// The color checks cannot be automated. Two tests attach screenshots of a Display P3 image and an
/// animated image, and the person reading the run compares them with Preview.
@MainActor
final class ImageViewerUITests: UnitermUITestCase {
  private let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]

  private func makeFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-images-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  private func bitmap(
    width: Int, height: Int, space: CGColorSpace, fill: (Int, Int) -> (UInt8, UInt8, UInt8)
  ) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)

    for y in 0..<height {
      for x in 0..<width {
        let color = fill(x, y)
        let at = (y * width + x) * 4
        bytes[at] = color.0
        bytes[at + 1] = color.1
        bytes[at + 2] = color.2
      }
    }

    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)!
  }

  @discardableResult
  private func writePNG(
    _ name: String, in folder: URL, width: Int = 400, height: Int = 200,
    space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  ) throws -> URL {
    let picture = bitmap(width: width, height: height, space: space) { x, y in
      (UInt8(x * 255 / width), UInt8(y * 255 / height), 128)
    }

    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, picture, nil)
    CGImageDestinationFinalize(destination)

    let file = folder.appendingPathComponent(name)
    try (data as Data).write(to: file)

    return file
  }

  /// A large PNG of four solid quadrants. The fills are rectangles, so a big image costs four
  /// calls and not a closure per pixel.
  @discardableResult
  private func writeLargePNG(
    _ name: String, in folder: URL, width: Int = 3000, height: Int = 2000
  ) throws -> URL {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let halfWidth = CGFloat(width / 2)
    let halfHeight = CGFloat(height / 2)
    let quadrants: [(CGRect, [CGFloat])] = [
      (CGRect(x: 0, y: halfHeight, width: halfWidth, height: halfHeight), [1, 0, 0]),
      (CGRect(x: halfWidth, y: halfHeight, width: halfWidth, height: halfHeight), [0, 1, 0]),
      (CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight), [0, 0, 1]),
      (CGRect(x: halfWidth, y: 0, width: halfWidth, height: halfHeight), [1, 1, 1]),
    ]

    for (rect, color) in quadrants {
      context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
      context.fill(rect)
    }

    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)

    let file = folder.appendingPathComponent(name)
    try (data as Data).write(to: file)

    return file
  }

  private func writeGIF(_ name: String, in folder: URL) throws -> URL {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.gif.identifier as CFString, 3, nil)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    CGImageDestinationSetProperties(
      destination,
      [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)

    for color in [(UInt8(255), UInt8(0), UInt8(0)), (0, 255, 0), (0, 0, 255)] {
      CGImageDestinationAddImage(
        destination, bitmap(width: 64, height: 64, space: space) { _, _ in color },
        [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.4]] as CFDictionary)
    }

    CGImageDestinationFinalize(destination)

    let file = folder.appendingPathComponent(name)
    try (data as Data).write(to: file)

    return file
  }

  private func plantViewer(path: String, kind: String, current: String? = nil) throws {
    let start =
      kind == "folder" ? path : URL(fileURLWithPath: path).deletingLastPathComponent().path
    let currentField = current.map { #","current":"\#($0)""# } ?? ""

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"image-viewer","version":1,
      "payload":{"startDirectory":"\(start)","path":"\(path)","kind":"\(kind)","sort":"name"\(currentField)}}}}]}
      """)
  }

  private func viewer(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["image-viewer"]
  }

  private func segment(_ index: Int, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(identifier: "status-applet-\(index)").firstMatch
  }

  /// Attaches a screenshot of the uniterm window only, so it carries nothing of the user's other
  /// windows.
  private func attachScreenshot(_ name: String, of window: XCUIElement) {
    let attachment = XCTAttachment(screenshot: window.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Catches a launcher without the image viewer, a pane that does not offer to open an image, and
  /// an open panel that does not end in a picture. Cmd-D shows the launcher, Cmd-6 picks the image
  /// viewer, and the pane's Open button opens a panel that loads the chosen PNG and reports its
  /// size in the status bar.
  func testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAnImage() throws {
    let file = try writePNG("shot.png", in: try makeFolder())
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    app.typeKey("6", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(viewer(in: window).appears(timeout: 10), "no image viewer pane")

    // A viewer the user picks for a new pane asks for its file at once, and a cancel leaves the
    // empty pane with its Open button.
    XCTAssertNotNil(answerOpenPanel(choosing: []), "the new pane showed no open panel")

    let open = window.buttons["image-viewer-open"]
    XCTAssertTrue(open.appears(timeout: 5), "an empty viewer has no Open button")
    open.click()

    choose(file, in: app, window: window)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" },
      "the image never showed. The sandboxed helper may not have started.")
    XCTAssertFalse(
      window.buttons["image-viewer-open"].exists, "the Open button stays over the image")
    attachScreenshot("image viewer, sRGB PNG", of: window)
  }

  private func plantTabs(_ files: [URL], selected: Int) throws {
    let folder = files[0].deletingLastPathComponent().path
    let tabs = files.map {
      "{\"startDirectory\":\"\(folder)\",\"path\":\"\($0.path)\",\"kind\":\"file\",\"sort\":\"name\"}"
    }.joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"image-viewer","version":2,
      "payload":{"tabs":[\(tabs)],"selected":\(selected)}}}}]}
      """)
  }

  /// Catches a tab bar that shows nothing, one that is unreadable on a palette, and a second image
  /// that reads as a replaced one. The pane restores three tabs, and the bar and the selected image
  /// go to the review in Light. The test checks that the bar exists and that the selected tab's
  /// image shows. A person reads the capture for contrast and the selected tab's look.
  func testTheTabBarShowsThreeImagesInLight() throws {
    try checkTheTabBar(appearance: "light")
  }

  /// Catches the same regressions as `testTheTabBarShowsThreeImagesInLight`, with the capture in Dark.
  func testTheTabBarShowsThreeImagesInDark() throws {
    try checkTheTabBar(appearance: "dark")
  }

  private func checkTheTabBar(appearance: String) throws {
    let folder = try makeFolder()
    let one = try writePNG("sunrise.png", in: folder)
    let two = try writePNG("noon.png", in: folder, width: 300, height: 150)
    let three = try writePNG(
      "a-much-longer-file-name-for-the-third-tab.png", in: folder, width: 500, height: 250)

    try plantTabs([one, two, three], selected: 1)

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "300 \u{00D7} 150" },
      "the selected tab is not the one that was saved")
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].appears(timeout: 5),
      "the tab bar shows no New Tab")

    let titles = ["sunrise.png", "noon.png", "a-much-longer-file-name-for-the-third-tab.png"]

    for (index, title) in titles.enumerated() {
      let tab = window.descendants(matching: .any)["tab-\(index)"]

      XCTAssertTrue(tab.appears(timeout: 5), "tab \(index) is missing")
      XCTAssertEqual(tab.label, title, "tab \(index) shows the wrong title")
    }

    settleForScreenshot()
    keepForReview(window, check: "image-viewer-tab-bar", name: appearance)
  }

  /// Catches a Save Screenshot As that writes no file for an image viewer, a PNG that is not the
  /// pane's size, and one that holds the backdrop alone. The viewer draws its image in raw layers,
  /// which a capture of the view hierarchy leaves out, so a flat PNG is that regression.
  ///
  /// It cannot prove the PNG shows the same picture as the pane. A person compares the two in the
  /// screenshot review.
  func testSaveScreenshotAsWritesAPNGOfTheImage() throws {
    let file = try writePNG("shot.png", in: try makeFolder())
    let target = try makeFolder().appendingPathComponent("saved.png")

    try plantViewer(path: file.path, kind: "file", current: "shot.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no image viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" },
      "the image never showed")

    try saveFocusedTabScreenshot(to: target, in: app, window: window)
    try expectSavedScreenshot(at: target, toCover: viewer(in: window), in: window)
  }

  /// Catches a layout that loses the folder or its current image over a relaunch, and a restore that
  /// shows the wrong picture. A planted folder pane restores on its second image at fit, and a
  /// quit saves a layout that holds the path and no pixels.
  func testARestoredFolderPaneShowsItsCurrentImageAndSavesNoPixels() throws {
    let folder = try makeFolder()

    for name in ["a.png", "b.png", "c.png"] { try writePNG(name, in: folder) }

    try plantViewer(path: folder.path, kind: "folder", current: "b.png")

    let app = launchApp(
      environment: ["UNITERM_LAYOUT_DEBOUNCE": "3600"], arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no image viewer pane")
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 20) { $0 == "2 of 3" })

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8
    ).replacingOccurrences(of: "\\/", with: "/")

    XCTAssertTrue(written.contains(folder.path), "the path was not saved: \(written)")
    XCTAssertTrue(written.contains(#""current":"b.png""#))
    XCTAssertLessThan(written.utf8.count, 4096, "pixels were saved in the layout")
  }

  /// Catches a close that asks while an animation plays. Cmd-W on the second pane closes it with no
  /// sheet, and the terminal beside it keeps running.
  func testClosingAnAnimatingViewerNeverAsks() throws {
    let file = try writeGIF("loop.gif", in: try makeFolder())

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},"highWaterMark":3,
      "focusedPane":2,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":{"type":"terminal","version":1,"payload":{}}}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":{"type":"image-viewer","version":1,
      "payload":{"startDirectory":"\(file.deletingLastPathComponent().path)","path":"\(file.path)","kind":"file","sort":"name"}}}}]}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "64 \u{00D7} 64" })
    attachScreenshot("image viewer, animated GIF", of: window)

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitForNoSheet(in: window, timeout: 3), "closing the viewer asked a question")
    XCTAssertTrue(window.exists)
  }

  private func palette(in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["command-palette"]
  }

  /// Catches view keys that do not step the folder in the real window. The arrows, Space,
  /// Shift-Space, Home, and End move through three differently sized images, and the position
  /// segment follows.
  func testViewKeysStepThroughAFolder() throws {
    let folder = try makeFolder()

    try writePNG("a.png", in: folder, width: 100, height: 100)
    try writePNG("b.png", in: folder, width: 200, height: 100)
    try writePNG("c.png", in: folder, width: 300, height: 100)
    try plantViewer(path: folder.path, kind: "folder", current: "a.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 20) { $0 == "1 of 3" })
    viewer(in: window).click()

    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 10) { $0 == "200 \u{00D7} 100" })

    app.typeKey(.end, modifierFlags: [])
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "3 of 3" })

    app.typeKey(.leftArrow, modifierFlags: [])
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "2 of 3" })

    app.typeKey(.home, modifierFlags: [])
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "1 of 3" })

    app.typeKey(" ", modifierFlags: [])
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "2 of 3" })

    app.typeKey(" ", modifierFlags: [.shift])
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "1 of 3" })
  }

  /// Catches registry commands that are missing from the viewer's menu, or that do nothing. Next
  /// Image steps, and Play or Pause Slideshow shows and hides the slideshow segment.
  func testTheImageViewerMenuStepsAndTogglesTheSlideshow() throws {
    let folder = try makeFolder()

    try writePNG("a.png", in: folder, width: 100, height: 100)
    try writePNG("b.png", in: folder, width: 200, height: 100)
    try plantViewer(path: folder.path, kind: "folder", current: "a.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 20) { $0 == "1 of 2" })
    viewer(in: window).click()

    let menu = app.menuBars.menuBarItems["Image Viewer"]
    XCTAssertTrue(menu.appears(timeout: 5), "no Image Viewer menu")

    menu.click()
    app.menuBars.menuItems["Next Image"].click()
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "2 of 2" })

    menu.click()
    app.menuBars.menuItems["Play or Pause Slideshow"].click()
    XCTAssertTrue(waitFor(segment(2, in: window), timeout: 10) { $0 == "Slideshow" })

    menu.click()
    app.menuBars.menuItems["Play or Pause Slideshow"].click()
    XCTAssertTrue(
      waitUntilGone(segment(2, in: window), timeout: 10), "pausing left the slideshow segment")
  }

  /// Catches an image viewer chord that reaches the menu before the palette's search field. With an
  /// image pane focused, Cmd-Left in the field moves the caret to the start, so the next letter
  /// lands in front of what was typed. The palette stays open.
  func testCommandLeftInThePaletteSearchFieldMovesTheCaretWhileAnImagePaneHasFocus() throws {
    let folder = try makeFolder()
    let file = try writePNG("a.png", in: folder)

    try plantViewer(path: file.path, kind: "file", current: "a.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" })

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the palette never showed")

    let field = app.descendants(matching: .any)["command-palette-field"]
    XCTAssertTrue(field.appears(timeout: 5))

    app.typeText("ab")
    app.typeKey(.leftArrow, modifierFlags: [.command])
    app.typeText("c")

    XCTAssertEqual(field.value as? String, "cab")
    XCTAssertTrue(palette(in: app).exists, "Cmd-Left closed the palette")
  }

  private func paletteRows(in app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "command-palette-row")
  }

  /// Opens the palette over a focused image viewer and types a query that matches the viewer's own
  /// "Open in This Pane\u{2026}" and the window's Open commands equally well.
  private func showPaletteOverViewer(typing query: String) throws -> (XCUIApplication, XCUIElement)
  {
    let file = try writePNG("a.png", in: try makeFolder())

    try plantViewer(path: file.path, kind: "file", current: "a.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" })

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the palette never showed")

    app.typeText(query)

    return (app, window)
  }

  /// Catches a focused viewer's own "Open in This Pane\u{2026}" that outranks uniterm's Open File or
  /// Folder, or that sinks below other applets' commands. Typing "open" lists uniterm's row first,
  /// since neither ran recently and the two match equally. The viewer's own row comes before every
  /// other applet's command, which carry a ranking penalty. The screenshot shows the list for the
  /// person reading the run.
  func testTypingOpenListsUnitermsOpenFirstThenTheImageViewersOwn() throws {
    let (app, window) = try showPaletteOverViewer(typing: "open")
    let rows = paletteRows(in: app)

    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "no row matched open")
    XCTAssertEqual(rows.element(boundBy: 0).label, "Open File or Folder")

    let visible = rows.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
    let values = visible.map { $0.value as? String ?? "" }

    let own = try XCTUnwrap(
      values.firstIndex { $0.hasPrefix("Image Viewer command") },
      "the viewer's own Open was not listed: \(values)")
    let other = values.firstIndex {
      $0.hasSuffix("command, enabled") && !$0.hasPrefix("Image Viewer")
    }

    XCTAssertLessThan(own, other ?? Int.max, "another applet's Open ranks above the viewer's own")

    attachScreenshot("open-in-this-pane-after-uniterms-open", of: window)
  }

  /// Catches a failed Open in This Pane that replaces the image on screen, or that raises a banner a
  /// tab pane has no use for. The failed file opens a second tab that shows its own message. No
  /// banner shows, and the first tab still holds the old image, which Cmd-1 brings back. The
  /// screenshot shows the failed tab for the person reading the run.
  func testAFailedOpenInThisPaneOpensATabWithItsMessageAndKeepsTheOldImage() throws {
    let folder = try makeFolder()
    let good = try writePNG("good.png", in: folder)
    let damaged = folder.appendingPathComponent("broken.png")

    try (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("not really a png".utf8))
      .write(to: damaged)

    try plantViewer(path: good.path, kind: "file", current: "good.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" })

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette(in: app).appears(timeout: 5), "the palette never showed")
    app.typeText("Open in This Pane")
    app.typeKey(.return, modifierFlags: [])

    choose(damaged, in: app, window: window)

    let message = window.descendants(matching: .any)["image-viewer-message"]

    XCTAssertTrue(message.appears(timeout: 20), "the failed file shows no message in its tab")
    XCTAssertFalse((message.value as? String ?? message.label).isEmpty, "the message is empty")

    let banner = window.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "pane-load-failure-text-")
    ).firstMatch

    XCTAssertFalse(banner.exists, "a banner showed for the failed open")
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].exists, "the failed file did not open a tab")

    attachScreenshot("failed-open-tab", of: window)

    app.typeKey("1", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) { $0 == "400 \u{00D7} 200" },
      "the first tab lost its image")
  }

  /// Catches a New Tab that replaces the image, and a Cmd-9 that selects a tab instead of fitting
  /// the image. The bar of two restored tabs adds the chosen file as a tab and selects it. Cmd-9
  /// then fits the image and leaves the selection where it was.
  func testTheTabBarsNewTabButtonAddsATabForTheChosenImageAndCmd9FitsIt() throws {
    let folder = try makeFolder()
    let one = try writePNG("one.png", in: folder)
    let two = try writePNG("two.png", in: folder, width: 300, height: 150)
    let added = try writePNG("added.png", in: folder, width: 500, height: 250)

    try plantTabs([one, two], selected: 0)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" },
      "the restored tab never showed")

    let newTab = window.descendants(matching: .any)["new-tab"]

    XCTAssertTrue(newTab.appears(timeout: 5), "the tab bar shows no New Tab")
    newTab.click()
    choose(added, in: app, window: window)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "500 \u{00D7} 250" },
      "the chosen file was not shown in a new tab")

    app.typeKey("9", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) { $0 == "500 \u{00D7} 250" },
      "Cmd-9 moved the selection")

    app.typeKey("1", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) { $0 == "400 \u{00D7} 200" },
      "the first tab lost its image")
  }

  /// Catches Up on the first row stopping there. It must leave the first row for the last row
  /// that can run, and Down there must return to the first.
  ///
  /// The list is longer than the panel and scrolls, and its last rows are dimmed. So the test
  /// reads which row is selected. It does not take the last row on show for the last row.
  func testUpOnThePaletteFirstRowSelectsTheLastRow() throws {
    let (app, window) = try showPaletteOverViewer(typing: "open")
    let rows = paletteRows(in: app)

    XCTAssertTrue(rows.firstMatch.appears(timeout: 5))

    let first = rows.element(
      matching: NSPredicate(
        format: "label == %@ AND value BEGINSWITH %@", "Open File or Folder", "Command"))
    let selected = rows.matching(NSPredicate(format: "selected == true"))

    XCTAssertTrue(first.isSelected, "the first row was not selected")

    app.typeKey(.upArrow, modifierFlags: [])

    XCTAssertTrue(
      pollUntil(timeout: 5) { !first.exists || !first.isSelected }, "Up left the first row selected"
    )
    XCTAssertTrue(
      pollUntil(timeout: 5) { selected.count == 1 }, "Up did not select exactly one other row")

    let wrapped = selected.firstMatch

    let value = wrapped.value as? String

    XCTAssertTrue(value?.hasSuffix(", enabled") == true, "the wrapped row cannot run")
    XCTAssertFalse(
      wrapped.label == "Open File or Folder" && value?.hasPrefix("Command") == true,
      "Up stayed on the first row")
    attachScreenshot("palette-wrapped-to-last", of: window)

    app.typeKey(.downArrow, modifierFlags: [])

    XCTAssertTrue(
      pollUntil(timeout: 5) { first.exists && first.isSelected },
      "Down did not wrap to the first row")
  }

  /// Catches zoom keys that do nothing in the real window. A 3000 by 2000 image fits the pane with
  /// no zoom segment. Cmd-0 shows it at 100 percent, Cmd-+ doubles that, and Cmd-9 returns to fit
  /// and drops the segment. The screenshots show the sharp detail for the person reading the run.
  func testZoomKeysShowActualSizeZoomInAndFit() throws {
    let file = try writeLargePNG("big.png", in: try makeFolder())

    try plantViewer(path: file.path, kind: "file", current: "big.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.contains("\u{00D7}") })
    XCTAssertFalse(segment(1, in: window).exists, "a fit image shows no zoom segment")
    viewer(in: window).click()

    app.typeKey("0", modifierFlags: .command)
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "100%" })
    attachScreenshot("image viewer, actual size", of: window)

    app.typeKey("+", modifierFlags: .command)
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "200%" })
    attachScreenshot("image viewer, 200 percent", of: window)

    app.typeKey("9", modifierFlags: .command)
    XCTAssertTrue(
      waitUntilGone(segment(1, in: window), timeout: 10), "Zoom to Fit left the zoom segment")
  }

  /// The color at `point` of the pane in a window-server screenshot, as red and green levels. The
  /// point is a fraction of the pane's width and height from its top left.
  private func color(
    of pane: XCUIElement, at point: CGVector = CGVector(dx: 0.5, dy: 0.5),
    settle: TimeInterval = 0.6
  ) throws -> (red: Int, green: Int) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: settle))

    let screenshot = pane.screenshot()
    let image = try XCTUnwrap(
      screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let x = min(image.width - 1, Int(CGFloat(image.width) * point.dx))
    let y = min(image.height - 1, Int(CGFloat(image.height) * point.dy))
    let cropped = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try XCTUnwrap(
      CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))

    return (Int(pixel[0]), Int(pixel[1]))
  }

  /// Catches a zoomed image that renders scrambled, and a drag that moves it against the user. The
  /// image is a gradient whose red grows to the right and whose green grows downward, so the
  /// color at a pane point names the image point under it. After Cmd-0, green must be higher
  /// at 75 percent of the pane's height than at 25 percent. A drag down and right must show
  /// content from further up and left, so both levels at the center fall.
  func testDragAndScrollMoveAZoomedImageTheRightWay() throws {
    let file = try writePNG("gradient.png", in: try makeFolder(), width: 2000, height: 2000)

    try plantViewer(path: file.path, kind: "file", current: "gradient.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    // The size segment groups digits by locale, such as "2,000 × 2,000", so match its shape.
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.contains("\u{00D7}") })

    let pane = viewer(in: window)

    pane.click()
    app.typeKey("0", modifierFlags: .command)
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "100%" })

    let upper = try color(of: pane, at: CGVector(dx: 0.5, dy: 0.25), settle: 2)
    let lower = try color(of: pane, at: CGVector(dx: 0.5, dy: 0.75))
    let tolerance = 3

    XCTAssertGreaterThan(
      lower.green, upper.green + tolerance,
      "green is \(upper.green) at 25 percent and \(lower.green) at 75 percent of the height")

    let start = try color(of: pane)
    let origin = pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    origin.press(
      forDuration: 0.1,
      thenDragTo: origin.withOffset(CGVector(dx: 150, dy: 150)))

    let dragged = try color(of: pane)
    let dragX = dragged.red - start.red
    let dragY = dragged.green - start.green

    func direction(_ delta: Int) -> String {
      delta > 0 ? "up" : delta < 0 ? "down" : "nowhere"
    }

    XCTAssertLessThan(
      dragX, -tolerance,
      "a drag right moved the center red \(direction(dragX)) by \(dragX)")
    XCTAssertLessThan(
      dragY, -tolerance,
      "a drag down moved the center green \(direction(dragY)) by \(dragY)")
  }

  /// Catches a scroll that moves a zoomed image against the way a table moves. Both panes get
  /// the same `sendWheel`. The data viewer's table is an NSScrollView, so which way
  /// its rows go names the direction on this machine under its scroll setting. The image must
  /// move the same way. If the table's rows move up, the image shows content from further down, so
  /// green rises at a fixed point. If they move down, green falls.
  ///
  /// Every XCUI lookup of the window walks the table's rows, and each wheel looks the window up
  /// four times. With 2000 rows a lookup took about 2.5 seconds on CI, and the test ran 43 to over
  /// 60 seconds. The table holds 200 rows, about 4000 points. The wheels reach at most 700 points
  /// past the top, and the view shows about 500 more, so no wheel hits an end. The test launches
  /// the app twice, so it gets the suite's 120-second ceiling.
  func testScrollMovesAZoomedImageTheWayATableMoves() throws {
    executionTimeAllowance = 120

    let csv = try makeFolder().appendingPathComponent("rows.csv")
    let rows = (0..<200).map { String(format: "r%04d,x", $0) }

    try Data((["id,value"] + rows).joined(separator: "\n").utf8).write(to: csv)

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"data-viewer","version":1,
      "payload":{"startDirectory":"\(csv.deletingLastPathComponent().path)","path":"\(csv.path)"}}}}]}
      """)

    var app = launchApp()
    var window = mainWindow(in: app)
    let table = window.tables["data-viewer-table"]

    XCTAssertTrue(table.appears(timeout: 20), "no table")
    XCTAssertTrue(
      table.staticTexts["r0000"].appears(timeout: 10), "the table shows no rows")

    // The table's own frame spans the whole document, so the visible part is the scroll view's.
    // The pane does not move, so the frame is read once.
    let tableScroller = window.scrollViews.containing(.table, identifier: "data-viewer-table")
      .firstMatch
    let visible = tableScroller.frame

    // The first row visible in the table, by the index in its first column. One snapshot reads the
    // whole tree in a single round trip. Querying cells one by one costs about a second each.
    //
    // A local full run once found no visible row. `missed` then names the frame the rows were
    // checked against, the scroll view's frame now, and the first row texts the snapshot held.
    var missed = ""

    func firstVisibleRow() throws -> Int? {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))

      let root = try table.snapshot()
      var rows: [Int] = []
      var seen: [String] = []

      func visit(_ node: any XCUIElementSnapshot) {
        if node.elementType == .staticText, let text = node.value as? String, text.hasPrefix("r"),
          let row = Int(text.dropFirst())
        {
          if visible.intersects(node.frame) { rows.append(row) }
          if seen.count < 5 { seen.append("\(text) at \(node.frame)") }
        }

        node.children.forEach(visit)
      }

      visit(root)

      if rows.isEmpty {
        missed =
          ". Rows were checked against \(visible), the scroll view is now at "
          + "\(tableScroller.frame), and the snapshot's first rows were \(seen)"
      }

      return rows.min()
    }

    // Park in the middle, whichever way the first scroll goes, so the next one cannot hit an end.
    sendWheel(deltaY: -600, at: tableScroller, in: window)
    sendWheel(deltaY: 300, at: tableScroller, in: window)

    let before = try XCTUnwrap(try firstVisibleRow(), "no visible row\(missed)")

    sendWheel(deltaY: 100, at: tableScroller, in: window)

    let after = try XCTUnwrap(try firstVisibleRow(), "no visible row after the scroll\(missed)")

    XCTAssertNotEqual(before, after, "the table did not move for a scroll of +100")

    let tableContentMovedUp = after > before

    app.terminate()

    let file = try writePNG("gradient.png", in: try makeFolder(), width: 2000, height: 2000)

    try plantViewer(path: file.path, kind: "file", current: "gradient.png")

    app = launchApp()
    window = mainWindow(in: app)
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.contains("\u{00D7}") })

    let pane = viewer(in: window)

    pane.click()
    app.typeKey("0", modifierFlags: .command)
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "100%" })

    let start = try color(of: pane, settle: 2)

    sendWheel(deltaY: 100, at: pane, in: window)

    let scrolled = try color(of: pane)
    let change = scrolled.green - start.green
    let tolerance = 3

    XCTAssertGreaterThan(
      abs(change), tolerance, "a scroll of +100 left the center green at \(scrolled.green)")

    let tableWent = tableContentMovedUp ? "up" : "down"

    XCTAssertEqual(
      change > 0, tableContentMovedUp,
      "the table moved \(tableWent) and the center green changed by \(change)")
  }

  /// Catches the shared Actual Size title moving only the terminal's item. With one remap of
  /// "Actual Size" to Cmd-J, Cmd-0 no longer zooms the viewer and Cmd-J does.
  func testARemapOfActualSizeMovesTheViewersItemToo() throws {
    let file = try writeLargePNG("big.png", in: try makeFolder())

    try plantViewer(path: file.path, kind: "file", current: "big.png")

    let app = launchApp(arguments: ["-NSUserKeyEquivalents", #"{"Actual Size"="@j";}"#])
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.contains("\u{00D7}") })
    viewer(in: window).click()

    app.typeKey("0", modifierFlags: .command)
    XCTAssertFalse(
      segment(1, in: window).appears(timeout: 2), "Cmd-0 still zooms the viewer")

    app.typeKey("j", modifierFlags: .command)
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "100%" })
  }

  /// Catches a View menu without the viewer's zoom items, or items that do nothing. Zoom In is a
  /// menu item of the focused viewer, and choosing it shows the zoom segment.
  func testTheViewMenuZoomsTheImageViewer() throws {
    let file = try writeLargePNG("big.png", in: try makeFolder())

    try plantViewer(path: file.path, kind: "file", current: "big.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.contains("\u{00D7}") })
    viewer(in: window).click()

    app.menuBars.menuBarItems["View"].click()
    app.menuBars.menuItems["Zoom In"].click()

    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0.hasSuffix("%") })
  }

  /// Attaches a Display P3 image for comparison with Preview. The green here lies outside sRGB, so
  /// a viewer that converts to sRGB shows a duller green than Preview does. The test only proves
  /// that the image shows. The comparison is left to the person reading the attachment.
  func testADisplayP3ImageShowsForComparisonWithPreview() throws {
    let folder = try makeFolder()
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let picture = bitmap(width: 400, height: 200, space: p3) { x, _ in
      x < 200 ? (30, 220, 70) : (220, 40, 40)
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, picture, nil)
    CGImageDestinationFinalize(destination)

    let file = folder.appendingPathComponent("p3.png")
    try (data as Data).write(to: file)
    try plantViewer(path: file.path, kind: "file", current: "p3.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 200" })
    settleForScreenshot()
    keepForReview(window, check: "uterm-006-m1-display-p3-colors", name: "p3")
  }

  /// Drives a pane from a script with the real signed helper. The script opens an image viewer
  /// beside the terminal, shows a folder it may read, steps to the next image, and zooms in. It
  /// prints what each wait answers, and the pane shows the second image zoomed. The folder's
  /// path is the script's only read scope.
  func testAScriptShowsAFolderStepsAndZoomsAnImagePane() throws {
    let command = try bundledCommand()
    let folder = try makeFolder()

    try writePNG("a.png", in: folder, width: 1200, height: 800)
    try writePNG("b.png", in: folder, width: 1200, height: 800)
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let script = scratch + "-images.janet"
    let shell = scratch + "-images.sh"
    let errors = scratch + "-images.err"
    let status = scratch + "-images.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Images"}
        {:kind :pane-control}
        {:kind :path-read :directories ["\(folder.path)"]})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :image-viewer :control :remote-controlled :weight 2}]}))

      (def [_ placed] (layout :panes))
      (def viewer (placed :tab-id))

      (defn send [name arguments]
        (def [ok result] (protect (uniterm/send-command viewer :image-viewer [0 0] name arguments)))

        (unless ok
          (error (if (struct? result)
                   (string name " failed: " (get result :kind) ": " (get result :message))
                   (string name " failed: " result))))

        result)

      (defn wait-for [handle]
        (send :wait {:handle (handle :handle) :timeout-ms 20000}))

      (def shown (wait-for (send :show {:path "\(folder.path)"})))
      (def first (wait-for (send :first {})))
      (def stepped (wait-for (send :next {})))
      (def zoomed (wait-for (send :zoom {:scale 1})))

      (print (shown :state) " " (first :index) " " (stepped :index) " " (stepped :count) " "
             (zoomed :state))
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).out" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    defer {
      for path in [script, shell, errors, status, status + ".out"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the script")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)

    let output = try String(contentsOfFile: status + ".out", encoding: .utf8)

    XCTAssertEqual(output, "shown 0 1 2 done\n")
    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no image viewer pane")

    // The status bar shows the focused pane, and the script left the keyboard in the terminal.
    viewer(in: window).click()

    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0.hasSuffix("%") })
    attachScreenshot("image viewer, driven by a script", of: window)
  }

  // MARK: Actual Size, pixel for pixel

  /// The fine-detail chart: black and white only, so the display's color matching cannot move a
  /// level far from 0 or 255. The top left quarter is a one-pixel checkerboard, the top right
  /// one-pixel vertical lines, the bottom left one-pixel horizontal lines, and the bottom right a
  /// checkerboard again. A white 24-pixel square has its top left corner at the center pixel.
  ///
  /// Nowhere else does a white 3 by 3 block occur: a checkerboard has no two whites side by side,
  /// vertical lines have none in a row, and horizontal lines have none in a column.
  private static func detailLevel(x: Int, y: Int, size: Int) -> UInt8 {
    let center = size / 2

    if (center..<center + 24).contains(x), (center..<center + 24).contains(y) { return 255 }

    let white: Bool

    switch (x < center, y < center) {
    case (true, true), (false, false): white = (x + y) % 2 == 0
    case (false, true): white = x % 2 == 0
    case (true, false): white = y % 2 == 0
    }

    return white ? 255 : 0
  }

  private func writeDetailChart(_ name: String, size: Int, dpi: Double, in folder: URL) throws
    -> URL
  {
    var bytes = [UInt8](repeating: 255, count: size * size * 4)

    for y in 0..<size {
      for x in 0..<size {
        let level = Self.detailLevel(x: x, y: y, size: size)
        let at = (y * size + x) * 4

        bytes[at] = level
        bytes[at + 1] = level
        bytes[at + 2] = level
      }
    }

    let picture = CGImage(
      width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)!

    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(
      destination, picture,
      [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    CGImageDestinationFinalize(destination)

    let file = folder.appendingPathComponent(name)
    try (data as Data).write(to: file)

    return file
  }

  /// The levels of a screenshot, one byte a device pixel, from its red channel in sRGB.
  private func levels(of screenshot: XCUIScreenshot) throws -> (
    bytes: [UInt8], width: Int, height: Int
  ) {
    let image = try XCTUnwrap(
      screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try XCTUnwrap(
      CGContext(
        data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

    let red = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }

    return (red, image.width, image.height)
  }

  /// How far a screenshot of the pane is from the chart drawn one to one, or why it cannot be
  /// compared. The marker square fixes where the chart sits. Every pixel within 256 device pixels
  /// of it must then be the chart's own level: below 64 for black and above 191 for white. A
  /// resampled draw turns the one-pixel patterns gray, and a draw at another scale breaks them.
  private func detailMismatch(of pane: XCUIElement, size: Int) throws -> String? {
    let (shot, width, height) = try levels(of: pane.screenshot())

    func white(_ x: Int, _ y: Int) -> Bool { shot[y * width + x] > 191 }

    var marker: (x: Int, y: Int)?

    search: for y in 0..<(height - 2) {
      for x in 0..<(width - 2) where white(x, y) {
        if (0..<3).allSatisfy({ dy in (0..<3).allSatisfy { dx in white(x + dx, y + dy) } }) {
          marker = (x, y)
          break search
        }
      }
    }

    guard let marker else { return "no marker square in the pane" }

    let center = size / 2
    let reach = 256
    let margin = 4
    var wrong = 0
    var gray = 0
    var first: String?

    for y in max(margin, marker.y - reach)..<min(height - margin, marker.y + reach) {
      for x in max(margin, marker.x - reach)..<min(width - margin, marker.x + reach) {
        let level = shot[y * width + x]
        let expected = Self.detailLevel(
          x: x - marker.x + center, y: y - marker.y + center, size: size)

        if level >= 64, level <= 191 { gray += 1 }

        if (level > 127) != (expected > 127) {
          wrong += 1
          if first == nil { first = "(\(x), \(y)) is \(level), the chart has \(expected)" }
        }
      }
    }

    guard wrong > 0 || gray > 0 else { return nil }

    return "\(wrong) pixels differ from the chart and \(gray) are gray. First: \(first ?? "none")"
  }

  /// Catches Actual Size drawing an image other than one image pixel to one device pixel: a
  /// blurred or resampled draw, a draw at the wrong scale, or a half-pixel offset that smears
  /// every line. The chart's resolution is 72 dots per inch times the screen's backing scale, so
  /// Actual Size means one image pixel per device pixel on this screen. A screenshot of the pane
  /// at 100% must then match the chart pixel for pixel around its marker. Tiles replace a softer
  /// first draw as they decode, so the comparison waits for them.
  func testActualSizeDrawsOneImagePixelToOneDevicePixel() throws {
    let backing = try XCTUnwrap(NSScreen.screens.first?.backingScaleFactor)
    let size = 2400
    let file = try writeDetailChart(
      "detail.png", size: size, dpi: 72 * Double(backing), in: try makeFolder())

    try plantViewer(path: file.path, kind: "file", current: "detail.png")

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.contains("\u{00D7}") })

    let pane = viewer(in: window)
    let measured =
      CGFloat(
        try XCTUnwrap(
          pane.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        )
        .width) / pane.frame.width

    XCTAssertEqual(
      measured, backing, accuracy: 0.01,
      "the window is on a screen of another scale than the chart was made for")

    // A click near a corner keeps the pointer off the region the comparison reads.
    pane.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).click()
    app.typeKey("0", modifierFlags: .command)
    XCTAssertTrue(waitFor(segment(1, in: window), timeout: 10) { $0 == "100%" })

    var mismatch: String? = "never compared"

    _ = pollUntil(timeout: 20) {
      do {
        mismatch = try detailMismatch(of: pane, size: size)
      } catch {
        mismatch = "the screenshot could not be read: \(error)"
      }

      return mismatch == nil
    }

    XCTAssertNil(mismatch, "Actual Size is not one image pixel to one device pixel")
    attachScreenshot("image viewer, actual size detail", of: pane)
  }

  // MARK: A pane a script drives

  /// One slide: a numbered title, and small text at the center that is readable only once the
  /// slide shows at actual size.
  private func writeSlide(_ number: Int, in folder: URL) throws {
    let width = 1600
    let height = 1000
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let tints: [(CGFloat, CGFloat, CGFloat)] = [(0.85, 0.9, 1), (0.85, 1, 0.85), (1, 0.9, 0.8)]
    let tint = tints[(number - 1) % tints.count]

    context.setFillColor(red: tint.0, green: tint.1, blue: tint.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    func draw(_ text: String, size: CGFloat, at point: CGPoint) {
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
              "Helvetica-Bold" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
              gray: 0.1, alpha: 1),
          ]))
      let bounds = CTLineGetImageBounds(line, context)

      context.textPosition = CGPoint(x: point.x - bounds.width / 2, y: point.y)
      CTLineDraw(line, context)
    }

    draw("SLIDE \(number)", size: 200, at: CGPoint(x: width / 2, y: 650))
    draw("center detail \(number)", size: 14, at: CGPoint(x: width / 2, y: 480))

    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)

    try (data as Data).write(to: folder.appendingPathComponent("\(number).png"))
  }

  /// Whether any status bar segment reads `text`.
  private func anySegment(in window: XCUIElement, reads text: String) -> Bool {
    window.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'status-applet-'"))
      .allElementsBoundByIndex.contains { ($0.value as? String) == text }
  }

  /// Catches a scripted step that answers without changing the pane, a reply that disagrees with
  /// it, and a script-driven pane that stops answering the keyboard once the script ends.
  ///
  /// A script drives an image pane one command at a time, and the test keeps a screenshot after
  /// each command lands, for a person to judge that each one shows on screen. The script pauses
  /// after each reply, and the test takes its screenshot once the reply is in the output file. The
  /// replies are checked here: each step names its index and the count, and a step past the end
  /// stays on the last slide. After the script ends, the pane still takes the arrow keys, the zoom
  /// keys, and a scroll by hand, and the terminal still takes typing.
  func testAScriptDrivenImagePaneShowsEachStepAndStaysUsableByHand() throws {
    let check = "uterm-006-m4-script-driven-pane"
    let command = try bundledCommand()
    let folder = try makeFolder()

    for number in 1...3 { try writeSlide(number, in: folder) }

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    enableRemoteControl(pane: 1, in: app)

    let script = scratch + "-drive.janet"
    let shell = scratch + "-drive.sh"
    let errors = scratch + "-drive.err"
    let status = scratch + "-drive.status"
    let output = status + ".out"

    let steps: [(label: String, shot: String, name: String, arguments: String)] = [
      ("show the slides folder", "show", "show", #"{:path "\#(folder.path)"}"#),
      ("next image", "next-1", "next", "{}"),
      ("next image", "next-2", "next", "{}"),
      ("next image at the end", "next-at-end", "next", "{}"),
      ("zoom to actual size", "zoom-actual", "zoom", #"{:to "actual"}"#),
      ("zoom to twice actual size", "zoom-twice", "zoom", "{:scale 2}"),
      ("zoom to fit", "zoom-fit", "zoom", #"{:to "fit"}"#),
      ("first image", "first", "first", "{}"),
      ("last image", "last", "last", "{}"),
      ("previous image", "previous", "previous", "{}"),
    ]

    let calls = steps.enumerated().map { index, step in
      #"(step \#(index) "\#(step.label)" :\#(step.name) \#(step.arguments))"#
    }

    try write(
      """
      (declare-permissions {:name "Synthetic Image Driver"}
        {:kind :pane-control}
        {:kind :path-read :directories ["\(folder.path)"]})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :image-viewer :control :remote-controlled :weight 2}]}))

      (def [_ placed] (layout :panes))
      (def viewer (placed :tab-id))

      (defn send [name arguments]
        (def [ok result] (protect (uniterm/send-command viewer :image-viewer [0 0] name arguments)))

        (unless ok
          (error (if (struct? result)
                   (string name " failed: " (get result :kind) ": " (get result :message))
                   (string name " failed: " result))))

        result)

      (defn step [number label name arguments]
        (def handle (send name arguments))
        (def reply (send :wait {:handle (handle :handle) :timeout-ms 20000}))

        (defn field [key] (let [value (get reply key)] (if (nil? value) "-" value)))

        # A reply line reaches the file in parts. The pause holds the first part alone in the file
        # for a moment, so the test proves it reads only finished lines.
        (prin "step " number " " (field :state) " ")
        (flush)
        (os/sleep 0.2)
        (print (field :index) " " (field :count))
        (flush)
        (os/sleep 3))

      \(calls.joined(separator: "\n"))
      (print "done")
      (flush)
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(output)" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    defer {
      for path in [script, shell, errors, status, output] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")
    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no image viewer pane")

    func replyLine(_ number: Int) -> String? {
      let text = (try? String(contentsOfFile: output, encoding: .utf8)) ?? ""

      // Only the lines before the last newline are finished. The script may still be writing the
      // rest, and CI once read a reply cut off before its index and count.
      let finished = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()

      return finished.first { $0.hasPrefix("step \(number) ") }.map(String.init)
    }

    var replies: [String] = []

    for (number, step) in steps.enumerated() {
      var line: String?

      guard
        pollUntil(
          timeout: 40,
          {
            line = replyLine(number)
            return line != nil
          }), let line
      else {
        XCTFail(
          "no reply for \(step.label). \((try? String(contentsOfFile: errors, encoding: .utf8)) ?? "")"
        )
        break
      }

      replies.append(line)

      // The reply settles when the pane does, and drawing follows within a frame or two.
      Thread.sleep(forTimeInterval: 0.5)
      XCTAssertTrue(waitForForeground(app, activating: true), "uniterm was not frontmost")

      if number == 0 {
        XCTAssertGreaterThanOrEqual(
          window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-control-'"))
            .count, 2, "the image pane shows no control badge while the script runs")
      }

      keepForReview(
        window, check: check, name: "\(String(format: "%02d", number + 1))-\(step.shot)")
    }

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the script")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)
    XCTAssertFalse(errorText.contains("failed"), errorText)

    // A zoom answers with its own fields and no index, which the script prints as a dash.
    XCTAssertEqual(
      replies,
      [
        "step 0 shown 0 3", "step 1 shown 1 3", "step 2 shown 2 3", "step 3 shown 2 3",
        "step 4 done - -", "step 5 done - -", "step 6 done - -",
        "step 7 shown 0 3", "step 8 shown 2 3", "step 9 shown 1 3",
      ])

    viewer(in: window).click()

    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 10) { anySegment(in: window, reads: "3 of 3") },
      "Right Arrow did not step to the third slide after the script ended")
    keepForReview(window, check: check, name: "11-by-hand-right-arrow")

    app.typeKey("0", modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) { anySegment(in: window, reads: "100%") },
      "Cmd-0 did not show actual size after the script ended")

    let pane = viewer(in: window)
    var before = pane.screenshot().pngRepresentation

    // Tiles sharpen after a zoom, so wait for two captures in a row to agree before scrolling.
    _ = pollUntil(timeout: 10) {
      let next = pane.screenshot().pngRepresentation
      defer { before = next }
      return next == before
    }

    sendWheel(deltaY: 100, at: pane, in: window)
    XCTAssertTrue(
      pollUntil(timeout: 5) { pane.screenshot().pngRepresentation != before },
      "a scroll by hand did not move the zoomed slide")
    keepForReview(window, check: check, name: "12-by-hand-actual-size-scrolled")

    app.typeKey("9", modifierFlags: .command)
    XCTAssertTrue(
      pollUntil(timeout: 10) { !anySegment(in: window, reads: "100%") },
      "Cmd-9 did not fit the slide again")
    keepForReview(window, check: check, name: "13-by-hand-fit")

    terminal.click()

    let focused = NSPredicate(format: "hasKeyboardFocus == true")

    XCTAssertTrue(
      pollUntil(timeout: 5) { focused.evaluate(with: terminal) },
      "a click on the terminal did not give it the keyboard. \(focusReport(app))")

    // The shell's answer, 42, appears nowhere in the typed line, so only the shell can match.
    app.typeText("echo \"STILL:$((6*7)):\"\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 10) { $0.contains("STILL:42:") },
      "the terminal did not take typing after the script ended. \(focusReport(app)) "
        + "The terminal shows: \(String(describing: terminal.value))")
  }
}
