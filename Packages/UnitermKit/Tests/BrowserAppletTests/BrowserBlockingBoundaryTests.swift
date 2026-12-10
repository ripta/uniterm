import AppKit
import BrowserTestSupport
import WebKit
import XCTest

/// Why the rule lists change when the main-frame response is allowed, and not earlier.
///
/// A rule list on a live controller applies to every request the web view makes from then on, the
/// outgoing page's included. Two attach points are driven against bare web views and a local
/// server. Attaching at the navigation-action decision also blocks the document's own request, but
/// a response that is then canceled leaves the retained page blocked. Attaching just before the
/// main-frame response is allowed leaves the retained page alone, and the first subresource of the
/// new document is already blocked. The document's own request has been sent by then, so a rule
/// that matches it never stops it. The browser takes the second point and accepts that limit.
///
/// These tests prove WebKit's behavior. The tab's own wiring, which holds the bookkeeping for
/// failed loads, restores, and sub-frames, is proved against the real tab in `BrowserBlockingTests`.
@MainActor
final class BrowserBlockingBoundaryTests: XCTestCase {
  private nonisolated static let rulesJSON = """
    [{"trigger": {"url-filter": "/blocked/"}, "action": {"type": "block"}}]
    """

  private nonisolated static let handler: FixtureServer.Handler = { request in
    let parts = request.path.split(separator: "/").map(String.init)

    switch parts.first {
    case "doc":
      let tag = parts.dropFirst().first ?? "x"

      return FixtureServer.Response.page(
        titled: "doc-\(tag)",
        body: "<img src=/blocked/early-\(tag)><img src=/ok/early-\(tag)>"
      ).uncached()

    case "blocked", "ok":
      return FixtureServer.Response(
        status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
        body: Data(repeating: 0, count: 8))

    default:
      return FixtureServer.Response.page(titled: "other").uncached()
    }
  }

  private struct Fixture {
    let server: FixtureServer
    let probe: BoundaryProbe
    let view: WKWebView
  }

  private func fixture(_ attach: BoundaryProbe.Attach) async throws -> Fixture {
    let server = try await FixtureServer.start(handler: Self.handler)
    let probe = try await BoundaryProbe(attach: attach, rules: Self.rulesJSON)
    let view = probe.makeView()

    addTeardownBlock { @MainActor in server.stop() }

    return Fixture(server: server, probe: probe, view: view)
  }

  private func load(_ fixture: Fixture, _ path: String, title: String) async {
    fixture.view.load(URLRequest(url: fixture.server.url(path)))

    await BrowserHarness.eventually("the page titled \(title) shows") {
      fixture.view.title == title && !fixture.view.isLoading
    }
  }

  private func requests(_ fixture: Fixture, _ path: String) -> Int {
    fixture.server.requests.filter { $0.path == path }.count
  }

  private func lateFetch(_ view: WKWebView, _ path: String) async -> String {
    let script = """
      try { await fetch('\(path)'); return 'reached'; } catch (error) { return 'blocked'; }
      """

    let result = try? await view.callAsyncJavaScript(
      script, arguments: [:], in: nil, contentWorld: .page)

    return result as? String ?? "failed"
  }

  func testNewDocumentSubresourceIsBlockedWhenBlockingIsOn() async throws {
    let fixture = try await fixture(.response)

    fixture.probe.blocking = true

    await load(fixture, "/doc/a", title: "doc-a")

    XCTAssertEqual(requests(fixture, "/doc/a"), 1, "the top-level request is outside the boundary")
    XCTAssertEqual(requests(fixture, "/blocked/early-a"), 0)
    XCTAssertEqual(requests(fixture, "/ok/early-a"), 1)
  }

