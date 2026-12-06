import AppKit
import XCTest

/// The expanded message history in the real app, with rows from two terminal panes and from a
/// script.
///
/// A pane row comes from the terminal's own desktop notification, OSC 9, which the terminal posts
/// as one info row. libghostty bounds each terminal's notifications to a burst and a refill, so
/// the shell waits 1.5 seconds between them. A script row comes from a Janet file that the bundled
/// command runs from the second pane, with remote control on so the run is bound to that pane. Its
/// declaration asks for no power, so it runs without a review. The transport names a declared
/// file's run, so the history names its source by the file's ID and the terminal session that ran
/// it, as `<file>.janet (declared file), Terminal session in Pane N (source M)`. The runs in one
/// tab share one M, and the declared display name never shows.
///
/// The table builds only the rows in view, about nine. Every row a test reads is among the
/// newest few, or is reached through the pane filter.
///
/// The package tests drive the panel's logic: retention, the loss summary, the filter, Focus
/// Pane, and the key loop's views. These prove that real clicks and keys reach them, that the
/// keyboard lands where the user expects, and keep the panel's look for a person.
@MainActor
final class MessageHistoryUITests: UnitermUITestCase {
  private static let filterCheck = "uterm-017-m2-history-filter-focus-pane"
  private static let lossCheck = "uterm-017-m2-history-loss-strip"
  private static let labelsCheck = "uterm-047-m1-script-labels-in-history"
  private static let noticeCheck = "uterm-047-m2-limit-notice-look"

  /// The source of the poster script's rows, as a pattern. The label is what the transport
  /// established: the file's ID with its mark, then the session and its pane.
  private static let poster =
    #"[^:]+\.janet \(declared file\), Terminal session in Pane \d+ \(source \d+\)"#

  /// 198 characters, under the terminal's 200-character limit for a notification, so `end`
  /// survives.
  private static let longText =
    "long " + String(repeating: "word ", count: 38) + "end"

  // MARK: Filter and Focus Pane

  /// Catches rows out of order or missing their level and source, a Focus Pane control on a
  /// script row or missing from a pane row, a filter menu that lists a script or misses a pane, a
  /// filter that keeps other sources' rows, a filter menu that takes the keyboard, a long row cut
  /// short in its accessible text, a Focus Pane click that does not move the keyboard or that
  /// closes the history, and a closed pane's control that still acts.
  ///
  /// It keeps the expanded history in Light and Dark for a person to judge.
  func testTheFilterMenuAndFocusPaneWorkOnRealRows() throws {
    let app = launchApp(settings: ["appearance": "light"])
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    try postNotes("pane one note", count: 2, in: app)

    try openRemoteControlledPane(in: app)
    try postNotes("pane two note", count: 2, in: app)
    try post(.warning, count: 1, in: app)
    try post(.error, count: 1, in: app)
    try postNotes(Self.longText, count: 1, numbered: false, in: app)

    clickTerminal(1, in: window)
    openHistory(in: app)

    settleForScreenshot()
    keepForReview(window, check: Self.filterCheck, name: "light-history")
    keepForReview(window, check: Self.labelsCheck, name: "light-history")
    chooseAppearance("Dark", in: app)
    reopenHistoryIfClosed(in: app)
    settleForScreenshot()
    keepForReview(window, check: Self.filterCheck, name: "dark-history")
    keepForReview(window, check: Self.labelsCheck, name: "dark-history")
    chooseAppearance("Light", in: app)
    reopenHistoryIfClosed(in: app)

    let lines = shownLines(in: window)
    assertOrder(
      [
        #"^info  .+ \(pane 2\): \#(Self.longText)$"#,
        #"^error  \#(Self.poster): test post error 1 of 1$"#,
        #"^warning  \#(Self.poster): test post warning 1 of 1$"#,
        #"^info  .+ \(pane 2\): pane two note 2$"#,
        #"^info  .+ \(pane 2\): pane two note 1$"#,
        #"^info  .+ \(pane 1\): pane one note 2$"#,
      ], in: lines)

    for row in shownRows(in: window) {
      let fromPane = row.text.range(of: #"\(pane \d+\): "#, options: .regularExpression) != nil
      XCTAssertEqual(
        row.element.buttons["history-focus-pane"].exists, fromPane,
        "the row '\(row.text)' has the wrong Focus Pane control")
    }

    clickTerminal(1, in: window)

    let titles = filterTitles(in: window, of: app)
    XCTAssertEqual(titles.count, 3, "the filter lists \(titles)")
    XCTAssertEqual(titles.first, "All")
    XCTAssertTrue(titles.contains { $0.hasSuffix("(pane 1)") }, "no pane 1 entry in \(titles)")
    XCTAssertTrue(titles.contains { $0.hasSuffix("(pane 2)") }, "no pane 2 entry in \(titles)")
    XCTAssertFalse(titles.contains { $0.contains("script") }, "the filter lists a script")

    chooseFilter(endingWith: "(pane 2)", in: window)

    let filtered = shownLines(in: window)
    XCTAssertFalse(filtered.isEmpty, "the pane 2 filter shows nothing")
    for line in filtered {
      XCTAssertTrue(line.contains("(pane 2): "), "the pane 2 filter shows '\(line)'")
    }

    app.typeText("xyz")
    XCTAssertTrue(
      waitFor(terminal(1, in: window), timeout: 5) { $0.contains("xyz") },
      "the filter menu took the keyboard. \(focusReport(app))")

    chooseFilter(endingWith: "All", in: window)
    XCTAssertTrue(
      shownLines(in: window).contains { $0.hasSuffix(": " + Self.longText) },
      "the long row lost its full text")

    let paneTwo = try XCTUnwrap(
      shownRows(in: window).first { $0.text.hasSuffix("pane two note 2") },
      "no pane two row to focus")
    paneTwo.element.buttons["history-focus-pane"].click()

    app.typeText("abc")
    XCTAssertTrue(
      waitFor(terminal(2, in: window), timeout: 5) { $0.contains("abc") },
      "Focus Pane did not give pane 2 the keyboard. \(focusReport(app))")
    XCTAssertTrue(window.groups["status-history"].exists, "Focus Pane closed the history")

    app.typeKey("w", modifierFlags: .command)

    if window.sheets.firstMatch.appears(timeout: 2) {
      app.typeKey(.return, modifierFlags: [])
    }

    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15), "pane 2 never closed")

