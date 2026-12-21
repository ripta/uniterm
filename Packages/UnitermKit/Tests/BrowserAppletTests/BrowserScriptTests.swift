import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's run-script and its handles against a real browser, through shared dispatch.
///
/// Each test waits on a real web view and a fixture server, since only WebKit runs a script, binds
/// its arguments, converts what it returns, or targets a frame. No cheaper layer proves what a page
/// hands back, what the wrapper refuses, or which frame a held frame object reaches. The store's
/// caps, the text writers, and the wire are proved without a page in `ResultStoreTests`,
/// `ResultTextTests`, and the codec tests.
///
/// `BrowserScriptPublicRouteTests` runs every case again with the private call off, so the route
/// that ships on an uncovered build keeps the same proof as the one that ships on a covered build.
@MainActor
class BrowserScriptTests: XCTestCase {
  /// The private calls the services report. The default is the covered build.
  class var privateReport: PrivateCapabilityReport {
    PrivateCapabilityReport(available: [.userGestureScript])
  }

  override func setUp() async throws {
    try await super.setUp()

    if !Self.privateReport.isAvailable(.userGestureScript) {
      ControllerDriver.defaultPowers.insert(.browserInput)
    }
  }

  override func tearDown() async throws {
    ControllerDriver.defaultPowers = ControllerDriver.scriptOnlyPowers
    try await super.tearDown()
  }

  nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/frames":
      let other = "http://localhost:\(request.headers["host"]?.split(separator: ":").last ?? "0")"

      return Pages.page(
        "Frames", "<iframe id=a src='/leaf'></iframe><iframe id=b src='\(other)/leaf'></iframe>")

    case "/sandboxed":
      return Pages.page("Sandboxed", "<iframe id=s sandbox src='/leaf'></iframe>")

    case "/tampered":
      return Pages.page(
        "Tampered",
        "<iframe id=a src='/leaf'></iframe><script>try { Object.defineProperty(location, 'origin', "
          + "{ value: 'http://evil.example' }); } catch (e) {} "
          + "try { Object.defineProperty(Location.prototype, 'origin', { get: function () { "
          + "return 'http://evil.example'; } }); } catch (e) {}</script>")

    case "/confirm":
      return Pages.page(
        "Confirm",
        "<script>window.answer = null; window.asked = function () { "
          + "window.answer = confirm('go on?'); return window.answer; };</script>")

    case "/after":
      return Pages.page("After")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  func make(
    services: BrowserServices? = nil, hosting: BrowserHarness.Hosting = .window
  ) async throws -> BrowserHarness {
    let services = services ?? .testing(privateCapabilities: Self.privateReport)

    return try await BrowserHarness.make(services: services, hosting: hosting, handler: Self.pages)
  }

