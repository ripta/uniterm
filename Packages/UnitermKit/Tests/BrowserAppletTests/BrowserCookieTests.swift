import AppletKit
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's cookie reads and writes against a real browser, through shared dispatch. Each
/// test uses a private website data store and a local server, with synthetic cookies, so no real
/// cookie is read or written. The rules for domains and fields are proved without a page in
/// `CookieRulesTests`.
@MainActor
final class BrowserCookieTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/login":
      return FixtureServer.Response(
        status: 200,
        headers: Pages.noStore + [
          ("Set-Cookie", "session=s3cret; Path=/; HttpOnly"),
          ("Set-Cookie", "plain=visible; Path=/"),
        ],
        body: Data("<title>Login</title><body>login</body>".utf8))

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let cookies: Set<AppletCommandPermission> = [.browserCookies]

  private func make() async throws -> BrowserHarness {
    try await BrowserHarness.make(hosting: .window, handler: Self.pages)
  }

  private func controller(_ harness: BrowserHarness, _ name: String = "connection 1")
    -> ControllerDriver
  {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: name))

    driver.powers = [.browserNavigation, .browserCookies]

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

  private func origin(_ harness: BrowserHarness, host: String = "127.0.0.1") -> String {
    "http://\(host):\(harness.server.port)"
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

  /// A cookie read, parsed from the driver's JSON.
  private func read(_ driver: ControllerDriver, origin: String, on tab: String) async throws
    -> [[String: Any]]
  {
    let started = driver.send(
      "get-cookies", ["origin": .string(origin)], on: tab, holding: cookies, kind: .driver)
    let handle = try handle(started, driver)

    guard case .text(let text) = try await driver.outcome(of: handle, on: tab, kind: .driver)
    else {
      XCTFail("get-cookies failed")
      return []
    }

    return try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]], text)
  }

  @discardableResult
  private func write(
    _ driver: ControllerDriver, _ arguments: [String: JSONValue], on tab: String
  ) async throws -> [String: Any] {
    let started = driver.send("set-cookie", arguments, on: tab, holding: cookies, kind: .driver)
    let handle = try handle(started, driver)

    guard case .text(let text) = try await driver.outcome(of: handle, on: tab, kind: .driver)
    else {
      XCTFail("set-cookie failed")
      return [:]
    }

    return try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
  }

  private func stored(_ harness: BrowserHarness) async -> [HTTPCookie] {
    await harness.applet.dataStore.httpCookieStore.allCookies()
  }

  // MARK: Read

  /// Catches a read that leaves out the cookies a page cannot see. A cookie the server marked
  /// HttpOnly is in the answer with its flag, and `document.cookie` in the same page shows only the
  /// other one. Pane capture and browser script are not held, so this also proves the handle and
  /// its event are the cookie power's own.
  func testAReadReturnsHttpOnlyCookiesAndNamesItsFinishedEvent() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/login", titled: "Login")
    let seen = try await owned.webView.evaluateJavaScript("document.cookie") as? String

    XCTAssertEqual(seen, "plain=visible", "the page itself cannot see an HttpOnly cookie")

    let list = try await read(driver, origin: origin(harness), on: tab)
    let byName = Dictionary(uniqueKeysWithValues: list.map { ($0["name"] as! String, $0) })

    XCTAssertEqual(Set(byName.keys), ["session", "plain"])
    XCTAssertEqual(byName["session"]?["value"] as? String, "s3cret")
    XCTAssertEqual(byName["session"]?["http-only"] as? Bool, true)
    XCTAssertEqual(byName["plain"]?["http-only"] as? Bool, false)
    XCTAssertEqual(byName["session"]?["host-only"] as? Bool, true)
    XCTAssertEqual(byName["session"]?["path"] as? String, "/")
    XCTAssertTrue(byName["session"]?["expires"] is NSNull, "a session cookie has a null expiry")

    let (event, _) = try await driver.waitFor("cookies-finished", on: tab, after: 0)

    XCTAssertEqual(event["command"], .string("get-cookies"))
    XCTAssertEqual(event["error"], .bool(false))

    guard case .number(let size)? = event["size"] else { return XCTFail("no size in \(event)") }

    XCTAssertGreaterThan(size, 0)
  }

  /// Catches a script-form read that cannot be parsed or a cookie value that escapes. The Janet
  /// text reads back as one form with string keys, and a value holding a quote and a backslash
  /// stays one string.
  func testAScriptReadsTheListAsOneFormWithItsValueIntact() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/a", titled: "A")

    try await write(
      driver,
      ["origin": .string(origin(harness)), "name": .string("q"), "value": .string("a\"b\\c")],
      on: tab)

    let started = driver.send(
      "get-cookies", ["origin": .string(origin(harness))], on: tab, holding: cookies,
      kind: .script)
    let outcome = try await driver.outcome(of: try handle(started, driver), on: tab)

    guard case .text(let text) = outcome else { return XCTFail("failed: \(outcome)") }

    XCTAssertTrue(text.contains(#""value" "a\"b\\c""#), text)
  }

  // MARK: Origins

  /// Catches a cookie call that reaches an origin no tab of the caller has loaded. A host the tabs
  /// never showed, another port of the same host, and an origin only another controller's tab or
  /// the user's own tab has loaded are each refused with a structured error, for a read and a
  /// write, and the store is left as it was.
  func testAnOriginNoTabOfTheCallerLoadedIsRefusedForReadsAndWrites() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let mine = controller(harness)
    let other = controller(harness, "connection 2")
    let (tab, _) = try await opened(mine, "/a", titled: "A")
    let (otherTab, otherOwned) = try other.open(
      address: origin(harness, host: "a.b.localhost") + "/b")

    await harness.host.until("the other controller's page loads") {
      otherOwned.pageTitle == "B" && !otherOwned.isLoading
    }

    harness.applet.submit(address: origin(harness, host: "user.localhost") + "/user")
    await harness.host.until("the user's page loads") { [applet = harness.applet] in
      applet.title == "USER" && !applet.tab.isLoading
    }

    let unloaded = [
      origin(harness, host: "localhost"), "http://127.0.0.1:\(harness.server.port &+ 1)",
      "https://127.0.0.1:\(harness.server.port)", origin(harness, host: "a.b.localhost"),
      origin(harness, host: "user.localhost"),
    ]

    for text in unloaded {
      let read = mine.send(
        "get-cookies", ["origin": .string(text)], on: tab, holding: cookies, kind: .driver)
      let write = mine.send(
        "set-cookie",
        ["origin": .string(text), "name": .string("leak"), "value": .string("1")], on: tab,
        holding: cookies, kind: .driver)

      for result in [read, write] {
        XCTAssertEqual(mine.error(result)?.code, .notOwned, text)
        XCTAssertTrue(mine.error(result)?.message.contains("has loaded") ?? false, text)
      }
    }

    let reverse = other.send(
      "get-cookies", ["origin": .string(origin(harness))], on: otherTab, holding: cookies,
      kind: .driver)

    XCTAssertEqual(other.error(reverse)?.code, .notOwned, "the first controller's origin")

    let names = await stored(harness).map(\.name)

    XCTAssertFalse(names.contains("leak"), "nothing was written: \(names)")

    for text in ["about:blank", "file:///tmp/x", "not a url", ""] {
      let result = mine.send(
        "get-cookies", ["origin": .string(text)], on: tab, holding: cookies, kind: .driver)

      XCTAssertEqual(mine.error(result)?.code, .badArgument, text)
    }
  }

  /// Catches a cookie command that works on a tab the caller did not open. The origin check reads
  /// the caller's own tabs, but the call also names one, and that one must be its own.
  func testACookieCallOnAnotherControllersTabIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let mine = controller(harness)
    let other = controller(harness, "connection 2")
    let (tab, _) = try await opened(mine, "/a", titled: "A")

    let result = other.send(
      "get-cookies", ["origin": .string(origin(harness))], on: tab, holding: cookies,
      kind: .driver)

    XCTAssertEqual(other.error(result)?.code, .notOwned)
  }

  // MARK: Write

  /// Catches a write that does not reach the store or reaches it with the wrong scope. A cookie with
  /// no domain is host-only, the next request of the tab carries it, an HttpOnly write is hidden from
  /// the page, and a write with an expiry in the past is refused, since the store keeps the cookie it
  /// holds and a silent no-op would read as a removal.
  func testAWriteMakesAHostOnlyCookieTheNextRequestCarriesAndAPastExpiryIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/a", titled: "A")

    let tomorrow = (Date().timeIntervalSince1970 + 86_400).rounded(.up)
    let written = try await write(
      driver,
      [
        "origin": .string(origin(harness)), "name": .string("theme"), "value": .string("dark"),
        "http-only": .bool(true), "same-site": .string("strict"), "expires": .number(tomorrow),
      ], on: tab)

    XCTAssertEqual(written["domain"] as? String, "127.0.0.1")
    XCTAssertEqual(written["host-only"] as? Bool, true)
    XCTAssertEqual(written["http-only"] as? Bool, true)
    XCTAssertEqual(written["same-site"] as? String, "strict")
    XCTAssertEqual(written["expires"] as? Double, tomorrow)

    _ = try await owned.webView.callAsyncJavaScript(
      "await fetch('/probe'); return 1", arguments: [:], in: nil, contentWorld: .page)

    let probe = harness.server.requests.last { $0.path == "/probe" }

    XCTAssertEqual(probe?.headers["cookie"], "theme=dark", "the page's own request carries it")

    let hidden = try await owned.webView.evaluateJavaScript("document.cookie") as? String

    XCTAssertEqual(hidden, "", "an HttpOnly write is hidden from the page")

    let past = driver.send(
      "set-cookie",
      [
        "origin": .string(origin(harness)), "name": .string("theme"), "value": .string("light"),
        "expires": .number(1),
      ], on: tab, holding: cookies, kind: .driver)

    XCTAssertEqual(driver.error(past)?.code, .badArgument, "a past expiry cannot remove a cookie")

    let after = try await read(driver, origin: origin(harness), on: tab)

    XCTAssertEqual(
      after.map { $0["value"] as? String }, ["dark"], "the refused write changed nothing")
  }

  /// Catches a write that carries a domain. A cookie with a domain reaches subdomains and siblings
  /// that no tab of the controller loaded, so a parent domain and the host's own are both refused
  /// with a structured error, and the store stays empty. A write with no domain makes a host-only
  /// cookie, which a sibling host does not see.
  func testAWriteWithADomainIsRefusedAndTheStoreStaysUntouched() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let host = origin(harness, host: "www.team.localhost")
    let (tab, owned) = try driver.open(address: host + "/a")

    await harness.host.until("the page loads") { owned.pageTitle == "A" && !owned.isLoading }

    for domain in ["team.localhost", "www.team.localhost", ".team.localhost", "localhost"] {
      let result = driver.send(
        "set-cookie",
        [
          "origin": .string(host), "name": .string("bad"), "value": .string("1"),
          "domain": .string(domain),
        ], on: tab, holding: cookies, kind: .driver)

      XCTAssertEqual(driver.error(result)?.code, .badArgument, domain)
      XCTAssertTrue(driver.error(result)?.message.contains("Leave domain out") ?? false, domain)
    }

    let empty = await stored(harness)

    XCTAssertTrue(empty.isEmpty, "a refused write leaves nothing in the store: \(empty)")

    let written = try await write(
      driver, ["origin": .string(host), "name": .string("own"), "value": .string("1")], on: tab)

    XCTAssertEqual(written["domain"] as? String, "www.team.localhost")
    XCTAssertEqual(written["host-only"] as? Bool, true)

    let seen = [await stored(harness).first!].filter {
      CookieRules.applies($0, to: CookieOrigin(text: origin(harness, host: "bank.team.localhost"))!)
    }

    XCTAssertTrue(seen.isEmpty, "a sibling does not see a host-only cookie")
  }

  // MARK: Handles

  /// Catches a cookie handle that another power can read. A result is read under the power that
  /// made it, so a controller holding only pane capture or browser script finds no result under a
  /// cookie handle, and the cookie holder reads it.
  func testACookieHandleIsReadOnlyUnderBrowserCookies() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/login", titled: "Login")
    let started = driver.send(
      "get-cookies", ["origin": .string(origin(harness))], on: tab, holding: cookies,
      kind: .driver)
    let handle = try handle(started, driver)

    _ = try await driver.outcome(of: handle, on: tab, kind: .driver)

    for held: Set<AppletCommandPermission> in [[.paneCapture], [.browserScript]] {
      let result = driver.send(
        "read-result", ["handle": .string(handle), "offset": .number(0)], on: tab, holding: held,
        kind: .driver)

      XCTAssertEqual(driver.error(result)?.code, .notFound, "\(held)")

      let discard = driver.send(
        "discard-result", ["handle": .string(handle)], on: tab, holding: held, kind: .driver)

      XCTAssertEqual(driver.error(discard)?.code, .notFound, "\(held)")
    }

    let discard = driver.send(
      "discard-result", ["handle": .string(handle)], on: tab, holding: cookies, kind: .driver)

    XCTAssertNil(driver.error(discard))
  }

  /// Catches a cookie call that does not count against the tab's handles. Sixteen unread results
  /// fill the tab, the next call is refused as busy, and discarding one makes room.
  func testCookieHandlesCountTowardTheTabsCap() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/a", titled: "A")
    var handles: [String] = []

    for _ in 0..<16 {
      handles.append(
        try handle(
          driver.send(
            "get-cookies", ["origin": .string(origin(harness))], on: tab, holding: cookies,
            kind: .driver), driver))
    }

    let full = driver.send(
      "get-cookies", ["origin": .string(origin(harness))], on: tab, holding: cookies,
      kind: .driver)

    XCTAssertEqual(driver.error(full)?.code, .busy)

    _ = driver.send(
      "discard-result", ["handle": .string(handles[0])], on: tab, holding: cookies, kind: .driver)

    XCTAssertNil(
      driver.error(
        driver.send(
          "get-cookies", ["origin": .string(origin(harness))], on: tab, holding: cookies,
          kind: .driver)))
  }

  // MARK: The shared store

  /// Pins a choice, not a bug. The store is the browser's own, so a cookie a controller writes stays
  /// after its run ends, as a cookie a page sets during the run does. The review text says so.
  func testACookieAControllerWroteStaysInTheStoreAfterItsRunEnds() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/a", titled: "A")

    try await write(
      driver, ["origin": .string(origin(harness)), "name": .string("kept"), "value": .string("1")],
      on: tab)

    harness.applet.grantDidEnd(driver.grant)

    let names = await stored(harness).map(\.name)

    XCTAssertEqual(names, ["kept"])
  }
}
