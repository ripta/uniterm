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

  /// How many screen pixels one square point covers. Every count threshold here is written in
  /// square points and multiplied by this, so it holds on a 1x screen, as CI's are, and on a 2x
  /// one. The same icon draws a quarter as many pixels at 1x.
  private var pixelsPerSquarePoint: Int {
    let scale = NSScreen.main?.backingScaleFactor ?? 2

    return Int(scale * scale)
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
        drawn =
          ((try? shot())?.changed(from: before, topRows: barRows) ?? 0)
          > 10 * pixelsPerSquarePoint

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
    XCTAssertGreaterThan(
      palette, 25 * pixelsPerSquarePoint, "the palette symbol drew no red in the menu bar")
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

    XCTAssertGreaterThan(
      after.changed(from: before, topRows: barRows), 10 * pixelsPerSquarePoint,
      "no icon was drawn")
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

  // MARK: The drop-down

  /// A controller with the build watcher's drop-down from the proposal. `tail` runs after the menu
  /// is up. Its handlers print each event as `name input value`.
  private func watcherScript(tail: String) -> String {
    """
    (declare-permissions {:name "Build Watcher"}
      {:kind :menu-bar
       :commands [{:name :rerun :title "Rerun"}
                  {:name :mode :title "Watch Mode"}
                  {:name :open-build :title "Recent Builds"}]})

    (import uniterm)

    (def reader (uniterm/command-events))

    (defn layout [status]
      [{:title "Build Watcher" :value "Failing"}
       {:status status}
       :separator
       {:action :rerun}
       :separator
       {:heading "Watch Mode"}
       {:choices :mode :selected "save"
        :entries [{:title "On Save" :symbol "square.and.arrow.down" :value "save"}
                  {:title "On Commit" :symbol "arrow.triangle.branch" :value "commit"}]}
       :separator
       {:heading "Recent Builds"}
       {:list :open-build
        :entries [{:title "#41 passed" :value "41"} {:title "#40 failed" :value "40"}]}])

    (defn say [e]
      (print (e :name) " " (e :input) " " (e :value))
      (flush))

    (uniterm/set-menu-bar-icon {:symbol "hammer.fill" :tint :red})
    (uniterm/set-menu-bar-menu (layout "Last run: 2 minutes ago"))
    (print "menu up")
    (flush)

    \(tail)
    """
  }

  private let serveEvents =
    "(uniterm/each-command reader {:rerun say :mode say :open-build say} :open-build)"

  private func startWatcher(
    tail: String, named name: String, in app: XCUIApplication
  ) throws -> ScriptRun {
    _ = waitForTerminal(in: app)

    let run = try startShortNamedScript(watcherScript(tail: tail), named: name, in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertTrue(app.statusItems.firstMatch.appears(timeout: 30), "the icon never showed")
    XCTAssertTrue(
      pollUntil(timeout: 30) { outputText(run).contains("menu up") },
      "the script never set its menu. \(outputText(run)) \((try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "")"
    )

    return run
  }

  /// Starts a declared file whose own file name is `watcher.janet`, so the verified ID the header
  /// names is as short as a real one. `startScript` names the file after the test's scratch
  /// prefix, a UUID long, and a header that carries it draws wide. The shell wrapper keeps the
  /// long scratch name, and only the file's own name matters here.
  private func startShortNamedScript(
    _ source: String, named name: String, in app: XCUIApplication
  ) throws -> ScriptRun {
    let command = try bundledCommand()
    let folder = scratch + "-\(name)-dir"
    let script = folder + "/watcher.janet"
    let shell = scratch + "-\(name).sh"
    let run = ScriptRun(
      status: scratch + "-\(name).status", output: scratch + "-\(name).out",
      errors: scratch + "-\(name).err")

    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try write(source, to: script)
    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(run.output)" 2> "\(run.errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(run.status)"
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, run.status, run.output, run.errors] {
        try? FileManager.default.removeItem(atPath: path)
      }

      try? FileManager.default.removeItem(atPath: folder)
    }

    runInTerminal(shell, in: app)

    return run
  }

  private func outputText(_ run: ScriptRun) -> String {
    (try? String(contentsOfFile: run.output, encoding: .utf8)) ?? ""
  }

  /// The icon's drop-down. The menu bar's own menus are `app.menus` too, so the drop-down is the
  /// menu under the status item.
  private func dropDown(in app: XCUIApplication) -> XCUIElement {
    app.statusItems.firstMatch.menus.firstMatch
  }

  /// True while the drop-down is on screen. The status item keeps its menu in the tree while the
  /// menu is closed, so an item that can take a click is what tells an open menu.
  private func isOpen(in app: XCUIApplication) -> Bool {
    dropDown(in: app).menuItems.firstMatch.isHittable
  }

  /// Opens the drop-down of the icon and waits for uniterm's header to show.
  private func openDropDown(in app: XCUIApplication) {
    app.statusItems.firstMatch.click()

    XCTAssertTrue(
      pollUntil(timeout: 10) { isOpen(in: app) }, "the drop-down never opened")
  }

  private func closeDropDown(in app: XCUIApplication) {
    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(pollUntil(timeout: 10) { !isOpen(in: app) }, "the drop-down stayed open")
  }

  /// Keeps the top right corner of the screen, where a status item's drop-down opens, and the
  /// menu itself when `menu` is given.
  private func keepCorner(_ name: String, menu: XCUIElement? = nil) {
    let screenshot = XCUIScreen.main.screenshot()

    if let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
      let scale = Double(image.width) / Double(NSScreen.main?.frame.width ?? 1728)
      let corner = CGRect(
        x: Double(image.width) - 1000 * scale, y: 0, width: 1000 * scale, height: 640 * scale)

      if let cropped = image.cropping(to: corner),
        let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])
      {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")

        attachment.name = "\(name)-corner"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }

    if let menu, menu.exists {
      let attachment = XCTAttachment(screenshot: menu.screenshot())

      attachment.name = "\(name)-menu"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  /// How many pixels inside a status item's frame are red. The frame is in points.
  private func redPixels(in frame: CGRect, of pixels: Pixels) -> Int {
    let scale = Double(pixels.width) / Double(NSScreen.main?.frame.width ?? 1728)
    var total = 0

    for y in Int(frame.minY * scale)..<min(pixels.height, Int(frame.maxY * scale)) {
      for x in max(0, Int(frame.minX * scale))..<min(pixels.width, Int(frame.maxX * scale))
      where Self.isRed(pixels.pixel(x, y)) {
        total += 1
      }
    }

    return total
  }

  /// The titles of the menu's items in order, with no separators.
  private func titles(of menu: XCUIElement) -> [String] {
    (0..<menu.menuItems.count).map { menu.menuItems.element(boundBy: $0).title }.filter {
      !$0.isEmpty
    }
  }

  /// Clicks at a point on the screen through a coordinate of another app, which is already
  /// frontmost. An XCUIElement's own click activates the app that owns the element, and a
  /// coordinate of another app does not. The point is in screen points.
  ///
  /// The coordinate hangs off the app's first window, because a light app's own frame can be empty.
  /// The offset may land outside the window. The window's frame is read once per click.
  ///
  /// Every use of `other` makes XCUITest snapshot that app's accessibility tree, about five times
  /// per click. Pass an app with a small tree. Finder's, with the desktop in it, took 3.5 to 10 s a
  /// snapshot on a busy machine and left two clicks past the test's allowance.
  private func click(at point: CGPoint, through other: XCUIApplication) {
    let window = other.windows.firstMatch
    let frame = window.frame
    let origin = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))

    origin.withOffset(CGVector(dx: point.x - frame.minX, dy: point.y - frame.minY)).click()
  }

  private func center(of element: XCUIElement) -> CGPoint {
    CGPoint(x: element.frame.midX, y: element.frame.midY)
  }

  /// Catches a drop-down that does not read like a system one. The rendered menu shows uniterm's
  /// header, the script's title with its value, a grey status line, a heading, a pick-one group
  /// with a checkmark, a list, an action, and uniterm's Revoke line, in the mock's order. The test
  /// keeps the menu's capture for a person to read beside the battery icon's, which it also opens
  /// when Control Center lists one. It cannot judge the look.
  func testTheDropDownRendersLikeASystemMenu() throws {
    let app = launchApp()

    _ = try startWatcher(tail: serveEvents, named: "render", in: app)

    openDropDown(in: app)

    let menu = dropDown(in: app)
    let order = titles(of: menu)

    keepCorner("dropdown-\(appearanceName)", menu: menu)
    keep("dropdown-\(appearanceName)")

    let full = "Build Watcher, declared file watcher.janet (PID "

    XCTAssertTrue(order.first?.hasPrefix(full) == true, "\(order)")
    XCTAssertEqual(
      menu.menuItems.element(boundBy: 0).label.hasPrefix(full), true,
      "the header's accessibility label is not the full name")
    XCTAssertLessThan(menu.frame.width, 560, "the drop-down is as wide as \(menu.frame.width)")
    XCTAssertTrue(order.last?.hasPrefix("Revoke Build Watcher") == true, "\(order)")

    for expected in ["Rerun", "On Save", "On Commit", "#41 passed", "#40 failed"] {
      XCTAssertTrue(menu.menuItems[expected].exists, "\(expected) is missing from \(order)")
    }

    let status = menu.menuItems["Last run: 2 minutes ago"]

    XCTAssertTrue(status.exists, "\(order)")
    XCTAssertFalse(status.isEnabled, "a status line can be chosen")
    XCTAssertTrue(menu.menuItems["Rerun"].isEnabled)

    let position = { (title: String) in order.firstIndex(of: title) ?? -1 }

    XCTAssertLessThan(position("Rerun"), position("On Save"))
    XCTAssertLessThan(position("On Save"), position("#41 passed"))

    closeDropDown(in: app)

    let control = XCUIApplication(bundleIdentifier: "com.apple.controlcenter")
    let battery = control.statusItems.matching(
      NSPredicate(format: "label CONTAINS[c] 'battery' OR title CONTAINS[c] 'battery'")
    ).firstMatch

    if battery.exists {
      battery.click()

      _ = pollUntil(timeout: 5) { control.windows.count > 0 || control.menus.count > 0 }

      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())

      attachment.name = "battery-dropdown-\(appearanceName)"
      attachment.lifetime = .keepAlways
      add(attachment)
      keepCorner("battery-dropdown-\(appearanceName)")
      control.typeKey(.escape, modifierFlags: [])
    }
  }

  /// Catches a tinted icon that loses its color when its drop-down opens. The red icon draws red
  /// inside its own frame before the menu opens and while it is open, on the menu bar's look at the
  /// time of the run. The captures are kept.
  func testATintedIconKeepsItsColorWhileTheDropDownIsOpen() throws {
    let app = launchApp()

    _ = try startWatcher(tail: serveEvents, named: "open-tint", in: app)

    let frame = app.statusItems.firstMatch.frame
    let closed = try shot()
    let before = redPixels(in: frame, of: closed)

    keep("open-tint-closed-\(appearanceName)")
    openDropDown(in: app)

    let open = try shot()
    let during = redPixels(in: frame, of: open)

    keep("open-tint-open-\(appearanceName)")
    keepCorner("open-tint-open-\(appearanceName)", menu: dropDown(in: app))
    print("MENUBAR open \(appearanceName) red-closed=\(before) red-open=\(during)")

    XCTAssertGreaterThan(
      before, 25 * pixelsPerSquarePoint, "the red icon drew no red before the menu opened")
    XCTAssertGreaterThan(
      during, 25 * pixelsPerSquarePoint, "the red icon lost its color while its menu was open")

    closeDropDown(in: app)
  }

  /// Catches a drop-down that works only while uniterm is in front, and a choice that brings uniterm
  /// forward. Calculator is frontmost. The menu opens, a list entry is chosen, the controller reads
  /// the event with the menu bar input and the entry's value, and Calculator is still the frontmost
  /// app. Calculator stands in for any other app. Its accessibility tree is tiny, so the clicks
  /// through it stay cheap. Finder's tree held the desktop, and each click took about 26 s.
  func testChoosingARowWorksFromAnotherAppAndBringsNothingForward() throws {
    let app = launchApp()
    let run = try startWatcher(tail: serveEvents, named: "other-app", in: app)
    let other = "com.apple.calculator"
    let calculator = XCUIApplication(bundleIdentifier: other)

    if calculator.state == .notRunning {
      calculator.launch()

      addTeardownBlock {
        if calculator.state != .notRunning {
          calculator.terminate()
        }
      }
    } else {
      calculator.activate()
    }

    XCTAssertTrue(
      pollUntil(timeout: 10) {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == other
      }, "Calculator never came forward")

    click(at: center(of: app.statusItems.firstMatch), through: calculator)

    let entry = dropDown(in: app).menuItems["#41 passed"]
    let opened = pollUntil(timeout: 10) { entry.isHittable }

    XCTAssertTrue(opened, "the drop-down never opened over Calculator")
    click(at: center(of: entry), through: calculator)

    XCTAssertTrue(
      pollUntil(timeout: 20) { outputText(run).contains("open-build menu-bar 41") },
      "the controller never read the choice. \(outputText(run))")
    XCTAssertEqual(
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier, other,
      "choosing a row brought another app forward")
  }

  /// Catches a drop-down that cannot change while open, and one that moves uniterm's lines when it
  /// does. The script rewrites a status line every half second. With the menu open the line's number
  /// goes up, the header stays first, and Revoke stays last.
  func testTheMenuUpdatesWhileOpenAndUnitermsLinesStayPut() throws {
    let app = launchApp()
    let ticking =
      "(for n 0 120 (uniterm/set-menu-bar-menu (layout (string \"tick \" n))) (os/sleep 0.5))"

    _ = try startWatcher(tail: ticking, named: "ticking", in: app)

    openDropDown(in: app)

    let menu = dropDown(in: app)
    let first = titles(of: menu)
    let header = try XCTUnwrap(first.first)

    func tick() -> Int? {
      titles(of: menu).compactMap { $0.hasPrefix("tick ") ? Int($0.dropFirst(5)) : nil }.first
    }

    let start = try XCTUnwrap(tick(), "\(first)")

    XCTAssertTrue(
      pollUntil(timeout: 20) { (tick() ?? 0) > start + 1 }, "the open menu never changed")

    let later = titles(of: menu)

    XCTAssertEqual(later.first, header)
    XCTAssertTrue(later.last?.hasPrefix("Revoke Build Watcher") == true, "\(later)")
    keepCorner("updating-\(appearanceName)", menu: menu)

    closeDropDown(in: app)
  }

  /// Catches a stalled controller that delays the drop-down. The script sets its menu and then
  /// blocks for a minute and never reads. The menu opens and shows the script's rows at once.
  func testAStalledControllerNeverDelaysTheDropDown() throws {
    let app = launchApp()

    _ = try startWatcher(tail: "(os/sleep 60)", named: "stalled", in: app)

    let began = Date()

    app.statusItems.firstMatch.click()

    XCTAssertTrue(
      pollUntil(timeout: 5) { dropDown(in: app).menuItems["Rerun"].isHittable },
      "the stalled controller's rows did not show")
    XCTAssertLessThan(Date().timeIntervalSince(began), 5)

    closeDropDown(in: app)
  }

  /// Catches a stopped controller whose icon stays at full strength or whose menu still offers its
  /// rows. Control-Z stops the script. The icon dims and says stopped to accessibility, the menu
  /// shows uniterm's header, the stopped line naming `fg`, and Revoke, and `fg` brings the rows
  /// back.
  func testAStoppedControllersIconDimsAndItsMenuSaysSo() throws {
    let app = launchApp()

    _ = try startWatcher(tail: serveEvents, named: "stopped", in: app)

    let item = app.statusItems.firstMatch
    let frame = item.frame
    let running = redPixels(in: frame, of: try shot())

    keep("stopped-before-\(appearanceName)")
    app.typeKey("z", modifierFlags: .control)

    XCTAssertTrue(
      pollUntil(timeout: 30) { (item.value as? String ?? "").contains("stopped") },
      "the icon never said it was stopped. value: \(String(describing: item.value))")

    let dimmed = redPixels(in: frame, of: try shot())

    keep("stopped-icon-\(appearanceName)")
    print("MENUBAR stopped \(appearanceName) red-running=\(running) red-stopped=\(dimmed)")
    XCTAssertLessThan(dimmed, running, "the stopped icon kept its full color")

    openDropDown(in: app)

    let menu = dropDown(in: app)
    let order = titles(of: menu)

    keepCorner("stopped-dropdown-\(appearanceName)", menu: menu)

    XCTAssertEqual(order.count, 3, "\(order)")
    XCTAssertEqual(
      order[1], "Stopped by its shell. Resume it with fg in its terminal.", "\(order)")
    XCTAssertTrue(order[2].hasPrefix("Revoke Build Watcher"), "\(order)")
    XCTAssertFalse(menu.menuItems["Rerun"].exists)

    closeDropDown(in: app)
    app.typeText("fg\n")

    XCTAssertTrue(
      pollUntil(timeout: 30) { !(item.value as? String ?? "").contains("stopped") },
      "the icon stayed dimmed after fg")

    openDropDown(in: app)
    XCTAssertTrue(
      pollUntil(timeout: 10) { dropDown(in: app).menuItems["Rerun"].isHittable },
      "the script's rows did not come back")
    closeDropDown(in: app)
  }
}
