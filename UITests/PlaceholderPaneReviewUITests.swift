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

    // Every key string below is already in the shell's text before any key goes to a placeholder.
    // A runner's hostname, which the prompt shows, can hold one by chance, as `...574a3def3570`
    // once did. The checks must tell keys that arrived from text that was there.
    let typedKeys = "abcdefghijkl"

    app.typeText("echo \(typedKeys)\n")
    XCTAssertTrue(
      waitFor(shellTerminal, timeout: 10) { $0.components(separatedBy: typedKeys).count > 2 },
      "the shell never echoed \(typedKeys)")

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

    // Each check counts the keys in the shell's text before and after, so text that was there
    // first never reads as keys that arrived. Both texts go into each failure.
    let shellBefore = shellTerminal.value as? String ?? ""

    left.click()
    app.typeText("abc")
    Thread.sleep(forTimeInterval: 0.5)

    let shellAfter = shellTerminal.value as? String ?? ""
    XCTAssertEqual(
      occurrences(of: "abc", in: shellAfter), occurrences(of: "abc", in: shellBefore),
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
      XCTAssertEqual(
        occurrences(of: path.keys, in: shellAfter), occurrences(of: path.keys, in: shellBefore),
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

  /// Keeps a stand-in pane and a stand-in window in Light and Dark for a person to judge. It also
  /// catches a stand-in that does not say what it holds, a stand-in window that does not say that
  /// closing it discards it, and a launch that loses the readable pane beside the stand-in.
  ///
  /// The layout's first window holds a shell beside a node of a kind no uniterm knows. Its second
  /// window has no tree, so it opens as a stand-in window.
  func testStandInPaneAndWindowForReview() throws {
    let check = "uterm-071-m1-stand-in-look"
    let future = #"{"kind":"synthetic-future-node","id":2,"tabs":[{"n":12345678901234567890}]}"#
    let keptWindow = #"{"frame":{"x":300,"y":300,"width":500,"height":300},"highWaterMark":7}"#

    try plantLayout(
      """
      {"version":6,"windows":[{"frame":{"x":120,"y":120,"width":1000,"height":600},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":\(Self.shell)}},
      {"weight":0.5,"node":\(future)}]}},\(keptWindow)]}
      """)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let standIn = window.descendants(matching: .any)["stand-in-pane"]
    XCTAssertTrue(standIn.appears(timeout: 10), "the unknown node shows no stand-in pane")

    for text in [
      "This part of the layout could not be read",
      "Saved as a \u{201C}synthetic-future-node\u{201D} node",
    ] {
      let shown = window.staticTexts.matching(
        NSPredicate(format: "value == %@ OR label == %@", text, text))
      XCTAssertTrue(shown.firstMatch.exists, "the stand-in pane does not show '\(text)'")
    }

    let kept = app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'kept-window'"))
      .firstMatch
    XCTAssertTrue(kept.appears(timeout: 10), "the window with no tree opened no stand-in window")

    let warning = "Closing this window discards it. Nothing can reopen it."
    XCTAssertTrue(
      kept.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", warning, warning))
        .firstMatch.exists, "the stand-in window does not say that closing it discards it")
    XCTAssertTrue(kept.buttons["kept-window-close"].exists, "the stand-in window has no Close")

    // The stand-in window opens inside the main window's frame, so a click into one hides the
    // other. Each capture raises its own window first. The pane's window comes forward with a click
    // on the stand-in pane. The stand-in window comes forward through the Window menu, which lists
    // it, since a click aimed at it could land on the main window over it.
    func raiseKept() {
      app.menuBars.menuBarItems["Window"].click()
      app.menuBars.menuItems["Unread window"].click()
    }

    func capture(_ appearance: String) {
      standIn.click()
      settleForScreenshot()
      keepForReview(window, check: check, name: "\(appearance)-pane")

      raiseKept()
      settleForScreenshot()
      keepForReview(kept, check: check, name: "\(appearance)-window")
    }

    capture("light")

    chooseAppearance("Dark", in: app)
    capture("dark")

    chooseAppearance("Light", in: app)

    raiseKept()
    kept.buttons["kept-window-close"].click()
    XCTAssertTrue(waitUntilGone(kept, timeout: 10), "Close Window left the stand-in window open")
    XCTAssertTrue(window.exists, "closing the stand-in window closed the main window too")
    XCTAssertEqual(app.state, .runningForeground, "the app did not survive the close")
  }

  /// Keeps a shell whose saved control this build cannot read, with its badge's menu open, in Light
  /// and Dark for a person to judge. It also catches an unread control that shows no badge, or a
  /// badge that does not say what the pane holds.
  func testUnreadControlMarkerForReview() throws {
    let check = "uterm-071-m2-unread-control-look"

    try plantLayout(
      """
      {"version":6,"windows":[{"frame":{"x":120,"y":120,"width":900,"height":600},"highWaterMark":1,
      "focusedPane":1,"tree":{"kind":"pane","id":1,"control":{"access" : "synthetic-future-mode"},
      "applet":\(Self.shell)}}]}
      """)

    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    let badge = window.buttons["pane-control-1"]
    XCTAssertTrue(badge.appears(timeout: 10), "a pane holding an unread control shows no badge")
    XCTAssertEqual(badge.value as? String, "disconnected, holds unread control")

    let line = "Holds control this version of uniterm cannot read. It is kept as it was."

    func capture(_ appearance: String) {
      settleForScreenshot()
      keepForReview(window, check: check, name: "\(appearance)-badge")

      badge.click()

      let item = app.menuItems.matching(NSPredicate(format: "title == %@", line)).firstMatch
      XCTAssertTrue(item.appears(timeout: 5), "the badge's menu does not say what the pane holds")

      let menu = app.menus.containing(.menuItem, identifier: "pane-control-disconnect").firstMatch
      settleForScreenshot()
      keepForReview(menu, check: check, name: "\(appearance)-menu")

      app.typeKey(.escape, modifierFlags: [])
    }

    capture("light")

    chooseAppearance("Dark", in: app)
    capture("dark")

    chooseAppearance("Light", in: app)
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

  private func occurrences(of keys: String, in text: String) -> Int {
    text.components(separatedBy: keys).count - 1
  }
}
