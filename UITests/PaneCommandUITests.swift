import XCTest

/// Runs bare `uniterm` from a terminal pane of the launched app, as a user would, with no install
/// step and no `--socket`.
///
/// The tests cannot start the command themselves, since the UI test runner is sandboxed. They write
/// a small shell script into the scratch folder, type its path into the terminal, and read the
/// files it writes. The script runs under the terminal's own shell, so it sees the `PATH` and the
/// `UNITERM_SOCKET` that the pane was given.
///
/// What only the real app shows is the pane command folder inside the built bundle, and a pane
/// whose address was decided before it launched. The package tests replace both with stand-ins.
@MainActor
final class PaneCommandUITests: UnitermUITestCase {
  private let prompt = "PROMPT='%% '\nRPROMPT=''\n"

  /// Catches a tab that cannot run `uniterm` because its startup file set `PATH` outright. Only
  /// the shell integration, which appends the pane command folder after the startup files, keeps
  /// the command found. The script asks the shell which `uniterm` it finds, and runs it for its
  /// usage text, which needs no app.
  func testAZshTabWhoseStartupFileSetsPathOutrightRunsTheAppsOwnCommand() throws {
    try write(prompt + "export PATH=/usr/bin:/bin\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()

    _ = waitForTerminal(in: app)

    let shell = scratch + "-found.sh"
    let found = scratch + "-found.out"
    let usage = scratch + "-found.usage"
    let status = scratch + "-found.status"

    try write(
      """
      command -v uniterm > "\(found)"
      uniterm run --help > "\(usage)" 2>&1
      echo "exit=$?" > "\(status)"
      """, to: shell)

    defer {
      for path in [shell, found, usage, status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the command")
    let located = (try? String(contentsOfFile: found, encoding: .utf8)) ?? ""
    let text = (try? String(contentsOfFile: usage, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", text)
    XCTAssertTrue(
      located.hasSuffix("/uniterm.app/Contents/Resources/ghostty-bin/uniterm\n"),
      "the shell found '\(located)', not the pane command folder's link")
    XCTAssertTrue(text.contains("usage: uniterm run"), text)
  }

  /// Catches a bare `uniterm run` that reaches no app, or another running uniterm instead of the
  /// test's own. The pane's `UNITERM_SOCKET` must name this app's well-known socket, which sits in
  /// the test's own folder. The script posts a status message with no `--socket`, and the status
  /// bar of this app's window shows it. The shell never retries, since the address is bound before
  /// any pane launches.
  func testABareRunReachesTheAppItRunsIn() throws {
    let app = launchApp()
    let window = app.windows["main-window"]

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let fixture = scratch + "-bare.janet"
    let shell = scratch + "-bare.sh"
    let output = scratch + "-bare.out"
    let errors = scratch + "-bare.err"
    let address = scratch + "-bare.address"
    let status = scratch + "-bare.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Bare Run"}
        {:kind :pane-control})

      (import uniterm)

      (uniterm/post-status :info "status from a bare command")
      (print "windows " (length (uniterm/list-windows)))
      """, to: fixture)

    try write(
      """
      echo "$UNITERM_SOCKET" > "\(address)"
      uniterm run "\(fixture)" > "\(output)" 2> "\(errors)"
      echo "exit=$?" > "\(status)"
      """, to: shell)

    defer {
      for path in [fixture, shell, output, errors, address, status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the command")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)
    XCTAssertEqual(try String(contentsOfFile: address, encoding: .utf8), testSocket + "\n")
    XCTAssertEqual(try String(contentsOfFile: output, encoding: .utf8), "windows 1\n")

    let message = window.staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("status from a bare command") },
      "this app's status bar never showed the script's message")
  }
}
