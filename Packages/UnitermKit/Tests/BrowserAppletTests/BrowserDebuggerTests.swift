import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's breakpoints, pauses, profiles, and matched rules against real web views and the
/// hidden inspector, through shared dispatch. The page's own counter shows whether it ran, so a
/// paused, resumed, or never paused page shows as a count that stopped or kept going.
@MainActor
final class BrowserDebuggerTests: XCTestCase {
  private nonisolated static let script =
    "var count = 0;\nfunction tick() {\n  count++;\n}\nsetInterval(tick, 50);\n"

  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/app.js":
      return .init(headers: [("Content-Type", "text/javascript")], body: Data(script.utf8))

    case "/ticking":
      return .html("<html><body><script src=\"/app.js\"></script></body></html>")

    case "/styled":
      return .html(
        "<html><head><style>#a { color: red; }</style></head><body><p id=a>x</p></body></html>")

    case "/busy":
      return .html(
        "<html><body><script>function spin(n) { return n === 0 ? 0 : 1 + spin(n - 1); } setInterval(function () { var t = Date.now(); while (Date.now() - t < 40) { spin(300); } }, 50);</script></body></html>"
      )

    case "/opens":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; }, 50);</script></body></html>"
      )

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserDebug,
  ]

  private let capabilities: Set<PrivateCapability> = [
    .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging, .cssRules,
    .profiler,
  ]

  private func make(
    available: Set<PrivateCapability>? = nil, clock: ManualClock? = nil
  ) async throws -> BrowserHarness {
    var services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available ?? capabilities))

    if let clock {
      services.debugTiming = InterceptTiming(clock: clock, deadline: .seconds(30))
    }

    return try await BrowserHarness.make(services: services, hosting: .window, handler: Self.pages)
  }

  private func controller(_ harness: BrowserHarness, powers: Set<AppletCommandPermission>? = nil)
    -> ControllerDriver
  {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: "connection 1"))

    driver.powers = powers ?? self.powers

    return driver
  }

  private func opened(_ driver: ControllerDriver, _ path: String = "/ticking") async throws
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

  private func states(_ driver: ControllerDriver, _ tab: String) -> [String] {
    events(driver, tab, kind: "debugger").compactMap {
      if case .string(let state)? = $0["state"] { return state }

      return nil
    }
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  private func count(_ owned: BrowserTab) async -> Int {
    ((try? await owned.webView.evaluateJavaScript("window.count")) as? NSNumber)?.intValue ?? -1
  }

  private func runs(_ owned: BrowserTab) async -> Bool {
    let before = await count(owned)
    let end = Date().addingTimeInterval(3)

    while Date() < end {
      try? await Task.sleep(for: .milliseconds(200))

      if await count(owned) > before { return true }
    }

    return false
  }

  /// Starts debugging, waits for the ready event, and sets a breakpoint on the tick line.
  private func armed(_ driver: ControllerDriver, _ tab: String) async throws -> String {
    _ = try driver.fields(driver.send("watch-debugger", on: tab))

    await driver.harness.eventually("the debugger is ready", seconds: 40) {
      self.states(driver, tab).contains("ready")
    }

    let url = driver.harness.server.url("/app.js").absoluteString
    let reply = try driver.fields(
      driver.send("set-breakpoint", ["url": .string(url), "line": .number(2)], on: tab))

    guard case .string(let reference)? = reply["breakpoint"] else {
      XCTFail("no breakpoint in \(reply)")
      throw AppletCommandError(.failed, "no breakpoint")
    }

    return reference
  }

  private func paused(_ driver: ControllerDriver, _ tab: String, count: Int = 1) async {
    await driver.harness.eventually("the page pauses", seconds: 40) {
      self.events(driver, tab, kind: "debugger-paused").count >= count
    }
  }

  // MARK: Pausing

  /// Catches a pause that reaches no event, an event with no frame or no breakpoint reference, and a
  /// resume that leaves the page paused or the pane's card up.
  func testAControllerSetsABreakpointReadsThePauseAndResumes() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)
    let reference = try await armed(driver, tab)

    await paused(driver, tab)

    let pause = try XCTUnwrap(events(driver, tab, kind: "debugger-paused").first)

    XCTAssertEqual(pause["breakpoint"], .string(reference))
    XCTAssertEqual(pause["reason"], .string("Breakpoint"))
    XCTAssertFalse(
      owned.waitsInItsOwnDialog, "a paused fullscreen page would never be asked about")

    guard case .array(let frames)? = pause["frames"], case .object(let top)? = frames.first else {
      return XCTFail("no frames in \(pause)")
    }

    XCTAssertEqual(top["function"], .string("tick"))
    XCTAssertEqual(top["line"], .number(2))
    XCTAssertTrue(owned.isPausedByDebugger)

    harness.applet.syncPause()

    if case .paused = harness.applet.content.pauseView.mode {
    } else {
      XCTFail("the pane shows no pause card")
    }

    _ = try driver.fields(driver.send("resume", on: tab))

    await harness.eventually("the page resumes", seconds: 40) {
      !self.events(driver, tab, kind: "debugger-resumed").isEmpty
    }

    _ = try driver.fields(
      driver.send("remove-breakpoint", ["breakpoint": .string(reference)], on: tab))
    _ = try driver.fields(driver.send("watch-debugger", ["enabled": .bool(false)], on: tab))

    let moving = await runs(owned)

    XCTAssertTrue(moving)
  }

  /// Catches a deadline that waits on the controller. The controller never reads an event and never
  /// answers, and the host's clock alone resumes the page, removes the breakpoint, and refuses every
  /// later debugger command until the controller starts again.
  func testTheDeadlineAndThePaneWorkWhileTheControllerNeverReadsEvents() async throws {
    let clock = ManualClock()
    let harness = try await make(clock: clock)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await armed(driver, tab)

    await harness.eventually("the tab is paused", seconds: 40) { owned.isPausedByDebugger }

    // The host's timer registers its sleep on the turn after the pause arrives.
    try await Task.sleep(for: .milliseconds(200))

    clock.advance(by: .seconds(31))

    await harness.eventually("the page is released", seconds: 40) { !owned.isPausedByDebugger }

    let moving = await runs(owned)

    XCTAssertTrue(moving, "the page stayed paused after the deadline")

    let afterwards = refusal(
      driver.send("set-breakpoint", ["url": .string("x"), "line": .number(0)], on: tab))

    XCTAssertEqual(afterwards?.code, .notFound)
    XCTAssertTrue(
      afterwards?.message.contains("recovered") == true, "\(String(describing: afterwards))")

    harness.applet.syncPause()

    XCTAssertEqual(harness.applet.content.pauseView.mode, .hidden)

    _ = try driver.fields(driver.send("watch-debugger", on: tab))

    let url = harness.server.url("/app.js").absoluteString
    let again = try driver.fields(
      driver.send("set-breakpoint", ["url": .string(url), "line": .number(2)], on: tab))

    XCTAssertNotNil(again["breakpoint"])

    await harness.eventually("the page pauses again", seconds: 40) { owned.isPausedByDebugger }
  }

  /// Catches a pane Resume that leaves debugging on and a pane Stop that leaves any inspector
  /// feature running.
  func testThePaneResumeEndsDebuggingAndStopEndsEveryInspectorFeature() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await armed(driver, tab)
    await paused(driver, tab)

    owned.resumeFromPane()

    await harness.eventually("the page runs", seconds: 40) { !owned.isPausedByDebugger }

    let moving = await runs(owned)

    XCTAssertTrue(moving)
    XCTAssertTrue(
      owned.directSettings.debugs, "Resume ends debugging for the session, not the tab's hold")

    _ = try await armed2(driver, tab)
    await paused(driver, tab, count: 2)

    owned.stopFromPane()

    XCTAssertFalse(owned.directSettings.debugs)
    XCTAssertTrue(owned.directSettings.isDefault)

    await owned.inspectorChain?.value

    let again = await runs(owned)

    XCTAssertTrue(again)
    XCTAssertTrue(states(driver, tab).contains("stopped"))
  }

  private func armed2(_ driver: ControllerDriver, _ tab: String) async throws -> String {
    _ = try driver.fields(driver.send("watch-debugger", on: tab))

    let url = driver.harness.server.url("/app.js").absoluteString
    let reply = try driver.fields(
      driver.send("set-breakpoint", ["url": .string(url), "line": .number(2)], on: tab))

    return "\(reply)"
  }

  // MARK: Ends

  /// Catches a revoke, a closed tab, and a replaced view that leave the page paused.
  func testEachEndResumesThePausedPage() async throws {
    for end in ["revoke", "close", "replace"] {
      let harness = try await make()
      defer { harness.stop() }

      let driver = controller(harness)
      let (tab, owned) = try await opened(driver)

      _ = try driver.open("/second")
      _ = try await armed(driver, tab)
      await paused(driver, tab)

      switch end {
      case "revoke":
        harness.applet.grantDidEnd(driver.grant)

      case "close":
        _ = await harness.applet.closeTabs(ids: [owned.id])

      default:
        owned.rebuildAfterRun()
      }

      XCTAssertTrue(owned.directSettings.isDefault, end)
      XCTAssertFalse(owned.isPausedByDebugger, end)

      await owned.inspectorChain?.value

      if end == "revoke" {
        let moving = await runs(owned)

        XCTAssertTrue(moving, "the page stayed paused after \(end)")
      }
    }
  }

  /// Catches an evaluation that leaves its effects running in the user's page after the run, and
  /// one that runs page code for a controller that holds no browser script.
  func testEvaluatingInAFrameNeedsBrowserScriptAndTheRunEndRebuildsTheTab() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await armed(driver, tab)
    await paused(driver, tab)

    let debugOnly = controller(harness, powers: [.browserNavigation, .browserRead, .browserDebug])
    let denied = refusal(
      debugOnly.send(
        "evaluate-on-frame", ["frame": .number(0), "expression": .string("1")], on: tab))

    XCTAssertEqual(denied?.code, .permissionMissing)
    XCTAssertTrue(
      denied?.message.contains("browser-script") ?? false, "\(String(describing: denied))")
    XCTAssertFalse(owned.scriptedThisRun, "a refused call marked the tab")

    let view = owned.webView

    _ = try driver.fields(
      driver.send(
        "evaluate-on-frame", ["frame": .number(0), "expression": .string("count = -1000")],
        on: tab))

    XCTAssertTrue(owned.scriptedThisRun)

    harness.applet.grantDidEnd(driver.grant)

    await harness.host.until("the tab is rebuilt") { owned.webView !== view }
  }

  // MARK: Evaluation, rules, profiles

  /// Catches a gesture evaluation that works without browser input, and a result that is not
  /// readable under its handle.
  func testEvaluationInAFrameAndItsGestureNeedBrowserInput() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    _ = try await armed(driver, tab)
    await paused(driver, tab)

    let denied = refusal(
      driver.send(
        "evaluate-on-frame",
        ["frame": .number(0), "expression": .string("1"), "gesture": .bool(true)], on: tab))

    XCTAssertEqual(denied?.code, .permissionMissing)

    let reply = try driver.fields(
      driver.send(
        "evaluate-on-frame", ["frame": .number(0), "expression": .string("count >= 0")], on: tab))

    guard case .string(let handle)? = reply["handle"] else { return XCTFail("\(reply)") }

    await harness.eventually("the result is ready", seconds: 40) {
      self.events(driver, tab, kind: "debugger").contains {
        $0["state"] == .string("result") && $0["handle"] == .string(handle)
      }
    }

    let chunk = try driver.read(handle, offset: 0, on: tab)
    let text = String(decoding: chunk.data ?? Data(), as: UTF8.self)

    XCTAssertTrue(text.contains("\"boolean\"") && text.contains("true"), text)

    let allowed = controller(harness, powers: powers.union([.browserInput]))
    let gesture = try allowed.fields(
      allowed.send(
        "evaluate-on-frame",
        ["frame": .number(0), "expression": .string("1"), "gesture": .bool(true)], on: tab))

    XCTAssertNotNil(gesture["handle"])
  }

  /// Catches a gesture evaluation that gives the page activation and leaves the tab unmarked, and a
  /// plain one that marks it. Only the call that asks for activation names its program.
  func testAGestureEvaluationMarksTheTabForItsProgramAndAPlainOneDoesNot() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness, powers: powers.union([.browserInput]))
    let (tab, owned) = try await opened(driver)

    _ = try await armed(driver, tab)
    await paused(driver, tab)

    func evaluate(_ gesture: Bool) async throws {
      let reply = try driver.fields(
        driver.send(
          "evaluate-on-frame",
          ["frame": .number(0), "expression": .string("1"), "gesture": .bool(gesture)], on: tab))

      guard case .string(let handle)? = reply["handle"] else { return XCTFail("\(reply)") }

      await harness.eventually("the result is ready", seconds: 40) {
        self.events(driver, tab, kind: "debugger").contains {
          $0["state"] == .string("result") && $0["handle"] == .string(handle)
        }
      }
    }

    try await evaluate(false)

    XCTAssertNil(owned.programInput, "a plain evaluation marked the tab")

    try await evaluate(true)

    XCTAssertEqual(owned.programInput?.source, driver.budget)
    XCTAssertEqual(owned.activations.outstanding, 0, "the answered call still counts as on its way")
  }

  func testMatchedRulesAndAProfileAnswerUnderHandles() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (styled, _) = try await opened(driver, "/styled")
    let rules = try driver.fields(
      driver.send("get-matched-styles", ["selector": .string("#a")], on: styled))

    guard case .string(let handle)? = rules["handle"] else { return XCTFail("\(rules)") }

    await harness.eventually("the rules are ready", seconds: 40) {
      self.events(driver, styled, kind: "debugger").contains {
        $0["state"] == .string("result") && $0["handle"] == .string(handle)
      }
    }

    let text = String(
      decoding: try driver.read(handle, offset: 0, on: styled).data ?? Data(), as: UTF8.self)

    XCTAssertTrue(text.contains("color") && text.contains("red"), text)

    let (busy, _) = try await opened(driver, "/busy")
    let started = try driver.fields(
      driver.send("start-profile", ["duration-ms": .number(500)], on: busy))

    guard case .string(let profile)? = started["handle"] else { return XCTFail("\(started)") }

    await harness.eventually("the profile is ready", seconds: 40) {
      self.events(driver, busy, kind: "debugger").contains {
        $0["state"] == .string("result") && $0["handle"] == .string(profile)
      }
    }

    let first = try driver.read(profile, offset: 0, on: busy)

    XCTAssertFalse((first.data ?? Data()).isEmpty)
  }

  func testAHeapSnapshotRefusesAsUnsupportedNamingItsCapability() async throws {
    for available in [capabilities, capabilities.union([.heapSnapshot])] {
      let harness = try await make(available: available)
      defer { harness.stop() }

      let driver = controller(harness)
      let (tab, _) = try await opened(driver)
      let denied = refusal(driver.send("take-heap-snapshot", on: tab))

      XCTAssertEqual(denied?.code, .unsupportedCapability, "\(available)")
      XCTAssertTrue(denied?.message.contains("browser/heap-snapshot") == true)
    }
  }

  // MARK: Scope and permissions

  /// Catches a pause of a page whose pop-up would freeze with it, and a pop-up that appears while
  /// the page is debugged and is left to freeze.
  func testAPageWithAPopupIsNotPausedAndAPopupEndsDebugging() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/opens")

    _ = try driver.fields(driver.send("watch-debugger", on: tab))

    await harness.eventually("the debugger is ready", seconds: 40) {
      self.states(driver, tab).contains("ready")
    }

    _ = try? await owned.webView.evaluateJavaScript("window.open('/second'); 0")

    await harness.eventually("the pop-up ends debugging", seconds: 40) {
      self.states(driver, tab).contains("recovered")
    }

    let denied = refusal(driver.send("watch-debugger", on: tab))

    XCTAssertEqual(denied?.code, .refused)
    XCTAssertTrue(denied?.message.contains("shared-page-group") == true)
  }

  /// Catches a pause allowed because the pop-up chain lost a link. Page A opens pop-up B, and B
  /// opens pop-up C. B closes and is released, so C names no opener and no tab names A. C was born
  /// into A's page group, so a pause of A must still be refused.
  func testAPageWhosePopupChainLostAMiddleTabIsNotPaused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/opens")
    let applet = harness.applet

    _ = try? await owned.webView.evaluateJavaScript("window.open('/opens'); 0")

    await harness.eventually("A's pop-up opens", seconds: 20) {
      applet.tabs.contains { $0.opener === owned }
    }

    weak let middle = applet.tabs.first { $0.opener === owned }
    let middleID = try XCTUnwrap(middle?.id)

    await harness.eventually("B loads", seconds: 20) {
      middle.map { !$0.isLoading && $0.currentURL?.path == "/opens" } ?? false
    }

    _ = try? await middle?.webView.evaluateJavaScript("window.open('/opens'); 0")

    await harness.eventually("B's pop-up opens", seconds: 20) {
      applet.tabs.contains { $0.opener != nil && $0.opener === middle }
    }

    let lastID = try XCTUnwrap(applet.tabs.first { $0.opener != nil && $0.opener === middle }?.id)

    _ = await applet.closeTabs(ids: [middleID])

    await harness.eventually("B is released", seconds: 20) { middle == nil }

    let last = try XCTUnwrap(applet.tabs.first { $0.id == lastID }, "C closed with B")

    XCTAssertNil(last.opener, "C still names an opener, so the test proves nothing")

    let denied = refusal(driver.send("watch-debugger", on: tab))

    XCTAssertEqual(denied?.code, .refused)
    XCTAssertTrue(
      denied?.message.contains("shared-page-group") == true, "\(String(describing: denied))")
  }

  func testOnlyACallerHoldingBrowserDebugDebugsOrSees() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver)
    let reduced = Set([AppletCommandPermission.browserNavigation, .browserRead, .browserScript])

    for name in [
      "watch-debugger", "set-breakpoint", "remove-breakpoint", "pause", "resume", "step",
      "set-pause-on-exceptions", "evaluate-on-frame", "get-matched-styles", "start-profile",
      "stop-profile", "take-heap-snapshot",
    ] {
      let denied = refusal(
        driver.send(
          name,
          [
            "url": .string("x"), "line": .number(0), "breakpoint": .string("b"),
            "kind": .string("over"), "state": .string("all"), "frame": .number(0),
            "expression": .string("1"), "selector": .string("a"), "duration-ms": .number(10),
          ], on: tab, holding: reduced))

      XCTAssertEqual(denied?.code, .permissionMissing, name)
    }

    _ = try await armed(driver, tab)
    await paused(driver, tab)

    let seen = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab, holding: reduced))

    XCTAssertFalse("\(seen)".contains("debugger-paused"))
  }

  func testTheCommandsAreRefusedByNameWhenTheCapabilityIsOff() async throws {
    let harness = try await make(available: [.inspectorConnection, .consoleEvents, .networkRead])
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    for (name, capability) in [
      ("watch-debugger", "browser/debugger"), ("get-matched-styles", "browser/css-rules"),
      ("start-profile", "browser/profiler"),
    ] {
      let denied = refusal(
        driver.send(
          name, ["selector": .string("a"), "duration-ms": .number(10)], on: tab))

      XCTAssertEqual(denied?.code, .unsupportedCapability, name)
      XCTAssertTrue(denied?.message.contains(capability) == true, name)
    }
  }

  // MARK: Queued calls

  /// Catches a call that waits for the debugger to start and is thrown away when the debugger stops
  /// first, such as by the pane's Stop. Its handle must settle with the stop reason, for a matched
  /// rules call and for a profile alike, and a profile's slot must free so a later one may start.
  func testQueuedCallsFailTheirHandlesWhenTheDebuggerStopsBeforeItStarts() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    let rules = try driver.fields(
      driver.send("get-matched-styles", ["selector": .string("body")], on: tab))
    let profile = try driver.fields(
      driver.send("start-profile", ["duration-ms": .number(200)], on: tab))

    guard case .string(let rulesHandle)? = rules["handle"],
      case .string(let profileHandle)? = profile["handle"]
    else { return XCTFail("\(rules) \(profile)") }

    owned.stopFromPane()

    for handle in [rulesHandle, profileHandle] {
      let outcome = try await driver.outcome(of: handle, on: tab)

      guard case .error(let error) = outcome else {
        return XCTFail("the handle \(handle) did not fail: \(outcome)")
      }

      XCTAssertTrue("\(error)".contains("user-stopped"), "\(error)")
    }

    XCTAssertFalse(owned.debug.profiling)

    let seen = events(driver, tab, kind: "debugger").filter { $0["state"] == .string("result") }

    XCTAssertEqual(seen.count, 2, "\(seen)")
    XCTAssertTrue(seen.allSatisfy { $0["error"] == .bool(true) })
  }

  // MARK: The user's own navigation

  /// Catches a user's Reload that stalls on a paused page until the deadline, and a stopped card
  /// that stays over the page the user moved on to. Each of the user's moves, the toolbar's Reload,
  /// Back, and Forward and a typed address, resumes a paused page at once and clears the card.
  func testTheUsersOwnNavigationResumesAPausedPageAndClearsTheStoppedCard() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    _ = try await armed(driver, tab)
    await paused(driver, tab)

    harness.applet.reload()

    await harness.eventually("Reload resumed the page", seconds: 40) { !owned.isPausedByDebugger }

    let moves: [(String, @MainActor () -> Void)] = [
      ("Reload", { harness.applet.reload() }), ("Back", { harness.applet.goBack() }),
      ("Forward", { harness.applet.goForward() }),
      ("a typed address", { owned.load(harness.server.url("/second"), byUser: true) }),
    ]

    for (name, move) in moves {
      owned.debug.stopped = "cleanup-failed"

      move()

      XCTAssertNil(owned.debug.stopped, "\(name) left the stopped card")
    }
  }
}
