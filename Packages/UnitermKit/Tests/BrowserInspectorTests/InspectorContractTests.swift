import WebKit
import XCTest

@testable import BrowserInspector

/// The pure contracts: the private-call guard, the host's ingress gate, and the registration check.
/// None of them starts a web view.
final class InspectorContractTests: XCTestCase {
  func testAPrivateSelectorThatIsMissingOrChangedIsRefusedBeforeItIsCalled() {
    let missing = PrivateSelector(
      owner: "NSObject", name: "uniterm_noSuchSelector", encoding: "v16@0:8")

    XCTAssertThrowsError(try PrivateWebKit.check(missing, in: NSObject.self)) {
      XCTAssertEqual(
        $0 as? InspectorError,
        .missingSelector(owner: "NSObject", selector: "uniterm_noSuchSelector"))
    }

    let changed = PrivateSelector(owner: "NSObject", name: "description", encoding: "v16@0:8")

    XCTAssertThrowsError(try PrivateWebKit.check(changed, in: NSObject.self)) {
      XCTAssertEqual(
        $0 as? InspectorError,
        .incompatibleSelector(
          owner: "NSObject", selector: "description", expected: "v16@0:8", actual: "@16@0:8"))
    }

    let present = PrivateSelector(owner: "NSObject", name: "description", encoding: "@16@0:8")

    XCTAssertNoThrow(try PrivateWebKit.check(present, in: NSObject.self))
  }

  @MainActor
  func testEveryPrivateSelectorThisModuleCallsMatchesTheShippedEncoding() throws {
    let view = WKWebView(frame: .zero)
    let inspector = try PrivateInspector.attach(to: view).inspector

    for selector in PrivateSelector.inspectorSurface {
      XCTAssertNoThrow(try PrivateWebKit.check(selector, on: inspector.object), selector.name)
    }

    XCTAssertNoThrow(try PrivateWebKit.check(.inspector, on: view))
    XCTAssertNoThrow(try PrivateWebKit.check(.processIdentifier, on: view))
    XCTAssertNoThrow(
      try PrivateWebKit.check(.setDeveloperExtras, on: view.configuration.preferences))
  }

  func testAdmissionLetsThroughOnlyEstablishedMethodsAndEvents() {
    let established = InspectorAdmission.established

    XCTAssertTrue(established.admits(method: "Console.getLoggingChannels"))
    XCTAssertTrue(established.admits(event: "Console.messageAdded"))

    for method in [
      "Runtime.evaluate", "Network.getResponseBody", "Page.getResourceContent", "Console.enable",
      "Console.disable", "Debugger.enable",
    ] {
      XCTAssertFalse(established.admits(method: method), method)
    }

    XCTAssertTrue(established.admits(event: "Network.responseReceived"))
    XCTAssertFalse(established.admits(event: "Network.webSocketCreated"))
    XCTAssertFalse(established.admits(event: "Debugger.scriptParsed"))
  }

  func testOnlyDomainDotMethodNamesOutsideTargetAreWellFormed() {
    let any = InspectorAdmission.measurement

    for method in ["Runtime.evaluate", "Console.enable", "Network.getResponseBody"] {
      XCTAssertTrue(any.admits(method: method), method)
    }

    for method in [
      "Target.sendMessageToTarget", "runtime.evaluate", "Runtime.Evaluate", "Runtime", "",
      "Runtime.evaluate.x", "Run time.evaluate", "Runtime.eval_uate", ".evaluate", "Runtime.",
    ] {
      XCTAssertFalse(any.admits(method: method), method)
    }
  }

