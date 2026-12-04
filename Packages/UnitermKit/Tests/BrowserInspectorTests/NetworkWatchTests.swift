import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// How the network watch reports a page's requests against a real web view and the hidden
/// frontend. The page, its subresources, its fetches, and its dedicated workers each load from a
/// local server, so the tests read what WebKit really sends.
@MainActor
final class NetworkWatchTests: XCTestCase {
  let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(
      available: [.inspectorConnection, .consoleEvents, .networkRead]))

  final class Heard {
    var records: [NetworkRecord] = []
    var losses: [String: Int] = [:]
    var ends: [InspectorWatchEnd] = []

    func request(_ path: String) -> NetworkRecord? {
      records.first { $0.kind == .request && $0.url?.hasSuffix(path) == true }
    }

    func response(for request: NetworkRecord?) -> NetworkRecord? {
      guard let request else { return nil }

      return records.first { $0.kind == .response && $0.id == request.id }
    }

    func finished(for request: NetworkRecord?) -> NetworkRecord? {
      guard let request else { return nil }

      return records.first { $0.kind == .finished && $0.id == request.id }
    }
  }

  private func start(
    _ fixture: InspectorFixture, _ heard: Heard, session: InspectorTabSession? = nil
  ) async throws -> NetworkWatch {
    try await NetworkWatch.start(
      on: fixture.webView, gate: gate, session: session,
      onRecord: { heard.records.append($0) },
      onLoss: { heard.losses[$0, default: 0] += $1 },
      onEnd: { heard.ends.append($0) })
  }

  private func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  private func evaluate(_ source: String, in fixture: InspectorFixture) async throws {
    _ = try await fixture.webView.evaluateJavaScript("\(source); 0")
  }

  // MARK: Reports

  /// Catches a network report that needs an adapter command to arrive, or one that loses a header.
  /// The frontend enables Network itself, so the page's own requests arrive with nothing sent. A
  /// subresource, a fetch with a body, and each response carry their headers, and the post data
  /// reaches the host as a byte count only.
  func testASubresourceAndAFetchArriveWithTheirHeadersAndNoPostData() async throws {
    let server = try await FixtureServer.start { request in
      switch request.path {
      case "/sub.js":
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "text/javascript"), ("X-Custom", "yes")],
          body: Data("window.sub = 1;".utf8))
      case "/api":
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "application/json")],
          body: Data("{\"ok\":true}".utf8))
      default:
        return .html("<html><body>page</body></html>")
      }
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let watch = try await start(fixture, heard)

    try await evaluate(
      "fetch('/api',{method:'POST',body:'secret=abc',headers:{'X-Req':'1'}});"
        + "var s=document.createElement('script');s.src='/sub.js';document.head.appendChild(s)",
      in: fixture)

    let arrived = await until {
      heard.finished(for: heard.request("/api")) != nil
        && heard.finished(for: heard.request("/sub.js")) != nil
    }

    XCTAssertTrue(arrived, "\(heard.records.map(\.kind)) \(heard.losses)")

    let post = try XCTUnwrap(heard.request("/api"))

    XCTAssertEqual(post.method, "POST")
    XCTAssertEqual(post.type, "Fetch")
    XCTAssertEqual(post.postBytes, 10)
    XCTAssertTrue(post.headers.contains(["X-Req", "1"]), "\(post.headers)")

    let script = try XCTUnwrap(heard.request("/sub.js"))

    XCTAssertEqual(script.type, "Script")

    let response = try XCTUnwrap(heard.response(for: script))

    XCTAssertEqual(response.status, 200)
    XCTAssertEqual(response.mime, "text/javascript")
    XCTAssertTrue(response.headers.contains(["X-Custom", "yes"]), "\(response.headers)")

    let finished = try XCTUnwrap(heard.finished(for: script))

    XCTAssertEqual(finished.size, 15)
    XCTAssertTrue(finished.sizeKnown)

    XCTAssertTrue(heard.ends.isEmpty)

    await watch.stop()
  }

  /// Catches a page that sends more headers than the caps allow, or a header value past its cap.
  /// A server that answers with 100 headers and one 3,000-byte value reaches the host cut to 32
  /// headers and 512 bytes, with the full count beside them.
  func testHeadersAreCutToTheirCapsWithTheFullCountBeside() async throws {
    let server = try await FixtureServer.start { request in
      guard request.path == "/many" else { return .html("<html><body>page</body></html>") }

      var headers: [(name: String, value: String)] = [("Content-Type", "text/plain")]

      for index in 0..<100 { headers.append(("X-H\(index)", "v\(index)")) }

      headers.append(("X-Long", String(repeating: "L", count: 3000)))

      return FixtureServer.Response(status: 200, headers: headers, body: Data("x".utf8))
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let watch = try await start(fixture, heard)

    try await evaluate("fetch('/many')", in: fixture)

    let arrived = await until { heard.response(for: heard.request("/many")) != nil }

    XCTAssertTrue(arrived)

    let response = try XCTUnwrap(heard.response(for: heard.request("/many")))

    XCTAssertLessThanOrEqual(response.headers.count, NetworkLimits.headers)
    XCTAssertGreaterThanOrEqual(response.headerCount, 100)
    XCTAssertTrue(response.headersCut)

    let bytes = response.headers.reduce(0) { $0 + $1[0].utf8.count + $1[1].utf8.count }

    XCTAssertLessThanOrEqual(bytes, NetworkLimits.headersBytes)

    for pair in response.headers {
      XCTAssertLessThanOrEqual(pair[1].utf8.count, NetworkLimits.headerValueBytes)
    }

    await watch.stop()
  }

  /// Catches a watch that reports what the page loaded before it started, which the user never
  /// asked a controller to see.
  func testALoadFromBeforeTheWatchIsNotReported() async throws {
    let server = try await FixtureServer.start { request in
      request.path == "/early"
        ? FixtureServer.Response(
          status: 200, headers: [("Content-Type", "text/plain")], body: Data("e".utf8))
        : .html("<html><body>page</body></html>")
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    try await evaluate("fetch('/early')", in: fixture)
    try await Task.sleep(for: .milliseconds(500))

    let heard = Heard()
    let watch = try await start(fixture, heard)

    try await evaluate("fetch('/late')", in: fixture)

    let arrived = await until { heard.request("/late") != nil }

    XCTAssertTrue(arrived)
    XCTAssertNil(heard.request("/early"))

    await watch.stop()
  }

  /// Catches a redirect that hides where it went. The request that follows carries the status and
  /// the location of the response that sent it.
  func testARedirectCarriesItsStatusAndLocation() async throws {
    let server = try await FixtureServer.start { request in
      switch request.path {
      case "/go": return .redirect(to: "/there", status: 302)
      case "/there":
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "text/plain")], body: Data("t".utf8))
      default: return .html("<html><body>page</body></html>")
      }
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let watch = try await start(fixture, heard)

    try await evaluate("fetch('/go')", in: fixture)

    let arrived = await until { heard.records.contains { $0.redirectStatus != nil } }

    XCTAssertTrue(arrived)

    let hop = try XCTUnwrap(heard.records.first { $0.redirectStatus != nil })

    XCTAssertEqual(hop.redirectStatus, 302)
    XCTAssertEqual(hop.redirectLocation, "/there")
    XCTAssertTrue(hop.url?.hasSuffix("/there") == true)

    await watch.stop()
  }

  /// Pins what this WebKit does with a dedicated worker's fetch. The page's own network agent
  /// reports it, so it arrives as a page request with no worker named. A worker report that the
  /// frontend does wrap is still attributed, and the host accepts it only for a live worker.
  func testADedicatedWorkersFetchArrivesThroughThePagesNetworkAgent() async throws {
    let server = try await FixtureServer.start { request in
      switch request.path {
      case "/w.js":
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "text/javascript")],
          body: Data("fetch('/from-worker');".utf8))
      default: return .html("<html><body>page</body></html>")
      }
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let watch = try await start(fixture, heard)

    try await evaluate("globalThis.w = new Worker('/w.js')", in: fixture)

    let arrived = await until { heard.request("/from-worker") != nil }

    XCTAssertTrue(arrived, "\(heard.records.map { $0.url ?? "" }) \(heard.losses)")
    XCTAssertNil(heard.request("/from-worker")?.worker)
    XCTAssertNil(heard.request("/w.js")?.worker, "the page's own load of the worker script")

    await watch.stop()
  }

  /// Catches a cross-site navigation that silently ends the watch or loses the new page. The new
  /// document's request and response go out on the provisional target before it commits, so the
  /// frontend never sees them, and its end arrives after. A load whose request was not seen has no
  /// size a body fetch can trust. Later loads on the new target are reported.
  func testACrossSiteNavigationKeepsTheWatchAndATornLoadHasNoTrustedSize() async throws {
    let server = try await FixtureServer.start { request in
      .html(request.path == "/b" ? "<html><body>b</body></html>" : "<html><body>a</body></html>")
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/a"))

    let heard = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let watch = try await start(fixture, heard, session: session)
    let other = URL(string: "http://localhost:\(server.url("/b").port ?? 0)/b")!

    await fixture.load(url: other)

    let arrived = await until { heard.records.contains { $0.kind == .finished } }

    XCTAssertTrue(arrived, "\(heard.records.map(\.kind)) \(heard.losses) \(heard.ends)")

    let main = try XCTUnwrap(heard.records.first { $0.kind == .finished })

    XCTAssertFalse(main.sizeKnown, "a load whose request was never seen has no size to trust")
    XCTAssertTrue(heard.ends.isEmpty)
    XCTAssertTrue(watch.isActive)

    try await evaluate("fetch('/after-swap')", in: fixture)

    let later = await until { heard.finished(for: heard.request("/after-swap")) != nil }

    XCTAssertTrue(later, "the watch keeps reporting on the new target")

    await watch.stop()
  }

  /// Catches a watch that starts on a build without the capability. The gate refuses before any
  /// view is touched.
  func testAWatchWithoutTheCapabilityIsRefusedBeforeAnyInspectorStarts() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let off = PrivateCapabilityGate(report: PrivateCapabilityReport(available: []))

    do {
      _ = try await NetworkWatch.start(
        on: fixture.webView, gate: off, onRecord: { _ in }, onLoss: { _, _ in }, onEnd: { _ in })

      XCTFail("a watch started with the capability off")
    } catch {
      XCTAssertEqual((error as? PrivateCapabilityError)?.capability, .networkRead)
    }

    XCTAssertFalse(try PrivateInspector.attach(to: fixture.webView).inspector.isConnected())
  }

  // MARK: One session

  /// Catches a second connection that retires the first's bridge. Console and network watches on
  /// one view share one frontend, so stopping either leaves the other reporting.
  func testConsoleAndNetworkShareOneFrontendAndStoppingEitherLeavesTheOther() async throws {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/html")],
        body: Data("<html><body>page</body></html>".utf8))
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    var logs: [String] = []
    let session = InspectorTabSession(view: fixture.webView)
    let network = try await start(fixture, heard, session: session)
    let console = try await ConsoleWatch.start(
      on: fixture.webView, gate: gate, session: session, onEntry: { logs.append($0.text) },
      onLoss: { _, _ in }, onEnd: { _ in })

    XCTAssertEqual(session.attachedFeatures, [.console, .network])

    let frontend = try frontendView(of: fixture.webView)

    try await evaluate("console.log('one'); fetch('/first')", in: fixture)

    var arrived = await until { logs.contains("one") && heard.request("/first") != nil }

    XCTAssertTrue(arrived)

    await console.stop()

    XCTAssertTrue(network.isActive)
    XCTAssertTrue(frontend === (try frontendView(of: fixture.webView)))

    try await evaluate("console.log('two'); fetch('/second')", in: fixture)

    arrived = await until { heard.request("/second") != nil }

    XCTAssertTrue(arrived)
    XCTAssertFalse(logs.contains("two"), "a stopped console watch reports nothing")

    let again = try await ConsoleWatch.start(
      on: fixture.webView, gate: gate, session: session, onEntry: { logs.append($0.text) },
      onLoss: { _, _ in }, onEnd: { _ in })

    await network.stop()

    XCTAssertTrue(again.isActive)

    try await evaluate("console.log('three')", in: fixture)

    arrived = await until { logs.contains("three") }

    XCTAssertTrue(arrived)

    await again.stop()

    XCTAssertFalse(try PrivateInspector.attach(to: fixture.webView).inspector.isConnected())
  }

  /// Catches a user who opens Web Inspector on a tab that both watches share, and only one
  /// watch hearing of it. Both end with the reason that names the user's inspector.
  func testTheUsersInspectorEndsBothWatchesWithTheSameReason() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let heard = Heard()
    var consoleEnds: [InspectorWatchEnd] = []
    let session = InspectorTabSession(view: fixture.webView)
    let network = try await start(fixture, heard, session: session)
    let console = try await ConsoleWatch.start(
      on: fixture.webView, gate: gate, session: session, onEntry: { _ in },
      onLoss: { _, _ in }, onEnd: { consoleEnds.append($0) })

    try PrivateInspector.attach(to: fixture.webView).inspector.show()

    let ended = await until { !heard.ends.isEmpty && !consoleEnds.isEmpty }

    XCTAssertTrue(ended)
    XCTAssertEqual(heard.ends, [.userInspector])
    XCTAssertEqual(consoleEnds, [.userInspector])
    XCTAssertFalse(network.isActive)
    XCTAssertFalse(console.isActive)

    await network.stop()
    await console.stop()
  }

  /// Catches a stale handle that strips a newer watch. A watch that was replaced without being
  /// stopped, as one the user's inspector ended can be, still holds its handle. Stopping it later
  /// detaches only its own listener, so the newer watch of the same feature keeps reporting.
  func testAStaleWatchesStopLeavesTheNewerWatchAttached() async throws {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/html")],
        body: Data("<html><body>page</body></html>".utf8))
    }

    defer { server.stop() }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let older = Heard()
    let newer = Heard()
    let session = InspectorTabSession(view: fixture.webView)
    let stale = try await start(fixture, older, session: session)
    let current = try await start(fixture, newer, session: session)

    await stale.stop()

    XCTAssertTrue(current.isActive, "the newer watch is still attached")
    XCTAssertEqual(session.attachedFeatures, [.network])

    try await evaluate("fetch('/after-stale')", in: fixture)

    let arrived = await until { newer.request("/after-stale") != nil }

    XCTAssertTrue(arrived, "the newer watch still reports")
    XCTAssertNil(older.request("/after-stale"), "the stale watch hears nothing")

    await current.stop()
  }
}
