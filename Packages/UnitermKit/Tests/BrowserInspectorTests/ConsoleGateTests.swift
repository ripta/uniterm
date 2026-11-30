import WebKit
import XCTest

@testable import BrowserInspector

/// The gates a console watch puts between a page and the host: the worker admission on both sides
/// of the relay, the rate limit that keeps the newest lines, and the bound on worker reports. The
/// host tests forge envelopes with the live session's token, so the bridge cannot help them. The
/// bridge tests feed the real frontend synthetic protocol messages, so no WebKit relay loses a line
/// the count should hold. Each gate has a test that fails when the gate is gone.
@MainActor
final class ConsoleGateTests: XCTestCase {
  private final class Heard {
    var events: [InspectorEvent] = []
    var losses: [String: Int] = [:]

    func texts() -> [String] {
      events.compactMap { event -> String? in
        guard let json = event.paramsJSON, let data = json.data(using: .utf8),
          let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let message = params["message"] as? [String: Any]
        else { return nil }

        return message["text"] as? String
      }
    }
  }

  private struct Rig {
    var fixture: InspectorFixture
    var connection: InspectorConnection
    var link: HeldLink
    var frontend: WKWebView
    var target: String
    var heard: Heard
  }

  private func rig(
    html: String = "<html><body>x</body></html>", beforeWatch: (() async -> Void)? = nil
  )
    async throws -> Rig
  {
    let fixture = InspectorFixture()

    await fixture.load(html)

    if let beforeWatch { await beforeWatch() }

    let log = LinkLog()
    let heard = Heard()
    let connection = InspectorConnection(
      webView: fixture.webView, expectations: .console, admission: .established,
      makeLink: log.factory)

    connection.eventHandler = { heard.events.append($0) }
    connection.lossHandler = { heard.losses[$0, default: 0] += $1 }

    let proof = try await connection.connect()

    try await connection.subscribe(to: ["Console.messageAdded"])

    return Rig(
      fixture: fixture, connection: connection, link: log.links[0],
      frontend: try frontendView(of: fixture.webView), target: proof.targetID, heard: heard)
  }

  private func until(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return condition()
  }

  private func message(_ text: String) -> [String: Any] {
    ["message": ["source": "console-api", "level": "log", "text": text]]
  }

  /// A protocol message as WebKit writes it, with the method first. The bridge reads the method
  /// from the head of an oversized message, so the order matters.
  private func protocolJSON(_ method: String, _ params: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: params)

