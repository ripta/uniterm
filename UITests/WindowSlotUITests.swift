import XCTest

/// The window's own slots on the status bar, in the real app, with both kinds that uniterm fills
/// today showing at once.
///
/// The test holds the layout lock, as a running first instance would, so the app is a second
/// instance and every window shows "Layout not saved". A program outside every pane asks for pane
/// control, so its review waits in Pending Requests and the pending-permissions slot shows. The
/// terminal runs `false`, so the folder and failed exit code segments follow the slots.
///
/// The package tests lay out the real bar and prove the order, the folding rule, and each slot's
/// tooltip. These prove what the slots read through accessibility, what a real click on each one
/// does, and keep the bar's look for a person.
@MainActor
final class WindowSlotUITests: UnitermUITestCase {
  private static let layoutSentence =
    "Another uniterm is running, so this window's layout is not saved."
  private static let pendingSentence =
    "1 request waits for your answer. Click to open Pending Requests."

  private static let bothEdges = "uterm-017-m1-window-slots-both-edges"
  private static let narrow = "uterm-017-m1-window-slots-narrow"

  /// The layout lock the test holds while the app runs.
  private var lock: Int32 = -1

  override func tearDownWithError() throws {
    try super.tearDownWithError()

    if lock >= 0 {
      close(lock)
      lock = -1
    }
  }

  /// Catches a window slot whose full sentence is missing from what it reads aloud, at a wide
  /// window or at the window's minimum width, a pending slot whose click does not open Pending
  /// Requests, and a layout slot whose click does something other than toggle the history.
  ///
  /// Whether the narrow bar folds the pending slot's "1 request" text depends on measured widths.
  /// The contract is only that each slot stays discoverable, so the sentence is checked whichever
  /// part of the slot carries it. `StatusBarTests` proves the folded slot and each slot's tooltip.
  /// XCTest reads no help text, and the tooltip shows only under a resting pointer.
  func testEachWindowSlotReadsItsSentenceAndOnlyThePendingSlotOpensAPanel() throws {
    let (app, window) = try launchWithBothSlots()
    let drive = element("status-window-layout-not-saved", in: window)
    let pending = element("status-window-pending-permissions", in: window)

    resize(window, toWidth: 900)

    XCTAssertEqual(drive.label, Self.layoutSentence)
    XCTAssertTrue(waitFor(pending, timeout: 5) { $0 == "1 request" }, "the slot lost its label")
    XCTAssertEqual(pending.label, Self.pendingSentence)

    resize(window, toWidth: 0)

    XCTAssertEqual(window.frame.width, 200, accuracy: 2, "the window stopped at the wrong width")
    XCTAssertTrue(pending.appears(timeout: 5), "the pending slot left the narrow bar")
    XCTAssertEqual(
      pending.label, Self.pendingSentence,
      "the narrow pending slot, shown as \(pending.elementType.rawValue), lost its sentence")
    XCTAssertEqual(drive.label, Self.layoutSentence, "the narrow layout slot lost its sentence")

    pending.click()

    let panel = app.windows["pending-requests-window"]
    XCTAssertTrue(
      panel.appears(timeout: 5), "a click on the narrow pending slot did not open the panel")

    let rows = panel.tables["pending-requests-table"].tableRows
    XCTAssertTrue(rows.firstMatch.appears(timeout: 10), "the panel lists no request")
    XCTAssertEqual(rows.count, 1)

    panel.buttons[XCUIIdentifierCloseWindow].click()
    XCTAssertTrue(waitUntilGone(panel, timeout: 5), "the panel never closed")
    XCTAssertFalse(window.groups["status-history"].exists, "the pending slot opened the history")

    drive.click()

    XCTAssertTrue(
      window.groups["status-history"].appears(timeout: 5),
      "a click on the layout slot did not open the history")
    XCTAssertFalse(panel.exists, "the layout slot opened Pending Requests")

    drive.click()

    XCTAssertTrue(
      waitUntilGone(window.groups["status-history"], timeout: 5),
      "a second click on the layout slot left the history open")
  }

  /// Keeps the bar with both slots showing, docked at the bottom and at the top, in Light and
  /// Dark, for a person to judge. It also catches a slot that sits out of order: the message
  /// area, the layout slot, the pending slot, then the terminal's segments, all inside the bar.
  func testBothWindowSlotsAtEachEdgeForReview() throws {
    let (app, window) = try launchWithBothSlots(settings: ["appearance": "light"])

    resize(window, toWidth: 900)

    for (name, title) in [("light", "Light"), ("dark", "Dark")] {
      chooseAppearance(title, in: app)

      chooseStatusBarPosition("Bottom", in: app)
      let atBottom = waitForBar(atTop: false, in: window)
      settleForScreenshot()
      keepForReview(window, check: Self.bothEdges, name: "\(name)-bottom")
      XCTAssertTrue(atBottom, "the bar never docked at the bottom")
      assertSlotsInOrder(in: window, at: "\(name), bottom")

      chooseStatusBarPosition("Top", in: app)
      let atTop = waitForBar(atTop: true, in: window)
      settleForScreenshot()
      keepForReview(window, check: Self.bothEdges, name: "\(name)-top")
      XCTAssertTrue(atTop, "the bar never docked at the top")
      assertSlotsInOrder(in: window, at: "\(name), top")
    }

    chooseStatusBarPosition("Bottom", in: app)
  }

