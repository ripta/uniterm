import XCTest

/// A File Explorer pane in the launched app.
///
/// What only the real app shows: the launcher's File Explorer row, the pane taking the directory of
/// the shell it was split from, a shell split from it starting there, and a relaunch bringing the
/// folder back. The package tests prove the states of the folder and the read-scope rules.
@MainActor
final class FileExplorerUITests: UnitermUITestCase {
  private func makeFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-explorer-\(UUID().uuidString.prefix(8))", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  /// Catches an explorer the launcher cannot open, one that ignores the directory it was opened
  /// from, a terminal split from it that starts elsewhere, and a relaunch that loses its folder.
  func testAnExplorerFollowsTheShellGivesItsFolderOnAndKeepsItOverARelaunch() throws {
    let folder = try makeFolder()
    let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]
    let app = launchApp(arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)
    let directory = window.descendants(matching: .any).matching(identifier: "status-applet-0")
      .firstMatch

    app.typeText("cd '\(folder.path)'\n")
    XCTAssertTrue(
      waitFor(directory, timeout: 15) { $0 == folder.lastPathComponent },
      "the status bar never showed the folder. The terminal shows \(terminal.value ?? "nothing")")

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "Cmd-D showed no launcher")

    app.typeText("file")
    app.typeKey(.return, modifierFlags: [])

    let explorer = window.groups["pane-2"].descendants(matching: .any)["file-explorer-view"]
    XCTAssertTrue(explorer.appears(timeout: 10), "no File Explorer pane opened")
    XCTAssertTrue(
      waitFor(explorer, timeout: 10) { $0 == folder.path },
      "the explorer holds \(explorer.value ?? "nothing")")

    openPane(in: app, keys: "d", modifiers: .command)
    app.typeKey(.return, modifierFlags: [])

    let focused = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND value == 'focused'")
    ).firstMatch
    let beside = focused.textViews["terminal"]
    XCTAssertTrue(beside.appears(timeout: 20), "no terminal opened beside the explorer")
    XCTAssertTrue(
      waitFor(directory, timeout: 30) { $0 == folder.lastPathComponent },
      "the terminal beside the explorer did not start in its folder")

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(
      app.wait(for: .notRunning, timeout: 15),
      "the app did not quit. It shows \(window.sheets.count) sheets")

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    let restored = mainWindow(in: relaunched).descendants(matching: .any)["file-explorer-view"]

    XCTAssertTrue(restored.appears(timeout: 20), "the relaunch shows no File Explorer pane")
    XCTAssertTrue(
      waitFor(restored, timeout: 10) { $0 == folder.path },
      "the relaunch lost the folder. The pane holds \(restored.value ?? "nothing")")

    keepElementScreenshot(mainWindow(in: relaunched), named: "file-explorer-relaunched")
  }
}
