import AppKit
import BrowserTestSupport
import WebKit
import XCTest

@testable import AppletKit
@testable import BrowserApplet
@testable import BrowserInspector

/// A controller's raw protocol against real web views and the hidden inspector, through shared
/// dispatch, and the raw ring and hub on their own. Each test names the contract it pins.
@MainActor
final class BrowserRawTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/styled":
      return .html(
        """
        <html><head><style>#a { color: red; }</style></head><body><p id=a>hello</p><script>
        function flood(n, size) { for (var i = 0; i < n; i++) { console.log('m' + i + ' ' + 'x'.repeat(size)); } }
        </script></body></html>
        """)

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserInspectorRaw,
  ]

  private let capabilities: Set<PrivateCapability> = [
    .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging, .cssRules,
    .profiler, .rawProtocol,
  ]

  private func make(
    available: Set<PrivateCapability>? = nil, limits: RawEventLimits? = nil
  ) async throws -> BrowserHarness {
    var services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available ?? capabilities))

    if let limits { services.rawLimits = limits }

    let harness = try await BrowserHarness.make(
      services: services, hosting: .window, handler: Self.pages)

    // A server nobody stops listens to the end of the run.
    addTeardownBlock { @MainActor in harness.stop() }

    return harness
  }

  private func controller(_ harness: BrowserHarness, powers: Set<AppletCommandPermission>? = nil)
    -> ControllerDriver
  {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: "connection 1"))

    driver.powers = powers ?? self.powers

    return driver
  }

  private func opened(_ driver: ControllerDriver, _ path: String = "/styled") async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page loads") { !tab.isLoading && tab.currentURL != nil }

    return (reference, tab)
  }

  /// Every raw record of the tab so far, and the cursor after them.
  private func records(_ driver: ControllerDriver, _ tab: String, after: Int = 0) -> (
    [[String: JSONValue]], Int
  ) {
    var all: [[String: JSONValue]] = []
    var cursor = after

    while case .success(let reply)? = driver.send(
      "next-raw-events", ["cursor": .number(Double(cursor)), "timeout-ms": .number(0)], on: tab),
      case .object(let fields) = reply.value, case .array(let events)? = fields["events"],
      case .number(let next)? = fields["cursor"]
    {
      for case .object(let event) in events { all.append(event) }

      if Int(next) == cursor { break }

      cursor = Int(next)
    }

    return (all, cursor)
  }

  private func states(_ driver: ControllerDriver, _ tab: String) -> [String] {
    records(driver, tab).0.compactMap {
      if $0["kind"] == .string("state"), case .string(let state)? = $0["state"] { return state }

      return nil
    }
  }

  private func started(_ driver: ControllerDriver, _ tab: String) async throws {
    let reply = try driver.fields(driver.send("watch-raw", on: tab))

    XCTAssertEqual(reply["watching"], .bool(true))

    await driver.harness.eventually("the raw session is ready", seconds: 40) {
      self.states(driver, tab).contains("ready")
    }
  }

  /// Sends a raw call and returns the JSON the handle came to.
  private func raw(
    _ driver: ControllerDriver, _ tab: String, _ method: String, _ params: String = "{}"
  ) async throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: Data(params.utf8))
    let value = try JSONDecoder().decode(
      JSONValue.self, from: try JSONSerialization.data(withJSONObject: object))
    let reply = try driver.fields(
      driver.send("send-raw", ["method": .string(method), "params": value], on: tab))

    guard case .string(let handle)? = reply["handle"] else {
      XCTFail("no handle in \(reply)")
      throw AppletCommandError(.failed, "no handle")
    }

    guard case .text(let text) = try await driver.outcome(of: handle, on: tab) else {
      throw AppletCommandError(.failed, "the call failed")
    }

    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  // MARK: Permission and capability

  /// Catches a raw command that runs for a controller without the permission. Each of the four
  /// commands fails with permission-missing, and none starts an inspector.
  func testWithoutBrowserInspectorRawEveryCommandIsRefused() async throws {
    let harness = try await make()
    let driver = controller(harness, powers: [.browserNavigation, .browserRead, .browserDebug])
    let (tab, owned) = try await opened(driver)

    for (name, arguments) in [
      ("watch-raw", [String: JSONValue]()),
      ("raw-subscribe", ["events": .array([.string("Console.messageAdded")])]),
      ("send-raw", ["method": .string("Runtime.evaluate")]),
      ("next-raw-events", [:]),
    ] {
      let denied = driver.error(driver.send(name, arguments, on: tab))

      XCTAssertEqual(denied?.code, .permissionMissing, name)
    }

    XCTAssertFalse(owned.watchesRaw)
  }

  /// Catches a command that runs on a build where the capability is off. Each refuses and names
  /// the capability.
  func testEveryCommandRefusesByNameWhenTheCapabilityIsOff() async throws {
    let harness = try await make(available: capabilities.subtracting([.rawProtocol]))
    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    for name in ["watch-raw", "raw-subscribe", "send-raw", "next-raw-events"] {
      let denied = driver.error(
        driver.send(
          name,
          name == "raw-subscribe"
            ? ["events": .array([])]
            : name == "send-raw" ? ["method": .string("Runtime.evaluate")] : [:],
          on: tab))

      XCTAssertEqual(denied?.code, .unsupportedCapability, name)
      XCTAssertTrue(denied?.message.contains("browser/raw-inspector") ?? false, name)
    }
  }

  // MARK: Calls

  /// Catches a raw call that never answers, and a reply that arrives outside its handle. The call
  /// answers with a handle at once, a record names it, and the result reads as JSON. A call before
  /// the session is ready is refused with not-watching.
  func testASendAnswersAHandleAndTheResultReadsAsJson() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    let early = driver.error(
      driver.send("send-raw", ["method": .string("Runtime.evaluate")], on: tab))

    XCTAssertEqual(early?.code, .notFound)
    XCTAssertTrue(early?.message.contains("not-watching") ?? false)

    try await started(driver, tab)

    let answer = try await raw(
      driver, tab, "Runtime.evaluate", #"{"expression":"1 + 41","returnByValue":true}"#)

    XCTAssertEqual(
      ((answer["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue, 42)

    await driver.harness.eventually("a result record names the handle") {
      self.records(driver, tab).0.contains { $0["kind"] == .string("result") }
    }
  }

  /// Catches a table refusal that still sends, and a refusal that ends the session. The refusal
  /// answers with its class, and the next call works.
  func testARefusedMethodAnswersItsClassAndTheSessionGoesOn() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    let denied = driver.error(driver.send("send-raw", ["method": .string("Page.reload")], on: tab))

    XCTAssertEqual(denied?.code, .refused)
    XCTAssertTrue(
      denied?.message.contains("navigation-or-capture") ?? false, "\(String(describing: denied))")

    let answer = try await raw(driver, tab, "Console.getLoggingChannels")

    XCTAssertNotNil(answer["channels"])
    XCTAssertTrue(owned.watchesRaw)
  }

  /// Catches a command this WebKit dropped that answers a handle, or a refusal that does not say
  /// why. The refusal comes at once and names the command, and the next call works.
  func testACommandThisWebKitDroppedIsRefusedAtOnceAndTheSessionGoesOn() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    let connection = try XCTUnwrap(owned.inspectorSession?.live)

    connection.rawDrift["Canvas.requestNode"] =
      "raw command Canvas.requestNode is not registered for the page target"

    let denied = driver.error(
      driver.send(
        "send-raw",
        ["method": .string("Canvas.requestNode"), "params": .object(["canvasId": .string("1")])],
        on: tab))

    XCTAssertEqual(denied?.code, .refused)
    XCTAssertTrue(
      denied?.message.hasPrefix("method-refused:webkit-changed") ?? false,
      "\(String(describing: denied))")
    XCTAssertTrue(
      denied?.message.contains("Canvas.requestNode is not registered") ?? false,
      "\(String(describing: denied))")

    let answer = try await raw(driver, tab, "Console.getLoggingChannels")

    XCTAssertNotNil(answer["channels"])
  }

  /// Catches a result past the inline size that crosses as one piece, and a read that loses bytes.
  /// A result of 1 MiB comes whole through the transfer and the handle's chunks.
  func testAMegabyteResultComesThroughTheTransferAndReadsWhole() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    try await started(driver, tab)

    let answer = try await raw(
      driver, tab, "Runtime.evaluate",
      #"{"expression":"'x'.repeat(1048576)","returnByValue":true}"#)
    let value = ((answer["result"] as? [String: Any])?["value"] as? String) ?? ""

    XCTAssertEqual(value.count, 1_048_576)
  }

  /// Catches a result that stays readable after the grant lost the permission. The read refuses
  /// when the controller no longer holds raw, even for a handle it made while it did.
  func testLoweringRawBeforeReadResultRefusesTheRead() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    try await started(driver, tab)

    let reply = try driver.fields(
      driver.send(
        "send-raw", ["method": .string("Console.getLoggingChannels")], on: tab))

    guard case .string(let handle)? = reply["handle"] else { return XCTFail("\(reply)") }

    await driver.harness.eventually("the result is ready") {
      self.records(driver, tab).0.contains { $0["kind"] == .string("result") }
    }

    let denied = driver.error(
      driver.send(
        "read-result", ["handle": .string(handle), "offset": .number(0)], on: tab,
        holding: [.browserNavigation, .browserRead, .browserScript]))

    XCTAssertNotNil(denied, "a controller without raw read the result")
  }

  /// Catches a gesture that the controller was not granted. Emulating one needs browser input as
  /// well as raw, and a controller with both gets the call through.
  func testAGestureNeedsBrowserInputAsWell() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    try await started(driver, tab)

    let params: JSONValue = .object([
      "expression": .string("navigator.userActivation.isActive"), "emulateUserGesture": .bool(true),
      "returnByValue": .bool(true),
    ])
    let denied = driver.error(
      driver.send("send-raw", ["method": .string("Runtime.evaluate"), "params": params], on: tab))

    XCTAssertEqual(denied?.code, .permissionMissing)

    let granted = driver.send(
      "send-raw", ["method": .string("Runtime.evaluate"), "params": params], on: tab,
      holding: powers.union([.browserInput]))

    XCTAssertNil(driver.error(granted))
  }

  /// Catches a raw call that gives the page activation and leaves the tab unmarked, and one that
  /// only holds browser input and marks it. The mark follows the message's own emulateUserGesture
  /// parameter, not the controller's permission.
  func testAnEmulatedGestureMarksTheTabForItsProgramAndAPlainCallDoesNot() async throws {
    let harness = try await make()
    let driver = controller(harness, powers: powers.union([.browserInput]))
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    _ = try await raw(
      driver, tab, "Runtime.evaluate", #"{"expression":"1","returnByValue":true}"#)

    XCTAssertNil(owned.programInput, "a call with no gesture marked the tab")

    _ = try await raw(
      driver, tab, "Runtime.evaluate",
      #"{"expression":"1","returnByValue":true,"emulateUserGesture":false}"#)

    XCTAssertNil(owned.programInput, "a call that turned the gesture off marked the tab")

    _ = try await raw(
      driver, tab, "Runtime.evaluate",
      #"{"expression":"1","returnByValue":true,"emulateUserGesture":true}"#)

    XCTAssertEqual(owned.programInput?.source, driver.budget)
    XCTAssertEqual(owned.activations.outstanding, 0, "the answered call still counts as on its way")
  }

  /// Catches a gesture call that failed and still counts as on its way, so every later load waits for
  /// it and goes without fullscreen. The inspector refuses the context after the call was sent.
  func testAGestureCallThatTheInspectorRefusesIsAnswered() async throws {
    let harness = try await make()
    let driver = controller(harness, powers: powers.union([.browserInput]))
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    let answer = try? await raw(
      driver, tab, "Runtime.evaluate",
      #"{"expression":"1","contextId":987654,"emulateUserGesture":true}"#)

    XCTAssertNil(answer, "the call did not fail")
    XCTAssertEqual(owned.programInput?.source, driver.budget, "the call was never sent")
    XCTAssertEqual(owned.activations.outstanding, 0, "the failed call still counts as on its way")
  }

  /// Catches page code that a controller without browser script runs through raw. The call is
  /// refused as permission-missing and names browser script, a read still works, and a controller
  /// that holds both runs it.
  func testRawPageCodeNeedsBrowserScriptAsWell() async throws {
    let harness = try await make()
    let reader = controller(
      harness, powers: [.browserNavigation, .browserRead, .browserInspectorRaw])
    let (tab, _) = try await opened(reader)

    try await started(reader, tab)

    let denied = reader.error(
      reader.send(
        "send-raw",
        [
          "method": .string("Runtime.evaluate"),
          "params": .object(["expression": .string("1 + 1")]),
        ], on: tab))

    XCTAssertEqual(denied?.code, .permissionMissing)
    XCTAssertTrue(
      denied?.message.contains("browser script") ?? false, "\(String(describing: denied))")

    let edit = reader.error(
      reader.send(
        "send-raw",
        [
          "method": .string("DOM.setAttributeValue"),
          "params": .object([
            "nodeId": .number(1), "name": .string("a"), "value": .string("b"),
          ]),
        ], on: tab))

    XCTAssertEqual(edit?.code, .permissionMissing)

    let read = try await raw(reader, tab, "Console.getLoggingChannels")

    XCTAssertNotNil(read["channels"])

    let runner = controller(harness)
    let answer = try await raw(
      runner, tab, "Runtime.evaluate", #"{"expression":"1 + 41","returnByValue":true}"#)

    XCTAssertEqual(
      ((answer["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue, 42)
  }

  /// Catches a Stop in the pane that leaves raw running. Stop ends every inspector feature of the
  /// tab, so the raw session ends, its ring goes, and a read that waits on it fails.
  func testStopInThePaneEndsTheRawSessionAndFailsAWaitingRead() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    let (_, cursor) = records(driver, tab)
    var outcome: Result<AppletReply, AppletCommandError>?
    let waiting = driver.send(
      "next-raw-events", ["cursor": .number(Double(cursor)), "timeout-ms": .number(20000)],
      on: tab, observing: { outcome = $0 })

    XCTAssertNil(waiting, "the read should wait")

    owned.stopFromPane()

    XCTAssertFalse(owned.watchesRaw)

    guard case .failure(let error)? = outcome else {
      return XCTFail("\(String(describing: outcome))")
    }

    XCTAssertTrue(error.message.contains("bridge-ended"), error.message)
    XCTAssertTrue(error.message.contains("user-stopped"), error.message)

    let read = driver.error(driver.send("next-raw-events", [:], on: tab))

    XCTAssertEqual(read?.code, .notFound)
  }

  // MARK: Events

  /// Catches raw traffic that evicts the typed history. After 2,000 raw console events, the typed
  /// ring still holds the page's load, and the raw ring holds its own newest events.
  func testAFloodOfRawEventsLeavesTheTypedRingReadable() async throws {
    let harness = try await make()
    let driver = controller(harness, powers: powers.union([.browserScript]))
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    let subscribed = driver.send(
      "raw-subscribe", ["events": .array([.string("Console.messageAdded")])], on: tab)

    XCTAssertNil(driver.error(subscribed))

    await driver.harness.eventually("the subscription is in force") {
      self.states(driver, tab).contains("subscribed")
    }

    _ = try await owned.webView.evaluateJavaScript("flood(2000, 10); 0")

    await driver.harness.eventually("raw events arrive", seconds: 30) {
      self.records(driver, tab).0.contains { $0["kind"] == .string("event") }
    }

    let typed = try driver.events(on: tab, after: 0).events

    XCTAssertTrue(
      typed.contains { $0["kind"] == .string("navigation-finished") },
      "the load left the typed ring: \(typed.count) events")
    XCTAssertTrue(typed.allSatisfy { $0["kind"] != .string("event") })
  }

  /// Catches a read reply that passes the wire limit, and a cursor that loses unread events. Three
  /// events near the event limit come back in replies that each fit, with every event once.
  func testReplyFitsTheWireAndUnreadEventsStayBehindTheCursor() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)
    _ = driver.send(
      "raw-subscribe", ["events": .array([.string("Console.messageAdded")])], on: tab)

    await driver.harness.eventually("the subscription is in force") {
      self.states(driver, tab).contains("subscribed")
    }

    let head = records(driver, tab)

    _ = try await owned.webView.evaluateJavaScript("flood(6, 5000); 0")

    var seen: [String] = []
    var cursor = head.1

    await driver.harness.eventually("six events arrive", seconds: 30) {
      guard
        case .success(let reply)? = driver.send(
          "next-raw-events", ["cursor": .number(Double(cursor)), "timeout-ms": .number(0)], on: tab),
        case .object(let fields) = reply.value, case .array(let events)? = fields["events"],
        case .number(let next)? = fields["cursor"]
      else { return false }

      let size = (try? JSONEncoder().encode(reply.value).count) ?? Int.max

      XCTAssertLessThanOrEqual(size, 63 * 1024, "a reply passed the script reply payload")

      for case .object(let event) in events {
        if event["kind"] == .string("event"), case .object(let params)? = event["params"],
          case .object(let message)? = params["message"], case .string(let text)? = message["text"]
        {
          seen.append(String(text.prefix(2)))
        }
      }

      cursor = Int(next)

      return seen.count >= 6
    }

    XCTAssertEqual(seen, ["m0", "m1", "m2", "m3", "m4", "m5"])
  }

  /// Catches a second waiting read that goes unrefused. One read waits per tab, and a second is busy.
  func testOnlyOneReadWaitsOnATab() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, _) = try await opened(driver)

    try await started(driver, tab)

    let (_, cursor) = records(driver, tab)
    let first = driver.send(
      "next-raw-events", ["cursor": .number(Double(cursor)), "timeout-ms": .number(20000)], on: tab)

    XCTAssertNil(first, "the first read should wait")

    let second = driver.error(
      driver.send(
        "next-raw-events", ["cursor": .number(Double(cursor)), "timeout-ms": .number(20000)],
        on: tab))

    XCTAssertEqual(second?.code, .busy)
  }

  // MARK: Ends

  /// Catches raw state that outlives its run. Ending the run discards the ring, so the next read is
  /// refused, and the run holds no raw bytes.
  func testARunEndDiscardsTheRingAndTheBytes() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)
    _ = driver.send(
      "raw-subscribe", ["events": .array([.string("Console.messageAdded")])], on: tab)
    _ = try await owned.webView.evaluateJavaScript("console.log('one'); 0")

    await driver.harness.eventually("a raw event is retained") {
      harness.applet.rawHub.bytes(ownedBy: driver.grant) > 0
    }

    harness.applet.endRun(of: driver.grant)

    XCTAssertEqual(harness.applet.rawHub.bytes(ownedBy: driver.grant), 0)
    XCTAssertFalse(owned.watchesRaw)

    let read = driver.error(driver.send("next-raw-events", [:], on: tab))

    XCTAssertEqual(read?.code, .notFound)
  }

  /// Catches a stop that leaves the session behind. Turning watch-raw off ends it, discards the
  /// ring, and a restart begins a new generation that an old cursor cannot read.
  func testStoppingAndRestartingMakesANewGeneration() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver)

    try await started(driver, tab)

    guard
      case .success(let first)? = driver.send("next-raw-events", [:], on: tab),
      case .object(let before) = first.value, case .number(let generation)? = before["generation"]
    else { return XCTFail("no generation") }

    _ = driver.send("watch-raw", ["enabled": .bool(false)], on: tab)

    XCTAssertFalse(owned.watchesRaw)
    XCTAssertEqual(harness.applet.rawHub.bytes(ownedBy: driver.grant), 0)

    try await started(driver, tab)

    let stale = driver.error(
      driver.send(
        "next-raw-events", ["cursor": .number(0), "generation": .number(generation)], on: tab))

    XCTAssertEqual(stale?.code, .notFound)
    XCTAssertTrue(stale?.message.contains("bridge-ended") ?? false)
  }

  // MARK: The hub and the ring

  /// Catches a ring that keeps what it must drop. The ring evicts the oldest past its count, drops
  /// an event past its own limit without storing it, and refuses what would pass the run's bytes.
  func testTheRingEvictsDropsOversizedAndRefusesPastTheRunLimit() {
    var ring = RawEventRing(
      limits: RawEventLimits(events: 3, bytes: 10_000, eventBytes: 200, runBytes: 600))

    func event(_ size: Int) -> JSONValue {
      .object(["kind": .string("event"), "text": .string(String(repeating: "x", count: size))])
    }

    for _ in 0..<5 { ring.append(event(10), runBytes: 0) }

    XCTAssertEqual(ring.entries.count, 3)
    XCTAssertEqual(ring.dropped["evicted"], 2)
    XCTAssertEqual(ring.newest, 5)

    ring.append(event(300), runBytes: 0)

    XCTAssertEqual(ring.dropped["oversized"], 1)
    XCTAssertEqual(ring.newest, 5, "an oversized event took a cursor")

    ring.append(event(100), runBytes: 590)

    XCTAssertEqual(ring.dropped["run-limit"], 1)
    XCTAssertEqual(ring.dropTotal, 4)
  }

  /// Catches a read that loses events when the reply budget cuts it short.
  func testAReadTakesWhatFitsAndLeavesTheRestBehindTheCursor() {
    var ring = RawEventRing()

    for index in 0..<4 {
      ring.append(
        .object(["n": .number(Double(index)), "pad": .string(String(repeating: "p", count: 4000))]),
        runBytes: 0)
    }

    let first = ring.read(after: 0, budget: 9000)

    XCTAssertEqual(first.events.count, 2)
    XCTAssertEqual(first.cursor, 2)

    let second = ring.read(after: first.cursor, budget: 9000)

    XCTAssertEqual(second.events.count, 2)
    XCTAssertEqual(second.cursor, 4)

    let tiny = ring.read(after: 0, budget: 10)

    XCTAssertEqual(tiny.events.count, 1, "the first entry always fits")
  }

  /// Catches a waiting read that outlives its grant or its session. At completion it rechecks the
  /// permission and the generation, and either failure fails the call.
  func testAWaitingReadRechecksItsGrantAndItsSession() {
    let hub = BrowserRawHub(limits: RawEventLimits(), scheduler: { _, _ in {} })
    let tab = AppletTabID(epoch: 1, serial: 1)
    let owner = AppletCaller(grant: "g")

    hub.begin(tab: tab, owner: owner)

    func wait(after cursor: UInt64) -> PendingReply? {
      guard
        case .pending(let reply)? = try? hub.read(
          tab: tab, cursor: cursor, generation: nil, timeout: 5000)
      else { return nil }

      return reply
    }

    var outcome: Result<AppletReply, AppletCommandError>?
    let lowered = wait(after: 0)

    XCTAssertNotNil(lowered)

    lowered?.currentPermissions = { [] }
    lowered?.attach { outcome = $0 }

    hub.record(.object(["kind": .string("event")]), on: tab)

    guard case .failure(let error)? = outcome else {
      return XCTFail("\(String(describing: outcome))")
    }

    XCTAssertEqual(error.code, .permissionMissing)

    var replaced: Result<AppletReply, AppletCommandError>?
    let across = wait(after: 1)

    XCTAssertNotNil(across)

    across?.currentPermissions = { [.browserInspectorRaw] }
    across?.attach { replaced = $0 }

    hub.begin(tab: tab, owner: owner)

    guard case .failure(let ended)? = replaced else {
      return XCTFail("\(String(describing: replaced))")
    }

    XCTAssertTrue(ended.message.contains("bridge-ended"), ended.message)
    XCTAssertEqual(hub.waitCount, 0)
    XCTAssertThrowsError(try hub.read(tab: tab, cursor: 0, generation: 1, timeout: 0))
  }

  /// Catches a run budget that raw cannot spend. A ring that would pass the run's bytes drops the
  /// event as run-limit and counts it.
  func testAnEightMegabyteAggregateHoldsAcrossRings() {
    let hub = BrowserRawHub(
      limits: RawEventLimits(events: 100, bytes: 1_000_000, eventBytes: 1000, runBytes: 3000),
      scheduler: { _, _ in {} })
    let owner = AppletCaller(grant: "g")
    let first = AppletTabID(epoch: 1, serial: 1)
    let second = AppletTabID(epoch: 1, serial: 2)

    hub.begin(tab: first, owner: owner)
    hub.begin(tab: second, owner: owner)

    let padded: JSONValue = .object(["pad": .string(String(repeating: "x", count: 900))])

    for _ in 0..<3 { hub.record(padded, on: first) }

    hub.record(padded, on: second)

    XCTAssertLessThanOrEqual(hub.bytes(ownedBy: owner), 3000)

    guard
      case .immediate(.object(let reply))? = try? hub.read(
        tab: second, cursor: 0, generation: nil, timeout: 0),
      case .object(let dropped)? = reply["dropped"]
    else { return XCTFail("no reply") }

    XCTAssertEqual(dropped["run-limit"], .number(1))

    hub.end(tab: first, reason: "test")
    hub.end(tab: second, reason: "test")

    XCTAssertEqual(hub.bytes(ownedBy: owner), 0)
  }

  /// Catches a raw session that a change of control ended and a controller is told nothing about.
  /// The read after the end names the change and its number, and a waiting read fails with it. An
  /// end for another reason names no change.
  func testASessionEndedByAChangeOfControlNamesTheChange() {
    let hub = BrowserRawHub(limits: RawEventLimits(), scheduler: { _, _ in {} })
    let tab = AppletTabID(epoch: 1, serial: 1)
    let owner = AppletCaller(grant: "g")

    hub.begin(tab: tab, owner: owner)

    var outcome: Result<AppletReply, AppletCommandError>?

    guard
      case .pending(let waiting)? = try? hub.read(
        tab: tab, cursor: 0, generation: nil, timeout: 5000)
    else { return XCTFail("the read did not wait") }

    waiting.attach { outcome = $0 }
    hub.noteChangeOfControl([tab: 7])
    hub.end(tab: tab, reason: "run-ended")
    hub.endChangeOfControl()

    guard case .failure(let failed)? = outcome else {
      return XCTFail("\(String(describing: outcome))")
    }

    XCTAssertTrue(failed.message.contains("change of control 7"), failed.message)
    XCTAssertEqual(hub.lastChangeOfControl(tab), 7)

    XCTAssertThrowsError(try hub.read(tab: tab, cursor: 0, generation: nil, timeout: 0)) { error in
      XCTAssertTrue(
        (error as? AppletCommandError)?.message.contains("change of control 7") == true, "\(error)")
    }

    hub.begin(tab: tab, owner: owner)
    hub.end(tab: tab, reason: "stopped")

    XCTAssertNil(hub.lastChangeOfControl(tab), "an end for another reason kept the old number")

    XCTAssertThrowsError(try hub.read(tab: tab, cursor: 0, generation: nil, timeout: 0)) { error in
      XCTAssertFalse(
        (error as? AppletCommandError)?.message.contains("change of control") == true, "\(error)")
    }
  }
}
