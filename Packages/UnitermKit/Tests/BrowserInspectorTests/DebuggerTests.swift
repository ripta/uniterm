import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// How a controller's breakpoints, pauses, evaluation, matched rules, and profiles act on a real web
/// view through the hidden frontend. Each test reads the page's own counter, so a page that paused,
/// resumed, or was never paused shows as a count that stopped or kept going.
@MainActor
final class DebuggerTests: XCTestCase {
  let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(
      available: [
        .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging, .cssRules,
        .profiler,
      ]))

  final class Heard {
    var pauses: [DebugPause] = []
    var notices: [DebugControlNotice] = []
    var ends: [InspectorWatchEnd] = []

    func has(_ notice: DebugControlNotice) -> Bool { notices.contains(notice) }

    var foreign: Int {
      notices.reduce(0) { total, notice in
        if case .foreignPauses(let count) = notice { return total + count }

        return total
      }
    }
  }

  /// The line of `count++`, counting from zero.
  private static let tickLine = 2

  private let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/app.js":
      return .init(headers: [("Content-Type", "text/javascript")], body: Data(debuggerScript.utf8))

    case "/statements":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; debugger; }, 50);</script></body></html>"
      )

    case "/w.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data("setInterval(function () { debugger; }, 20);".utf8))

    case "/w-at-once.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data("setInterval(function () { debugger; }, 1);".utf8))

    case "/worker-at-once":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; }, 50); var w = new Worker(\"/w-at-once.js\");</script></body></html>"
      )

    case "/worker":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; }, 50); var w = new Worker(\"/w.js\");</script></body></html>"
      )

    case "/once.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data("function once() {\n  window.count = 1;\n}\n".utf8))

    case "/once":
      return .html("<html><body><script src=\"/once.js\"></script></body></html>")

    case "/styled":
      return .html(
        "<html><head><style>#a { color: red; margin: 1px !important; }</style></head><body><p id=a>x</p></body></html>"
      )

    case "/busy":
      return .html(
        "<html><body><script>function spin(n) { return n === 0 ? 0 : 1 + spin(n - 1); } setInterval(function () { var t = Date.now(); while (Date.now() - t < 40) { spin(300); } }, 50);</script></body></html>"
      )

    default:
      return .html("<html><body><script src=\"/app.js\"></script></body></html>")
    }
  }

  private func start(
    _ fixture: InspectorFixture, _ heard: Heard, clock: ManualClock = ManualClock(),
    capability: PrivateCapability = .debugging, session: InspectorTabSession? = nil
  ) async throws -> DebugControl {
    try await DebugControl.start(
      on: fixture.webView, gate: gate, capability: capability, session: session, clock: clock,
      onPause: { heard.pauses.append($0) }, onNotice: { heard.notices.append($0) },
      onEnd: { heard.ends.append($0) })
  }

  fileprivate func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  private func count(in webView: WKWebView) async -> Int {
    ((try? await webView.evaluateJavaScript("window.count")) as? NSNumber)?.intValue ?? -1
  }

  /// Whether the page's counter moves within three seconds. A paused page's counter does not.
  fileprivate func runs(_ webView: WKWebView) async -> Bool {
    let before = await count(in: webView)
    let end = Date().addingTimeInterval(3)

    while Date() < end {
      try? await Task.sleep(for: .milliseconds(200))

      if await count(in: webView) > before { return true }
    }

    return false
  }

  private func page(_ server: FixtureServer, _ path: String = "/") async -> InspectorFixture {
    let fixture = InspectorFixture()

    await fixture.load(url: server.url(path))

    return fixture
  }

  /// Starts debugging and sets a breakpoint on the tick line. Returns the breakpoint's number.
  private func armed(_ control: DebugControl, _ server: FixtureServer) throws -> Int {
    try control.enable()

    return try control.setBreakpoint(
      url: server.url("/app.js").absoluteString, urlRegex: nil, line: Self.tickLine, column: nil)
  }

  // MARK: Breakpoints

  /// Catches a breakpoint that never pauses, a pause that carries no frames or no function name,
  /// and a resume that leaves the page paused.
  func testABreakpointPausesTheFrameIsReportedAndResumeRunsThePageAgain() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let heard = Heard()
    let control = try await start(fixture, heard)
    let number = try armed(control, server)

    let paused = await until { !heard.pauses.isEmpty }

    XCTAssertTrue(paused, "\(heard.notices)")

    let pause = try XCTUnwrap(heard.pauses.first)

    XCTAssertEqual(pause.breakpoint, number)
    XCTAssertEqual(pause.frames.first?.function, "tick")
    XCTAssertEqual(pause.frames.first?.line, Self.tickLine)
    XCTAssertTrue(pause.frames.first?.url.hasSuffix("/app.js") ?? false)
    XCTAssertLessThanOrEqual(pause.frames.count, DebugLimits.frames)
    XCTAssertTrue(control.isPaused)

    try control.resume()

    let resumed = await until {
      heard.notices.contains { if case .resumed = $0 { true } else { false } }
    }

    XCTAssertTrue(resumed, "\(heard.notices)")

    try control.removeBreakpoint(number)

    await expectUntil { true }

    await control.stop()

    await expectRuns(fixture.webView)
  }

  /// Catches a pause that lands before the bridge hooks in. The frontend connects its backend while
  /// its document loads, and a page that runs `debugger;` every 50 ms can pause before the bridge is
  /// in. The frontend then handled the pause itself and called `bringToFront`. Its window came up,
  /// and the connect ended as the user's inspector. Each of six connects must succeed, with
  /// the window hidden, and every pause must reach the bridge as a foreign one.
  func testAPageThatPausesAtOnceNeverShowsTheHiddenInspectorWhileItConnects() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    for attempt in 0..<6 {
      let fixture = await page(server, "/statements")
      let heard = Heard()
      let control = try await start(fixture, heard)

      try control.enable()

      let counted = await until { heard.foreign > 0 }

      XCTAssertTrue(counted, "connect \(attempt): \(heard.notices)")
      XCTAssertTrue(heard.pauses.isEmpty, "connect \(attempt)")
      await expectRuns(fixture.webView, "the page stayed paused after connect \(attempt)")

      await control.stop()
    }
  }

  /// Catches a page's own debugger statement pausing it, the frontend's window coming up, and a
  /// foreign pause staying invisible to the controller. The page must keep running, no pause may
  /// reach the controller, and the count of pauses the frontend resumed must be reported.
  func testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server, "/statements")
    let heard = Heard()
    let control = try await start(fixture, heard)

    try control.enable()

    let counted = await until { heard.foreign > 0 }

    XCTAssertTrue(counted, "\(heard.notices)")
    XCTAssertTrue(heard.pauses.isEmpty)
    await expectRuns(fixture.webView, "the page stayed paused")

    await control.stop()
  }

  // MARK: The deadline

  /// Catches a deadline that never fires, one that leaves the page paused, and a recurring breakpoint
  /// that pauses the page again afterward. After the deadline the controller's debugging is off, a
  /// new breakpoint is refused, and the page keeps running over many ticks.
  func testTheDeadlineResumesThePageAndARecurringBreakpointCannotPauseItAgain() async throws {
    let clock = ContinuousClock()
    let began = clock.now

    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let manual = ManualClock()
    let heard = Heard()
    let control = try await start(fixture, heard, clock: manual)

    let started = clock.now

    _ = try armed(control, server)

    await expectUntil({ !heard.pauses.isEmpty }, "\(heard.notices)")

    let paused = clock.now

    manual.advance(by: .seconds(29))

    XCTAssertTrue(control.isPaused)
    XCTAssertFalse(heard.notices.contains { if case .deadline = $0 { true } else { false } })

    manual.advance(by: .seconds(2))

    let recovered = await until {
      heard.notices.contains(.recovered(reason: "deadline"))
    }

    XCTAssertTrue(recovered, "\(heard.notices)")
    XCTAssertTrue(heard.notices.contains { if case .deadline = $0 { true } else { false } })

    let resumed = clock.now
    let pauses = heard.pauses.count

    await expectRuns(fixture.webView, "the page stayed paused after the deadline")

    try? await Task.sleep(for: .milliseconds(600))

    XCTAssertEqual(heard.pauses.count, pauses, "a recurring breakpoint paused the page again")
    XCTAssertFalse(control.isDebugging)
    XCTAssertThrowsError(
      try control.setBreakpoint(url: "x", urlRegex: nil, line: 0, column: nil)
    ) { XCTAssertEqual($0 as? DebugError, .recovered) }

    let settled = clock.now

    // The page is running here, so this read cannot hang.
    let countBefore = await count(in: fixture.webView)

    try control.enable()

    _ = try control.setBreakpoint(
      url: server.url("/app.js").absoluteString, urlRegex: nil, line: Self.tickLine, column: nil)

    let armedAgain = clock.now
    let again = await until { heard.pauses.count > pauses }

    if !again {
      // A page paused in the debugger may never answer, so the read gives up after three seconds.
      let countAfter = await boundedCount(in: fixture.webView, seconds: 3)

      func ms(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Int {
        let parts = (to - from).components

        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
      }

      XCTFail(
        """
        debugging did not start again: notices=\(heard.notices) \
        pauses=\(heard.pauses.count) before=\(pauses) ends=\(heard.ends) \
        isDebugging=\(control.isDebugging) breakpoints=\(control.breakpointCount) \
        count before=\(countBefore) after=\(countAfter.map(String.init) ?? "no answer") \
        stages ms: start=\(ms(began, started)) firstPause=\(ms(started, paused)) \
        deadline=\(ms(paused, resumed)) runsAndSleep=\(ms(resumed, settled)) \
        rearm=\(ms(settled, armedAgain)) lastWait=\(ms(armedAgain, clock.now))
        """)
    }

    await control.stop()
  }

  /// Catches the fallback timer that resumes a page the host forgot. The host's own clock never
  /// moves here, so only the frontend's timer can resume it.
  func testTheFrontendsOwnFallbackResumesAPageWhenTheHostNeverDoes() async throws {
    let saved = InspectorLimits.debugFallback

    InspectorLimits.debugFallback = .seconds(1)

    defer { InspectorLimits.debugFallback = saved }

    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try armed(control, server)

    await expectUntil(
      { heard.notices.contains(.recovered(reason: "fallback")) }, "\(heard.notices)")
    await expectRuns(fixture.webView)

    await control.stop()
  }

  /// Catches a pane Resume that resumes the page but leaves debugging on, so the next tick pauses it
  /// again.
  func testARecoveryForTheUserResumesThePageAndTurnsDebuggingOff() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try armed(control, server)

    await expectUntil { !heard.pauses.isEmpty }

    let confirmed = await control.recover(reason: "user")

    XCTAssertTrue(confirmed)
    XCTAssertTrue(heard.notices.contains(.recovered(reason: "user")))
    XCTAssertFalse(control.isPaused)
    await expectRuns(fixture.webView)

    let pauses = heard.pauses.count

    try? await Task.sleep(for: .milliseconds(400))

    XCTAssertEqual(heard.pauses.count, pauses)

    await control.stop()
  }

  // MARK: Stepping, evaluation, ending

  /// Catches an evaluation that returns an object, one that cannot see the frame's own variables, and
  /// an error that escapes as a failed reply.
  func testEvaluationInAPausedFrameReturnsOnlyPrimitivesAndTags() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try armed(control, server)

    await expectUntil { !heard.pauses.isEmpty }

    var marks = 0

    let number = try await control.evaluate(frame: 0, expression: "count >= 0", activation: .none)

    XCTAssertEqual(number, DebugValue(kind: "boolean", value: "true", size: nil))
    XCTAssertEqual(marks, 0, "an evaluation with no activation marked")

    let activated = try await control.evaluate(
      frame: 0, expression: "1", activation: .forProgram(mark: { marks += 1 }))

    XCTAssertEqual(activated.value, "1")
    XCTAssertEqual(marks, 1, "an evaluation for a program marks once, when it is sent")

    let text = try await control.evaluate(frame: 0, expression: "'a' + 'b'", activation: .none)

    XCTAssertEqual(text, DebugValue(kind: "string", value: "ab", size: nil))

    let object = try await control.evaluate(frame: 0, expression: "document", activation: .none)

    XCTAssertEqual(object.kind, "object")
    XCTAssertTrue(object.value?.contains("HTMLDocument") ?? false, "\(object)")

    let long = try await control.evaluate(
      frame: 0, expression: "'x'.repeat(100000)", activation: .none)

    XCTAssertEqual(long.kind, "string-too-long")
    XCTAssertEqual(long.size, 100_000)

    let thrown = try await control.evaluate(
      frame: 0, expression: "(function () { throw new TypeError('boom') })()", activation: .none)

    XCTAssertEqual(thrown.kind, "error")
    XCTAssertTrue(thrown.value?.contains("boom") ?? false)

    do {
      _ = try await control.evaluate(frame: 99, expression: "1", activation: .none)

      XCTFail("a frame that does not exist was evaluated")
    } catch {
      XCTAssertEqual(error as? DebugError, .noFrame)
    }

    await control.stop()
  }

  /// Catches a refusal named as an ended bridge or as a timeout. The caller counts a refused call
  /// as one the page will not run, and the other two as calls it may still run.
  func testEachFailureOfACallNamesWhetherThePageMayStillRunIt() {
    let cases: [(any Error, DebugError)] = [
      (InspectorError.timedOut, .timedOut), (CancellationError(), .ended),
      (InspectorError.bridgeEnded(.ingressViolation("expired")), .ended),
      (InspectorError.tooManyPending, .busy),
      (InspectorError.protocolError("no"), .refused("the inspector refused the call")),
      (InspectorError.methodRefused("m"), .refused("the inspector refused the call")),
      (InspectorError.targetRefused("t"), .refused("the inspector refused the call")),
      (InspectorError.commandTooLarge(1), .refused("the inspector refused the call")),
    ]

    for (error, expected) in cases {
      XCTAssertEqual(DebugControl.debugError(error), expected, "\(error)")
    }
  }

  /// Catches a step that does not pause again, and one that restarts the deadline.
  func testAStepPausesAgainInTheSameEpisodeWithoutRestartingTheDeadline() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let clock = ManualClock()
    let heard = Heard()
    let control = try await start(fixture, heard, clock: clock)

    _ = try armed(control, server)

    await expectUntil { !heard.pauses.isEmpty }

    clock.advance(by: .seconds(20))

    try control.step(.over)

    await expectUntil(
      { heard.pauses.count >= 2 },
      "the step did not pause again: \(heard.notices) \(state(heard, clock))")
    XCTAssertEqual(heard.pauses[0].episode, heard.pauses[1].episode)

    clock.advance(by: .seconds(11))

    await expectUntil(
      { heard.notices.contains(.recovered(reason: "deadline")) },
      "no deadline recovery: \(heard.notices) \(state(heard, clock))")

    await control.stop()
  }

  /// Catches a deadline counted from when its timer's task first runs instead of from the pause.
  /// That task runs on a later turn of the main actor, so a clock that moved first pushed the
  /// deadline out by as much as it moved. Here the clock passes the deadline inside the pause
  /// callback, before the timer's task can run, and the deadline must still fire.
  func testTheDeadlineCountsFromThePauseEvenWhenItsTimerStartsLate() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let clock = ManualClock()
    let heard = Heard()

    let control = try await DebugControl.start(
      on: fixture.webView, gate: gate, clock: clock,
      onPause: { pause in
        if heard.pauses.isEmpty { clock.advance(by: .seconds(31)) }

        heard.pauses.append(pause)
      },
      onNotice: { heard.notices.append($0) }, onEnd: { heard.ends.append($0) })

    _ = try armed(control, server)

    await expectUntil(
      { heard.notices.contains(.recovered(reason: "deadline")) },
      "no deadline recovery: \(heard.notices) \(state(heard, clock))")

    await control.stop()
  }

  /// Catches a stop that leaves a breakpoint behind or a page paused.
  func testStoppingRemovesTheBreakpointsAndResumesAPausedPage() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server)
    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try armed(control, server)

    await expectUntil { !heard.pauses.isEmpty }

    await control.stop()

    await expectRuns(fixture.webView, "the page stayed paused after stop")

    let pauses = heard.pauses.count

    try? await Task.sleep(for: .milliseconds(400))

    XCTAssertEqual(heard.pauses.count, pauses)
  }

  /// Catches a step that leaves the outermost frame of a page that runs nothing afterward. WebKit
  /// sends no resumed event for a step and no pause either, so the page looked paused for good.
  /// Settling the step must report the page as running, end the 30-second episode so no deadline
  /// recovery fires while the page runs free, and stop treating a later pause of the page's own as
  /// the controller's.
  func testAStepThatNeverPausesAgainSettlesAndEndsTheEpisode() async throws {
    let saved = InspectorLimits.stepSettle

    InspectorLimits.stepSettle = .milliseconds(400)

    defer { InspectorLimits.stepSettle = saved }

    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server, "/once")
    let clock = ManualClock()
    let heard = Heard()
    let control = try await start(fixture, heard, clock: clock)

    try control.enable()

    _ = try control.setBreakpoint(
      url: server.url("/once.js").absoluteString, urlRegex: nil, line: 1, column: nil)

    await expectUntil({
      heard.notices.contains { if case .breakpointResolved = $0 { true } else { false } }
    })
    _ = try? await fixture.webView.evaluateJavaScript("setTimeout(once, 0); 0")
    await expectUntil({ !heard.pauses.isEmpty }, "\(heard.notices)")
    try await Task.sleep(for: .milliseconds(200))

    try control.step(.over)

    await expectUntil({ heard.pauses.count >= 2 }, "the first step did not pause: \(heard.pauses)")

    XCTAssertEqual(heard.pauses.last?.frames.first?.line, 2)

    try await Task.sleep(for: .milliseconds(200))
    try control.step(.over)

    await expectUntil(
      { heard.notices.contains { if case .resumed = $0 { true } else { false } } },
      "the step never settled: \(heard.notices) \(heard.pauses)")

    XCTAssertFalse(control.isPaused)

    try await Task.sleep(for: .milliseconds(900))

    clock.advance(by: .seconds(31))

    try await Task.sleep(for: .milliseconds(500))

    XCTAssertFalse(
      heard.notices.contains { if case .deadline = $0 { true } else { false } },
      "the deadline fired for a page that ran free")
    XCTAssertTrue(control.isDebugging)

    let foreign = heard.foreign
    let pauses = heard.pauses.count

    _ = try? await fixture.webView.evaluateJavaScript("setTimeout(function () { debugger; }, 0); 0")

    await expectUntil({ heard.foreign > foreign }, "a later debugger statement was not counted")

    XCTAssertEqual(heard.pauses.count, pauses, "a later debugger statement paused the controller")

    await control.stop()
  }

  /// Catches a worker pause that lands before the bridge validates its target. The bridge resumed a
  /// worker's pause only once the target was validated, so an earlier one stayed paused, and the
  /// count stopped. A worker that pauses every millisecond pauses before validation on nearly every
  /// connect. Each of four connects must keep counting resumed pauses.
  func testAWorkerThatPausesBeforeValidationIsResumed() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    for attempt in 0..<4 {
      let fixture = await page(server, "/worker-at-once")
      let heard = Heard()
      let control = try await start(fixture, heard)

      try control.enable()

      await expectUntil(
        { heard.foreign >= 5 }, "connect \(attempt): worker pauses stopped: \(heard.notices)")
      XCTAssertTrue(heard.pauses.isEmpty, "connect \(attempt)")

      await control.stop()
    }
  }

  /// Catches a dedicated worker that pauses on a `debugger` statement in a loop and stays paused, and
  /// a resume whose reply is never routed back, which left one callback in the frontend for every
  /// pause. The page keeps running, the pauses are counted, no pause reaches the controller, and
  /// the frontend holds almost no callback at the end.
  func testAWorkerThatPausesInALoopIsResumedAndLeaksNoCallback() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server, "/worker")
    let heard = Heard()
    let shared = InspectorTabSession(view: fixture.webView)
    let control = try await start(fixture, heard, session: shared)

    try control.enable()

    await expectUntil({ heard.foreign >= 5 }, "worker pauses were not counted: \(heard.notices)")
    await expectRuns(fixture.webView, "the page stopped while its worker paused")

    XCTAssertTrue(heard.pauses.isEmpty)

    try await Task.sleep(for: .milliseconds(500))

    let stats = try await shared.live?.session?.client.deliver(["op": "stats"])
    let callbacks = (stats?["ctlCallbacks"] as? NSNumber)?.intValue ?? -1

    XCTAssertTrue((0...6).contains(callbacks), "\(callbacks) callbacks held")

    await control.stop()
  }

  // MARK: Rules and profiles

  func testMatchedRulesReturnForAnElementAndAreCut() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server, "/styled")
    let heard = Heard()
    let control = try await start(fixture, heard, capability: .cssRules)
    let rules = try await control.matchedStyles(selector: "#a")

    let rule = try XCTUnwrap(rules.rules.first { $0.selector == "#a" })

    XCTAssertTrue(rule.properties.contains { $0.name == "color" && $0.value == "red" })
    XCTAssertTrue(rule.properties.contains { $0.name == "margin" && $0.important })
    XCTAssertLessThanOrEqual(rules.rules.count, DebugLimits.cssRules)

    do {
      _ = try await control.matchedStyles(selector: "#missing")

      XCTFail("a selector that matches nothing returned rules")
    } catch {
      XCTAssertEqual(error as? DebugError, .noNode)
    }

    await control.stop()
  }

  /// Catches a profile past the frontend's parse limit that is parsed anyway, and one that fails
  /// with no reason. The limit is lowered to one character, so every profile is past it. A slow
  /// runner takes few samples, and its profile stayed under a limit of 2000. The refusal is a
  /// `too-large` failure that names the message's size.
  func testAProfileMessagePastTheParseLimitIsRefusedWithItsSize() async throws {
    let saved = InspectorLimits.profileParseChars

    InspectorLimits.profileParseChars = 1

    defer { InspectorLimits.profileParseChars = saved }

    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server, "/styled")
    let heard = Heard()
    let control = try await start(fixture, heard, capability: .profiler)

    do {
      _ = try await control.profile(milliseconds: 600) {}

      XCTFail("a profile past the limit was kept")
    } catch NetworkBodyError.tooLarge(let size, _) {
      XCTAssertGreaterThan(size, 1)
    } catch {
      XCTFail("\(error)")
    }

    await control.stop()
  }

  func testAProfileReturnsACompactRecordWithinTheLimit() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = await page(server, "/busy")
    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let begin = Date()
    var stage = "attaching"
    let control: DebugControl
    let body: NetworkBody

    do {
      control = try await start(fixture, heard, capability: .profiler, session: session)
      stage = "starting the profile"
      body = try await control.profile(milliseconds: 600) { stage = "waiting for the profile" }
    } catch {
      let seconds = Date().timeIntervalSince(begin)

      XCTFail(
        "\(stage), after \(seconds) s: \(String(reflecting: error)). "
          + (await answers(fixture.webView, session, heard)))

      return
    }

    XCTAssertLessThanOrEqual(body.data.count, DebugLimits.profileBytes)

    let object = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: body.data) as? [String: Any])

    XCTAssertNotNil(object["frames"] as? [[Any]])
    XCTAssertNotNil(object["samples"] as? [[Any]])

    await control.stop()
  }
}

