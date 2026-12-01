import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// What one network watch heard, for a driver to assert on.
@MainActor
final class NetworkLog {
  var records: [NetworkRecord] = []
  var losses: [String: Int] = [:]
  var ends: [InspectorWatchEnd] = []

  func request(_ suffix: String) -> NetworkRecord? {
    records.first { $0.kind == .request && $0.url?.hasSuffix(suffix) == true }
  }

  func finished(_ suffix: String) -> NetworkRecord? {
    guard let id = request(suffix)?.id else { return nil }

    return records.first { $0.kind == .finished && $0.id == id }
  }
}

/// The longest gap between two ticks of a heartbeat on the main actor. A call that blocks the main
/// thread shows as a gap past the tick.
@MainActor
final class Heartbeat {
  private(set) var longest = 0.0
  private var running = true
  private var task: Task<Void, Never>?

  func start() {
    task = Task { @MainActor [weak self] in
      var last = Date()

      while let self, self.running {
        try? await Task.sleep(for: .milliseconds(5))

        let now = Date()

        self.longest = max(self.longest, now.timeIntervalSince(last))
        last = now
      }
    }
  }

  func stop() -> Double {
    running = false
    task?.cancel()

    return longest * 1000
  }
}

/// The bodies the network driver serves, outside the test's actor so the server can read them.
enum NetworkSmokeData {
  static let size = 8 * 1024 * 1024

  static let big: Data = {
    var data = Data(count: size)

    for index in 0..<data.count { data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }

    return data
  }()
}

extension WebKitSmokeTests {
  static let networkPages: FixtureServer.Handler = { request in
    switch request.path {
    case "/":
      return .html(
        "<html><body><script src=\"/sub.js\"></script><script src=\"/cached.js\"></script>"
          + "<script src=\"/cached.js\"></script><script>fetch('/api')</script>page</body></html>")

    case "/sub.js":
      return .init(
        headers: [("Content-Type", "text/javascript"), ("X-Smoke", "sub")],
        body: Data("window.sub = 1;".utf8))

    case "/cached.js":
      return .init(
        headers: [("Content-Type", "text/javascript"), ("Cache-Control", "max-age=3600")],
        body: Data("window.cached = 1;".utf8))

    case "/api":
      return .init(
        headers: [("Content-Type", "application/json")], body: Data("{\"smoke\":true}".utf8))

    case "/big.bin":
      return .init(
        headers: [("Content-Type", "application/octet-stream")], body: NetworkSmokeData.big)

    case "/over.bin":
      return .init(
        headers: [("Content-Type", "application/octet-stream")],
        body: NetworkSmokeData.big + Data([0]))

    case "/ascii.txt":
      return .init(
        headers: [("Content-Type", "text/plain")],
        body: Data(repeating: 0x61, count: NetworkSmokeData.size))

    case "/ctrl.txt":
      return .init(
        headers: [("Content-Type", "text/plain")],
        body: Data(repeating: 0x01, count: NetworkSmokeData.size))

    default:
      return .init(headers: [("Content-Type", "text/plain")], body: Data("x".utf8))
    }
  }