  /// Keeps the bar at the window's minimum width, docked at the bottom and at the top, in Light and
  /// Dark, for a person to judge. It also catches a window that stops anywhere but one pane's
  /// 200-point minimum, a slot that leaves the bar or overlaps a neighbor, a message area below
  /// its least width, applet segments that leave out of order, and segments or slot text that do
  /// not come back as the window widens.
  func testWindowSlotsAtTheMinimumWidthForReview() throws {
    let (app, window) = try launchWithBothSlots(settings: ["appearance": "light"])
    let pending = element("status-window-pending-permissions", in: window)

    resize(window, toWidth: 900)
    XCTAssertTrue(appletSegment(1, in: window).exists, "the wide bar lacks the exit code")

    resize(window, toWidth: 0)

    for (name, title) in [("light", "Light"), ("dark", "Dark")] {
      chooseAppearance(title, in: app)

      for (edge, top) in [("bottom", false), ("top", true)] {
        chooseStatusBarPosition(top ? "Top" : "Bottom", in: app)
        let docked = waitForBar(atTop: top, in: window)
        settleForScreenshot()
        keepForReview(window, check: Self.narrow, name: "\(name)-narrow-\(edge)")
        XCTAssertTrue(docked, "the bar never docked at the \(edge)")
        XCTAssertEqual(
          window.frame.width, 200, accuracy: 2, "the window stopped at the wrong width")
        assertNarrowBar(in: window, at: "\(name), \(edge)")
      }
    }

    chooseStatusBarPosition("Bottom", in: app)
    resize(window, toWidth: 900)

    XCTAssertTrue(
      waitFor(pending, timeout: 5) { $0 == "1 request" }, "the slot's label never came back")
    XCTAssertTrue(
      appletSegment(1, in: window).appears(timeout: 5), "the exit code never came back")
  }

  // MARK: Setup

  /// Launches the app as a second instance with a review waiting and a failed command in the
  /// terminal, then waits for both slots and both terminal segments.
  private func launchWithBothSlots(
    environment: [String: String] = [:], settings: [String: String] = [:]
  ) throws -> (XCUIApplication, XCUIElement) {
    try FileManager.default.createDirectory(at: layoutDirectory, withIntermediateDirectories: true)

    lock = open(layoutDirectory.appendingPathComponent("layout.lock").path, O_RDWR | O_CREAT, 0o600)
    XCTAssertGreaterThanOrEqual(lock, 0)
    XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0, "the test could not take the layout lock")

    let app = launchApp(environment: environment, settings: settings)
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    XCTAssertTrue(
      element("status-window-layout-not-saved", in: window).appears(timeout: 10),
      "the window never said its layout is not saved")

    let report = try startOutsideReview(in: app)
    let pending = element("status-window-pending-permissions", in: window)

    XCTAssertTrue(
      waitFor(pending, timeout: 30) { $0 == "1 request" },
      "the window never showed the one waiting review. \(report())")

    app.typeText("false\n")

    XCTAssertTrue(
      appletSegment(1, in: window).appears(timeout: 15),
      "the terminal never showed the failed exit code")

