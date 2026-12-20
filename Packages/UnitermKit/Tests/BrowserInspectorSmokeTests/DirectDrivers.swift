import AppKit
import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// One web view with a navigation delegate and a pop-up counter, for the direct drivers.
@MainActor
final class SmokePage: NSObject, WKNavigationDelegate, WKUIDelegate {
  let view: WKWebView

  /// How many times the page asked for a new window, and the views built for them.
  private(set) var windowRequests = 0
  private(set) var popups: [SmokePage] = []

  /// The frame of each subframe navigation the page made, for a call that names a frame.
  private(set) var subframes: [WKFrameInfo] = []

  private let makesPopups: Bool
  private var finished: [CheckedContinuation<Void, Never>] = []

  init(
    processPool: NSObject? = nil, makesPopups: Bool = false,
    opensWindowsAutomatically: Bool = false,
    dataStore: WKWebsiteDataStore? = nil
  ) {
    let configuration = WKWebViewConfiguration()

    configuration.websiteDataStore = dataStore ?? .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = opensWindowsAutomatically

    if let processPool { configuration.setValue(processPool, forKey: "processPool") }

    self.makesPopups = makesPopups
    view = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)

    super.init()

    view.navigationDelegate = self
    view.uiDelegate = self
  }

  private init(adopting configuration: WKWebViewConfiguration) {
    makesPopups = false
    view = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)

    super.init()

    view.navigationDelegate = self
  }

  func load(_ url: URL) async {
    await withCheckedContinuation { continuation in
      finished.append(continuation)
      view.load(URLRequest(url: url))
    }
  }

  func loadHTML(_ html: String, base: String = "https://example.com/") async {
    await withCheckedContinuation { continuation in
      finished.append(continuation)
      view.loadHTMLString(html, baseURL: URL(string: base))
    }
  }

  func js(_ source: String) async -> Any? {
    try? await view.evaluateJavaScript(source)
  }

  func timeZone() async -> String? {
    await js("Intl.DateTimeFormat().resolvedOptions().timeZone") as? String
  }

  func scale() async -> Double? {
    (await js("window.devicePixelRatio") as? NSNumber)?.doubleValue
  }

  nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    MainActor.assumeIsolated {
      let waiting = finished

      finished = []

      for continuation in waiting { continuation.resume() }
    }
  }

  nonisolated func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    MainActor.assumeIsolated {
      if let target = navigationAction.targetFrame, !target.isMainFrame { subframes.append(target) }

      decisionHandler(.allow)
    }
  }

  nonisolated func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    MainActor.assumeIsolated {
      windowRequests += 1

      guard makesPopups else { return nil }

      let popup = SmokePage(adopting: configuration)

      popups.append(popup)

      return popup.view
    }
  }

  /// Returns once `condition` holds or `seconds` pass. It reports whether the condition held.
  static func until(seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  static func settle(_ milliseconds: Int = 400) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
  }
}

extension WebKitSmokeTests {
  /// The gate a driver uses. It lists only the capability under test, as the probe would once the
  /// record passes it, so the driver reaches the call the app will make.
  private func gate(_ capability: PrivateCapability) -> PrivateCapabilityGate {
    PrivateCapabilityGate(report: PrivateCapabilityReport(available: [capability]))
  }

  private static let loadPages: FixtureServer.Handler = { request in
    switch request.path {
    case "/":
      return .html(
        """
        <html><body><img src="/pic.svg"><script src="/s.js"></script>
        <script>fetch('/data.json').then(function (r) { return r.text(); });</script>
        </body></html>
        """)

    case "/b":
      return .html("<html><body><script src=\"/b-only.js\"></script></body></html>")

    case "/outer":
      return .html("<html><body><iframe src=\"/inner\"></iframe></body></html>")

    case "/inner":
      return .html("<html><body>inner</body></html>")

    case "/late":
      return .html(
        "<html><body><script src=\"/late.js\"></script><script>fetch('/late.json')</script>"
          + "</body></html>")

    case "/pic.svg":
      return .init(
        headers: [("Content-Type", "image/svg+xml")],
        body: Data("<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'/>".utf8))

    case "/data.json":
      return .init(headers: [("Content-Type", "application/json")], body: Data("{\"a\":1}".utf8))

    case "/late.json":
      return .init(headers: [("Content-Type", "application/json")], body: Data("{}".utf8))

    default:
      return .init(
        headers: [("Content-Type", "application/javascript")], body: Data("var x = 1;".utf8))
    }
  }

  // MARK: Resource loads

