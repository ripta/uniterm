import XCTest

/// Drives the status bar region in the launched app. Each test proves a contract that only the
/// window server and real events can show.
///
/// Errors come from a debug hook in the app that posts one at launch. No test depends on a feature
/// that is expected to change.
@MainActor
final class StatusBarUITests: UnitermUITestCase {
  private static let errorText = "ui test error"

  /// Catches a top-docked bar under the traffic lights, or one that breaks dragging the window by
  /// its top edge.
  func testTopDockedBarClearsTheTrafficLightsAndTheWindowStillDrags() throws {
    try plantWindowWithRoomToDrag()
    let app = launchApp()
    let window = app.windows["main-window"]
    let terminal = waitForTerminal(in: app)
    let bar = window.groups["status-bar"]
    XCTAssertTrue(bar.appears(timeout: 10))
    XCTAssertGreaterThanOrEqual(
      bar.frame.minY, terminal.frame.maxY - 1, "the bar starts at the bottom")

    chooseStatusBarPosition("Top", in: app)
    XCTAssertTrue(
      waitForFrame(bar) { $0.maxY <= terminal.frame.minY + 1 },
      "the bar never moved above the terminal")

    let lights = [
      window.buttons[XCUIIdentifierCloseWindow],
      window.buttons[XCUIIdentifierMinimizeWindow],
      window.buttons[XCUIIdentifierFullScreenWindow],
    ]
    for light in lights {
      XCTAssertTrue(light.isHittable, "a traffic light is covered")
      XCTAssertFalse(bar.frame.intersects(light.frame), "the bar overlaps a traffic light")
      XCTAssertGreaterThanOrEqual(bar.frame.minY, light.frame.maxY - 1, "the bar is under a light")
    }

    dragByTopEdge(window)

    chooseStatusBarPosition("Bottom", in: app)
    XCTAssertTrue(
      waitForFrame(bar) { $0.minY >= terminal.frame.maxY - 1 },
      "the bar never moved back below the terminal")
  }

  /// Catches a bar that cannot expand into the history, or a history that hides level or source.
  func testClickingTheBarShowsTheHistoryWithLevelAndSource() {
    let app = launchApp(environment: ["UNITERM_DEBUG_POST_ERROR": Self.errorText])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    let message = window.staticTexts["status-message"]
    XCTAssertTrue(waitFor(message, timeout: 5) { $0.contains(Self.errorText) })

    let bar = window.groups["status-bar"]
    bar.click()

    let rows = window.staticTexts.matching(identifier: "history-row")
    XCTAssertTrue(rows.firstMatch.appears(timeout: 5), "the history never opened")
    XCTAssertGreaterThanOrEqual(rows.count, 1)
    XCTAssertEqual(
      rows.element(boundBy: 0).value as? String, "error  uniterm: \(Self.errorText)")

    bar.click()
    XCTAssertTrue(waitForGone(rows.firstMatch), "a second click left the history open")
  }

  /// Catches an unseen-error indicator that never shows, or one that stays after the history is
  /// opened with its menu key and shows the error's row.
  func testAnErrorRaisesTheIndicatorAndOpeningTheHistoryClearsIt() {
    let app = launchApp(environment: ["UNITERM_DEBUG_POST_ERROR": Self.errorText])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)

    let indicator = element("status-unseen-error", in: window)
    XCTAssertTrue(indicator.appears(timeout: 5), "no indicator after an error")

    app.typeKey("m", modifierFlags: [.command, .shift])

