import XCTest

/// What a terminal tab and an open panel do while the folder they start in does not answer, as a
/// network mount that stopped answering would not. The app's debug hook stalls the check of one
/// folder, so the folder itself is a real one the shell can enter.
@MainActor
final class DirectoryWaitUITests: UnitermUITestCase {
  private func makeFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-stalled-\(UUID().uuidString.prefix(8))", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  /// Enters the stalled folder in the first terminal and waits for the status bar to show it, so the
  /// shell has reported it.
  private func enter(
    _ folder: URL, in app: XCUIApplication, window: XCUIElement, terminal: XCUIElement
  ) {
    app.typeText("cd \(folder.path) && echo \"E:$((2+3)):\"\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.promptFollows("E:5:", in: $0) }, "the cd never ran")

    let directory = window.descendants(matching: .any).matching(identifier: "status-applet-0")
      .firstMatch
    XCTAssertTrue(
      waitFor(directory, timeout: 15) { $0 == folder.lastPathComponent },
      "the status bar never showed the folder")
  }

  /// Catches a new tab that shows nothing while its folder is checked, one that lets typed keys
  /// reach a shell in the wrong place, and a button that does not start the shell in home. The new
  /// tab names the folder it waits for and keeps a review screenshot. Typed keys, Space, and Return
  /// leave it waiting. Only the button starts the shell, in the home folder, with the typed text
  /// never run.
  func testANewTabWaitsOnAStalledFolderUntilTheButtonStartsHome() throws {
    let folder = try makeFolder()
    let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)

    let app = launchApp(environment: ["UNITERM_TEST_STALLED_DIRECTORY": folder.path])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    enter(folder, in: app, window: window, terminal: terminal)

    app.typeKey("t", modifierFlags: .command)

    let waiting = window.groups["terminal-waiting-view"]
    XCTAssertTrue(waiting.appears(timeout: 10), "the new tab never showed it waits")

    let label = window.staticTexts["terminal-waiting-folder"]
    XCTAssertTrue(
      waitFor(label, timeout: 5) { $0.contains(folder.lastPathComponent) },
      "the waiting view does not name the folder")

    let button = window.buttons["terminal-waiting-home-button"]
    XCTAssertTrue(button.appears(timeout: 5), "the waiting view has no Start in Home Folder")

    settleForScreenshot()
    keepForReview(window, check: "terminal-waiting-view", name: "waiting")

    app.typeText("echo NOKEY\n")
    app.typeKey(.space, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    settleForScreenshot()

    XCTAssertTrue(waiting.exists, "a typed key started the shell")

    button.click()

    XCTAssertTrue(waitUntilGone(waiting, timeout: 10), "the button did not start the shell")

    let started = window.textViews["terminal"]
    XCTAssertTrue(
      waitFor(started, timeout: 40) { $0.contains("% ") }, "the new shell never showed a prompt")

    app.typeText("echo \"H:$(pwd -P):\"\n")
    XCTAssertTrue(
      waitFor(started, timeout: 20) { $0.contains("H:\(home):") },
      "the shell did not start in the home folder")
    XCTAssertFalse(((started.value as? String) ?? "").contains("NOKEY"), "a typed key ran")
  }

  /// Catches a terminal that starts a shell in home because its folder could not be checked, one
  /// that does not say why, and a Try Again that does not start the shell in the folder. Keeps a
  /// review screenshot in each appearance.
  func testAFolderThatCouldNotBeCheckedKeepsTheTabWaitingUntilTryAgain() throws {
    for appearance in ["light", "dark"] {
      let folder = try makeFolder()
      let release = folder.path + ".release"
      addTeardownBlock { try? FileManager.default.removeItem(atPath: release) }

      let app = launchApp(
        environment: ["UNITERM_TEST_UNCHECKED_DIRECTORY": folder.path],
        settings: ["appearance": appearance])
      let window = mainWindow(in: app)
      let terminal = waitForTerminal(in: app)

      enter(folder, in: app, window: window, terminal: terminal)

      app.typeKey("t", modifierFlags: .command)

      let waiting = window.groups["terminal-waiting-view"]
      XCTAssertTrue(waiting.appears(timeout: 10), "the new tab never showed it waits")

      let reason = window.staticTexts["terminal-waiting-folder-reason"]
      XCTAssertTrue(
        waitFor(reason, timeout: 5) { $0.contains("The drive is not answering.") },
        "the waiting view does not say why")

      let retry = window.buttons["terminal-waiting-retry-button"]
      XCTAssertTrue(retry.appears(timeout: 5), "the waiting view has no Try Again")
      XCTAssertTrue(window.buttons["terminal-waiting-home-button"].exists, "no way to home")

      settleForScreenshot()
      keepForReview(window, check: "terminal-unchecked-view", name: appearance)

      XCTAssertTrue(FileManager.default.createFile(atPath: release, contents: nil))
      retry.click()

      XCTAssertTrue(waitUntilGone(waiting, timeout: 10), "Try Again did not start the shell")

      let started = window.textViews["terminal"]
      XCTAssertTrue(
        waitFor(started, timeout: 40) { $0.contains("% ") }, "the new shell never showed a prompt")

      app.typeText("echo \"H:$(pwd -P):\"\n")
      XCTAssertTrue(
        waitFor(started, timeout: 20) { $0.contains("H:\(folder.path):") },
        "the shell did not start in the folder")

      app.terminate()
    }
  }

  /// Catches an open panel that waits on a folder that does not answer, or one that opens in it. The
  /// panel opens in the home folder, and the status bar names the folder that did not answer.
  func testTheOpenPanelFallsBackToHomeWhenItsFolderDoesNotAnswer() throws {
    let folder = try makeFolder()
    let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)

    let app = launchApp(environment: ["UNITERM_TEST_STALLED_DIRECTORY": folder.path])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    enter(folder, in: app, window: window, terminal: terminal)

    app.typeKey("o", modifierFlags: .command)

    let asked = answerOpenPanel(choosing: [])

    XCTAssertEqual(asked?.directory, home, "the panel did not open in the home folder")

    let status = window.staticTexts["status-message"]
    XCTAssertTrue(
      waitFor(status, timeout: 10) { $0.contains("did not answer") && $0.contains(folder.path) },
      "the status bar never named the folder that did not answer")
  }
}