  /// Each load of an observed view is reported once with its response metadata and no body. Another
  /// view reports nothing into it. After the observation stops, nothing more arrives.
  func resourceLoadsDriver(_ recorder: Recorder) async {
    do {
      let server = try await FixtureServer.start(handler: Self.loadPages)

      defer { server.stop() }

      let watched = SmokePage()
      let other = SmokePage()
      var seen: [ResourceLoad] = []
      var otherSeen: [ResourceLoad] = []

      let observation = try DirectWebKit.observeResourceLoads(
        on: watched.view, gate: gate(.resourceLoads)
      ) { seen.append($0) }
      let otherObservation = try DirectWebKit.observeResourceLoads(
        on: other.view, gate: gate(.resourceLoads)
      ) { otherSeen.append($0) }

      await watched.load(server.url("/"))
      await other.load(server.url("/b"))

      func paths(_ loads: [ResourceLoad]) -> [String] {
        loads.compactMap { URL(string: $0.url)?.path }.sorted()
      }

      let expected = ["/", "/data.json", "/pic.svg", "/s.js"]
      let arrived = await SmokePage.until { paths(seen) == expected && !otherSeen.isEmpty }

      let mainLoad = seen.first { URL(string: $0.url)?.path == "/" }
      let jsonLoad = seen.first { URL(string: $0.url)?.path == "/data.json" }
      let metadata =
        mainLoad?.method == "GET" && mainLoad?.status == 200
        && mainLoad?.mimeType == "text/html" && jsonLoad?.mimeType == "application/json"
        && jsonLoad?.status == 200 && jsonLoad?.error == nil

      let isolated =
        !paths(seen).contains("/b-only.js") && !paths(otherSeen).contains("/s.js")
        && !paths(otherSeen).contains("/data.json")

      observation.stop()

      let before = seen.count

      await watched.load(server.url("/late"))
      _ = await SmokePage.until {
        server.requests.contains { $0.path == "/late.js" }
          && server.requests.contains { $0.path == "/late.json" }
      }
      await SmokePage.settle()

      let stopped = seen.count == before && observation.isStopped

      otherObservation.stop()

      let passed = arrived && metadata && isolated && stopped

      XCTAssertTrue(passed, "resource loads: \(paths(seen)) other \(paths(otherSeen))")
      recorder.record(
        .resourceLoads, passed ? .pass : .fail,
        passed
          ? "each load of the observed view arrived once with method, status, and type, with no "
            + "body. Another view's loads stayed out. Nothing arrived after stop"
          : "arrived \(arrived) metadata \(metadata) isolated \(isolated) stopped \(stopped). "
            + "Saw \(paths(seen))")
    } catch {
      XCTFail("the resource load driver could not run: \(error)")
      recorder.record(.resourceLoads, .fail, "the driver could not run: \(error)")
    }
  }

  // MARK: User gesture

