import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// The direct private commands against a real web view, through shared dispatch. Every test names
/// the capability report it runs under, so none reads the bundled compatibility record and none
/// changes with the machine. WebKit alone shows what a page sees of a scale, what a load reports,
/// and whether a script counts as a user's act.
@MainActor
final class BrowserDirectTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    let script = FixtureServer.Response(
      headers: [("Content-Type", "application/javascript")], body: Data("var s = 1;".utf8))

    switch request.path {
    case "/loads":
      return Pages.page(
        "Loads",
        "<script src='/s.js'></script><img src='/p.svg'><script>fetch('/d.json')</script>")

    case "/framed":
      return Pages.page("Framed", "<iframe src='/inner'></iframe><script src='/s.js'></script>")

    case "/inner":
      return Pages.page("Inner", "<script src='/inner.js'></script>")

    case "/many":
      let tags = (0..<12).map { "<script src='/m\($0).js'></script>" }.joined()

      return Pages.page("Many", tags)

    case "/s.js":
      return script

    case "/p.svg":
      return FixtureServer.Response(
        headers: [("Content-Type", "image/svg+xml")],
        body: Data("<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'/>".utf8))

    case "/d.json":
      return FixtureServer.Response(
        headers: [("Content-Type", "application/json")], body: Data("{}".utf8))

    default:
      if request.path.hasPrefix("/m"), request.path.hasSuffix(".js") { return script }

      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserInput, .browserNetworkRead,
    .browserEmulation,
  ]

  private let direct: Set<PrivateCapability> = [.resourceLoads, .userGestureScript, .deviceScale]

  private func make(
    available: Set<PrivateCapability>? = nil, limits: BrowserEventLimits? = nil,
    capabilities: AppletCapabilitySet? = nil
  ) async throws -> BrowserHarness {
    var services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available ?? direct),
      capabilities: capabilities)

    if let limits { services.eventLimits = limits }

    return try await BrowserHarness.make(services: services, hosting: .window, handler: Self.pages)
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

  private func scale(_ tab: BrowserTab) async -> Double? {
    let value = try? await tab.webView.evaluateJavaScript("window.devicePixelRatio")

    return (value as? NSNumber)?.doubleValue
  }

  private func refusal(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  private func paths(_ events: [[String: JSONValue]]) -> [String] {
    events.compactMap { event in
      guard event["kind"] == .string("resource-loaded"), case .string(let url)? = event["url"]
      else { return nil }

      return URL(string: url)?.path
    }
  }

  // MARK: Resource loads

  /// Catches a watched tab that misses a load, reports one twice, or carries more than the
  /// metadata: a header, a body, or a field the event list does not name.
  func testAWatchedTabReportsEachLoadOnceWithMetadataAndNoBody() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")

    XCTAssertEqual(
      try driver.fields(driver.send("watch-resource-loads", [:], on: tab))["watching"], .bool(true))

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/loads").absoluteString)], on: tab)

    var seen: [[String: JSONValue]] = []

    await harness.eventually("the three subresources are reported") {
      seen = ((try? driver.events(on: tab, after: 0))?.events ?? []).filter {
        $0["kind"] == .string("resource-loaded")
      }

      return Set(self.paths(seen)).isSuperset(of: ["/s.js", "/p.svg", "/d.json"])
    }

    let counts = Dictionary(grouping: paths(seen), by: { $0 }).mapValues(\.count)

    for path in ["/s.js", "/p.svg", "/d.json", "/loads"] {
      XCTAssertEqual(counts[path], 1, "\(path) is reported once")
    }

    let script = try XCTUnwrap(seen.first { self.paths([$0]) == ["/s.js"] })

    XCTAssertEqual(script["type"], .string("script"))
    XCTAssertEqual(script["status"], .number(200))
    XCTAssertEqual(script["method"], .string("GET"))
    XCTAssertEqual(script["cached"], .bool(false))
    XCTAssertEqual(script["mime"], .string("application/javascript"))

    let allowed: Set<String> = [
      "seq", "kind", "url", "truncated", "method", "type", "cached", "main", "status", "mime",
      "error", "frame",
    ]

    for event in seen {
      XCTAssertTrue(
        Set(event.keys).isSubset(of: allowed), "\(Set(event.keys).subtracting(allowed))")
    }

    XCTAssertEqual(seen.first { self.paths([$0]) == ["/loads"] }?["type"], .string("document"))
    XCTAssertEqual(
      script["main"], .bool(true), "a script of the main document is in the main frame")
    XCTAssertEqual(seen.first { self.paths([$0]) == ["/loads"] }?["main"], .bool(true))
    XCTAssertEqual(seen.first { self.paths([$0]) == ["/p.svg"] }?["type"], .string("image"))
    XCTAssertEqual(seen.first { self.paths([$0]) == ["/d.json"] }?["type"], .string("data"))
  }

  /// Catches loads that reach the event buffer with no watch call, which would evict navigation
  /// events from the 256-event ring on every page.
  func testAnUnwatchedTabReportsNoLoads() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/loads", titled: "Loads")

    _ = try await driver.waitFor("navigation-finished", on: tab, after: 0)

    let batch = try driver.events(on: tab, after: 0)

    XCTAssertTrue(paths(batch.events).isEmpty)
  }

  /// Catches a load that a caller without browser network read can see, since the page's own
  /// requests can carry tokens in their addresses.
  func testOnlyACallerHoldingNetworkReadSeesLoads() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")

    _ = driver.send("watch-resource-loads", [:], on: tab)
    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/loads").absoluteString)], on: tab)

    await harness.eventually("a load is reported") {
      !self.paths((try? driver.events(on: tab, after: 0))?.events ?? []).isEmpty
    }

    let reduced = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab,
        holding: [.browserNavigation, .browserRead]))

    guard case .array(let events)? = reduced["events"] else { return XCTFail("no events") }

    XCTAssertTrue(
      events.allSatisfy {
        if case .object(let fields) = $0 { return fields["kind"] != .string("resource-loaded") }

        return true
      })
  }

  /// Catches a flood that grows the buffer without bound or drops events without counting them.
  func testAFloodOfLoadsDropsTheOldestAndCountsThem() async throws {
    var limits = BrowserEventLimits()

    limits.eventsPerTab = 8

    let harness = try await make(limits: limits)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")

    _ = driver.send("watch-resource-loads", [:], on: tab)
    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/many").absoluteString)], on: tab)

    await harness.eventually("the page loads and its loads arrive") {
      harness.server.requests.filter { $0.path.hasPrefix("/m") && $0.path.hasSuffix(".js") }.count
        == 12
    }

    var dropped = 0.0
    var kept = 0

    await harness.eventually("the drops are counted") {
      guard
        let reply = try? driver.fields(
          driver.send("next-events", ["cursor": .number(0), "timeout-ms": .number(0)], on: tab)),
        case .number(let count)? = reply["dropped"], case .array(let events)? = reply["events"]
      else { return false }

      dropped = count
      kept = events.count

      return count > 0
    }

    XCTAssertGreaterThan(dropped, 0)
    XCTAssertLessThanOrEqual(kept, 8)
  }

  /// Catches a load whose frame is lost. A load a child frame makes and a load the main frame makes
  /// must each name their own frame, with the ID list-frames gives, and the main flag must be set
  /// only for the main frame. The loads start after the frames are listed, since a document's
  /// reporter announces it only after its first loads complete.
  func testALoadNamesItsFrameByTheIDTheFrameListGives() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")

    _ = driver.send("watch-resource-loads", [:], on: tab)
    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/framed").absoluteString)], on: tab)

    var mainID: JSONValue?
    var childID: JSONValue?

    await harness.eventually("the main and the child frame are listed") {
      guard let listed = try? driver.fields(driver.send("list-frames", [:], on: tab)),
        case .array(let frames)? = listed["frames"]
      else { return false }

      mainID = nil
      childID = nil

      for case .object(let frame) in frames {
        if frame["main"] == .bool(true) {
          mainID = frame["frame"]
        } else {
          childID = frame["frame"]
        }
      }

      return mainID != nil && childID != nil
    }

    let child = try XCTUnwrap(childID)

    for (frame, path) in [(JSONValue?.none, "/m1.js"), (child, "/mc.js")] {
      var body: [String: JSONValue] = [
        "source": .string("await fetch('\(path)'); return 1"), "world": .string("page"),
      ]

      if let frame, case .string = frame { body["frame"] = frame }

      let handle = try driver.fields(driver.send("run-script", body, on: tab))["handle"]

      guard case .string(let name)? = handle else { return XCTFail("no handle") }

      _ = try await driver.outcome(of: name, on: tab)
    }

    var seen: [[String: JSONValue]] = []

    await harness.eventually("both fetches are reported") {
      seen = ((try? driver.events(on: tab, after: 0))?.events ?? []).filter {
        $0["kind"] == .string("resource-loaded")
      }

      return Set(self.paths(seen)).isSuperset(of: ["/m1.js", "/mc.js"])
    }

    let document = try XCTUnwrap(seen.first { self.paths([$0]) == ["/framed"] })
    let inMain = try XCTUnwrap(seen.first { self.paths([$0]) == ["/m1.js"] })
    let inChild = try XCTUnwrap(seen.first { self.paths([$0]) == ["/mc.js"] })

    XCTAssertEqual(document["main"], .bool(true))
    XCTAssertNil(
      document["frame"], "a document's own load names no frame, since it is not announced")
    XCTAssertEqual(inMain["main"], .bool(true))
    XCTAssertEqual(inMain["frame"], mainID, "the main frame's load names the main frame")
    XCTAssertEqual(inChild["main"], .bool(false))
    XCTAssertEqual(inChild["frame"], childID, "the child's load names the child's frame")
  }

  // MARK: Device scale

  /// Catches a scale that reaches another tab, or that clearing does not undo.
  func testADeviceScaleReachesOneTabAndClearingRestoresIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (first, firstTab) = try await opened(driver, "/blank", titled: "BLANK")
    let (_, secondTab) = try await opened(driver, "/other", titled: "OTHER")
    let measured = await scale(firstTab)
    let native = try XCTUnwrap(measured)

    XCTAssertEqual(
      try driver.fields(driver.send("set-device-scale", ["scale": .number(3)], on: first))["scale"],
      .number(3))

    let applied = await scale(firstTab)
    let other = await scale(secondTab)

    XCTAssertEqual(applied, 3)
    XCTAssertEqual(other, native, "another tab keeps the native scale")

    _ = driver.send("set-device-scale", ["scale": .number(0)], on: first)

    let cleared = await scale(firstTab)

    XCTAssertEqual(cleared, native)
  }

  func testAScaleOutsideTheRangeIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")

    for bad in [0.25, 4.5, 100] {
      let error = refusal(driver.send("set-device-scale", ["scale": .number(bad)], on: tab))

      XCTAssertEqual(error?.code, .badArgument, "\(bad)")
    }

    XCTAssertNil(owned.directSettings.deviceScale)
  }

  /// Catches a rebuilt view that forgets the scale. A run's own rebuild of a scripted tab happens
  /// after the run's settings end, so only a mid-run rebuild shows the reapply.
  func testARebuiltViewTakesTheScaleAgain() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")
    let measured = await scale(owned)
    let native = try XCTUnwrap(measured)

    _ = driver.send("set-device-scale", ["scale": .number(3)], on: tab)
    _ = driver.send("watch-resource-loads", [:], on: tab)

    let before = owned.webView

    owned.rebuildAfterRun()

    await harness.host.until("the tab builds a new view") { owned.webView !== before }
    await harness.host.until("the page loads again") { !owned.isLoading && owned.currentURL != nil }

    XCTAssertEqual(owned.directSettings.deviceScale, 3)
    XCTAssertNotEqual(native, 3)

    await harness.eventuallyAsync("the new view reports the scale") { await self.scale(owned) == 3 }
    await harness.eventually("the new view reports loads") {
      !self.paths((try? driver.events(on: tab, after: 0))?.events ?? []).isEmpty
    }
  }

  // MARK: Run end

  /// Catches a scale or a watch that outlives the run, which ADR-03 says nothing a controller sets
  /// may do.
  func testTheRunsEndDropsTheScaleAndTheWatch() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")
    let measured = await scale(owned)
    let native = try XCTUnwrap(measured)

    _ = driver.send("set-device-scale", ["scale": .number(3)], on: tab)
    _ = driver.send("watch-resource-loads", [:], on: tab)

    XCTAssertFalse(owned.directSettings.isDefault)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(owned.directSettings.isDefault)

    let afterEnd = await scale(owned)

    XCTAssertEqual(afterEnd, native)

    try await expectNoLoadsAfterTheRunEnds(harness, owned)
  }

  /// Catches a revoke that leaves the watch or the scale on the tab. A new generation of control
  /// ends every grant at once, which is a different path from one grant ending.
  func testARevokedControlDropsTheScaleAndTheWatchToo() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")
    let measured = await scale(owned)
    let native = try XCTUnwrap(measured)

    _ = driver.send("set-device-scale", ["scale": .number(3)], on: tab)
    _ = driver.send("watch-resource-loads", [:], on: tab)

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 99))

    XCTAssertTrue(owned.directSettings.isDefault)
    XCTAssertNil(harness.applet.tabOwner(of: owned.id))

    let afterRevoke = await scale(owned)

    XCTAssertEqual(afterRevoke, native)

    try await expectNoLoadsAfterTheRunEnds(harness, owned)
  }

  /// A new controller takes the tab and loads a page. Its buffer starts empty, so any load the old
  /// run's observation still reported would show up as a `resource-loaded` event.
  private func expectNoLoadsAfterTheRunEnds(
    _ harness: BrowserHarness, _ owned: BrowserTab
  ) async throws {
    let next = ControllerDriver(harness, grant: AppletCaller(grant: "connection 2"))

    next.powers = powers
    harness.applet.tabOwners[owned.id] = next.grant

    let reference = owned.id.replyText

    _ = next.send(
      "navigate", ["url": .string(harness.server.url("/loads").absoluteString)], on: reference)

    await harness.eventually("the page and its loads finish") {
      owned.pageTitle == "Loads" && !owned.isLoading
        && harness.server.requests.contains { $0.path == "/d.json" }
    }

    _ = try await next.waitFor("navigation-finished", on: reference, after: 0)

    let batch = try next.events(on: reference, after: 0)

    XCTAssertTrue(
      paths(batch.events).isEmpty, "no load is reported once the run that watched it ended")
  }

  func testALostOwnerDropsTheSettingsToo() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")

    _ = driver.send("set-device-scale", ["scale": .number(2)], on: tab)

    harness.applet.tabOwners[owned.id] = nil

    XCTAssertTrue(owned.directSettings.isDefault)
  }

  // MARK: Gesture script

  /// Catches a gesture script that needs only one of its two permissions. It grants what input
  /// grants, so a script-only and an input-only caller are both refused and nothing runs.
  func testAGestureScriptNeedsBothScriptAndInput() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")
    let body: [String: JSONValue] = ["source": .string("return 1")]

    let scriptOnly = refusal(
      driver.send(
        "run-gesture-script", body, on: tab, holding: [.browserNavigation, .browserScript]))
    let inputOnly = refusal(
      driver.send(
        "run-gesture-script", body, on: tab, holding: [.browserNavigation, .browserInput]))

    XCTAssertEqual(scriptOnly?.code, .permissionMissing)
    XCTAssertEqual(inputOnly?.code, .permissionMissing)
  }

  func testAGestureScriptAnswersUnderAHandle() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")
    let reply = try driver.fields(
      driver.send("run-gesture-script", ["source": .string("return 6 * 7")], on: tab))

    guard case .string(let handle)? = reply["handle"] else { return XCTFail("no handle") }

    let outcome = try await driver.outcome(of: handle, on: tab)

    XCTAssertEqual(outcome, .text("42"))
  }

  /// Catches a gesture script that opens a tab no controller owns as if the controller held it. A
  /// pop-up belongs to no controller, takes the native scale, and refuses every command.
  func testAGesturePopUpBelongsToNoControllerAndKeepsTheNativeScale() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")
    let measured = await scale(owned)
    let native = try XCTUnwrap(measured)

    _ = driver.send("set-device-scale", ["scale": .number(3)], on: tab)

    XCTAssertEqual(harness.applet.tabCount, 2)

    let reply = try driver.fields(
      driver.send(
        "run-gesture-script",
        ["source": .string("window.open('/popup'); return 1"), "world": .string("page")], on: tab))

    guard case .string(let handle)? = reply["handle"] else { return XCTFail("no handle") }

    _ = try await driver.outcome(of: handle, on: tab)

    await harness.host.until("the pop-up tab opens") { harness.applet.tabCount == 3 }

    let popup = try XCTUnwrap(
      harness.applet.tabs.first { $0 !== owned && $0 !== harness.applet.tabs.first })

    XCTAssertNil(harness.applet.tabOwner(of: popup.id))
    XCTAssertEqual(
      refusal(
        driver.send("set-device-scale", ["scale": .number(2)], on: popup.id.replyText))?.code,
      .notOwned)
    XCTAssertEqual(
      refusal(driver.send("watch-resource-loads", [:], on: popup.id.replyText))?.code, .notOwned)

    await harness.host.until("the pop-up loads") { !popup.isLoading }

    let popupScale = await scale(popup)

    XCTAssertEqual(popupScale, native)
    XCTAssertFalse(popup.directSettings.watchesResourceLoads)
  }

  // MARK: Capability off

  /// Catches a command that runs on a build whose capability is off, or an error that does not name
  /// the capability.
  func testEachCommandIsRefusedByNameWhenItsCapabilityIsOff() async throws {
    let harness = try await make(available: [])
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")
    let cases: [(String, [String: JSONValue], String)] = [
      ("watch-resource-loads", [:], "browser/resource-loads"),
      ("run-gesture-script", ["source": .string("return 1")], "browser/gesture-script"),
      ("set-device-scale", ["scale": .number(2)], "browser/device-scale"),
      ("set-timezone", ["zone": .string("Asia/Tokyo")], "browser/timezone"),
    ]

    for (name, body, capability) in cases {
      let error = refusal(driver.send(name, body, on: tab))

      XCTAssertEqual(error?.code, .unsupportedCapability, name)
      XCTAssertTrue(error?.message.contains(capability) == true, "\(name): \(error?.message ?? "")")
    }

    XCTAssertTrue(owned.directSettings.isDefault)
  }

  /// Catches a handler that trusts the capability set alone. A set that lists a name while the
  /// report says the call is off still refuses, and nothing changes.
  func testAListedCapabilityStillRefusesWhenTheReportSaysTheCallIsOff() async throws {
    let listed = AppletCapabilitySet(
      BrowserCapabilities.shipped.names.union([
        "browser/device-scale", "browser/resource-loads", "browser/timezone",
      ]))
    let harness = try await make(available: [], capabilities: listed)
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank", titled: "BLANK")

    for (name, body) in [
      ("set-device-scale", ["scale": JSONValue.number(2)]),
      ("watch-resource-loads", [:]),
      ("set-timezone", ["zone": .string("Asia/Tokyo")]),
    ] {
      let error = refusal(driver.send(name, body, on: tab))

      XCTAssertEqual(error?.code, .unsupportedCapability, name)
    }

    XCTAssertTrue(owned.directSettings.isDefault)
  }

  func testTimezoneNeverRunsEvenWhenItsCapabilityIsListedAndAvailable() async throws {
    let harness = try await make(available: direct.union([.timezone]))
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank", titled: "BLANK")
    let error = refusal(driver.send("set-timezone", ["zone": .string("Asia/Tokyo")], on: tab))

    XCTAssertEqual(error?.code, .unsupportedCapability)
    XCTAssertTrue(error?.message.contains("browser/timezone") == true)
  }

  func testTheLiveSetListsADirectNameOnlyWhenTheReportDoes() {
    XCTAssertEqual(
      BrowserCapabilities.set(adding: PrivateCapabilityReport(available: [.deviceScale])).names
        .subtracting(BrowserCapabilities.shipped.names),
      ["browser/device-scale"])
    XCTAssertEqual(
      BrowserCapabilities.set(adding: PrivateCapabilityReport(available: [])),
      BrowserCapabilities.shipped)
  }

  func testEveryLoadKindHasAName() {
    XCTAssertEqual(ResourceKind(mimeType: "text/html"), .document)
    XCTAssertEqual(ResourceKind(mimeType: "text/javascript"), .script)
    XCTAssertEqual(ResourceKind(mimeType: "application/javascript"), .script)
    XCTAssertEqual(ResourceKind(mimeType: "text/css"), .stylesheet)
    XCTAssertEqual(ResourceKind(mimeType: "image/png"), .image)
    XCTAssertEqual(ResourceKind(mimeType: "font/woff2"), .font)
    XCTAssertEqual(ResourceKind(mimeType: "video/mp4"), .media)
    XCTAssertEqual(ResourceKind(mimeType: "application/json"), .data)
    XCTAssertEqual(ResourceKind(mimeType: "application/octet-stream"), .other)
    XCTAssertEqual(ResourceKind(mimeType: nil), .other)
  }
}
