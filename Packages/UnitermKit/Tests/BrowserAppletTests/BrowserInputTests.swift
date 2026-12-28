import AppKit
import AppletKit
import BrowserTestSupport
import StatusKit
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's mouse, scroll, and key input against a real web view, through shared dispatch.
/// Events go to the view from inside the process, so no test touches the real keyboard, mouse, or
/// clipboard. The harness window is never ordered onto the screen, and the app never becomes active.
/// The page reports what it received to a log that the tests read back. The clipboard is never
/// written, so no pasteboard is involved.
@MainActor
final class BrowserInputTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/input":
      return Pages.page(
        "Input",
        """
        <style>
        body { margin: 0 }
        #b { position: absolute; left: 20px; top: 30px; width: 100px; height: 60px }
        #f { position: absolute; left: 20px; top: 120px; width: 240px }
        #m { position: absolute; left: 20px; top: 180px }
        #d { position: absolute; left: 20px; top: 210px }
        #n { position: absolute; left: 20px; top: 250px }
        #tall { position: absolute; left: 0; top: 300px; width: 10px; height: 6000px }
        </style>
        <button id=b>b</button>
        <input id=f>
        <a id=m href="mailto:a@example.com">mail</a>
        <a id=d href="/file.txt" download>file</a>
        <a id=n href="/popup" target="_blank">new</a>
        <div id=tall></div>
        <script>
        window.log = [];
        function note(e) {
          window.log.push([
            e.type, e.isTrusted, navigator.userActivation.isActive, e.key || '',
            e.deltaY || 0, e.deltaX || 0, e.detail || 0
          ]);
        }
        for (const t of ['mousedown', 'mouseup', 'click', 'keydown', 'keyup', 'wheel']) {
          addEventListener(t, note, { capture: true, passive: true });
        }
        document.getElementById('b').onclick = function () { window.open('/popup'); };
        </script>
        """)

    case "/file.txt":
      return FixtureServer.Response(
        status: 200, headers: [("Content-Type", "application/octet-stream")],
        body: Data("synthetic".utf8))

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [.browserNavigation, .browserInput]

  private func make() async throws -> BrowserHarness {
    try await BrowserHarness.make(hosting: .window, handler: Self.pages)
  }

  private func controller(_ harness: BrowserHarness) -> ControllerDriver {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: "connection 1"))

    driver.powers = powers

    return driver
  }

  private func opened(_ driver: ControllerDriver, _ path: String, titled title: String) async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page titled \(title) loads") {
      tab.pageTitle == title && !tab.isLoading
    }

    return (reference, tab)
  }

  /// The page's log of what it received, as rows of type, trusted, active, key, deltas, and detail.
  private func log(_ tab: BrowserTab) async throws -> [[Any]] {
    let text = try await tab.webView.evaluateJavaScript("JSON.stringify(window.log)") as? String

    return try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? [[Any]])
  }

  private func types(_ rows: [[Any]]) -> [String] {
    rows.compactMap { $0.first as? String }
  }

  private func value(_ tab: BrowserTab, _ script: String) async throws -> Any? {
    try await tab.webView.evaluateJavaScript(script)
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  private func click(
    _ driver: ControllerDriver, _ tab: String, x: Double, y: Double, count: Int? = nil
  ) -> Result<AppletReply, AppletCommandError>? {
    var body: [String: JSONValue] = ["x": .number(x), "y": .number(y)]

    if let count { body["count"] = .number(Double(count)) }

    return driver.send("click", body, on: tab)
  }

  // MARK: Pointer

  /// Catches a click that reaches the page as a script's event, or without user activation, or that
  /// leaves the keyboard where it was. The page logs a trusted mouse down, mouse up, and click, each
  /// with user activation, and the view holds the keyboard after, as after the user's click.
  func testAClickReachesThePageAsTrustedInputAndMovesFocusToTheTab() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    let elsewhere = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    harness.applet.content.addSubview(elsewhere)

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(elsewhere))

    let reply = try driver.fields(click(driver, tab, x: 300, y: 50))

    XCTAssertEqual(reply["events"], .number(3), "a move, a press, and a release")

    await harness.eventuallyAsync("the click reaches the page") {
      ((try? await self.log(owned)) ?? []).contains { $0.first as? String == "click" }
    }

    let rows = try await log(owned).filter {
      ["mousedown", "mouseup", "click"].contains($0[0] as! String)
    }

    XCTAssertEqual(rows.map { $0[0] as! String }, ["mousedown", "mouseup", "click"])

    for row in rows {
      XCTAssertEqual(row[1] as? Bool, true, "\(row[0]) is trusted")
    }

    XCTAssertEqual(rows[0][2] as? Bool, true, "the press carries user activation")

    let responder = try XCTUnwrap(harness.window?.firstResponder as? NSView)

    XCTAssertTrue(
      responder === owned.webView || responder.isDescendant(of: owned.webView),
      "\(responder) holds the keyboard")
  }

  /// Catches a click count that is not the system's rising count. A double click reaches the page
  /// with a detail of 1 and then 2 on its click events.
  func testADoubleClickCarriesARisingClickCount() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    _ = try driver.fields(click(driver, tab, x: 300, y: 50, count: 2))

    await harness.eventuallyAsync("both clicks reach the page") {
      ((try? await self.log(owned)) ?? []).filter { $0.first as? String == "click" }.count == 2
    }

    let details = try await log(owned).filter { $0[0] as? String == "click" }.map { $0[6] as? Int }

    XCTAssertEqual(details, [1, 2])
  }

  /// Catches a scroll that never reaches the page, or reaches it as an untrusted event or in the
  /// wrong direction. A positive delta scrolls down, and the page's own scroll position moves.
  func testAScrollReachesThePageAsATrustedWheelAndMovesThePage() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    // WebKit drops a wheel that arrives before the page has delivered its first committed frame
    // to the app, and the app has no signal for that. A hidden window runs no animation frames, but
    // it still runs rendering updates, which call an intersection observer. Two of them in a row
    // leave the first frame committed. A page that never gets them fails the test at the bound.
    let ready = try await owned.webView.callAsyncJavaScript(
      """
      const tick = () => new Promise(done => {
        const watcher = new IntersectionObserver(() => { watcher.disconnect(); done(true) })
        watcher.observe(document.body)
      })
      const bound = new Promise(done => setTimeout(() => done(false), 5000))
      return await Promise.race([tick().then(tick), bound])
      """, contentWorld: .page)

    XCTAssertEqual(ready as? Bool, true, "the page ran two rendering updates")

    let reply = try driver.fields(
      driver.send(
        "scroll", ["x": .number(300), "y": .number(200), "delta-y": .number(400)], on: tab))

    XCTAssertEqual(reply["events"], .number(2), "a change and the end of the gesture")

    // The page listens passively, so WebKit can scroll before the page's script hears the wheel.
    // Neither one says that the other has happened.
    await harness.eventuallyAsync("the wheel reaches the page") {
      ((try? await self.log(owned)) ?? []).contains { $0.first as? String == "wheel" }
    }

    await harness.eventuallyAsync("the page scrolls") {
      ((try? await self.value(owned, "window.scrollY")) as? Double ?? 0) > 0
    }

    let wheel = try await log(owned).filter { $0[0] as? String == "wheel" }

    XCTAssertFalse(wheel.isEmpty)
    XCTAssertEqual(wheel.first?[1] as? Bool, true, "the wheel event is trusted")
    XCTAssertGreaterThan(wheel.first?[4] as? Double ?? 0, 0, "a positive delta scrolls down")
  }

  // MARK: Keys

  /// Catches typed text that reaches the page as script, loses a character, or skips the shift of a
  /// capital or a symbol. Text typed after a click on a field enters it, and each key reaches the page
  /// as trusted key down and up events.
  func testTypedTextEntersAFieldThroughTrustedKeyEvents() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    _ = try driver.fields(click(driver, tab, x: 40, y: 130))

    let text = "Hello, wörld! 1+1=2?"

    // On CI the last few keys of the burst sometimes never reach the page. The trace counts each
    // key at the input method, which sits between the web view and the page's process.
    let trace = InputMethodTrace()
    defer { trace.remove() }

    _ = try driver.fields(driver.send("type-text", ["text": .string(text)], on: tab))

    await harness.eventuallyAsync("the field shows the text") {
      ((try? await self.value(owned, "document.getElementById('f').value")) as? String) == text
    }

    let rows = try await log(owned)
    let keys = rows.filter { $0[0] as? String == "keydown" }
    let ups = rows.filter { $0[0] as? String == "keyup" }

    // The keyup count tells a key stuck before its keydown apart from one whose keydown alone went
    // missing.
    XCTAssertEqual(keys.count, text.count, "the page saw \(ups.count) keyups. \(trace.report)")
    XCTAssertTrue(keys.allSatisfy { $0[1] as? Bool == true }, "every key is trusted")
    XCTAssertTrue(keys.allSatisfy { $0[2] as? Bool == true }, "every key carries activation")
    XCTAssertEqual(keys.compactMap { $0[3] as? String }.joined(), text)
  }

  /// Catches a named key or a modified key that does not arrive as the user's does. Backspace edits
  /// the field, and a key with shift reports the shifted key.
  func testNamedKeysAndModifiersReachTheField() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    _ = try driver.fields(click(driver, tab, x: 40, y: 130))
    _ = try driver.fields(driver.send("type-text", ["text": .string("abc")], on: tab))
    _ = try driver.fields(driver.send("press-key", ["key": .string("backspace")], on: tab))
    _ = try driver.fields(
      driver.send(
        "press-key", ["key": .string("x"), "modifiers": .array([.string("shift")])], on: tab))

    await harness.eventuallyAsync("the field shows the edit") {
      ((try? await self.value(owned, "document.getElementById('f').value")) as? String) == "abX"
    }

    let down = try await log(owned).filter { $0[0] as? String == "keydown" }.compactMap {
      $0[3] as? String
    }

    XCTAssertEqual(down, ["a", "b", "c", "Backspace", "X"])
  }

  /// Catches a key press to a tab that does not hold the keyboard that goes nowhere. A tab that is not
  /// first responder takes the keyboard first, as the user's click would, and the key reaches the
  /// page.
  func testAKeyToATabThatDoesNotHoldFocusFocusesItFirst() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")
    let elsewhere = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    harness.applet.content.addSubview(elsewhere)

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(elsewhere))

    _ = try driver.fields(driver.send("press-key", ["key": .string("q")], on: tab))

    XCTAssertTrue(harness.window?.firstResponder === owned.webView)

    await harness.eventuallyAsync("the key reaches the page") {
      ((try? await self.log(owned)) ?? []).contains { $0.first as? String == "keydown" }
    }

    let rows = try await log(owned)

    XCTAssertEqual(rows.first { $0[0] as? String == "keydown" }?[3] as? String, "q")
  }

  /// Catches a failed focus move that sends the key anyway. The keyboard's holder refuses to resign,
  /// so the call answers with a structured error, and the page receives no key.
  func testAFailedFocusMoveReturnsAnErrorAndDeliversNoKey() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")
    let stubborn = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    stubborn.resigns = false
    harness.applet.content.addSubview(stubborn)

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(stubborn))

    for command in [
      ("press-key", ["key": JSONValue.string("q")]), ("type-text", ["text": .string("qq")]),
      ("click", ["x": .number(40), "y": .number(50)]),
    ] {
      let error = try XCTUnwrap(refusal(driver.send(command.0, command.1, on: tab)), command.0)

      XCTAssertEqual(error.code, .failed, command.0)
      XCTAssertTrue(error.message.contains("keyboard focus"), error.message)
    }

    XCTAssertTrue(harness.window?.firstResponder === stubborn)

    let rows = try await log(owned)

    XCTAssertEqual(rows.count, 0, "no event reached the page: \(types(rows))")
  }

  // MARK: Budget

  private static let program = ProgramBudgetSource(
    key: "session:1:2:3", name: "Terminal session in Pane 1", window: 1, pane: 1)

  /// A harness whose host refills its budgets from a clock the test advances, with a driver that
  /// spends the program's budget and a view that takes the keyboard away from the tab.
  private func budgeted(_ harness: BrowserHarness) -> (driver: ControllerDriver, clock: Clock) {
    let clock = Clock()

    harness.host.recording.budgets.clock = { clock.now }

    let driver = controller(harness)

    driver.budget = Self.program

    return (driver, clock)
  }

  private final class Clock {
    var now: TimeInterval = 1_000
  }

  private func takeKeyboardAway(_ harness: BrowserHarness) throws {
    let elsewhere = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    harness.applet.content.addSubview(elsewhere)

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(elsewhere))
  }

  /// Catches input that takes the keyboard back without limit, which is the loop this budget stops.
  /// Six moves of the keyboard go through. The seventh is refused at once as `rate-limited`, the
  /// keyboard stays where it was, and the page sees no seventh key. A turn comes back after 10
  /// seconds, tested with a clock and no timer.
  func testAKeyboardMovePastTheBudgetIsRefusedAndNothingMoves() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, clock) = budgeted(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    for _ in 0..<6 {
      try takeKeyboardAway(harness)

      _ = try driver.fields(driver.send("press-key", ["key": .string("q")], on: tab))

      XCTAssertTrue(harness.window?.firstResponder === owned.webView)
    }

    try takeKeyboardAway(harness)

    let held = try XCTUnwrap(harness.window).firstResponder

    for _ in 0..<3 {
      let error = try XCTUnwrap(refusal(driver.send("press-key", ["key": .string("q")], on: tab)))

      XCTAssertEqual(error.code, .rateLimited)
      XCTAssertEqual(error.message, ProgramBudgetKind.keyboard.refusalText)
      XCTAssertTrue(harness.window?.firstResponder === held, "the keyboard did not move")
    }

    await harness.eventuallyAsync("the six keys reach the page") {
      let rows = (try? await self.log(owned)) ?? []

      return rows.filter { $0[0] as? String == "keydown" }.count == 6
    }

    let rows = try await log(owned)

    XCTAssertEqual(rows.filter { $0[0] as? String == "keydown" }.count, 6, "\(types(rows))")
    XCTAssertEqual(
      harness.host.recording.refusedSources, [Self.program], "one line for the whole stretch")

    clock.now += 10

    _ = try driver.fields(driver.send("press-key", ["key": .string("q")], on: tab))

    XCTAssertTrue(harness.window?.firstResponder === owned.webView)
  }

  /// Catches a click, a scroll, and typed text that skip the gate. Each takes the keyboard from
  /// another view, so each spends from the same Keyboard budget, and a program that rotates them
  /// gets 6 moves in all.
  func testEveryInputCommandSpendsTheSameKeyboardBudget() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, _) = budgeted(harness)
    let (tab, _) = try await opened(driver, "/input", titled: "Input")

    let commands: [(String, [String: JSONValue])] = [
      ("click", ["x": .number(40), "y": .number(50)]),
      ("scroll", ["x": .number(40), "y": .number(50), "delta-y": .number(10)]),
      ("press-key", ["key": .string("a")]), ("type-text", ["text": .string("a")]),
    ]

    for index in 0..<6 {
      let (name, arguments) = commands[index % commands.count]

      try takeKeyboardAway(harness)

      XCTAssertNil(refusal(driver.send(name, arguments, on: tab)), "\(name) \(index)")
    }

    for (name, arguments) in commands {
      try takeKeyboardAway(harness)

      XCTAssertEqual(refusal(driver.send(name, arguments, on: tab))?.code, .rateLimited, name)
    }
  }

  /// Catches a budget that charges for input that takes nothing. A tab that already holds the
  /// keyboard takes no turn, so a program out of turns still types into its own focused tab.
  func testInputToATabThatHoldsTheKeyboardSpendsNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, _) = budgeted(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    for _ in 0..<6 {
      try takeKeyboardAway(harness)
      _ = try driver.fields(driver.send("press-key", ["key": .string("q")], on: tab))
    }

    XCTAssertTrue(harness.window?.firstResponder === owned.webView)

    for _ in 0..<12 {
      _ = try driver.fields(driver.send("type-text", ["text": .string("a")], on: tab))
      _ = try driver.fields(click(driver, tab, x: 300, y: 50))
    }

    try takeKeyboardAway(harness)

    XCTAssertEqual(
      refusal(driver.send("press-key", ["key": .string("q")], on: tab))?.code, .rateLimited)
  }

  /// Catches a spend before the move. A bad argument, a tab that is not selected, a tab no window
  /// shows, and a focus move AppKit refuses all fail before the keyboard moves, so none takes a
  /// turn. The full burst of 6 is still there afterward.
  func testACommandRefusedBeforeAnyEffectSpendsNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, _) = budgeted(harness)
    let (first, _) = try await opened(driver, "/input", titled: "Input")
    let stubborn = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    stubborn.resigns = false
    harness.applet.content.addSubview(stubborn)

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(stubborn))

    for _ in 0..<10 {
      XCTAssertEqual(
        refusal(driver.send("click", ["x": .number(9000), "y": .number(50)], on: first))?.code,
        .badArgument)
      XCTAssertEqual(
        refusal(driver.send("press-key", ["key": .string("q")], on: first))?.code, .failed)
    }

    let (second, _) = try await opened(driver, "/other", titled: "OTHER")
    let stranger = AppletCaller(grant: "connection 2")

    stubborn.resigns = true
    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(stubborn))

    for _ in 0..<10 {
      XCTAssertEqual(
        refusal(driver.send("press-key", ["key": .string("q")], on: first))?.code, .failed)
      XCTAssertEqual(
        refusal(driver.send("press-key", ["key": .string("q")], on: second, as: stranger))?.code,
        .notOwned)
    }

    for _ in 0..<6 {
      try takeKeyboardAway(harness)
      _ = try driver.fields(driver.send("press-key", ["key": .string("q")], on: second))
    }
  }

  /// Catches a program that opens tabs without limit by clicking a link that opens a window. The
  /// click is the program's, so the tab it opens spends the program's Opening budget, as its
  /// `open-tab` does.
  func testAProgramsClickOnAWindowLinkSpendsItsOpeningBudget() async throws {
    try await assertAClickThatOpensAWindowSpendsOpening(x: 25, y: 258)
  }

  /// Catches the same loop through a click handler that calls `window.open`, which the browser
  /// counts as the page's script and not as a followed link.
  func testAProgramsClickOnAButtonThatOpensAWindowSpendsItsOpeningBudget() async throws {
    try await assertAClickThatOpensAWindowSpendsOpening(x: 40, y: 50)
  }

  /// The open that made the first tab took one Opening turn, so five pop-ups open. The sixth click
  /// opens nothing, and the user is told once. A turn comes back after 10 seconds. The tab holds
  /// the keyboard before each click, so no click is refused for the Keyboard budget instead.
  private func assertAClickThatOpensAWindowSpendsOpening(
    x: Double, y: Double, line: UInt = #line
  ) async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, clock) = budgeted(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    func clickWithTheTabInFront() throws {
      XCTAssertTrue(harness.applet.selectTab(id: owned.id), line: line)
      XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(owned.webView), line: line)

      _ = try driver.fields(click(driver, tab, x: x, y: y))
    }

    for number in 1...5 {
      try clickWithTheTabInFront()

      await harness.host.until("pop-up \(number) opens") {
        harness.applet.tabCount == 2 + number
      }
    }

    XCTAssertTrue(harness.host.recording.refusedSources.isEmpty, line: line)

    try clickWithTheTabInFront()

    await harness.host.until("the sixth click's window is decided") {
      harness.applet.tabCount == 8 || !harness.host.recording.refusedSources.isEmpty
    }

    XCTAssertEqual(
      harness.applet.tabCount, 7,
      "the sixth pop-up opened past the budget. Link decisions: \(owned.linkDecisions)", line: line)
    XCTAssertEqual(harness.host.recording.refusedSources, [Self.program], line: line)
    XCTAssertTrue(
      harness.applet.tab === owned, "the refused pop-up moved the selection", line: line)

    clock.now += 10

    try clickWithTheTabInFront()

    await harness.host.until("a pop-up opens once a turn is back") { harness.applet.tabCount == 8 }
  }

  /// Catches a window of the user's own that is counted against a program. A program's input is
  /// the tab's latest until the user's own arrives. After that, a link the user clicks opens its
  /// window and spends nothing, here although the program names no source and could spend none.
  func testTheUsersInputAfterAProgramsMakesTheNextWindowTheUsers() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    driver.budget = nil

    XCTAssertTrue(try XCTUnwrap(harness.window).makeFirstResponder(owned.webView))

    _ = try driver.fields(click(driver, tab, x: 30, y: 125))

    owned.noteUserInput()
    owned.noteMouseUp()

    _ = try await owned.webView.evaluateJavaScript("document.getElementById('n').click(); void 0")

    await harness.host.until("the user's window opens") { harness.applet.tabCount == 3 }
  }

  /// Catches a program's click that names no source and opens its window unbudgeted. The host's
  /// gate fails a spend with no source, so the window is refused and no tab is added.
  func testAWindowFromAProgramsClickWithNoSourceIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (_, owned) = try await opened(driver, "/input", titled: "Input")
    let address = harness.server.url("/popup")

    let refused = harness.applet.tab(
      owned, openWindowWith: WKWebViewConfiguration(),
      for: BrowserTabBoundTests.FakeAction(address), byUser: true,
      program: ProgramInput(source: nil))

    XCTAssertNil(refused)
    XCTAssertEqual(harness.applet.tabCount, 2)

    let users = harness.applet.tab(
      owned, openWindowWith: WKWebViewConfiguration(),
      for: BrowserTabBoundTests.FakeAction(address), byUser: true, program: nil)

    XCTAssertNotNil(users, "the user's own click opens its window and spends nothing")
    XCTAssertEqual(harness.applet.tabCount, 3)
  }

  /// Catches a program caller that forgets its source and passes unbudgeted. A command with no
  /// source fails as an internal error at the gate, the keyboard does not move, and the page sees
  /// nothing.
  func testACommandWithNoBudgetSourceFailsAndMovesNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, _) = budgeted(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    driver.budget = nil

    try takeKeyboardAway(harness)

    let held = try XCTUnwrap(harness.window).firstResponder
    let error = try XCTUnwrap(refusal(driver.send("press-key", ["key": .string("q")], on: tab)))

    XCTAssertEqual(error.code, .failed)
    XCTAssertEqual(error.message, ProgramBudgetKind.noSourceText)
    XCTAssertTrue(harness.window?.firstResponder === held)

    let rows = try await log(owned)

    XCTAssertEqual(rows.count, 0)
  }

  /// Catches a source that spends another's budget. A second program in another session has a
  /// budget of its own, so the first running out never refuses it.
  func testTwoSourcesSpendApart() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (driver, _) = budgeted(harness)
    let (tab, _) = try await opened(driver, "/input", titled: "Input")

    for _ in 0..<6 {
      try takeKeyboardAway(harness)
      _ = try driver.fields(driver.send("press-key", ["key": .string("q")], on: tab))
    }

    try takeKeyboardAway(harness)

    XCTAssertEqual(
      refusal(driver.send("press-key", ["key": .string("q")], on: tab))?.code, .rateLimited)

    driver.budget = ProgramBudgetSource(key: "session:9:9:9", name: "Other", window: 1, pane: 2)

    XCTAssertNil(refusal(driver.send("press-key", ["key": .string("q")], on: tab)))
  }

  // MARK: Tabs

  /// Catches input that goes to a tab the user could not type into, or that selects one. A tab that
  /// another tab covers answers with a structured error, delivers nothing, and stays unselected.
  /// A tab another controller opened is refused as not owned.
  func testInputToAnUnselectedTabReturnsAStructuredErrorAndSendsNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (first, firstTab) = try await opened(driver, "/input", titled: "Input")
    let (_, secondTab) = try await opened(driver, "/other", titled: "OTHER")

    XCTAssertTrue(harness.applet.tab === secondTab)

    for command in [
      ("click", ["x": JSONValue.number(40), "y": .number(50)]),
      ("scroll", ["x": .number(40), "y": .number(50), "delta-y": .number(10)]),
      ("press-key", ["key": .string("a")]), ("type-text", ["text": .string("a")]),
    ] {
      let error = try XCTUnwrap(refusal(driver.send(command.0, command.1, on: first)), command.0)

      XCTAssertEqual(error.code, .failed, command.0)
      XCTAssertTrue(error.message.contains("not selected"), error.message)
    }

    XCTAssertTrue(harness.applet.tab === secondTab, "input never selects a tab")
    let rows = try await log(firstTab)

    XCTAssertEqual(rows.count, 0)

    let stranger = AppletCaller(grant: "connection 2")
    let error = try XCTUnwrap(
      refusal(
        driver.send(
          "press-key", ["key": .string("a")], on: first, as: stranger)))

    XCTAssertEqual(error.code, .notOwned)
  }

  /// Catches input that goes nowhere and says success. A selected tab that no window shows has no
  /// view to receive an event, so every command answers with a structured error.
  func testInputToATabNoWindowShowsReturnsAStructuredError() async throws {
    let harness = try await BrowserHarness.make(hosting: .none, handler: Self.pages)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/input", titled: "Input")

    for command in [
      ("click", ["x": JSONValue.number(40), "y": .number(50)]),
      ("scroll", ["x": .number(40), "y": .number(50), "delta-y": .number(10)]),
      ("press-key", ["key": .string("a")]), ("type-text", ["text": .string("a")]),
    ] {
      let error = try XCTUnwrap(refusal(driver.send(command.0, command.1, on: tab)), command.0)

      XCTAssertEqual(error.code, .failed, command.0)
      XCTAssertTrue(error.message.contains("no window"), error.message)
    }
  }

  /// Catches input that takes the window or the app for itself. A click and a key press move the
  /// keyboard inside the window and nothing more. The window stays what it was, and the app does not
  /// become active. The harness window is never key, so a command that made it key would show here
  /// only where AppKit allows an unordered window to become key.
  func testInputDoesNotMakeTheWindowKeyOrActivateTheApp() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/input", titled: "Input")
    let window = try XCTUnwrap(harness.window)
    let wasActive = NSApp.isActive

    XCTAssertFalse(window.isKeyWindow)

    _ = try driver.fields(click(driver, tab, x: 300, y: 50))
    _ = try driver.fields(driver.send("press-key", ["key": .string("a")], on: tab))

    XCTAssertFalse(window.isKeyWindow)
    XCTAssertEqual(NSApp.isActive, wasActive)
  }

  // MARK: Bounds

  /// Catches a click or a scroll at a point outside the page, which would land on another view, and
  /// a count past a triple click. Each is refused before any event is built, and the page logs none.
  func testAPointOutsideThePageAndAnOverlongInputAreRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")
    let size = owned.webView.bounds.size

    for (x, y) in [(size.width, 10.0), (10.0, size.height), (-1.0, 10.0), (10.0, -1.0)] {
      let error = try XCTUnwrap(refusal(click(driver, tab, x: x, y: y)))

      XCTAssertEqual(error.code, .badArgument, "\(x), \(y)")

      if x >= 0, y >= 0 {
        XCTAssertTrue(error.message.contains("outside the page"), error.message)
      }
    }

    XCTAssertEqual(refusal(click(driver, tab, x: 10, y: 10, count: 4))?.code, .badArgument)
    XCTAssertEqual(refusal(click(driver, tab, x: 10, y: 10, count: 0))?.code, .badArgument)

    XCTAssertEqual(
      refusal(
        driver.send("scroll", ["x": .number(10), "y": .number(10)], on: tab))?.code, .badArgument,
      "a scroll of nothing")
    XCTAssertEqual(
      refusal(
        driver.send(
          "scroll",
          ["x": .number(10), "y": .number(10), "delta-y": .number(TrustedInput.maximumScroll + 1)],
          on: tab))?.code, .badArgument)

    let long = String(repeating: "a", count: TrustedInput.maximumText + 1)
    let error = try XCTUnwrap(
      refusal(driver.send("type-text", ["text": .string(long)], on: tab)))

    XCTAssertEqual(error.code, .badArgument)
    XCTAssertTrue(error.message.contains("longer than"), error.message)

    let atLimit = String(repeating: "a", count: TrustedInput.maximumText)

    XCTAssertNotNil(
      try driver.fields(driver.send("type-text", ["text": .string(atLimit)], on: tab))["events"])

    XCTAssertEqual(
      refusal(driver.send("type-text", ["text": .string("")], on: tab))?.code, .badArgument)
    XCTAssertEqual(
      refusal(driver.send("type-text", ["text": .string("a\u{7}")], on: tab))?.code, .badArgument,
      "a control character")
    XCTAssertEqual(
      refusal(driver.send("press-key", ["key": .string("ab")], on: tab))?.code, .badArgument)

    let rows = try await log(owned).filter {
      ($0[0] as? String) != "keydown" && ($0[0] as? String) != "keyup"
    }

    XCTAssertEqual(rows.count, 0, "no pointer event reached the page: \(types(rows))")
  }

  // MARK: Window keys

  /// Catches a command key that a program can send. A modifier of command is refused with a reason
  /// that names the window and menu keys, and the page receives nothing, so Cmd-W and Cmd-T have no
  /// way in through the command.
  func testACommandKeyIsRefusedAndNeverReachesThePage() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")

    for key in ["w", "t", "q"] {
      let error = try XCTUnwrap(
        refusal(
          driver.send(
            "press-key", ["key": .string(key), "modifiers": .array([.string("command")])],
            on: tab)), key)

      XCTAssertEqual(error.code, .badArgument)
      XCTAssertTrue(error.message.contains("window or menu key"), error.message)
    }

    let rows = try await log(owned)

    XCTAssertEqual(rows.count, 0)
  }

  /// Catches a synthesized key that climbs out of the web view. A key the page leaves unhandled runs
  /// the view's responder chain, so a view above the web view and the window would see it by keyDown
  /// or performKeyEquivalent. Neither sees one, whatever the key is, and the web view takes no key
  /// equivalent for a marked event.
  func testASynthesizedKeyNeverReachesTheWindowOrAViewAboveTheWebView() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")
    let view = try XCTUnwrap(owned.webView as? BrowserWebView)
    let window = RecordingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    let above = RecordingView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))

    window.contentView = above
    above.addSubview(harness.applet.content)

    for (key, modifiers) in [
      ("escape", []), ("down", []), ("left", []), ("f", []), ("tab", ["control"]),
      ("w", ["control"]),
      ("t", ["alt"]), ("q", ["shift", "control"]),
    ] as [(String, [String])] {
      let result = driver.send(
        "press-key", ["key": .string(key), "modifiers": .array(modifiers.map { .string($0) })],
        on: tab)

      XCTAssertNil(refusal(result), key)
    }

    await harness.eventuallyAsync("the keys reach the page") {
      ((try? await self.log(owned)) ?? []).filter { $0.first as? String == "keyup" }.count == 8
    }

    for _ in 0..<500 { await Task.yield() }

    XCTAssertEqual(above.keyDowns, 0, "no view above the web view saw a key")
    XCTAssertEqual(above.equivalents, 0)
    XCTAssertEqual(window.equivalents, 0, "the window's key route never ran")
    XCTAssertEqual(window.keyDowns, 0)

    let command = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "w",
        charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))

    SynthesizedEvents.mark(command)

    XCTAssertFalse(view.performKeyEquivalent(with: command), "the view takes no marked equivalent")

    for _ in 0..<500 { await Task.yield() }

    XCTAssertEqual(window.equivalents, 0, "the view never resends a marked key to the window")
    XCTAssertEqual(above.equivalents, 0)
  }

  // MARK: Gates

  /// Catches a click that does not count as the user's for uniterm's own gates. A link to another
  /// app that the click follows reaches the window's hand-off, which a script's click never does.
  func testASynthesizedClickOnAnAppLinkHandsOffToTheWindow() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/input", titled: "Input")

    _ = try driver.fields(click(driver, tab, x: 25, y: 190))

    await harness.host.until("the window is asked to open the link") {
      harness.host.recording.openedLinks == [URL(string: "mailto:a@example.com")!]
    }
  }

  /// Catches a click on a download link that the gate treats as a page's own. A page may start three
  /// downloads on its own before the pane asks. A user's click is never counted, so five clicks
  /// download five files and ask nothing, and a synthesized one is the same.
  func testASynthesizedClickOnADownloadLinkNeverCountsTowardTheQuestion() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/input", titled: "Input")
    let clicks = DownloadHold.freeLimit + 2

    for number in 1...clicks {
      _ = try driver.fields(click(driver, tab, x: 25, y: 220))

      await harness.eventually("download \(number) lands") {
        harness.files().filter { $0.hasPrefix("file") }.count == number
      }
    }

    XCTAssertEqual(owned.downloadHold.phase, .counting, "the user's click asks no question")
    XCTAssertEqual(
      owned.downloadHold.started, 0,
      "no click counted as a page's own download. Link decisions: \(owned.linkDecisions)")
  }

  /// Catches a click handler's pop-up that the browser blocks. A page may open a window in answer to
  /// a user's click, so a synthesized one opens a tab, which proves the page saw user activation.
  func testASynthesizedClickLetsThePageOpenAPopUp() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/input", titled: "Input")

    XCTAssertEqual(harness.applet.tabCount, 2)

    _ = try driver.fields(click(driver, tab, x: 40, y: 50))

    await harness.host.until("the pop-up tab opens") { harness.applet.tabCount == 3 }
  }
}

/// A view that holds the keyboard. A real one can refuse to give it up, as a field with an invalid
/// entry does.
private final class Elsewhere: NSView {
  var resigns = true

  override var acceptsFirstResponder: Bool { true }

  override func resignFirstResponder() -> Bool { resigns }
}

private final class RecordingView: NSView {
  var keyDowns = 0
  var equivalents = 0

  override func keyDown(with event: NSEvent) {
    keyDowns += 1
    super.keyDown(with: event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    equivalents += 1
    return super.performKeyEquivalent(with: event)
  }
}

private final class RecordingWindow: NSWindow {
  var keyDowns = 0
  var equivalents = 0

  override func keyDown(with event: NSEvent) {
    keyDowns += 1
    super.keyDown(with: event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    equivalents += 1
    return super.performKeyEquivalent(with: event)
  }
}
