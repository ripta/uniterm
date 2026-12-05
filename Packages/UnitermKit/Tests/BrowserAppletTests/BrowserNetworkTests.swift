import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's network watch and body reads against real web views and the hidden inspector,
/// through shared dispatch. Every test names the capability report it runs under, so none reads the
/// bundled compatibility record. The server's request log shows that no body is ever fetched twice.
@MainActor
final class BrowserNetworkTests: XCTestCase {
  private nonisolated static let big: Data = {
    var data = Data(count: NetworkLimits.bodyBytes)

    for index in 0..<data.count { data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }

    return data
  }()

  /// A body small enough to move in a few chunks. The budget test scales the run's limit to it.
  private nonisolated static let part = Data(big.prefix(256 * 1024))

  private nonisolated static let overText = Data(
    repeating: 0x61, count: NetworkLimits.textBodyBytes + 1)

  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/hello.txt":
      return .init(
        headers: [("Content-Type", "text/plain"), ("X-Reply", "yes")], body: Data("hello body".utf8)
      )

    case "/over.txt":
      return .init(headers: [("Content-Type", "text/plain")], body: overText)

    case let path where path.hasPrefix("/part"):
      return .init(headers: [("Content-Type", "application/octet-stream")], body: part)

    case let path where path.hasPrefix("/big"):
      return .init(headers: [("Content-Type", "application/octet-stream")], body: big)

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserNetworkRead, .browserConsole,
  ]

  private let network: Set<PrivateCapability> = [
    .inspectorConnection, .consoleEvents, .networkRead,
  ]

  private func make(
    available: Set<PrivateCapability>? = nil, limits: ResultLimits = .live
  ) async throws -> BrowserHarness {
    var services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available ?? network))

    services.resultLimits = limits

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

  private func watch(_ driver: ControllerDriver, _ tab: String, ready: Int = 1) async throws {
    XCTAssertEqual(
      try driver.fields(driver.send("watch-network", [:], on: tab))["watching"], .bool(true))

    await driver.harness.eventually("the watch is ready", seconds: 40) {
      self.events(driver, tab, kind: "network-watch").filter { $0["state"] == .string("ready") }
        .count >= ready
    }
  }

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

  private func page(_ owned: BrowserTab, _ source: String) async {
    _ = try? await owned.webView.evaluateJavaScript(source)
  }

  /// Loads `path` from the page and returns the reference its finished event carries.
  private func load(_ driver: ControllerDriver, _ tab: String, _ owned: BrowserTab, _ path: String)
    async throws -> String
  {
    await page(owned, "fetch('\(path)').then(r => r.arrayBuffer()); 0")

    var reference: String?

    await driver.harness.eventually("\(path) finishes", seconds: 40) {
      reference = Self.finishedReference(of: path, in: self.events(driver, tab))

      return reference != nil
    }

    return try XCTUnwrap(reference)
  }

  private static func finishedReference(of path: String, in all: [[String: JSONValue]]) -> String? {
    var name: String?

    for event in all where event["kind"] == .string("network-request") {
      if case .string(let url)? = event["url"], url.hasSuffix(path),
        case .string(let found)? = event["request"]
      {
        name = found
      }
    }

    guard let name else { return nil }

    for event in all where event["kind"] == .string("network-finished") {
      if event["request"] == .string(name), event["size-known"] == .bool(true) { return name }
    }

    return nil
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  private func handle(
    _ result: Result<AppletReply, AppletCommandError>?, _ driver: ControllerDriver
  )
    throws -> String
  {
    let fields = try driver.fields(result)

    guard case .string(let handle)? = fields["handle"] else {
      XCTFail("no handle in \(fields)")
      throw AppletCommandError(.failed, "no handle")
    }

    return handle
  }

  private func hits(_ harness: BrowserHarness, _ path: String) -> Int {
    harness.server.requests.filter { $0.path == path }.count
  }

  // MARK: Reports and bodies

  /// Catches a report that loses what a script needs: the reference, the headers as pairs, and the
  /// size. The body then reads back under the handle, as bytes, with a body-finished event, and the
  /// server sees the page's own request and nothing more.
  func testARequestArrivesWithItsHeadersAndItsBodyReadsBackWithoutAnotherRequest() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/hello.txt")
    let all = events(driver, tab)
    let request = try XCTUnwrap(
      all.first { $0["kind"] == .string("network-request") && $0["request"] == .string(reference) })

    XCTAssertEqual(request["method"], .string("GET"))
    XCTAssertEqual(request["type"], .string("Fetch"))

    guard case .array(let pairs)? = request["headers"] else { return XCTFail("no headers") }

    XCTAssertFalse(pairs.isEmpty)

    let response = try XCTUnwrap(
      all.first { $0["kind"] == .string("network-response") && $0["request"] == .string(reference) }
    )

    XCTAssertEqual(response["status"], .number(200))
    XCTAssertTrue("\(response["headers"] ?? .null)".contains("X-Reply"))

    let started = driver.send("get-response-body", ["request": .string(reference)], on: tab)
    let handle = try handle(started, driver)
    let outcome = try await driver.outcome(of: handle, on: tab)

    guard case .text(let text) = outcome else { return XCTFail("\(outcome)") }

    XCTAssertEqual(text, "hello body")

    let finished = try XCTUnwrap(
      events(driver, tab, kind: "body-finished").first { $0["handle"] == .string(handle) })

    XCTAssertEqual(finished["size"], .number(10))
    XCTAssertEqual(finished["text"], .bool(true))
    XCTAssertEqual(finished["error"], .bool(false))
    XCTAssertEqual(hits(harness, "/hello.txt"), 1)

    XCTAssertNil(driver.error(driver.send("discard-result", ["handle": .string(handle)], on: tab)))
  }

  /// Catches a body past its limit that is fetched anyway. A text body one byte over is refused at
  /// once with its reason, no handle is held, and the server is asked nothing more.
  func testABodyOverItsLimitIsRefusedAtOnceAndNothingIsFetched() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/over.txt")
    let denied = refusal(driver.send("get-response-body", ["request": .string(reference)], on: tab))

    XCTAssertEqual(denied?.code, .refused)
    XCTAssertTrue(denied?.message.contains("too-large") == true, "\(String(describing: denied))")
    XCTAssertEqual(harness.applet.results.count, 0, "a refused body holds no handle")
    XCTAssertEqual(hits(harness, "/over.txt"), 1)
  }

  /// Catches a stale reference that reaches WebKit. A reference is refused after the tab navigates,
  /// after its view is rebuilt, after the watch restarts, and with another tab's name on this tab.
  /// The server log never moves.
  func testEveryStaleReferenceIsRefusedAndTheServerIsNeverAsked() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)
    let (other, otherOwned) = try await opened(driver, "/other")

    try await watch(driver, tab)
    try await watch(driver, other)

    let aReference = try await load(driver, tab, owned, "/hello.txt")
    let bReference = try await load(driver, other, otherOwned, "/hello.txt")
    let before = hits(harness, "/hello.txt")

    XCTAssertEqual(
      refusal(driver.send("get-response-body", ["request": .string(bReference)], on: tab))?.code,
      .notFound, "another tab's reference")

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/moved").absoluteString)], on: tab)
    await harness.host.until("the tab navigates") {
      owned.currentURL?.path == "/moved" && !owned.isLoading
    }

    XCTAssertEqual(
      refusal(driver.send("get-response-body", ["request": .string(aReference)], on: tab))?.code,
      .notFound, "after a navigation")

    let second = try await load(driver, tab, owned, "/hello.txt")

    _ = driver.send("watch-network", ["enabled": .bool(false)], on: tab)
    _ = driver.send("watch-network", [:], on: tab)

    XCTAssertEqual(
      refusal(driver.send("get-response-body", ["request": .string(second)], on: tab))?.code,
      .refused, "while the restarted watch is not up")

    await harness.eventually("the second watch is ready", seconds: 40) {
      self.events(driver, tab, kind: "network-watch").filter { $0["state"] == .string("ready") }
        .count >= 2
    }

    XCTAssertEqual(
      refusal(driver.send("get-response-body", ["request": .string(second)], on: tab))?.code,
      .notFound, "after the watch restarted")

    let third = try await load(driver, tab, owned, "/hello.txt")
    let view = owned.webView

    owned.rebuildAfterRun()

    await harness.host.until("the tab builds a new view") { owned.webView !== view }
    await harness.eventually("the rebuilt view takes the watch again", seconds: 40) {
      self.events(driver, tab, kind: "network-watch").filter { $0["state"] == .string("ready") }
        .count >= 3
    }

    XCTAssertEqual(
      refusal(driver.send("get-response-body", ["request": .string(third)], on: tab))?.code,
      .notFound, "after a view rebuild")
    XCTAssertLessThanOrEqual(hits(harness, "/hello.txt"), before + 2, "only the page's own loads")
  }

  /// Catches two transfers on one tab. The second is refused as busy while the first runs, and the
  /// first still finishes, at the full body limit.
  ///
  /// A body moves in 16 KiB chunks, one round trip each, so the 8 MiB body takes 512 of them. One
  /// took 5 to 11 seconds locally, and CI ran this test 2.8 times slower than a local run. The
  /// read gets 60 seconds instead of the usual 15.
  func testASecondBodyOnATabIsRefusedAsBusy() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let one = try await load(driver, tab, owned, "/big1.bin")
    let two = try await load(driver, tab, owned, "/big2.bin")
    let first = try handle(
      driver.send("get-response-body", ["request": .string(one)], on: tab), driver)
    let second = refusal(driver.send("get-response-body", ["request": .string(two)], on: tab))

    XCTAssertEqual(second?.code, .busy)

    _ = try await driver.outcome(of: first, on: tab, seconds: 60)

    let finished = try XCTUnwrap(
      events(driver, tab, kind: "body-finished").first { $0["handle"] == .string(first) })

    XCTAssertEqual(finished["size"], .number(Double(NetworkLimits.bodyBytes)))
    XCTAssertEqual(finished["text"], .bool(false))
  }

  /// Catches a transfer that outlives its watch, and a reservation that is never given back.
  /// Stopping the watch while a body is on its way fails the handle with the inspector's end, frees
  /// what it reserved, and lets the tab start another body when the watch comes back.
  func testStoppingTheWatchMidTransferFailsTheHandleAndFreesTheReservation() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/big1.bin")
    let started = driver.send("get-response-body", ["request": .string(reference)], on: tab)
    let handle = try handle(started, driver)

    XCTAssertGreaterThan(harness.applet.results.retainedBytes(of: driver.grant), 0)

    _ = driver.send("watch-network", ["enabled": .bool(false)], on: tab)

    let outcome = try await driver.outcome(of: handle, on: tab)

    guard case .error(let error) = outcome, case .object(let fields) = error else {
      return XCTFail("\(outcome)")
    }

    XCTAssertEqual(fields["kind"], .string("bridge-ended"))
    XCTAssertEqual(harness.applet.results.retainedBytes(of: driver.grant), 0)
    XCTAssertNil(owned.bodyTransfer)
  }

  /// Catches in-flight transfers that escape the run's budget. Each body reserves twice its size
  /// while it runs, so two start and the third is refused until one finishes. The run's bytes never
  /// pass the budget at any point.
  ///
  /// The live budget is 32 MiB against 8 MiB bodies. The test keeps those proportions at 1 MiB and
  /// 256 KiB. A full-size body takes 512 chunk round trips, which ran past the 15-second read wait
  /// on CI. A 256 KiB body takes 16.
  func testFourTabsStayInsideTheRunBudget() async throws {
    var limits = ResultLimits.live

    limits.bytesPerRun = 4 * Self.part.count

    let harness = try await make(limits: limits)
    defer { harness.stop() }

    let driver = controller(harness)
    var tabs: [(String, BrowserTab, String)] = []

    for index in 0..<4 {
      let (tab, owned) = try await opened(driver, "/tab\(index)")

      try await watch(driver, tab)

      let reference = try await load(driver, tab, owned, "/part\(index).bin")

      tabs.append((tab, owned, reference))
    }

    let limit = harness.applet.results.limits.bytesPerRun
    var handles: [String] = []

    for index in 0..<2 {
      handles.append(
        try handle(
          driver.send("get-response-body", ["request": .string(tabs[index].2)], on: tabs[index].0),
          driver))
    }

    XCTAssertLessThanOrEqual(harness.applet.results.retainedBytes(of: driver.grant), limit)

    let third = refusal(
      driver.send("get-response-body", ["request": .string(tabs[2].2)], on: tabs[2].0))

    XCTAssertEqual(third?.code, .busy)
    XCTAssertTrue(
      third?.message.contains("Discard results") == true, "\(String(describing: third))")

    // CI has seen the second body still pending after the wait. The failure says whether each
    // tab's transfer was still running and when the first body finished, which tells a slow read
    // from a lost completion.
    let started = ContinuousClock.now
    let reading = tabs.prefix(2).map(\.1)
    var finished: [Duration] = []

    for index in 0..<2 {
      let earlier = finished

      _ = try await driver.outcome(of: handles[index], on: tabs[index].0) {
        let transfers = reading.map { $0.bodyTransfer == nil ? "done" : "running" }
        return "Transfers: \(transfers). Earlier bodies finished after \(earlier)."
      }

      finished.append(ContinuousClock.now - started)
    }

    XCTAssertLessThanOrEqual(harness.applet.results.retainedBytes(of: driver.grant), limit)

    handles.append(
      try handle(
        driver.send("get-response-body", ["request": .string(tabs[2].2)], on: tabs[2].0), driver))

    _ = try await driver.outcome(of: handles[2], on: tabs[2].0)

    XCTAssertLessThanOrEqual(harness.applet.results.retainedBytes(of: driver.grant), limit)

    let fourth = refusal(
      driver.send("get-response-body", ["request": .string(tabs[3].2)], on: tabs[3].0))

    XCTAssertEqual(fourth?.code, .busy, "three bodies and a fourth in flight pass the budget")
  }

  /// Catches a body transfer that leaves no trace. A body that never finishes in a loaded run is
  /// told apart by whether its transfer still runs or ended, so a finished one must show how it
  /// ended and that nothing runs. It cannot show that a stall is placed correctly.
  func testAFinishedBodyTransferLeavesItsOutcomeAndNothingRunning() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/trace")

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/part0.bin")
    let started = try handle(
      driver.send("get-response-body", ["request": .string(reference)], on: tab), driver)

    _ = try await driver.outcome(of: started, on: tab)

    let traced = try XCTUnwrap(harness.applet.tabs.first { !$0.bodyTransferTrace.isEmpty })

    XCTAssertNil(traced.bodyTransferStarted)
    XCTAssertEqual(traced.bodyTransferTrace.count, 1)
    XCTAssertTrue(
      traced.bodyTransferTrace[0].hasSuffix(", \(Self.part.count) bytes"),
      "\(traced.bodyTransferTrace)")
  }

  /// Catches a request that straddles a commit and gets two references. A same-site navigation
  /// sends the document's request and response before the commit and its end after it. All three
  /// carry the reference the request began with, so a controller can correlate them.
  func testARequestThatStraddlesACommitKeepsOneReference() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/moved").absoluteString)], on: tab)

    var reference: String?

    await harness.eventually("the document's events arrive", seconds: 40) {
      let all = self.events(driver, tab)

      guard
        let request = all.first(where: {
          $0["kind"] == .string("network-request") && "\($0["url"] ?? .null)".contains("/moved")
        }), case .string(let name)? = request["request"]
      else { return false }

      let response = all.contains {
        $0["kind"] == .string("network-response") && $0["request"] == .string(name)
      }
      let finished = all.contains {
        $0["kind"] == .string("network-finished") && $0["request"] == .string(name)
      }

      reference = name

      return response && finished
    }

    XCTAssertNotNil(reference)
    XCTAssertTrue(owned.currentURL?.path == "/moved")

    XCTAssertNotNil(reference)
  }

  /// Catches a reference table that renames a request when the page moves on between its events.
  /// WebKit's events can straddle a commit, and a harness cannot place one on a side on purpose, so
  /// the table is driven directly. The binding a request began under holds for its later events, a
  /// request that reuses an id gets a new reference, and the first reference stays stale.
  func testAReferenceKeepsItsBindingForEveryEventOfOneRequest() {
    var table = NetworkReferences()
    let caller = AppletCaller(grant: "connection 1")
    let before = NetworkReferences.Binding(
      request: "0.5", navigation: 1, view: 1, epoch: 1, owner: caller)
    var after = before

    after.navigation = 2

    let first = table.name(for: "0.5", binding: before, prefix: "t", fresh: true)
    let later = table.name(for: "0.5", binding: after, prefix: "t", fresh: false)

    XCTAssertEqual(first, later, "every event of one request shares a reference")
    XCTAssertEqual(
      table.binding(of: first)?.navigation, 1, "the reference keeps the page it began on")

    let reused = table.name(for: "0.5", binding: after, prefix: "t", fresh: true)

    XCTAssertNotEqual(reused, first, "a request that reuses an id is a new request")
    XCTAssertEqual(table.binding(of: reused)?.navigation, 2)
    XCTAssertEqual(table.name(for: "0.5", binding: after, prefix: "t", fresh: false), reused)
  }

  /// Catches a reference that another controller can use, on its own tab or on the owner's. A tab
  /// another grant opened is refused by ownership, and the owner's reference means nothing on the
  /// other grant's own watched tab.
  func testAnotherGrantCannotUseAReferenceOnItsOwnTabOrTheOwners() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/hello.txt")
    let other = ControllerDriver(harness, grant: AppletCaller(grant: "connection 2"))

    other.powers = powers

    XCTAssertEqual(
      refusal(other.send("get-response-body", ["request": .string(reference)], on: tab))?.code,
      .notOwned, "the owner's tab")

    let (mine, _) = try await opened(other, "/other")

    try await watch(other, mine)

    XCTAssertEqual(
      refusal(other.send("get-response-body", ["request": .string(reference)], on: mine))?.code,
      .notFound, "the other grant's own tab")
    XCTAssertEqual(hits(harness, "/hello.txt"), 1)
  }

  /// Catches a reference that outlives a swap of the page target. A cross-site navigation replaces
  /// the target, and a reference from before is refused with the server never asked again.
  func testAReferenceFromBeforeACrossSiteSwapIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/hello.txt")
    let port = harness.server.url("/").port ?? 0

    _ = driver.send(
      "navigate", ["url": .string("http://localhost:\(port)/swapped")], on: tab)

    await harness.host.until("the tab navigates") {
      owned.currentURL?.host == "localhost" && !owned.isLoading
    }

    XCTAssertEqual(
      refusal(driver.send("get-response-body", ["request": .string(reference)], on: tab))?.code,
      .notFound, "after the target swapped")
    XCTAssertEqual(hits(harness, "/hello.txt"), 1)
  }

  // MARK: Permissions

  /// Catches network data that a caller without browser network read can see, in events or in a
  /// body handle. The kinds are hidden, the command and the read are refused, and the retained
  /// events are not readable under another power.
  func testOnlyACallerHoldingBrowserNetworkReadSeesOrReadsNetworkData() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/hello.txt")
    let handle = try handle(
      driver.send("get-response-body", ["request": .string(reference)], on: tab), driver)

    _ = try await driver.outcome(of: handle, on: tab)

    let reduced = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab,
        holding: [.browserNavigation, .browserRead]))

    for case .object(let event) in reduced["events"].flatMap({ value -> [JSONValue]? in
      if case .array(let items) = value { return items }

      return nil
    }) ?? [] {
      guard case .string(let kind)? = event["kind"] else { continue }

      XCTAssertFalse(kind.hasPrefix("network-") || kind == "body-finished", kind)
    }

    XCTAssertFalse("\(reduced)".contains("hello.txt"))

    XCTAssertEqual(
      refusal(
        driver.send(
          "get-response-body", ["request": .string(reference)], on: tab,
          holding: [.browserNavigation, .browserRead, .browserScript]))?.code,
      .permissionMissing)
    XCTAssertEqual(
      refusal(
        driver.send(
          "read-result", ["handle": .string(handle), "offset": .number(0)], on: tab,
          holding: [.browserNavigation, .browserRead, .browserScript]))?.code,
      .notFound)
    XCTAssertEqual(
      refusal(
        driver.send(
          "watch-network", [:], on: tab, holding: [.browserNavigation, .browserRead]))?.code,
      .permissionMissing)
  }

  /// Catches a revoke that leaves a waiting read to answer and a body handle behind. The wait
  /// fails with not-owned, the buffer and the handles are gone, and the watch is stopped.
  func testARevokedGrantFailsAWaitingReadAndDropsTheBodiesAndTheWatch() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    let reference = try await load(driver, tab, owned, "/hello.txt")
    let handle = try handle(
      driver.send("get-response-body", ["request": .string(reference)], on: tab), driver)

    _ = try await driver.outcome(of: handle, on: tab)

    let newest = try driver.events(on: tab, after: 0).cursor
    var answers: [Result<AppletReply, AppletCommandError>] = []
    let waiting = driver.send(
      "next-events", ["cursor": .number(Double(newest)), "timeout-ms": .number(20_000)], on: tab,
      observing: { answers.append($0) })

    XCTAssertNil(waiting, "the call waits")

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(refusal(answers.first)?.code, .notOwned)
    XCTAssertNil(harness.applet.eventHub.log(for: owned.id), "the retained network data is gone")
    XCTAssertEqual(harness.applet.results.count, 0)
    XCTAssertTrue(owned.directSettings.isDefault)
  }

  /// Catches a command that runs on a build whose capability is off, and one that does not name the
  /// capability.
  func testTheCommandsAreRefusedByNameWhenTheCapabilityIsOff() async throws {
    let harness = try await make(available: [.inspectorConnection, .consoleEvents])
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver)
    let denied = refusal(driver.send("watch-network", [:], on: tab))

    XCTAssertEqual(denied?.code, .unsupportedCapability)
    XCTAssertTrue(denied?.message.contains("browser/network-read") == true)
  }

  // MARK: One inspector

  /// Catches a console watch and a network watch on one tab that fight over the frontend, and a
  /// count of inspectors that charges a tab twice. Both report, stopping one leaves the other, and
  /// the tab counts once against the four-tab limit.
  func testConsoleAndNetworkShareATabsInspectorAndCountOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await watch(driver, tab)

    XCTAssertEqual(
      try driver.fields(driver.send("watch-console", [:], on: tab))["watching"], .bool(true))

    await harness.eventually("the console watch is ready", seconds: 40) {
      self.events(driver, tab, kind: "console-watch").contains { $0["state"] == .string("ready") }
    }

    XCTAssertEqual(owned.inspectorSession?.attachedFeatures, [.console, .network])

    await page(owned, "console.log('both'); fetch('/hello.txt'); 0")

    await harness.eventually("both kinds arrive", seconds: 30) {
      !self.events(driver, tab, kind: "console-message").isEmpty
        && self.events(driver, tab, kind: "network-request").contains {
          if case .string(let url)? = $0["url"] { return url.hasSuffix("/hello.txt") }

          return false
        }
    }

    _ = driver.send("watch-console", ["enabled": .bool(false)], on: tab)

    await owned.inspectorChain?.value

    XCTAssertEqual(owned.inspectorSession?.attachedFeatures, [.network])
    XCTAssertTrue(owned.directSettings.watchesNetwork)

    for index in 0..<3 {
      let (extra, _) = try await opened(driver, "/extra\(index)")

      XCTAssertEqual(
        try driver.fields(driver.send("watch-console", [:], on: extra))["watching"], .bool(true))
    }

    let (fifth, _) = try await opened(driver, "/fifth")
    let refused = refusal(driver.send("watch-network", [:], on: fifth))

    XCTAssertEqual(refused?.code, .busy)
    XCTAssertTrue(refused?.message.contains("hidden inspector") == true)
  }
}
