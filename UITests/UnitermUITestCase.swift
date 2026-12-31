import AppKit
import OSLog
import XCTest

/// The base class of every UI test. It launches the app in an isolated environment.
///
/// The app reads a throwaway plist for its preferences and writes its terminal config and its saved
/// layout to scratch folders, so no test touches the developer's settings or layout. The layout
/// folder lasts for the whole test, so a test can quit the app and launch it again over the same
/// saved layout.
///
/// The shell reads a fixture folder through `ZDOTDIR` and never the developer's dotfiles. Those may
/// prompt for an ssh passphrase or run anything else. Ghostty's zsh integration restores `ZDOTDIR`
/// for the startup files, so the integration stays on. The production app still starts the user's
/// real login shell.
@MainActor
class UnitermUITestCase: XCTestCase {
  private(set) var scratch = ""

  /// The folder for the app's script socket. A socket path holds 104 bytes, and `scratch` is too
  /// long to hold one, so this sits directly under `/tmp`. The app creates it.
  private(set) var scriptDirectory = ""
  private var launched: [XCUIApplication] = []

  /// Whether the last launch kept the system's open panel. See `launchApp`.
  private var usesRealOpenPanel = false

  /// The file the app's open panel reads its answer from, when the test answers it.
  private var openPanelAnswer: String { scratch + "-open-panel" }

  /// The file the app's screenshot save panel reads its answer from.
  var savePanelAnswer: String { scratch + "-save-panel" }

  /// Logger for test marks, issue marks, and frontmost tracking.
  private let logger = Logger(subsystem: "dev.uniterm.uitests", category: "test-marks")
  private let issueLogger = Logger(subsystem: "dev.uniterm.uitests", category: "issue-marks")
  private let frontmostLogger = Logger(subsystem: "dev.uniterm.uitests", category: "frontmost")

  /// Observer for workspace activation notifications.
  private var activationObserver: NSObjectProtocol?

  /// The frontmost record for attaching to failing tests.
  private let frontmostRecord = FrontmostRecord()

  /// Whether this test kept a review screenshot. A passing test that did keeps its frontmost
  /// record too, since a covered capture fails no assertion.
  private var keptAReview = false

  override func invokeTest() {
    // Log the test's start before setup and its end after teardown, so the marks bracket every
    // gesture.
    //
    // The name includes the class and method.
    //
    // The runner's bundle path tells this build's runner from another checkout's, whose marks can
    // share the log window. The after-run list of reached processes reads only this build's.
    logger.log("Runner bundle: \(Bundle.main.bundlePath, privacy: .public)")
    logger.log("Test start: \(self.name, privacy: .public)")
    super.invokeTest()
    logger.log("Test end: \(self.name, privacy: .public)")
  }

  override func setUpWithError() throws {
    continueAfterFailure = false
    scratch = NSTemporaryDirectory() + "uniterm-ui-\(UUID().uuidString)"
    scriptDirectory = "/tmp/ut-\(UUID().uuidString.prefix(8))"

    try FileManager.default.createDirectory(
      atPath: scratch + "-shell", withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: scratch + "-shell/.zshrc"))