extension DebuggerTests {
  fileprivate func expectUntil(
    _ condition: @MainActor () -> Bool, _ message: @autoclosure () -> String = ""
  ) async {
    let found = await until(20, condition)

    XCTAssertTrue(found, message())
  }

  /// The pauses by episode, and where the manual clock and its sleeps stood. The deadline's timer
  /// is the only sleep on the clock until a recovery starts.
  fileprivate func state(_ heard: Heard, _ clock: ManualClock) -> String {
    "pauses=\(heard.pauses.map(\.episode)) ends=\(heard.ends) clock=\(clock.now.offset) sleeps=\(clock.sleeping)"
  }

  /// Which side of a stalled inspector still answers. XCTest prints a thrown error's text from
  /// WebKit's cache in place of the error, so a failure needs this to say what stopped.
  fileprivate func answers(
    _ page: WKWebView, _ session: InspectorTabSession, _ heard: Heard
  ) async -> String {
    let live = session.live
    let frontend = live?.session?.frontend
    let pageAnswers = await answers(page)
    let frontendAnswers: Bool? =
      if let frontend { await answers(frontend) } else { nil }

    return "page answers: \(pageAnswers), frontend answers: "
      + (frontendAnswers.map { "\($0)" } ?? "no frontend")
      + ", state: \(live.map { "\($0.state)" } ?? "no connection")"
      + ", ingress: \(session.ingressStats), ends: \(heard.ends), notices: \(heard.notices)"
  }

  private func answers(_ webView: WKWebView) async -> Bool {
    await withCheckedContinuation { continuation in
      var answered = false

      func finish(_ value: Bool) {
        guard !answered else { return }

        answered = true
        continuation.resume(returning: value)
      }

      Task { finish((try? await webView.evaluateJavaScript("1")) != nil) }
      Task {
        try? await Task.sleep(for: .seconds(3))
        finish(false)
      }
    }
  }

  fileprivate func boundedCount(in webView: WKWebView, seconds: Double) async -> Int? {
    await withCheckedContinuation { continuation in
      var answered = false

      func finish(_ value: Int?) {
        guard !answered else { return }

        answered = true
        continuation.resume(returning: value)
      }

      Task { finish(await count(in: webView)) }
      Task {
        try? await Task.sleep(for: .seconds(seconds))
        finish(nil)
      }
    }
  }

  fileprivate func expectRuns(_ webView: WKWebView, _ message: String = "") async {
    let moving = await runs(webView)

    XCTAssertTrue(moving, message)
  }
}

private let debuggerScript = """
  var count = 0;
  function tick() {
    count++;
  }
  setInterval(tick, 50);
  """