  func testIngressAcceptsOnlyTheLiveFrontendSessionInOrder() throws {
    let view = NSObject()
    let other = NSObject()
    let name = "bridge"

    var gate = InspectorIngress(
      handlerName: name, view: ObjectIdentifier(view), generation: 3, token: "live")

    let origin = MessageOrigin(view: ObjectIdentifier(view), isMainFrame: true, handlerName: name)

    func envelope(
      session: String = "live", gen: Int = 3, seq: Int, kind: String = "event"
    ) -> String {
      #"{"session":"\#(session)","gen":\#(gen),"seq":\#(seq),"kind":"\#(kind)"}"#
    }

    func rejection(_ result: Result<IngressEnvelope, IngressRejection>) -> IngressRejection? {
      if case .failure(let reason) = result { return reason }

      return nil
    }

    var foreign = origin

    foreign.view = ObjectIdentifier(other)

    XCTAssertEqual(rejection(gate.accept(origin: foreign, body: envelope(seq: 1))), .wrongView)

    var noView = origin

    noView.view = nil

    XCTAssertEqual(rejection(gate.accept(origin: noView, body: envelope(seq: 1))), .wrongView)

    var subframe = origin

    subframe.isMainFrame = false

    XCTAssertEqual(rejection(gate.accept(origin: subframe, body: envelope(seq: 1))), .notMainFrame)

    var renamed = origin

    renamed.handlerName = "other"

    XCTAssertEqual(rejection(gate.accept(origin: renamed, body: envelope(seq: 1))), .wrongHandler)
    XCTAssertEqual(rejection(gate.accept(origin: origin, body: 42)), .notText)
    XCTAssertEqual(rejection(gate.accept(origin: origin, body: "not json")), .malformed)
    XCTAssertEqual(rejection(gate.accept(origin: origin, body: "{}")), .malformed)
    XCTAssertEqual(
      rejection(gate.accept(origin: origin, body: envelope(session: "old", seq: 1))), .wrongSession)
    XCTAssertEqual(
      rejection(gate.accept(origin: origin, body: envelope(gen: 2, seq: 1))), .staleGeneration)

    let big = String(repeating: "x", count: InspectorLimits.maxEnvelopeBytes + 1)

    XCTAssertEqual(
      rejection(gate.accept(origin: origin, body: big)),
      .oversized(InspectorLimits.maxEnvelopeBytes + 1))

    XCTAssertEqual(gate.accepted, 0, "nothing refused so far counted as accepted")

    XCTAssertNil(rejection(gate.accept(origin: origin, body: envelope(seq: 1))))
    XCTAssertNil(rejection(gate.accept(origin: origin, body: envelope(seq: 2, kind: "reply"))))
    XCTAssertEqual(rejection(gate.accept(origin: origin, body: envelope(seq: 2))), .replayed)
    XCTAssertEqual(rejection(gate.accept(origin: origin, body: envelope(seq: 1))), .replayed)

    gate.isLive = false

    XCTAssertEqual(rejection(gate.accept(origin: origin, body: envelope(seq: 3))), .inactive)
    XCTAssertEqual(gate.accepted, 2)
  }

  func testRegistrationsFallingShortOfTheExpectationsAreReported() {
    typealias Parameter = InspectorExpectations.Parameter

    let expectations = InspectorExpectations(
      commands: [
        .init(
          "Runtime.evaluate",
          parameters: [
            Parameter("expression", "string"),
            Parameter("returnByValue", "boolean", optional: true),
          ],
          reply: ["result"])
      ], events: [.init("Console.messageAdded", parameters: ["message"])])

    let good = InspectorRegistrations(
      commands: [
        "Runtime.evaluate": .some(
          RegisteredCommand(
            parameters: [
              Parameter("expression", "string"),
              Parameter("returnByValue", "boolean", optional: true),
              Parameter("contextId", "number", optional: true),
            ], reply: ["result", "wasThrown"]))
      ], events: ["Console.messageAdded": .some(RegisteredEvent(parameters: ["message"]))],
      registryError: nil)

    XCTAssertEqual(good.mismatches(against: expectations), [])

    var missingCommand = good

    missingCommand.commands["Runtime.evaluate"] = .some(nil)

    XCTAssertEqual(missingCommand.mismatches(against: expectations).count, 1)

    var absentEvent = good

    absentEvent.events = [:]

    XCTAssertTrue(
      absentEvent.mismatches(against: expectations)[0].contains("Console.messageAdded"))

    var retyped = good

    retyped.commands["Runtime.evaluate"] = .some(
      RegisteredCommand(
        parameters: [
          Parameter("expression", "number"), Parameter("returnByValue", "boolean", optional: false),
        ],
        reply: []))

    let found = retyped.mismatches(against: expectations).joined(separator: "|")

    XCTAssertTrue(found.contains("expression is number"))
    XCTAssertTrue(found.contains("returnByValue optionality"))
    XCTAssertTrue(found.contains("reply lacks result"))

    var newRequirement = good

    newRequirement.commands["Runtime.evaluate"] = .some(
      RegisteredCommand(
        parameters: [
          Parameter("expression", "string"), Parameter("returnByValue", "boolean", optional: true),
          Parameter("realm", "string"),
        ], reply: ["result"]))

    XCTAssertTrue(
      newRequirement.mismatches(against: expectations).joined().contains(
        "requires unexpected parameter realm"))

    var thinEvent = good

    thinEvent.events["Console.messageAdded"] = .some(RegisteredEvent(parameters: []))

    XCTAssertTrue(thinEvent.mismatches(against: expectations)[0].contains("lacks field message"))

    let broken = InspectorRegistrations(commands: [:], events: [:], registryError: "no registry")

    XCTAssertEqual(broken.mismatches(against: expectations), ["registry: no registry"])
  }

