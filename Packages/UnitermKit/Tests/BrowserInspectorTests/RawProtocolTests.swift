import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// How a controller's raw protocol calls act on a real web view through the hidden frontend. Each
/// test names the contract it pins and the break it would catch.
@MainActor
final class RawProtocolTests: XCTestCase {
  let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(
      available: [
        .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging, .cssRules,
        .profiler, .rawProtocol,
      ]))

  final class Heard {
    var events: [InspectorEvent] = []
    var losses: [String: Int] = [:]
    var ends: [InspectorWatchEnd] = []
  }

  @MainActor
  struct Rig {
    var server: FixtureServer
    var other: FixtureServer
    var fixture: InspectorFixture
    var control: RawControl
    var heard: Heard
    var session: InspectorTabSession

    var connection: InspectorConnection { session.live! }
  }

  /// The port of the second server, which the page embeds as a cross-origin frame. The page
  /// handler runs on the server's queue, so the value is set before any page loads.
  nonisolated(unsafe) static var crossPort = 0

  private static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/frame":
      return .html("<html><body>frame</body></html>")

    case "/w.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data("var wv = 41; self.onmessage = function () { postMessage(1); };".utf8))

    default:
      return .html(
        """
        <html><head><style>#a { color: red; }</style></head><body>
        <p id=a>hello</p><iframe src="/frame"></iframe>
        <iframe src="http://localhost:\(crossPort)/"></iframe>
        <script>
        var pagev = 7; indexedDB.open('db1', 1);
        function startWorker() { window.w = new Worker('/w.js'); }
        function flood(n) { for (var i = 0; i < n; i++) { console.log('line ' + i); } }
        </script></body></html>
        """)
    }
  }

  override func tearDown() async throws {
    InspectorRawAdmission.parseChars = 32 * 1024 * 1024
  }

  private func rig(subscriptions: Bool = false) async throws -> Rig {
    let other = try await FixtureServer.start(handler: { _ in
      .html(
        "<html><head><style>#c { color: blue; }</style></head><body><p id=c>o</p></body></html>")
    })

    Self.crossPort = Int(other.port)

    let server = try await FixtureServer.start(handler: Self.pages)
    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let control = try await RawControl.start(
      on: fixture.webView, gate: gate, session: session,
      onEvent: { heard.events.append($0) },
      onLoss: { heard.losses[$0, default: 0] += $1 },
      onEnd: { heard.ends.append($0) })

    return Rig(
      server: server, other: other, fixture: fixture, control: control, heard: heard,
      session: session)
  }

  private func finish(_ rig: Rig) async {
    await rig.control.stop()
    rig.server.stop()
    rig.other.stop()
  }

  private func call(
    _ rig: Rig, _ method: String, _ params: String = "{}", worker: String? = nil,
    activation: PageActivation = .none, script: Bool = true
  ) async throws -> [String: Any] {
    let data = try await rig.control.send(
      method: method, paramsJSON: params, worker: worker, activation: activation,
      script: script)

    return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private func refusal(
    _ rig: Rig, _ method: String, _ params: String = "{}", script: Bool = true
  ) async -> String? {
    do {
      _ = try await call(rig, method, params, script: script)

      return nil
    } catch let error as RawError {
      return error.name
    } catch {
      return "\(error)"
    }
  }

  private func stats(_ rig: Rig) async throws -> [String: Any] {
    try await rig.connection.session!.client.deliver(["op": "stats"])
  }

  private func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  /// The frontend's own list of the page's execution contexts, by name and type.
  private func contexts(_ rig: Rig) async throws -> [[String: Any]] {
    let frontend = rig.connection.session!.frontend
    let text = try await frontend.callAsyncJavaScript(
      """
      var out = [];
      Array.from(WI.networkManager.frames).forEach(function (f) {
        f.executionContextList.contexts.forEach(function (c) {
          out.push({id: c.id, type: c.type, name: c.name, frame: f.url});
        });
      });
      return JSON.stringify(out);
      """, arguments: [:], in: nil, contentWorld: .page)

    return try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data((text as? String ?? "[]").utf8))
        as? [[String: Any]])
  }

  // MARK: The table

  /// Catches a command the shipped frontend registers that the table never classified, and a
  /// table entry for a command that does not exist. A command the table does not name is denied,
  /// so a new WebKit command stays out until someone reads it.
  func testTheTableClassifiesEveryRegisteredCommandAndEveryEventIsAdmittedOrExcluded() {
    let registered = Set(RegistrySnapshot.pageCommands)
    let named = Set(InspectorRawAdmission.table.keys)

    XCTAssertEqual(registered.count, 239)
    XCTAssertEqual(registered.subtracting(named), [], "registered commands the table lacks")

    let extra = named.subtracting(registered)

    XCTAssertEqual(
      extra, ["DOM.getDataBindingsForNode", "DOM.getAssociatedDataForNode"],
      "table entries no page target registers")

    for name in extra { XCTAssertFalse(InspectorRawAdmission.isAdmitted(name)) }

    XCTAssertEqual(RegistrySnapshot.pageEvents.count, 110)

    for event in RegistrySnapshot.pageEvents {
      let domain = String(event.split(separator: ".")[0])
      let excluded =
        InspectorRawAdmission.excludedEvents.contains(event)
        || InspectorRawAdmission.excludedEventDomains.contains(domain)

      XCTAssertEqual(InspectorRawAdmission.admits(event: event), !excluded, event)
    }

    XCTAssertFalse(InspectorRawAdmission.admits(event: "Foo.bar-baz"))
    XCTAssertTrue(InspectorRawAdmission.isAdmitted("Runtime.evaluate"))
    XCTAssertEqual(InspectorRawAdmission.classify("Made.up"), .refused(.unknown))

    for reason in RawRefusal.allCases where reason != .unknown {
      XCTAssertTrue(
        InspectorRawAdmission.table.values.contains(.refused(reason)), "no command is \(reason)")
    }
  }

  /// Catches a table that admits a command the frontend renamed or re-shaped. The signature of
  /// every admitted command is part of the table, and a live registration that differs is drift.
  func testASignatureThatDriftsIsReportedAndAMissingCommandIsToo() {
    var live: [String: String?] = [:]

    for (name, signature) in InspectorRawAdmission.signatures { live[name] = signature }

    XCTAssertEqual(InspectorRawAdmission.drift(live: live), [:])

    live["DOM.querySelector"] = .some("nodeId:number,selector:string,extra:number")
    live["Runtime.evaluate"] = .some(nil)

    let found = InspectorRawAdmission.drift(live: live)

    XCTAssertEqual(found.keys.sorted(), ["DOM.querySelector", "Runtime.evaluate"])
    XCTAssertTrue(found["DOM.querySelector"]?.contains("extra:number") ?? false, "\(found)")
    XCTAssertTrue(found["Runtime.evaluate"]?.contains("is not registered") ?? false, "\(found)")
  }

  /// The real frontend registers what the table expects. A change in WebKit that moves a signature
  /// would show here. The two canvas commands are the ones WebKit 22626 no longer registers.
  func testTheLiveFrontendMatchesTheTable() async throws {
    let rig = try await rig()

    let known: Set<String> = ["Canvas.requestNode", "Canvas.requestClientNodes"]

    XCTAssertEqual(rig.connection.rawDrift.filter { !known.contains($0.key) }, [:])
    await finish(rig)
  }

  /// Catches a WebKit that drops or changes one command and takes all of raw with it. The changed
  /// command is refused by name before anything is sent, and the other commands answer.
  func testACommandThatDriftedIsRefusedAloneAndTheRestAnswer() async throws {
    let server = try await FixtureServer.start(handler: Self.pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    var drifted = InspectorRawAdmission.signatures

    drifted["DOM.querySelector"] = "nodeId:string,selector:string"
    drifted["Canvas.noLongerRegistered"] = "canvasId:string"

    let session = InspectorTabSession(
      view: fixture.webView, timeouts: .init(), makeLink: nil, rawExpectations: drifted)
    let control: RawControl

    do {
      control = try await RawControl.start(
        on: fixture.webView, gate: gate, session: session, onEvent: { _ in }, onLoss: { _, _ in },
        onEnd: { _ in })
    } catch let failure as InspectorStartFailure {
      return XCTFail("raw did not start: \(failure.end)")
    }

    do {
      _ = try await control.send(
        method: "DOM.querySelector", paramsJSON: #"{"nodeId":1,"selector":"p"}"#, worker: nil,
        activation: .none, script: true)

      XCTFail("a drifted command was sent")
    } catch let error as RawError {
      XCTAssertEqual(error, .refused("method-refused:webkit-changed"))
    }

    let data = try await control.send(
      method: "Runtime.evaluate", paramsJSON: #"{"expression":"pagev","returnByValue":true}"#,
      worker: nil, activation: .none, script: true)
    let answer = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])

    XCTAssertEqual(
      ((answer["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue, 7)

    await control.stop()
  }

  /// Catches raw access that starts with no way to release what its calls make, and a raw failure
  /// that takes the rest of the session with it. A drifted reset command fails the raw attach with
  /// its reason, and a console watch on the same view keeps delivering.
  func testADriftedResetFailsRawOnlyAndTheConsoleWatchKeepsDelivering() async throws {
    let server = try await FixtureServer.start(handler: Self.pages)

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    var drifted = InspectorRawAdmission.signatures

    drifted["Runtime.releaseObjectGroup"] = "objectGroup:number"

    let session = InspectorTabSession(
      view: fixture.webView, timeouts: .init(), makeLink: nil, rawExpectations: drifted)
    var messages = 0
    let console = try await ConsoleWatch.start(
      on: fixture.webView, gate: gate, session: session,
      onEntry: { _ in messages += 1 }, onLoss: { _, _ in }, onEnd: { _ in })

    do {
      _ = try await RawControl.start(
        on: fixture.webView, gate: gate, session: session, onEvent: { _ in }, onLoss: { _, _ in },
        onEnd: { _ in })

      XCTFail("a drifted frontend reached raw readiness")
    } catch let failure as InspectorStartFailure {
      guard case .connectFailed(let why) = failure.end else { return XCTFail("\(failure)") }

      XCTAssertTrue(why.contains("raw-drift") && why.contains("Runtime.releaseObjectGroup"), why)
    }

    _ = try? await fixture.webView.evaluateJavaScript("console.log('after'); 0")

    let heard = await until { messages > 0 }

    XCTAssertTrue(heard, "the console watch stopped delivering")
    XCTAssertTrue(session.isActive(.console))

    await console.stop()
  }

  // MARK: Admitted calls

  /// Catches a raw call that never reaches the page, and a getDocument that rebinds the tree. Two
  /// getDocument calls must answer the same root, and a node id from the first must still answer
  /// after the second.
  func testADomChainAnswersAndAGetDocumentNeverRebindsTheTree() async throws {
    let rig = try await rig()

    let first = try await call(rig, "DOM.getDocument")
    let root = try XCTUnwrap(
      ((first["root"] as? [String: Any])?["nodeId"] as? NSNumber)?.intValue)
    let found = try await call(
      rig, "DOM.querySelector", "{\"nodeId\":\(root),\"selector\":\"#a\"}")
    let node = try XCTUnwrap((found["nodeId"] as? NSNumber)?.intValue)
    let html = try await call(rig, "DOM.getOuterHTML", "{\"nodeId\":\(node)}")

    XCTAssertEqual(html["outerHTML"] as? String, "<p id=\"a\">hello</p>")

    let second = try await call(rig, "DOM.getDocument")

    XCTAssertEqual(
      ((second["root"] as? [String: Any])?["nodeId"] as? NSNumber)?.intValue, root)

    let again = try await call(
      rig, "DOM.querySelector", "{\"nodeId\":\(root),\"selector\":\"#a\"}")

    XCTAssertEqual((again["nodeId"] as? NSNumber)?.intValue, node)

    let styles = try await call(
      rig, "CSS.getMatchedStylesForNode", "{\"nodeId\":\(node)}")

    XCTAssertNotNil(styles["matchedCSSRules"])
    await finish(rig)
  }

  /// Catches the typed route breaking after raw DOM traffic. The typed matched-rules read uses the
  /// frontend's own document, which a raw getDocument must leave alone.
  func testTheTypedMatchedStylesStillWorkAfterRawDomTraffic() async throws {
    let rig = try await rig()
    let debug = try await DebugControl.start(
      on: rig.fixture.webView, gate: gate, session: rig.session, clock: ManualClock(),
      onPause: { _ in }, onNotice: { _ in }, onEnd: { _ in })

    _ = try await call(rig, "DOM.getDocument")
    _ = try await call(rig, "DOM.getDocument")

    let rules = try await debug.matchedStyles(selector: "#a")

    XCTAssertTrue(rules.rules.contains { $0.selector == "#a" }, "\(rules)")

    await debug.stop()
    await finish(rig)
  }

  // MARK: Refusals

  /// Catches a refusal that still sends. Each class of refusal answers before anything goes to the
  /// frontend, and the frontend's own check refuses a command that skipped the host's.
  func testEveryRefusalClassIsRefusedBeforeASendAndTheBridgeChecksTheTableToo() async throws {
    let rig = try await rig()

    for (method, reason) in [
      ("Runtime.enable", RawRefusal.frontendOwned), ("Debugger.pause", .typedRoute),
      ("Heap.snapshot", .unboundedBulk), ("Page.getCookies", .sharedScope),
      ("CSS.addRule", .noReset), ("DOM.highlightNode", .userVisible),
      ("Page.reload", .navigationOrCapture), ("Debugger.getScriptSource", .unmeasured),
      ("Canvas.requestContent", .navigationOrCapture),
      ("LayerTree.requestContent", .navigationOrCapture), ("Made.up", .unknown),
    ] {
      let refused = await refusal(rig, method)

      XCTAssertEqual(refused, "method-refused:\(reason.rawValue)", method)
    }

    let before = try await stats(rig)

    XCTAssertEqual((before["rawSent"] as? NSNumber)?.intValue, 0)

    let direct = try await rig.connection.session!.client.deliver([
      "op": "raw-send", "method": "Page.reload", "params": [String: Any](), "transfer": 1,
      "requestId": 1,
    ])

    XCTAssertEqual(direct["error"] as? String, "raw:method-refused")

    let after = try await stats(rig)

    XCTAssertEqual((after["rawSent"] as? NSNumber)?.intValue, 0, "a refused call took an id")
    await finish(rig)
  }

  /// Catches a parameter that reaches the clipboard, the frontend's history, or a gesture the
  /// caller was not granted. The host and the frontend each refuse them.
  func testDangerousParametersAreRefusedByTheHostAndByTheBridge() async throws {
    let rig = try await rig()

    let flags = [
      ("includeCommandLineAPI", "true", "bad-parameters"),
      ("saveResult", "true", "bad-parameters"),
      ("emulateUserGesture", "true", "needs-browser-input"),
    ]

    for (name, value, reason) in flags {
      let refused = await refusal(
        rig, "Runtime.evaluate", "{\"expression\":\"1\",\"\(name)\":\(value)}")

      XCTAssertEqual(refused, reason, name)

      let direct = try await rig.connection.session!.client.deliver([
        "op": "raw-send", "method": "Runtime.evaluate", "transfer": 1, "requestId": 1,
        "script": true, "params": ["expression": "1", name: true],
      ])

      XCTAssertEqual(direct["error"] as? String, "raw:\(reason)", name)
    }

    var marks = 0

    let granted = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"1\",\"emulateUserGesture\":true}",
      activation: .forProgram(mark: { marks += 1 }))

    XCTAssertNotNil(granted["result"])
    XCTAssertEqual(marks, 1, "the refused calls marked, or the sent call did not")

    let stats = try await stats(rig)

    XCTAssertEqual((stats["rawSent"] as? NSNumber)?.intValue, 1, "only the granted call was sent")
    await finish(rig)
  }

  /// Catches a context or object of uniterm's own content worlds reaching the page protocol. A
  /// named world's context is of type user and refused, an object id that names it is refused, a
  /// format the frontend does not know is refused, and a page-world frame's context still works.
  func testUnitermsOwnWorldsAreUnreachableAndAFramesPageWorldIsNot() async throws {
    let rig = try await rig()
    let world = WKContentWorld.world(name: "uniterm.test-world")

    _ = try? await rig.fixture.webView.evaluateJavaScript(
      "var secret = 1; 1", in: nil, contentWorld: world)

    var list = try await contexts(rig)

    for _ in 0..<100
    where !list.contains(where: { ($0["name"] as? String) == "uniterm.test-world" }) {
      try await Task.sleep(for: .milliseconds(50))

      list = try await contexts(rig)
    }

    let user = try XCTUnwrap(
      list.first { ($0["name"] as? String) == "uniterm.test-world" }, "\(list)")
    let userId = try XCTUnwrap((user["id"] as? NSNumber)?.intValue)

    XCTAssertEqual(user["type"] as? String, "user")

    let userRefused = await refusal(
      rig, "Runtime.evaluate", "{\"expression\":\"1\",\"contextId\":\(userId)}")

    XCTAssertEqual(userRefused, "context-refused")

    let forged = await refusal(
      rig, "Runtime.getProperties",
      "{\"objectId\":\"{\\\"injectedScriptId\\\":\(userId),\\\"id\\\":1}\"}")

    XCTAssertEqual(forged, "object-refused")

    for text in [
      "{\\\"id\\\":1}", "not json", "{\\\"injectedScriptId\\\":1,\\\"id\\\":1,\\\"x\\\":2}",
    ] {
      let odd = await refusal(rig, "Runtime.getProperties", "{\"objectId\":\"\(text)\"}")

      XCTAssertEqual(odd, "object-refused", text)
    }

    let frame = try XCTUnwrap(
      list.first {
        ($0["type"] as? String) == "normal" && ($0["frame"] as? String)?.hasSuffix("/frame") == true
      })
    let frameId = try XCTUnwrap((frame["id"] as? NSNumber)?.intValue)
    let answer = try await call(
      rig, "Runtime.evaluate",
      "{\"expression\":\"location.pathname\",\"contextId\":\(frameId),\"returnByValue\":true}")

    XCTAssertEqual(((answer["result"] as? [String: Any])?["value"]) as? String, "/frame")
    await finish(rig)
  }

  /// Catches a raw call that names storage of another origin. The table's origin rule runs in the
  /// frontend before anything is sent, so the call takes no id.
  func testStorageOfAnotherOriginIsRefusedBeforeASend() async throws {
    let rig = try await rig()
    let own = rig.server.url("/").absoluteString.dropLast()

    let names = try await call(
      rig, "IndexedDB.requestDatabaseNames", "{\"securityOrigin\":\"\(own)\"}")

    XCTAssertEqual(names["databaseNames"] as? [String], ["db1"])

    let before = (try await stats(rig)["rawSent"] as? NSNumber)?.intValue

    let elsewhere = rig.other.url("/").absoluteString.dropLast()
    let refused = await refusal(
      rig, "IndexedDB.requestDatabaseNames", "{\"securityOrigin\":\"\(elsewhere)\"}")

    XCTAssertEqual(refused, "origin-refused")

    let storage = await refusal(
      rig, "DOMStorage.getDOMStorageItems",
      "{\"storageId\":{\"securityOrigin\":\"\(elsewhere)\",\"isLocalStorage\":true}}")

    XCTAssertEqual(storage, "origin-refused")

    let big = await refusal(
      rig, "IndexedDB.requestData",
      "{\"securityOrigin\":\"\(own)\",\"databaseName\":\"db1\",\"objectStoreName\":\"s\",\"indexName\":\"\",\"skipCount\":0,\"pageSize\":101}"
    )

    XCTAssertEqual(big, "bad-parameters")

    let after = (try await stats(rig)["rawSent"] as? NSNumber)?.intValue

    XCTAssertEqual(before, after, "a refused call took an id")
    await finish(rig)
  }

  // MARK: Page code, ids, and frames

  private func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "\"", with: "\\\"")
  }

  /// An object the hidden frontend itself holds, in the page's world, with an id that a raw call
  /// could guess.
  private func frontendHeldObject(_ rig: Rig) async throws -> String {
    let held = try await rig.connection.session!.frontend.callAsyncJavaScript(
      """
      return await new Promise(function (resolve) {
        WI.runtimeManager.evaluateInInspectedWindow("({secret: 42})", {objectGroup: "frontend-held", includeCommandLineAPI: false, doNotPauseOnExceptionsAndMuteConsole: true, returnByValue: false, generatePreview: false}, function () {
          var found = Array.from(arguments).find(function (a) { return a && a.objectId; });
          resolve(found ? found.objectId : "");
        });
      });
      """, arguments: [:], in: nil, contentWorld: .page)

    return try XCTUnwrap(held as? String)
  }

  /// Catches a raw command that runs page code for a controller that never got browser script.
  /// Page code can write storage and cookies, send requests, and navigate, which the table refuses
  /// in their own commands. The host and the frontend each refuse it, and a read still works.
  func testRunningPageCodeNeedsBrowserScriptAsWell() async throws {
    let rig = try await rig()

    for (method, params) in [
      ("Runtime.evaluate", "{\"expression\":\"1\"}"),
      ("DOM.setAttributeValue", "{\"nodeId\":1,\"name\":\"a\",\"value\":\"b\"}"),
      ("CSS.setStyleSheetText", "{\"styleSheetId\":\"1\",\"text\":\"\"}"),
    ] {
      let refused = await refusal(rig, method, params, script: false)

      XCTAssertEqual(refused, "needs-browser-script", method)
    }

    let direct = try await rig.connection.session!.client.deliver([
      "op": "raw-send", "method": "Runtime.evaluate", "transfer": 1, "requestId": 1,
      "params": ["expression": "1"],
    ])

    XCTAssertEqual(direct["error"] as? String, "raw:needs-browser-script")

    let stats = try await stats(rig)

    XCTAssertEqual((stats["rawSent"] as? NSNumber)?.intValue, 0, "a refused call took an id")

    let read = try await call(rig, "DOM.getDocument", script: false)

    XCTAssertNotNil(read["root"])
    await finish(rig)
  }

  /// Catches an object id that rides in `arguments`, where a top-level check never looks. An id of
  /// a content world's context is refused as an unknown object, and one the frontend holds as not
  /// issued. WebKit refused the content-world argument too, measured with a connection that admits
  /// every method, so the check is the host's own and not WebKit's.
  func testAnObjectIdInArgumentsIsConfinedLikeATopLevelOne() async throws {
    let rig = try await rig()
    let world = WKContentWorld.world(name: "uniterm.test-world")

    _ = try? await rig.fixture.webView.evaluateJavaScript(
      "var secret = 1; 1", in: nil, contentWorld: world)

    var list = try await contexts(rig)

    for _ in 0..<100
    where !list.contains(where: { ($0["name"] as? String) == "uniterm.test-world" }) {
      try await Task.sleep(for: .milliseconds(50))

      list = try await contexts(rig)
    }

    let user = try XCTUnwrap(list.first { ($0["name"] as? String) == "uniterm.test-world" })
    let userId = try XCTUnwrap((user["id"] as? NSNumber)?.intValue)
    let made = try await call(rig, "Runtime.evaluate", "{\"expression\":\"({a: 1})\"}")
    let object = try XCTUnwrap(((made["result"] as? [String: Any])?["objectId"]) as? String)
    let function = "function (a) { return 1; }"

    func callOn(_ argument: String) async -> String? {
      await refusal(
        rig, "Runtime.callFunctionOn",
        "{\"objectId\":\"\(escaped(object))\",\"functionDeclaration\":\"\(function)\",\"arguments\":[{\"objectId\":\"\(escaped(argument))\"}]}"
      )
    }

    let forged = await callOn("{\"injectedScriptId\":\(userId),\"id\":1}")

    XCTAssertEqual(forged, "object-refused")

    let odd = await callOn("not json")

    XCTAssertEqual(odd, "object-refused")

    let held = try await frontendHeldObject(rig)
    let unissued = await callOn(held)

    XCTAssertEqual(unissued, "not-issued")

    let allowed = await callOn(object)

    XCTAssertNil(allowed, "an issued id in arguments was refused")
    await finish(rig)
  }

  /// Catches a raw call that reads or releases an object the session was never handed. The id of an
  /// object the frontend holds is guessable, and works against WebKit. It is refused as
  /// `not-issued`, while an id from a raw reply, nested ones included, works.
  func testAnIdTheSessionWasNeverHandedIsRefusedAndAnIssuedOneWorks() async throws {
    let rig = try await rig()
    let held = try await frontendHeldObject(rig)
    let guess = escaped(held)

    for method in [
      "Runtime.getProperties", "Runtime.getPreview", "Runtime.getDisplayableProperties",
      "Runtime.releaseObject", "DOM.requestNode",
    ] {
      let refused = await refusal(rig, method, "{\"objectId\":\"\(guess)\"}")

      XCTAssertEqual(refused, "not-issued", method)
    }

    let before = (try await stats(rig)["rawSent"] as? NSNumber)?.intValue

    XCTAssertEqual(before, 0, "a refused call took an id")

    let made = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"({inner: {deep: 1}})\"}")
    let object = try XCTUnwrap(((made["result"] as? [String: Any])?["objectId"]) as? String)
    let props = try await call(
      rig, "Runtime.getProperties", "{\"objectId\":\"\(escaped(object))\"}")
    let nested = (props["properties"] as? [[String: Any]])?.first {
      ($0["name"] as? String) == "inner"
    }
    let inner = try XCTUnwrap(((nested?["value"] as? [String: Any])?["objectId"]) as? String)
    let deeper = try await call(
      rig, "Runtime.getProperties", "{\"objectId\":\"\(escaped(inner))\"}")

    XCTAssertNotNil(deeper["properties"])
    await finish(rig)
  }

  /// Catches a cross-origin frame or style sheet that raw reaches. A frame of another origin is
  /// refused by id, its entry is left out of the resource tree, and a style sheet id that no reply
  /// handed out is refused, while the main origin's own sheet reads.
  func testAFrameAndAStyleSheetOfAnotherOriginAreOutOfReach() async throws {
    let rig = try await rig()
    let tree = try await call(rig, "Page.getResourceTree")
    let text = String(decoding: try JSONSerialization.data(withJSONObject: tree), as: UTF8.self)

    XCTAssertFalse(text.contains("localhost"), "the tree lists the cross-origin frame: \(text)")
    XCTAssertTrue(text.contains("/frame"), "the same-origin frame left the tree")

    let frames = try await rig.connection.session!.frontend.callAsyncJavaScript(
      """
      return JSON.stringify(Array.from(WI.networkManager.frames).map(function (f) { return {id: f.id, origin: f.securityOrigin}; }));
      """, arguments: [:], in: nil, contentWorld: .page)
    let list =
      (try JSONSerialization.jsonObject(with: Data((frames as? String ?? "[]").utf8))
        as? [[String: Any]]) ?? []
    let cross = try XCTUnwrap(
      list.first { ($0["origin"] as? String)?.contains("localhost") == true }?["id"] as? String,
      "\(list)")
    let own = try XCTUnwrap(list.first?["id"] as? String)
    let refused = await refusal(
      rig, "Page.searchInResource",
      "{\"frameId\":\"\(cross)\",\"url\":\"http://localhost/\",\"query\":\"o\"}")

    XCTAssertEqual(refused, "frame-refused")

    let allowed = await refusal(
      rig, "Page.searchInResource", "{\"frameId\":\"\(own)\",\"url\":\"http://x/\",\"query\":\"o\"}"
    )

    XCTAssertNotEqual(allowed, "frame-refused")

    let guessed = await refusal(rig, "CSS.getStyleSheetText", "{\"styleSheetId\":\"1\"}")

    XCTAssertEqual(guessed, "not-issued")

    let sheets = try await call(rig, "CSS.getAllStyleSheets")
    let headers = (sheets["headers"] as? [[String: Any]]) ?? []

    XCTAssertFalse(headers.isEmpty, "the page's own sheet was filtered out")
    let sheet = try XCTUnwrap(headers.first?["styleSheetId"] as? String)
    let read = try await call(rig, "CSS.getStyleSheetText", "{\"styleSheetId\":\"\(sheet)\"}")

    XCTAssertNotNil(read["text"])
    await finish(rig)
  }

  /// Catches a pending raw read that survives the user's own inspector. Opening it ends the
  /// session, every waiting call fails as bridge-ended, and the raw feature reports the end.
  func testTheUsersInspectorEndsRawAndFailsEveryWaitingCall() async throws {
    let rig = try await rig()
    let made = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"new Promise(function () {})\"}")
    let object = try XCTUnwrap(((made["result"] as? [String: Any])?["objectId"]) as? String)
    let params = "{\"promiseObjectId\":\"\(escaped(object))\"}"
    var waiting: [Task<String, Never>] = []

    for _ in 0..<2 {
      waiting.append(
        Task { @MainActor in
          do {
            _ = try await rig.control.send(
              method: "Runtime.awaitPromise", paramsJSON: params, worker: nil, activation: .none,
              script: true)

            return "answered"
          } catch let error as RawError { return error.name } catch { return "\(error)" }
        })
    }

    let full = await until { rig.session.live?.inFlightCommands == 2 }

    XCTAssertTrue(full)

    let inspector = try PrivateInspector.attach(to: rig.fixture.webView).inspector

    try inspector.show()

    for task in waiting {
      let outcome = await task.value

      XCTAssertEqual(outcome, "bridge-ended")
    }

    let ended = await until { rig.heard.ends.contains(.userInspector) }

    XCTAssertTrue(ended, "\(rig.heard.ends)")
    XCTAssertFalse(rig.session.isActive(.raw))

    try? inspector.close()
    await finish(rig)
  }

  // MARK: The one body slot

  /// Catches a typed read that waits behind a raw result. A raw transfer that waits for its chunks
  /// gives way: the raw call gets a failure and the slot is free.
  func testATypedReadTakesTheSlotFromAWaitingRawTransferInTheHost() async throws {
    let rig = try await rig()
    let session = try XCTUnwrap(rig.connection.session)
    let waiting = BodyTransfer(id: 77)

    waiting.isRaw = true
    session.body = waiting

    rig.connection.preemptRaw(session)

    XCTAssertNil(session.body)

    guard case .failed(_, let error) = await waiting.next() else { return XCTFail("no failure") }

    XCTAssertEqual(error, .busy)

    let typed = BodyTransfer(id: 78)

    session.body = typed
    rig.connection.preemptRaw(session)

    XCTAssertTrue(session.body === typed, "a typed transfer was preempted")
    session.body = nil
    await finish(rig)
  }

  /// Catches a profile that is refused as busy behind a raw result. The frontend drops the waiting
  /// raw transfer and starts the profile.
  func testAProfileTakesTheSlotFromAWaitingRawTransferInTheFrontend() async throws {
    let rig = try await rig()
    let client = rig.connection.session!.client
    let sent = try await client.deliver([
      "op": "raw-send", "method": "Runtime.evaluate", "transfer": 5, "requestId": 9, "script": true,
      "params": ["expression": "'x'.repeat(100000)", "returnByValue": true],
    ])

    XCTAssertEqual(sent["ok"] as? Bool, true)

    var held = false

    for _ in 0..<200 where !held {
      held = (try await stats(rig)["body"] as? String) == "ready"

      if !held { try await Task.sleep(for: .milliseconds(25)) }
    }

    XCTAssertTrue(held, "the raw result never waited in the body slot")

    let profile = try await client.deliver([
      "op": "prof-start", "requestId": 10, "transfer": 6, "durationMs": 50,
    ])

    XCTAssertEqual(profile["ok"] as? Bool, true, "\(profile)")

    let after = try await stats(rig)

    XCTAssertTrue(
      after["body"] is NSNull || after["body"] == nil, "\(String(describing: after["body"]))")
    await finish(rig)
  }

  // MARK: Reset

  /// Catches an object that outlives the raw feature. Every call that makes objects uses the one
  /// group whatever the caller sent, and ending raw releases it while the session stays open.
  func testTheObjectGroupIsForcedAndAReleasedGroupAnswersNothing() async throws {
    let rig = try await rig()
    let made = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"({a: 1})\",\"objectGroup\":\"mine\"}")
    let object = try XCTUnwrap(((made["result"] as? [String: Any])?["objectId"]) as? String)
    let escaped = object.replacingOccurrences(of: "\"", with: "\\\"")

    let props = try await call(rig, "Runtime.getProperties", "{\"objectId\":\"\(escaped)\"}")

    XCTAssertNotNil(props["properties"])

    func answers() async throws -> Bool {
      let state = try await rig.connection.session!.frontend.callAsyncJavaScript(
        """
        try { await WI.mainTarget.RuntimeAgent.getProperties(id, true); return "alive"; }
        catch (error) { return "gone"; }
        """, arguments: ["id": object], in: nil, contentWorld: .page)

      return (state as? String) == "alive"
    }

    let alive = try await answers()

    XCTAssertTrue(alive, "the object never lived in WebKit")

    let report = await rig.connection.resetControl(scope: .raw)

    XCTAssertEqual(report?.failures, 0)

    let stats = try await stats(rig)

    XCTAssertEqual((stats["rawGroup"] as? Bool), false)

    let released = try await answers()

    XCTAssertFalse(released, "the object group survived the reset in WebKit")

    let gone = await refusal(rig, "Runtime.getProperties", "{\"objectId\":\"\(escaped)\"}")

    XCTAssertEqual(gone, "not-issued", "the reset left the id issued")
    XCTAssertTrue(rig.session.isActive(.raw), "the reset ended the session")
    await finish(rig)
  }

  // MARK: Sizes

  /// Catches a result that crosses the wire unbounded, and a size refusal that ends the session.
  /// A small result is inline, 1 MiB comes through the transfer, a result past 8 MiB is refused
  /// with its size, and a lowered parse limit refuses a smaller one.
  func testResultsAreInlineThroughATransferOrRefusedWithTheirSize() async throws {
    let rig = try await rig()
    let small = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"'ab'.repeat(10)\",\"returnByValue\":true}")

    XCTAssertEqual(
      (small["result"] as? [String: Any])?["value"] as? String, String(repeating: "ab", count: 10))

    let megabyte = try await rig.control.send(
      method: "Runtime.evaluate",
      paramsJSON: "{\"expression\":\"'x'.repeat(1048576)\",\"returnByValue\":true}", worker: nil,
      activation: .none, script: true)

    XCTAssertGreaterThan(megabyte.count, 1_048_576)
    XCTAssertLessThan(megabyte.count, 1_048_576 + 512)

    let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: megabyte) as? [String: Any])

    XCTAssertEqual(
      ((parsed["result"] as? [String: Any])?["value"] as? String)?.count, 1_048_576)

    do {
      _ = try await rig.control.send(
        method: "Runtime.evaluate",
        paramsJSON: "{\"expression\":\"'x'.repeat(8388609)\",\"returnByValue\":true}",
        worker: nil, activation: .none, script: true)

      XCTFail("a result past 8 MiB was kept")
    } catch RawError.tooLarge(let size) {
      XCTAssertGreaterThan(size, InspectorRawAdmission.maxResultBytes)
    }

    XCTAssertTrue(rig.session.isActive(.raw), "a size refusal ended the session")

    let after = try await call(rig, "Runtime.evaluate", "{\"expression\":\"1\"}")

    XCTAssertNotNil(after["result"])
    await finish(rig)
  }

  /// Catches a reply too large for the frontend to parse that hangs its call or ends the session.
  func testALoweredParseLimitRefusesALargeReplyAndTheSessionGoesOn() async throws {
    InspectorRawAdmission.parseChars = 100_000

    let rig = try await rig()

    do {
      _ = try await rig.control.send(
        method: "Runtime.evaluate",
        paramsJSON: "{\"expression\":\"'x'.repeat(200000)\",\"returnByValue\":true}", worker: nil,
        activation: .none, script: true)

      XCTFail("a reply past the parse limit was read")
    } catch RawError.tooLarge(let size) {
      XCTAssertGreaterThan(size, 100_000)
    }

    let after = try await call(rig, "Runtime.evaluate", "{\"expression\":\"2\"}")

    XCTAssertNotNil(after["result"])
    await finish(rig)
  }

  /// Catches a malformed reply that invalidates the session. A value nested past the host's depth
  /// cap fails its own call with invalid-reply, and the next call and the console watch go on.
  func testAReplyThatFailsTheHostsCheckFailsOnlyItsOwnCall() async throws {
    let rig = try await rig()
    let nested =
      "(function(){var o={};var c=o;for(var i=0;i<40;i++){c.a={};c=c.a}return o})()"
    let refused = await refusal(
      rig, "Runtime.evaluate", "{\"expression\":\"\(nested)\",\"returnByValue\":true}")

    XCTAssertEqual(refused, "invalid-reply")
    XCTAssertTrue(rig.session.isActive(.raw))

    let after = try await call(rig, "Runtime.evaluate", "{\"expression\":\"3\"}")

    XCTAssertNotNil(after["result"])
    await finish(rig)
  }

  // MARK: Calls in flight

  /// Catches raw calls that fill the typed pending room. Four raw calls wait at once, a fifth is
  /// refused as busy, the typed pending count stays small, and a typed command still goes through.
  /// Ending the session fails the waiting calls as bridge-ended.
  func testRawCallsHaveAnInFlightCapOfTheirOwnAndAnEndedSessionFailsThemAll() async throws {
    let rig = try await rig()
    let made = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"new Promise(function () {})\"}")
    let object = try XCTUnwrap(((made["result"] as? [String: Any])?["objectId"]) as? String)
    let escaped = object.replacingOccurrences(of: "\"", with: "\\\"")
    let params = "{\"promiseObjectId\":\"\(escaped)\"}"
    var waiting: [Task<String, Never>] = []

    for _ in 0..<4 {
      waiting.append(
        Task { @MainActor in
          do {
            _ = try await rig.control.send(
              method: "Runtime.awaitPromise", paramsJSON: params, worker: nil, activation: .none,
              script: true)

            return "answered"
          } catch let error as RawError { return error.name } catch { return "\(error)" }
        })
    }

    let full = await until { rig.session.live?.inFlightCommands == 4 }

    XCTAssertTrue(full)

    let fifth = await refusal(rig, "Runtime.awaitPromise", params)

    XCTAssertEqual(fifth, "busy")

    let typed = try await rig.connection.send("Console.getLoggingChannels")

    XCTAssertTrue(typed.resultJSON.contains("channels"))

    await rig.connection.end()

    for task in waiting {
      let outcome = await task.value

      XCTAssertEqual(outcome, "bridge-ended")
    }

    await rig.control.stop()
    rig.server.stop()
    rig.other.stop()
  }

  // MARK: Workers

  /// Catches a worker call that reaches a worker the bridge never saw, and one that leaves the
  /// Runtime family. A worker created after attach answers an evaluation, an unknown worker is
  /// refused, and a method the worker table lacks is refused.
  func testALiveDedicatedWorkerAnswersAndAnUnknownOneIsRefused() async throws {
    let rig = try await rig()

    _ = try await rig.fixture.webView.evaluateJavaScript("startWorker(); 0")

    let live = await until { !(rig.connection.session?.liveWorkers.isEmpty ?? true) }

    XCTAssertTrue(live)

    let worker = try XCTUnwrap(rig.connection.session?.liveWorkers.first)
    let answer = try await call(
      rig, "Runtime.evaluate", "{\"expression\":\"wv\",\"returnByValue\":true}", worker: worker)

    XCTAssertEqual(((answer["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue, 41)

    let unknown = await refusalOnWorker(rig, "Runtime.evaluate", "worker:9.9")

    XCTAssertEqual(unknown, "worker-refused")

    let outside = await refusalOnWorker(rig, "DOM.getDocument", worker)

    XCTAssertEqual(outside, "worker-refused")
    await finish(rig)
  }

  private func refusalOnWorker(_ rig: Rig, _ method: String, _ worker: String) async -> String? {
    do {
      _ = try await rig.control.send(
        method: method, paramsJSON: "{\"expression\":\"1\"}", worker: worker, activation: .none,
        script: true)

      return nil
    } catch let error as RawError {
      return error.name
    } catch {
      return "\(error)"
    }
  }

  // MARK: Events and subscriptions

  /// Catches an excluded event reaching a raw subscription, and a subscription count past its cap.
  /// A target wrapper, a worker wrapper, and an interception event are refused, and so is the 33rd
  /// name. A refused list changes none.
  func testSubscriptionsRefuseExcludedEventsAndAreCapped() async throws {
    let rig = try await rig()

    for event in [
      "Target.dispatchMessageFromTarget", "Worker.dispatchMessageFromWorker",
      "Network.requestIntercepted", "Heap.trackingComplete", "Console.heapSnapshot",
    ] {
      do {
        try await rig.control.subscribe(to: ["Console.messageAdded", event])

        XCTFail("\(event) was admitted")
      } catch let error as RawError {
        XCTAssertEqual(error, .refused("event-refused"), event)
      }
    }

    let stats = try await stats(rig)

    XCTAssertEqual((stats["rawSubscriptions"] as? NSNumber)?.intValue, 0)

    let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGH")
    let many = (0..<33).map { "Page.event" + String(letters[$0]) }

    do {
      try await rig.control.subscribe(to: many)

      XCTFail("33 subscriptions were admitted")
    } catch let error as RawError {
      XCTAssertEqual(error, .refused("too-many-subscriptions"))
    }

    try await rig.control.subscribe(to: Array(many.prefix(32)))
    await finish(rig)
  }

  /// Catches quota that churn leaks. A thousand subscribe and unsubscribe cycles leave no
  /// subscription and nothing queued.
  func testASubscriptionChurnLeavesNothingBehind() async throws {
    let rig = try await rig()

    for round in 0..<1000 {
      try await rig.control.subscribe(to: round.isMultiple(of: 2) ? ["Console.messageAdded"] : [])
    }

    try await rig.control.subscribe(to: [])

    let stats = try await stats(rig)

    XCTAssertEqual((stats["rawSubscriptions"] as? NSNumber)?.intValue, 0)
    XCTAssertEqual((stats["rawQueued"] as? NSNumber)?.intValue, 0)
    await finish(rig)
  }

  /// Catches raw events that never arrive, an oversized event that is stored, and a flood that
  /// starves the typed lane. The raw subscription hears a log line, an event past 16 KiB is
  /// counted as oversized and never delivered, and a flood of 5,000 logs leaves the typed console
  /// watch its own burst while the raw lane counts what its rate dropped.
  func testRawEventsHaveALaneOfTheirOwn() async throws {
    let rig = try await rig()
    var typed = 0

    rig.connection.eventHandler = { _ in typed += 1 }
    try await rig.connection.subscribe(to: ["Console.messageAdded"])
    try await rig.control.subscribe(to: ["Console.messageAdded"])

    _ = try await rig.fixture.webView.evaluateJavaScript("console.log('hello raw'); 0")

    let heard = await until {
      rig.heard.events.contains { ($0.paramsJSON ?? "").contains("hello raw") }
    }

    XCTAssertTrue(heard)

    _ = try await rig.fixture.webView.evaluateJavaScript("console.log('y'.repeat(40000)); 0")

    let counted = await until { (rig.heard.losses["oversized"] ?? 0) > 0 }

    XCTAssertTrue(counted, "\(rig.heard.losses)")
    XCTAssertFalse(rig.heard.events.contains { ($0.paramsJSON ?? "").contains("yyyyyyyyyy") })

    typed = 0
    rig.heard.events = []

    _ = try await rig.fixture.webView.evaluateJavaScript("flood(5000); 0")

    let dropped = await until { (rig.heard.losses["rate"] ?? 0) > 0 }

    XCTAssertTrue(dropped, "\(rig.heard.losses)")
    XCTAssertGreaterThanOrEqual(typed, InspectorLimits.eventBurst, "the typed lane lost its burst")
    XCTAssertLessThan(rig.heard.events.count, 5000)
    XCTAssertGreaterThanOrEqual(rig.heard.events.count, InspectorLimits.rawBurst)
    await finish(rig)
  }
}