    return (app, window)
  }

  /// Starts a program that declares pane control, outside every pane, so its review waits in
  /// Pending Requests until the app ends. The shell starts it in a subshell and exits at once, so
  /// the subshell belongs to launchd. Returns a report of what the program left behind, for a
  /// failure message.
  private func startOutsideReview(in app: XCUIApplication) throws -> () -> String {
    let command = try bundledCommand()
    let fixture = scratch + "-slot-review.janet"
    let shell = scratch + "-slot-review.sh"
    let output = scratch + "-slot-review.out"
    let status = scratch + "-slot-review.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Slot Review"}
        {:kind :pane-control})

      (import uniterm)

      (print "windows " (length (uniterm/list-windows)))
      """, to: fixture)

    try write(
      """
      (
        attempts=0
        while [ $attempts -lt 100 ]; do
          "\(command)" run --socket "\(testSocket)" "\(fixture)" > "\(output)" 2> "\(output).err"
          code=$?
          [ $code -ne 69 ] && break
          attempts=$((attempts + 1))
          sleep 0.1
        done
        echo "exit=$code" > "\(status)"
      ) < /dev/null > /dev/null 2>&1 &
      """, to: shell)

    addTeardownBlock {
      for path in [fixture, shell, output, output + ".err", status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    return {
      func read(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? "nothing"
      }

      return "The program's status: \(read(status)). Its standard error: \(read(output + ".err"))"
    }
  }

  // MARK: Checks

  /// The message area, then the layout slot, then the pending slot, then the terminal's folder and
  /// exit code segments, each one clear of the next and inside the bar.
  private func assertSlotsInOrder(in window: XCUIElement, at place: String) {
    let bar = window.groups["status-bar"].frame
    let ordered = [
      element("status-message", in: window),
      element("status-window-layout-not-saved", in: window),
      element("status-window-pending-permissions", in: window),
      appletSegment(0, in: window),
      appletSegment(1, in: window),
    ]

    for segment in ordered {
      XCTAssertTrue(segment.exists, "\(segment) is missing, \(place)")
    }

    // The message's frame and text come from one snapshot, so a failure names the message that
    // had that frame.
    let message = try? ordered[0].snapshot()
    let frames = [message?.frame ?? ordered[0].frame] + ordered.dropFirst().map(\.frame)
    let overlaps = zip(frames, frames.dropFirst()).contains { $0.maxX > $1.minX + 0.5 }

    // CI has seen the message area span the bar with the layout slot inside it, then go empty a
    // second later with the slots unmoved. The check fails on the first read either way. The
    // message's text says which message was showing, and the second read says whether it cleared.
    var later = ""

    if overlaps {
      let text = message.map { "label \"\($0.label)\", value \(String(describing: $0.value))" }

      Thread.sleep(forTimeInterval: 1)
      later =
        ". The message read \(text ?? "nothing"). A second later the frames were "
        + "\(ordered.map(\.frame))"
    }

    for (left, right) in zip(frames, frames.dropFirst()) {
      XCTAssertLessThanOrEqual(
        left.maxX, right.minX + 0.5, "\(left) runs into \(right), \(place)\(later)")
    }

    for frame in frames {
      XCTAssertTrue(bar.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(frame) leaves the bar")
    }
  }

  /// Both slots inside the bar and clear of each other, the message area at its least width or
  /// more, and no applet segment left showing after a later one left.
  private func assertNarrowBar(in window: XCUIElement, at place: String) {
    let bar = window.groups["status-bar"].frame
    let drive = element("status-window-layout-not-saved", in: window)
    let pending = element("status-window-pending-permissions", in: window)
    let message = element("status-message", in: window)

    XCTAssertTrue(drive.exists, "the layout slot left the narrow bar, \(place)")
    XCTAssertTrue(pending.exists, "the pending slot left the narrow bar, \(place)")

    let slack = bar.insetBy(dx: -0.5, dy: -0.5)
    XCTAssertTrue(slack.contains(drive.frame), "the layout slot leaves the bar, \(place)")
    XCTAssertTrue(slack.contains(pending.frame), "the pending slot leaves the bar, \(place)")
    XCTAssertLessThanOrEqual(drive.frame.maxX, pending.frame.minX + 0.5, "the slots overlap")

    // The message area is its level icon and its text, and only the text carries the identifier.
    // So the area is measured from the bar's 10-point inset to the first slot.
    XCTAssertGreaterThanOrEqual(
      drive.frame.minX - (bar.minX + 10), 56 - 0.5,
      "the message area went below its least width, \(place)")

    if message.exists {
      XCTAssertLessThanOrEqual(message.frame.maxX, drive.frame.minX + 0.5, "the message overlaps")
    }

    if appletSegment(1, in: window).exists {
      XCTAssertTrue(
        appletSegment(0, in: window).exists,
        "the folder segment left before the exit code, \(place)")
    }
  }

  // MARK: Helpers

  /// A segment's icon is exposed as a generic element, so the query ignores the element type.
  private func element(_ identifier: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)[identifier]
  }

  private func appletSegment(_ index: Int, in window: XCUIElement) -> XCUIElement {
    element("status-applet-\(index)", in: window)
  }

  /// Waits for the bar to sit above the terminal, or below it.
  private func waitForBar(atTop top: Bool, in window: XCUIElement) -> Bool {
    let bar = window.groups["status-bar"]
    let terminal = window.textViews["terminal"]

    return pollUntil(timeout: 10) {
      guard bar.exists, terminal.exists else { return false }

      return top
        ? bar.frame.maxY <= terminal.frame.minY + 1 : bar.frame.minY >= terminal.frame.maxY - 1
    }
  }
}
