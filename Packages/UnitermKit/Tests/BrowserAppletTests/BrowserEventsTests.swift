import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import StatusKit
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's page events and frames against a real browser and a local server, through shared
/// dispatch stepped by hand.
///
/// Each test here waits on a real web view or the fixture server, since only WebKit raises a
/// navigation delegate callback, runs a document-start script in a frame, or reports a frame's
/// origin. No cheaper layer proves what the page produces. The buffer's bounds, the cursor's
/// arithmetic, and the waiting calls are proved without a page in `BrowserEventLogTests` and
/// `BrowserEventHubTests`.
@MainActor
final class BrowserEventsTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/redirect":
      return .redirect(to: "/landed")

    case "/frames":
      let other = "http://localhost:\(request.headers["host"]?.split(separator: ":").last ?? "0")"

      return Pages.page(
        "Frames",
        "<iframe src='/leaf'></iframe><iframe src='\(other)/leaf'></iframe>")

    case "/nested":
      return Pages.page("Nested", "<iframe src='/frames'></iframe>")

    case "/many":
      return Pages.page(
        "Many",
        "<script>for (var i = 0; i < 1000; i++) {"
          + "var f = document.createElement('iframe'); f.src = 'about:blank';"
          + "document.body.appendChild(f); }</script>")

    case "/long":
      return Pages.page("Long", "<p>x</p>")

    case "/flooder":
      return Pages.page(
        "Flooder",
        "<script>for (var i = 0; i < 5000; i++) { parent.postMessage({uniterm: "
          + "('0'.repeat(32) + i.toString(16)).slice(-32)}, '*'); }"
          + "parent.postMessage({flooded: true}, '*');</script>")

    case "/flood-parent", "/relay-parent":
      let relay =
        request.path == "/relay-parent"
        ? "if (d && typeof d.uniterm === 'string' && !/^0{16}/.test(d.uniterm)) {"
          + "document.getElementById('b').contentWindow.postMessage(d, '*'); }"
        : ""

      return Pages.page(
        "Parent",
        "<iframe id=b src='/flooder'></iframe><script>addEventListener('message', function (e) {"
          + "var d = e.data; if (d && d.flooded) { for (var i = 0; i < 3; i++) {"
          + "var f = document.createElement('iframe'); f.src = '/leaf';"
          + "document.body.appendChild(f); } } \(relay) });</script>")

    case "/cached-parent", "/cached-leaf", "/cached-plain":
      return FixtureServer.Response(
        status: 200,
        headers: [("Content-Type", "text/html"), ("Cache-Control", "max-age=3600")],
        body: Data(
          ("<title>Cached</title><body>"
            + (request.path == "/cached-parent" ? "<iframe src='/cached-leaf'></iframe>" : "")
            + "</body>").utf8))

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let grant = AppletCaller(grant: "connection 1")
  private var turns: [@MainActor () -> Void] = []

  private lazy var dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }

  private func make(services: BrowserServices = .testing()) async throws -> BrowserHarness {
    try await BrowserHarness.make(services: services, hosting: .window, handler: Self.pages)
  }

  private let read: Set<AppletCommandPermission> = [.browserNavigation, .browserRead]

  /// Sends a command and steps the queue. A reply that waits stays out of `result` until it
  /// completes, and `pending` holds a closure that reads it.
  @discardableResult
  private func send(
    _ harness: BrowserHarness, _ name: String, _ arguments: [String: JSONValue] = [:],
    on tab: String? = nil, as caller: AppletCaller? = nil,
    holding powers: Set<AppletCommandPermission>? = nil,
    standing: Set<AppletCommandPermission>? = nil,
    reply: @escaping @MainActor (Result<JSONValue, AppletCommandError>) -> Void = { _ in }
  ) -> Result<JSONValue, AppletCommandError>? {
    var result: Result<JSONValue, AppletCommandError>?
    let identity = caller ?? grant
    let held = powers ?? read

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: BrowserApplet.descriptionTypeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: name, arguments: .object(arguments)),
      to: harness.applet, authority: { nil },
      caller: {
        CommandCaller(
          identity: identity, permissions: held, standing: standing,
          budget: ProgramBudgetSource(
            key: "test-\(identity.grant)", name: "test controller", window: nil, pane: nil))
      },
      tab: tab.flatMap(AppletTabID.init(reply:)),
      reply: {
        result = $0
        reply($0)
      })

    let bodies = turns
    turns = []
    for body in bodies { body() }

    return result
  }

  private func open(_ harness: BrowserHarness, _ path: String) throws -> (String, BrowserTab) {
    let reply = try XCTUnwrap(
      send(
        harness, "open", ["url": .string(harness.server.url(path).absoluteString)]))
    guard case .success(.object(let fields)) = reply, case .string(let reference)? = fields["tab"],
      let id = AppletTabID(reply: reference),
      let tab = harness.applet.tabs.first(where: { $0.id == id })
    else {
      XCTFail("open answered \(String(describing: reply))")
      throw AppletCommandError(.failed, "open answered no tab")
    }

    return (reference, tab)
  }

  private func fields(_ result: Result<JSONValue, AppletCommandError>?) throws -> [String:
    JSONValue]
  {
    guard case .success(.object(let fields))? = result else {
      XCTFail("answered \(String(describing: result))")
      throw AppletCommandError(.failed, "no object")
    }

    return fields
  }

  private func kinds(_ reply: [String: JSONValue]) -> [String] {
    guard case .array(let events)? = reply["events"] else { return [] }

    return events.compactMap {
      if case .object(let event) = $0, case .string(let kind)? = event["kind"] { return kind }

      return nil
    }
  }

  private func cursor(_ reply: [String: JSONValue]) -> Int {
    if case .number(let number)? = reply["cursor"] { return Int(number) }

    return -1
  }

  /// The events of the tab since `cursor`, waiting up to a loop of replies for `kind`.
  private func collect(
    _ harness: BrowserHarness, _ reference: String, from start: Int, until kind: String,
    holding powers: Set<AppletCommandPermission>? = nil
  ) async throws -> [[String: JSONValue]] {
    var position = start
    var seen: [[String: JSONValue]] = []

    await harness.eventually("the \(kind) event arrives") {
      let reply = try? self.fields(
        self.send(
          harness, "next-events", ["cursor": .number(Double(position)), "timeout-ms": .number(0)],
          on: reference, holding: powers))

      guard let reply else { return true }

      if case .array(let events)? = reply["events"] {
        for case .object(let event) in events { seen.append(event) }
      }

      position = self.cursor(reply)

      return seen.contains { $0["kind"] == .string(kind) }
    }

    return seen
  }

  // MARK: Navigation

  /// Catches a load whose delegate callbacks do not reach the buffer, or that arrive out of order.
  /// A reader that starts from now sees the whole load of the page it then opens, even when the
  /// load finishes before its first read.
  func testALoadBuffersStartedCommittedAndFinishedInOrderForAReaderMadeBeforeIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/a")

    await harness.host.until("the page loads") { opened.pageTitle == "A" && !opened.isLoading }

    let start = cursor(try fields(send(harness, "next-events", on: reference)))

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/b").absoluteString)],
      on: reference)
    await harness.host.until("the second page loads") {
      opened.pageTitle == "B" && !opened.isLoading
    }

    let seen = try await collect(harness, reference, from: start, until: "navigation-finished")
    let navigation = seen.filter {
      if case .string(let kind)? = $0["kind"] { return kind.hasPrefix("navigation-") }

      return false
    }

    XCTAssertEqual(
      navigation.compactMap { if case .string(let kind)? = $0["kind"] { kind } else { nil } },
      ["navigation-started", "navigation-committed", "navigation-finished"])

    for event in navigation {
      guard case .string(let address)? = event["url"] else { return XCTFail("no url \(event)") }

      XCTAssertTrue(address.hasSuffix("/b"), address)
      XCTAssertEqual(event["truncated"], .bool(false))
    }
  }

  /// Catches a server redirect that raises no event, or one that names the page it left.
  func testAServerRedirectIsAnEventNamingItsTarget() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, _) = try open(harness, "/a")
    let start = cursor(try fields(send(harness, "next-events", on: reference)))

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/redirect").absoluteString)],
      on: reference)

    let seen = try await collect(harness, reference, from: start, until: "navigation-finished")
    let redirect = try XCTUnwrap(seen.first { $0["kind"] == .string("server-redirect") })

    guard case .string(let address)? = redirect["url"] else { return XCTFail("no url") }

    XCTAssertTrue(address.hasSuffix("/landed"), address)
  }

  /// Catches a failed load that raises no event, which would leave a waiting script to its timeout.
  func testAFailedLoadIsAnEventWithItsCode() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, _) = try open(harness, "/a")
    let start = cursor(try fields(send(harness, "next-events", on: reference)))
    let closed = try FixtureServer.closedPort()

    _ = send(
      harness, "navigate", ["url": .string("http://127.0.0.1:\(closed)/")], on: reference)

    let seen = try await collect(harness, reference, from: start, until: "navigation-failed")
    let failed = try XCTUnwrap(seen.first { $0["kind"] == .string("navigation-failed") })

    XCTAssertNotNil(failed["code"])
    XCTAssertNotNil(failed["message"])
  }

  /// Catches a lost content process that raises no event, so a script cannot tell a rebuild
  /// happened. The buffer survives the web view's replacement.
  func testALostContentProcessIsAnEventAndTheBufferSurvivesIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/a")
    let start = cursor(try fields(send(harness, "next-events", on: reference)))

    await harness.host.until("the page loads") { opened.pageTitle == "A" && !opened.isLoading }

    opened.webViewWebContentProcessDidTerminate(opened.webView)

    let seen = try await collect(
      harness, reference, from: start, until: "content-process-terminated")

    XCTAssertTrue(seen.contains { $0["kind"] == .string("content-process-terminated") })
  }

  /// Catches a long address that arrives whole, or cut with no flag. A page at an address longer
  /// than the field cap raises an event whose url is a prefix with the flag set, so a script cannot
  /// mistake it for the whole address.
  func testAnAddressOverTheFieldCapArrivesCutWithTheFlagSet() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/a")

    await harness.host.until("the page loads") { opened.pageTitle == "A" && !opened.isLoading }

    let start = cursor(try fields(send(harness, "next-events", on: reference)))
    let long = "/long?q=" + String(repeating: "x", count: 3000)

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url(long).absoluteString)],
      on: reference)

    let seen = try await collect(harness, reference, from: start, until: "navigation-finished")
    let finished = try XCTUnwrap(seen.first { $0["kind"] == .string("navigation-finished") })

    guard case .string(let address)? = finished["url"] else { return XCTFail("no url") }

    XCTAssertEqual(finished["truncated"], .bool(true))
    XCTAssertLessThanOrEqual(address.utf8.count, BrowserEventLimits.addressBytes)
    XCTAssertTrue(harness.server.url(long).absoluteString.hasPrefix(address))
  }

  // MARK: Frames

  /// Catches a frame ID that names a page's frame wrongly. The spike here is the parent link: a
  /// same-origin and a cross-origin iframe each report under the main frame's ID, and the origin
  /// comes from WebKit.
  func testSubframesAppearWithTheirParentAndOrigin() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/a")
    let start = cursor(try fields(send(harness, "next-events", on: reference)))

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/frames").absoluteString)],
      on: reference)
    await harness.host.until("the page loads") { opened.pageTitle == "Frames" && !opened.isLoading }

    var listed: [[String: JSONValue]] = []

    await harness.eventually("both subframes are linked to their parent") {
      guard case .success(.object(let reply))? = self.send(harness, "list-frames", on: reference),
        case .array(let frames)? = reply["frames"]
      else { return false }

      listed = frames.compactMap { if case .object(let item) = $0 { item } else { nil } }

      return listed.count == 3
    }

    let main = try XCTUnwrap(listed.first { $0["main"] == .bool(true) })
    let children = listed.filter { $0["main"] == .bool(false) }

    XCTAssertEqual(children.count, 2)
    XCTAssertTrue(children.allSatisfy { $0["parent"] == main["frame"] })
    let origins: [String] = children.compactMap {
      if case .string(let origin)? = $0["origin"] { return origin }

      return nil
    }

    XCTAssertEqual(
      Set(origins.map { String($0.split(separator: ":")[1]) }), ["//127.0.0.1", "//localhost"])

    let seen = try await collect(harness, reference, from: start, until: "frame-appeared")

    XCTAssertGreaterThanOrEqual(seen.filter { $0["kind"] == .string("frame-appeared") }.count, 3)
  }

  /// Catches a frame table that keeps a frame the page removed or navigated away from. A frame
  /// leaves the list when its document goes, so a script never targets a frame that is gone.
  func testAFrameLeavesTheListWhenItsFrameIsRemovedOrThePageNavigates() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/frames")
    await harness.host.until("the page loads") { opened.pageTitle == "Frames" && !opened.isLoading }

    func listed() -> [[String: JSONValue]] {
      guard case .success(.object(let reply))? = send(harness, "list-frames", on: reference),
        case .array(let frames)? = reply["frames"]
      else { return [] }

      return frames.compactMap { if case .object(let item) = $0 { item } else { nil } }
    }

    await harness.eventually("both subframes link") { listed().count == 3 }

    await harness.run("document.querySelector('iframe').remove()")
    await harness.eventually("the removed frame leaves the list") { listed().count == 2 }

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/b").absoluteString)],
      on: reference)
    await harness.host.until("the next page loads") { opened.pageTitle == "B" && !opened.isLoading }
    await harness.eventually("only the new main frame is listed") { listed().count == 1 }

    XCTAssertEqual(listed().first?["main"], .bool(true))
  }

  // MARK: Frame reporter

  private func frames(_ harness: BrowserHarness, _ reference: String) -> [[String: JSONValue]] {
    guard case .success(.object(let reply))? = send(harness, "list-frames", on: reference),
      case .array(let frames)? = reply["frames"]
    else { return [] }

    return frames.compactMap { if case .object(let item) = $0 { item } else { nil } }
  }

  private func assertAllChildrenBelongToTheMainFrame(
    _ listed: [[String: JSONValue]], file: StaticString = #filePath, line: UInt = #line
  ) {
    let main = listed.first { $0["main"] == .bool(true) }

    XCTAssertNotNil(main, file: file, line: line)

    for child in listed where child["main"] == .bool(false) {
      XCTAssertEqual(child["parent"], main?["frame"], "\(child)", file: file, line: line)
    }
  }

  /// Catches a child that fills its parent's room for link nonces, so the parent's real children
  /// are never announced. A child posts five thousand nonces, and three more iframes are added
  /// after. All of them are announced under the main frame.
  func testAChildFloodingItsParentWithNoncesCannotKeepItsSiblingsUnannounced() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/flood-parent")

    await harness.host.until("the page loads") { opened.pageTitle == "Parent" && !opened.isLoading }
    await harness.eventually("the flooder and three more are linked", seconds: 20) {
      self.frames(harness, reference).count == 5
    }

    assertAllChildrenBelongToTheMainFrame(frames(harness, reference))
  }

  /// Catches a page that relays a child's nonce to another frame to name the wrong parent. The page
  /// relays every nonce it sees to its flooding child, whose reporter must not take a message from
  /// its parent as a link. Each child stays under the main frame.
  func testAPageRelayingANonceToAnotherFrameCannotNameTheWrongParent() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/relay-parent")

    await harness.host.until("the page loads") { opened.pageTitle == "Parent" && !opened.isLoading }
    await harness.eventually("every child is linked", seconds: 20) {
      self.frames(harness, reference).count == 5
    }

    assertAllChildrenBelongToTheMainFrame(frames(harness, reference))
  }

  /// Catches a page restored from the back-forward cache that lists no frames. The document
  /// scripts do not run again on a restore, so the reporter announces on `pageshow`. A real back
  /// navigation to a cacheable page with an iframe lists both frames again.
  func testAPageRestoredByABackNavigationListsItsFramesAgain() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/cached-parent")

    await harness.host.until("the page loads") { opened.pageTitle == "Cached" && !opened.isLoading }
    await harness.eventually("both frames are listed") {
      self.frames(harness, reference).count == 2
    }

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/cached-plain").absoluteString)],
      on: reference)
    await harness.eventually("the plain page's one frame is listed") {
      self.frames(harness, reference).count == 1 && !opened.isLoading
    }

    _ = send(harness, "back", on: reference)
    await harness.eventually("the restored page lists both frames again", seconds: 20) {
      self.frames(harness, reference).count == 2
    }

    assertAllChildrenBelongToTheMainFrame(frames(harness, reference))
  }

  /// Catches a reporter on a tab no controller owns, and one that is lost when the web view is
  /// replaced. The user's own tab carries no reporter script. An owned tab carries it, and a web
  /// view built after a content process loss carries it again.
  func testOnlyAnOwnedTabCarriesTheReporterAndKeepsItAcrossARebuild() async throws {
    let harness = try await make()
    defer { harness.stop() }

    func carries(_ tab: BrowserTab) -> Bool {
      tab.webView.configuration.userContentController.userScripts.contains {
        $0.source == FrameReporter.source
      }
    }

    let users = harness.applet.tab
    let (_, owned) = try open(harness, "/a")

    XCTAssertFalse(users.reportsFrames)
    XCTAssertFalse(carries(users), "the user's own tab carries the reporter")
    XCTAssertTrue(owned.reportsFrames)
    XCTAssertTrue(carries(owned))

    owned.webViewWebContentProcessDidTerminate(owned.webView)

    XCTAssertTrue(carries(owned), "the rebuilt web view lost the reporter")
    XCTAssertFalse(carries(users))
  }

  // MARK: Open and standing powers

  /// Catches a tab's own first load that no reader can see. The tab's ID exists only after open, so
  /// open answers with the buffer's starting cursor, and a read from it sees the load that open
  /// began, even when the load finished before the first read.
  func testTheLoadOpenBeganIsObservableFromTheCursorOpenAnswered() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let reply = try fields(
      send(harness, "open", ["url": .string(harness.server.url("/a").absoluteString)]))

    guard case .string(let reference)? = reply["tab"], let id = AppletTabID(reply: reference),
      let opened = harness.applet.tabs.first(where: { $0.id == id })
    else { return XCTFail("open answered \(reply)") }

    XCTAssertEqual(reply["cursor"], .number(0))

    await harness.host.until("the page loads") { opened.pageTitle == "A" && !opened.isLoading }

    let seen = try await collect(harness, reference, from: 0, until: "navigation-finished")

    XCTAssertEqual(
      seen.compactMap { if case .string(let kind)? = $0["kind"] { kind } else { nil } }
        .filter { $0.hasPrefix("navigation-") },
      ["navigation-started", "navigation-committed", "navigation-finished"])
  }

  /// Catches a power allowed once for one command that starts a standing record of a tab's
  /// addresses. A caller whose browser read stands for one command only has nothing buffered, and
  /// one whose read stands for the run does.
  func testAPowerAllowedOnceStartsNoStandingRecord() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let onceOnly: Set<AppletCommandPermission> = [.browserNavigation]
    let reply = try fields(
      send(
        harness, "open", ["url": .string(harness.server.url("/a").absoluteString)],
        holding: [.browserNavigation, .browserRead], standing: onceOnly))

    guard case .string(let reference)? = reply["tab"], let id = AppletTabID(reply: reference),
      let opened = harness.applet.tabs.first(where: { $0.id == id })
    else { return XCTFail("open answered \(reply)") }

    await harness.host.until("the page loads") { opened.pageTitle == "A" && !opened.isLoading }

    XCTAssertEqual(harness.applet.eventHub.log(for: id)?.newest, 0, "a once grant was recorded")

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/b").absoluteString)], on: reference,
      holding: [.browserNavigation, .browserRead])
    await harness.host.until("the second page loads") {
      opened.pageTitle == "B" && !opened.isLoading
    }

    XCTAssertGreaterThan(
      harness.applet.eventHub.log(for: id)?.newest ?? 0, 0, "a standing grant was not recorded")
  }

  // MARK: Gating

  /// Catches a buffer that stores kinds the caller's powers do not cover, or a reply that shows
  /// them. A caller holding navigation alone is refused next-events and list-frames, and the buffer
  /// takes none of its events.
  func testHiddenKindsAreNeverStoredOrShownAndAreRefusedClearly() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let navigationOnly: Set<AppletCommandPermission> = [.browserNavigation]
    let reply = try XCTUnwrap(
      send(
        harness, "open", ["url": .string(harness.server.url("/a").absoluteString)],
        holding: navigationOnly))

    guard case .success(.object(let opened)) = reply, case .string(let reference)? = opened["tab"],
      let id = AppletTabID(reply: reference),
      let tab = harness.applet.tabs.first(where: { $0.id == id })
    else { return XCTFail("open answered \(reply)") }

    await harness.host.until("the page loads") { tab.pageTitle == "A" && !tab.isLoading }

    for name in ["next-events", "list-frames"] {
      for powers: Set<AppletCommandPermission> in [navigationOnly] {
        guard case .failure(let error)? = send(harness, name, on: reference, holding: powers)
        else { return XCTFail("\(name) ran for \(powers)") }

        XCTAssertEqual(error.code, .permissionMissing, "\(name) \(powers)")
      }
    }

    XCTAssertEqual(harness.applet.eventHub.log(for: id)?.newest, 0, "hidden kinds took bytes")

    let now = try fields(send(harness, "next-events", on: reference))

    XCTAssertEqual(cursor(now), 0)
  }

  /// Catches a tab the controller did not open that has a buffer, and a buffer that outlives its
  /// tab's ownership. The user's tab has none. Ending the grant discards the opened tab's, and a
  /// later read is a structured error.
  func testOnlyAnOwnedTabHasABufferAndEndingTheGrantDiscardsIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let users = harness.applet.tab
    let (reference, opened) = try open(harness, "/a")

    XCTAssertNil(harness.applet.eventHub.log(for: users.id))
    XCTAssertNotNil(harness.applet.eventHub.log(for: opened.id))

    guard
      case .failure(let refused)? = send(
        harness, "next-events", on: users.id.replyText)
    else { return XCTFail("the user's tab answered") }

    XCTAssertEqual(refused.code, .notOwned)
    XCTAssertTrue(users.frames.live.isEmpty, "an unowned tab grew a frame table")

    harness.applet.grantDidEnd(grant)

    XCTAssertNil(harness.applet.eventHub.log(for: opened.id))

    guard case .failure(let ended)? = send(harness, "next-events", on: reference)
    else { return XCTFail("an ended grant read") }

    XCTAssertEqual(ended.code, .notOwned)
  }

  // MARK: Floods

  /// Catches a page that makes a thousand iframes pushing a reply past the reply cap, or holding
  /// the main thread. Every reply stays inside one script reply's body, the count of dropped events
  /// is reported, and the main thread is never held. The page's own work runs in its content
  /// process, so the main thread's own time measures what uniterm does with the reports.
  ///
  /// A turn held for a second fails in two ways: the main thread ran for a second in it, or it was
  /// blocked on a wait for a second. A thread that was ready to run and not scheduled fails
  /// neither, since that time measures the runner. CI's runners have held a ready main thread for
  /// three seconds while it ran for a third of one.
  func testAThousandIframesNeverPushAReplyPastTheCapOrBlockTheMainThread() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (reference, opened) = try open(harness, "/a")

    await harness.host.until("the page loads") { opened.pageTitle == "A" && !opened.isLoading }

    let start = cursor(try fields(send(harness, "next-events", on: reference)))
    let bound = Duration.seconds(1)
    var longestRan = Duration.zero
    var longGaps: [(span: ClosedRange<ContinuousClock.Instant>, ran: Duration)] = []
    var last = ContinuousClock.now
    var lastRan = Self.mainThreadRan()
    let ticking = Flag()
    let sampler = ThreadStateSampler(thread: pthread_mach_thread_np(pthread_self()))

    // Each turn's gap records the main thread's own CPU time in it. A gap as long as the bound is
    // kept, so the sampler can say how much of it the thread spent waiting.
    let ticker = Task { @MainActor in
      while ticking.on {
        let now = ContinuousClock.now
        let ran = Self.mainThreadRan()

        longestRan = max(longestRan, ran - lastRan)

        if now - last >= bound {
          longGaps.append((last...now, ran - lastRan))
        }

        last = now
        lastRan = ran

        await Task.yield()
      }
    }

    _ = send(
      harness, "navigate", ["url": .string(harness.server.url("/many").absoluteString)],
      on: reference)
    await harness.host.until("the page loads") { opened.pageTitle == "Many" && !opened.isLoading }

    let id = try XCTUnwrap(AppletTabID(reply: reference))

    await harness.eventually("every frame has been reported", seconds: 60) {
      (harness.applet.eventHub.log(for: id)?.newest ?? 0) >= 1000
    }

    var position = start
    var received = 0
    var dropped = 0
    var largest = 0

    await harness.eventually("a thousand frames have been reported", seconds: 60) {
      guard
        let reply = try? self.fields(
          self.send(
            harness, "next-events",
            ["cursor": .number(Double(position)), "timeout-ms": .number(0)],
            on: reference))
      else { return true }

      if case .array(let events)? = reply["events"] {
        received += events.filter { $0.isFrameAppeared }.count
      }

      if case .number(let count)? = reply["dropped"] { dropped += Int(count) }

      largest = max(
        largest, (try? JSONEncoder().encode(JSONValue.object(reply)).count) ?? Int.max)
      position = self.cursor(reply)

      return received + dropped >= 1000
    }

    ticking.on = false
    await ticker.value
    sampler.stop()

    XCTAssertLessThanOrEqual(largest, 63 * 1024, "a reply passed the script reply cap")
    XCTAssertGreaterThan(dropped, 0, "a full buffer drops its oldest and counts them")
    XCTAssertLessThan(longestRan, bound, "the main thread ran for \(longestRan) in one turn")

    for gap in longGaps {
      let held = gap.span.upperBound - gap.span.lowerBound
      let states = sampler.states(in: gap.span)
      let samples = states.runnable + states.waiting

      // With no sample in the gap, nothing shows the thread was ready, so the whole gap counts.
      let waited = samples == 0 ? held : held * (Double(states.waiting) / Double(samples))

      XCTAssertLessThan(
        waited, bound,
        "the main thread was held for \(held), ran for \(gap.ran) of it, and waited for about "
          + "\(waited). Of \(samples) samples in the gap, \(states.runnable) found it runnable and "
          + "\(states.waiting) found it waiting")
    }
  }

  /// The CPU time the calling thread has used.
  private static func mainThreadRan() -> Duration {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)

    return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
  }
}