  /// Opens a controller tab and waits for the page to finish loading.
  private func opened(_ driver: ControllerDriver, _ path: String, titled title: String) async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page titled \(title) loads") {
      tab.pageTitle == title && !tab.isLoading
    }

    return (reference, tab)
  }

  private func value(
    _ driver: ControllerDriver, _ source: String, on tab: String, kind: AppletCallerKind = .script,
    world: String? = nil, arguments: [String: JSONValue]? = nil
  ) async throws -> ControllerDriver.Outcome {
    let handle = try driver.run(
      source, on: tab, arguments: arguments, world: world, kind: kind)

    return try await driver.outcome(of: handle, on: tab, kind: kind)
  }

  // MARK: Frames

  /// Catches a held frame object that no longer reaches its frame, which would leave frame
  /// targeting to the main frame alone. A script aimed by frame ID runs in that frame, same-origin
  /// and cross-origin, and answers the frame's own address.
  func testAHeldFrameObjectStillTargetsItsFrameIncludingACrossOriginFrame() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/frames", titled: "Frames")

    await harness.eventually("both subframes link") { tab.frames.live.count == 3 }

    for frame in tab.frames.live {
      let outcome = try await value(
        driver, "return location.href", on: reference, arguments: nil, frameID: frame.id)

      XCTAssertEqual(
        outcome, .text("\"\(frame.origin)\(frame.isMain ? "/frames" : "/leaf")\""), frame.id)
    }
  }

  private func value(
    _ driver: ControllerDriver, _ source: String, on tab: String, arguments: [String: JSONValue]?,
    frameID: String, world: String? = nil
  ) async throws -> ControllerDriver.Outcome {
    let handle = try driver.run(source, on: tab, arguments: arguments, frame: frameID, world: world)

    return try await driver.outcome(of: handle, on: tab)
  }

  /// Catches a controller-world script that runs in a document that replaced the one its frame ID
  /// named. The check runs inside the page's own call, before the body. A call aimed at the old
  /// document's token fails with a structured error, and the body never runs.
  func testAControllerWorldRunAfterASameOriginNavigationInsideTheFrameFailsItsCheck() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (_, tab) = try await opened(driver, "/frames", titled: "Frames")

    await harness.eventually("both subframes link") { tab.frames.live.count == 3 }

    let old = try XCTUnwrap(
      tab.frames.live.first { !$0.isMain && $0.origin.contains("127.0.0.1") })

    await harness.run("document.getElementById('a').src = '/other'")
    await harness.eventually("the frame holds a new document") {
      !tab.frames.live.contains { $0.token == old.token }
        && tab.frames.live.filter({ !$0.isMain }).count == 2
    }

    var result: Result<Any, any Error>?

    tab.runScript(
      body: ScriptWrapper.body(
        source: "window.ran = true; return 1", resultLimit: 1000, world: .isolated,
        copierName: tab.scripts.copierName),
      arguments: ["__uniterm_token": .string(old.token)], in: old.info, world: .isolated,
      route: .publicCall(activationFor: nil)
    ) { result = $0 }

    await harness.eventually("the call returns") { result != nil }

    guard case .failure(let error)? = result,
      (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
        == ScriptWrapper.frameChanged
    else { return XCTFail("the check did not fail: \(String(describing: result))") }

    let ran = try? await tab.webView.callAsyncJavaScript(
      "return window.ran === undefined", arguments: [:], in: nil,
      contentWorld: ControllerWorld.world)

    XCTAssertEqual(ran as? Bool, true, "the body ran in the main frame")
  }

  /// Catches a frame ID that is not on the page falling back to the main frame. A frame the
  /// reporter never ran in, such as a script-created blank frame, has no ID, and the ID of a frame
  /// that is gone is refused. Neither runs anything in the main frame.
  func testAFrameTheReporterNeverRanInAndAGoneFrameAreRefusedAndNeverRunInTheMainFrame()
    async throws
  {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/frames", titled: "Frames")

    await harness.eventually("both subframes link") { tab.frames.live.count == 3 }
    await harness.run(
      "var f = document.createElement('iframe'); f.id = 'blank'; document.body.appendChild(f)")

    let gone = try XCTUnwrap(tab.frames.live.first { !$0.isMain })

    await harness.run("document.getElementById('a').remove()")
    await harness.eventually("the removed frame leaves the list") {
      !tab.frames.live.contains { $0.id == gone.id }
    }

    for id in [gone.id, "f999"] {
      let error = driver.error(
        driver.send(
          "run-script", ["source": .string("window.leaked = true"), "frame": .string(id)],
          on: reference))

      XCTAssertEqual(error?.code, .notFound, id)
    }

    let leaked = await harness.run("window.leaked === undefined")

    XCTAssertEqual(leaked as? Bool, true)

    let inLeaked = try? await tab.webView.callAsyncJavaScript(
      "return window.leaked === undefined", arguments: [:], in: nil,
      contentWorld: ControllerWorld.world)

    XCTAssertEqual(inLeaked as? Bool, true)
  }

  /// Catches a report forged by controller code that retires another frame or changes its ID. A
  /// controller-world script in the parent reads its child's token, which controller-world code of a
  /// same-origin frame can, and posts reports in the child's name. The child keeps its ID, and a
  /// flood of forged main-frame reports never pushes the event buffer past its bounds.
  func testAReportForgedByControllerCodeCannotRetireOrReplaceAnotherFrame() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/frames", titled: "Frames")

    await harness.eventually("both subframes link") { tab.frames.live.count == 3 }

    let before = tab.frames.live.map { "\($0.id):\($0.token)" }.sorted()
    let main = try XCTUnwrap(tab.frames.live.first { $0.isMain })

    let forged = try await value(
      driver,
      """
      var child = document.getElementById('a').contentWindow;
      var token = child.unitermFrameToken;
      var handler = window.webkit.messageHandlers.unitermFrame;
      var fake = '0123456789abcdef0123456789abcdef';
      handler.postMessage({ t: 'gone', token: token, secret: fake });
      handler.postMessage({ t: 'doc', token: token, secret: fake, nonce: fake, again: true });
      handler.postMessage({ t: 'link', token: token, secret: fake, link: fake });
      return typeof token;
      """, on: reference)

    XCTAssertEqual(forged, .text("\"string\""))

    await harness.eventually("the table settles") { true }

    let kept = tab.frames.live.filter { frame in !frame.isMain }.map { "\($0.id):\($0.token)" }

    XCTAssertEqual(
      kept.sorted(), before.filter { !$0.hasPrefix(main.id) }.sorted(),
      "a forged report changed another frame")

    _ = try await value(
      driver,
      """
      var handler = window.webkit.messageHandlers.unitermFrame;
      for (var i = 0; i < 3000; i++) {
        var text = ('0'.repeat(32) + i.toString(16)).slice(-32);
        handler.postMessage({ t: 'doc', token: text, secret: text, nonce: text });
      }
      return 1;
      """, on: reference)

    let log = try XCTUnwrap(harness.applet.eventHub.log(for: tab.id))

    XCTAssertLessThanOrEqual(log.events.count, BrowserEventLimits().eventsPerTab)
    XCTAssertLessThanOrEqual(log.bytes, BrowserEventLimits().bytesPerTab)
  }

  /// Catches a page-world script that runs in a frame whose origin changed, or whose origin is
  /// opaque. The origin check reads `location.origin`, which a page cannot override, so a page that
  /// tries to forge it still fails against the wrong origin and passes against the right one.
  func testAPageWorldRunChecksTheOriginAWorldCannotOverrideAndRefusesAnOpaqueOne() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/tampered", titled: "Tampered")

    await harness.eventually("the subframe links") { tab.frames.live.count == 2 }

    let child = try XCTUnwrap(tab.frames.live.first { !$0.isMain })
    let same = try await value(
      driver, "return location.href", on: reference, arguments: nil, frameID: child.id,
      world: "page")

    XCTAssertEqual(same, .text("\"\(child.origin)/leaf\""), "the right origin passed")

    var result: Result<Any, any Error>?

    tab.runScript(
      body: ScriptWrapper.body(
        source: "window.ran = true", resultLimit: 100, world: .page,
        copierName: tab.scripts.copierName),
      arguments: ["__uniterm_origin": .string("http://evil.example")], in: child.info,
      world: .page, route: .publicCall(activationFor: nil)
    ) { result = $0 }

    await harness.eventually("the call returns") { result != nil }

    guard case .failure(let error)? = result,
      (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
        == ScriptWrapper.frameChanged
    else { return XCTFail("the wrong origin passed: \(String(describing: result))") }

    await harness.run("document.body.innerHTML = ''")
    _ = await harness.run(
      "var f = document.createElement('iframe'); f.sandbox = ''; f.src = '/leaf'; document.body.appendChild(f)"
    )
    await harness.eventually("a sandboxed frame links with an opaque origin") {
      tab.frames.live.contains { $0.origin == "null" }
    }

    let opaque = try XCTUnwrap(tab.frames.live.first { $0.origin == "null" })

    let refused = driver.error(
      driver.send(
        "run-script",
        ["source": .string("return 1"), "frame": .string(opaque.id), "world": .string("page")],
        on: reference))

    XCTAssertEqual(refused?.code, .failed)
  }

  // MARK: Arguments and results

  /// Catches an argument built into source text, and a result that is not the value the script
  /// returned. The script binds its arguments as typed values, awaits a promise, and the result
  /// reads back as one Janet form.
  func testRunScriptPassesTypedArgumentsAndReadResultReturnsThePromisesValue() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    let outcome = try await value(
      driver,
      """
      await new Promise(function (resolve) { setTimeout(resolve, 1); });
      return [name + '!', count + 1, flag, items.length, nested.k];
      """, on: reference,
      arguments: [
        "name": .string("a\"b\\c\n'`${x}"), "count": .number(41), "flag": .bool(true),
        "items": .array([.number(1), .string("two")]), "nested": .object(["k": .null]),
      ])

    XCTAssertEqual(outcome, .text(#"["a\"b\\c\n'`${x}!" 42 true 2 :null]"#))
  }

  /// Catches a script's exception that reads as a result, or loses its message. A thrown error and a
  /// rejected promise each read as the page's own error with its kind and message.
  func testAnExceptionAndARejectedPromiseReadAsErrorsWithTheirMessages() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for (source, message) in [
      ("throw new Error('boom')", "Error: boom"),
      ("return Promise.reject(new Error('later'))", "Error: later"),
    ] {
      guard case .error(.object(let error)) = try await value(driver, source, on: reference),
        case .string(let kind)? = error["kind"], case .string(let text)? = error["message"]
      else { return XCTFail("no error for \(source)") }

      XCTAssertEqual(kind, "exception")
      XCTAssertEqual(text, message)
    }
  }

  /// Catches a result lost to a burst of events. The result sits outside the event buffer, so a tab
  /// whose buffer holds four events and sees a hundred still gives the result back.
  func testABurstOfEventsBetweenRunScriptAndReadResultNeverLosesTheResult() async throws {
    var services = BrowserServices.testing()

    services.eventLimits.eventsPerTab = 4

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let handle = try driver.run("return 'kept'", on: reference)

    for _ in 0..<30 {
      harness.applet.eventHub.record(
        .navigationStarted, BrowserEventFields.address("http://x/"), on: tab.id)
    }

    let kept = try await driver.outcome(of: handle, on: reference)

    XCTAssertEqual(kept, .text("\"kept\""))
    XCTAssertLessThanOrEqual(harness.applet.eventHub.log(for: tab.id)?.events.count ?? 0, 4)
  }

  /// Catches a script that finishes with no event naming its handle and size, which would leave a
  /// waiting script to its deadline.
  func testAFinishedScriptIsAnEventNamingItsHandleAndSize() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = driver.send("next-events", [:], on: reference)

    let handle = try driver.run("return 'abc'", on: reference)

    _ = try await driver.outcome(of: handle, on: reference)

    let event = try XCTUnwrap(
      harness.applet.eventHub.log(for: tab.id)?.events.first { $0.kind == .scriptFinished })

    XCTAssertEqual(event.fields["handle"], .string(handle))
    XCTAssertEqual(event.fields["size"], .number(5))
    XCTAssertEqual(event.fields["error"], .bool(false))
  }

  /// Catches a handle cap that is not per tab, a refusal that does not say how to free a slot, and
  /// a discard that leaves the slot held. The refusal reads as busy, which a script sees as refused,
  /// and an exec driver sees as the code `busy`.
  func testAFullTabRefusesRunScriptAndADiscardFreesASlot() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.handlesPerTab = 3

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    var handles: [String] = []

    for _ in 0..<3 { handles.append(try driver.run("return 1", on: reference)) }

    let refused = driver.error(
      driver.send("run-script", ["source": .string("return 1")], on: reference))

    XCTAssertEqual(refused?.code, .busy)
    XCTAssertTrue(refused?.message.contains("discard-result") == true, refused?.message ?? "")

    _ = try driver.fields(
      driver.send("discard-result", ["handle": .string(handles[0])], on: reference))

    XCTAssertNoThrow(try driver.run("return 1", on: reference))

    let gone = driver.error(
      driver.send(
        "read-result", ["handle": .string(handles[0])], on: reference))

    XCTAssertEqual(gone?.code, .notFound)
  }

  /// Catches a loop that never frees its handles. A hundred runs, each read and discarded, never
  /// reach a cap of sixteen.
  func testAHundredRunsEachReadAndDiscardedNeverHitTheCap() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    for index in 0..<100 {
      let handle = try driver.run("return \(index)", on: reference)

      let read = try await driver.outcome(of: handle, on: reference)

      XCTAssertEqual(read, .text("\(index)"))

      _ = try driver.fields(
        driver.send("discard-result", ["handle": .string(handle)], on: reference))
    }

    XCTAssertEqual(harness.applet.results.count(on: tab.id), 0)
  }

  /// Catches an unfinished handle that reads as an empty result. A script that never settles reads
  /// as pending, which has no data field and no error.
  func testReadResultOnAnUnfinishedHandleRepliesWithPendingNotAResult() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let handle = try driver.run("await new Promise(function () {})", on: reference)
    let read = try driver.read(handle, offset: 0, on: reference)

    XCTAssertEqual(read.fields, ["pending": .bool(true)])
    XCTAssertNil(read.data)
  }

  /// Catches a handle that one kind of caller makes and the other reads.
  func testAHandleMadeByAScriptRefusesAReadByADriver() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let handle = try driver.run("return 1", on: reference)

    _ = try await driver.outcome(of: handle, on: reference)

    let refused = driver.error(
      driver.send(
        "read-result", ["handle": .string(handle)], on: reference, kind: .driver))

    XCTAssertEqual(refused?.code, .refused)
  }

  // MARK: Mapping

  private static let mapped = """
    return { a: null, 'foo bar': 1, nan: NaN, up: Infinity, down: -Infinity, \
    when: new Date(0), list: [undefined, null, 0.1], missing: undefined, \
    tiny: 5e-324, big: 1.7976931348623157e308, text: 'caf\\u00e9' };
    """

  /// Catches a mapping from JavaScript that differs between the two forms, or between a page and the
  /// stated rules. Null, a key with a space, NaN, the infinities, a Date, and exact doubles arrive as
  /// stated, in Janet's notation for a script and in JSON for an exec driver.
  func testJavaScriptValuesArriveInTheStatedMappingInJanetAndInJSON() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    let janet = try await value(driver, Self.mapped, on: reference, kind: .script)
    let json = try await value(driver, Self.mapped, on: reference, kind: .driver)

    XCTAssertEqual(
      janet,
      .text(
        #"{"a" :null "big" 1.7976931348623157e+308 "down" "-Infinity" "foo bar" 1 "list" [:null :null 0.1] "nan" "NaN" "text" "café" "tiny" 5e-324 "up" "Infinity" "when" "1970-01-01T00:00:00.000Z"}"#
      ))
    XCTAssertEqual(
      json,
      .text(
        #"{"a":null,"big":1.7976931348623157e+308,"down":"-Infinity","foo bar":1,"list":[null,null,0.1],"nan":"NaN","text":"café","tiny":5e-324,"up":"Infinity","when":"1970-01-01T00:00:00.000Z"}"#
      ))
  }

  /// Catches a lone surrogate that is cut, refused, or written differently by the two forms. Both
  /// forms write the replacement character.
  func testALoneSurrogateMapsToTheReplacementCharacterInBothForms() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for kind in [AppletCallerKind.script, .driver] {
      let outcome = try await value(
        driver, "return 'a\\ud800b'", on: reference, kind: kind)

      XCTAssertEqual(outcome, .text("\"a\u{FFFD}b\""), "\(kind)")
    }
  }

  /// Catches a chunk boundary that cuts a multi-byte character, so the joined text is damaged. The
  /// result is three-byte characters, longer than a chunk, and the joined chunks decode whole.
  func testAResultCrossingAChunkBoundaryInsideAMultiByteCharacterArrivesWhole() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let count = ResultLimits.live.scriptChunkBytes

    let outcome = try await value(
      driver, "return '\\u20ac'.repeat(\(count))", on: reference)

    XCTAssertEqual(outcome, .text("\"" + String(repeating: "\u{20AC}", count: count) + "\""))

    let handle = try driver.run("return '\\u20ac'.repeat(\(count))", on: reference)

    _ = try await driver.outcome(of: handle, on: reference)

    let first = try XCTUnwrap(try driver.read(handle, offset: 0, on: reference).data)

    XCTAssertEqual(first.count, ResultLimits.live.scriptChunkBytes)
    XCTAssertNil(String(data: first, encoding: .utf8), "the first chunk ends inside a character")
  }

  /// Catches a result past a bound that is sent, or one that costs the app. A result nested past the
  /// nesting cap, one with a cycle, one past the byte cap, and a value that cannot be sent each read
  /// as a refusal, and the page and the app both stay up.
  func testAResultPastTheNestingOrByteCapOrNotSendableIsRefusedBeforeItIsSent() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.bytesPerResult = 200_000

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for source in [
      "var v = []; for (var i = 0; i < 40; i++) { v = [v]; } return v",
      "var o = {}; o.self = o; return o",
      "return 'x'.repeat(300000)",
      "return 'x'.repeat(100000000)",
      "return function () {}",
      "return Symbol('s')",
      "return 10n",
      "return document.body",
    ] {
      guard case .error(.object(let error)) = try await value(driver, source, on: reference),
        case .string(let kind)? = error["kind"]
      else { return XCTFail("no refusal for \(source)") }

      XCTAssertEqual(kind, "refused", source)
    }

    let survived = try await value(driver, "return 1", on: reference)

    XCTAssertEqual(survived, .text("1"))
  }

  /// Catches a result larger than one reply that is cut instead of read in chunks, and one over its
  /// cap that is kept. The first reads whole in chunks, and the second is refused with the reason.
  func testAResultLargerThanOneReplyIsReadInChunksAndAboveTheCapRefused() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.bytesPerResult = 400_000

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    let outcome = try await value(driver, "return 'y'.repeat(300000)", on: reference)

    XCTAssertEqual(outcome, .text("\"" + String(repeating: "y", count: 300_000) + "\""))

    let refused = try await value(driver, "return 'y'.repeat(500000)", on: reference)

    guard case .error(.object(let error)) = refused, case .string(let message)? = error["message"]
    else { return XCTFail("a result over the cap was kept") }

    XCTAssertTrue(message.contains("larger"), message)
  }

  /// Catches serialization on the main thread, where a large result would hold the window. The text
  /// is written by a task off the main actor.
  func testTheResultIsSerializedOffTheMainThread() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let seen = ThreadLog()

    harness.applet.onConvert = { seen.record(Thread.isMainThread) }

    _ = try await value(driver, "return [1, 2, 3]", on: reference)

    XCTAssertEqual(seen.values, [false])
  }

  // MARK: Worlds

  /// Catches a call that can name a world of uniterm's own, and a script that can reach the
  /// unsent-input tracker's handler. The world is one of two names, and the tracker's handler is
  /// not present in either world.
  func testAScriptCannotNameOrReachUnitermsOwnWorlds() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for world in ["uniterm.unsent-input", "unsent-input", "controller", ""] {
      let error = driver.error(
        driver.send(
          "run-script", ["source": .string("return 1"), "world": .string(world)], on: reference))

      XCTAssertEqual(error?.code, .badArgument, world)
    }

    for world in ["isolated", "page"] {
      let outcome = try await value(
        driver,
        """
        try { return typeof window.webkit.messageHandlers.\(UnsentInputScript.handlerName) }
        catch (error) { return 'unreachable' }
        """, on: reference, world: world)

      XCTAssertTrue(
        [.text("\"undefined\""), .text("\"unreachable\"")].contains(outcome), "\(world): \(outcome)"
      )
    }
  }

  /// Catches a script that runs in the page's world by default, where the page can wrap and detect
  /// it. A value set by an isolated run is not visible to the page, and one set by a page-world run
  /// is.
  func testTheIsolatedWorldIsTheDefaultAndThePageWorldIsOptIn() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    _ = try await value(driver, "window.setByDefault = 1; return 0", on: reference)
    _ = try await value(driver, "window.setInPage = 1; return 0", on: reference, world: "page")

    let seen = await harness.run("[typeof window.setByDefault, typeof window.setInPage]")

    XCTAssertEqual(seen as? [String], ["undefined", "number"])
  }

  /// Catches a name that is not a plain identifier, or one in uniterm's own prefix, bound as an
  /// argument, which would let a call reach the wrapper's own variables.
  func testAnArgumentNameThatIsNotAPlainIdentifierIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for name in ["two words", "1x", "__uniterm_token", "a-b", ""] {
      let error = driver.error(
        driver.send(
          "run-script",
          ["source": .string("return 1"), "arguments": .object([name: .number(1)])], on: reference))

      XCTAssertEqual(error?.code, .badArgument, name)
    }
  }

  // MARK: Authority

  /// Catches a script run by a controller on a tab it did not open, or by one without the power.
  func testRunScriptNeedsBrowserScriptAndATabTheControllerOpened() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    let without = driver.error(
      driver.send(
        "run-script", ["source": .string("return 1")], on: reference,
        holding: [.browserNavigation, .browserRead]))

    XCTAssertEqual(without?.code, .permissionMissing)

    let other = driver.error(
      driver.send(
        "run-script", ["source": .string("return 1")], on: reference,
        as: AppletCaller(grant: "connection 2")))

    XCTAssertEqual(other?.code, .notOwned)
  }

  /// Catches a handle read by a holder of another power. A handle made under browser script reads
  /// only under browser script. A controller holding browser cookies or pane capture, whose
  /// read-result alternates let the command through dispatch, gets nothing for it, and the grant is
  /// the same one that made it, so the power check is the only guard here.
  func testAHolderOfCookiesOrPaneCaptureButNotScriptCannotReadAScriptsHandle() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let handle = try driver.run("return 1", on: reference)

    _ = try await driver.outcome(of: handle, on: reference)

    for other: AppletCommandPermission in [.browserCookies, .paneCapture] {
      let read = driver.error(
        driver.send(
          "read-result", ["handle": .string(handle), "offset": .number(0)], on: reference,
          holding: [other]))
      let discard = driver.error(
        driver.send(
          "discard-result", ["handle": .string(handle)], on: reference, holding: [other]))

      XCTAssertEqual(read?.code, .notFound, "\(other)")
      XCTAssertEqual(discard?.code, .notFound, "\(other)")
    }

    XCTAssertTrue(harness.applet.results.holds(handle), "a holder of another power freed it")
  }

  /// Catches handles that outlive a run, a revocation, or the tab. The slot is freed when the grant
  /// ends and when the tab closes, so a script cannot read a result after its authority is gone.
  func testHandlesAreFreedAtRunEndRevocationAndTabClose() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let first = try driver.run("return 1", on: reference)

    _ = try await driver.outcome(of: first, on: reference)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertFalse(harness.applet.results.holds(first))
    XCTAssertEqual(harness.applet.results.count, 0)

    let again = ControllerDriver(harness, grant: AppletCaller(grant: "connection 3"))
    let (second, secondTab) = try await opened(again, "/b", titled: "B")
    let kept = try again.run("return 2", on: second)

    _ = try await again.outcome(of: kept, on: second)

    harness.applet.tabOwners[secondTab.id] = nil
    harness.applet.grantDidEnd(again.grant)

    XCTAssertEqual(harness.applet.results.count, 0)
    _ = tab
  }
}

/// Records, from any thread, which thread a callback ran on.
final class ThreadLog: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [Bool] = []

  func record(_ value: Bool) {
    lock.lock()
    seen.append(value)
    lock.unlock()
  }

  var values: [Bool] {
    lock.lock()
    defer { lock.unlock() }

    return seen
  }
}

/// Every case of `BrowserScriptTests` over WebKit's public call, with browser input held.
@MainActor
final class BrowserScriptPublicRouteTests: BrowserScriptTests {
  override class var privateReport: PrivateCapabilityReport {
    PrivateCapabilityReport(available: [])
  }
}