  @MainActor
  func testConnectionReportsUnavailableWhenTheFrontendRegistersLessThanTheAdapterUses() async throws
  {
    let fixture = InspectorFixture()

    await fixture.load()

    var expectations = InspectorExpectations.connectionProof

    expectations.commands.append(.init("Uniterm.noSuchCommand"))
    expectations.events.append(.init("Uniterm.noSuchEvent", parameters: ["x"]))

    let connection = InspectorConnection(webView: fixture.webView, expectations: expectations)

    do {
      _ = try await connection.connect()

      XCTFail("the connection must report unavailable")
    } catch let InspectorError.metadataMismatch(items) {
      XCTAssertEqual(items.count, 2, "\(items)")
      XCTAssertTrue(items.joined().contains("Uniterm.noSuchCommand"))
    }

    guard case .ended(.connectFailed(let why)) = connection.state else {
      return XCTFail("the state must name the failure, not \(connection.state)")
    }

    XCTAssertTrue(why.contains("Uniterm.noSuchCommand"), why)
    try assertNothingLeftOpen(fixture)

    do {
      _ = try await connection.send("Console.getLoggingChannels")

      XCTFail("no command may run on an unavailable connection")
    } catch {
      XCTAssertNotNil(error as? InspectorError)
    }

    await connection.close()
  }

  /// A failure before the connection holds a session still has to close the frontend it opened.
  @MainActor
  func testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    var timeouts = InspectorConnection.Timeouts()

    timeouts.frontendLoad = .zero

    let connection = InspectorConnection(webView: fixture.webView, timeouts: timeouts)

    do {
      _ = try await connection.connect()

      XCTFail("the frontend cannot finish loading in no time")
    } catch InspectorError.frontendNotReady {
    }

    guard case .ended(.connectFailed(let why)) = connection.state else {
      return XCTFail("the state must name the failure, not \(connection.state)")
    }

    XCTAssertTrue(why.contains("did not finish loading"), why)
    XCTAssertNil(connection.generation, "no session was ever built")
    try assertNothingLeftOpen(fixture)

    let again = InspectorConnection(webView: fixture.webView)
    let proof: InspectorProof

    do {
      proof = try await again.connect()
    } catch {
      let seen = again.lastVisibleRefusal ?? "no visible inspector"

      return XCTFail("the later connect failed with \(error): \(seen)")
    }

    XCTAssertTrue(proof.frontendRunsOutsideHost, "a later connect starts clean")