extension JSONValue {
  fileprivate var isFrameAppeared: Bool {
    if case .object(let event) = self { return event["kind"] == .string("frame-appeared") }

    return false
  }
}

@MainActor
private final class Flag {
  var on = true
}

/// Samples one thread's scheduler state from a thread of its own, every 5 ms until stopped.
///
/// A gap in which the main thread ran little has two readings. A runnable thread was descheduled,
/// which a loaded runner explains. A waiting thread was blocked on a wait, which is a hang. The
/// samples across the gap tell the two apart.
private final class ThreadStateSampler: @unchecked Sendable {
  private struct Sample {
    var at: ContinuousClock.Instant
    var waiting: Bool
  }

  private let lock = NSLock()
  private var samples: [Sample] = []
  private var sampling = true

  init(thread: thread_act_t) {
    Thread.detachNewThread { [self] in
      while lock.withLock({ sampling }) {
        if let waiting = Self.isWaiting(thread) {
          let sample = Sample(at: .now, waiting: waiting)
          lock.withLock { samples.append(sample) }
        }

        usleep(5_000)
      }
    }
  }

  func stop() {
    lock.withLock { sampling = false }
  }

  /// The count of samples in `span` that found the thread runnable, and the count that found it
  /// waiting.
  func states(in span: ClosedRange<ContinuousClock.Instant>) -> (runnable: Int, waiting: Int) {
    let inside = lock.withLock { samples.filter { span.contains($0.at) } }
    let waiting = inside.filter(\.waiting).count

    return (inside.count - waiting, waiting)
  }

  /// True when the thread is blocked on a wait, false when it is running or ready to run, and nil
  /// when the kernel did not answer.
  private static func isWaiting(_ thread: thread_act_t) -> Bool? {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(
      MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)

    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }

    guard result == KERN_SUCCESS else { return nil }

    return info.run_state == TH_STATE_WAITING
  }
}