  /// With the page's own window opening off, a script's window.open and the private call with the
  /// gesture off open nothing. With the gesture on, exactly one opens. The public calls are
  /// measured too, since a controller's run-script may already carry activation.
  func gestureScriptDriver(_ recorder: Recorder) async {
    let page = SmokePage()

    await page.loadHTML("<html><body>gesture</body></html>")

    let open = "(function () { window.open('about:blank'); return 1; })()"

    do {
      func run(_ gesture: Bool) async -> Int {
        let before = page.windowRequests

        do {
          try DirectWebKit.evaluate(
            open, in: .page, activation: gesture ? .forProgram(mark: {}) : .none, on: page.view,
            gate: gate(.userGestureScript)
          ) { _ in }
        } catch {
          XCTFail("the gesture driver could not run: \(error)")
        }

        await SmokePage.settle(600)

        return page.windowRequests - before
      }

      let without = await run(false)
      let with = await run(true)

      var before = page.windowRequests

      _ = await page.js(open)
      await SmokePage.settle(600)

      let publicEvaluate = page.windowRequests - before

      before = page.windowRequests

      _ = try? await page.view.callAsyncJavaScript(
        "window.open('about:blank'); return 1", arguments: [:], in: nil, contentWorld: .page)
      await SmokePage.settle(600)

      let publicCallAsync = page.windowRequests - before
      let server = try await FixtureServer.start(handler: Self.loadPages)

      defer { server.stop() }

      let framed = SmokePage()

      await framed.load(server.url("/outer"))
      _ = await SmokePage.until { !framed.subframes.isEmpty }

      var framePath: String?

      if let subframe = framed.subframes.first {
        var answered: Any?

        try DirectWebKit.evaluate(
          "(function () { window.open('about:blank'); return location.pathname; })()", in: .page,
          frame: subframe, activation: .none, on: framed.view, gate: gate(.userGestureScript)
        ) { answered = try? $0.get() }
        _ = await SmokePage.until { answered != nil }
        await SmokePage.settle(600)

        framePath = answered as? String
      }

      let frameOpened = framed.windowRequests
      let framedOK = framePath == "/inner" && frameOpened == 0

      let polled = SmokePage()

      await polled.loadHTML("<html><body>poll</body></html>")

      let parked =
        "(function () { var done = false; var value = ''; "
        + "Object.defineProperty(window, '__parked', { value: function () { return done ? value : ''; } }); "
        + "(async function () { await null; window.open('about:blank'); value = 'finished'; done = true; })(); "
        + "return 'started'; })()"
      var started: Any?

      try DirectWebKit.evaluate(
        parked, in: .page, activation: .none, on: polled.view, gate: gate(.userGestureScript)
      ) { started = try? $0.get() }
      _ = await SmokePage.until { started != nil }

      var polledValue = ""

      for _ in 0..<40 where polledValue.isEmpty {
        var answer: Any?

        try DirectWebKit.evaluate(
          "window.__parked()", in: .page, activation: .none, on: polled.view,
          gate: gate(.userGestureScript)
        ) { answer = try? $0.get() }
        _ = await SmokePage.until { answer != nil }

        polledValue = (answer as? String) ?? ""

        if polledValue.isEmpty { await SmokePage.settle(25) }
      }

      await SmokePage.settle(400)

      let pollOK = polledValue == "finished" && polled.windowRequests == 0

      let passed = without == 0 && with == 1 && framedOK && pollOK

      XCTAssertTrue(
        passed,
        "gesture off opened \(without), gesture on opened \(with), frame \(framePath ?? "none") "
          + "opened \(frameOpened), poll read \(polledValue) opened \(polled.windowRequests)")
      recorder.record(
        .userGestureScript, passed ? .pass : .fail,
        "gesture off opened \(without) window, gesture on opened \(with). With "
          + "javaScriptCanOpenWindowsAutomatically off, the public evaluateJavaScript opened "
          + "\(publicEvaluate) and the public callAsyncJavaScript opened \(publicCallAsync), so a page has user activation from the public calls on "
          + "this build. A call that names a subframe ran in it and opened \(frameOpened) window. "
          + "A run parked in the page and read by later gesture-off calls finished as "
          + "\(polledValue) and opened \(polled.windowRequests) window")
    } catch {
      XCTFail("the gesture driver could not run: \(error)")
      recorder.record(.userGestureScript, .fail, "the driver could not run: \(error)")
    }
  }

  // MARK: Device scale

  /// The override names one view. Another view and a pop-up keep the native scale. The override
  /// survives a cross-origin navigation. A new view starts native, so a rebuild needs the call
  /// again. Clearing restores the native scale.
  func deviceScaleDriver(_ recorder: Recorder) async {
    do {
      let server = try await FixtureServer.start(handler: Self.loadPages)

      defer { server.stop() }

      let scaled = SmokePage(makesPopups: true)
      let other = SmokePage()

      await scaled.load(server.url("/b"))
      await other.load(server.url("/b"))

      let native = await scaled.scale() ?? 0
      let otherNative = await other.scale() ?? 0

      try DirectWebKit.setDeviceScale(3, on: scaled.view, gate: gate(.deviceScale))

      let applied = await scaled.scale() == 3
      let otherStays = await other.scale() == otherNative

      await scaled.load(
        URL(string: "http://localhost:\(server.port)/b")
          ?? server.url("/b"))

      let survives = await scaled.scale() == 3

      try DirectWebKit.evaluate(
        "(function () { window.open('about:blank'); return 1; })()", in: .page,
        activation: .forProgram(mark: {}), on: scaled.view, gate: gate(.userGestureScript)
      ) { _ in }
      _ = await SmokePage.until { !scaled.popups.isEmpty }

      let popupScale = await scaled.popups.first?.scale()
      let popupNative = popupScale != nil && popupScale != 3

      let replacement = SmokePage()

      await replacement.load(server.url("/b"))

      let rebuildStartsNative = await replacement.scale() == native

      try DirectWebKit.setDeviceScale(3, on: replacement.view, gate: gate(.deviceScale))

      let reapplied = await replacement.scale() == 3

      try DirectWebKit.setDeviceScale(nil, on: scaled.view, gate: gate(.deviceScale))

      let cleared = await scaled.scale() == native

      let passed =
        applied && otherStays && survives && popupNative && rebuildStartsNative && reapplied
        && cleared

      XCTAssertTrue(
        passed,
        "scale native \(native) applied \(applied) other \(otherStays) survives \(survives) "
          + "popup \(String(describing: popupScale)) rebuild \(rebuildStartsNative) "
          + "reapplied \(reapplied) cleared \(cleared)")
      recorder.record(
        .deviceScale, passed ? .pass : .fail,
        passed
          ? "a scale of 3 reached only its view, survived a cross-origin load, left a pop-up and "
            + "another view native, needed the call again on a new view, and cleared back to native"
          : "applied \(applied) other \(otherStays) survives \(survives) popup native "
            + "\(popupNative) rebuild native \(rebuildStartsNative) reapplied \(reapplied) "
            + "cleared \(cleared)")
    } catch {
      XCTFail("the device scale driver could not run: \(error)")
      recorder.record(.deviceScale, .fail, "the driver could not run: \(error)")
    }
  }