  /// A hidden frontend reports a page, a subresource, and a fetch with their headers, sizes known.
  /// A body reads back equal, a body past the limit is refused with no second request, and a
  /// memory-cache hit is reported when WebKit makes one. The cost of WebKit's relay of an 8 MiB body
  /// through the app is measured for text, binary, and control-character text, and a refusal is
  /// shown to cost the app nothing. The numbers go in the detail.
  func networkDriver(_ recorder: Recorder) async {
    let gate = PrivateCapabilityGate(
      report: PrivateCapabilityReport(
        available: [.inspectorConnection, .consoleEvents, .networkRead]))
    let page = SmokePage()

    do {
      let server = try await FixtureServer.start(handler: Self.networkPages)

      defer { server.stop() }

      await page.load(server.url("/"))

      let log = NetworkLog()
      let watch = try await NetworkWatch.start(
        on: page.view, gate: gate, onRecord: { log.records.append($0) },
        onLoss: { log.losses[$0, default: 0] += $1 }, onEnd: { log.ends.append($0) })

      _ = try await page.view.evaluateJavaScript(
        "fetch('/api',{method:'POST',body:'x',headers:{'X-Smoke':'fetch'}});"
          + "var s=document.createElement('script');s.src='/sub.js?again';document.head.appendChild(s);"
          + "0")

      let arrived = await SmokePage.until {
        log.finished("/api") != nil && log.finished("/sub.js?again") != nil
      }

      XCTAssertTrue(arrived, "\(log.records.map(\.kind)) \(log.losses)")

      let fetch = log.request("/api")
      let script = log.request("/sub.js?again")

      XCTAssertTrue(
        fetch?.headers.contains(["X-Smoke", "fetch"]) == true, "\(String(describing: fetch))")
      XCTAssertEqual(log.finished("/api")?.sizeKnown, true)
      XCTAssertEqual(log.finished("/sub.js?again")?.sizeKnown, true)
      XCTAssertNotNil(script)

      let api = try await watch.body(of: try XCTUnwrap(fetch?.id))

      XCTAssertEqual(String(decoding: api.data, as: UTF8.self), "{\"smoke\":true}")

      _ = try await page.view.evaluateJavaScript(
        "fetch('/big.bin').then(r => r.arrayBuffer()); fetch('/over.bin').then(r => r.arrayBuffer()); 0"
      )

      let big = await SmokePage.until(seconds: 40) {
        log.finished("/big.bin") != nil && log.finished("/over.bin") != nil
      }

      XCTAssertTrue(big)

      let exact = try await watch.body(of: try XCTUnwrap(log.request("/big.bin")?.id))

      XCTAssertEqual(exact.data, NetworkSmokeData.big)

      let overID = try XCTUnwrap(log.request("/over.bin")?.id)
      let pid = getpid()

      Footprint.resetPeak(of: pid)

      let beforeRefusal = Footprint.read(of: pid)
      var refused = false

      do { _ = try await watch.body(of: overID) } catch let error as NetworkBodyError {
        refused = error.name == "too-large"
      }

      let afterRefusal = Footprint.read(of: pid)
      let refusalGrowth =
        Int64(afterRefusal?.intervalPeak ?? 0) - Int64(beforeRefusal?.current ?? 0)

      XCTAssertTrue(refused)
      XCTAssertEqual(server.requests.filter { $0.path == "/over.bin" }.count, 1)
      XCTAssertLessThan(refusalGrowth, Int64(NetworkSmokeData.size / 4), "a refusal stays flat")

      let cached = log.records.contains { $0.kind == .cached }

      await watch.stop()

      let costs = await relayCosts(server: server)

      print("WEBKIT-SMOKE network-read relay of 8 MiB: \(costs)")

      recorder.record(
        .networkRead, .pass,
        "headers, sizes, bodies equal, over-limit refused with no repeat, "
          + "memory-cache report \(cached ? "seen" : "not made by this WebKit"); "
          + "a refusal grew the app by \(refusalGrowth / 1000) KB")
    } catch {
      XCTFail("the network read driver failed: \(error)")
      recorder.record(.networkRead, .fail, "\(error)")
    }
  }

  /// What WebKit's relay of an 8 MiB body costs the app: the peak footprint growth and the longest
  /// stall of the main actor, for each kind of body. A throwaway connection with every method
  /// admitted asks for the body whole, which the product never does.
  private func relayCosts(server: FixtureServer) async -> String {
    var lines: [String] = []

    for path in ["/ascii.txt", "/big.bin", "/ctrl.txt", "/ascii.txt"] {
      let page = SmokePage()

      await page.load(server.url("/"))

      let connection = InspectorConnection(
        webView: page.view, expectations: .network, admission: .measurement)
      var ended: [String: String] = [:]

      connection.eventHandler = { event in
        guard
          event.method == NetworkEvents.requestWillBeSent
            || event.method == NetworkEvents.loadingFinished,
          let json = event.paramsJSON,
          let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let id = object["id"] as? String
        else { return }

        if event.method == NetworkEvents.requestWillBeSent {
          if (object["url"] as? String)?.contains(path) == true { ended[id] = "" }
        } else if ended[id] != nil {
          ended[id] = "finished"
        }
      }

      do {
        _ = try await connection.connect()
        try await connection.subscribe(to: NetworkEvents.all)

        _ = try await page.view.evaluateJavaScript(
          "fetch('\(path)?t=' + Math.random()).then(r => r.arrayBuffer()); 0")

        let done = await SmokePage.until(seconds: 40) { ended.values.contains("finished") }

        guard done, let id = ended.first(where: { $0.value == "finished" })?.key else {
          lines.append("\(path) not loaded")
          await connection.close()

          continue
        }

        let heartbeat = Heartbeat()
        let pid = getpid()

        Footprint.resetPeak(of: pid)

        let before = Footprint.read(of: pid)

        heartbeat.start()

        let started = Date()
        var bytes = "ok"

        do {
          _ = try await connection.send(
            "Network.getResponseBody", paramsJSON: "{\"requestId\":\"\(id)\"}")
        } catch {
          bytes = "\(error)".replacingOccurrences(of: "the inspector reported an error: ", with: "")
        }

        let after = Footprint.read(of: pid)
        let stall = heartbeat.stop()
        let growth = (Int64(after?.intervalPeak ?? 0) - Int64(before?.current ?? 0)) / 1_000_000

        lines.append(
          "\(path) \(bytes): +\(growth) MB peak, \(Int(Date().timeIntervalSince(started) * 1000)) ms, "
            + "main actor stalled \(Int(stall)) ms")
      } catch {
        lines.append("\(path) failed: \(error)")
      }

      await connection.close()
    }

    return lines.joined(separator: "; ")
  }
}
