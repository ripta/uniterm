import AppKit
import XCTest

/// Quits and relaunches the real app over a saved layout. Each test proves a contract that needs
/// the real window server, the real Cmd-Q path, and real shells.
///
/// The saved layout lives in a folder of its own for each test, so no test reads or writes the
/// developer's layout. The relaunches pass `-NSQuitAlwaysKeepsWindows NO`, which is what the
/// system setting "Close windows when quitting an application" does to an app. The layout must
/// come back anyway.
@MainActor
final class LayoutUITests: UnitermUITestCase {
  private let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]

  /// A debounce so long that only the save on quit can write the layout.
  private let quitSavesOnly = ["UNITERM_LAYOUT_DEBOUNCE": "3600"]

  private let shellDescription =
    #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#

  /// Catches a relaunch that loses the pane tree, a pane's ID, its place, or its shell's
  /// directory. The first launch makes three panes, with the third in a column under the second,
  /// and moves the third pane's shell to /usr/bin. After Cmd-Q and a relaunch the panes are in
  /// the same places, and the shell that holds focus starts in /usr/bin.
  func testQuitAndRelaunchRestoreTheSplitLayoutAndTheShellDirectory() throws {
    let app = launchApp(arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: window))
    openPane(in: app, keys: "d", modifiers: [.command, .shift])
    XCTAssertTrue(waitForPaneCount(3, in: window))

    let focused = panesInReadingOrder(in: window).last!
    XCTAssertTrue(waitFor(focused.textViews["terminal"], timeout: 40) { $0.contains("% ") })

    app.typeText("cd /usr/bin\n")
    let directory = window.descendants(matching: .any).matching(identifier: "status-applet-0")
      .firstMatch
    XCTAssertTrue(
      waitFor(directory, timeout: 15) { $0 == "bin" },
      "the status bar never showed the new directory")

    let before = panesInReadingOrder(in: window).map { ($0.identifier, $0.frame) }
    let windowFrame = window.frame

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    let restored = mainWindow(in: relaunched)
    XCTAssertTrue(restored.appears(timeout: 20))
    XCTAssertTrue(waitForPaneCount(3, in: restored))

    let after = panesInReadingOrder(in: restored).map { ($0.identifier, $0.frame) }

    XCTAssertEqual(after.map(\.0), before.map(\.0), "the pane IDs changed")

    for (old, new) in zip(before, after) {
      XCTAssertEqual(new.1.minX, old.1.minX, accuracy: 3, old.0)
      XCTAssertEqual(new.1.minY, old.1.minY, accuracy: 3, old.0)
      XCTAssertEqual(new.1.width, old.1.width, accuracy: 3, old.0)
      XCTAssertEqual(new.1.height, old.1.height, accuracy: 3, old.0)
    }

    XCTAssertEqual(restored.frame.minX, windowFrame.minX, accuracy: 3)
    XCTAssertEqual(restored.frame.width, windowFrame.width, accuracy: 3)

    let terminal = panesInReadingOrder(in: restored).last!.textViews["terminal"]
    XCTAssertTrue(waitFor(terminal, timeout: 40) { $0.contains("% ") })

    relaunched.typeText("pwd\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { $0.contains("/usr/bin") },
      "the shell did not start in /usr/bin")
  }

  /// Catches a relaunch that loses a terminal's output or its command stripes, or leaves either on
  /// disk. The shell prints a marker and fails a command before Cmd-Q. After the relaunch the marker
  /// sits above a fresh prompt, both stripes are back, and the saved files are gone.
  func testATerminalShowsItsEarlierOutputAfterARelaunch() throws {
    let app = launchApp(arguments: closeWindowsOnQuit)
    let terminal = waitForTerminal(in: app)
    XCTAssertTrue(waitFor(terminal, timeout: 40) { $0.contains("% ") })

    app.typeText("echo \"SB:$((6*7)):relaunch\"\n")
    XCTAssertTrue(waitFor(terminal, timeout: 20) { $0.contains("SB:42:relaunch") })

    app.typeText("sh -c \"exit 7\"\n")

    let stripesAreThere = { (window: XCUIElement) in
      let labels = window.descendants(matching: .any)
        .matching(identifier: "terminal-command-stripe").allElementsBoundByIndex.map(\.label)

      return labels.contains { $0.hasPrefix("echo \"SB:$((6*7)):relaunch\", exit code 0") }
        && labels.contains { $0.hasPrefix("sh -c \"exit 7\", exit code 7") }
    }
    XCTAssertTrue(pollUntil(timeout: 20) { stripesAreThere(self.mainWindow(in: app)) })

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let saved = URL(fileURLWithPath: scratch + "-terminal/scrollback")
    let files = try FileManager.default.contentsOfDirectory(atPath: saved.path)
    XCTAssertEqual(files.count, 2, "the quit saved no scrollback and marks: \(files)")
    XCTAssertEqual(files.filter { $0.hasSuffix(".marks.txt") }.count, 1, "\(files)")

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    let restored = waitForTerminal(in: relaunched)
    XCTAssertTrue(
      waitFor(restored, timeout: 40) { self.promptFollows("SB:42:relaunch", in: $0) },
      "the restored tab lost its output: \(restored.value as? String ?? "")")
    XCTAssertTrue(
      pollUntil(timeout: 20) { stripesAreThere(self.mainWindow(in: relaunched)) },
      "the restored tab lost its stripes")

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saved.path), [])
  }

  /// Catches a quit that drops a change made an instant before it. The save delay is an hour, so
  /// the split reaches the file only if Cmd-Q writes it.
  func testAChangeMadeJustBeforeQuitStillRestores() throws {
    let app = launchApp(environment: quitSavesOnly)
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: window))

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp()
    XCTAssertTrue(waitForPaneCount(2, in: mainWindow(in: relaunched)))
  }

  /// Catches AppKit restoring a window on top of uniterm's own restore. Two windows, with two
  /// panes in the first, are open at Cmd-Q. After the relaunch there are exactly two windows, with
  /// the same pane counts.
  func testRelaunchOpensEachWindowOnceWhateverTheQuitSettingSays() throws {
    let app = launchApp(arguments: closeWindowsOnQuit)
    _ = waitForTerminal(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(waitForPaneCount(2, in: mainWindow(in: app)))

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    XCTAssertTrue(mainWindow(in: relaunched).appears(timeout: 20))
    XCTAssertTrue(mainWindow(2, in: relaunched).appears(timeout: 20))
    XCTAssertTrue(waitForPaneCount(2, in: mainWindow(in: relaunched)))
    XCTAssertTrue(waitForPaneCount(1, in: mainWindow(2, in: relaunched)))

    // A copy from AppKit restoration would arrive during the launch. No event marks its absence, so
    // the check waits the shortest time that still covers window creation.
    Thread.sleep(forTimeInterval: 1)

    XCTAssertEqual(
      relaunched.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main-window'")).count,
      2, "a window was opened twice")
  }

  /// Catches a layout file that is read as trusted. Garbage on disk leaves a default window, keeps
  /// the file aside, and does not delete it.
  func testAnUnreadableLayoutFileIsKeptAsideAndADefaultWindowOpens() throws {
    try plantLayout("this is not a layout")

    let app = launchApp()
    _ = waitForTerminal(in: app)

    XCTAssertEqual(paneGroups(in: mainWindow(in: app)).count, 1)

    let kept = try FileManager.default.contentsOfDirectory(atPath: layoutDirectory.path)
      .filter { $0.hasPrefix("layout.kept-") }

    XCTAssertEqual(kept.count, 1, "the unreadable file was not kept aside")
    XCTAssertEqual(
      try String(contentsOf: layoutDirectory.appendingPathComponent(kept[0]), encoding: .utf8),
      "this is not a layout")
  }

  /// Catches a description that this build cannot read being dropped or rewritten. The second pane
  /// holds a description from a newer build. It shows a placeholder, and after a quit the file
  /// still holds those exact bytes. A second window is opened first, so the file must be
  /// rewritten, and the save delay is an hour, so the write is the one Cmd-Q makes.
  func testAnUnknownDescriptionShowsAPlaceholderAndSurvivesAQuitUnchanged() throws {
    let future =
      #"{ "type":"future-viewer", "version":9,  "payload":{"big":12345678901234567890} }"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shellDescription)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(future)}}]}}]}
      """)

    let app = launchApp(environment: quitSavesOnly)
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let placeholder = window.descendants(matching: .any).matching(identifier: "placeholder-pane")
      .firstMatch
    XCTAssertTrue(placeholder.appears(timeout: 10), "no placeholder pane")

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8)

    XCTAssertEqual(
      written.components(separatedBy: #""frame""#).count, 3, "the new window was not saved")
    XCTAssertTrue(written.contains(#""applet":\#(future)}"#), "the description changed: \(written)")
  }

  /// Catches a restore that runs a program. A saved program-mode pane shows its command and a Run
  /// button, and starts nothing. The command would create a marker file if it ran.
  func testAProgramModePaneRestoresWithoutRunningItsCommand() throws {
    let marker = layoutDirectory.appendingPathComponent("ran")
    try FileManager.default.createDirectory(at: layoutDirectory, withIntermediateDirectories: true)

    let program =
      #"{"type":"terminal","version":1,"payload":{"mode":"program","command":"/usr/bin/touch \#(marker.path)","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":\(program)}}]}
      """)

    let app = launchApp()
    let prompt = mainWindow(in: app).descendants(matching: .any)
      .matching(identifier: "terminal-run-prompt").firstMatch

    XCTAssertTrue(prompt.appears(timeout: 20), "the Run prompt never showed")
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the command ran")
  }

  /// Catches a Close button that runs the program or leaves its pane behind. Clicking Close on a
  /// restored program pane closes that pane, keeps the shell pane beside it, and runs nothing.
  func testCloseOnARestoredProgramPaneClosesItWithoutRunning() throws {
    let marker = layoutDirectory.appendingPathComponent("ran")
    try FileManager.default.createDirectory(at: layoutDirectory, withIntermediateDirectories: true)

    let program =
      #"{"type":"terminal","version":1,"payload":{"mode":"program","command":"/usr/bin/touch \#(marker.path)","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shellDescription)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(program)}}]}}]}
      """)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    let prompt = window.descendants(matching: .any)
      .matching(identifier: "terminal-run-prompt").firstMatch

    XCTAssertTrue(prompt.appears(timeout: 20), "the Run prompt never showed")
    XCTAssertEqual(paneGroups(in: window).count, 2)

    // A person judges the prompt's look in these two screenshots.
    let check = "uterm-001-m7-run-prompt-look"

    settleForScreenshot()
    keepForReview(window, check: check, name: "light-run-prompt")

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: check, name: "dark-run-prompt")

    window.buttons.matching(identifier: "terminal-run-close-button").firstMatch.click()

    XCTAssertTrue(prompt.disappears(timeout: 10), "the program pane stayed open")
    XCTAssertEqual(paneGroups(in: window).count, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the command ran")
  }

  /// Catches a crash guard that never reaches the app, or one that loses the layout. The marker
  /// says three launches in a row never finished. The next launch opens one default window, keeps
  /// the saved layout aside byte for byte, tells the user, and clears the marker once it finishes.
  func testALaunchAfterThreeUnfinishedOnesKeepsTheLayoutAsideAndSaysSo() throws {
    let saved = """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shellDescription)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(shellDescription)}}]}}]}
      """
    try plantLayout(saved)

    let marker = layoutDirectory.appendingPathComponent("launch.marker")
    try Data("3\n".utf8).write(to: marker)

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    XCTAssertEqual(paneGroups(in: window).count, 1, "the saved split was restored")

    let message = window.staticTexts["status-message"]
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("did not finish starting 3 times in a row") },
      "the keep-aside warning never showed")

    let kept = try FileManager.default.contentsOfDirectory(atPath: layoutDirectory.path)
      .filter { $0.hasPrefix("layout.kept-") }
    XCTAssertEqual(kept.count, 1, "the layout was not kept aside")
    XCTAssertEqual(
      try String(contentsOf: layoutDirectory.appendingPathComponent(kept[0]), encoding: .utf8),
      saved)

    XCTAssertTrue(
      pollUntil(timeout: 10) { !FileManager.default.fileExists(atPath: marker.path) },
      "the marker survived a launch that finished")
  }

  /// Catches a crash that loses the layout or counts as a failed launch. A second window is
  /// opened, the debounced save writes it, and the app is killed with no quit. The relaunch opens
  /// both windows and keeps nothing aside.
  func testAKilledAppRestoresItsLastSavedLayout() throws {
    let app = launchApp()
    _ = waitForTerminal(in: app)

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    let layout = layoutDirectory.appendingPathComponent("layout.json")
    let saved = pollUntil(timeout: 15) {
      (try? String(contentsOf: layout, encoding: .utf8))?
        .components(separatedBy: #""frame""#).count == 3
    }
    XCTAssertTrue(saved, "the second window was never saved")

    app.terminate()

    let relaunched = launchApp()
    _ = waitForTerminal(in: relaunched)
    _ = waitForTerminal(in: relaunched, window: 2)

    XCTAssertEqual(
      relaunched.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main-window'")).count,
      2, "the windows saved before the crash did not come back")

    let kept = try FileManager.default.contentsOfDirectory(atPath: layoutDirectory.path)
      .filter { $0.hasPrefix("layout.kept-") }
    XCTAssertEqual(kept, [], "a crash after launch was counted as a failed launch")
  }

  /// Catches a second instance that restores or saves the first one's layout, or that hides the
  /// fact. The test holds the layout lock, as a running uniterm would. The app opens one default
  /// pane, marks each of its windows, and leaves the layout file's bytes alone through a quit.
  func testASecondInstanceNeitherRestoresNorSavesTheLayout() throws {
    let saved = """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shellDescription)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(shellDescription)}}]}}]}
      """
    try plantLayout(saved)

    let lock = open(
      layoutDirectory.appendingPathComponent("layout.lock").path, O_RDWR | O_CREAT, 0o600)
    XCTAssertGreaterThanOrEqual(lock, 0)
    XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0, "the test could not take the lock")
    defer { close(lock) }

    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    XCTAssertEqual(paneGroups(in: window).count, 1, "the second instance restored the layout")
    XCTAssertTrue(
      window.descendants(matching: .any)["status-window-layout-not-saved"].appears(timeout: 10),
      "the first window does not say its layout is not saved")

    app.typeKey("n", modifierFlags: .command)
    _ = waitForTerminal(in: app, window: 2)

    XCTAssertTrue(
      mainWindow(2, in: app).descendants(matching: .any)["status-window-layout-not-saved"]
        .appears(timeout: 10),
      "a new window does not say its layout is not saved")

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    XCTAssertEqual(
      try String(
        contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8),
      saved, "the second instance wrote the layout")
  }

  /// A window saved on a screen that is gone opens on the screens that exist now.
  func testAWindowSavedOffscreenOpensOnAVisibleScreen() throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":20000,"y":20000,"width":800,"height":500},
      "screen":{"x":19000,"y":19000,"width":2000,"height":1200},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":\(shellDescription)}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)
    XCTAssertTrue(window.appears(timeout: 20))

    let screens = NSScreen.screens.map(\.frame)
    let right = screens.map(\.maxX).max() ?? 0
    let left = screens.map(\.minX).min() ?? 0

    XCTAssertGreaterThanOrEqual(window.frame.minX, left)
    XCTAssertLessThanOrEqual(window.frame.maxX, right)
  }

  // MARK: A held layout read

  /// The layout of one window with one shell pane.
  private var oneShellLayout: String {
    """
    {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1000,"height":600},"highWaterMark":1,
    "focusedPane":1,"tree":{"kind":"pane","id":1,"applet":\(shellDescription)}}]}
    """
  }

  /// The file that releases the read. The app's debug hook holds the read until it exists.
  private var releaseFile: URL { URL(fileURLWithPath: scratch + "-release-read") }

  /// Catches a restored window that gives the keyboard to the pane AppKit picks, not the pane the
  /// layout saved as focused. A window that opens while the app is already active becomes key as it
  /// shows. AppKit then hands its responder to the first view that takes one, here the browser's
  /// address field, and the focus mark followed it.
  ///
  /// The held read makes that order certain: the app is frontmost before the read ends, so the
  /// window opens into an active app. Without the hold, the order is a race the launch usually wins.
  func testARestoredWindowOpeningIntoAnActiveAppKeepsTheSavedFocus() throws {
    let browser =
      #"{"type":"browser","version":1,"payload":{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}}"#

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(shellDescription)}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":\(browser)}}]}}]}
      """)
    addTeardownBlock { [releaseFile] in try? FileManager.default.removeItem(at: releaseFile) }

    let app = launchApp(environment: ["UNITERM_TEST_HOLD_LAYOUT_READ": releaseFile.path])

    XCTAssertEqual(app.windows.count, 0, "a window opened while the read was held")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    try Data().write(to: releaseFile)

    let window = mainWindow(in: app)
    let shellPane = window.groups["pane-1"]
    let browserPane = window.groups["pane-2"]

    XCTAssertTrue(browserPane.appears(timeout: 20), "the restored window has no browser pane")
    _ = waitForTerminal(in: app)

    XCTAssertEqual(
      shellPane.value as? String, "focused", "the saved focus did not survive the show")
    XCTAssertEqual(browserPane.value as? String, "unfocused")
  }

  /// Catches a launch that freezes the menu bar while the layout reads. The read is held, no window
  /// exists, and the app menu must still open. Releasing the read then restores the saved window.
  /// It proves the menu opens, and it cannot prove the menu's commands run, since they wait.
  func testTheMenuBarRespondsWhileTheLayoutReadIsHeld() throws {
    try plantLayout(oneShellLayout)
    addTeardownBlock { [releaseFile] in try? FileManager.default.removeItem(at: releaseFile) }

    let app = launchApp(
      environment: ["UNITERM_TEST_HOLD_LAYOUT_READ": releaseFile.path])

    XCTAssertEqual(app.windows.count, 0, "a window opened while the read was held")

    app.menuBars.menuBarItems["uniterm"].click()

    XCTAssertTrue(
      app.menuBars.menuItems["Quit uniterm"].appears(timeout: 15),
      "the app menu did not open while the read was held")

    app.typeKey(.escape, modifierFlags: [])

    try Data().write(to: releaseFile)
    _ = waitForTerminal(in: app)
  }

  /// The file the app writes when its hold has answered the nth quit.
  private func quitSignal(_ number: Int) -> String { releaseFile.path + ".quit-\(number)" }

  /// The file the app writes when it has dropped the nth quit that came while one waited.
  private func dropSignal(_ number: Int) -> String { releaseFile.path + ".dropped-\(number)" }

  /// Sends Cmd-Q while the read is held and waits for the app to say it took the quit. It then
  /// runs `secondQuit`, releases the read, and expects the process to exit with `layout.json`
  /// holding the same bytes.
  ///
  /// With `awaitsDrop`, it waits until the app says it dropped the second quit, or until the
  /// process ends. So a second quit that slips past the guard fails here, however late it lands.
  private func quitDuringTheHeldRead(
    awaitsDrop: Bool = false, secondQuit: (XCUIApplication) throws -> Void
  ) throws {
    try plantLayout(oneShellLayout)
    addTeardownBlock { [releaseFile] in
      try? FileManager.default.removeItem(at: releaseFile)

      for number in 1...2 {
        try? FileManager.default.removeItem(atPath: releaseFile.path + ".quit-\(number)")
        try? FileManager.default.removeItem(atPath: releaseFile.path + ".dropped-\(number)")
      }
    }

    let file = layoutDirectory.appendingPathComponent("layout.json")
    let original = try Data(contentsOf: file)

    let app = launchApp(environment: ["UNITERM_TEST_HOLD_LAYOUT_READ": releaseFile.path])

    app.typeKey("q", modifierFlags: .command)

    XCTAssertTrue(
      pollUntil(timeout: 20) { FileManager.default.fileExists(atPath: quitSignal(1)) },
      "the app never took the quit during the held read")

    try secondQuit(app)

    if awaitsDrop {
      _ = pollUntil(timeout: 20) {
        FileManager.default.fileExists(atPath: dropSignal(1)) || app.state == .notRunning
      }

      XCTAssertTrue(
        FileManager.default.fileExists(atPath: dropSignal(1)),
        "the second quit was never dropped by the guard")
    }

    XCTAssertNotEqual(app.state, .notRunning, "the app quit before the read ended")

    try Data().write(to: releaseFile)

    XCTAssertTrue(app.wait(for: .notRunning, timeout: 30), "the quit did not end the process")
    XCTAssertEqual(try Data(contentsOf: file), original)

    let names = try FileManager.default.contentsOfDirectory(atPath: layoutDirectory.path)
    XCTAssertFalse(names.contains("launch.marker"), "the quit left a launch marker")
    XCTAssertFalse(names.contains { $0.hasPrefix("layout.kept-") })
  }

  /// Catches a quit during the read that waits forever, saves over the file, or leaves a marker.
  /// The app signals when it took the quit, and only then is the read released. The launch cannot
  /// finish normally first, so the process must exit with the file untouched.
  func testAQuitDuringTheHeldReadExitsAndLeavesTheLayoutFileUnchanged() throws {
    try quitDuringTheHeldRead { _ in }
  }

  /// Catches a repeated Cmd-Q that ends the process while the read is held. Without the guard in
  /// `UnitermApplication.terminate(_:)`, the second Cmd-Q exited the app at once, with no
  /// call to `applicationShouldTerminate` and no launch end. A second key follows the one the app
  /// took. The app must say that its guard dropped that key, and still run until the read is
  /// released. It must then exit with `layout.json` unchanged, no file moved aside, and no launch
  /// marker, which is the count before the launch.
  ///
  /// It covers the Quit menu item's route only. A quit Apple event, as the Dock or a logout sends,
  /// is not covered: the test runner may not send one. The package test on `requestQuit` owns the
  /// contract of the second request.
  func testARepeatedQuitKeyDuringTheHeldReadStillEndsInTheFirstQuit() throws {
    try quitDuringTheHeldRead(awaitsDrop: true) { $0.typeKey("q", modifierFlags: .command) }
  }

  // MARK: Helpers

  private func paneGroups(in window: XCUIElement) -> XCUIElementQuery {
    window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'"))
  }

  private func waitForPaneCount(_ count: Int, in window: XCUIElement, timeout: TimeInterval = 20)
    -> Bool
  {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if paneGroups(in: window).count == count { return true }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return false
  }

  private func panesInReadingOrder(in window: XCUIElement) -> [XCUIElement] {
    paneGroups(in: window).allElementsBoundByIndex.sorted {
      let a = $0.frame
      let b = $1.frame
      return (a.minX.rounded(), a.minY.rounded()) < (b.minX.rounded(), b.minY.rounded())
    }
  }
}
