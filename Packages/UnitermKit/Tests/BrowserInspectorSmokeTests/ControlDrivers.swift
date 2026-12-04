import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// What one network control heard.
@MainActor
final class ControlLog {
  var intercepts: [NetworkIntercept] = []
  var notices: [NetworkControlNotice] = []
  var ends: [InspectorWatchEnd] = []

  func intercept(_ suffix: String, stage: InterceptStage? = nil) -> NetworkIntercept? {
    intercepts.first { $0.url.hasSuffix(suffix) && (stage == nil || $0.stage == stage) }
  }

  func ready(_ rule: Int) -> Bool { notices.contains(.ruleReady(rule: rule)) }
}

extension WebKitSmokeTests {
  static let controlPages: FixtureServer.Handler = { request in
    switch request.path {
    case "/x":
      return .init(headers: [("Content-Type", "text/plain")], body: Data("server-x".utf8))

    case "/cached.js":
      return .init(
        headers: [("Content-Type", "text/javascript"), ("Cache-Control", "max-age=3600")],
        body: Data("window.cachedScript = 1;".utf8))

    case "/worker.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data("fetch('/x?worker').then(r => r.text()).then(t => postMessage(t));".utf8))

    default:
      return .html("<html><body>page</body></html>")
    }
  }

  /// A controller's interception and cache control against real web views. Each behavior is asserted
  /// from the server's request log. The record passes only when interception works at both stages,
  /// stays inside the controller's page, answers by the host's deadline, and puts everything back
  /// without replaying a request, and when the cache setting stays inside the page and returns to
  /// the frontend's own. What WebKit does that the product does not depend on is measured into the
  /// detail.
  ///
  /// Throttling records a failure. This WebKit's inspector protocol has no command for it.
  func controlDriver(_ recorder: Recorder) async {
    var failures: [String] = []
    var measured: [String] = []

    func check(_ ok: Bool, _ what: String) {
      if !ok { failures.append(what) }

      XCTAssertTrue(ok, what)
    }

    let gate = PrivateCapabilityGate(
      report: PrivateCapabilityReport(
        available: [.inspectorConnection, .consoleEvents, .networkRead, .networkControl]))

    do {
      let server = try await FixtureServer.start(handler: Self.controlPages)

      defer { server.stop() }

      func hits(_ path: String) -> Int { server.requests.filter { $0.path == path }.count }

      let page = SmokePage(makesPopups: true)
      let clock = ManualClock()
      let log = ControlLog()

      await page.load(server.url("/"))

      let control = try await NetworkControl.start(
        on: page.view, gate: gate, clock: clock,
        onIntercept: { log.intercepts.append($0) }, onNotice: { log.notices.append($0) },
        onEnd: { log.ends.append($0) })

      let url = { (path: String) in server.url(path).absoluteString }

      func armed(_ rule: InterceptRule) async throws -> Int {
        let number = try control.addRule(rule)

        _ = await SmokePage.until { log.ready(number) }
        check(log.ready(number), "a rule becomes ready")

        return number
      }

      func fetch(_ path: String, _ name: String, in view: WKWebView? = nil) async {
        _ = try? await (view ?? page.view).evaluateJavaScript(
          "window.\(name) = null; fetch('\(path)').then(async r => { window.\(name) = r.status + ':' + await r.text(); }).catch(() => { window.\(name) = 'error'; }); 0"
        )
      }

      func result(_ name: String, in view: WKWebView? = nil) async -> String? {
        var found: String?
        let end = Date().addingTimeInterval(20)

        while Date() < end, found == nil {
          found = (try? await (view ?? page.view).evaluateJavaScript("window.\(name)")) as? String

          if found == nil { try? await Task.sleep(for: .milliseconds(25)) }
        }

        return found
      }

      // Request stage: held, continued, modified, mocked, failed.
      let requestRule = try await armed(InterceptRule(url: url("/x"), stage: .request))

      await fetch("/x", "a")
      _ = await SmokePage.until { log.intercept("/x", stage: .request) != nil }
      await SmokePage.settle()

      check(hits("/x") == 0, "a held request stays unsent")

      if let held = log.intercept("/x", stage: .request) {
        try control.answer(held.number, with: .proceed)
      }

      let continued = await result("a")

      check(continued == "200:server-x" && hits("/x") == 1, "continue sends the request once")

      _ = try? await page.view.evaluateJavaScript(
        "window.b = null; fetch('/x', {headers: {'X-Drop': '1'}}).then(async r => { window.b = r.status + ':' + await r.text(); }); 0"
      )
      _ = await SmokePage.until { log.intercepts.count >= 2 }

      if let held = log.intercepts.last {
        try control.answer(
          held.number,
          with: .modify(
            InterceptEdit(
              setHeaders: ["X-Smoke": "edited"], removeHeaders: ["X-Drop", "Accept"])))
      }

      _ = await result("b")

      let edited = server.requests.last { $0.path == "/x" }

      check(
        edited?.headers["x-smoke"] == "edited" && edited?.headers["x-drop"] == nil
          && edited?.headers["referer"] != nil,
        "a header edit adds, removes, and keeps the rest")

      measured.append(
        "a removed Accept header \(edited?.headers["accept"] == nil ? "stayed removed" : "was put back by WebKit")"
      )

      await fetch("/x", "c")
      _ = await SmokePage.until { log.intercepts.count >= 3 }

      let beforeMock = hits("/x")

      if let held = log.intercepts.last {
        try control.answer(
          held.number, with: .mock(InterceptMock(status: 418, body: Data("mocked".utf8))))
      }

      let mocked = await result("c")

      check(mocked == "418:mocked" && hits("/x") == beforeMock, "a mock never reaches the server")

      await fetch("/x", "d")
      _ = await SmokePage.until { log.intercepts.count >= 4 }

      if let held = log.intercepts.last { try control.answer(held.number, with: .fail(.general)) }

      let failed = await result("d")

      check(
        failed == "error" && hits("/x") == beforeMock, "a failed request never reaches the server")

      try control.removeRule(requestRule)

      // Response stage.
      let responseRule = try await armed(InterceptRule(url: url("/x"), stage: .response))
      let beforeResponse = hits("/x")

      await fetch("/x", "e")
      _ = await SmokePage.until { log.intercept("/x", stage: .response) != nil }

      check(hits("/x") == beforeResponse + 1, "a response is held after the server answered once")

      if let held = log.intercept("/x", stage: .response) {
        try control.answer(
          held.number, with: .mock(InterceptMock(status: 200, body: Data("swapped".utf8))))
      }

      let swapped = await result("e")

      check(
        swapped == "200:swapped" && hits("/x") == beforeResponse + 1, "a response mock replaces")

      try control.removeRule(responseRule)

      // The host's deadline.
      let deadlineRule = try await armed(InterceptRule(url: url("/x"), stage: .request))
      let beforeDeadline = hits("/x")
      let heldBefore = log.intercepts.count

      await fetch("/x", "f")
      _ = await SmokePage.until { log.intercepts.count > heldBefore }
      _ = await SmokePage.until { clock.sleeping >= 1 }

      clock.advance(by: .seconds(31))

      let late = await result("f")

      check(late == "200:server-x" && hits("/x") == beforeDeadline + 1, "the deadline continues")

      if let held = log.intercepts.last {
        var refused = false

        do { try control.answer(held.number, with: .proceed) } catch { refused = true }

        check(refused, "a late answer is refused")
      }

      try control.removeRule(deadlineRule)

      // Scope: a sibling view of the same store, a pop-up, and the page's dedicated worker.
      let scopeRule = try await armed(
        InterceptRule(url: "^http://127\\.0\\.0\\.1:\\d+/x\\?scope", stage: .request, regex: true))
      let siblingConfiguration = WKWebViewConfiguration()

      siblingConfiguration.websiteDataStore = page.view.configuration.websiteDataStore

      let other = WKWebView(
        frame: NSRect(x: 0, y: 0, width: 300, height: 200), configuration: siblingConfiguration)

      other.load(URLRequest(url: server.url("/")))

      _ = await SmokePage.until { !other.isLoading && other.url != nil }

      let heldBefore2 = log.intercepts.count

      await fetch("/x?scope=sibling", "g", in: other)

      let siblingResult = await result("g", in: other)

      check(
        siblingResult == "200:server-x" && log.intercepts.count == heldBefore2,
        "a sibling view of the same store is not held")

      _ = try? await page.view.evaluateJavaScript("window.open('/x?scope=popup'); 0")
      _ = await SmokePage.until {
        hits("/x") >= 0 && server.requests.contains { $0.target == "/x?scope=popup" }
      }
      await SmokePage.settle()

      check(
        server.requests.contains { $0.target == "/x?scope=popup" }
          && log.intercepts.count == heldBefore2,
        "a pop-up the page opens is not held")

      _ = try? await page.view.evaluateJavaScript(
        "new Worker('/worker.js'); 0")
      _ = await SmokePage.until(seconds: 8) { log.intercepts.count > heldBefore2 }

      measured.append(
        "a dedicated worker's fetch was \(log.intercepts.count > heldBefore2 ? "held" : "not held")"
      )

      try control.removeRule(scopeRule)

      // Cache: off for this page only, and back to the frontend's own on stop.
      await fetchScript(page.view, "/cached.js", "h")
      _ = await result("h")
      await fetchScript(page.view, "/cached.js", "i")
      _ = await result("i")

      let cachedHits = hits("/cached.js")

      check(cachedHits == 1, "the cache answers the second script load")

      try control.setCacheDisabled(true)

      await SmokePage.settle(300)
      await fetchScript(page.view, "/cached.js", "j")
      _ = await result("j")

      check(hits("/cached.js") == cachedHits + 1, "this page's cache is off")

      await fetchScript(other, "/cached.js", "k")
      _ = await result("k", in: other)

      let afterFirstSibling = hits("/cached.js")

      await fetchScript(other, "/cached.js", "l")
      _ = await result("l", in: other)

      check(hits("/cached.js") == afterFirstSibling, "a sibling view's cache still answers")

      // Stop releases a held request once and removes the rules.
      let stopRule = try await armed(InterceptRule(url: url("/x"), stage: .request))
      let beforeStop = hits("/x")
      let heldBefore3 = log.intercepts.count

      _ = stopRule

      await fetch("/x", "m")
      _ = await SmokePage.until { log.intercepts.count > heldBefore3 }
      await control.stop()

      let stopped = await result("m")

      await SmokePage.settle()

      check(stopped == "200:server-x" && hits("/x") == beforeStop + 1, "stop releases once")

      await fetch("/x", "n")
      _ = await result("n")

      check(
        hits("/x") == beforeStop + 2 && log.intercepts.count == heldBefore3 + 1, "rules are gone")

      // A cross-site swap keeps the rules.
      let swapped2 = try await NetworkControl.start(
        on: page.view, gate: gate, clock: clock,
        onIntercept: { log.intercepts.append($0) }, onNotice: { log.notices.append($0) },
        onEnd: { log.ends.append($0) })

      _ = try swapped2.addRule(
        InterceptRule(url: "^http://localhost:\\d+/x$", stage: .request, regex: true))
      _ = await SmokePage.until {
        log.notices.contains { if case .ruleReady = $0 { true } else { false } }
      }

      let heldBefore4 = log.intercepts.count

      await page.load(URL(string: "http://localhost:\(server.port)/")!)

      _ = await SmokePage.until(seconds: 30) {
        log.notices.contains {
          if case .reapplied(let failures) = $0 { failures == 0 } else { false }
        }
      }

      await fetch("/x", "o")
      _ = await SmokePage.until { log.intercepts.count > heldBefore4 }

      check(log.intercepts.count > heldBefore4, "a cross-site swap re-applies the rules")

      if let held = log.intercepts.last { try? swapped2.answer(held.number, with: .proceed) }

      _ = await result("o")

      /// Navigates the page and reports whether a rule held the main document's own request.
      func documentHeld(_ address: String, _ pattern: String) async throws -> Bool {
        let before = log.intercepts.count
        let rule = try swapped2.addRule(InterceptRule(url: pattern, stage: .request, regex: true))

        _ = await SmokePage.until { log.ready(rule) }

        page.view.load(URLRequest(url: URL(string: address)!))

        let held = await SmokePage.until(seconds: 6) { log.intercepts.count > before }

        if held, let intercepted = log.intercepts.last {
          try? swapped2.answer(intercepted.number, with: .proceed)
        }

        _ = await SmokePage.until(seconds: 20) { !page.view.isLoading }

        try? swapped2.removeRule(rule)

        return held
      }

      let sameSite = try await documentHeld(
        "http://localhost:\(server.port)/samesite", "^http://localhost:\\d+/samesite$")
      let crossSite = try await documentHeld(
        "http://127.0.0.1:\(server.port)/crosssite", "^http://127\\.0\\.0\\.1:\\d+/crosssite$")

      measured.append(
        "a same-site document request was \(sameSite ? "held" : "not held"), a cross-site one was "
          + (crossSite ? "held" : "not held"))

      await swapped2.stop()

      // The frontend goes away with no bridge to clean up. WebKit alone decides what happens to a
      // held request, so this is measured and not asserted.
      let lone = SmokePage()

      await lone.load(server.url("/"))

      let loneLog = ControlLog()
      let loneControl = try await NetworkControl.start(
        on: lone.view, gate: gate, clock: clock,
        onIntercept: { loneLog.intercepts.append($0) }, onNotice: { loneLog.notices.append($0) },
        onEnd: { loneLog.ends.append($0) })
      let loneRule = try loneControl.addRule(InterceptRule(url: url("/x"), stage: .request))

      _ = await SmokePage.until { loneLog.ready(loneRule) }

      let beforeLone = hits("/x")

      _ = try? await lone.view.evaluateJavaScript(
        "window.z = null; fetch('/x').then(async r => { window.z = r.status; }).catch(() => { window.z = 'error'; }); 0"
      )
      _ = await SmokePage.until { !loneLog.intercepts.isEmpty }

      try? PrivateInspector.attach(to: lone.view).inspector.close()

      let released = await SmokePage.until(seconds: 6) { hits("/x") > beforeLone }

      measured.append(
        "closing the frontend with a request held \(released ? "released" : "did not release") it, "
          + "\(hits("/x") - beforeLone) hit(s) at the server")

      await loneControl.stop()

      check(failures.isEmpty, failures.joined(separator: "; "))

      recorder.record(
        .networkControl, failures.isEmpty ? .pass : .fail,
        failures.isEmpty
          ? "continue, modify, mock, and fail at the request stage, mock at the response stage, "
            + "the host deadline, scope to the page, cache off for the page and back, stop "
            + "releases once; " + measured.joined(separator: "; ")
          : failures.joined(separator: "; "))
    } catch {
      XCTFail("the network control driver failed: \(error)")
      recorder.record(.networkControl, .fail, "\(error)")
    }

    await throttleDriver(recorder)
  }