    let rows = window.staticTexts.matching(identifier: "history-row")
    XCTAssertTrue(rows.firstMatch.appears(timeout: 5))
    XCTAssertEqual(rows.firstMatch.value as? String, "error  uniterm: \(Self.errorText)")
    XCTAssertTrue(waitForGone(indicator), "opening the history left the indicator on")
  }

  /// Catches a dismiss key that does not reach uniterm from a focused terminal.
  func testTheDismissKeyClearsAnError() {
    let app = launchApp(environment: ["UNITERM_DEBUG_POST_ERROR": Self.errorText])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    let message = window.staticTexts["status-message"]
    XCTAssertTrue(waitFor(message, timeout: 5) { $0.contains(Self.errorText) })

    app.typeKey(.delete, modifierFlags: [.command, .option])

    XCTAssertTrue(waitForMessageToLeave(message), "the error stayed on the bar")
    XCTAssertTrue(waitForGone(element("status-dismiss", in: window)))
  }

  /// Catches a dismiss control that is missing from an error, or that does not dismiss.
  func testClickingTheDismissControlClearsAnError() {
    let app = launchApp(environment: ["UNITERM_DEBUG_POST_ERROR": Self.errorText])
    let window = app.windows["main-window"]
    _ = waitForTerminal(in: app)
    let message = window.staticTexts["status-message"]
    XCTAssertTrue(waitFor(message, timeout: 5) { $0.contains(Self.errorText) })

    let dismiss = element("status-dismiss", in: window)
    XCTAssertTrue(dismiss.appears(timeout: 5), "an error has no dismiss control")
    dismiss.click()

    XCTAssertTrue(waitForMessageToLeave(message), "the error stayed on the bar")
    XCTAssertFalse(window.groups["status-history"].exists)
  }

  /// Catches a terminal title that passes for the host on the real bar, or a right-to-left title
  /// that reorders the bar's line. A program sets each title and posts a note under it. A Hebrew
  /// title keeps its label, wrapped in an isolate, with the colon and the note after it. A title
  /// that draws `uniterm` at the label's left edge, and one spelled with Cyrillic look-alikes, both
  /// show as `Terminal`. So does a title with a dash between its Hebrew letter and the name, which
  /// still draws the name first. An Arabic title with a digit keeps its label. A screenshot of each
  /// bar and of the history goes to the review, since only a picture shows
  /// the order the line draws in.
  ///
  /// A title reaches the pane a moment after the program sets it, and nothing on screen says when.
  /// So each script posts its note every two seconds until the test stops it, and the test waits
  /// for the label it expects. A label that never comes fails the test.
  func testARightToLeftTitleKeepsItsPlaceAndALookAlikeTitleShowsAsTheKind() throws {
    let app = launchApp()
    let window = app.windows["main-window"]
    let message = window.staticTexts["status-message"]
    let bar = window.groups["status-bar"]

    _ = waitForTerminal(in: app)

    // The titles as octal bytes, since the shell's printf reads no Unicode escape. The note starts
    // with a word, since a terminal reads a note that starts with a digit as another command.
    let cases: [(name: String, title: String, label: String)] = [
      (
        "hebrew-title", #"\327\251\327\234\327\225\327\235"#,
        "\u{2068}\u{05E9}\u{05DC}\u{05D5}\u{05DD}\u{2069}"
      ),
      ("hebrew-then-name", #"\327\220 uniterm"#, "Terminal"),
      ("cyrillic-look-alike", #"un\321\226t\320\265rm"#, "Terminal"),
      ("hebrew-dash-name", #"\327\220 - uniterm"#, "Terminal"),
      (
        "arabic-with-digits", #"\330\264\331\204 5"#,
        "\u{2068}\u{0634}\u{0644} 5\u{2069}"
      ),
    ]

    for (index, item) in cases.enumerated() {
      let script = scratch + "-title-\(index).sh"
      let stop = scratch + "-title-\(index).stop"

      addTeardownBlock {
        for path in [script, stop] { try? FileManager.default.removeItem(atPath: path) }
      }

      try write(
        """
        printf '\\033]0;\(item.title)\\007'

        attempts=0
        while [ ! -e "\(stop)" ] && [ $attempts -lt 120 ]; do
          attempts=$((attempts + 1))
          printf '\\033]9;saved 5 files in case \(index)\\a'
          sleep 2
        done
        """, to: script)

      runInTerminal(script, in: app)

      let expected = "\(item.label): saved 5 files in case \(index)"

      var seen: [String] = []

      XCTAssertTrue(
        waitFor(message, timeout: 30) { value in
          if seen.last != value { seen.append(value) }

          return value.hasPrefix(expected)
        },
        "\(item.name): the bar showed \(seen.map { $0.unicodeScalars.map(\.value) })")

      keepForReview(bar, check: "status-bar-title-directions", name: item.name)

      // The next script's line waits in the terminal until this one ends.
      try write("", to: stop)
    }

    bar.click()

    let history = window.groups["status-history"]

    XCTAssertTrue(history.appears(timeout: 5), "the history never opened")
    keepForReview(history, check: "status-bar-title-directions", name: "history-rows")
  }

  // MARK: Helpers

  /// A segment's icon is exposed as a generic element, so the query ignores the element type.
  private func element(_ identifier: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)[identifier]
  }

  /// An empty label may report no value at all, so absence counts as gone.
  private func waitForMessageToLeave(_ message: XCUIElement) -> Bool {
    let deadline = Date().addingTimeInterval(5)

    while Date() < deadline {
      if !((message.value as? String) ?? "").contains(Self.errorText) { return true }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return false
  }

  private func waitForFrame(_ element: XCUIElement, _ condition: @escaping (CGRect) -> Bool)
    -> Bool
  {
    let deadline = Date().addingTimeInterval(10)

    while Date() < deadline {
      if element.exists, condition(element.frame) { return true }

      Thread.sleep(forTimeInterval: 0.25)
    }

    return false
  }

  private func waitForGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
    element.disappears(timeout: timeout)
  }
}
