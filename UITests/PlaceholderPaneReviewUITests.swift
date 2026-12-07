import XCTest

/// The placeholder that stands in for a saved pane uniterm cannot restore, as a person sees it.
///
/// The planted layout holds three panes side by side: a terminal saved by a newer uniterm, a pane
/// of a type no uniterm knows, and a shell. `LayoutUITests` and `LayoutPersistenceTests` prove
/// that the placeholders appear and that their saved bytes survive a quit. This keeps the look.
@MainActor
final class PlaceholderPaneReviewUITests: UnitermUITestCase {
  private static let check = "uterm-001-m8-placeholder-pane-look"

  private static let shell =
    #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
  private static let newer =
    #"{ "version" :  999 ,  "type" : "terminal" , "payload" : {"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0} }"#
  private static let unknown =
    #"{"payload":  {"note": "synthetic placeholder pane"},  "type":"synthetic-future-applet",   "version": 1}"#

  /// Keeps both placeholders beside a shell in Light and Dark, wide and at the window's minimum
  /// width, for a person to judge. It also catches a placeholder that does not say why the pane
  /// could not be restored or what it was saved as, and one that passes typed keys to another
  /// pane once it holds focus. Last, it catches a Close Pane button that leaves the pane open, and
  /// a close that loses the saved pane, which Cmd-Shift-T must bring back as a placeholder.
  func testPlaceholdersBesideAShellForReview() throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":120,"y":120,"width":1200,"height":640},"highWaterMark":4,
      "focusedPane":3,"tree":{"kind":"split","id":4,"axis":"row","children":[
      {"weight":0.3333,"node":{"kind":"pane","id":1,"applet":\(Self.newer)}},
      {"weight":0.3333,"node":{"kind":"pane","id":2,"applet":\(Self.unknown)}},
      {"weight":0.3334,"node":{"kind":"pane","id":3,"applet":\(Self.shell)}}]}}]}
      """)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    let shellTerminal = waitForTerminal(in: app)

    let left = window.groups["pane-1"]
    let middle = window.groups["pane-2"]

    assertPlaceholder(
      in: left, reason: "It was saved by a newer version of uniterm. It is kept as it was.",
      type: "terminal")
    assertPlaceholder(
      in: middle,
      reason: "This version of uniterm does not know how to open it. It is kept as it was.",
      type: "synthetic-future-applet")

    settleForScreenshot()
    keepForReview(window, check: Self.check, name: "light-wide")

    // The shell's text before the keys goes into each failure. A CI run once found "abc" in the
    // shell while every key went to the placeholder, so the text may have held it all along.
    let shellBefore = shellTerminal.value as? String ?? ""

    left.click()
    app.typeText("abc")
    Thread.sleep(forTimeInterval: 0.5)

    let shellAfter = shellTerminal.value as? String ?? ""
    XCTAssertFalse(
      shellAfter.contains("abc"),
      "keys typed into the placeholder reached the shell. Before: \(shellBefore.debugDescription). "
        + "After: \(shellAfter.debugDescription)")
    XCTAssertEqual(left.value as? String, "focused", "a click at the pane's edge left it unfocused")
    keepForReview(window, check: Self.check, name: "light-placeholder-focused")

    let headingText = "This pane could not be restored"
    let paths: [(name: String, keys: String, click: () -> Void)] = [
      (
        "center", "def",
        { left.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click() }
      ),
      ("heading", "ghi", { left.staticTexts[headingText].firstMatch.click() }),
      (
        "blank space", "jkl",
        { left.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).click() }
      ),
    ]

    for path in paths {
      shellTerminal.click()
      XCTAssertEqual(middle.value as? String, "unfocused")

      let shellBefore = shellTerminal.value as? String ?? ""

      path.click()
      app.typeText(path.keys)
      Thread.sleep(forTimeInterval: 0.5)

      let shellAfter = shellTerminal.value as? String ?? ""
      XCTAssertFalse(
        shellAfter.contains(path.keys),
        "keys typed after a click on the placeholder's \(path.name) reached the shell. Before: "
          + "\(shellBefore.debugDescription). After: \(shellAfter.debugDescription)")
      XCTAssertEqual(
        left.value as? String, "focused",
        "a click on the placeholder's \(path.name) left it unfocused")
    }

    chooseAppearance("Dark", in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.check, name: "dark-wide")

    resize(window, toWidth: 0)
    XCTAssertEqual(
      window.frame.width, 3 * 200 + 2 * 5, accuracy: 2, "the window did not reach its minimum")

    settleForScreenshot()
    keepForReview(window, check: Self.check, name: "dark-narrow")

    chooseAppearance("Light", in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.check, name: "light-narrow")

    // At the minimum width a reopen is refused when the panes' weights are uneven, as the planted
    // ones are. The window gets its room back first.
    resize(window, toWidth: 1200)

    middle.buttons["placeholder-close"].click()
    XCTAssertTrue(waitUntilGone(middle, timeout: 15), "Close Pane left the placeholder open")
    XCTAssertTrue(left.exists, "Close Pane on one placeholder closed the other too")

    app.typeKey("t", modifierFlags: [.command, .shift])

    let panes = window.groups.matching(NSPredicate(format: "identifier MATCHES 'pane-[0-9]+'"))
    let savedAs = window.staticTexts.matching(
      NSPredicate(format: "value == %@", "Saved as \u{201C}synthetic-future-applet\u{201D}"))

    XCTAssertTrue(
      pollUntil(timeout: 15) { savedAs.count == 1 },
      "Cmd-Shift-T never reopened the closed placeholder. The window holds "
        + "\(panes.allElementsBoundByIndex.map(\.identifier)). \(focusReport(app))")
    XCTAssertEqual(panes.count, 3)
  }

  /// The pane holds a placeholder with its heading, its reason, and the type it was saved as.
  private func assertPlaceholder(in pane: XCUIElement, reason: String, type: String) {
    let placeholder = pane.descendants(matching: .any)["placeholder-pane"]

    XCTAssertTrue(placeholder.appears(timeout: 10), "\(pane) shows no placeholder")

    for text in ["This pane could not be restored", reason, "Saved as \u{201C}\(type)\u{201D}"] {
      let shown = pane.staticTexts.matching(
        NSPredicate(format: "value == %@ OR label == %@", text, text))
      XCTAssertTrue(shown.firstMatch.exists, "\(pane) does not show '\(text)'")
    }

    XCTAssertTrue(pane.buttons["placeholder-close"].exists, "\(pane) has no Close Pane button")
  }
}