  // MARK: Timezone

  /// Every scenario of the timezone decision, against the only route the module has: a process pool
  /// built with the override, which a view takes when it is built. A failed scenario is a result,
  /// so the capability records fail and the test stays green. This route cannot reach a tab that
  /// exists, so it never passes, since no tab may be recreated to apply it.
  func timezoneDriver(_ recorder: Recorder) async {
    do {
      let server = try await FixtureServer.start(handler: Self.loadPages)

      defer { server.stop() }

      let system = TimeZone.current.identifier
      let zones = ["Pacific/Kiritimati", "Pacific/Pago_Pago", "Asia/Kathmandu"].filter {
        $0 != system
      }
      let first = zones[0]
      let second = zones[1]

      let before = SmokePage()

      await before.load(server.url("/b"))

      let poolA = try PrivateWebKit.processPool(timeZone: first)
      let poolB = try PrivateWebKit.processPool(timeZone: second)
      var a: SmokePage? = SmokePage(processPool: poolA, makesPopups: true)
      var b: SmokePage? = SmokePage(processPool: poolB)

      await a?.load(server.url("/b"))
      await b?.load(server.url("/b"))

      var results: [(String, Bool)] = []

      let systemZone = await before.timeZone()
      let zoneOfA = await a?.timeZone()
      let zoneOfB = await b?.timeZone()

      results.append(("each tab reports its own zone", zoneOfA == first && zoneOfB == second))

      let after = SmokePage()

      await after.load(server.url("/b"))

      let zoneAfter = await after.timeZone()

      results.append(
        (
          "user tabs before and after keep the system zone",
          systemZone == system && zoneAfter == system
        ))

      await a?.load(URL(string: "http://localhost:\(server.port)/b") ?? server.url("/b"))

      let zoneNavigated = await a?.timeZone()

      results.append(("a cross-origin navigation keeps the zone", zoneNavigated == first))

      let sibling = SmokePage(processPool: poolA)

      await sibling.load(server.url("/b"))

      let zoneSibling = await sibling.timeZone()

      results.append(("a second view in the pool reuses the zone", zoneSibling == first))

      var popupZone: String?

      if let opener = a {
        _ = try? await opener.view.evaluateJavaScript("window.open('about:blank'); 1")
        _ = await SmokePage.until(seconds: 5) { !opener.popups.isEmpty }
        popupZone = await opener.popups.first?.timeZone()
      }

      results.append(
        (
          "a pop-up belongs to no controller and keeps the system zone, and it reported "
            + "\(popupZone ?? "no zone because no pop-up opened")", popupZone == system
        ))

      let replacement = SmokePage(processPool: poolA)

      await replacement.load(server.url("/b"))

      let zoneReplaced = await replacement.timeZone()

      results.append(("a replaced view takes the zone again", zoneReplaced == first))

      a = nil
      b = nil

      let fresh = SmokePage()

      await fresh.load(server.url("/b"))

      let zoneFresh = await fresh.timeZone()

      results.append(("after teardown a new tab is on the system zone", zoneFresh == system))

      // A pool is fixed when a view is built, so the module has no call that changes a tab that
      // exists. Applying the zone would mean recreating the tab, which the decision forbids. That
      // follows from how the route works. It is not a measured scenario, so it is recorded as a
      // limit in the detail and it fixes the outcome at fail.
      let failed = results.filter { !$0.1 }.map(\.0)
      let held = results.filter(\.1).count
      let measured =
        failed.isEmpty
        ? "every measured scenario held"
        : "failed: \(failed.joined(separator: "; "))"

      recorder.record(
        .timezone, .fail,
        "the process-pool route failed. \(held) of \(results.count) measured scenarios held. "
          + "\(measured). By construction, not measured: a tab that exists cannot take a pool "
          + "without being recreated. The protocol route was not tried")
    } catch {
      XCTFail("the timezone driver could not run: \(error)")
      recorder.record(.timezone, .fail, "the driver could not run: \(error)")
    }
  }
}