  func testCanceledResponseLeavesTheRetainedPageUnderItsPolicy() async throws {
    let fixture = try await fixture(.response)

    await load(fixture, "/doc/a", title: "doc-a")

    fixture.probe.blocking = true
    fixture.probe.responseChoice = .cancel

    fixture.view.load(URLRequest(url: fixture.server.url("/doc/b")))

    await BrowserHarness.eventually("the response was decided") { fixture.probe.responses == 2 }

    let reached = await lateFetch(fixture.view, "/blocked/late-3")

    XCTAssertEqual(reached, "reached")
    XCTAssertEqual(fixture.view.title, "doc-a")
  }

  /// Pins the limit the browser accepts: a rule that matches the document's own address does not
  /// stop that request, since the lists change only once its response is in.
  func testResponseTimeAttachNeverStopsTheDocumentsOwnRequest() async throws {
    let fixture = try await fixture(.response)

    fixture.probe.blocking = true

    fixture.view.load(URLRequest(url: fixture.server.url("/blocked/page")))

    await BrowserHarness.eventually("the server sees the request") {
      self.requests(fixture, "/blocked/page") == 1
    }

    XCTAssertEqual(fixture.probe.failures, 0)
  }

  func testActionTimeAttachBlocksTheTopLevelRequestToo() async throws {
    let fixture = try await fixture(.action)

    fixture.probe.blocking = true

    fixture.view.load(URLRequest(url: fixture.server.url("/blocked/page")))

    await BrowserHarness.eventually("the load fails") { fixture.probe.failures == 1 }

    XCTAssertEqual(requests(fixture, "/blocked/page"), 0)
  }

  func testActionTimeAttachLeavesTheRetainedPageBlockedAfterACanceledResponse() async throws {
    let fixture = try await fixture(.action)

    await load(fixture, "/doc/a", title: "doc-a")

    fixture.probe.blocking = true
    fixture.probe.responseChoice = .cancel

    fixture.view.load(URLRequest(url: fixture.server.url("/doc/b")))

    await BrowserHarness.eventually("the response was decided") { fixture.probe.responses == 2 }

    let reached = await lateFetch(fixture.view, "/blocked/late-9")

    XCTAssertEqual(
      reached, "blocked", "the first candidate leaks its policy into the retained page")
  }
}

extension FixtureServer.Response {
  fileprivate func uncached() -> FixtureServer.Response {
    var copy = self

    copy.headers.append(("Cache-Control", "no-store"))

    return copy
  }
}

/// A navigation delegate that applies a rule list at one of two points. It exists for the contrast
/// between the points, so it carries the least bookkeeping that shows it. The tab's own wiring is
/// proved against the real tab in `BrowserBlockingTests`.
@MainActor
private final class BoundaryProbe: NSObject, WKNavigationDelegate {
  enum Attach {
    case action
    case response
  }

  let attach: Attach
  let list: WKContentRuleList

  var blocking = false
  var responseChoice = WKNavigationResponsePolicy.allow

  private var pending: Bool?

  private(set) var failures = 0
  private(set) var responses = 0

  init(attach: Attach, rules: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-boundary-\(UUID().uuidString)", directoryHint: .isDirectory)

    guard let store = WKContentRuleListStore(url: folder) else {
      throw CocoaError(.fileWriteUnknown)
    }

    self.attach = attach
    self.list =
      try await store.compileContentRuleList(
        forIdentifier: "boundary", encodedContentRuleList: rules)
      ?? { throw CocoaError(.fileReadCorruptFile) }()

    super.init()
  }

  func makeView() -> WKWebView {
    let configuration = WKWebViewConfiguration()

    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController = WKUserContentController()

    let view = WKWebView(frame: .zero, configuration: configuration)

    view.navigationDelegate = self

    return view
  }

  private func set(_ on: Bool, in view: WKWebView) {
    let controller = view.configuration.userContentController

    controller.removeAllContentRuleLists()

    if on { controller.add(list) }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    pending = blocking

    if attach == .action { set(blocking, in: webView) }

    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
  ) {
    responses += 1

    if responseChoice == .allow, attach == .response, let pending { set(pending, in: webView) }

    decisionHandler(responseChoice)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    failures += 1
  }
}