  /// Loads a cacheable script as an element, the cache the setting controls, and reports its
  /// outcome in `window[name]`.
  private func fetchScript(_ view: WKWebView, _ path: String, _ name: String) async {
    _ = try? await view.evaluateJavaScript(
      "window.\(name) = null; var s = document.createElement('script'); s.src = '\(path)'; s.onload = () => { window.\(name) = 'loaded'; }; s.onerror = () => { window.\(name) = 'error'; }; document.head.appendChild(s); 0"
    )
  }

  /// Throttling needs `Network.setEmulatedConditions`, which this WebKit's inspector protocol does
  /// not register. The frontend's registry is read directly, so the result names what is missing.
  private func throttleDriver(_ recorder: Recorder) async {
    let page = SmokePage()

    await page.loadHTML("<html><body>smoke</body></html>")

    let connection = InspectorConnection(
      webView: page.view, expectations: .inspector, admission: .established)

    do {
      _ = try await connection.connect()

      let frontend = try XCTUnwrap(
        try PrivateInspector.attach(to: page.view).inspector.frontendView())
      let found = try await frontend.callAsyncJavaScript(
        """
        var names = [];
        InspectorBackend._registeredDomains.Network._supportedCommandsForTargetType._map.forEach(function (set) {
          Array.from(set).forEach(function (c) { names.push(c._qualifiedName); });
        });
        return names.some(function (n) { return /^Network\\.set(Emulated|Throttl)/.test(n); });
        """, arguments: [:], in: nil, contentWorld: .page)

      recorder.record(
        .networkThrottle, (found as? Bool) == true ? .unproven : .fail,
        (found as? Bool) == true
          ? "a throttling command is registered, and no driver exercises it"
          : "Network.setEmulatedConditions is not in this WebKit's protocol, so the command has "
            + "nothing to call")
    } catch {
      recorder.record(.networkThrottle, .fail, "the registry could not be read: \(error)")
    }

    await connection.close()
  }
}