    let closedRow = try XCTUnwrap(
      shownRows(in: window).first { $0.text.hasSuffix("pane two note 2") },
      "the closed pane's rows left the history")
    let control = closedRow.element.buttons["history-focus-pane"]

    let closedTitles = filterTitles(in: window, of: app)
    XCTAssertTrue(
      closedTitles.contains { $0.hasSuffix("(pane 2), closed") },
      "the filter does not mark pane 2 closed: \(closedTitles)")
    XCTAssertFalse(control.isEnabled, "a closed pane's Focus Pane control is enabled")
    XCTAssertEqual(control.label, "Pane 2 is closed")

    control.click()

    XCTAssertEqual(
      window.groups.matching(NSPredicate(format: "identifier BEGINSWITH 'pane-'")).count, 1,
      "Focus Pane on a closed pane opened a pane")
  }

  // MARK: Keyboard

  /// Catches a Focus Message History command that does not put the cursor on the newest row,
  /// Return on a script row that moves anything, arrows that do not move the cursor, Escape that
  /// does not give the pane its keyboard back or that closes the history, and Return on a pane row
  /// that does not focus that pane.
  func testFocusMessageHistoryDrivesARowCursorWithRealKeys() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    try postNotes("pane one note", count: 2, in: app)

    try openRemoteControlledPane(in: app)
    try postNotes("pane two note", count: 2, in: app)
    try post(.warning, count: 2, in: app)

    clickTerminal(1, in: window)
    focusMessageHistory(in: app)

    let lines = shownLines(in: window)
    assertOrder(
      [
        #"^warning  \#(Self.poster): test post warning 2 of 2$"#,
        #"^warning  \#(Self.poster): test post warning 1 of 2$"#,
        #"^info  .+ \(pane 2\): pane two note 2$"#,
      ], in: lines)

    XCTAssertGreaterThan(lines.count, 2)
    XCTAssertNotNil(
      lines[2].range(of: #"\(pane 2\): pane two note 2$"#, options: .regularExpression),
      "the third row is '\(lines[2])', not pane two's newest note")
    XCTAssertEqual(cursorLine(in: window), lines[0], "the cursor did not start on the newest row")
    XCTAssertTrue(hasFocus(table(in: window)), "the history did not take the keyboard")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertEqual(cursorLine(in: window), lines[0], "Return on a script row moved the cursor")
    XCTAssertTrue(hasFocus(table(in: window)), "Return on a script row left the history")

    for _ in 0..<3 { app.typeKey(.downArrow, modifierFlags: []) }
    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertEqual(cursorLine(in: window), lines[2], "the arrows moved the cursor wrong")

    app.typeKey(.escape, modifierFlags: [])
    app.typeText("one")
    XCTAssertTrue(
      waitFor(terminal(1, in: window), timeout: 5) { $0.contains("one") },
      "Escape did not give pane 1 the keyboard. \(focusReport(app))")
    XCTAssertTrue(window.groups["status-history"].exists, "Escape closed the history")
    XCTAssertNil(cursorLine(in: window), "Escape left the cursor showing")

    focusMessageHistory(in: app)
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.downArrow, modifierFlags: [])
    XCTAssertEqual(cursorLine(in: window), lines[2])

    app.typeKey(.return, modifierFlags: [])
    app.typeText("two")
    XCTAssertTrue(
      waitFor(terminal(2, in: window), timeout: 5) { $0.contains("two") },
      "Return on a pane row did not give that pane the keyboard. \(focusReport(app))")
    XCTAssertTrue(window.groups["status-history"].exists, "Return closed the history")
    XCTAssertNil(cursorLine(in: window), "Return left the cursor showing")
  }

  /// Catches a Tab loop that skips the filter menu or the loss strip's Acknowledge, Space that
  /// does not press Acknowledge, a dimmed Acknowledge that Tab still stops on, and Escape that
  /// does not give the pane its keyboard back. 110 errors posted while the history is closed drop
  /// 10, which stay unseen, so Acknowledge starts enabled.
  ///
  /// Tab reaches a menu or a button only with the system's Keyboard navigation setting on. A test
  /// may not change that setting, and a launch argument does not change it for one app, so the
  /// test skips when it is off.
  func testTabLoopsThroughTheFilterAndAcknowledge() throws {
    guard NSApplication.shared.isFullKeyboardAccessEnabled else {
      throw XCTSkip("Keyboard navigation is off in System Settings, so Tab skips menus and buttons")
    }

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)
    try post(.error, count: 110, in: app)

    focusMessageHistory(in: app)

    let filter = window.popUpButtons["history-filter"]
    let acknowledge = window.buttons["history-loss-acknowledge"]
    let loss = window.staticTexts["history-loss"]

    XCTAssertTrue(hasFocus(table(in: window)), "the history did not take the keyboard")
    XCTAssertEqual(
      loss.value as? String,
      "The history dropped 10 errors to stay within its limits. It held 10 unseen errors.")
    XCTAssertTrue(acknowledge.isEnabled, "Acknowledge starts dimmed")

    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(waitForFocus(filter), "the first Tab missed the filter. \(focusReport(app))")
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(waitForFocus(acknowledge), "the second Tab missed Acknowledge")
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(waitForFocus(table(in: window)), "the third Tab did not return to the list")

    app.typeKey(.tab, modifierFlags: [])
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(waitForFocus(acknowledge))
    app.typeKey(.space, modifierFlags: [])

    XCTAssertTrue(
      waitFor(loss, timeout: 5) {
        $0 == "The history dropped 10 errors to stay within its limits."
      }, "Space did not acknowledge the loss")
    XCTAssertFalse(acknowledge.isEnabled, "Acknowledge stayed enabled")

    // Acknowledge dims while it holds the keyboard, so where the next Tab starts is AppKit's
    // choice. The guide tabs until the list has the cursor again. The keyboard must stay in the
    // history on the way, since only Escape gives it back.
    for _ in 0..<3 where !hasFocus(table(in: window)) {
      app.typeKey(.tab, modifierFlags: [])
      XCTAssertTrue(
        waitForFocus(table(in: window)) || hasFocus(filter),
        "Tab from the dimmed Acknowledge left the history. \(focusReport(app))")
    }

    XCTAssertTrue(
      waitForFocus(table(in: window)), "Tab never came back to the list. \(focusReport(app))")
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(waitForFocus(filter), "Tab from the list missed the filter")
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(
      waitForFocus(table(in: window)), "Tab stopped on the dimmed Acknowledge instead of the list")

    app.typeKey(.escape, modifierFlags: [])
    app.typeText("three")
    XCTAssertTrue(
      waitFor(terminal(1, in: window), timeout: 5) { $0.contains("three") },
      "Escape did not give the pane its keyboard back. \(focusReport(app))")
  }

  // MARK: Loss strip

  /// Catches a loss strip with the wrong count after an info flood, an info flood that evicts
  /// another pane's rows, and an Acknowledge that is enabled with nothing unseen. The expected
  /// count comes from the retention rule: 400 rows that are not errors, with the oldest rows of
  /// the most represented source dropped first.
  ///
  /// It keeps the strip after the flood, in Light, for a person to judge.
  /// `testTheLossStripCountsWhatAnInfoFloodDroppedInDark` does the same in Dark. Each appearance
  /// and each flood is its own launch. Switching the appearance in Settings cost about 13 seconds
  /// a time.
  ///
  /// With 500 rows in the history each accessibility query walks them all. That took about 1.4 s
  /// a query on an idle Mac and about 5 s on CI, so both floods in one test ran past the
  /// 120-second ceiling there. After a flood the test reads the strip, its button, and the newest
  /// row from one snapshot, and rows only through single queries.
  func testTheLossStripCountsWhatAnInfoFloodDropped() throws {
    try checkInfoFlood(appearance: "light")
  }

  /// As `testTheLossStripCountsWhatAnInfoFloodDropped`, in Dark.
  func testTheLossStripCountsWhatAnInfoFloodDroppedInDark() throws {
    try checkInfoFlood(appearance: "dark")
  }

  /// Catches a loss strip with the wrong counts after an info flood and then an error flood, an
  /// Acknowledge dimmed with dropped unseen errors, a newest row that is not the last error, and an
  /// Acknowledge that does not clear the unseen sentence. The expected counts come from the
  /// retention rule: 400 rows that are not errors and 100 errors.
  ///
  /// It keeps the strip after the error flood, in Light, for a person to judge.
  /// `testTheLossStripCountsWhatAnErrorFloodDroppedInDark` does the same in Dark. The info flood
  /// runs with the history closed, so it costs no slow queries here.
  func testTheLossStripCountsWhatAnErrorFloodDropped() throws {
    try checkErrorFlood(appearance: "light")
  }

  /// As `testTheLossStripCountsWhatAnErrorFloodDropped`, in Dark.
  func testTheLossStripCountsWhatAnErrorFloodDroppedInDark() throws {
    try checkErrorFlood(appearance: "dark")
  }

  // MARK: Limits

  /// Catches a looping script that brings no limit notice or more than one, a notice that does not
  /// name the script or that the script's own label carries, a held line that never gets its turn
  /// back, and a limited stretch that ends without its count.
  ///
  /// It keeps the notice on the bar, the held line on the bar, and the history, in Light, for a
  /// person to judge. `testALoopingScriptBringsOneLimitNoticeAndItsHeldLineForReviewInDark` does
  /// the same in Dark.
  ///
  /// The stretch ends here because the pane closes. Left alone it ends once every turn is back,
  /// over a minute after the script's last turn, which this test does not wait for. The table
  /// builds only the rows in view, so the test counts the notice among those.
  func testALoopingScriptBringsOneLimitNoticeAndItsHeldLineForReview() throws {
    try checkLimitNotice(appearance: "light")
  }

  /// As `testALoopingScriptBringsOneLimitNoticeAndItsHeldLineForReview`, in Dark.
  func testALoopingScriptBringsOneLimitNoticeAndItsHeldLineForReviewInDark() throws {
    try checkLimitNotice(appearance: "dark")
  }

  private func checkLimitNotice(appearance: String) throws {
    executionTimeAllowance = 120

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    let message = window.staticTexts["status-message"]

    _ = waitForTerminal(in: app)
    try openRemoteControlledPane(in: app)

    // A source has six bar turns, and a line dwells 1.5 seconds. So the seventh turn is the first
    // one refused, about 9 seconds in. Twelve lines keep the loop posting past the first refill at
    // 10 seconds, and leave the notice's row among the rows the history builds.
    let lines = 12
    let status = try startLoop(lines: lines, in: app)

    let notice = "is posting faster than the bar can show"
    let noticeOnBar =
      #"^uniterm: \#(Self.poster) is posting faster than the bar can show\. "#
      + #"Its newest post shows as its turns come back, and the history keeps every post\.$"#

    XCTAssertTrue(
      waitFor(message, timeout: 30) { $0.contains(notice) },
      "no limit notice reached the bar, which shows '\(message.value as? String ?? "")'")

    // The held line takes the bar from the notice after one dwell of 1.5 seconds. So the capture
    // comes straight after the wait, and the bar is read again after it.
    keepForReview(window, check: Self.noticeCheck, name: "\(appearance)-notice-on-bar")

    let captured = message.value as? String ?? ""
    XCTAssertNotNil(
      captured.range(of: noticeOnBar, options: .regularExpression),
      "the bar showed '\(captured)' right after the capture, so the picture may not hold the "
        + "notice")

    XCTAssertTrue(
      waitFor(message, timeout: 30) { !$0.hasPrefix("uniterm: ") && $0.contains(": tick ") },
      "the script's held line never took the bar, which shows '\(message.value as? String ?? "")'")
    settleForScreenshot()
    keepForReview(window, check: Self.noticeCheck, name: "\(appearance)-held-line-on-bar")

    let result = try XCTUnwrap(waitForFile(status), "the loop never ended")
    let errors = (try? String(contentsOfFile: status + ".err", encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", "the loop failed: \(errors)")

    app.typeKey("w", modifierFlags: .command)

    if window.sheets.firstMatch.appears(timeout: 2) {
      app.typeKey(.return, modifierFlags: [])
    }

    XCTAssertTrue(waitUntilGone(window.groups["pane-2"], timeout: 15), "pane 2 never closed")

    openHistory(in: app)

    let held = rows(
      containing: "held back and never got a turn on the bar. The history keeps them.", in: window)

    XCTAssertTrue(held.firstMatch.appears(timeout: 10), "the stretch ended without its count")

    let script = #".+\.janet \(declared file\), Terminal session in Pane 2[^:]*"#

    assertOrder(
      [
        #"^info  \#(script): \d+ (post was|posts were) held back and never got a turn on the "#
          + #"bar\. The history keeps them\.$"#,
        #"^info  \#(script): tick \#(lines) of \#(lines)$"#,
        #"^info  uniterm: \#(script) is posting faster than the bar can show\. "#,
      ], in: shownLines(in: window))
    XCTAssertEqual(held.count, 1, "the stretch has more than one count row")
    XCTAssertEqual(
      rows(containing: notice, in: window).count, 1, "the loop brought more than one notice")

    settleForScreenshot()
    keepForReview(window, check: Self.noticeCheck, name: "\(appearance)-history")
  }

  /// Catches a terminal's flood that keeps another terminal's note off the bar or out of the
  /// history, a flood that is never counted, and a count that does not add up. Pane 1 sends 200
  /// notifications with no pause, and pane 2 sends one as soon as the flood is written. The bar
  /// ends on pane 2's note. The history holds it, and holds one row for what pane 1's terminal
  /// dropped. The rows that got through and the dropped count come to 200.
  ///
  /// The flood is over in milliseconds, so the test cannot prove that pane 2's note arrives while
  /// pane 1 still writes. It proves that the note arrives while pane 1's lines hold the bar.
  func testAFloodingTerminalLeavesAnotherTerminalsNoteOnTheBarAndCountsItsDrops() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let flood = 200

    let go = scratch + "-storm.go"
    let flooded = scratch + "-storm.done"
    let storm = scratch + "-storm.sh"
    let beside = scratch + "-beside.sh"
    let status = scratch + "-beside.status"

    try write(
      """
      attempts=0
      while [ ! -e "\(go)" ] && [ $attempts -lt 600 ]; do
        attempts=$((attempts + 1))
        sleep 0.1
      done

      i=1
      while [ $i -le \(flood) ]; do
        printf '\\033]9;burst %d\\a' $i
        i=$((i + 1))
      done
      echo done > "\(flooded)"
      """, to: storm)

    try write(
      """
      touch "\(go)"

      attempts=0
      while [ ! -e "\(flooded)" ] && [ $attempts -lt 600 ]; do
        attempts=$((attempts + 1))
        sleep 0.1
      done

      printf '\\033]9;beside note\\a'
      echo done > "\(status)"
      """, to: beside)

    addTeardownBlock {
      for path in [go, flooded, storm, beside, status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    _ = waitForTerminal(in: app)
    runInTerminal(storm, in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(
      waitFor(terminal(2, in: window), timeout: 40) { $0.contains("% ") },
      "pane 2's shell never showed a prompt")
    runInTerminal(beside, in: app)

    XCTAssertNotNil(waitForFile(flooded), "pane 1 never sent its flood")
    XCTAssertNotNil(waitForFile(status), "pane 2 never sent its note")

    let message = window.staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 15) { $0.hasSuffix(": beside note") },
      "pane 2's note never took the bar, which shows '\(message.value as? String ?? "")'")

    openHistory(in: app)
    chooseFilter(endingWith: "(pane 2)", in: window)

    let note = rows(containing: "beside note", in: window)

    XCTAssertEqual(note.count, 1, "the history holds \(note.count) rows of pane 2's note")
    XCTAssertNotNil(
      (note.firstMatch.value as? String ?? "").range(
        of: #"^info  .+ \(pane 2\): beside note$"#, options: .regularExpression),
      "pane 2's row reads '\(note.firstMatch.value as? String ?? "")'")

    chooseFilter(endingWith: "(pane 1)", in: window)

    // The terminal reports its count once it has dropped nothing for a second.
    let dropped = rows(containing: "dropped to stay within the terminal's bound.", in: window)

    XCTAssertTrue(dropped.firstMatch.appears(timeout: 10), "pane 1's drops were never counted")
    XCTAssertEqual(dropped.count, 1, "pane 1's drops were counted more than once")

    let text = dropped.firstMatch.value as? String ?? ""
    let count = firstMatch(
      #"^info  .+ \(pane 1\): (\d+) notifications from (?:a terminal tab|the terminal tab ‘.*’) "#
        + #"were dropped to stay within the terminal's bound\.$"#, in: text)
    let passed = rows(containing: "): burst ", in: window).count

    XCTAssertNotNil(count, "pane 1's count row reads '\(text)'")
    XCTAssertGreaterThan(passed, 0, "none of pane 1's notifications reached the history")
    XCTAssertEqual(
      passed + (count.flatMap { Int($0) } ?? 0), flood,
      "\(passed) rows and the count in '\(text)' do not come to \(flood)")
  }

  /// How long one existence query of `element` takes, in seconds, to two decimals.
  private func timeQuery(_ element: XCUIElement) -> String {
    let started = Date()
    _ = element.exists

    return String(format: "%.2f", Date().timeIntervalSince(started))
  }

  /// Launches with notes from two panes and pane 2 under remote control, with the history closed
  /// and pane 2 focused. Returns how many rows that are not errors the history held.
  private func launchWithNotes(appearance: String) throws -> (app: XCUIApplication, others: Int) {
    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    try postNotes("pane one note", count: 2, in: app)

    try openRemoteControlledPane(in: app)
    try postNotes("pane two note", count: 2, in: app)

    openHistory(in: app)

    let before = shownLines(in: window)
    XCTAssertLessThan(before.count, 8, "too many rows to count in view: \(before)")
    XCTAssertFalse(
      window.staticTexts["history-loss"].exists, "a loss strip shows before anything was dropped")

    toggleHistory(in: app)
    clickTerminal(2, in: window)

    return (app, before.filter { !$0.hasPrefix("error  ") }.count)
  }

  private func checkInfoFlood(appearance: String) throws {
    executionTimeAllowance = 120

    let (app, others) = try launchWithNotes(appearance: appearance)
    let window = mainWindow(in: app)
    let loss = window.staticTexts["history-loss"]

    // CI has seen each element query take about 5 s once the flood is in. Timing the same query
    // before and after the flood says whether the flood's rows are what slows it.
    let queryBeforeFlood = timeQuery(loss)

    try post(.info, count: 450, in: app)

    let othersDropped = others + 450 - 400
    let infoText = "The history dropped \(othersDropped) other messages to stay within its limits."
    let reading = openFloodedHistory(in: app) { $0.loss == infoText }

    print(
      "message-history query: \(queryBeforeFlood) s before the flood, \(timeQuery(loss)) s after")
    settleForScreenshot()
    keepForReview(window, check: Self.lossCheck, name: "\(appearance)-info-flood")

    XCTAssertEqual(reading?.loss, infoText, "the strip reads wrong")
    XCTAssertEqual(reading?.acknowledgeEnabled, false, "Acknowledge is enabled with nothing unseen")

    for (pane, note) in [("(pane 1)", "pane one note"), ("(pane 2)", "pane two note")] {
      chooseFilter(endingWith: pane, in: window)
      XCTAssertEqual(
        rows(containing: note, in: window).count, 2,
        "the info flood dropped a row of \(pane)")
    }
  }

  private func checkErrorFlood(appearance: String) throws {
    executionTimeAllowance = 120

    let (app, others) = try launchWithNotes(appearance: appearance)
    let window = mainWindow(in: app)

    try post(.info, count: 450, in: app)

    // An error spends its budget turn only once the bar shows it. The info flood's last line holds
    // the bar until its idle timeout, and errors that arrive meanwhile never find the budget spent,
    // so no limit notice comes. The bar clears its message area when it goes idle.
    XCTAssertTrue(
      waitFor(window.staticTexts["status-message"], timeout: 15) { $0.isEmpty },
      "the bar never went idle after the info flood")

    try post(.error, count: 150, in: app)

    // The poster's second error finds its error budget spent, so uniterm posts one limit notice. It
    // is an info row from the host, which pushes one more row out of the other pool. The info flood
    // takes too few bar turns to start a stretch of its own, so it adds no notice.
    let othersDropped = others + 450 - 400 + 1
    let errorText =
      "The history dropped 50 errors and \(othersDropped) other messages to stay within its "
      + "limits."
    let unseen = errorText + " It held 50 unseen errors."
    let reading = openFloodedHistory(in: app) { $0.loss == unseen }

    settleForScreenshot()
    keepForReview(window, check: Self.lossCheck, name: "\(appearance)-error-flood")

    XCTAssertEqual(reading?.loss, unseen, "the strip reads wrong")
    XCTAssertEqual(
      reading?.acknowledgeEnabled, true, "Acknowledge is dimmed with dropped unseen errors")
    XCTAssertNotNil(
      reading?.newest?.range(
        of: #"^error  \#(Self.poster): test post error 150 of 150$"#, options: .regularExpression),
      "the newest row reads '\(reading?.newest ?? "nothing")', not the last error")

    window.buttons["history-loss-acknowledge"].click()

    var after: HistoryReading?
    XCTAssertTrue(
      pollUntil(timeout: 5) {
        after = readHistory(in: window)
        return after?.loss == errorText && after?.acknowledgeEnabled == false
      },
      "after Acknowledge the strip reads '\(after?.loss ?? "nothing")', and Acknowledge is "
        + (after?.acknowledgeEnabled == true ? "still enabled" : "dimmed or missing"))
  }

  /// What a flooded history shows, read from one snapshot of the panel.
  private struct HistoryReading {
    var loss: String?
    var acknowledgeEnabled: Bool?
    var newest: String?
  }

  /// Reads the loss strip, its Acknowledge, and the newest row from one snapshot. With 500 rows
  /// each query walks them all, so one snapshot stands in for a query per element.
  private func readHistory(in window: XCUIElement) -> HistoryReading? {
    guard let panel = try? window.groups["status-history"].snapshot() else { return nil }

    var reading = HistoryReading()
    var queue: [XCUIElementSnapshot] = [panel]

    // Breadth first, so the first row label found is the top row's.
    while !queue.isEmpty {
      let node = queue.removeFirst()

      switch node.identifier {
      case "history-loss": reading.loss = node.value as? String
      case "history-loss-acknowledge": reading.acknowledgeEnabled = node.isEnabled
      case "history-row" where reading.newest == nil: reading.newest = node.value as? String
      default: break
      }

      queue.append(contentsOf: node.children)
    }

    return reading
  }

  /// Opens the closed history and reads it until `done` holds or 5 seconds pass. Returns the last
  /// reading.
  private func openFloodedHistory(
    in app: XCUIApplication, until done: (HistoryReading) -> Bool
  ) -> HistoryReading? {
    toggleHistory(in: app)

    var reading: HistoryReading?
    _ = pollUntil(timeout: 5) {
      reading = readHistory(in: mainWindow(in: app))
      return reading.map(done) ?? false
    }

    return reading
  }

  // MARK: Posting

  private enum Level: String {
    case info, warning, error
  }

  /// Posts `count` distinct messages at `level` from a script that the focused pane's terminal
  /// runs. Each reads `test post <level> <n> of <count>`. The pane must have remote control on.
  private func post(_ level: Level, count: Int, in app: XCUIApplication) throws {
    let command = try bundledCommand()
    let name = "post-\(level.rawValue)-\(count)"
    let fixture = scratch + "-\(name).janet"
    let shell = scratch + "-\(name).sh"
    let status = scratch + "-\(name).status"

    try write(
      """
      (declare-permissions {:name "Synthetic Poster"})

      (import uniterm)

      (def args (dyn :args))
      (def level-name (get args 1))
      (def total (scan-number (get args 2)))
      (def level ({"info" :info "warning" :warning "error" :error} level-name))

      (for i 0 total
        (uniterm/post-status level (string "test post " level-name " " (+ i 1) " of " total)))

      (print "posted " total)
      """, to: fixture)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(fixture)" \(level.rawValue) \(count) > "\(status).out" 2> "\(status).err"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      echo "exit=$code" > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [fixture, shell, status, status + ".out", status + ".err"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished posting")
    let errors = (try? String(contentsOfFile: status + ".err", encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", "posting \(count) \(level.rawValue) failed: \(errors)")
  }

  /// Starts a shell loop in the focused pane's terminal, and returns at once with the file the
  /// shell writes when the loop ends. Each pass runs a declared file through the bundled command,
  /// and the file posts one info line, `tick <n> of <count>`. The shell then sleeps a second. Each
  /// line differs, since the bar folds a repeat into the line it already shows. The pane must have
  /// remote control on.
  private func startLoop(lines count: Int, in app: XCUIApplication) throws -> String {
    let command = try bundledCommand()
    let fixture = scratch + "-ticker.janet"
    let shell = scratch + "-ticker.sh"
    let status = scratch + "-ticker.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Ticker"})

      (import uniterm)

      (def args (dyn :args))

      (uniterm/post-status :info (string "tick " (get args 1) " of " (get args 2)))
      """, to: fixture)

    try write(
      """
      i=1
      while [ $i -le \(count) ]; do
        attempts=0
        while [ $attempts -lt 100 ]; do
          "\(command)" run --socket "\(testSocket)" "\(fixture)" $i \(count) > "\(status).out" 2> "\(status).err"
          code=$?
          [ $code -ne 69 ] && break
          attempts=$((attempts + 1))
          sleep 0.1
        done
        [ $code -ne 0 ] && break
        i=$((i + 1))
        sleep 1
      done
      echo "exit=$code" > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [fixture, shell, status, status + ".out", status + ".err"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    return status
  }

  /// Posts `count` OSC 9 notifications from the focused pane's terminal, so each is one info row
  /// from that pane. A numbered note ends with its number.
  private func postNotes(
    _ text: String, count: Int, numbered: Bool = true, in app: XCUIApplication
  ) throws {
    let name = "notes-\(UUID().uuidString.prefix(8))"
    let shell = scratch + "-\(name).sh"
    let status = scratch + "-\(name).status"
    let format = numbered ? "\(text) %d" : text

    try write(
      """
      i=1
      while [ $i -le \(count) ]; do
        printf '\\033]9;\(format)\\a' $i
        sleep 1.5
        i=$((i + 1))
      done
      echo done > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [shell, status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    XCTAssertNotNil(waitForFile(status, timeout: 30), "the shell never finished its notes")
  }

  /// Splits right into a new terminal, pane 2, and turns remote control on for it.
  private func openRemoteControlledPane(in app: XCUIApplication) throws {
    let window = mainWindow(in: app)

    openPane(in: app, keys: "d", modifiers: .command)
    XCTAssertTrue(
      waitFor(terminal(2, in: window), timeout: 40) { $0.contains("% ") },
      "pane 2's shell never showed a prompt")

    enableRemoteControl(pane: 2, in: app)
  }

  // MARK: The panel

  private func openHistory(in app: XCUIApplication) {
    let history = mainWindow(in: app).groups["status-history"]

    if !history.exists { toggleHistory(in: app) }

    XCTAssertTrue(history.appears(timeout: 5), "the history never opened")
    XCTAssertTrue(
      mainWindow(in: app).staticTexts.matching(identifier: "history-row").firstMatch.appears(
        timeout: 5), "the history shows no rows")
  }

  private func toggleHistory(in app: XCUIApplication) {
    app.typeKey("m", modifierFlags: [.command, .shift])
  }

  private func reopenHistoryIfClosed(in app: XCUIApplication) {
    if !mainWindow(in: app).groups["status-history"].exists { openHistory(in: app) }
  }

  private func focusMessageHistory(in app: XCUIApplication) {
    app.menuBars.menuBarItems["View"].click()
    app.menuBars.menuItems["Focus Message History"].click()

    XCTAssertTrue(
      mainWindow(in: app).groups["status-history"].appears(timeout: 5),
      "Focus Message History did not open the history")
  }

  private func table(in window: XCUIElement) -> XCUIElement {
    window.tables["history-table"]
  }

  /// The rows the table has built, top to bottom, each with its text.
  private func shownRows(in window: XCUIElement) -> [(text: String, element: XCUIElement)] {
    table(in: window).tableRows.allElementsBoundByIndex.compactMap { row in
      let label = row.staticTexts["history-row"]

      guard label.exists, let text = label.value as? String else { return nil }

      return (text, row)
    }
  }

  /// The rows whose text holds `text`, through one query. A full history has 500 rows, and
  /// walking them one by one takes minutes, so the tests that flood it read rows only this way.
  private func rows(containing text: String, in window: XCUIElement) -> XCUIElementQuery {
    window.staticTexts.matching(identifier: "history-row")
      .matching(NSPredicate(format: "value CONTAINS %@", text))
  }

  private func shownLines(in window: XCUIElement) -> [String] {
    shownRows(in: window).map(\.text)
  }

  /// The text of the row under the cursor, or nil when no row is selected.
  private func cursorLine(in window: XCUIElement) -> String? {
    let selected = table(in: window).tableRows.matching(NSPredicate(format: "selected == true"))
      .firstMatch

    guard selected.exists else { return nil }

    return selected.staticTexts["history-row"].value as? String
  }

  /// Each pattern matches a row, in this order from the top. Other rows may sit between them.
  private func assertOrder(
    _ patterns: [String], in lines: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    var from = 0

    for pattern in patterns {
      guard
        let found = lines[from...].firstIndex(where: {
          $0.range(of: pattern, options: .regularExpression) != nil
        })
      else {
        XCTFail("no row matches \(pattern) after row \(from) in \(lines)", file: file, line: line)
        return
      }

      from = found + 1
    }
  }

  /// The titles of the filter menu's items. The menu opens and closes again.
  private func filterTitles(in window: XCUIElement, of app: XCUIApplication) -> [String] {
    let filter = window.popUpButtons["history-filter"]

    filter.click()

    let items = filter.menuItems
    XCTAssertTrue(items.firstMatch.appears(timeout: 5), "the filter menu never opened")

    let titles = items.allElementsBoundByIndex.map(\.title)

    app.typeKey(.escape, modifierFlags: [])
    _ = items.firstMatch.disappears(timeout: 5)

    return titles
  }

  /// Opens the filter menu and chooses the item whose title ends with `suffix`.
  private func chooseFilter(endingWith suffix: String, in window: XCUIElement) {
    let filter = window.popUpButtons["history-filter"]

    filter.click()

    let item = filter.menuItems.matching(NSPredicate(format: "title ENDSWITH %@", suffix))
      .firstMatch

    XCTAssertTrue(item.appears(timeout: 5), "the filter menu has no item ending '\(suffix)'")
    item.click()
    XCTAssertTrue(
      pollUntil(timeout: 5) { (filter.value as? String)?.hasSuffix(suffix) == true },
      "the filter never showed '\(suffix)'")
  }

  private func terminal(_ pane: Int, in window: XCUIElement) -> XCUIElement {
    window.groups["pane-\(pane)"].textViews["terminal"]
  }

  /// Clicks near the top of a pane's terminal. The history floats over the bottom of the pane
  /// area, so a click at the middle of a short window could land on it.
  private func clickTerminal(_ pane: Int, in window: XCUIElement) {
    terminal(pane, in: window).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
      .click()
  }

  /// XCTest on macOS exposes keyboard focus only to a query predicate.
  private func hasFocus(_ element: XCUIElement) -> Bool {
    NSPredicate(format: "hasKeyboardFocus == true").evaluate(with: element)
  }

  private func waitForFocus(_ element: XCUIElement) -> Bool {
    pollUntil(timeout: 3) { element.exists && hasFocus(element) }
  }
}
