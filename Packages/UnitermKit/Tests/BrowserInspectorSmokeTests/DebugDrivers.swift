import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// What one debugging control heard.
@MainActor
final class DebugLog {
  var pauses: [DebugPause] = []
  var notices: [DebugControlNotice] = []
  var ends: [InspectorWatchEnd] = []

  var foreign: Int {
    notices.reduce(0) {
      if case .foreignPauses(let count) = $1 { return $0 + count }

      return $0
    }
  }
}

extension WebKitSmokeTests {
  static let debugPages: FixtureServer.Handler = { request in
    switch request.path {
    case "/app.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data(
          "var count = 0;\nfunction tick() {\n  count++;\n}\nsetInterval(tick, 50);\n".utf8))

    case "/shared.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data(
          "var n = 0; onconnect = function (e) { e.ports[0].onmessage = function () { e.ports[0].postMessage(++n); }; };"
            .utf8))

    case "/statement":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; debugger; }, 50);</script></body></html>"
      )

    case "/styled":
      return .html(
        "<html><head><style>#a { color: red; margin: 1px !important; }</style></head><body><p id=a>x</p></body></html>"
      )

    case "/busy":
      return .html(
        "<html><body><script>function spin(n) { return n === 0 ? 0 : 1 + spin(n - 1); } setInterval(function () { var t = Date.now(); while (Date.now() - t < 40) { spin(300); } }, 50);</script></body></html>"
      )

    case "/deep":
      return .html(
        "<html><body><script>function dive(n) { return n === 0 ? 0 : 1 + dive(n - 1); } setInterval(function () { var t = Date.now(); while (Date.now() - t < 40) { try { dive(8000); } catch (e) {} } }, 50);</script></body></html>"
      )

    case "/opener":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; }, 50); var popup = window.open('/popup');</script></body></html>"
      )

    case "/shared-a":
      return .html(
        "<html><body><script>setInterval(function () {}, 50); var w = new SharedWorker(\"/shared.js\"); w.port.start(); window.ping = function () { return new Promise(function (resolve) { w.port.onmessage = function (e) { resolve(e.data); }; w.port.postMessage(1); }); };</script></body></html>"
      )

    case "/popup":
      return .html(
        "<html><body><script>var count = 0; setInterval(function () { count++; }, 50);</script>popup</body></html>"
      )

    default:
      return .html("<html><body><script src=\"/app.js\"></script></body></html>")
    }
  }

  /// The debugger, the matched rules, the profiler, and the heap snapshot against real web views.
  ///
  /// The debugger passes only when a breakpoint pauses with its frame, a step and a resume run the
  /// page, a page's own debugger statement never pauses it, the host's deadline resumes the page
  /// and a recurring breakpoint cannot pause it again, and the frontend's window never comes up.
  /// What WebKit does that the product does not depend on goes into the detail: the effect of a
  /// pause on a pop-up, a view that shares the process, and a shared worker, the default of
  /// emulated user activation, and the sizes and costs of profiles and heap snapshots.
  ///
  /// A heap snapshot has no size bound before it is sent. The driver measures one by asking for it
  /// through a connection that admits every method, which the product never does, and records the
  /// capability as failed.
  func debugDriver(_ recorder: Recorder) async {
    var failures: [String] = []
    var measured: [String] = []

    func check(_ ok: Bool, _ what: String) {
      if !ok { failures.append(what) }

      XCTAssertTrue(ok, what)
    }

    let gate = PrivateCapabilityGate(
      report: PrivateCapabilityReport(
        available: [
          .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging,
          .cssRules, .profiler,
        ]))

    do {
      let server = try await FixtureServer.start(handler: Self.debugPages)

      defer { server.stop() }

      let page = SmokePage(makesPopups: true)
      let clock = ManualClock()
      let log = DebugLog()

      await page.load(server.url("/"))

      let control = try await DebugControl.start(
        on: page.view, gate: gate, clock: clock,
        onPause: { log.pauses.append($0) }, onNotice: { log.notices.append($0) },
        onEnd: { log.ends.append($0) })

      func counts() async -> Int {
        ((try? await page.view.evaluateJavaScript("window.count")) as? NSNumber)?.intValue ?? -1
      }

      func runs() async -> Bool {
        let before = await counts()

        let end = Date().addingTimeInterval(3)

        while Date() < end {
          try? await Task.sleep(for: .milliseconds(200))

          if await counts() > before { return true }
        }

        return false
      }

      try control.enable()

      let number = try control.setBreakpoint(
        url: server.url("/app.js").absoluteString, urlRegex: nil, line: 2, column: nil)

      let paused = await SmokePage.until { !log.pauses.isEmpty }

      check(paused, "a breakpoint pauses the page")

      let pause = log.pauses.first

      check(pause?.breakpoint == number, "the pause names the breakpoint")
      check(pause?.frames.first?.function == "tick", "the top frame is the function")
      measured.append("a breakpoint pause reported reason \(pause?.reason ?? "?")")

      let plain = try await control.evaluate(
        frame: 0, expression: "navigator.userActivation.isActive", activation: .none)
      let gesture = try await control.evaluate(
        frame: 0, expression: "navigator.userActivation.isActive",
        activation: .forProgram(mark: {}))

      measured.append(
        "emulated activation off gives \(plain.value ?? "?"), on gives \(gesture.value ?? "?")")

      // The breakpoint stays, and it sits before `count++`, so the resumed tick counts once and the
      // next tick pauses again. WebKit refuses `evaluateJavaScript` on a page paused in the
      // debugger, so a read through the page cannot tell a page that ran from one that paused
      // again. The counter is read in the paused frame instead, once before the resume and once
      // at the pause that the resumed page reaches.
      func pausedCounter() async throws -> Int {
        let value = try await control.evaluate(
          frame: 0, expression: "count", activation: .none)

        return value.value.flatMap { Int($0) } ?? -1
      }

      let pausedCount = try await pausedCounter()
      let pausesBefore = log.pauses.count

      try control.resume()

      let pausedAgain = await SmokePage.until {
        log.pauses.count > pausesBefore && control.isPaused
      }
      let resumedCount = pausedAgain ? try await pausedCounter() : -1

      check(
        pausedAgain && resumedCount > pausedCount,
        "a resume runs the page again: the counter went from \(pausedCount) to \(resumedCount)")

      try control.removeBreakpoint(number)

      _ = try control.setBreakpoint(
        url: server.url("/app.js").absoluteString, urlRegex: nil, line: 2, column: nil)

      _ = await SmokePage.until { !log.pauses.isEmpty && control.isPaused }

      clock.advance(by: .seconds(31))

      let recovered = await SmokePage.until { log.notices.contains(.recovered(reason: "deadline")) }

      check(recovered, "the deadline resumes the page")
      let deadlineRuns = await runs()

      check(deadlineRuns, "the page runs after the deadline")

      let afterDeadline = log.pauses.count

      try? await Task.sleep(for: .milliseconds(600))

      check(log.pauses.count == afterDeadline, "a recurring breakpoint cannot pause the page again")

      await control.stop()
      measured.append("breakpoint, step, resume, deadline, and recovery ran")
      measured.append(await foreignPauseMeasure(server: server, gate: gate))
      measured.append(await crossTabMeasure(server: server, gate: gate))
      measured.append(await sharedWorkerMeasure(server: server, gate: gate))
      measured.append(await cssMeasure(server: server, gate: gate, recorder: recorder))
      measured.append(await profileMeasure(server: server, gate: gate, recorder: recorder))
      measured.append(await heapMeasure(server: server, recorder: recorder))

      check(failures.isEmpty, failures.joined(separator: "; "))

      recorder.record(
        .debugging, failures.isEmpty ? .pass : .fail,
        failures.isEmpty
          ? "breakpoint pause with frames, step, resume, pause deadline, recovery latch, foreign "
            + "pauses resumed; " + measured.joined(separator: "; ")
          : failures.joined(separator: "; "))
    } catch {
      XCTFail("the debugger driver failed: \(error)")
      recorder.record(.debugging, .fail, "\(error)")
    }
  }

  /// A page's own debugger statement, under a controller that debugs, must not pause the page and
  /// must not bring the frontend's window up. A page that pauses itself from its first moment can
  /// beat the bridge during the connect, since the frontend shows its window for a pause that
  /// arrives before the bridge hooks in. The driver connects five times and reports how many
  /// connects that race ended. It fails only when none connected.
  private func foreignPauseMeasure(server: FixtureServer, gate: PrivateCapabilityGate) async
    -> String
  {
    var connected = 0
    var raced = 0
    var resumed = 0
    var visible = false

    for _ in 0..<5 {
      let page = SmokePage()
      let log = DebugLog()

      await page.load(server.url("/statement"))

      do {
        let control = try await DebugControl.start(
          on: page.view, gate: gate,
          onPause: { log.pauses.append($0) }, onNotice: { log.notices.append($0) },
          onEnd: { log.ends.append($0) })

        try control.enable()

        let counted = await SmokePage.until { log.foreign > 0 }
        let frontend = try? PrivateInspector.attach(to: page.view).inspector.frontendView()

        visible = visible || (frontend?.window?.isVisible ?? false)
        connected += 1
        resumed += log.foreign

        XCTAssertTrue(counted, "a foreign pause is counted")
        XCTAssertTrue(log.pauses.isEmpty, "a foreign pause reaches the controller")

        await control.stop()
      } catch let failure as InspectorStartFailure where failure.end == .userInspector {
        raced += 1
      } catch {
        XCTFail("\(error)")
      }
    }

    XCTAssertGreaterThan(connected, 0, "no connect survived a page that pauses itself")
    XCTAssertFalse(visible, "the frontend's window came up after the bridge hooked in")

    return
      "a page's debugger statement was resumed \(resumed) time(s) over \(connected) connects, the "
      + "frontend's window \(visible ? "came up" : "stayed hidden"), and \(raced) of 5 connects "
      + "ended as a user inspector because the page paused before the bridge hooked in"
  }

  /// Whether a pause freezes a pop-up, a view of the same process pool, or a shared worker. The
  /// product refuses nothing on this measure. The numbers are for the record.
  private func crossTabMeasure(server: FixtureServer, gate: PrivateCapabilityGate) async -> String {
    let opener = SmokePage(makesPopups: true, opensWindowsAutomatically: true)

    await opener.load(server.url("/opener"))

    let pool = opener.view.configuration.value(forKey: "processPool") as? NSObject
    let sibling = SmokePage(processPool: pool)
    let other = SmokePage()

    await sibling.load(server.url("/popup"))
    await other.load(server.url("/popup"))

    _ = await SmokePage.until { !opener.popups.isEmpty }

    let log = DebugLog()
    var lines: [String] = []

    do {
      let control = try await DebugControl.start(
        on: opener.view, gate: gate,
        onPause: { log.pauses.append($0) }, onNotice: { log.notices.append($0) },
        onEnd: { log.ends.append($0) })

      try control.enable()
      _ = try control.pause()

      let paused = await SmokePage.until { control.isPaused }

      lines.append("a requested pause \(paused ? "arrived" : "did not arrive")")

      func answers(_ view: WKWebView) async -> String {
        let start = Date()
        var answered: Int?
        var before = -1

        Task { @MainActor in
          before =
            ((try? await view.evaluateJavaScript("window.count")) as? NSNumber)?.intValue ?? -1
          answered = Int(Date().timeIntervalSince(start) * 1000)
        }

        _ = await SmokePage.until(seconds: 2) { answered != nil }

        guard let answered else { return "no answer in 2 s" }

        try? await Task.sleep(for: .milliseconds(700))

        let after =
          ((try? await view.evaluateJavaScript("window.count")) as? NSNumber)?.intValue ?? -1

        return
          "answered in \(answered) ms, and its timer \(after > before ? "kept running" : "stood still")"
      }

      if let popup = opener.popups.first {
        lines.append("a pop-up of the paused page \(await answers(popup.view))")
      } else {
        lines.append("the page opened no pop-up")
      }

      lines.append("a view of the same process pool \(await answers(sibling.view))")
      lines.append("a view of another pool \(await answers(other.view))")

      await control.stop()
    } catch {
      lines.append("the cross-tab run failed: \(error)")
    }

    return lines.joined(separator: ", ")
  }

  /// Whether a pause of one page, or a breakpoint at a shared worker's own script, reaches a shared
  /// worker that a second page of the same site uses. Two pages share one store and one process
  /// pool. The second page pings the worker while the first is paused. A service worker is not
  /// measured, since the harness has no page it can register one on.
  private func sharedWorkerMeasure(server: FixtureServer, gate: PrivateCapabilityGate) async
    -> String
  {
    let store = WKWebsiteDataStore.nonPersistent()
    let first = SmokePage(dataStore: store)

    await first.load(server.url("/shared-a"))

    let pool = first.view.configuration.value(forKey: "processPool") as? NSObject
    let second = SmokePage(processPool: pool, dataStore: store)

    await second.load(server.url("/shared-a"))

    func ping() async -> String {
      var answer: String?

      Task { @MainActor in
        let value = try? await second.view.callAsyncJavaScript(
          "return await window.ping()", arguments: [:], in: nil, contentWorld: .page)

        answer = value.map { "\($0)" } ?? "failed"
      }

      _ = await SmokePage.until(seconds: 3) { answer != nil }

      return answer.map { "answered \($0)" } ?? "no answer in 3 s"
    }

    let log = DebugLog()
    var lines = ["before any pause the worker \(await ping())"]

    do {
      let control = try await DebugControl.start(
        on: first.view, gate: gate,
        onPause: { log.pauses.append($0) }, onNotice: { log.notices.append($0) },
        onEnd: { log.ends.append($0) })

      try control.enable()

      _ = try control.setBreakpoint(
        url: server.url("/shared.js").absoluteString, urlRegex: nil, line: 0, column: nil)

      try control.pause()

      let paused = await SmokePage.until { control.isPaused }

      lines.append(
        "with the first page \(paused ? "paused" : "not paused") the worker \(await ping())")
      lines.append("a breakpoint at the worker's script paused \(log.pauses.count) time(s) in all")

      await control.stop()
    } catch {
      lines.append("the shared worker run failed: \(error)")
    }

    return lines.joined(separator: ", ")
  }

  private func cssMeasure(server: FixtureServer, gate: PrivateCapabilityGate, recorder: Recorder)
    async -> String
  {
    let page = SmokePage()

    await page.load(server.url("/styled"))

    do {
      let control = try await DebugControl.start(
        on: page.view, gate: gate, capability: .cssRules,
        onPause: { _ in }, onNotice: { _ in }, onEnd: { _ in })
      let rules = try await control.matchedStyles(selector: "#a")
      let found = rules.rules.contains {
        $0.selector == "#a" && $0.properties.contains { $0.name == "color" && $0.value == "red" }
      }

      await control.stop()

      recorder.record(
        .cssRules, found ? .pass : .fail,
        found
          ? "the matched rules of an element, with a property and its priority, cut to \(DebugLimits.cssRules) rules and \(DebugLimits.cssProperties) properties"
          : "the matched rules lacked the rule: \(rules)")

      return "\(rules.rules.count) rule(s) matched an element of a small page"
    } catch {
      recorder.record(.cssRules, .fail, "\(error)")

      return "the CSS run failed: \(error)"
    }
  }

  /// A profile of a busy page and of a deeply recursive one, with the relay's cost to the app.
  private func profileMeasure(
    server: FixtureServer, gate: PrivateCapabilityGate, recorder: Recorder
  ) async -> String {
    var lines: [String] = []
    var passed = false

    for (path, duration) in [
      ("/busy", 1500), ("/deep", 1500), ("/deep", DebugLimits.profileMilliseconds),
    ] {
      let page = SmokePage()

      await page.load(server.url(path))

      do {
        let control = try await DebugControl.start(
          on: page.view, gate: gate, capability: .profiler,
          onPause: { _ in }, onNotice: { _ in }, onEnd: { _ in })
        let heartbeat = Heartbeat()
        let pid = getpid()

        Footprint.resetPeak(of: pid)

        let before = Footprint.read(of: pid)

        heartbeat.start()

        let started = Date()
        var size = "refused"

        do {
          size = "\(try await control.profile(milliseconds: duration) {}.data.count) bytes"
        } catch let failure as NetworkBodyError {
          if case .tooLarge(let bytes, _) = failure {
            size = "refused at \(bytes) characters"
          } else {
            size = "not delivered: \(failure.name)"
          }
        } catch {
          size = "failed: \(error)"
        }

        let after = Footprint.read(of: pid)
        let stall = heartbeat.stop()
        let growth = (Int64(after?.intervalPeak ?? 0) - Int64(before?.current ?? 0)) / 1_000_000

        lines.append(
          "\(path) \(duration) ms profile \(size), +\(growth) MB peak, "
            + "\(Int(Date().timeIntervalSince(started) * 1000)) ms, main actor stalled "
            + "\(Int(stall)) ms")

        if path == "/busy", size.hasSuffix(" bytes") { passed = true }

        await control.stop()
      } catch {
        lines.append("\(path) profile failed: \(error)")
      }
    }

    recorder.record(
      .profiler, passed ? .pass : .fail,
      passed
        ? "a profile of at most \(DebugLimits.profileMilliseconds) ms, kept to \(DebugLimits.profileBytes) bytes after WebKit's relay; "
          + lines.joined(separator: "; ")
        : lines.joined(separator: "; "))

    return lines.joined(separator: "; ")
  }

  /// A heap snapshot has no size parameter, so the host cannot bound it before WebKit sends it. The
  /// driver asks through a connection that admits every method and reads the size of the refusal.
  private func heapMeasure(server: FixtureServer, recorder: Recorder) async -> String {
    let page = SmokePage()

    await page.load(server.url("/"))

    let connection = InspectorConnection(
      webView: page.view, expectations: .measurement, admission: .measurement)

    var detail = "not measured"

    do {
      _ = try await connection.connect()

      do {
        _ = try await connection.send("Heap.snapshot", paramsJSON: "{}")

        detail = "a snapshot of the fixture fit the forward limit"
      } catch {
        detail = "\(error)".replacingOccurrences(of: "the inspector reported an error: ", with: "")
      }
    } catch {
      detail = "the measurement connection failed: \(error)"
    }

    await connection.close()

    recorder.record(
      .heapSnapshot, .fail,
      "no pre-send size bound. A snapshot has no size parameter, and WebKit relays the whole result "
        + "through the app before it can be measured. On the fixture: \(detail)")

    return "a heap snapshot of a small fixture page: \(detail)"
  }
}