    await again.close()
  }

  /// Fails a connect before any session, so the view's inspector counts as closed by the host just
  /// now. It cannot prove WebKit's own reload, only what the host does with a window that shows
  /// up after its close.
  @MainActor
  private func failAConnect(
    on fixture: InspectorFixture, settle: Duration = InspectorLimits.closeSettle, time: TestTime
  ) async {
    var timeouts = InspectorConnection.Timeouts()

    timeouts.frontendLoad = .zero
    timeouts.closeSettle = settle

    let failing = InspectorConnection(
      webView: fixture.webView, timeouts: timeouts, now: { time.date })

    _ = try? await failing.connect()
  }

  /// Opens the view's inspector the way the user would. WebKit ignores a show that comes right
  /// after a close, so this waits 100 ms first. The show connects the inspector and reloads its
  /// frontend, the same steps WebKit takes when it shows the host's frontend again by itself.
  @MainActor
  private func showTheInspector(of fixture: InspectorFixture) async throws {
    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try await Task.sleep(for: .milliseconds(100))
    try inspector.show()
  }

  /// Shows the view's inspector and waits until WebKit reports it visible.
  @MainActor
  private func showTheInspectorAndWait(of fixture: InspectorFixture) async throws {
    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    try await showTheInspector(of: fixture)

    for _ in 0..<200 where !(try inspector.isVisible()) {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(try inspector.isVisible(), "the inspector became visible")
  }

  /// Catches a window that WebKit shows again after the host's close being taken for the user's,
  /// however late its reload finishes. The test's time stands still, so a slow machine cannot move
  /// the show past the host's window, and only the host's own logic decides.
  @MainActor
  func testAWindowRightAfterTheHostsOwnCloseIsClosedAgainAndTheConnectGoesOn() async throws {
    let fixture = InspectorFixture()
    let time = TestTime()

    await fixture.load()
    await failAConnect(on: fixture, time: time)

    // A slow runner's delay, past the host's window in wall time. CI failed this test that way
    // when the host judged the window by the wall clock.
    try await Task.sleep(for: .milliseconds(600))
    try await showTheInspector(of: fixture)

    let connection = InspectorConnection(webView: fixture.webView, now: { time.date })
    let proof = try await connection.connect()

    XCTAssertTrue(proof.frontendRunsOutsideHost)

    await connection.close()
  }

  @MainActor
  func testAWindowLongAfterTheHostsCloseIsTheUsersAndRefusesTheConnect() async throws {
    let fixture = InspectorFixture()
    let time = TestTime()

    await fixture.load()
    await failAConnect(on: fixture, settle: .milliseconds(20), time: time)

    time.date += 1

    try await showTheInspectorAndWait(of: fixture)

    var timeouts = InspectorConnection.Timeouts()

    timeouts.closeSettle = .milliseconds(20)

    let connection = InspectorConnection(
      webView: fixture.webView, timeouts: timeouts, now: { time.date })

    do {
      _ = try await connection.connect()

      XCTFail("a window the host did not just close is the user's")
    } catch InspectorError.userInspectorOpen {
      XCTAssertNotNil(connection.lastVisibleRefusal)
    }

    XCTAssertTrue(
      try PrivateInspector.attach(to: fixture.webView).inspector.isVisible(),
      "the user's window stays")
  }

  /// A second connect that arrives while the first waits to close a reopened window must find the
  /// connection busy. Otherwise both reach the frontend and one overwrites the other's session.
  @MainActor
  func testASecondConnectDuringTheCloseOfAReopenedWindowFindsTheConnectionBusy() async throws {
    let fixture = InspectorFixture()
    let time = TestTime()

    await fixture.load()
    await failAConnect(on: fixture, time: time)

    try await showTheInspector(of: fixture)

    let connection = InspectorConnection(webView: fixture.webView, now: { time.date })

    async let first = outcome(of: connection)
    async let second = outcome(of: connection)

    var proofs = 0
    var busy = 0

    for outcome in [await first, await second] {
      switch outcome {
      case .success: proofs += 1
      case .failure(InspectorError.notReady): busy += 1
      case .failure(let error): XCTFail("unexpected \(error)")
      }
    }

    XCTAssertEqual(proofs, 1)
    XCTAssertEqual(busy, 1)

    await connection.close()
  }

  @MainActor
  private func assertNothingLeftOpen(_ fixture: InspectorFixture) throws {
    let inspector = try PrivateInspector.attach(to: fixture.webView).inspector

    XCTAssertFalse(try inspector.isConnected(), "the failed connect closed the frontend")
  }

  @MainActor
  func testDeveloperExtrasReturnToTheirOldValueWhenTheConnectionCloses() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let preferences = fixture.webView.configuration.preferences

    XCTAssertFalse(try PrivateWebKit.callBool(.developerExtras, on: preferences))

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    XCTAssertTrue(try PrivateWebKit.callBool(.developerExtras, on: preferences), "while connected")

    await connection.close()

    XCTAssertFalse(try PrivateWebKit.callBool(.developerExtras, on: preferences), "after close")
  }

  @MainActor
  func testThePageHasNoPathToTheFrontendAndAForeignViewIsRefusedByTheHost() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    let reach = try await fixture.webView.evaluateJavaScript(
      """
      [typeof window.\(InspectorBridgeScript.globalName),
       typeof (window.webkit && window.webkit.messageHandlers
         && window.webkit.messageHandlers.\(InspectorConnection.handlerName))].join(",")
      """)

    XCTAssertEqual(reach as? String, "undefined,undefined")

    fixture.webView.configuration.userContentController.add(
      connection, contentWorld: .page, name: InspectorConnection.handlerName)

    let generation = try XCTUnwrap(connection.generation)
    let forged =
      #"{"session":"any","gen":\#(generation),"seq":777,"kind":"event","method":"Console.messageAdded","params":{}}"#
    let before = connection.ingressStats

    _ = try await fixture.webView.evaluateJavaScript(
      "window.webkit.messageHandlers.\(InspectorConnection.handlerName).postMessage(\(jsString(forged))); 0"
    )

    for _ in 0..<2000 where connection.ingressStats.rejected == before.rejected {
      await Task.yield()
    }

    XCTAssertEqual(connection.ingressStats.rejectionsByReason["wrongView"], 1)
    XCTAssertEqual(connection.ingressStats.accepted, before.accepted)

    fixture.webView.configuration.userContentController.removeScriptMessageHandler(
      forName: InspectorConnection.handlerName, contentWorld: .page)

    await connection.close()
  }
}

@MainActor
private func outcome(of connection: InspectorConnection) async -> Result<InspectorProof, Error> {
  do { return .success(try await connection.connect()) } catch { return .failure(error) }
}

/// A time the test moves by hand, handed to every connection on one view, so the host's window
/// after a close does not depend on how fast the machine runs.
final class TestTime: @unchecked Sendable {
  var date = Date()
}
