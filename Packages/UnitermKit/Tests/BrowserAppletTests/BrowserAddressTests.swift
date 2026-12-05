import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import Preferences
import StatusKit
import Synchronization
import Theme
import WebKit
import XCTest

@testable import BrowserApplet

/// Stands in for a tab's navigation delegate and cancels every navigation, so a test reads the
/// address the browser asked WebKit to load without any request leaving the machine.
@MainActor
final class NavigationSpy: NSObject, WKNavigationDelegate {
  private(set) var urls: [URL] = []

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    if let url = navigationAction.request.url { urls.append(url) }

    decisionHandler(.cancel)
  }

  /// Returns once `count` navigations were decided, or fails after the harness's bound.
  func until(count: Int, file: StaticString = #filePath, line: UInt = #line) async {
    await BrowserHarness.eventually(
      "\(count) navigations were decided", file: file, line: line
    ) { urls.count >= count }
  }
}

/// A search engine a test can change between searches.
@MainActor
private final class EngineBox {
  var value = SearchEngine.duckDuckGo
}

/// The address bar's input: search, the offer of plain HTTP, and the handoff to other apps.
@MainActor
final class BrowserAddressTests: XCTestCase {
  private func offerHarness(
    services: BrowserServices = .testing(), handler: FixtureServer.Handler? = nil
  ) async throws -> BrowserHarness {
    try await BrowserHarness.make(
      services: services, handler: handler ?? { _ in .page(titled: "Offer") })
  }

  // MARK: Search

  /// Catches text that is not an address loading as one, a search that ignores the engine named at
  /// that moment, and a setting change that reaches only the pane that was open when it changed.
  /// Two panes share one closure, as the host's factory gives them. The expected addresses are
  /// written out by hand.
  func testASearchUsesTheEngineNamedAtThatMomentInEveryPane() async throws {
    let engine = EngineBox()
    let services = BrowserServices.testing(engine: { engine.value })
    let first = BrowserApplet(dataStore: .nonPersistent(), services: services)
    let second = BrowserApplet(dataStore: .nonPersistent(), services: services)
    defer {
      first.close()
      second.close()
    }

    let spyOne = NavigationSpy()
    let spyTwo = NavigationSpy()
    first.tab.webView.navigationDelegate = spyOne
    second.tab.webView.navigationDelegate = spyTwo

    first.submit(address: "swift concurrency")
    await spyOne.until(count: 1)

    engine.value = .kagi

    second.submit(address: "a&b")
    first.submit(address: "devbox")
    await spyTwo.until(count: 1)
    await spyOne.until(count: 2)

    XCTAssertEqual(
      spyOne.urls.map(\.absoluteString),
      ["https://duckduckgo.com/?q=swift%20concurrency", "https://kagi.com/search?q=devbox"])
    XCTAssertEqual(spyTwo.urls.map(\.absoluteString), ["https://kagi.com/search?q=a%26b"])
  }

  /// Catches an address that searches, and one that never reaches the engine. Addresses load as
  /// typed and a search leaves the address bar's mark clear.
  func testAddressesLoadAndSearchesDoNotMarkTheBar() async throws {
    let applet = BrowserApplet(dataStore: .nonPersistent(), services: .testing())
    defer { applet.close() }

    let spy = NavigationSpy()
    applet.tab.webView.navigationDelegate = spy

    applet.submit(address: "devbox:8080/x")
    applet.submit(address: "devbox/")
    applet.submit(address: "two words")
    await spy.until(count: 3)

    XCTAssertEqual(
      spy.urls.map(\.absoluteString),
      [
        "https://devbox:8080/x", "https://devbox/",
        "https://duckduckgo.com/?q=two%20words",
      ])
    XCTAssertFalse(applet.content.addressIsInvalid)
  }

  // MARK: Plain HTTP offer