    // Record the frontmost app at test start and observe activation changes.
    startFrontmostTracking()
  }

  /// A leftover instance would be logged at the next launch, so every test ends its app.
  override func tearDownWithError() throws {
    stopFrontmostTracking()

    let record = frontmostRecord.lines
    if !record.isEmpty {
      let attachment = XCTAttachment(string: record.joined(separator: "\n"))
      attachment.name = "frontmost-record.txt"
      attachment.lifetime = keptAReview ? .keepAlways : .deleteOnSuccess
      add(attachment)
    }

    for app in launched where app.state != .notRunning {
      app.terminate()
    }

    launched = []
    try? FileManager.default.removeItem(atPath: scratch + "-shell")
    try? FileManager.default.removeItem(atPath: scratch + "-terminal")
    try? FileManager.default.removeItem(atPath: scratch + "-layout")
    try? FileManager.default.removeItem(atPath: scratch + "-browser")
    try? FileManager.default.removeItem(atPath: scratch + "-browser-hook")
    try? FileManager.default.removeItem(atPath: scratch + "-scripts")
    try? FileManager.default.removeItem(at: downloadsDirectory)
    try? FileManager.default.removeItem(atPath: scratch + "-controller-policy")
    try? FileManager.default.removeItem(atPath: openPanelAnswer)
    try? FileManager.default.removeItem(atPath: openPanelAnswer + ".asked")
    try? FileManager.default.removeItem(atPath: savePanelAnswer)
    try? FileManager.default.removeItem(atPath: savePanelAnswer + ".asked")
    try? FileManager.default.removeItem(atPath: scriptDirectory)
  }

  override func record(_ issue: XCTIssue) {
    issueLogger.log(
      "Issue in \(self.name, privacy: .public): \(issue.compactDescription, privacy: .public)")
    super.record(issue)
  }

  /// The folder the browser's downloads land in during this test. No test reaches the developer's
  /// Downloads folder.
  var downloadsDirectory: URL {
    URL(fileURLWithPath: scratch + "-downloads", isDirectory: true)
  }

  /// The folder the app saves its layout in during this test.
  var layoutDirectory: URL {
    URL(fileURLWithPath: scratch + "-layout", isDirectory: true)
  }

  /// Records the frontmost app at test start and observes activation changes.
  ///
  /// The observer runs on a background queue because XCTest can block the main thread while waiting
  /// on a synthesized event's confirmation.
  private func startFrontmostTracking() {
    let initial = Self.describeFrontmost()
    frontmostLogger.log("At test start: \(initial, privacy: .public)")

    frontmostRecord.start(with: "At test start: \(initial)")

    let queue = OperationQueue()
    queue.qualityOfService = .userInitiated

    activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification,
      object: nil,
      queue: queue
    ) { [frontmostLogger, frontmostRecord] notification in
      let frontmost = UnitermUITestCase.describeFrontmost()
      let timestamp = Date().timeIntervalSinceReferenceDate

      frontmostLogger.log("Activation: \(frontmost, privacy: .public)")
      frontmostRecord.append("Activation at \(timestamp): \(frontmost)")
    }
  }

  private func stopFrontmostTracking() {
    if let observer = activationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      activationObserver = nil
    }
  }

  private static func describeFrontmost() -> String {
    guard let app = NSWorkspace.shared.frontmostApplication else {
      return "none"
    }

    let bundle = app.bundleIdentifier ?? "no bundle ID"
    let name = app.localizedName ?? "unnamed"
    return "\(name) (\(bundle), pid \(app.processIdentifier))"
  }

  /// Writes a layout file before the app launches.
  func plantLayout(_ json: String) throws {
    try FileManager.default.createDirectory(at: layoutDirectory, withIntermediateDirectories: true)
    try Data(json.utf8).write(to: layoutDirectory.appendingPathComponent("layout.json"))
  }

  /// Launches the app. The app stores `settings` in its isolated defaults before it reads them, as
  /// `defaults write` would, so a test starts with a setting such as `paletteMode` already chosen.
  ///
  /// The app writes the seed itself. A seed the runner wrote into the plist would keep answering
  /// reads on macOS 26.7, even after the app changed the setting.
  ///
  /// The app's open panel answers through `choose` unless `realOpenPanel` is set. Only a test about
  /// the system's panel itself should set it. See `choose`.
  func launchApp(
    environment: [String: String] = [:], arguments: [String] = [], settings: [String: String] = [:],
    realOpenPanel: Bool = false
  ) -> XCUIApplication {
    let app = XCUIApplication()
    if !settings.isEmpty {
      guard let seed = try? JSONEncoder().encode(settings) else {
        preconditionFailure("a dictionary of strings always encodes")
      }

      app.launchEnvironment["UNITERM_DEFAULTS_SEED"] = String(decoding: seed, as: UTF8.self)
    }

    for (key, value) in environment {
      app.launchEnvironment[key] = value
    }

    app.launchArguments += arguments

    app.launchEnvironment["UNITERM_DEFAULTS_PATH"] = scratch
    app.launchEnvironment["UNITERM_TERMINAL_DIR"] = scratch + "-terminal"
    app.launchEnvironment["UNITERM_LAYOUT_DIR"] = scratch + "-layout"
    app.launchEnvironment["UNITERM_BROWSER_DIR"] = scratch + "-browser"
    app.launchEnvironment["UNITERM_DOWNLOADS_DIR"] = downloadsDirectory.path

    // A test that relaunches over site data names a throwaway persistent store by a UUID. Every
    // other test keeps the store in memory, so none reaches the developer's real store.
    app.launchEnvironment["UNITERM_BROWSER_STORE"] =
      environment["UNITERM_BROWSER_STORE"] ?? "memory"

    // The starter list compiles at every launch with a fresh browser folder, and it blocks
    // hosts of its own. A test that checks the starter list turns it on.
    app.launchEnvironment["UNITERM_BROWSER_STARTER_LIST"] =
      environment["UNITERM_BROWSER_STARTER_LIST"] ?? "off"
    app.launchEnvironment["UNITERM_SCRIPT_DIR"] = scriptDirectory
    app.launchEnvironment["UNITERM_CONTROLLER_RUNS_DIR"] = scratch + "-controller-runs"
    app.launchEnvironment["UNITERM_CONTROLLER_POLICY_DIR"] = scratch + "-controller-policy"
    app.launchEnvironment["SHELL"] = "/bin/zsh"
    app.launchEnvironment["ZDOTDIR"] = scratch + "-shell"

    // XCUITest types one key at a time, so a typed scratch path of about 150 characters took 5 s on
    // CI. The shell inherits this name for the scratch prefix, and `runInTerminal` types it instead.
    // It rides in the environment, not `.zshrc`, because tests write their own `.zshrc`.
    app.launchEnvironment["UT_SCRATCH"] = scratch
    app.launchEnvironment["SSH_AUTH_SOCK"] = ""
    app.launchEnvironment["UNITERM_PLACE_NAMES"] = "off"

    // The app records each input event it takes to the unified log, so a failed run's kept log
    // shows which of XCTest's events reached it.
    app.launchEnvironment["UNITERM_RECORD_INPUT"] = "1"

    usesRealOpenPanel = realOpenPanel
    if !realOpenPanel { app.launchEnvironment["UNITERM_OPEN_PANEL_ANSWER"] = openPanelAnswer }
    app.launchEnvironment["UNITERM_SAVE_PANEL_ANSWER"] = savePanelAnswer
    app.launch()

    // The mark records the launch in the runner's own words, so a reworded testmanagerd log cannot
    // hide it.
    logger.log("Launched uniterm")
    app.activate()
    launched.append(app)
    return app
  }

  // MARK: Waiting

  /// Keeps a screenshot of uniterm's own element for a person to judge. The `hand-checks` skill's
  /// `collect-reviews.py` finds it by name, so `check` is a screenshot review's check id and `name`
  /// is one of the screenshot names that review lists. The test makes no judgment of the look.
  ///
  /// A capture is of the screen, so another app's window in front lands in the picture. One review
  /// screenshot came back mostly covered by another app, with nothing to say which. The frontmost
  /// record now gets a line for each capture, and it outlives a passing test.
  func keepForReview(_ element: XCUIElement, check: String, name: String) {
    let timestamp = Date().timeIntervalSinceReferenceDate
    frontmostRecord.append(
      "Review capture \(check)--\(name) at \(timestamp): \(Self.describeFrontmost())")
    keptAReview = true

    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = "review--\(check)--\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The nth main window in the order opened, counting from 1. The first is `main-window`. A
  /// number is never reused, so a window opened after a close takes the next one.
  func mainWindow(_ number: Int = 1, in app: XCUIApplication) -> XCUIElement {
    app.windows[number == 1 ? "main-window" : "main-window-\(number)"]
  }

  /// Waits for the window's first terminal to show a prompt. Windows other than the first need
  /// their own number.
  func waitForTerminal(in app: XCUIApplication, window number: Int = 1) -> XCUIElement {
    let terminal = mainWindow(number, in: app).textViews["terminal"]
    XCTAssertTrue(terminal.appears(timeout: 15))

    // Keys typed before the shell reads its terminal can be lost. The fixture's zsh prompt ends in
    // "% ", so wait for it.
    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("% ") }, "the shell never showed a prompt")

    // A synthesized key event goes nowhere while the app is in the background, and the launch-time
    // activation may not have landed yet. Activate once, then wait for the state to settle.
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")
    return terminal
  }

  /// The uniterm.app the tests drive. It sits beside the test runner in the build products folder.
  /// `UNITERM_APP_PATH` names another build.
  func appBundleURL() throws -> URL {
    if let path = ProcessInfo.processInfo.environment["UNITERM_APP_PATH"], !path.isEmpty {
      return URL(fileURLWithPath: path)
    }

    var folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()

    for _ in 0..<8 {
      let app = folder.appendingPathComponent("uniterm.app")

      if FileManager.default.fileExists(atPath: app.path) {
        return app
      }

      folder.deleteLastPathComponent()
    }

    throw XCTSkip("uniterm.app was not found beside the test runner")
  }

  /// The bundled `uniterm` command of the app the tests drive.
  func bundledCommand() throws -> String {
    try appBundleURL().path + "/Contents/Helpers/uniterm"
  }

  /// The test instance's well-known socket, in the folder the app listens in.
  var testSocket: String { scriptDirectory + "/uniterm.sock" }

  /// Types the path of a shell script into the terminal and runs it. A script under `scratch` is
  /// typed through the shell's `UT_SCRATCH` name, which expands to the same full path.
  func runInTerminal(_ script: String, in app: XCUIApplication) {
    if script.hasPrefix(scratch) {
      app.typeText("sh ${UT_SCRATCH}\(script.dropFirst(scratch.count))\n")
    } else {
      app.typeText("sh \(script)\n")
    }
  }

  func write(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  /// Waits for a file the shell writes, and returns what it holds. A file that has not appeared in
  /// 60 seconds fails the test, so a script that never ran cannot hang it.
  ///
  /// The shell's `echo ... > file` creates the file empty before it writes the line. So the file
  /// counts only once it ends in a newline, which every writer's `echo` adds.
  func waitForFile(_ path: String, timeout: TimeInterval = 60) -> String? {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if let text = try? String(contentsOfFile: path, encoding: .utf8), text.hasSuffix("\n") {
        return text
      }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return nil
  }

  /// The path of a Janet file named `name` in the test's own script folder. The file keeps the
  /// plain name a user's script would have, so menus and labels that name the file read as they
  /// would for a user, with no test ID in them.
  func scriptFile(_ name: String) throws -> String {
    let folder = scratch + "-scripts"

    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

    return folder + "/\(name).janet"
  }

  /// Ends the content process of the one web view on show in the window, through the app's debug
  /// hook, and returns the hook's answer. The app must launch with `UNITERM_TEST_BROWSER_DIR` set to
  /// `scratch + "-browser-hook"`. The runner cannot signal the app's processes.
  func killShownPage() -> String? {
    let directory = scratch + "-browser-hook"

    try? FileManager.default.removeItem(atPath: directory + "/kill-web-content.done")
    FileManager.default.createFile(atPath: directory + "/kill-web-content", contents: Data())

    return waitForFile(directory + "/kill-web-content.done", timeout: 10)
  }

  /// Answers the oldest review in the Pending Requests panel as a user does: opens the panel from the
  /// Window menu, selects its first row, and presses the button named `identifier`. The panel
  /// closes after, so the terminal takes the keys again. A test that runs a declared script file
  /// calls it once the script is started, since the file runs no code until its powers are allowed.
  func answerFirstReview(in app: XCUIApplication, pressing identifier: String) {
    let windowMenu = app.menuBars.menuBarItems["Window"]

    recordClickTarget(windowMenu, named: "window-menu", in: app)
    windowMenu.click()

    let pending = app.menuBars.menuItems["Pending Requests\u{2026}"]

    recordClickTarget(pending, named: "pending-requests-item", in: app)
    pending.click()

    let panel = app.windows["pending-requests-window"]

    XCTAssertTrue(panel.appears(timeout: 5), "the Pending Requests panel never opened")

    let row = panel.tables["pending-requests-table"].tableRows.firstMatch

    XCTAssertTrue(row.appears(timeout: 30), "the review never reached the panel")
    XCTAssertTrue(
      waitUntilHittable(row),
      "the review's row cannot take a click. \(focusReport(app)) "
        + clickReport(row, window: panel, in: app))
    recordClickTarget(row, named: "review-row", window: panel, in: app)
    row.click()

    let button = panel.buttons[identifier]

    XCTAssertTrue(button.appears(timeout: 5), "the review offers no \(identifier)")
    button.click()

    let close = panel.buttons[XCUIIdentifierCloseWindow]

    if close.isHittable { close.click() }
  }

  /// A declared Janet file the terminal runs through the bundled command. The shell writes `status`
  /// when the script ends, the script's standard output goes to `output`, and its standard error to
  /// `errors`. The file runs no code until the first review is answered.
  struct ScriptRun {
    let status: String
    let output: String
    let errors: String
  }

  /// Writes `source` and a shell that runs it, and types the shell into the focused terminal. The
  /// files go when the test ends.
  ///
  /// `arguments` follow the script's file on the command line, each quoted for the shell.
  func startScript(
    _ source: String, named name: String, arguments: [String] = [], in app: XCUIApplication
  ) throws -> ScriptRun {
    let command = try bundledCommand()
    let script = try scriptFile(name)
    let shell = scratch + "-\(name).sh"
    let run = ScriptRun(
      status: scratch + "-\(name).status", output: scratch + "-\(name).out",
      errors: scratch + "-\(name).err")

    let quoted = arguments.map { " '" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
      .joined()

    try write(source, to: script)
    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)"\(quoted) > "\(run.output)" 2> "\(run.errors)"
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
    }

    runInTerminal(shell, in: app)

    return run
  }

  /// A declared file for a controller that takes keys. It lays out a text viewer beside the source
  /// pane, plus `extraPanes` in the same row, shows one Markdown page, and prints a line for each
  /// event of the commands in `names`, until the event of `stop`. `commands` is the Janet text of
  /// the declared command list.
  func keyControllerSource(
    commands: String, names: [String], stop: String, extraPanes: String = ""
  ) -> String {
    let handlers = names.map { ":\($0) say" }.joined(separator: " ")

    return """
      (declare-permissions {:name "Synthetic Keys"}
        {:kind :pane-control}
        {:kind :controller-commands
         :commands [\(commands)]})

      (import uniterm)

      (def reader (uniterm/command-events))
      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :text-viewer :control :remote-controlled :weight 2}
                      \(extraPanes)]}))

      (def [_ placed] (layout :panes))
      (def viewer (placed :tab-id))

      (defn send [name arguments]
        (def [ok result] (protect (uniterm/send-command viewer :text-viewer [0 0] name arguments)))

        (unless ok
          (error (if (struct? result)
                   (string name " failed: " (get result :kind) ": " (get result :message))
                   (string name " failed: " result))))

        result)

      (send :wait {:handle ((send :show-markdown {:text "# Slide\\n\\nBody.\\n"}) :handle)
                   :timeout-ms 20000})

      (defn say [event]
        (print (event :name) " " (event :input))
        (flush))

      (uniterm/each-command reader {\(handlers)} :\(stop))
      """
  }

  /// Enables remote control on the focused pane from the File menu, as a user does, and waits for
  /// the pane's control badge. Every new pane starts disconnected, so a script that acts from it
  /// needs this first.
  func enableRemoteControl(pane: Int, in app: XCUIApplication, window number: Int = 1) {
    app.menuBars.menuItems["Enable Remote Control"].click()

    XCTAssertTrue(
      mainWindow(number, in: app).buttons["pane-control-\(pane)"].appears(timeout: 10),
      "the pane never showed its control badge")
  }

  /// Waits until the app reports `runningForeground`. State reads lag a window change, so a single
  /// read right after a close can still say background. With `activating`, the app is asked to
  /// activate once when the first read is not foreground. Without it, only the app's own behavior
  /// can bring it forward, which is what a test of a window close needs to prove.
  func waitForForeground(
    _ app: XCUIApplication, activating: Bool = false, timeout: TimeInterval = 10
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    var asked = false

    while Date() < deadline {
      if app.state == .runningForeground { return true }

      if activating && !asked {
        app.activate()
        asked = true
      }

      Thread.sleep(forTimeInterval: 0.1)
    }

    return app.state == .runningForeground
  }

  func waitFor(
    _ element: XCUIElement, timeout: TimeInterval, _ condition: @escaping (String) -> Bool
  ) -> Bool {
    // Reading `value` of an element that does not exist yet fails the test outright, so a wait that
    // starts before the element appears must check for it first.
    pollUntil(timeout: timeout) {
      guard element.exists, let value = element.value as? String else { return false }

      return condition(value)
    }
  }

  func firstMatch(_ pattern: String, in text: String) -> String? {
    guard let expression = try? NSRegularExpression(pattern: pattern),
      let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text)
    else { return nil }

    return String(text[range])
  }

  /// True when `marker` is on screen with a shell prompt below it, as saved output shows above a
  /// fresh shell's first prompt.
  func promptFollows(_ marker: String, in text: String) -> Bool {
    guard let shown = text.range(of: marker), let prompt = text.range(of: "% ", options: .backwards)
    else { return false }

    return shown.upperBound <= prompt.lowerBound
  }

  func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
    element.disappears(timeout: timeout)
  }

  /// Opens Settings, picks a status bar position, and closes Settings so a main window is key
  /// again.
  func chooseStatusBarPosition(_ title: String, in app: XCUIApplication) {
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.appears(timeout: 5))

    let control = settings.radioGroups["status-bar-position-control"]
    XCTAssertTrue(control.appears(timeout: 5))
    control.radioButtons[title].click()

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(waitUntilGone(settings, timeout: 5))
  }

  /// Waits until the element can take a click. An element can exist before it is on screen: a
  /// closed menu's items have no frame, and a list still settling after a scroll has not moved its
  /// rows into view yet.
  func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
    pollUntil(timeout: timeout) { element.exists && element.isHittable }
  }

  func waitForNoSheet(in window: XCUIElement, timeout: TimeInterval = 5) -> Bool {
    window.sheets.firstMatch.disappears(timeout: timeout)
  }

  /// Keeps a screenshot of uniterm's own element with the test results, never of the screen.
  func keepElementScreenshot(_ element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// A solid image of one color, as PNG data.
  func solidPNG(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> Data {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!

    for y in 0..<height {
      for x in 0..<width {
        rep.setColor(
          NSColor(
            deviceRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255,
            alpha: 1), atX: x, y: y)
      }
    }

    return rep.representation(using: .png, properties: [:])!
  }

  /// The share of `element`'s pixels that `matches`, and the rows they span as a share of the
  /// element's height.
  func share(
    of element: XCUIElement, matching matches: (UInt8, UInt8, UInt8) -> Bool
  ) -> (pixels: Double, rows: Double) {
    guard
      let image = element.screenshot().image.cgImage(
        forProposedRect: nil, context: nil, hints: nil),
      let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
    else { return (0, 0) }

    let bytesPerPixel = image.bitsPerPixel / 8
    var count = 0
    var first = image.height
    var last = -1

    for y in 0..<image.height {
      for x in 0..<image.width {
        let at = y * image.bytesPerRow + x * bytesPerPixel

        if matches(bytes[at], bytes[at + 1], bytes[at + 2]) {
          count += 1
          first = min(first, y)
          last = max(last, y)
        }
      }
    }

    let total = Double(image.width * image.height)

    return (
      Double(count) / total, last < first ? 0 : Double(last - first + 1) / Double(image.height)
    )
  }

  // MARK: Diagnostics

  /// Who held the keyboard when a key seemed to go nowhere: the app's state, the frontmost app,
  /// and the element in the app with keyboard focus. A wait that follows a key names this in its
  /// failure. Then the failure says whether another app took the key or the app sent it elsewhere.
  func focusReport(_ app: XCUIApplication) -> String {
    let front = NSWorkspace.shared.frontmostApplication.map {
      let bundle = $0.bundleIdentifier ?? "no bundle ID"
      return "\($0.localizedName ?? "unnamed") (\(bundle), pid \($0.processIdentifier))"
    }

    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
    var holder = "nothing"

    // Reading a missing element's label fails the test, which would hide the failure this
    // report explains. So the label is read only once the element is known to exist.
    if focused.exists {
      let label = focused.label.isEmpty ? "" : ", labeled '\(focused.label)',"
      holder = "'\(focused.identifier)'\(label)"
    }

    return "The app is \(Self.describe(app.state)). The frontmost app is \(front ?? "none"). "
      + "In the app, \(holder) has keyboard focus."
  }

  /// What a click on `element` would meet, for a failure that names none of it: the element's frame
  /// and whether it can take a click, the window's frame and whether it is on a screen and holds
  /// the keyboard, the frontmost app, and the windows on screen at the click point, front first.
  /// The numbers are screen points with the origin at the top left, as XCUITest reports them.
  func clickReport(
    _ element: XCUIElement, window: XCUIElement? = nil, in app: XCUIApplication
  ) -> String {
    var parts: [String] = []

    guard element.exists else {
      return "The element does not exist. " + focusReport(app)
    }

    let frame = element.frame
    let point = CGPoint(x: frame.midX, y: frame.midY)

    parts.append("Element frame \(Self.text(frame)), hittable \(element.isHittable).")

    if let window {
      if window.exists {
        let onScreen = NSScreen.screens.contains { $0.frame.intersects(window.frame) }

        let keyed =
          app.windows.matching(NSPredicate(format: "hasKeyboardFocus == true"))
          .matching(identifier: window.identifier).count > 0
        let hittable = window.isHittable
        let frame = Self.text(window.frame)

        parts.append(
          "Window frame \(frame), on a screen \(onScreen), key \(keyed), hittable \(hittable).")
      } else {
        parts.append("The window does not exist.")
      }
    }

    let covering = Self.windows(at: point).prefix(4).joined(separator: "; ")

    parts.append(
      "Windows at the click point \(Int(point.x)),\(Int(point.y)), front first: "
        + (covering.isEmpty ? "none" : covering) + ".")
    parts.append(focusReport(app))

    return parts.joined(separator: " ")
  }

  /// Keeps `clickReport` for a click as a text attachment. A passing test deletes it, and a failed
  /// test keeps it, so the report is there when the click itself crashes the test, as XCUITest's
  /// own "point.x != INFINITY" assertion does before any message of ours.
  func recordClickTarget(
    _ element: XCUIElement, named name: String, window: XCUIElement? = nil,
    in app: XCUIApplication
  ) {
    let attachment = XCTAttachment(
      string: clickReport(element, window: window, in: app))

    attachment.name = "click-target-\(name)"
    add(attachment)
  }

  private static func text(_ frame: CGRect) -> String {
    "{\(Int(frame.minX)), \(Int(frame.minY)), \(Int(frame.width)) x \(Int(frame.height))}"
  }

  /// The windows on screen that hold `point`, front first, as owner, layer, and frame.
  private static func windows(at point: CGPoint) -> [String] {
    guard
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
        as? [[String: Any]]
    else { return [] }

    return list.compactMap { info in
      guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
        let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"],
        let height = bounds["Height"],
        CGRect(x: x, y: y, width: width, height: height).contains(point)
      else { return nil }

      let owner = info[kCGWindowOwnerName as String] as? String ?? "unknown"
      let layer = info[kCGWindowLayer as String] as? Int ?? 0

      return "\(owner) layer \(layer) \(text(CGRect(x: x, y: y, width: width, height: height)))"
    }
  }

  private static func describe(_ state: XCUIApplication.State) -> String {
    switch state {
    case .runningForeground: return "in the foreground"
    case .runningBackground: return "in the background"
    case .notRunning: return "not running"
    case .unknown: return "in an unknown state"
    @unknown default: return "in state \(state.rawValue)"
    }
  }

  // MARK: Launcher

  /// The launcher in a window. It is the whole content of a new pane until an applet is chosen.
  func launcher(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["launcher"]
  }

  /// Presses a split key, waits for the launcher, then accepts its default, a terminal in shell
  /// mode.
  func openPane(
    in app: XCUIApplication, window number: Int = 1, keys: String,
    modifiers: XCUIElement.KeyModifierFlags
  ) {
    let window = mainWindow(number, in: app)

    app.typeKey(keys, modifierFlags: modifiers)
    XCTAssertTrue(
      launcher(in: window).appears(timeout: 5),
      "the launcher never opened. \(focusReport(app))")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(launcher(in: window), timeout: 10), "Return left the launcher")
  }

  /// Chooses `file` in the open panel that the last action asked for. The panel must hang from a
  /// window, as a sheet.
  ///
  /// By default the app's panel is answered through a file, and the system's panel never shows.
  /// That panel runs in another process, and each accessibility query while it shows takes 1.5 to
  /// 5 s. A test about what uniterm does with a chosen file has no use for that cost. A test that
  /// launched with `realOpenPanel` drives the system's panel instead.
  func choose(_ file: URL, in app: XCUIApplication, window: XCUIElement) {
    guard usesRealOpenPanel else {
      answerOpenPanel(with: file)
      return
    }

    chooseInSystemPanel(file, in: app, window: window)
  }

  private func answerOpenPanel(with file: URL) {
    let request = answerOpenPanel(choosing: [file])
    XCTAssertTrue(
      request?.hangsFromWindow ?? false,
      "the open panel would not hang from the window: \(String(describing: request))")
  }

  /// What the app asked its open panel for: whether it hangs from a window as a sheet or runs as a
  /// modal, and the folder it starts in.
  struct OpenPanelAsk: Equatable {
    var hangsFromWindow: Bool
    var directory: String
  }

  /// Waits for the app to ask for an open panel, then answers it with `files`, in order. An empty
  /// list answers cancel. Returns what the app asked for, or nil when it never asked. Only a launch
  /// without `realOpenPanel` asks this way.
  @discardableResult
  func answerOpenPanel(choosing files: [URL]) -> OpenPanelAsk? {
    let asked = openPanelAnswer + ".asked"
    let request = waitForFile(asked, timeout: 10)
    XCTAssertNotNil(request, "the app never asked for an open panel")

    try? FileManager.default.removeItem(atPath: asked)

    let answer = files.map { $0.path + "\n" }.joined()

    do {
      try answer.write(toFile: openPanelAnswer, atomically: true, encoding: .utf8)
    } catch {
      XCTFail("could not answer the open panel: \(error)")
    }

    guard let line = request?.trimmingCharacters(in: .newlines),
      let space = line.firstIndex(of: " ")
    else { return nil }

    return OpenPanelAsk(
      hangsFromWindow: line[..<space] == "sheet",
      directory: String(line[line.index(after: space)...]))
  }

  /// Chooses a file in the system's open panel that is already showing, by entering its path in
  /// the go-to-folder sheet. The path is typed. Pasting it would rewrite the developer's clipboard,
  /// which may hold secrets. The field autocompletes a typed path against sibling folders, so the
  /// entry is slow and the path is checked after it.
  ///
  /// Each query while the panel shows takes 1.5 to 5 s, so each wait on the panel allows 20 s. That
  /// holds several queries, where 5 s held one and failed whenever the first came too early.
  private func chooseInSystemPanel(_ file: URL, in app: XCUIApplication, window: XCUIElement) {
    let panel = window.sheets.firstMatch
    XCTAssertTrue(panel.appears(timeout: 20), "no open panel")

    app.typeKey("g", modifierFlags: [.command, .shift])

    let goTo = panel.sheets.firstMatch
    XCTAssertTrue(goTo.appears(timeout: 20), "no go-to-folder sheet. \(focusReport(app))")

    let pasteboardChanges = NSPasteboard.general.changeCount

    app.typeText(file.path)

    XCTAssertEqual(
      NSPasteboard.general.changeCount, pasteboardChanges,
      "entering the path rewrote the user's clipboard")

    // Check the entered path, because a path the field changed sends the panel nowhere.
    let typed = goTo.textFields.firstMatch
    XCTAssertTrue(
      waitFor(typed, timeout: 20) { $0 == file.path },
      "the go-to field holds \(String(describing: typed.value)), not \(file.path)")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(
      waitUntilGone(goTo, timeout: 20),
      "the go-to-folder sheet never closed. \(focusReport(app)) "
        + "The sheet: \(goTo.debugDescription)")

    // The go-to sheet closes before the panel moves its selection to the file. A Return in that gap
    // closes the panel without opening the file, so wait for the file's row to show as selected.
    let name = file.lastPathComponent
    let shown = NSPredicate(format: "value == %@ OR label == %@ OR title == %@", name, name, name)
    let selected = panel.descendants(matching: .any)
      .matching(NSPredicate(format: "selected == true"))
      .containing(shown).firstMatch
    XCTAssertTrue(
      selected.appears(timeout: 20), "the panel never selected \(name). \(focusReport(app))")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitForNoSheet(in: window, timeout: 20), "the panel never closed")
  }
}

/// The lines of a test's frontmost record. The activation observer appends from its own queue while
/// the test reads the lines at teardown on the main thread, so every access goes through one serial
/// queue. That queue is what makes the unchecked conformance safe.
private final class FrontmostRecord: @unchecked Sendable {
  private let queue = DispatchQueue(label: "dev.uniterm.uitests.frontmost-record")
  private var stored: [String] = []

  var lines: [String] { queue.sync { stored } }

  func start(with line: String) {
    queue.sync { stored = [line] }
  }

  func append(_ line: String) {
    queue.sync { stored.append(line) }
  }
}
