import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's console watch against real web views and the hidden inspector, through shared
/// dispatch. Every test names the capability report it runs under, so none reads the bundled
/// compatibility record. WebKit alone shows what a page logs and how it reports an error.
@MainActor
final class BrowserConsoleTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/dedicated.js":
      return .init(
        headers: [("Content-Type", "application/javascript")],
        body: Data("onmessage = function (e) { console.log('worker says ' + e.data); };".utf8))

    case "/shared.js":
      return .init(
        headers: [("Content-Type", "application/javascript")],
        body: Data("onconnect = function () { console.log('shared says hi'); };".utf8))

    case "/sw.js":
      return .init(
        headers: [("Content-Type", "application/javascript")],
        body: Data("console.log('service worker boot');".utf8))

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserConsole,
  ]

  private let console: Set<PrivateCapability> = [.inspectorConnection, .consoleEvents]

  private func make(
    available: Set<PrivateCapability>? = nil, limits: BrowserEventLimits? = nil
  ) async throws -> BrowserHarness {
    var services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available ?? console))

    if let limits { services.eventLimits = limits }

    return try await BrowserHarness.make(services: services, hosting: .window, handler: Self.pages)
  }

  private func controller(_ harness: BrowserHarness, powers: Set<AppletCommandPermission>? = nil)
    -> ControllerDriver
  {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: "connection 1"))

    driver.powers = powers ?? self.powers

    return driver
  }

  private func opened(_ driver: ControllerDriver, _ path: String = "/blank") async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page loads") { !tab.isLoading && tab.currentURL != nil }

    return (reference, tab)
  }

  /// Starts the watch and returns once the bridge reports ready.
  private func watch(_ driver: ControllerDriver, _ tab: String) async throws {
    XCTAssertEqual(
      try driver.fields(driver.send("watch-console", [:], on: tab))["watching"], .bool(true))

    var cursor = 0
    var readError = "none"

    await driver.harness.eventually(
      "the watch is ready. The last failed read of the tab's events was: \(readError)",
      seconds: 40
    ) {
      let batch: (events: [[String: JSONValue]], cursor: Int)

      do {
        batch = try driver.events(on: tab, after: cursor)
      } catch {
        readError = "\(error)"

        return false
      }

      cursor = batch.cursor

      return batch.events.contains {
        $0["kind"] == .string("console-watch") && $0["state"] == .string("ready")
      }
    }
  }

  /// Every event the tab keeps, paged through a reply at a time.
  private func events(
    _ driver: ControllerDriver, _ tab: String, kind: String? = nil
  ) -> [[String: JSONValue]] {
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

  private func texts(_ events: [[String: JSONValue]]) -> [String] {
    events.compactMap {
      if case .string(let text)? = $0["text"] { return text }

      return nil
    }
  }

  /// Runs `source` in the page. Returns why the evaluation failed, or nil when it ran, so a test
  /// that waits on what the page logs can say whether the page ran at all.
  @discardableResult
  private func page(_ owned: BrowserTab, _ source: String) async -> String? {
    do {
      _ = try await owned.webView.evaluateJavaScript(source)

      return nil
    } catch {
      return "\(error)"
    }
  }

  /// What the tab's watch reported, for a failure message: the evaluation's outcome, each
  /// `console-watch` event's state and reason, and how many messages arrived with the newest.
  private func watchReport(
    _ driver: ControllerDriver, _ tab: String, evaluation: String?
  ) -> String {
    let watches = events(driver, tab, kind: "console-watch").map { event in
      let state = event["state"].map { "\($0)" } ?? "no state"
      let reason = event["reason"].map { "\($0)" } ?? "no reason"

      return "\(state)/\(reason)"
    }
    let messages = texts(events(driver, tab, kind: "console-message"))

    return "The page's evaluation \(evaluation.map { "failed: \($0)" } ?? "ran"). "
      + "The watch events were \(watches). \(messages.count) messages arrived, the newest "
      + "\(messages.last ?? "none")."
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  // MARK: Reports

  /// Catches a watch that misses a message, reports an uncaught error as a message, or hands a
  /// script a field the event list does not name or an object handle.
  func testAWatchedTabReportsMessagesAndUncaughtErrors() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    await page(
      owned,
      """
      console.log('hello', {a: 1}, 42);
      console.warn('careful');
      setTimeout(function () { throw new Error('boom'); }, 0);
      Promise.reject(new Error('rejected'));
      0
      """)

    await harness.eventually("the reports arrive") {
      let all = self.texts(self.events(driver, tab))

      return all.contains { $0.contains("boom") } && all.contains { $0.contains("rejected") }
        && all.contains("careful")
    }

    let messages = events(driver, tab, kind: "console-message")
    let errors = events(driver, tab, kind: "uncaught-exception")
    let hello = try XCTUnwrap(messages.first { self.texts([$0]).first?.contains("hello") == true })

    XCTAssertEqual(hello["level"], .string("log"))
    XCTAssertEqual(hello["source"], .string("console-api"))
    XCTAssertEqual(hello["truncated"], .bool(false))
    XCTAssertEqual(hello["args"], .array([.string("hello"), .string("Object"), .string("42")]))
    XCTAssertEqual(
      messages.first { self.texts([$0]) == ["careful"] }?["level"], .string("warning"))
    XCTAssertTrue(texts(errors).contains { $0.contains("boom") })
    XCTAssertTrue(texts(errors).contains { $0.contains("rejected") }, "an unhandled rejection")
    XCTAssertFalse(texts(messages).contains { $0.contains("boom") })

    let allowed: Set<String> = [
      "seq", "kind", "level", "source", "type", "text", "truncated", "bytes", "oversized", "url",
      "line", "column", "args", "args-truncated", "worker", "frames",
    ]

    for event in messages + errors {
      XCTAssertTrue(
        Set(event.keys).isSubset(of: allowed), "\(Set(event.keys).subtracting(allowed))")
    }

    XCTAssertFalse("\(messages)\(errors)".contains("objectId"))
  }

  /// Catches a watch that goes quiet a few seconds after it starts, while the page goes on logging.
  /// WebKit suspends the hidden frontend once the host stops calling into it, and what the page
  /// logs then waits there, with no event to say so. The page logs its age on a timer, and a line
  /// from its ninth second must arrive. Without the host's calls into the frontend, the last to
  /// arrive is from about the fifth.
  ///
  /// Cost: about 10 s of real time. Only a real frontend is suspended, and only after seconds with
  /// no call, so no fake and no shorter run can show it.
  func testAWatchKeepsReportingAfterItsFirstSeconds() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let evaluation = await page(
      owned,
      """
      var began = Date.now();
      setInterval(function () {
        console.log('second ' + Math.floor((Date.now() - began) / 1000));
      }, 200);
      0
      """)

    var arrived = false

    for _ in 0..<30 where !arrived {
      // The harness's window is not on screen, so WebKit would suspend the page too, and it would
      // log nothing. A call into the page keeps it running, as a tab on screen runs. It does not
      // wake the frontend.
      await page(owned, "0")
      try await Task.sleep(for: .seconds(1))

      arrived = texts(events(driver, tab, kind: "console-message")).contains("second 9")
    }

    XCTAssertTrue(arrived, watchReport(driver, tab, evaluation: evaluation))
  }

  /// Catches a tab that reports console lines nobody asked for, or lines from before the watch.
  func testNothingIsReportedBeforeTheWatchOrOnAnUnwatchedTab() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    await page(owned, "console.log('unwatched'); 0")
    try await watch(driver, tab)
    await page(owned, "console.log('watched'); 0")

    await harness.eventually("the watched line arrives") {
      self.texts(self.events(driver, tab, kind: "console-message")).contains("watched")
    }

    XCTAssertFalse(texts(events(driver, tab)).contains("unwatched"))

    let (other, second) = try await opened(driver)

    await page(second, "console.log('no watch here'); 0")

    XCTAssertNil(second.consoleHandle, "no watch exists, so there is nothing to wait for")
    XCTAssertTrue(second.directSettings.isDefault)
    XCTAssertTrue(events(driver, other, kind: "console-message").isEmpty)
  }

  /// Catches text that passes its cap. A long line is cut to 1024 bytes with its size, and a line
  /// past the forward limit arrives with its size only.
  func testALongLineIsCutWithItsSizeAndAHugeOneArrivesAsASize() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    await page(owned, "console.log('a'.repeat(5000)); console.log('b'.repeat(40000)); 0")

    await harness.eventually("both arrive") {
      self.events(driver, tab, kind: "console-message").count >= 2
    }

    let messages = events(driver, tab, kind: "console-message")
    let cut = try XCTUnwrap(messages.first { self.texts([$0]).first?.hasPrefix("aaa") == true })

    XCTAssertEqual(texts([cut]).first?.utf8.count, 1024)
    XCTAssertEqual(cut["truncated"], .bool(true))

    guard case .number(let size)? = cut["bytes"] else { return XCTFail("no size") }

    XCTAssertGreaterThanOrEqual(size, 5000)

    let huge = try XCTUnwrap(messages.first { $0["oversized"] == .bool(true) })

    XCTAssertEqual(texts([huge]), [""])
    XCTAssertEqual(huge["truncated"], .bool(true))

    guard case .number(let hugeSize)? = huge["bytes"] else { return XCTFail("no size") }

    XCTAssertGreaterThanOrEqual(hugeSize, 40000)
  }

  // MARK: Permission

  /// Catches console data that reaches a caller without browser console. A browser read caller sees
  /// navigation and nothing else, and a caller without the permission cannot start a watch.
  func testOnlyACallerHoldingBrowserConsoleSeesConsoleKinds() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    await page(owned, "console.log('secret token'); throw 0; 0")

    await harness.eventually("the line arrives") {
      self.texts(self.events(driver, tab, kind: "console-message")).contains("secret token")
    }

    let reduced = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab,
        holding: [.browserNavigation, .browserRead]))

    guard case .array(let seen)? = reduced["events"], case .array(let kinds)? = reduced["kinds"]
    else { return XCTFail("no events") }

    for event in seen {
      guard case .object(let fields) = event, case .string(let kind)? = fields["kind"] else {
        continue
      }

      XCTAssertFalse(["console-message", "uncaught-exception", "console-watch"].contains(kind))
    }

    XCTAssertFalse(kinds.contains(.string("console-message")))
    XCTAssertFalse("\(reduced)".contains("secret token"))

    let denied = refusal(
      driver.send(
        "watch-console", [:], on: tab, holding: [.browserNavigation, .browserRead]))

    XCTAssertEqual(denied?.code, .permissionMissing)

    let onlyConsole = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab,
        holding: [.browserConsole]))

    XCTAssertTrue("\(onlyConsole)".contains("secret token"))
  }

  /// Catches a command that runs on a build whose capability is off, and one that names no
  /// capability in its error.
  func testTheCommandIsRefusedByNameWhenTheCapabilityIsOff() async throws {
    let harness = try await make(available: [])
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)
    let error = refusal(driver.send("watch-console", [:], on: tab))

    XCTAssertEqual(error?.code, .unsupportedCapability)
    XCTAssertTrue(error?.message.contains("browser/console") == true, error?.message ?? "")
    XCTAssertTrue(owned.directSettings.isDefault)

    let listed = AppletCapabilitySet(
      BrowserCapabilities.shipped.names.union(["browser/console"]))
    let services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: []), capabilities: listed)
    let second = try await BrowserHarness.make(
      services: services, hosting: .window, handler: Self.pages)
    defer { second.stop() }

    let other = controller(second)
    let (reference, again) = try await opened(other)
    let still = refusal(other.send("watch-console", [:], on: reference))

    XCTAssertEqual(
      still?.code, .unsupportedCapability, "a listed name does not override the report")
    XCTAssertTrue(again.directSettings.isDefault)
  }

  /// Catches a program that holds every tab's inspector. At most four watches run at once, the
  /// fifth is refused with busy, and stopping one makes room.
  func testAProgramWatchesAtMostFourTabs() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    var references: [String] = []

    for _ in 0..<5 {
      let (reference, _) = try await opened(driver)

      references.append(reference)
    }

    for reference in references.prefix(4) {
      XCTAssertEqual(
        try driver.fields(driver.send("watch-console", [:], on: reference))["watching"],
        .bool(true))
    }

    XCTAssertEqual(refusal(driver.send("watch-console", [:], on: references[4]))?.code, .busy)

    _ = driver.send("watch-console", ["enabled": .bool(false)], on: references[0])

    XCTAssertEqual(
      try driver.fields(driver.send("watch-console", [:], on: references[4]))["watching"],
      .bool(true))
  }

  // MARK: Volume

  /// Catches a flood that grows the buffer without bound or drops events without counting them.
  func testAFloodOfMessagesDropsTheOldestAndCountsThem() async throws {
    var limits = BrowserEventLimits()

    limits.eventsPerTab = 8

    let harness = try await make(limits: limits)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    await page(owned, "for (var i = 0; i < 100; i++) console.log('line ' + i); 0")

    var dropped = 0.0
    var kept: [[String: JSONValue]] = []

    await harness.eventually("the newest line arrives and the drops are counted") {
      guard
        let reply = try? driver.fields(
          driver.send("next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab)),
        case .number(let count)? = reply["dropped"], case .array(let events)? = reply["events"]
      else { return false }

      dropped = count
      kept = events.compactMap {
        if case .object(let fields) = $0 { return fields }

        return nil
      }

      return self.texts(kept).contains("line 99")
    }

    XCTAssertGreaterThan(dropped, 0)
    XCTAssertLessThanOrEqual(kept.count, 8)
    XCTAssertFalse(texts(kept).contains("line 0"), "the oldest went first")

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/next").absoluteString)], on: tab)

    _ = try await driver.waitFor("navigation-finished", on: tab, after: 0)
  }

  /// Catches a burst past the bridge's limit that vanishes. What the bridge forwards is cut, the
  /// cut is reported with a reason and a running total, and the two never exceed what the page
  /// logged. WebKit's own relay can deliver fewer lines than the page logged, which no one can count.
  func testAFloodPastTheBurstIsCountedAsLost() async throws {
    var limits = BrowserEventLimits()

    limits.eventsPerTab = 4096
    limits.bytesPerTab = 4 * 1024 * 1024
    limits.bytesPerRun = 8 * 1024 * 1024

    let harness = try await make(limits: limits)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let evaluation = await page(
      owned, "for (var i = 0; i < 1500; i++) console.log('flood ' + i); 0")

    var total = 0.0

    await harness.eventually(
      "a loss is reported. \(watchReport(driver, tab, evaluation: evaluation))", seconds: 30
    ) {
      total = 0

      for event in self.events(driver, tab, kind: "console-watch") {
        if event["state"] == .string("lost"), case .number(let number)? = event["total"] {
          total = max(total, number)
        }
      }

      return total > 0
    }

    await harness.eventually(
      "the newest line arrives, which ends the flood. "
        + watchReport(driver, tab, evaluation: evaluation),
      seconds: 30
    ) {
      self.texts(self.events(driver, tab, kind: "console-message")).contains("flood 1499")
    }

    let kept = events(driver, tab, kind: "console-message").count

    for event in events(driver, tab, kind: "console-watch") {
      if event["state"] == .string("lost"), case .number(let number)? = event["total"] {
        total = max(total, number)
      }
    }

    XCTAssertGreaterThan(kept, 0)
    XCTAssertLessThan(kept, 1500)
    XCTAssertLessThanOrEqual(
      kept + Int(total), 1500, "what is kept and what is lost never exceed what was logged")

    let reasons = events(driver, tab, kind: "console-watch").compactMap { $0["reason"] }

    XCTAssertTrue(reasons.contains(.string("rate")))
  }

  // MARK: Workers

  /// Catches a worker report with no worker, and a worker that is not the page's own. A dedicated
  /// worker the page starts reports with its ID. A shared worker and a service worker report
  /// nothing, though they log.
  func testADedicatedWorkerIsTaggedAndSharedAndServiceWorkersReportNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    await page(
      owned,
      """
      window.__w = new Worker('/dedicated.js');
      try { window.__s = new SharedWorker('/shared.js'); } catch (e) {}
      navigator.serviceWorker && navigator.serviceWorker.register('/sw.js').catch(function () {});
      0
      """)

    var pings = 0

    await harness.eventuallyAsync("the worker's line arrives once the watch tracks the worker") {
      pings += 1

      await self.page(owned, "window.__w.postMessage('ping \(pings)'); 0")

      return self.events(driver, tab, kind: "console-message").contains {
        $0["worker"] != nil && self.texts([$0]).first?.contains("worker says ping") == true
      }
    }

    // A line that must not arrive has no completion signal. Shared and service workers run in
    // other processes, and WebKit orders nothing between them and the page, so a bounded wait is
    // the only proof that they stay silent.
    try await Task.sleep(for: .milliseconds(800))

    let all = texts(events(driver, tab, kind: "console-message"))

    XCTAssertFalse(all.contains { $0.contains("shared says") }, "\(all)")
    XCTAssertFalse(all.contains { $0.contains("service worker") }, "\(all)")

    let tagged = events(driver, tab, kind: "console-message").filter { $0["worker"] != nil }

    XCTAssertEqual(
      Set(tagged.compactMap { $0["worker"].flatMap { "\($0)" } }).count, 1, "one worker, one ID")

    guard case .string(let id)? = tagged.first?["worker"] else { return XCTFail("no worker id") }

    XCTAssertLessThanOrEqual(id.utf8.count, 128)
  }

  // MARK: Ending

  /// Catches a watch that outlives its run. The run's end, a new owner, and a lost owner each end
  /// it, and a later controller on the tab sees nothing the old watch caught or catches.
  func testTheRunsEndStopsTheWatchAndANewOwnerSeesNone() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    await page(owned, "console.log('old run'); 0")

    await harness.eventually("the old line arrives") {
      self.texts(self.events(driver, tab, kind: "console-message")).contains("old run")
    }

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(owned.directSettings.isDefault)
    XCTAssertNil(owned.consoleHandle)

    let next = ControllerDriver(harness, grant: AppletCaller(grant: "connection 2"))

    next.powers = powers
    harness.applet.tabOwners[owned.id] = next.grant

    try await watch(next, tab)
    await page(owned, "console.log('after the run'); console.log('marker'); 0")

    await harness.eventually("the new run's marker arrives") {
      self.texts(self.events(next, tab, kind: "console-message")).contains("marker")
    }

    let lines = texts(events(next, tab, kind: "console-message"))

    XCTAssertEqual(
      lines.filter { $0 == "after the run" }.count, 1, "the ended watch also reported: \(lines)")
  }

  func testARevokedControlAndALostOwnerAndAClosedTabEndTheWatch() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (first, one) = try await opened(driver)
    let (second, two) = try await opened(driver)
    let (third, three) = try await opened(driver)

    for reference in [first, second, third] { try await watch(driver, reference) }

    harness.applet.tabOwners[two.id] = nil

    XCTAssertTrue(two.directSettings.isDefault, "a lost owner")
    XCTAssertNil(two.consoleHandle)

    let index = try XCTUnwrap(harness.applet.tabs.firstIndex { $0 === three })

    _ = await harness.applet.closeTab(at: index)

    XCTAssertNil(three.consoleHandle, "a closed tab")

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 99))

    XCTAssertTrue(one.directSettings.isDefault, "a revoked control")
    XCTAssertNil(one.consoleHandle)
  }

  /// Catches a revoke that leaves a waiting read to answer. The wait fails with not-owned, and the
  /// console data kept for the run is gone from the buffer.
  func testARevokedGrantFailsAWaitingReadAndDropsTheBuffer() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    await page(owned, "console.log('kept for the run'); 0")

    await harness.eventually("the line arrives") {
      self.texts(self.events(driver, tab, kind: "console-message")).contains("kept for the run")
    }

    let newest = try driver.events(on: tab, after: 0).cursor
    var answers: [Result<AppletReply, AppletCommandError>] = []
    let waiting = driver.send(
      "next-events", ["cursor": .number(Double(newest)), "timeout-ms": .number(20_000)], on: tab,
      observing: { answers.append($0) })

    XCTAssertNil(waiting, "the call waits")
    XCTAssertEqual(harness.applet.eventHub.waitCount, 1)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertEqual(harness.applet.eventHub.waitCount, 0)
    XCTAssertEqual(answers.count, 1, "exactly one answer")
    XCTAssertEqual(refusal(answers.first)?.code, .notOwned)
    XCTAssertNil(harness.applet.eventHub.log(for: owned.id), "the retained console data is gone")
  }

  /// Catches a view the tab rebuilds mid-run that drops the watch. The new view takes it again.
  func testARebuiltViewTakesTheWatchAgain() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let before = owned.webView

    owned.rebuildAfterRun()

    await harness.host.until("the tab builds a new view") { owned.webView !== before }
    await harness.host.until("the page loads again") { !owned.isLoading && owned.currentURL != nil }

    XCTAssertTrue(owned.directSettings.watchesConsole)

    var count = 0

    await harness.eventuallyAsync("the new view reports a line", seconds: 30) {
      count += 1

      await self.page(owned, "console.log('on the new view \(count)'); 0")

      return self.texts(self.events(driver, tab, kind: "console-message")).contains {
        $0.hasPrefix("on the new view")
      }
    }
  }

  /// Catches a quick off and on that reads the developer extras while the closing watch still has
  /// them on, and so restores them to on after the last stop. The watches open and close one at a
  /// time, so the last stop leaves the page as it was.
  func testStoppingAndStartingAgainEndsWithTheDeveloperExtrasRestored() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    func extras() -> Bool {
      (owned.webView.configuration.preferences.value(forKey: "developerExtrasEnabled") as? Bool)
        ?? true
    }

    XCTAssertFalse(extras())

    try await watch(driver, tab)

    XCTAssertTrue(extras(), "a watch turns the developer extras on")

    _ = driver.send("watch-console", ["enabled": .bool(false)], on: tab)
    _ = driver.send("watch-console", [:], on: tab)

    await harness.eventually("the second watch is ready", seconds: 40) {
      self.events(driver, tab, kind: "console-watch").filter { $0["state"] == .string("ready") }
        .count == 2
    }

    XCTAssertTrue(
      extras(),
      "the second watch turned the extras on again: \(events(driver, tab, kind: "console-watch"))")

    _ = driver.send("watch-console", ["enabled": .bool(false)], on: tab)

    await owned.inspectorChain?.value

    XCTAssertFalse(extras(), "the last stop restores what the page had before the first watch")
  }

  /// Catches a restart that sometimes ends in the user's inspector. The race was between a closing
  /// frontend and the next connect, so the test restarts one watch many times and every restart
  /// must come back ready, with the extras on while it runs and restored after each stop.
  func testManyRestartsAllComeBackReadyAndEveryStopRestoresTheExtras() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    func extras() -> Bool {
      (owned.webView.configuration.preferences.value(forKey: "developerExtrasEnabled") as? Bool)
        ?? true
    }

    try await watch(driver, tab)

    for round in 2...13 {
      _ = driver.send("watch-console", ["enabled": .bool(false)], on: tab)

      _ = driver.send("watch-console", [:], on: tab)

      await harness.eventually("restart \(round) is ready", seconds: 25) {
        self.events(driver, tab, kind: "console-watch").filter { $0["state"] == .string("ready") }
          .count == round
          || self.events(driver, tab, kind: "console-watch").contains {
            $0["state"] == .string("stopped")
          }
      }

      let stops = events(driver, tab, kind: "console-watch").filter {
        $0["state"] == .string("stopped")
      }

      XCTAssertTrue(stops.isEmpty, "restart \(round) ended: \(stops)")

      if !stops.isEmpty { break }

      XCTAssertTrue(extras(), "restart \(round) has the extras on")
    }

    _ = driver.send("watch-console", ["enabled": .bool(false)], on: tab)

    await owned.inspectorChain?.value

    XCTAssertFalse(extras(), "the last stop restores what the page had before the first watch")
  }

  /// Catches a running total that restarts when the watch becomes ready again. A loss counted
  /// before a rebuilt view's watch is ready still counts in the total after it.
  func testTheLostTotalSurvivesARebuiltViewsReady() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)
    owned.recordConsoleLoss(reason: "rate", count: 5)

    let before = owned.webView

    owned.rebuildAfterRun()

    await harness.host.until("the tab builds a new view") { owned.webView !== before }

    await harness.eventually("the new view's watch is ready", seconds: 40) {
      self.events(driver, tab, kind: "console-watch").filter { $0["state"] == .string("ready") }
        .count == 2
    }

    owned.recordConsoleLoss(reason: "rate", count: 2)

    let totals = events(driver, tab, kind: "console-watch").compactMap { event -> Double? in
      guard event["state"] == .string("lost"), case .number(let total)? = event["total"] else {
        return nil
      }

      return total
    }

    XCTAssertEqual(totals, [5, 7])
  }
}