  /// Catches an assumed-HTTPS load that cannot connect failing with no way forward, and one that
  /// downgrades by itself. A plain listener answers the TLS handshake with nothing, which is the
  /// server that does not speak TLS. The pane shows the offer and says the connection will be
  /// unencrypted. The server sees no request until the user chooses Load over HTTP, and then it
  /// sees one. The loopback fixture stands in for a remote host, so the load is built the way
  /// the address bar builds it for one, with the scheme assumed.
  func testAnAssumedHTTPSLoadThatCannotConnectOffersHTTPAndNothingDowngradesWithoutIt()
    async throws
  {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let secure = try XCTUnwrap(URL(string: "https://127.0.0.1:\(harness.server.port)/"))
    harness.tab.load(secure, assumed: AssumedLoad(url: secure, typed: harness.server.address()))

    await harness.host.until("the offer shows") {
      !harness.applet.content.errorPage.isHidden
    }

    XCTAssertEqual(
      harness.tab.errorPage, .offerHTTP(host: "127.0.0.1", typed: harness.server.address()))
    XCTAssertEqual(harness.applet.content.errorPage.actionButton.title, "Load over HTTP")
    XCTAssertFalse(harness.applet.content.errorPage.actionButton.isHidden)
    XCTAssertTrue(
      harness.applet.content.errorPage.detailLabel.stringValue.contains("unencrypted"))
    XCTAssertTrue(harness.server.requests.isEmpty, "the load downgraded by itself")
    XCTAssertTrue(harness.posts.isEmpty, "the status bar repeated what the pane says")
    XCTAssertEqual(harness.records.count, 1)
    XCTAssertEqual(harness.records.first?.level, .warning)

    harness.applet.loadOverHTTP()

    await harness.host.until("the page loads over HTTP") {
      harness.applet.title == "Offer" && !harness.applet.tab.isLoading
    }

    XCTAssertEqual(harness.count("GET", "/"), 1)
    XCTAssertNil(harness.tab.errorPage)
    XCTAssertTrue(harness.applet.content.errorPage.isHidden)
    XCTAssertEqual(harness.tab.webView.url?.scheme, "http")
  }

  /// Catches a closed port, the other connection failure the proposal names, failing without the
  /// offer.
  func testAClosedPortOffersHTTPToo() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let closed = try FixtureServer.closedPort()
    let secure = try XCTUnwrap(URL(string: "https://127.0.0.1:\(closed)/"))
    harness.tab.load(secure, assumed: AssumedLoad(url: secure, typed: "127.0.0.1:\(closed)"))

