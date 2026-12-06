import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// How a controller's interception and cache control act on a real web view through the hidden
/// frontend. Each test reads the local server's request log, so a request that was held, changed,
/// answered by a mock, failed, or released shows as the number of times the server saw it.
@MainActor
final class NetworkControlTests: XCTestCase {
  let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(
      available: [.inspectorConnection, .consoleEvents, .networkRead, .networkControl]))

  final class Heard {
    var intercepts: [NetworkIntercept] = []
    var notices: [NetworkControlNotice] = []
    var ends: [InspectorWatchEnd] = []

    func intercept(_ path: String, stage: InterceptStage? = nil) -> NetworkIntercept? {
      intercepts.first {
        $0.url.hasSuffix(path) && (stage == nil || $0.stage == stage)
      }
    }
  }

  private let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/x":
      return .init(headers: [("Content-Type", "text/plain")], body: Data("server-x".utf8))

    case "/y":
      return .init(headers: [("Content-Type", "text/plain")], body: Data("server-y".utf8))

    case "/cached":
      return .init(
        headers: [("Content-Type", "text/javascript"), ("Cache-Control", "max-age=3600")],
        body: Data("window.cachedScript = 1;".utf8))

    default:
      return .html("<html><body>page</body></html>")
    }
  }

  private func start(
    _ fixture: InspectorFixture, _ heard: Heard, clock: ManualClock = ManualClock(),
    session: InspectorTabSession? = nil
  ) async throws -> NetworkControl {
    try await NetworkControl.start(
      on: fixture.webView, gate: gate, session: session, clock: clock,
      onIntercept: { heard.intercepts.append($0) }, onNotice: { heard.notices.append($0) },
      onEnd: { heard.ends.append($0) })
  }

  private func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  private func evaluate(_ source: String, in webView: WKWebView) async throws {
    _ = try await webView.evaluateJavaScript("\(source); 0")
  }

  /// Starts a fetch whose outcome lands in `window[name]` as `status:body`, or `error`.
  private func fetch(
    _ path: String, as name: String, options: String = "{}", in webView: WKWebView
  ) async throws {
    try await evaluate(
      "window.\(name) = null; fetch('\(path)', \(options)).then(async r => { window.\(name) = r.status + ':' + await r.text(); }).catch(() => { window.\(name) = 'error'; })",
      in: webView)
  }

  /// Loads `path` as a script element. Only a subresource load reaches the memory cache, which is
  /// the cache the setting controls. Its outcome lands in `window[name]`.
  private func script(_ path: String, as name: String, in webView: WKWebView) async throws {
    try await evaluate(
      "window.\(name) = null; var s = document.createElement('script'); s.src = '\(path)'; s.onload = () => { window.\(name) = 'loaded'; }; s.onerror = () => { window.\(name) = 'error'; }; document.head.appendChild(s)",
      in: webView)
  }

  private func outcome(_ name: String, in webView: WKWebView) async -> String? {
    (try? await webView.evaluateJavaScript("window.\(name)")) as? String
  }

  private func settled(_ name: String, in webView: WKWebView) async -> String? {
    var found: String?

    let end = Date().addingTimeInterval(20)

    while Date() < end {
      if let value = await outcome(name, in: webView) {
        found = value

        break
      }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return found
  }

  /// Adds `rule` and returns once WebKit holds it, since a request that goes out sooner may pass.
  private func arm(_ control: NetworkControl, _ heard: Heard, _ rule: InterceptRule) async throws
    -> Int
  {
    let number = try control.addRule(rule)
    let ready = await until { heard.notices.contains(.ruleReady(rule: number)) }

    XCTAssertTrue(ready, "\(heard.notices)")

    return number
  }

  private func hits(_ server: FixtureServer, _ path: String) -> Int {
    server.requests.filter { $0.path == path }.count
  }

  private func rule(_ server: FixtureServer, _ path: String, stage: InterceptStage = .request)
    -> InterceptRule
  {
    InterceptRule(url: server.url(path).absoluteString, stage: stage)
  }

  /// Gives the server a moment to show a request it should not see. A request that was held takes
  /// no time to be wrong about, so the pause only has to outlast a loopback round trip.
  private func settle() async { try? await Task.sleep(for: .milliseconds(400)) }

  // MARK: Held, continued, changed

  /// Catches a request that goes out while it is held, or one that never goes out after the
  /// answer. A held request is invisible to the server until the controller lets it continue.
  func testAHeldRequestReachesTheServerOnlyAfterItIsAnswered() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    let held = await until { heard.intercept("/x") != nil }

    XCTAssertTrue(held, "\(heard.notices)")

    await settle()

    XCTAssertEqual(hits(server, "/x"), 0)

    let intercept = try XCTUnwrap(heard.intercept("/x"))

    XCTAssertEqual(intercept.stage, .request)
    XCTAssertEqual(intercept.method, "GET")

    try control.answer(intercept.number, with: .proceed)

    let answered = await settled("one", in: fixture.webView)

    XCTAssertEqual(answered, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), 1)

    await control.stop()
  }

  /// Catches a header edit that replaces the request's headers instead of editing them, and an edit
  /// that is ignored. The server must see the added header, miss the removed one, and still see the
  /// headers the controller did not touch.
  func testAModifiedRequestKeepsItsOtherHeadersAndCanChangeItsAddress() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch(
      "/x", as: "one", options: "{headers: {'X-A': '1', 'X-Keep': 'k'}}", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    let first = try XCTUnwrap(heard.intercept("/x"))

    try control.answer(
      first.number,
      with: .modify(
        InterceptEdit(
          url: server.url("/y").absoluteString, setHeaders: ["X-Added": "yes"],
          removeHeaders: ["X-A"])))

    let result = await settled("one", in: fixture.webView)

    XCTAssertEqual(result, "200:server-y")
    XCTAssertEqual(hits(server, "/x"), 0)

    let seen = try XCTUnwrap(server.requests.first { $0.path == "/y" })

    XCTAssertEqual(seen.headers["x-added"], "yes")
    XCTAssertEqual(seen.headers["x-keep"], "k")
    XCTAssertNil(seen.headers["x-a"])
    XCTAssertNotNil(seen.headers["origin"] ?? seen.headers["referer"])

    await control.stop()
  }

  func testAMockAtTheRequestStageNeverReachesTheServer() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    try control.answer(
      try XCTUnwrap(heard.intercept("/x")).number,
      with: .mock(
        InterceptMock(
          status: 418, statusText: "Teapot", mime: "text/plain",
          headers: ["Access-Control-Allow-Origin": "*"], body: Data("mocked".utf8))))

    let result = await settled("one", in: fixture.webView)

    XCTAssertEqual(result, "418:mocked")

    await settle()

    XCTAssertEqual(hits(server, "/x"), 0)

    await control.stop()
  }

  /// A response-stage rule sees the response after the server answered, so the server must have
  /// seen the request exactly once, and the page reads the controller's body.
  func testAMockAtTheResponseStageReplacesWhatTheServerSent() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x", stage: .response))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x", stage: .response) != nil }

    let held = try XCTUnwrap(heard.intercept("/x", stage: .response))

    XCTAssertEqual(held.status, 200)
    XCTAssertEqual(held.mime, "text/plain")
    XCTAssertEqual(hits(server, "/x"), 1)

    XCTAssertThrowsError(try control.answer(held.number, with: .fail(.general))) {
      XCTAssertEqual(
        $0 as? NetworkControlError, .wrongStage("a response cannot be failed, only replaced"))
    }

    try control.answer(
      held.number,
      with: .mock(InterceptMock(status: 200, mime: "text/plain", body: Data("swapped".utf8))))

    let result = await settled("one", in: fixture.webView)

    XCTAssertEqual(result, "200:swapped")
    XCTAssertEqual(hits(server, "/x"), 1)

    await control.stop()
  }

  func testAFailedRequestRejectsInThePageAndNeverReachesTheServer() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    try control.answer(try XCTUnwrap(heard.intercept("/x")).number, with: .fail(.general))

    let result = await settled("one", in: fixture.webView)

    XCTAssertEqual(result, "error")

    await settle()

    XCTAssertEqual(hits(server, "/x"), 0)

    await control.stop()
  }

  /// A rule that is a regular expression picks several addresses, and a rule that was removed picks
  /// none.
  func testARegexRuleAndARemovedRule() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let number = try await arm(
      control, heard,
      InterceptRule(url: "^http://127\\.0\\.0\\.1:\\d+/(x|y)$", stage: .request, regex: true))

    try await fetch("/x", as: "one", in: fixture.webView)
    try await fetch("/y", as: "two", in: fixture.webView)

    let both = await until { heard.intercepts.count == 2 }

    XCTAssertTrue(both, "\(heard.intercepts)")

    for held in heard.intercepts { try control.answer(held.number, with: .proceed) }

    _ = await settled("one", in: fixture.webView)
    _ = await settled("two", in: fixture.webView)

    try control.removeRule(number)

    // The fetch goes out at once. WebKit may still hold it under the rule until the removal lands
    // there, and the host continues it then without telling anyone.
    try await fetch("/x", as: "three", in: fixture.webView)

    let third = await settled("three", in: fixture.webView)

    XCTAssertEqual(third, "200:server-x")
    XCTAssertEqual(heard.intercepts.count, 2)

    await control.stop()
  }

  /// Catches a request held under a rule the host does not hold, which waited out the host's
  /// deadline as if a program could still answer it. WebKit holds a removed rule's requests until
  /// the removal lands there, and the host has given the rule up by then. The test hands the
  /// frontend a rule the host never added, so the request is held under such a rule every time.
  func testARequestHeldUnderARuleTheHostDoesNotHoldContinuesAtOnce() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let keeper = try await NetworkWatch.start(
      on: fixture.webView, gate: gate, session: session, onRecord: { _ in }, onLoss: { _, _ in },
      onEnd: { _ in })
    let control = try await start(fixture, heard, session: session)
    let live = try XCTUnwrap(session.live)

    try await live.controlOperation(
      method: ControlProtocol.addInterception,
      operation: [
        "op": "ctl-rule",
        "rule": [
          "id": 999, "url": server.url("/x").absoluteString, "stage": "request", "regex": false,
          "caseSensitive": true,
        ],
      ])

    try await fetch("/x", as: "orphan", in: fixture.webView)

    let orphan = await settled("orphan", in: fixture.webView)

    XCTAssertEqual(orphan, "200:server-x", "the request continues without the host's deadline")
    XCTAssertTrue(heard.intercepts.isEmpty, "no program is told of it: \(heard.intercepts)")
    XCTAssertEqual(hits(server, "/x"), 1)

    await control.stop()
    await keeper.stop()
  }

  // MARK: The host's deadline

  /// Catches a held request that stays held for good, and a late answer that still lands. The host's
  /// timer runs on the injected clock, so the thirty seconds cost nothing.
  func testAnUnansweredRequestContinuesAtTheDeadlineAndALateAnswerFails() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let clock = ManualClock()
    let control = try await start(fixture, heard, clock: clock)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    let waiting = await until { clock.sleeping == 1 }

    XCTAssertTrue(waiting, "the deadline timer waits on the clock")

    clock.advance(by: .seconds(29))

    await settle()

    XCTAssertEqual(hits(server, "/x"), 0)

    clock.advance(by: .seconds(2))

    let result = await settled("one", in: fixture.webView)

    XCTAssertEqual(result, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), 1)

    let held = try XCTUnwrap(heard.intercept("/x"))

    XCTAssertTrue(heard.notices.contains(.expired(number: held.number)), "\(heard.notices)")

    XCTAssertThrowsError(try control.answer(held.number, with: .proceed)) {
      XCTAssertEqual($0 as? NetworkControlError, .expired)
    }

    XCTAssertThrowsError(
      try control.answer(held.number + 100, with: .proceed))

    await settle()

    XCTAssertEqual(hits(server, "/x"), 1)

    await control.stop()
  }

  func testAnAnsweredRequestCannotBeAnsweredAgain() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    let held = try XCTUnwrap(heard.intercept("/x"))

    try control.answer(held.number, with: .proceed)

    XCTAssertThrowsError(try control.answer(held.number, with: .proceed)) {
      XCTAssertEqual($0 as? NetworkControlError, .answered)
    }

    _ = await settled("one", in: fixture.webView)

    XCTAssertEqual(hits(server, "/x"), 1)

    await control.stop()
  }

  // MARK: Reset

  /// Catches a stop that replays a request, drops it, or leaves the rule in place. A request held
  /// at stop continues once, and a request after stop is not held.
  func testStoppingReleasesAHeldRequestOnceAndRemovesTheRules() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    await control.stop()

    let released = await settled("one", in: fixture.webView)

    XCTAssertEqual(released, "200:server-x")

    await settle()

    XCTAssertEqual(hits(server, "/x"), 1)

    try await fetch("/x", as: "two", in: fixture.webView)

    let after = await settled("two", in: fixture.webView)

    XCTAssertEqual(after, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), 2)
    XCTAssertEqual(heard.intercepts.count, 1)
  }

  /// The user's inspector takes the tab. Cleanup must release the held request without a replay and
  /// remove the rules, and the controller hears that its control ended.
  func testTheUsersInspectorEndsControlAndReleasesWhatWasHeld() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    _ = await until { heard.intercept("/x") != nil }

    try PrivateInspector.attach(to: fixture.webView).inspector.show()

    let ended = await until { !heard.ends.isEmpty }

    XCTAssertTrue(ended)
    XCTAssertEqual(heard.ends.first, .userInspector)

    let released = await settled("one", in: fixture.webView)

    XCTAssertEqual(released, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), 1)

    await control.stop()
  }

  /// A cross-site navigation replaces the page target. Rules apply to the new target, a request the
  /// old target held is gone and reported lost, and a stop afterward still removes the rules.
  func testARuleSurvivesACrossSiteNavigationAndTheOldHoldIsReportedLost() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let other = URL(string: "http://localhost:\(server.port)/")!

    _ = try await arm(
      control, heard,
      InterceptRule(url: "^http://localhost:\\d+/x$", stage: .request, regex: true))

    await fixture.load(url: other)

    let reapplied = await until(30) {
      heard.notices.contains {
        if case .reapplied(let failures) = $0 { failures == 0 } else { false }
      }
    }

    XCTAssertTrue(reapplied, "\(heard.notices)")

    try await fetch("/x", as: "one", in: fixture.webView)

    let held = await until { heard.intercept("/x") != nil }

    XCTAssertTrue(held, "the rule must apply to the replacement target: \(heard.notices)")

    await control.stop()

    let released = await settled("one", in: fixture.webView)

    XCTAssertEqual(released, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), 1)
  }

  // MARK: Bounds

  func testRequestsPastTheHeldLimitContinueAtOnceAndAreCounted() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let extra = 6
    let total = InspectorLimits.maxHeldIntercepts + extra

    _ = try await arm(
      control, heard,
      InterceptRule(url: "^http://127\\.0\\.0\\.1:\\d+/x\\?", stage: .request, regex: true))

    try await evaluate(
      "for (let i = 0; i < \(total); i++) { fetch('/x?n=' + i).catch(() => {}); }",
      in: fixture.webView)

    let overflowed = await until {
      heard.notices.contains {
        if case .lost(let reason, _) = $0 { reason == "intercept-overflow" } else { false }
      }
    }

    XCTAssertTrue(overflowed, "\(heard.notices)")
    XCTAssertEqual(heard.intercepts.count, InspectorLimits.maxHeldIntercepts)

    await settle()

    XCTAssertEqual(server.requests.filter { $0.path == "/x" }.count, extra)

    await control.stop()

    let all = await until { server.requests.filter { $0.path == "/x" }.count == total }

    XCTAssertTrue(all, "every held request must continue once at stop")
  }

  func testTheRuleLimitAndABadPatternAreRefused() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    for index in 0..<InspectorLimits.maxInterceptRules {
      _ = try control.addRule(InterceptRule(url: "http://127.0.0.1/\(index)", stage: .request))
    }

    XCTAssertThrowsError(
      try control.addRule(InterceptRule(url: "http://127.0.0.1/over", stage: .request))
    ) {
      XCTAssertEqual(
        $0 as? NetworkControlError, .tooManyRules(limit: InspectorLimits.maxInterceptRules))
    }

    XCTAssertThrowsError(try control.addRule(InterceptRule(url: "", stage: .request)))

    await control.stop()

    let second = try await start(fixture, heard)
    let bad = try second.addRule(InterceptRule(url: "([", stage: .request, regex: true))

    let failed = await until {
      heard.notices.contains(.ruleFailed(rule: bad, reason: "bad-pattern"))
    }

    XCTAssertTrue(failed, "\(heard.notices)")

    await second.stop()
  }

  // MARK: Cache

  /// Catches a cache switch that does not turn the cache off for the page, and a reset that leaves
  /// it off. The server's request log counts the loads the cache answered.
  func testCacheControlTurnsTheCacheOffAndAStopPutsItBack() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    try await script("/cached", as: "a", in: fixture.webView)
    _ = await settled("a", in: fixture.webView)
    try await script("/cached", as: "b", in: fixture.webView)
    _ = await settled("b", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), 1, "the cache answers the second load")

    try control.setCacheDisabled(true)

    let applied = await until { heard.notices.contains(.cacheReady(disabled: true)) }

    XCTAssertTrue(applied)

    try await script("/cached", as: "c", in: fixture.webView)
    _ = await settled("c", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), 2, "a disabled cache goes to the network")

    try await script("/cached", as: "d", in: fixture.webView)
    _ = await settled("d", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), 3)

    await control.stop()

    try await script("/cached", as: "e", in: fixture.webView)
    _ = await settled("e", in: fixture.webView)

    let afterStop = hits(server, "/cached")

    try await script("/cached", as: "f", in: fixture.webView)
    _ = await settled("f", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), afterStop, "the cache is back once control stops")
  }

  private let disableCachingKey = "com.apple.WebInspector.disable-resource-caching"

  /// Catches a reset that writes `false` over the frontend's own cache setting. The frontend's
  /// setting is its own Disable Caches, which the hidden frontend keeps in memory. A stop hands that
  /// setting back, and never turns the cache on for a frontend that turned it off.
  func testAStopHandsBackTheFrontendsOwnCacheSettingNotFalse() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let keeper = try await NetworkWatch.start(
      on: fixture.webView, gate: gate, session: session, onRecord: { _ in }, onLoss: { _, _ in },
      onEnd: { _ in })
    let control = try await start(fixture, heard, session: session)
    let frontend = try frontendView(of: fixture.webView)

    _ = try await frontend.callAsyncJavaScript(
      "WI.settings.resourceCachingDisabled.value = true; return 1", arguments: [:], in: nil,
      contentWorld: .page)

    // The frontend sends its own setting to the page when the value changes. The page has no
    // signal to wait for, so the loads below are what show whether it arrived.
    try await Task.sleep(for: .milliseconds(300))

    try await script("/cached", as: "a", in: fixture.webView)
    _ = await settled("a", in: fixture.webView)
    try await script("/cached", as: "b", in: fixture.webView)
    _ = await settled("b", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), 2, "the frontend's own Disable Caches applies")

    try control.setCacheDisabled(false)

    let applied = await until { heard.notices.contains(.cacheReady(disabled: false)) }

    XCTAssertTrue(applied)

    try await script("/cached", as: "c", in: fixture.webView)
    _ = await settled("c", in: fixture.webView)
    try await script("/cached", as: "d", in: fixture.webView)
    _ = await settled("d", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), 2, "the controller turned the cache on")

    await control.stop()

    try await script("/cached", as: "e", in: fixture.webView)
    _ = await settled("e", in: fixture.webView)
    try await script("/cached", as: "f", in: fixture.webView)
    _ = await settled("f", in: fixture.webView)

    XCTAssertEqual(hits(server, "/cached"), 4, "the stop returned the user's own setting")

    await keeper.stop()
  }

  // MARK: The frontend's own storage

  /// The way a user's Web Inspector window would write its state: through the visible frontend of a
  /// view, which WebKit builds on the shared default store. `run` executes in that frontend, and
  /// the window closes after.
  private func asTheUser(_ source: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
    let user = InspectorFixture()

    await user.load()

    let inspector = try PrivateInspector.attach(to: user.webView).inspector

    try inspector.show()

    var frontend: WKWebView?

    _ = await until {
      frontend = try? inspector.frontendView()

      return frontend != nil
    }

    let view = try XCTUnwrap(frontend)

    _ = await until { view.url?.scheme == "inspector-resource" && !view.isLoading }

    defer { try? inspector.close() }

    return try await view.callAsyncJavaScript(
      source, arguments: arguments, in: nil, contentWorld: .page)
  }

  /// Catches a hidden frontend that runs on the user's stored state. The value a user's inspector
  /// saved for Disable Caches must not reach a fresh hidden frontend, and the frontend must report
  /// that it runs on storage of its own. Before the frontend had its own storage, a fresh one read
  /// `true` here.
  func testAFreshHiddenFrontendDoesNotApplyTheUsersDisableCaches() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let key = disableCachingKey

    addTeardownBlock { @MainActor in
      _ = try? await self.asTheUser("localStorage.removeItem(key); return 1", ["key": key])
    }

    _ = try await asTheUser("localStorage.setItem(key, 'true'); return 1", ["key": key])

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let frontend = try frontendView(of: fixture.webView)
    let reading = try await frontend.callAsyncJavaScript(
      "return JSON.stringify({value: WI.settings.resourceCachingDisabled.value, stored: localStorage.getItem(key), isolated: window.__unitermStorageIsolated === true, idb: typeof indexedDB})",
      arguments: ["key": key], in: nil, contentWorld: .page)

    let fields = try jsonObject(try XCTUnwrap(reading as? String))

    XCTAssertEqual(fields["value"] as? Bool, false)
    XCTAssertTrue(fields["stored"] is NSNull)
    XCTAssertEqual(fields["isolated"] as? Bool, true)
    XCTAssertEqual(fields["idb"] as? String, "undefined")

    try await script("/cached", as: "a", in: fixture.webView)
    _ = await settled("a", in: fixture.webView)
    try await script("/cached", as: "b", in: fixture.webView)
    _ = await settled("b", in: fixture.webView)

    XCTAssertEqual(
      hits(server, "/cached"), 1, "the page caches, since the user's choice never arrived")

    await control.stop()
  }

  /// Catches the controller's write reaching the user's inspector. A setting the hidden frontend
  /// saves stays in its own memory, so a user's window opened afterward reads the shared store as
  /// it was.
  func testWhatTheHiddenFrontendSavesNeverReachesTheUsersStore() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let key = "com.apple.WebInspector.uniterm-probe-key"

    addTeardownBlock { @MainActor in
      _ = try? await self.asTheUser("localStorage.removeItem(key); return 1", ["key": key])
    }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let frontend = try frontendView(of: fixture.webView)

    _ = try await frontend.callAsyncJavaScript(
      "localStorage.setItem(key, 'hidden'); return 1", arguments: ["key": key], in: nil,
      contentWorld: .page)

    await control.stop()

    let seen = try await asTheUser("return localStorage.getItem(key)", ["key": key])

    XCTAssertTrue(
      seen == nil || seen is NSNull, "the user's store read \(String(describing: seen))")
  }

  /// A user's Local Override on an address is the user's. The hidden frontend holds none of the
  /// user's, so a controller's rule on the same address is accepted and holds the request, and the
  /// override is untouched by the rule and by the stop.
  func testAControllersRuleOnTheUsersOverriddenAddressIsAcceptedAndTheOverrideSurvives()
    async throws
  {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let url = server.url("/x").absoluteString
    let remove = """
      for (let i = 0; i < 40 && WI.networkManager.localResourceOverrides.length === 0; i++) { await new Promise(r => setTimeout(r, 50)); }
      WI.networkManager.localResourceOverrides.filter(o => o.url === url).forEach(o => WI.networkManager.removeLocalResourceOverride(o));
      await new Promise(r => setTimeout(r, 400));
      return 1
      """

    addTeardownBlock { @MainActor in
      _ = try? await self.asTheUser(remove, ["url": url])
    }

    _ = try await asTheUser(
      "WI.networkManager.addLocalResourceOverride(WI.LocalResourceOverride.create(url, 'request', {isCaseSensitive: true, isRegex: false})); await new Promise(r => setTimeout(r, 400)); return 1",
      ["url": url])

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let frontend = try frontendView(of: fixture.webView)
    let count = try await frontend.callAsyncJavaScript(
      "return WI.networkManager.localResourceOverrides.length", arguments: [:], in: nil,
      contentWorld: .page)

    XCTAssertEqual(
      (count as? NSNumber)?.intValue, 0, "the hidden frontend holds none of the user's")

    _ = try await arm(control, heard, rule(server, "/x"))

    try await fetch("/x", as: "one", in: fixture.webView)

    let held = await until { heard.intercept("/x") != nil }

    XCTAssertTrue(held, "\(heard.notices)")
    XCTAssertFalse(heard.notices.contains { if case .ruleFailed = $0 { true } else { false } })

    await control.stop()

    // The frontend restores its overrides from storage a moment after it loads.
    let survived = try await asTheUser(
      "for (let i = 0; i < 40 && WI.networkManager.localResourceOverrides.length === 0; i++) { await new Promise(r => setTimeout(r, 50)); } return WI.networkManager.localResourceOverrides.filter(o => o.url === url).length",
      ["url": url])

    XCTAssertEqual((survived as? NSNumber)?.intValue, 1)
  }

  /// Catches a page that shows the user a window. The frontend enables the debugger when it
  /// connects, so a `debugger` statement would pause the page, bring the frontend to the front, and
  /// end the watch as a user inspector. Measured before the guard: the page stayed paused, the
  /// frontend's window became visible, and the connection went to handed-off. Separate storage did
  /// not change it, since pausing on a debugger statement is the frontend's default.
  func testADebuggerStatementDoesNotPauseAWatchedPageOrShowAWindow() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let frontend = try frontendView(of: fixture.webView)

    // The guard is a command the frontend sends the page after validation. The page has no signal
    // for it, so the statement below is what shows it arrived.
    try await Task.sleep(for: .milliseconds(300))

    _ = try await fixture.webView.evaluateJavaScript(
      "window.after = 0; setTimeout(function () { debugger; window.after = 1; }, 50); 0")

    var after = 0

    for _ in 0..<80 where after == 0 {
      try await Task.sleep(for: .milliseconds(50))

      after = ((try? await fixture.webView.evaluateJavaScript("window.after")) as? Int) ?? 0
    }

    XCTAssertEqual(after, 1, "the page ran past its debugger statement")
    XCTAssertFalse(frontend.window?.isVisible ?? false, "no window appeared")
    XCTAssertTrue(heard.ends.isEmpty, "\(heard.ends)")

    await control.stop()
  }

  /// The same guard across a page-target swap: the new target gets it too.
  func testTheGuardAgainstDebuggerStatementsSurvivesACrossSiteNavigation() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    await fixture.load(url: URL(string: "http://localhost:\(server.port)/")!)

    // A fresh target is validated a moment after the commit, and the guard follows it.
    try await Task.sleep(for: .seconds(1))

    _ = try await fixture.webView.evaluateJavaScript(
      "window.after = 0; setTimeout(function () { debugger; window.after = 1; }, 50); 0")

    var after = 0

    for _ in 0..<80 where after == 0 {
      try await Task.sleep(for: .milliseconds(50))

      after = ((try? await fixture.webView.evaluateJavaScript("window.after")) as? Int) ?? 0
    }

    XCTAssertEqual(after, 1)
    XCTAssertTrue(heard.ends.isEmpty, "\(heard.ends)")

    await control.stop()
  }

  // MARK: Scope

  /// Interception and the cache setting belong to the controller's page. Another view that shares
  /// the website data store, and the pop-up that a page opens, keep their own behavior.
  func testControlDoesNotReachAnotherViewOfTheSameStore() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let configuration = WKWebViewConfiguration()

    configuration.websiteDataStore = fixture.webView.configuration.websiteDataStore

    let sibling = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 300, height: 200), configuration: configuration)

    sibling.load(URLRequest(url: server.url("/")))

    _ = await until { !sibling.isLoading && sibling.url != nil }

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(control, heard, rule(server, "/x"))

    try control.setCacheDisabled(true)

    let applied = await until { heard.notices.contains(.cacheReady(disabled: true)) }

    XCTAssertTrue(applied)

    try await fetch("/x", as: "one", in: sibling)

    let result = await settled("one", in: sibling)

    XCTAssertEqual(result, "200:server-x", "the sibling's request is not held")
    XCTAssertTrue(heard.intercepts.isEmpty)

    try await script("/cached", as: "a", in: sibling)
    _ = await settled("a", in: sibling)
    try await script("/cached", as: "b", in: sibling)
    _ = await settled("b", in: sibling)

    XCTAssertEqual(hits(server, "/cached"), 1, "the sibling's cache is untouched")

    await control.stop()
  }

  // MARK: Memory, matching, and removal

  /// Catches a table of interceptions that only grows. A finished interception is forgotten past
  /// the limit when the host's deadline ends it, and not only when a script answers it. Before the
  /// fix the deadline path never pruned.
  func testInterceptionsTheDeadlineEndsAreForgottenPastTheLimit() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let clock = ManualClock()
    let control = try await start(fixture, heard, clock: clock)

    control.finishedKept = 2

    _ = try await arm(
      control, heard,
      InterceptRule(url: "^http://127\\.0\\.0\\.1:\\d+/x\\?", stage: .request, regex: true))

    for index in 0..<6 {
      try await fetch("/x?n=\(index)", as: "r\(index)", in: fixture.webView)

      let held = await until { heard.intercepts.count == index + 1 }

      XCTAssertTrue(held)

      let waiting = await until { clock.sleeping >= 1 }

      XCTAssertTrue(waiting)

      clock.advance(by: .seconds(31))

      let expired = await until {
        heard.notices.contains(.expired(number: heard.intercepts[index].number))
      }

      XCTAssertTrue(expired)

      _ = await settled("r\(index)", in: fixture.webView)
    }

    XCTAssertLessThanOrEqual(control.rememberedCount, 2)

    await control.stop()
  }

  /// Catches an address that is matched however long the page made it. Past the limit the bridge
  /// does not run the rule, so the request fails open and the frontend continues it.
  func testAnAddressPastTheMatchLimitIsNotHeldAndContinues() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)

    _ = try await arm(
      control, heard,
      InterceptRule(url: "^http://127\\.0\\.0\\.1:\\d+/x\\?", stage: .request, regex: true))

    try await fetch("/x?short=1", as: "a", in: fixture.webView)

    let held = await until { heard.intercepts.count == 1 }

    XCTAssertTrue(held)

    try control.answer(try XCTUnwrap(heard.intercepts.first).number, with: .proceed)

    _ = await settled("a", in: fixture.webView)

    let before = hits(server, "/x")

    try await fetch(
      "/x?long=" + String(repeating: "a", count: InspectorLimits.maxMatchedAddressChars + 100),
      as: "b", in: fixture.webView)

    let result = await settled("b", in: fixture.webView)

    XCTAssertEqual(result, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), before + 1)
    XCTAssertEqual(heard.intercepts.count, 1, "the long address was not held")

    await control.stop()
  }

  /// Catches a removal WebKit refuses that goes unseen. The rule stays in the frontend's table
  /// until WebKit confirms, the controller hears the refusal, and a reset removes it again.
  func testARemovalWebKitRefusesKeepsTheRuleAndIsReported() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let keeper = try await NetworkWatch.start(
      on: fixture.webView, gate: gate, session: session, onRecord: { _ in }, onLoss: { _, _ in },
      onEnd: { _ in })
    let control = try await start(fixture, heard, session: session)
    let url = server.url("/x").absoluteString
    let number = try await arm(control, heard, InterceptRule(url: url, stage: .request))
    let frontend = try frontendView(of: fixture.webView)

    _ = try await frontend.callAsyncJavaScript(
      "await WI.mainTarget.NetworkAgent.removeInterception(url, 'request', true, false); return 1",
      arguments: ["url": url], in: nil, contentWorld: .page)

    try control.removeRule(number)

    let refused = await until {
      heard.notices.contains(.ruleFailed(rule: number, reason: "refused"))
    }

    XCTAssertTrue(refused, "\(heard.notices)")

    let client = try XCTUnwrap(session.live?.session?.client)
    let before = try await client.deliver(["op": "stats"])

    XCTAssertEqual(before["rules"] as? Int, 1, "the rule stays until WebKit confirms")

    await control.stop()

    let after = try await client.deliver(["op": "stats"])

    XCTAssertEqual(after["rules"] as? Int, 0, "a reset removes what is left")

    await keeper.stop()
  }

  // MARK: Caps

  /// Starts a request held at the request stage, with the headers the page chose.
  private func held(
    _ server: FixtureServer, _ fixture: InspectorFixture, _ heard: Heard,
    control: NetworkControl, headers: String = "{}"
  ) async throws -> NetworkIntercept {
    _ = try await arm(control, heard, rule(server, "/x"))

    _ = try await fixture.webView.evaluateJavaScript(
      "window.held = null; fetch('/x', {headers: \(headers)}).then(async r => { window.held = r.status + ':' + await r.text(); }).catch(() => { window.held = 'error'; }); 0"
    )

    let arrived = await until { !heard.intercepts.isEmpty }

    XCTAssertTrue(arrived, "\(heard.notices)")

    return try XCTUnwrap(heard.intercepts.first)
  }

  private func refused(_ work: () throws -> Void) -> NetworkControlError? {
    do { try work() } catch { return error as? NetworkControlError }

    return nil
  }

  /// Catches an answer that gets past the host's caps: a body or post data over 16 KiB, more than
  /// 16 header edits, a header that could split the message, and a status outside 100 to 599. Each
  /// is refused as invalid, and the request is still held afterward and answers normally.
  func testTheHostRefusesAnswersPastItsCapsAndTheRequestStaysHeld() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let intercept = try await held(server, fixture, heard, control: control)
    let over = Data(count: NetworkControlLimits.mockBodyBytes + 1)
    let manyHeaders = Dictionary(
      uniqueKeysWithValues: (0..<(NetworkControlLimits.editedHeaders + 1)).map { ("X-\($0)", "v") })
    let cases: [(String, InterceptAnswer)] = [
      ("mock body", .mock(InterceptMock(status: 200, body: over))),
      ("mock status", .mock(InterceptMock(status: 99))),
      ("mock headers", .mock(InterceptMock(status: 200, headers: manyHeaders))),
      (
        "mock CRLF value", .mock(InterceptMock(status: 200, headers: ["X-A": "a\r\nSet-Cookie: b"]))
      ),
      ("mock bad name", .mock(InterceptMock(status: 200, headers: ["X A": "a"]))),
      (
        "post data",
        .modify(
          InterceptEdit(
            postData: String(repeating: "a", count: NetworkControlLimits.postDataBytes + 1)))
      ),
      ("header edits", .modify(InterceptEdit(setHeaders: manyHeaders))),
      ("CRLF edit", .modify(InterceptEdit(setHeaders: ["X-A": "a\r\nX-B: b"]))),
      ("empty edit", .modify(InterceptEdit())),
      ("bad method", .modify(InterceptEdit(method: "GET /"))),
    ]

    for (name, answer) in cases {
      XCTAssertEqual(
        refused { try control.answer(intercept.number, with: answer) }?.name, "invalid", name)
    }

    XCTAssertEqual(hits(server, "/x"), 0, "no refused answer let the request go")

    try control.answer(intercept.number, with: .proceed)

    let result = await settled("held", in: fixture.webView)

    XCTAssertEqual(result, "200:server-x")

    await control.stop()
  }

  /// The frontend checks every operation again, so a host that sent a bad one is refused there. Each
  /// operation below goes to the frontend directly, past the host's checks.
  func testTheFrontendRefusesWhatTheHostWouldHaveRefused() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let control = try await start(fixture, heard, session: session)
    let intercept = try await held(server, fixture, heard, control: control)
    let id = try XCTUnwrap(control.heldRequestID(of: intercept.number))
    let connection = try XCTUnwrap(session.live)
    let big = Data(count: NetworkControlLimits.mockBodyBytes + 100).base64EncodedString()
    let many = Dictionary(
      uniqueKeysWithValues: (0..<(NetworkControlLimits.editedHeaders + 1)).map { ("X-\($0)", "v") })
    let base: [String: Any] = ["op": "ctl-answer", "id": id]

    func send(_ method: String, _ fields: [String: Any]) async -> String? {
      do {
        try await connection.controlOperation(
          method: method, operation: base.merging(fields) { $1 })

        return nil
      } catch InspectorError.controlRefused(let why) {
        return why
      } catch {
        return "\(error)"
      }
    }

    let mock = ControlProtocol.interceptRequestWithResponse
    let modify = ControlProtocol.interceptWithRequest
    let outcomes = [
      await send(mock, ["action": "mock", "base64": true, "content": big, "status": 200]),
      await send(mock, ["action": "mock", "content": "x", "status": 99]),
      await send(mock, ["action": "mock", "content": "x", "status": 200, "headers": many]),
      await send(
        mock, ["action": "mock", "content": "x", "status": 200, "headers": ["X-A": "a\r\nb"]]),
      await send(mock, ["action": "mock", "content": "x", "status": 200, "headers": ["X A": "b"]]),
      await send(mock, ["action": "mock", "content": "x", "status": 200, "headers": ["X-A": 1]]),
      await send(
        mock, ["action": "mock", "base64": true, "content": "not base64!", "status": 200]),
      await send(modify, ["action": "modify", "setHeaders": many]),
      await send(modify, ["action": "modify", "setHeaders": ["X-A": "a\r\nb"]]),
      await send(modify, ["action": "modify", "removeHeaders": "X-A"]),
      await send(modify, ["action": "modify", "method": "GET /"]),
      await send(
        ControlProtocol.interceptRequestWithError, ["action": "fail", "errorType": "Nope"]),
      await send(ControlProtocol.interceptContinue, ["action": "explode"]),
    ]

    XCTAssertEqual(
      outcomes.map { $0 ?? "accepted" }, Array(repeating: "invalid", count: outcomes.count))

    let stats = try await XCTUnwrap(session.live?.session?.client).deliver(["op": "stats"])

    XCTAssertEqual(stats["held"] as? Int, 1, "no refused operation released it")

    try control.answer(intercept.number, with: .proceed)

    _ = await settled("held", in: fixture.webView)

    await control.stop()
  }

  /// A header edit needs the request's own headers. A request whose headers pass the frontend's
  /// 32 KiB keeps none, so an edit is refused there as headers-unavailable, the controller hears
  /// answer-failed, and the request continues unchanged instead of waiting on a timer.
  func testAHeaderEditOnARequestWithHugeHeadersFailsAndTheRequestContinues() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard)
    let headers =
      "Object.fromEntries(Array.from({length: 60}, (_, i) => ['X-Big-' + i, 'a'.repeat(600)]))"
    let intercept = try await held(server, fixture, heard, control: control, headers: headers)

    try control.answer(intercept.number, with: .modify(InterceptEdit(setHeaders: ["X-A": "1"])))

    let failed = await until {
      heard.notices.contains(
        .answerFailed(number: intercept.number, reason: "headers-unavailable"))
    }

    XCTAssertTrue(failed, "\(heard.notices)")

    let result = await settled("held", in: fixture.webView)

    XCTAssertNotNil(result)
    XCTAssertEqual(hits(server, "/x"), 1, "the request continued once")

    await control.stop()
  }

  // MARK: Ending

  /// Catches a frontend whose own fallback never releases a request, in case the host's timer never
  /// fires. The host's clock stays still here, so only the frontend's timer can release it.
  func testTheFrontendsFallbackReleasesAHeldRequestWhenTheHostNeverDoes() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let original = InspectorLimits.interceptFallback

    InspectorLimits.interceptFallback = .milliseconds(700)

    defer { InspectorLimits.interceptFallback = original }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let control = try await start(fixture, heard, clock: ManualClock())
    let intercept = try await held(server, fixture, heard, control: control)

    let result = await settled("held", in: fixture.webView)

    XCTAssertEqual(result, "200:server-x")
    XCTAssertEqual(hits(server, "/x"), 1)
    XCTAssertTrue(
      heard.notices.contains(.expired(number: intercept.number)), "\(heard.notices)")

    XCTAssertThrowsError(try control.answer(intercept.number, with: .proceed)) {
      XCTAssertEqual($0 as? NetworkControlError, .expired)
    }

    await control.stop()
  }

  /// A reset the frontend never confirms fails the cleanup instead of waiting forever. The
  /// connection ends as cleanup-failed when the cleanup time runs out on the injected clock.
  func testAResetTheFrontendNeverConfirmsEndsAsCleanupFailed() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let clock = ManualClock()
    let log = LinkLog()
    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .inspector, admission: .established, clock: clock,
      makeLink: log.factory)

    _ = try await connection.connect()

    let link = try XCTUnwrap(log.links.first)

    link.cannedAnswers["ctl-reset"] = ["ok": true]

    let ending = Task { await connection.end() }
    let waiting = await until { connection.session?.resetWaiter != nil }

    XCTAssertTrue(waiting)

    clock.advance(by: .seconds(4))

    await ending.value

    XCTAssertEqual(connection.lastCleanup, .failed)
    XCTAssertEqual(connection.state, .ended(.cleanupFailed))

    await connection.close()
  }

  /// A reset the frontend confirms with refused commands also fails the cleanup, since a rule or a
  /// held request may be left behind.
  func testAResetThatReportsFailuresEndsAsCleanupFailed() async throws {
    let server = try await FixtureServer.start(handler: pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let log = LinkLog()
    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .inspector, admission: .established,
      makeLink: log.factory)

    _ = try await connection.connect()

    let link = try XCTUnwrap(log.links.first)

    link.cannedAnswers["ctl-reset"] = ["ok": true]

    let ending = Task { await connection.end() }
    let waiting = await until { connection.session?.resetWaiter != nil }

    XCTAssertTrue(waiting)

    link.forge("ctlReset", ["failures": 2, "continued": 1], on: connection)

    await ending.value

    XCTAssertEqual(connection.lastCleanup, .failed)

    await connection.close()
  }

  // MARK: Registration

  func testTheSessionExpectsEveryInterceptionCommandAndEvent() {
    let names = Set(InspectorExpectations.inspector.commands.map(\.name))

    for method in ControlProtocol.methods { XCTAssertTrue(names.contains(method), method) }

    let events = Set(InspectorExpectations.inspector.events.map(\.name))

    for event in ControlProtocol.events { XCTAssertTrue(events.contains(event), event) }

    XCTAssertFalse(InspectorAdmission.established.admits(method: ControlProtocol.interceptContinue))
    XCTAssertFalse(InspectorAdmission.established.admits(method: ControlProtocol.addInterception))
  }

  func testAFrontendMissingAnInterceptionCommandFailsReadiness() {
    let found = InspectorRegistrations(
      commands: [:], events: [:], registryError: nil
    ).mismatches(against: .networkControl)

    XCTAssertTrue(found.contains { $0.contains(ControlProtocol.interceptRequestWithResponse) })
    XCTAssertTrue(found.contains { $0.contains(ControlProtocol.requestIntercepted) })
  }
}
