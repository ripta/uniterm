import AppKit
import XCTest

/// A controller's menu bar icon on the real menu bar. The package tests prove the caps, the
/// bucket, and what ends an icon. These prove what only the screen shows: the color a tinted icon
/// draws on a light and a dark menu bar, whether a template symbol takes `contentTintColor`, and
/// whether uniterm learns that macOS hid its icon.
///
/// Every capture is a screenshot of the main display, taken before and after the icon goes up, so
/// the wallpaper behind the translucent bar cancels out. The pixel counts compare the two.
@MainActor
final class MenuBarUITests: UnitermUITestCase {
  // MARK: Pixels

  /// The pixels of a screenshot, as red, green, blue, and alpha bytes.
  private struct Pixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ screenshot: XCUIScreenshot) {
      guard let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
      else { return nil }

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

      guard drawn else { return nil }

      width = columns
      height = rows
      bytes = buffer
    }

    func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
      let at = (y * width + x) * 4

      return (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }

    /// How many pixels in the top `rows` rows `matches` accepts.
    func count(topRows rows: Int, where matches: ((r: Int, g: Int, b: Int)) -> Bool) -> Int {
      var total = 0

      for y in 0..<min(rows, height) {
        for x in 0..<width where matches(pixel(x, y)) { total += 1 }
      }

      return total
    }

    /// How many pixels in the top `rows` rows differ from `other` by more than `threshold` in any
    /// channel.
    func changed(from other: Pixels, topRows rows: Int, threshold: Int = 24) -> Int {
      guard width == other.width, height == other.height else { return Int.max }

      var total = 0

      for y in 0..<min(rows, height) {
        for x in 0..<width {
          let a = pixel(x, y)
          let b = other.pixel(x, y)

          if abs(a.r - b.r) > threshold || abs(a.g - b.g) > threshold
            || abs(a.b - b.b) > threshold
          {
            total += 1
          }
        }
      }

      return total
    }
  }

  /// The menu bar's height in pixels, with room to spare under a notch.
  private var barRows: Int {
    Int(48 * (NSScreen.main?.backingScaleFactor ?? 2))
  }

  private func shot() throws -> Pixels {
    try XCTUnwrap(Pixels(XCUIScreen.main.screenshot()), "the screenshot could not be read")
  }

  /// Keeps the whole screen and the menu bar's right half as attachments, for a person to read.
  private func keep(_ name: String) {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)

    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)

    guard let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let cropped = image.cropping(
        to: CGRect(x: image.width / 2, y: 0, width: image.width / 2, height: barRows)),
      let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])
    else { return }

    let strip = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")

    strip.name = "\(name)-bar"
    strip.lifetime = .keepAlways
    add(strip)
  }

  private static func isRed(_ pixel: (r: Int, g: Int, b: Int)) -> Bool {
    pixel.r > 170 && pixel.g < 110 && pixel.b < 110
  }

  /// Waits until the menu bar differs from `before`, which is when the icon has been drawn. The
  /// status item exists in the accessibility tree before its pixels reach the screen.
  private func waitForIconPixels(since before: Pixels) throws {
    var drawn = false

    XCTAssertTrue(
      pollUntil(timeout: 20) {
        drawn = ((try? shot())?.changed(from: before, topRows: barRows) ?? 0) > 40

        return drawn
      }, "the icon's pixels never reached the menu bar")
  }

  // MARK: Fixtures

  private func iconScript(tint: String?, seconds: Int = 90) -> String {
    let tintPart = tint.map { " :tint :\($0)" } ?? ""

    return """
      (declare-permissions {:name "Synthetic Menu Icon"}
        {:kind :menu-bar})

      (import uniterm)

      (uniterm/set-menu-bar-icon {:symbol "hammer.fill"\(tintPart)})
      (print "icon up")
      (flush)
      (os/sleep \(seconds))
      """
  }

  private func startIcon(
    tint: String?, named name: String, in app: XCUIApplication
  ) throws -> ScriptRun {
    _ = waitForTerminal(in: app)

    let run = try startScript(iconScript(tint: tint), named: name, in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    return run
  }

  // MARK: Tests

  /// The menu bar's look as the test runner reads it, for the capture names.
  private var appearanceName: String {
    let match = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])

    return match == .darkAqua ? "dark" : "light"
  }

  /// Launches the app with `route`, puts a red icon up from a declared file, and counts the red
  /// pixels the icon adds to the menu bar. The capture names carry the route and the appearance.
  private func addedRedPixels(route: String) throws -> Int {
    let app = launchApp(environment: ["UNITERM_TEST_MENU_BAR_TINT": route])
    let before = try shot()

    _ = try startIcon(tint: "red", named: "tint-\(route)", in: app)

    XCTAssertTrue(app.statusItems.firstMatch.appears(timeout: 30), "the icon never showed")

    try waitForIconPixels(since: before)
    keep("tint-\(route)-\(appearanceName)")

    let after = try shot()
    let added =
      after.count(topRows: barRows, where: Self.isRed)
      - before.count(topRows: barRows, where: Self.isRed)

    app.terminate()
    XCTAssertTrue(app.statusItems.firstMatch.disappears(timeout: 20))

    return added
  }

  /// Catches a tint mechanism the real menu bar does not draw. A template symbol with the button's
  /// `contentTintColor` set draws no red here, and a palette-configured non-template symbol does.
  /// The app ships the palette route, so a tinted icon shows its named color. The capture is of
  /// the menu bar as it looks now, so a run on a dark bar and a run on a light bar together cover
  /// both. The test cannot change the system's appearance.
  func testOnlyAPaletteSymbolShowsItsTintOnTheRealMenuBar() throws {
    let template = try addedRedPixels(route: "template")
    let palette = try addedRedPixels(route: "palette")

    print("MENUBAR \(appearanceName) template-red=\(template) palette-red=\(palette)")

    XCTAssertEqual(template, 0, "contentTintColor drew red on a template symbol")
    XCTAssertGreaterThan(palette, 100, "the palette symbol drew no red in the menu bar")
  }

  /// Catches an untinted icon that is not a template, and one that does not name its controller.
  /// The icon draws something, adds no red, and its accessibility label names the controller by
  /// kind and verified ID. It has no tint to name.
  func testAnUntintedIconIsDrawnInTheBarsColorAndNamesItsController() throws {
    let app = launchApp()
    let before = try shot()

    _ = try startIcon(tint: nil, named: "plain", in: app)

    let item = app.statusItems.firstMatch

    XCTAssertTrue(item.appears(timeout: 30), "the icon never showed")

    try waitForIconPixels(since: before)
    keep("plain-\(appearanceName)")

    let after = try shot()

    XCTAssertGreaterThan(after.changed(from: before, topRows: barRows), 40, "no icon was drawn")
    XCTAssertEqual(
      after.count(topRows: barRows, where: Self.isRed),
      before.count(topRows: barRows, where: Self.isRed), "an untinted icon drew red")
    XCTAssertTrue(
      item.label.hasPrefix("Synthetic Menu Icon, declared file "), "the label was \(item.label)")
    XCTAssertEqual(item.value as? String ?? "", "")
  }

  /// Catches an icon that outlasts its run, and one that comes back with a restored layout. The
  /// script ends on its own, and the icon leaves at once. A new launch over the same layout shows
  /// none.
  func testTheIconLeavesWhenTheRunEndsAndNoLayoutBringsItBack() throws {
    var app = launchApp()

    _ = waitForTerminal(in: app)

    let run = try startScript(iconScript(tint: "green", seconds: 6), named: "ends", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertTrue(app.statusItems.firstMatch.appears(timeout: 30), "the icon never showed")
    XCTAssertEqual(waitForFile(run.status), "exit=0\n")
    XCTAssertTrue(app.statusItems.firstMatch.disappears(timeout: 10), "the icon outlived its run")

    _ = try startScript(iconScript(tint: nil, seconds: 60), named: "restored", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertTrue(app.statusItems.firstMatch.appears(timeout: 30), "the second run showed no icon")

    app.terminate()

    app = launchApp()

    // The restored window's shell prompt shows once the restore has finished, so no icon can still
    // be on its way.
    _ = waitForTerminal(in: app)

    XCTAssertEqual(app.statusItems.count, 0, "a restored layout brought an icon back")
  }

  /// Catches an icon macOS hid that uniterm never notices. The test fills the bar with status
  /// items first, so the new icon has no room and macOS places it off every screen. The app
  /// posts a status line that names the controller. The test cannot show the notched display or
  /// the "Allow in the Menu Bar" setting, which need the user's own display and settings.
  func testAnIconMacOSHidesPostsAStatusLineNamingTheController() throws {
    let width = NSScreen.main?.frame.width ?? 1728
    var filler: [NSStatusItem] = []

    for _ in 0..<(Int(width / 200) + 3) {
      let item = NSStatusBar.system.statusItem(withLength: 200)

      item.button?.title = "filler"
      filler.append(item)
    }

    defer { for item in filler { NSStatusBar.system.removeStatusItem(item) } }

    let app = launchApp()

    _ = try startIcon(tint: "red", named: "crowded", in: app)

    let item = app.statusItems.firstMatch

    XCTAssertTrue(item.appears(timeout: 30), "the icon never showed")
    XCTAssertLessThan(item.frame.minX, 0, "the bar was not crowded enough to hide the icon")

    let message = mainWindow(in: app).staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 20) {
        $0.contains("macOS hid the menu bar icon of Synthetic Menu Icon, declared file")
      }, "no status line named the controller whose icon macOS hid")

    keep("crowded-\(appearanceName)")
  }
}