    await harness.host.until("the offer shows") { harness.tab.errorPage?.offersHTTP == true }
  }

  /// Catches a certificate failure that reaches the offer, which would let a user click past a
  /// server that failed to prove who it is. The TLS fixture presents a self-signed certificate.
  /// The browser installs no trust override, so the load fails. The pane shows the certificate
  /// error with no action, and Load over HTTP does nothing even when called.
  func testACertificateFailureShowsTheErrorAndNeverTheOffer() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let tls = try await FixtureServer.start(mode: .tls)
    defer { tls.stop() }

    harness.tab.load(tls.url("/"), assumed: AssumedLoad(url: tls.url("/"), typed: tls.address()))

    await harness.host.until("the certificate error shows") {
      !harness.applet.content.errorPage.isHidden
    }

    guard case .certificate(let host, let reason)? = harness.tab.errorPage else {
      return XCTFail(
        "expected a certificate error, got \(String(describing: harness.tab.errorPage))")
    }

    XCTAssertEqual(host, "127.0.0.1")
    XCTAssertFalse(reason.isEmpty)
    XCTAssertTrue(harness.applet.content.errorPage.actionButton.isHidden)
    XCTAssertTrue(harness.applet.content.errorPage.titleLabel.stringValue.contains("not trusted"))
    XCTAssertTrue(tls.requests.isEmpty, "a request went through a failed handshake")

    let before = harness.tab.errorPage

    harness.applet.loadOverHTTP()

    XCTAssertEqual(harness.tab.errorPage, before)
    XCTAssertFalse(harness.tab.webView.isLoading)
    XCTAssertTrue(harness.server.requests.isEmpty)
  }

  /// Catches an explicit `https://` getting the offer. The user typed the scheme, so the browser
  /// did not assume it, and a failure is a plain warning.
  func testAnExplicitHTTPSAddressNeverGetsTheOffer() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    harness.applet.submit(address: "https://127.0.0.1:\(harness.server.port)/")

    await harness.host.until("the failure is reported") { !harness.posts.isEmpty }

    XCTAssertNil(harness.tab.errorPage)
    XCTAssertTrue(harness.applet.content.errorPage.isHidden)
    XCTAssertEqual(harness.posts.first?.level, .warning)
    XCTAssertTrue(harness.posts.first?.text.contains("Could not load") ?? false)
    XCTAssertTrue(harness.server.requests.isEmpty)
  }

  /// Catches an offer for an address the user did not type. A failure at another server than the
  /// one the browser assumed, as after a redirect, is a plain warning.
  func testAFailureAtAnotherServerThanTheAssumedOneGetsNoOffer() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let assumed = try XCTUnwrap(URL(string: "https://127.0.0.1:\(harness.server.port)/"))
    let other = try XCTUnwrap(URL(string: "https://127.0.0.1:\(try FixtureServer.closedPort())/"))
    harness.tab.load(other, assumed: AssumedLoad(url: assumed, typed: "127.0.0.1"))

    await harness.host.until("the failure is reported") { !harness.posts.isEmpty }

    XCTAssertNil(harness.tab.errorPage)
  }

  /// Catches a host under HSTS getting the offer. The list holds `localhost`, so the same failure
  /// that offers HTTP for another host is a plain warning here. A second store without the host is
  /// the control, so the test fails when the list is ignored and not when `localhost` misbehaves.
  func testAHostUnderHSTSNeverGetsTheOffer() async throws {
    let covered = HSTSStore()
    covered.record(host: "localhost", header: "max-age=3600")

    let harness = try await offerHarness(services: .testing(hsts: covered))
    defer { harness.stop() }

    let secure = try XCTUnwrap(URL(string: "https://localhost:\(harness.server.port)/"))
    harness.tab.load(secure, assumed: AssumedLoad(url: secure, typed: "localhost"))

    await harness.host.until("the failure is reported") { !harness.posts.isEmpty }

    XCTAssertNil(harness.tab.errorPage)

    let control = try await offerHarness()
    defer { control.stop() }

    let again = try XCTUnwrap(URL(string: "https://localhost:\(control.server.port)/"))
    control.tab.load(again, assumed: AssumedLoad(url: again, typed: "localhost"))

    await control.host.until("the offer shows") { control.tab.errorPage?.offersHTTP == true }
  }

  /// Catches Reload on an error page doing nothing, or Reload that drops the assumed scheme so the
  /// retry could never offer again. The retry runs the same load and fails the same way.
  func testReloadOnTheErrorPageTriesTheSameLoadAgain() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let closed = try FixtureServer.closedPort()
    let secure = try XCTUnwrap(URL(string: "https://127.0.0.1:\(closed)/"))
    harness.tab.load(secure, assumed: AssumedLoad(url: secure, typed: "127.0.0.1:\(closed)"))
    await harness.host.until("the offer shows") { harness.tab.errorPage != nil }

    harness.applet.reload()

    XCTAssertNil(harness.tab.errorPage, "the retry did not begin")

    await harness.host.until("the offer shows again") { harness.tab.errorPage != nil }
  }

  // MARK: The address bar's mark

  /// Catches an invalid mark that is invisible, hidden from assistive technology, or stuck after
  /// an edit. The text turns red, the field's label says it is invalid, and any edit clears both.
  func testTheInvalidMarkIsVisibleAccessibleAndClearedOnEdit() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let field = harness.applet.content.addressField

    harness.applet.submit(address: "file:///etc/hosts")

    XCTAssertTrue(harness.applet.content.addressIsInvalid)
    XCTAssertEqual(field.accessibilityLabel(), "Address, invalid")
    XCTAssertEqual(field.accessibilityHelp(), "This address cannot be loaded.")
    XCTAssertEqual(field.textColor, ThemePalette.latte[.red].nsColor)

    field.stringValue = "file:///etc/host"
    harness.applet.content.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: field))

    XCTAssertFalse(harness.applet.content.addressIsInvalid)
    XCTAssertEqual(field.accessibilityLabel(), "Address")
    XCTAssertNil(field.accessibilityHelp())
    XCTAssertEqual(field.textColor, ThemePalette.latte[.text].nsColor)
  }

  // MARK: A failed typed load

  /// Types `address`, then waits until the load failed into a warning and the pane stopped loading.
  private func submitUnresolved(_ address: String, in harness: BrowserHarness) async {
    let before = harness.posts.count

    harness.applet.submit(address: address)

    await harness.host.until("the failed load warns") {
      harness.posts.count > before && !harness.tab.isLoading
    }
  }

  /// Catches a typed address that vanishes from the bar when its host does not resolve. `.invalid`
  /// never resolves, by RFC 6761. The bar holds the address the browser tried, as plain text, for
  /// a typed URL, a bare host that took the assumed scheme, and a tab that was showing a page. It
  /// cannot prove the same for a failure that builds an error page.
  func testAnUnresolvedHostLeavesTheFailingAddressInTheBar() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    let field = harness.applet.content.addressField

    await submitUnresolved("http://nosuchhost.invalid/", in: harness)

    XCTAssertEqual(field.stringValue, "http://nosuchhost.invalid/")
    XCTAssertFalse(harness.applet.content.addressIsInvalid)
    XCTAssertEqual(field.textColor, ThemePalette.latte[.text].nsColor)

    let bare = try await offerHarness()
    defer { bare.stop() }

    await submitUnresolved("nosuchhost.invalid", in: bare)

    XCTAssertEqual(bare.applet.content.addressField.stringValue, "https://nosuchhost.invalid/")
    XCTAssertFalse(bare.applet.content.addressIsInvalid)

    let paged = try await offerHarness()
    defer { paged.stop() }

    await paged.load("/", expecting: "Offer")

    let pageAddress = paged.server.url("/").absoluteString

    XCTAssertEqual(paged.applet.content.addressField.stringValue, pageAddress)

    await submitUnresolved("http://nosuchhost.invalid/", in: paged)

    XCTAssertEqual(paged.applet.content.addressField.stringValue, "http://nosuchhost.invalid/")
    XCTAssertFalse(paged.applet.content.addressIsInvalid)
  }

  /// Catches a failed address that leaves its tab, or sticks after the tab moves on. A switch away
  /// and back keeps it, Escape while editing returns to it, and the next load replaces it. Back
  /// is a load too, so it replaces the failed address with the page it reaches.
  func testTheFailedAddressBelongsToItsTabUntilTheNextLoad() async throws {
    let harness = try await offerHarness(handler: { _ in .page(titled: "Offer") })
    defer { harness.stop() }

    let field = harness.applet.content.addressField

    await harness.load("/first", expecting: "Offer")
    await harness.load("/second", expecting: "Offer")

    let pageAddress = harness.server.url("/second").absoluteString

    XCTAssertEqual(field.stringValue, pageAddress)

    await submitUnresolved("http://nosuchhost.invalid/", in: harness)

    harness.applet.openTab()

    XCTAssertEqual(field.stringValue, "")

    harness.applet.selectTab(at: 0)

    XCTAssertEqual(field.stringValue, "http://nosuchhost.invalid/")

    field.stringValue = "half typed"

    let escape = #selector(NSResponder.cancelOperation(_:))

    XCTAssertTrue(
      harness.applet.content.control(field, textView: NSTextView(), doCommandBy: escape))
    XCTAssertEqual(field.stringValue, "http://nosuchhost.invalid/")

    let first = harness.server.url("/first").absoluteString

    harness.applet.goBack()
    await harness.host.until("the earlier page shows") {
      !harness.tab.isLoading && harness.tab.currentURL?.absoluteString == first
    }

    XCTAssertEqual(field.stringValue, first)

    await submitUnresolved("http://nosuchhost.invalid/", in: harness)

    let next = harness.server.url("/next").absoluteString

    harness.applet.submit(address: next)
    await harness.host.until("the next page shows") {
      !harness.tab.isLoading && harness.tab.currentURL?.absoluteString == next
    }

    XCTAssertEqual(field.stringValue, next)
  }

  // MARK: Handoff to other apps

  /// Catches a typed `mailto:` that the browser answers itself, or that leaves the bar marked. The
  /// pane hands it to its window, asks nothing of its own, and leaves the bar clean.
  func testATypedMailtoGoesToTheWindowAndLeavesTheBarClean() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    harness.applet.submit(address: "mailto:a@example.com")

    await harness.host.until("the window is asked") {
      !harness.host.recording.openedLinks.isEmpty && !harness.tab.isAskingToOpenApp
    }

    XCTAssertEqual(
      harness.host.recording.openedLinks, [try XCTUnwrap(URL(string: "mailto:a@example.com"))])
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty)
    XCTAssertTrue(harness.posts.isEmpty)
    XCTAssertFalse(harness.applet.content.addressIsInvalid)
  }

  /// Catches a typed address for another app that the pane asks about itself. The window owns the
  /// question and the open, so the pane raises none and hands over the address as typed.
  func testATypedAddressForAnotherAppGoesToTheWindowWhichAsks() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    harness.applet.submit(address: "ssh://host.example")

    await harness.host.until("the window is asked") {
      !harness.host.recording.openedLinks.isEmpty && !harness.tab.isAskingToOpenApp
    }

    XCTAssertEqual(
      harness.host.recording.openedLinks, [try XCTUnwrap(URL(string: "ssh://host.example"))])
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty, "the pane asked as well")
  }

  /// Catches a typed address the window refuses that leaves the bar clean, loads, or leaves the page.
  /// The window posts the reason itself, the pane marks the bar, and the page stays.
  func testATypedAddressTheWindowRefusesMarksTheBarAndKeepsThePage() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    await harness.load("/", expecting: "Offer")

    let shown = harness.tab.webView.url

    harness.host.recording.linkOutcome = .refused
    harness.host.recording.forgetSent()
    harness.applet.submit(address: "nosuchapp://x")

    await harness.host.until("the bar is marked") {
      harness.applet.content.addressIsInvalid && !harness.tab.isAskingToOpenApp
    }

    XCTAssertEqual(
      harness.host.recording.openedLinks, [try XCTUnwrap(URL(string: "nosuchapp://x"))])
    XCTAssertTrue(harness.posts.isEmpty, "the window posts the reason, not the pane")
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty)
    XCTAssertEqual(harness.tab.webView.url, shown)
  }

  /// Catches a cancelled question that marks the bar as a refusal. A no is the user's own answer,
  /// so the bar stays as it was.
  func testATypedAddressTheUserCancelsLeavesTheBarClean() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    harness.host.recording.linkOutcome = .cancelled
    harness.applet.submit(address: "ssh://host.example")

    await harness.host.until("the window answers") {
      !harness.host.recording.openedLinks.isEmpty && !harness.tab.isAskingToOpenApp
    }

    XCTAssertFalse(harness.applet.content.addressIsInvalid)
    XCTAssertTrue(harness.posts.isEmpty)
  }

  private nonisolated static func linkPage() -> FixtureServer.Handler {
    { _ in
      .page(
        titled: "Links",
        body:
          "<a id=ssh href='ssh://host.example/x'>ssh</a><a id=mail href='mailto:a@example.com'>m</a>"
          + "<a id=none href='nosuchapp://x'>none</a>")
    }
  }

  /// A real left mouse-up through the web view's own handler, built from a `CGEvent` as the
  /// button tests build theirs. A real click on the screen cannot be made in a package test, so
  /// the handler is the nearest point the test can drive.
  private func mouseUp(in tab: BrowserTab) throws {
    let cgEvent = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: .zero,
        mouseButton: .left))

    try XCTUnwrap(tab.webView as? BrowserWebView).mouseUp(
      with: try XCTUnwrap(NSEvent(cgEvent: cgEvent)))
  }

  private func linkHarness(clock: ClockBox) async throws -> BrowserHarness {
    let harness = try await offerHarness(
      services: .testing(clock: { clock.now }), handler: Self.linkPage())

    await harness.load("/", expecting: "Links")
    harness.host.recording.forgetSent()

    return harness
  }

  /// Catches a followed link for another app that the pane opens or asks about itself, and one that
  /// moves the page. The click is a real mouse-up through the view's handler. The window gets the
  /// address once per click, the page stays where it was, and no load starts.
  func testAClickedLinkForAnotherAppGoesToTheWindowOncePerClick() async throws {
    let harness = try await linkHarness(clock: ClockBox())
    defer { harness.stop() }

    let shown = harness.tab.webView.url
    let ssh = try XCTUnwrap(URL(string: "ssh://host.example/x"))

    for count in 1...2 {
      try mouseUp(in: harness.tab)
      await harness.run("document.getElementById('ssh').click()")
      await harness.host.until("the window is asked") {
        harness.host.recording.openedLinks.count == count && !harness.tab.isAskingToOpenApp
      }
    }

    XCTAssertEqual(harness.host.recording.openedLinks, [ssh, ssh])
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty, "the pane asked as well")
    XCTAssertEqual(harness.tab.webView.url, shown)
    XCTAssertEqual(harness.applet.title, "Links")
  }

  /// Catches a clicked `mailto:` link that the pane holds back. It reaches the window like any
  /// other, and the window opens it without asking.
  func testAClickedMailtoLinkGoesToTheWindow() async throws {
    let harness = try await linkHarness(clock: ClockBox())
    defer { harness.stop() }

    try mouseUp(in: harness.tab)
    await harness.run("document.getElementById('mail').click()")
    await harness.host.until("the window is asked") {
      !harness.host.recording.openedLinks.isEmpty
    }

    XCTAssertEqual(
      harness.host.recording.openedLinks, [try XCTUnwrap(URL(string: "mailto:a@example.com"))])
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty)
    XCTAssertTrue(harness.posts.isEmpty)
  }

  /// Catches a page that opens an app with no click. WebKit reports a script's `a.click()` as a
  /// followed link, so only a real mouse-up makes one the user's. A scripted click on `mailto:`
  /// and on another app's scheme reaches no window and asks nothing. Repeating it stays refused
  /// with one warning each time, so a page cannot loop one.
  func testAScriptedClickNeverReachesTheWindow() async throws {
    let harness = try await linkHarness(clock: ClockBox())
    defer { harness.stop() }

    for _ in 0..<2 {
      for id in ["mail", "ssh"] {
        let before = harness.posts.count

        await harness.run("document.getElementById('\(id)').click()")
        await harness.host.until("the refusal posts") { harness.posts.count == before + 1 }
      }
    }

    XCTAssertEqual(harness.posts.count, 4)
    XCTAssertTrue(harness.posts.allSatisfy { $0.level == .warning })
    XCTAssertTrue(harness.posts.allSatisfy { $0.text.contains("Did not open") })
    XCTAssertTrue(harness.host.recording.openedLinks.isEmpty, "a script reached the window")
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty, "a script raised a question")
    XCTAssertFalse(harness.tab.isAskingToOpenApp)
  }

  /// Catches a click that can be spent twice. One mouse-up covers the first link decision. A
  /// script's click right after it is refused, and a second real click is needed to reach the
  /// window again.
  func testAClickIsSpentByTheFirstDecision() async throws {
    let harness = try await linkHarness(clock: ClockBox())
    defer { harness.stop() }

    try mouseUp(in: harness.tab)
    await harness.run("document.getElementById('ssh').click()")
    await harness.host.until("the window answers") {
      harness.host.recording.openedLinks.count == 1 && !harness.tab.isAskingToOpenApp
    }

    await harness.run("document.getElementById('ssh').click()")
    await harness.host.until("the second click is refused") { !harness.posts.isEmpty }

    XCTAssertEqual(harness.host.recording.openedLinks.count, 1)
    XCTAssertTrue(harness.posts.first?.text.contains("not one") ?? false)
  }

  /// Catches a click that stays good for a page to use later. A mouse-up older than the bound
  /// gives a script's click no help. The clock is the test's, so the bound is exact.
  func testAClickExpiresAfterTheBound() async throws {
    let clock = ClockBox()
    let harness = try await linkHarness(clock: clock)
    defer { harness.stop() }

    try mouseUp(in: harness.tab)
    clock.advance(by: LinkGesture.bound + 1)
    await harness.run("document.getElementById('ssh').click()")
    await harness.host.until("the stale click is refused") { !harness.posts.isEmpty }

    XCTAssertTrue(harness.host.recording.openedLinks.isEmpty)
  }

  /// Catches two hand-offs open in one tab, `mailto:` slipping past the guard, and a wait that
  /// blocks the pane. While the window settles one link, a real click on a second link gets a
  /// warning and never reaches the window, and a real click on `mailto:` is refused too. The first
  /// answers, and the tab keeps working: a script runs while it waits.
  func testATabHandsOffOneLinkAtATimeAndMailtoWaitsToo() async throws {
    let harness = try await linkHarness(clock: ClockBox())
    defer { harness.stop() }

    harness.host.recording.holdsLinks = true

    try mouseUp(in: harness.tab)
    await harness.run("document.getElementById('ssh').click()")
    await harness.host.until("the window is asked") {
      harness.host.recording.openedLinks.count == 1
    }

    for id in ["ssh", "mail"] {
      let before = harness.posts.count

      try mouseUp(in: harness.tab)
      await harness.run("document.getElementById('\(id)').click()")
      await harness.host.until("the \(id) link is refused") { harness.posts.count == before + 1 }

      XCTAssertTrue(harness.posts.last?.text.contains("already waiting") ?? false, id)
    }

    XCTAssertEqual(harness.host.recording.openedLinks.count, 1, "a second link reached the window")

    let alive = await harness.run("1 + 1") as? Int

    XCTAssertEqual(alive, 2, "the page stopped responding while the window waited")

    harness.host.recording.pendingLink?.resume(returning: .opened)
    await harness.host.until("the wait ends") { !harness.tab.isAskingToOpenApp }
  }

  /// Catches a background tab reaching the window or raising a question, even with a real click.
  /// The tab is named in the warning, and nothing is handed over, `mailto:` included.
  func testABackgroundTabNeverHandsOffOrAsksAboutAnApp() async throws {
    let harness = try await linkHarness(clock: ClockBox())
    defer { harness.stop() }

    let background = harness.tab

    harness.applet.openTab()
    harness.host.recording.forgetSent()

    for id in ["ssh", "mail"] {
      let before = harness.posts.count

      try mouseUp(in: background)
      _ = try? await background.webView.evaluateJavaScript(
        "document.getElementById('\(id)').click()")
      await harness.host.until("the \(id) refusal posts") { harness.posts.count == before + 1 }

      XCTAssertTrue(harness.posts.last?.text.contains("In the tab") ?? false, id)
    }

    XCTAssertTrue(harness.host.recording.confirmations.isEmpty)
    XCTAssertTrue(harness.host.recording.openedLinks.isEmpty)
  }

  // MARK: Error page lifetime

  /// Catches an earlier offer staying over the pane after a later navigation fails without
  /// building a page of its own. The page's script moves to an explicit `https://` address that
  /// cannot connect. That load earns no offer, since the user typed the scheme, so it gets a
  /// plain warning. The old offer must not stay up over it.
  func testAnOfferDoesNotOutliveALaterFailureThatBuildsNoPage() async throws {
    let harness = try await offerHarness()
    defer { harness.stop() }

    await harness.load("/", expecting: "Offer")

    let first = try XCTUnwrap(URL(string: "https://127.0.0.1:\(try FixtureServer.closedPort())/"))
    harness.tab.load(first, assumed: AssumedLoad(url: first, typed: "127.0.0.1"))
    await harness.host.until("the offer shows") { harness.tab.errorPage != nil }

    let second = try FixtureServer.closedPort()
    harness.host.recording.forgetSent()
    await harness.run("location.href = 'https://127.0.0.1:\(second)/'")
    await harness.host.until("the second failure is reported") { !harness.posts.isEmpty }

    XCTAssertNil(harness.tab.errorPage, "the old offer stayed over the pane")
    XCTAssertTrue(harness.applet.content.errorPage.isHidden)
  }

  // MARK: HSTS recording

  /// Stands in for the response WebKit hands the navigation delegate. WebKit builds its own and
  /// gives a test no way to make one, so this answers the three messages the delegate sends. The
  /// test casts it to the WebKit type, which is safe only because the delegate reads those three
  /// properties and nothing else.
  private final class FakeNavigationResponse: NSObject {
    @objc let response: URLResponse
    @objc let isForMainFrame = true
    @objc let canShowMIMEType = true

    init(_ response: URLResponse) {
      self.response = response
    }
  }

  /// Catches the delegate dropping the header. A main-frame HTTPS response with the header puts the
  /// host in the shared list, and the same header over plain HTTP puts nothing there. A self-signed
  /// server never reaches the delegate in a test, so the delegate method is called with a stand-in
  /// response of the test's making. No production code was opened for it.
  func testTheDelegateRecordsTheHeaderFromAMainFrameHTTPSResponse() async throws {
    let hsts = HSTSStore()
    let harness = try await offerHarness(services: .testing(hsts: hsts))
    defer { harness.stop() }

    func respond(from address: String) throws {
      let url = try XCTUnwrap(URL(string: address))
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: [
            "Strict-Transport-Security": "max-age=100000; includeSubDomains",
            "Content-Type": "text/html",
          ]))

      let fake = unsafeBitCast(FakeNavigationResponse(response), to: WKNavigationResponse.self)

      harness.tab.webView(harness.tab.webView, decidePolicyFor: fake) { _ in }
    }

    try respond(from: "http://plain.example/")
    XCTAssertEqual(hsts.count, 0, "a header over plain HTTP was recorded")

    try respond(from: "https://secure.example/page")

    XCTAssertTrue(hsts.contains(host: "secure.example"))
    XCTAssertTrue(hsts.contains(host: "www.secure.example"))
    XCTAssertFalse(hsts.contains(host: "plain.example"))
  }
}

/// A clock a test moves by hand.
private final class ClockBox: Sendable {
  private let value = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

  var now: Date { value.withLock { $0 } }

  func advance(by seconds: TimeInterval) {
    value.withLock { $0 = $0.addingTimeInterval(seconds) }
  }
}
