import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's interception rules, held requests, and cache setting against real web views and
/// the hidden inspector, through shared dispatch. The server's request log shows how many times a
/// request really went out, so a held, mocked, failed, or released request shows as a count.
@MainActor
final class BrowserNetworkControlTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/x":
      return .init(headers: [("Content-Type", "text/plain")], body: Data("server-x".utf8))

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserNetworkControl,
  ]

  private let capabilities: Set<PrivateCapability> = [
    .inspectorConnection, .consoleEvents, .networkRead, .networkControl,
  ]

  private func make(
    available: Set<PrivateCapability>? = nil, clock: ManualClock? = nil
  ) async throws -> BrowserHarness {
    var services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available ?? capabilities))

    if let clock {
      services.interceptTiming = InterceptTiming(clock: clock, deadline: .seconds(30))
    }

    return try await BrowserHarness.make(services: services, hosting: .window, handler: Self.pages)
  }

  private func controller(_ harness: BrowserHarness) -> ControllerDriver {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: "connection 1"))

    driver.powers = powers

    return driver
  }

  private func opened(_ driver: ControllerDriver, _ path: String = "/blank") async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page loads") { !tab.isLoading && tab.currentURL != nil }

    return (reference, tab)
  }

  private func events(_ driver: ControllerDriver, _ tab: String, kind: String? = nil)
    -> [[String: JSONValue]]
  {
    var all: [[String: JSONValue]] = []
    var cursor = 0

    while let batch = try? driver.events(on: tab, after: cursor) {
      all += batch.events

      if batch.cursor == cursor || batch.events.isEmpty { break }

      cursor = batch.cursor
    }

    guard let kind else { return all }

    return all.filter { $0["kind"] == .string(kind) }
  }

  private func controlStates(_ driver: ControllerDriver, _ tab: String) -> [String] {
    events(driver, tab, kind: "network-control").compactMap {
      if case .string(let state)? = $0["state"] { return state }

      return nil
    }
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  private func hits(_ harness: BrowserHarness, _ path: String) -> Int {
    harness.server.requests.filter { $0.path == path }.count
  }

  /// Adds an exact-address rule at `stage` and returns its reference once the control reports it
  /// ready, since a request sent sooner may pass.
  private func rule(
    _ driver: ControllerDriver, _ tab: String, _ path: String = "/x", stage: String = "request"
  ) async throws -> String {
    let url = driver.harness.server.url(path).absoluteString
    let reply = try driver.fields(
      driver.send("add-interception", ["url": .string(url), "stage": .string(stage)], on: tab))

    guard case .string(let reference)? = reply["rule"] else {
      XCTFail("no rule in \(reply)")
      throw AppletCommandError(.failed, "no rule")
    }

    await driver.harness.eventually("the rule is ready", seconds: 40) {
      self.events(driver, tab, kind: "network-control").contains {
        $0["state"] == .string("rule-ready") && $0["rule"] == .string(reference)
      }
    }

    return reference
  }

  private func fetch(_ owned: BrowserTab, _ path: String, as name: String) async {
    _ = try? await owned.webView.evaluateJavaScript(
      "window.\(name) = null; fetch('\(path)').then(async r => { window.\(name) = r.status + ':' + await r.text(); }).catch(() => { window.\(name) = 'error'; }); 0"
    )
  }

  private func settled(_ owned: BrowserTab, _ name: String) async -> String? {
    let end = Date().addingTimeInterval(30)

    while Date() < end {
      if let value = (try? await owned.webView.evaluateJavaScript("window.\(name)")) as? String {
        return value
      }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return nil
  }

  private func held(
    _ driver: ControllerDriver, _ tab: String, count: Int = 1
  ) async -> [String] {
    await driver.harness.eventually("a request is held", seconds: 40) {
      self.events(driver, tab, kind: "network-intercepted").count >= count
    }

    return events(driver, tab, kind: "network-intercepted").compactMap {
      if case .string(let reference)? = $0["intercept"] { return reference }

      return nil
    }
  }

  // MARK: Holding and answering

  /// Catches a held request that reaches the server before it is answered, an answer that does not
  /// act, and a rule that stays after it is removed. One test walks continue, mock, fail, and the
  /// removal, with the server's count at each step.
  func testAControllerContinuesMocksAndFailsHeldRequests() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)
    let reference = try await rule(driver, tab)

    await fetch(owned, "/x", as: "one")

    var references = await held(driver, tab)

    XCTAssertEqual(hits(harness, "/x"), 0, "a held request is not sent")

    let first = try XCTUnwrap(events(driver, tab, kind: "network-intercepted").first)

    XCTAssertEqual(first["stage"], .string("request"))
    XCTAssertEqual(first["method"], .string("GET"))
    XCTAssertEqual(first["rule"], .string(reference))

    XCTAssertEqual(
      try driver.fields(
        driver.send("continue-request", ["intercept": .string(references[0])], on: tab))[
          "answered"],
      .bool(true))

    let one = await settled(owned, "one")

    XCTAssertEqual(one, "200:server-x")
    XCTAssertEqual(hits(harness, "/x"), 1)

    await fetch(owned, "/x", as: "two")

    references = await held(driver, tab, count: 2)

    _ = try driver.fields(
      driver.send(
        "mock-response",
        [
          "intercept": .string(references[1]), "status": .number(418),
          "headers": .array([.array([.string("Access-Control-Allow-Origin"), .string("*")])]),
          "body": .string("mocked"),
        ], on: tab))

    let two = await settled(owned, "two")

    XCTAssertEqual(two, "418:mocked")
    XCTAssertEqual(hits(harness, "/x"), 1, "a mock never reaches the server")

    await fetch(owned, "/x", as: "three")

    references = await held(driver, tab, count: 3)

    _ = try driver.fields(
      driver.send("fail-request", ["intercept": .string(references[2])], on: tab))

    let three = await settled(owned, "three")

    XCTAssertEqual(three, "error")
    XCTAssertEqual(hits(harness, "/x"), 1)

    XCTAssertNil(
      driver.error(driver.send("remove-interception", ["rule": .string(reference)], on: tab)))

    await fetch(owned, "/x", as: "four")

    let four = await settled(owned, "four")

    XCTAssertEqual(four, "200:server-x")
    XCTAssertEqual(events(driver, tab, kind: "network-intercepted").count, 3)
  }

  /// Catches an answer that edits a held request wrongly: a header added and one removed, and the
  /// address changed, all on top of the headers the request already had.
  func testAContinueCanEditHeadersAndTheAddress() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await rule(driver, tab)

    _ = try? await owned.webView.evaluateJavaScript(
      "window.one = null; fetch('/x', {headers: {'X-A': '1', 'X-Keep': 'k'}}).then(async r => { window.one = r.status + ':' + await r.text(); }); 0"
    )

    let references = await held(driver, tab)

    _ = try driver.fields(
      driver.send(
        "continue-request",
        [
          "intercept": .string(references[0]),
          "url": .string(harness.server.url("/y").absoluteString),
          "set-headers": .array([.array([.string("X-Added"), .string("yes")])]),
          "remove-headers": .array([.string("X-A")]),
        ], on: tab))

    let one = await settled(owned, "one")

    XCTAssertTrue(
      one?.hasPrefix("200:") == true && one?.contains("Y") == true, "\(String(describing: one))")
    XCTAssertEqual(hits(harness, "/x"), 0)

    let seen = try XCTUnwrap(harness.server.requests.first { $0.path == "/y" })

    XCTAssertEqual(seen.headers["x-added"], "yes")
    XCTAssertEqual(seen.headers["x-keep"], "k")
    XCTAssertNil(seen.headers["x-a"])
  }

  /// Catches a deadline the script can extend or a late answer that lands. The host's clock is the
  /// test's, so the thirty seconds cost nothing.
  func testAnUnansweredRequestContinuesAtTheDeadlineAndALateAnswerIsRefused() async throws {
    let clock = ManualClock()
    let harness = try await make(clock: clock)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await rule(driver, tab)

    await fetch(owned, "/x", as: "one")

    let references = await held(driver, tab)

    await harness.eventually("the deadline timer waits on the clock") { clock.sleeping == 1 }

    clock.advance(by: .seconds(29))

    // A negative proof: nothing signals that a request did not go out, so a loopback round trip's
    // worth of time is what makes the zero below mean something.
    try await Task.sleep(for: .milliseconds(300))

    XCTAssertEqual(hits(harness, "/x"), 0)

    clock.advance(by: .seconds(2))

    let one = await settled(owned, "one")

    XCTAssertEqual(one, "200:server-x")
    XCTAssertEqual(hits(harness, "/x"), 1)

    await harness.eventually("the controller hears it expired", seconds: 30) {
      self.events(driver, tab, kind: "network-control").contains {
        $0["state"] == .string("expired") && $0["intercept"] == .string(references[0])
      }
    }

    let late = refusal(
      driver.send("continue-request", ["intercept": .string(references[0])], on: tab))

    XCTAssertEqual(late?.code, .notFound)
    XCTAssertTrue(late?.message.contains("expired") == true, "\(String(describing: late))")

    // A negative proof, as above: a late answer that sent a second request would show within a
    // loopback round trip.
    try await Task.sleep(for: .milliseconds(300))

    XCTAssertEqual(hits(harness, "/x"), 1, "the late answer sent nothing")
  }

  // MARK: Stale references

  /// Catches a reference that works where it should not: twice, from another grant, from before a
  /// view was rebuilt, and invented. Each is refused, and the server sees each request once.
  func testEveryStaleReferenceIsRefusedAndNothingIsReplayed() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await rule(driver, tab)

    await fetch(owned, "/x", as: "one")

    let references = await held(driver, tab)
    let reference = references[0]

    XCTAssertEqual(
      refusal(driver.send("continue-request", ["intercept": .string("\(tab)/i999")], on: tab))?
        .code,
      .notFound, "an invented reference")

    let other = ControllerDriver(harness, grant: AppletCaller(grant: "connection 2"))

    other.powers = powers

    XCTAssertEqual(
      refusal(other.send("continue-request", ["intercept": .string(reference)], on: tab))?.code,
      .notOwned, "another grant on the owner's tab")

    let (mine, _) = try await opened(other, "/other")

    XCTAssertEqual(
      refusal(other.send("continue-request", ["intercept": .string(reference)], on: mine))?.code,
      .notFound, "another grant on its own tab")

    _ = try driver.fields(
      driver.send("continue-request", ["intercept": .string(reference)], on: tab))

    let twice = refusal(driver.send("continue-request", ["intercept": .string(reference)], on: tab))

    XCTAssertEqual(twice?.code, .notFound, "answered twice")

    _ = await settled(owned, "one")

    await fetch(owned, "/x", as: "two")

    let again = await held(driver, tab, count: 2)

    owned.rebuildAfterRun()

    await harness.eventually("control ends with the view", seconds: 40) {
      self.controlStates(driver, tab).contains("stopped")
    }

    XCTAssertEqual(
      refusal(driver.send("continue-request", ["intercept": .string(again[1])], on: tab))?.code,
      .notFound, "after the view was rebuilt")

    let settledHits = hits(harness, "/x")

    // A negative proof: a replay of the released request would arrive within this window.
    try await Task.sleep(for: .milliseconds(500))

    XCTAssertLessThanOrEqual(settledHits, 2, "the held request continued at most once")
    XCTAssertEqual(hits(harness, "/x"), settledHits, "nothing was replayed")

    let stop = try XCTUnwrap(
      events(driver, tab, kind: "network-control").last {
        $0["state"] == .string("stopped")
      })

    XCTAssertEqual(stop["reason"], .string("view-replaced"))
    XCTAssertTrue(owned.directSettings.isDefault)
  }

  // MARK: Ending

  /// Catches a revoke that leaves a request held, a rule in place, or control running. The held
  /// request is released once and never replayed, and a request after the revoke is not held.
  func testARevokedGrantReleasesTheHeldRequestOnceAndRemovesTheRules() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await rule(driver, tab)

    await fetch(owned, "/x", as: "one")

    _ = await held(driver, tab)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(owned.directSettings.isDefault)

    let one = await settled(owned, "one")

    XCTAssertEqual(one, "200:server-x")

    // A negative proof: a replay of the released request would arrive within this window.
    try await Task.sleep(for: .milliseconds(500))

    XCTAssertEqual(hits(harness, "/x"), 1)

    await fetch(owned, "/x", as: "two")

    let two = await settled(owned, "two")

    XCTAssertEqual(two, "200:server-x")
    XCTAssertEqual(hits(harness, "/x"), 2)
  }

  /// Catches a closed tab that leaves a request held or control running. Closing the tab ends
  /// control, the held request is released at most once, and nothing is replayed afterward.
  func testClosingATabWithAHeldRequestEndsControlWithoutAReplay() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try driver.open("/second")
    _ = try await rule(driver, tab)

    await fetch(owned, "/x", as: "one")

    _ = await held(driver, tab)

    let closed = await harness.applet.closeTabs(ids: [owned.id])

    XCTAssertEqual(closed, .closed)
    XCTAssertTrue(owned.directSettings.isDefault)
    XCTAssertNil(owned.networkControl.handle)

    await owned.inspectorChain?.value

    let afterClose = hits(harness, "/x")

    // A negative proof: a replay of the released request would arrive within this window.
    try await Task.sleep(for: .milliseconds(500))

    XCTAssertLessThanOrEqual(afterClose, 1, "released at most once")
    XCTAssertEqual(hits(harness, "/x"), afterClose, "nothing was replayed")
  }

  // MARK: Permissions and capabilities

  func testOnlyACallerHoldingBrowserNetworkControlControlsOrSees() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await rule(driver, tab)

    await fetch(owned, "/x", as: "one")

    _ = await held(driver, tab)

    let reduced = [AppletCommandPermission.browserNavigation, .browserRead, .browserScript]

    for name in [
      "add-interception", "remove-interception", "continue-request", "mock-response",
      "fail-request", "set-cache-disabled", "set-network-throttle",
    ] {
      let denied = refusal(
        driver.send(
          name,
          [
            "url": .string("x"), "rule": .string("r"), "intercept": .string("i"),
            "status": .number(200),
          ],
          on: tab, holding: Set(reduced)))

      XCTAssertEqual(denied?.code, .permissionMissing, name)
    }

    let seen = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab,
        holding: Set(reduced)))

    XCTAssertFalse("\(seen)".contains("network-intercepted"))
    XCTAssertFalse("\(seen)".contains("network-control"))
  }

  func testTheCommandsAreRefusedByNameWhenTheCapabilityIsOff() async throws {
    let harness = try await make(available: [.inspectorConnection, .consoleEvents, .networkRead])
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver)
    let denied = refusal(
      driver.send("add-interception", ["url": .string("http://x.test/")], on: tab))

    XCTAssertEqual(denied?.code, .unsupportedCapability)
    XCTAssertTrue(denied?.message.contains("browser/network-control") == true)
  }

  /// Throttling has no command in this WebKit's inspector protocol. The command stays in the schema
  /// and refuses by name, whether or not a set lists the capability.
  func testThrottlingRefusesAsUnsupportedNamingItsCapability() async throws {
    for available in [capabilities, capabilities.union([.networkThrottle])] {
      let harness = try await make(available: available)
      defer { harness.stop() }

      let driver = controller(harness)
      let (tab, _) = try await opened(driver)
      let denied = refusal(
        driver.send("set-network-throttle", ["latency-ms": .number(200)], on: tab))

      XCTAssertEqual(denied?.code, .unsupportedCapability, "\(available)")
      XCTAssertTrue(denied?.message.contains("browser/network-throttle") == true)
    }
  }

  // MARK: Limits

  func testTheRuleLimitAndTheSharedInspectorLimit() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    for index in 0..<NetworkControlLimits.rules {
      _ = try driver.fields(
        driver.send("add-interception", ["url": .string("http://x.test/\(index)")], on: tab))
    }

    let over = refusal(
      driver.send("add-interception", ["url": .string("http://x.test/over")], on: tab))

    XCTAssertEqual(over?.code, .busy)

    for index in 0..<3 {
      let (extra, _) = try await opened(driver, "/extra\(index)")

      _ = try driver.fields(
        driver.send("add-interception", ["url": .string("http://x.test/")], on: extra))
    }

    let (fifth, _) = try await opened(driver, "/fifth")
    let refused = refusal(
      driver.send("add-interception", ["url": .string("http://x.test/")], on: fifth))

    XCTAssertEqual(refused?.code, .busy)
    XCTAssertTrue(refused?.message.contains("hidden inspector") == true)
  }
}