    return #"{"method":"\#(method)","params":\#(String(decoding: data, as: UTF8.self))}"#
  }

  /// Feeds the frontend a protocol message from the page target, as WebKit would.
  private func inject(_ rig: Rig, method: String, params: [String: Any]) async {
    _ = try? await rig.frontend.evaluateJavaScript(
      """
      InspectorBackend.backendConnection.dispatch(JSON.stringify({
        method: "Target.dispatchMessageFromTarget",
        params: { targetId: \(jsString(rig.target)),
          message: \(jsString(protocolJSON(method, params))) } })); 0
      """)
  }

  private func injectWorkerLine(_ rig: Rig, worker: String, text: String) async {
    await inject(
      rig, method: "Worker.dispatchMessageFromWorker",
      params: ["workerId": worker, "message": protocolJSON("Console.messageAdded", message(text))])
  }

  private func create(_ rig: Rig, worker: String) async {
    await inject(
      rig, method: "Worker.workerCreated",
      params: ["workerId": worker, "url": "https://example.com/w.js"])
  }

  private func forgeEvent(_ rig: Rig, worker: String, text: String) {
    rig.link.forge(
      "event", ["method": "Console.messageAdded", "params": message(text), "worker": worker],
      on: rig.connection)
  }

  // MARK: Host

  /// Catches a host that trusts the frontend's word for a worker. An event that names a worker
  /// the host was never told of, or one that has terminated, is counted and never delivered.
  func testTheHostDeliversAWorkersLineOnlyWhileTheWorkerIsLive() async throws {
    let rig = try await rig()

    forgeEvent(rig, worker: "w-unknown", text: "from nowhere")

    XCTAssertTrue(rig.heard.events.isEmpty)
    XCTAssertEqual(rig.heard.losses["worker-unknown"], 1)

    rig.link.forge("worker", ["id": "w1", "live": true], on: rig.connection)
    forgeEvent(rig, worker: "w1", text: "while live")

    XCTAssertEqual(rig.heard.texts(), ["while live"])
    XCTAssertEqual(rig.heard.events.first?.worker, "w1")

    rig.link.forge("worker", ["id": "w1", "live": false], on: rig.connection)
    forgeEvent(rig, worker: "w1", text: "after it ended")

    XCTAssertEqual(rig.heard.texts(), ["while live"])
    XCTAssertEqual(rig.heard.losses["worker-unknown"], 2)

    await rig.connection.close()
  }

  /// Catches a host that tracks any number of workers. Past the cap a worker the frontend names
  /// stays unknown to the host.
  func testTheHostTracksNoMoreWorkersThanTheCap() async throws {
    let rig = try await rig()

    for index in 0...InspectorLimits.maxWorkers {
      rig.link.forge("worker", ["id": "w\(index)", "live": true], on: rig.connection)
    }

    forgeEvent(rig, worker: "w0", text: "inside the cap")
    forgeEvent(rig, worker: "w\(InspectorLimits.maxWorkers)", text: "past the cap")

    XCTAssertEqual(rig.heard.texts(), ["inside the cap"])
    XCTAssertEqual(rig.heard.losses["worker-unknown"], 1)

    await rig.connection.close()
  }

  // MARK: Bridge

  /// Catches a bridge that forwards a worker it never saw start. The host's own set would catch
  /// it and count it, so the test also asserts that nothing was counted.
  func testTheBridgeForwardsNoLineFromAWorkerItNeverSawStart() async throws {
    let rig = try await rig()

    await injectWorkerLine(rig, worker: "w-unseen", text: "from an unseen worker")
    await create(rig, worker: "w-seen")
    await injectWorkerLine(rig, worker: "w-seen", text: "from a seen worker")

    let arrived = await until { rig.heard.texts().contains("from a seen worker") }

    XCTAssertTrue(arrived)
    XCTAssertEqual(rig.heard.texts(), ["from a seen worker"])
    XCTAssertNil(rig.heard.losses["worker-unknown"], "the host never saw a line to refuse")

    await rig.connection.close()
  }

  /// Catches a bridge that tracks any number of workers. The worker past the cap reports nothing,
  /// and the drop is counted.
  func testTheBridgeTracksNoMoreWorkersThanTheCap() async throws {
    let rig = try await rig()

    for index in 0...InspectorLimits.maxWorkers { await create(rig, worker: "w\(index)") }

    await injectWorkerLine(rig, worker: "w\(InspectorLimits.maxWorkers)", text: "past the cap")
    await injectWorkerLine(rig, worker: "w0", text: "inside the cap")

    let arrived = await until { rig.heard.texts().contains("inside the cap") }
    let counted = await until { rig.heard.losses["worker-cap"] != nil }

    XCTAssertTrue(arrived)
    XCTAssertTrue(counted, "\(rig.heard.losses)")
    XCTAssertEqual(rig.heard.texts(), ["inside the cap"])
    XCTAssertNil(rig.heard.losses["worker-unknown"])

    await rig.connection.close()
  }

  /// Catches the claim that a worker running before the watch is not reported. The frontend
  /// announced it before the bridge could see it, so the bridge cannot prove it is the page's own.
  func testAWorkerThatWasRunningBeforeTheWatchReportsNothing() async throws {
    let rig = try await rig(
      html: """
        <html><body><script>
        window.__old = new Worker(URL.createObjectURL(new Blob([
          "onmessage = function (e) { console.log('old worker ' + e.data); };"])));
        </script></body></html>
        """)

    // The worker starts in another process, and nothing signals that it is running.
    try await Task.sleep(for: .milliseconds(500))

    _ = try await rig.fixture.webView.evaluateJavaScript(
      """
      window.__old.postMessage('one');
      window.__new = new Worker(URL.createObjectURL(new Blob([
        "onmessage = function (e) { console.log('new worker ' + e.data); };"])));
      0
      """)

    // The new worker's creation reaches the bridge through WebKit's relay, which has no signal.
    try await Task.sleep(for: .milliseconds(1500))

    _ = try await rig.fixture.webView.evaluateJavaScript(
      "window.__old.postMessage('two'); window.__new.postMessage('marker'); 0")

    let arrived = await until { rig.heard.texts().contains("new worker marker") }

    XCTAssertTrue(arrived, "\(rig.heard.texts())")

    // A line that must not arrive has no completion signal. The marker's order bounds the wait.
    try await Task.sleep(for: .milliseconds(300))

    XCTAssertFalse(
      rig.heard.texts().contains { $0.hasPrefix("old worker") }, "\(rig.heard.texts())")
    XCTAssertNil(rig.heard.losses["worker-unknown"], "the bridge refused it before the host")

    await rig.connection.close()
  }

  // MARK: Rate

  /// Catches a rate limit that keeps the oldest lines and drops the newest. A flood past the burst
  /// leaves its first lines and its last, in order. What went missing is counted, and it is what
  /// came between.
  func testAFloodKeepsTheNewestLinesAndCountsTheOldestDrops() async throws {
    let rig = try await rig()
    let total = 1000

    _ = try? await rig.frontend.evaluateJavaScript(
      """
      for (var i = 0; i < \(total); i++) {
        InspectorBackend.backendConnection.dispatch(JSON.stringify({
          method: "Target.dispatchMessageFromTarget",
          params: { targetId: \(jsString(rig.target)), message: JSON.stringify({
            method: "Console.messageAdded",
            params: { message: { source: "console-api", level: "log", text: "line " + i } } }) } }));
      }
      0
      """)

    let last = "line \(total - 1)"
    let arrived = await until { rig.heard.texts().contains(last) }

    XCTAssertTrue(arrived, "the final line was dropped: kept \(rig.heard.texts().count)")

    let counted = await until {
      rig.heard.texts().count + (rig.heard.losses["rate"] ?? 0) == total
    }

    XCTAssertTrue(counted, "kept \(rig.heard.texts().count) lost \(rig.heard.losses)")

    let seen = rig.heard.texts().compactMap { Int($0.dropFirst(5)) }

    XCTAssertEqual(seen, seen.sorted(), "lines stay in order")
    XCTAssertEqual(seen.first, 0)

    let tail = seen.filter { $0 >= total - InspectorLimits.queuedEvents }
    let head = seen.filter { $0 < total - InspectorLimits.queuedEvents }

    XCTAssertEqual(tail.count, InspectorLimits.queuedEvents, "the newest lines fill the queue")
    XCTAssertEqual(head, Array(0..<head.count), "the oldest lines kept form one unbroken run")
    XCTAssertGreaterThan(rig.heard.losses["rate"] ?? 0, 0)

    await rig.connection.close()
  }

  /// Catches worker reports that bypass the rate limit. A page that starts and ends workers
  /// without pause costs the app a message for each, so past the burst the reports are counted
  /// and not sent.
  func testAChurnOfWorkersIsRateLimitedAndCounted() async throws {
    let rig = try await rig()
    let churn = 400
    let before = rig.connection.ingressStats.accepted

    _ = try? await rig.frontend.evaluateJavaScript(
      """
      function send(method, params) {
        InspectorBackend.backendConnection.dispatch(JSON.stringify({
          method: "Target.dispatchMessageFromTarget",
          params: { targetId: \(jsString(rig.target)),
            message: JSON.stringify({ method: method, params: params }) } }));
      }
      for (var i = 0; i < \(churn); i++) {
        send("Worker.workerCreated", { workerId: "c" + i, url: "https://example.com/w.js" });
        send("Worker.workerTerminated", { workerId: "c" + i });
      }
      0
      """)

    let counted = await until { (rig.heard.losses["worker-rate"] ?? 0) > 0 }

    XCTAssertTrue(counted, "\(rig.heard.losses)")

    // The reports that must not be sent have no completion signal, so the count settles first.
    try await Task.sleep(for: .milliseconds(500))

    let posts = rig.connection.ingressStats.accepted - before

    XCTAssertLessThan(posts, 2 * churn, "every create and end reached the app")
    XCTAssertLessThanOrEqual(posts, InspectorLimits.eventBurst + 60)

    await rig.connection.close()
  }
}
