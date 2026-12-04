import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// What one watch heard, for a driver to assert on.
@MainActor
final class ConsoleLog {
  var entries: [ConsoleEntry] = []
  var losses: [String: Int] = [:]
  var ends: [ConsoleEnd] = []

  func texts() -> [String] { entries.map(\.text) }

  func has(_ text: String) -> Bool { entries.contains { $0.text.contains(text) } }

  var lost: Int { losses.values.reduce(0, +) }
}

extension WebKitSmokeTests {
  static let consolePages: FixtureServer.Handler = { request in
    switch request.path {
    case "/":
      return .html("<html><body>console</body></html>")

    case "/other":
      return .html("<html><body>other</body></html>")

    case "/dedicated.js":
      return .init(
        headers: [("Content-Type", "application/javascript")],
        body: Data(
          "onmessage = function (e) { console.log('worker says ' + e.data); };".utf8))

    case "/shared.js":
      return .init(
        headers: [("Content-Type", "application/javascript")],
        body: Data("onconnect = function (e) { console.log('shared says hi'); };".utf8))

    case "/sw.js":
      return .init(
        headers: [("Content-Type", "application/javascript")],
        body: Data("console.log('service worker boot');".utf8))

    default:
      return .init(headers: [("Content-Type", "text/plain")], body: Data("x".utf8))
    }
  }

  /// A hidden frontend reports a console message, an uncaught error, and an unhandled rejection of
  /// a page, tags a dedicated worker's log, and reports nothing for a shared or a service worker.
  /// A flood past the burst is counted, and the page's developer extras come back after the watch.
  func consoleDriver(_ recorder: Recorder) async {
    let gate = PrivateCapabilityGate(
      report: PrivateCapabilityReport(available: [.inspectorConnection, .consoleEvents]))
    let page = SmokePage()
    var watch: ConsoleWatch?

    do {
      let server = try await FixtureServer.start(handler: Self.consolePages)

      defer { server.stop() }

      await page.load(server.url("/"))

      let log = ConsoleLog()

      watch = try await ConsoleWatch.start(
        on: page.view, gate: gate,
        onEntry: { log.entries.append($0) },
        onLoss: { log.losses[$0, default: 0] += $1 },
        onEnd: { log.ends.append($0) })

      _ = await page.js(
        """
        window.__w = new Worker('/dedicated.js');
        try { window.__s = new SharedWorker('/shared.js'); } catch (e) {}
        navigator.serviceWorker && navigator.serviceWorker.register('/sw.js').catch(function () {});
        console.log('hello', {a: 1}, 42);
        console.warn('careful');
        setTimeout(function () { throw new Error('boom'); }, 0);
        Promise.reject(new Error('rejected'));
        0
        """)

      await SmokePage.settle(1500)

      _ = await page.js("window.__w.postMessage('ping'); 0")

      let sawMessage = await SmokePage.until { log.has("hello") }
      let sawWarning = await SmokePage.until { log.has("careful") }
      let sawThrow = await SmokePage.until { log.has("boom") }
      let sawRejection = await SmokePage.until { log.has("rejected") }
      let sawWorker = await SmokePage.until { log.entries.contains { $0.worker != nil } }

      await SmokePage.settle(800)

      let thrown = log.entries.first { $0.text.contains("boom") }
      let rejected = log.entries.first { $0.text.contains("rejected") }
      let message = log.entries.first { $0.text.contains("hello") }
      let workerEntry = log.entries.first { $0.worker != nil }
      let leaked = log.entries.contains {
        $0.text.contains("shared says") || $0.text.contains("service worker")
      }

      XCTAssertTrue(sawMessage, "\(log.texts())")
      XCTAssertTrue(sawWarning)
      XCTAssertEqual(message?.kind, .message)
      XCTAssertEqual(message?.level, "log")
      XCTAssertTrue(message?.arguments.contains("42") == true, "\(String(describing: message))")
      XCTAssertTrue(sawThrow)
      XCTAssertEqual(thrown?.kind, .exception, "\(String(describing: thrown))")
      XCTAssertTrue(sawRejection)
      XCTAssertEqual(rejected?.kind, .exception, "\(String(describing: rejected))")
      XCTAssertTrue(sawWorker, "\(log.texts())")
      XCTAssertEqual(workerEntry?.text.contains("worker says ping"), true)
      XCTAssertFalse(leaked, "a shared or service worker reported \(log.texts())")

      print(
        "WEBKIT-SMOKE console entries \(log.entries.map { "\($0.kind) \($0.source) \($0.level) \($0.worker ?? "-") \($0.text.prefix(40))" })"
      )

      let before = log.entries.count

      _ = await page.js("for (var i = 0; i < 3000; i++) console.log('flood ' + i); 0")

      let floodCounted = await SmokePage.until { log.lost > 0 }

      await SmokePage.settle(3000)

      let floodKept = log.entries.count - before

      XCTAssertTrue(
        floodCounted,
        "no loss reported for a flood: kept \(floodKept) lost \(log.losses) stats \(String(describing: watch?.ingressStats))"
      )
      XCTAssertLessThan(floodKept, 3000)
      XCTAssertGreaterThan(floodKept, 0)
      XCTAssertLessThanOrEqual(
        floodKept + log.lost, 3000,
        "what is kept and what is counted lost never exceed what was logged")
      XCTAssertNotNil(log.losses["rate"], "\(log.losses)")

      var extrasOff = false

      await watch?.stop()

      watch = nil

      extrasOff = await SmokePage.until {
        ((try? PrivateWebKit.callBool(.developerExtras, on: page.view.configuration.preferences))
          ?? true) == false
      }

      XCTAssertTrue(extrasOff, "developer extras stayed on after the watch")
      XCTAssertTrue(log.ends.isEmpty, "\(log.ends)")

      let worked =
        sawMessage && sawWarning && sawThrow && sawRejection && sawWorker && !leaked && floodCounted
        && extrasOff

      recorder.record(
        .consoleEvents, worked ? .pass : .fail,
        "a page's log, warning, uncaught error, and unhandled rejection arrived, an exception "
          + "classified as one. A dedicated worker's log carried its worker ID. A shared worker "
          + "and a service worker produced nothing. A flood of 3000 logs was cut and counted, and "
          + "the developer extras came back after the watch stopped")
    } catch {
      XCTFail("the console watch failed: \(error)")
      recorder.record(.consoleEvents, .fail, "\(error)")
    }

    await watch?.stop()
  }
}
