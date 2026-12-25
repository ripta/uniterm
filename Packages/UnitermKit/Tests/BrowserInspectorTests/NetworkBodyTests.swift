import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserInspector

/// How a response body travels: the size check before anything is sent, the decode in the
/// frontend, the chunks to the host, and the end of the transfer. Each test loads a real page from
/// a local server, so the bodies are WebKit's own and the server's request log shows whether any
/// body was fetched twice.
@MainActor
final class NetworkBodyTests: XCTestCase {
  private let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(
      available: [.inspectorConnection, .consoleEvents, .networkRead]))

  private final class Heard {
    var records: [NetworkRecord] = []

    func id(_ path: String) -> String? {
      records.first { $0.kind == .request && $0.url?.contains(path) == true }?.id
    }

    func finished(_ path: String) -> NetworkRecord? {
      guard let id = id(path) else { return nil }

      return records.first { $0.kind == .finished && $0.id == id }
    }
  }

  private struct Rig {
    var server: FixtureServer
    var fixture: InspectorFixture
    var session: InspectorTabSession
    var watch: NetworkWatch
    var heard: Heard
  }

  private func rig(
    timeouts: InspectorConnection.Timeouts = .init(), log: LinkLog? = nil,
    _ handler: @escaping @Sendable (FixtureServer.Request) -> FixtureServer.Response
  ) async throws -> Rig {
    let server = try await FixtureServer.start { request in
      request.path == "/" ? .html("<html><body>page</body></html>") : handler(request)
    }

    let fixture = InspectorFixture()

    await fixture.load(url: server.url("/"))

    let heard = Heard()
    let session = InspectorTabSession(
      view: fixture.webView, timeouts: timeouts, makeLink: log?.factory)
    let watch = try await NetworkWatch.start(
      on: fixture.webView, gate: gate, session: session, onRecord: { heard.records.append($0) },
      onLoss: { _, _ in }, onEnd: { _ in })

    return Rig(server: server, fixture: fixture, session: session, watch: watch, heard: heard)
  }

  private func finish(_ rig: Rig) async {
    await rig.watch.stop()
    rig.server.stop()
  }

  private func until(_ seconds: Double = 30, _ condition: @MainActor () async -> Bool) async -> Bool
  {
    let end = Date().addingTimeInterval(seconds)

    while Date() < end {
      if await condition() { return true }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return await condition()
  }

  /// Loads `path` from the page and waits for its end. Returns the request id.
  private func load(_ path: String, in rig: Rig) async throws -> String {
    _ = try await rig.fixture.webView.evaluateJavaScript(
      "fetch('\(path)').then(r => r.arrayBuffer()); 0")

    let ended = await until { rig.heard.finished(path) != nil }

    XCTAssertTrue(ended, "\(path) never finished")

    return try XCTUnwrap(rig.heard.id(path))
  }

  private func bodiesSent(_ rig: Rig) async throws -> Int {
    let session = try XCTUnwrap(rig.session.live?.session)
    let stats = try await session.client.deliver(["op": "stats"])

    return (stats["bodySends"] as? Int) ?? -1
  }

  private func hits(_ path: String, in rig: Rig) -> Int {
    rig.server.requests.filter { $0.path == path }.count
  }

  private static func pattern(_ count: Int) -> Data {
    var data = Data(count: count)

    for index in 0..<count { data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }

    return data
  }

  // MARK: Round trips

  /// Catches a body that changes on the way to the host. Text keeps its multibyte characters, and
  /// binary comes back byte for byte across several chunks, and neither is fetched from the
  /// server a second time.
  func testTextAndBinaryBodiesRoundTripByteForByte() async throws {
    let text = String(repeating: "héllo ☃ wörld\n", count: 8000)
    let binary = Self.pattern(100_003)
    let rig = try await rig { request in
      request.path == "/text"
        ? FixtureServer.Response(
          status: 200, headers: [("Content-Type", "text/plain; charset=utf-8")],
          body: Data(text.utf8))
        : FixtureServer.Response(
          status: 200, headers: [("Content-Type", "application/octet-stream")], body: binary)
    }

    let textID = try await load("/text", in: rig)
    let binaryID = try await load("/bin", in: rig)
    let textBody = try await rig.watch.body(of: textID)
    let binaryBody = try await rig.watch.body(of: binaryID)

    XCTAssertTrue(textBody.isText)
    XCTAssertEqual(textBody.data, Data(text.utf8))
    XCTAssertFalse(binaryBody.isText)
    XCTAssertEqual(binaryBody.data, binary)
    XCTAssertGreaterThan(binary.count, NetworkLimits.chunkBytes * 6, "the body spans chunks")

    XCTAssertEqual(hits("/text", in: rig), 1)
    XCTAssertEqual(hits("/bin", in: rig), 1)

    await finish(rig)
  }

  /// Catches a gzip body that arrives encoded, or one whose size the host reads from the wire. The
  /// frontend returns the decoded text.
  func testAGzipBodyArrivesDecoded() async throws {
    let text = String(repeating: "zip ", count: 20_000)
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain"), ("Content-Encoding", "gzip")],
        body: Gzip.encode(Data(text.utf8)))
    }

    let id = try await load("/gz", in: rig)
    let body = try await rig.watch.body(of: id)

    XCTAssertEqual(body.data, Data(text.utf8))

    await finish(rig)
  }

  // MARK: Limits

  /// Catches a limit that is off by one. A binary body of exactly the limit passes. A body one byte
  /// over is refused with no command sent, so WebKit never relays it.
  func testExactlyTheBinaryLimitPassesAndOneOverIsRefusedBeforeAnythingIsSent() async throws {
    let exact = Self.pattern(NetworkLimits.bodyBytes)
    let over = Self.pattern(NetworkLimits.bodyBytes + 1)
    let rig = try await rig { request in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "application/octet-stream")],
        body: request.path == "/exact" ? exact : over)
    }

    let exactID = try await load("/exact", in: rig)

    XCTAssertEqual(
      rig.heard.finished("/exact")?.size, NetworkLimits.bodyBytes,
      "the size is the bytes WebKit received, never WebKit's rounded decoded size")

    let body = try await rig.watch.body(of: exactID)

    XCTAssertEqual(body.data.count, NetworkLimits.bodyBytes)
    XCTAssertEqual(body.data, exact)

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 1)

    let overID = try await load("/over", in: rig)

    do {
      _ = try await rig.watch.body(of: overID)

      XCTFail("a body over the limit was fetched")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(
        error, .tooLarge(size: NetworkLimits.bodyBytes + 1, limit: NetworkLimits.bodyBytes))
    }

    let connection = try XCTUnwrap(rig.session.live)

    do {
      _ = try await connection.fetchBody(requestID: overID)

      XCTFail("the frontend let a body over the limit through")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error.name, "too-large", "the frontend checks the size too")
    }

    let afterRefusals = try await bodiesSent(rig)

    XCTAssertEqual(afterRefusals, sent, "a refused body sends no command")
    XCTAssertEqual(hits("/over", in: rig), 1)

    await finish(rig)
  }

  /// Catches a text limit that is not enforced, or that counts the wrong thing. Text of exactly
  /// the text limit passes and one byte over is refused before anything is sent.
  func testExactlyTheTextLimitPassesAndOneOverIsRefused() async throws {
    let exact = Data(repeating: 0x61, count: NetworkLimits.textBodyBytes)
    let over = Data(repeating: 0x61, count: NetworkLimits.textBodyBytes + 1)
    let rig = try await rig { request in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain")],
        body: request.path == "/exact" ? exact : over)
    }

    let exactID = try await load("/exact", in: rig)
    let body = try await rig.watch.body(of: exactID)

    XCTAssertEqual(body.data, exact)

    let overID = try await load("/over", in: rig)
    let connection = try XCTUnwrap(rig.session.live)
    let sent = try await bodiesSent(rig)

    do {
      _ = try await connection.fetchBody(requestID: overID)

      XCTFail("a text body over the limit was fetched")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error.name, "too-large")
    }

    let afterwards = try await bodiesSent(rig)

    XCTAssertEqual(afterwards, sent)

    await finish(rig)
  }

  /// Catches a size read from the wire. A small gzip body can decode to far more than its limit,
  /// and the check uses the decoded size before it sends the command.
  func testASmallGzipWithALargeDecodedSizeIsRefusedBeforeItIsSent() async throws {
    let decoded = Data(repeating: 0x61, count: 3 * 1024 * 1024)
    let encoded = Gzip.encode(decoded)
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain"), ("Content-Encoding", "gzip")],
        body: encoded)
    }

    XCTAssertLessThan(encoded.count, 16 * 1024)

    let id = try await load("/zip", in: rig)
    let connection = try XCTUnwrap(rig.session.live)

    do {
      _ = try await connection.fetchBody(requestID: id)

      XCTFail("a body past the limit once decoded was fetched")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error.name, "too-large")
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 0)
    XCTAssertEqual(hits("/zip", in: rig), 1)

    await finish(rig)
  }

  /// Catches a body read while the response is still arriving, which would be a partial body, or a
  /// request WebKit has not finished.
  func testAnUnfinishedResponseIsRefusedUntilItEnds() async throws {
    let hold = FixtureServer.Hold()
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain"), ("Content-Length", "10")],
        body: Data("abc".utf8), hold: hold, tail: Data("defghij".utf8))
    }

    _ = try await rig.fixture.webView.evaluateJavaScript("fetch('/slow').then(r => r.text()); 0")

    let started = await until { rig.heard.id("/slow") != nil }

    XCTAssertTrue(started)

    let id = try XCTUnwrap(rig.heard.id("/slow"))
    let connection = try XCTUnwrap(rig.session.live)

    do {
      _ = try await connection.fetchBody(requestID: id)

      XCTFail("an unfinished response was fetched")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error.name, "not-finished")
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 0)

    hold.release()

    let ended = await until { rig.heard.finished("/slow") != nil }

    XCTAssertTrue(ended)

    let body = try await rig.watch.body(of: id)

    XCTAssertEqual(body.data, Data("abcdefghij".utf8))

    await finish(rig)
  }

  /// Catches a size that passes the check and then grows when WebKit decodes the text. Latin-1
  /// text of 1.5 MiB is under the text limit on the wire and 3 MiB as UTF-8, so the frontend
  /// refuses it after decoding.
  func testALatin1BodyIsRefusedAfterItIsDecoded() async throws {
    let count = 1_572_864
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain; charset=iso-8859-1")],
        body: Data(repeating: 0xE9, count: count))
    }

    let id = try await load("/latin", in: rig)

    do {
      _ = try await rig.watch.body(of: id)

      XCTFail("a body that doubled past the limit was kept")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error.name, "too-large")
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 1, "the size could not tell, so the command went out once")
    XCTAssertEqual(hits("/latin", in: rig), 1)

    await finish(rig)
  }

  // MARK: Lifetime

  /// Catches a body the frontend keeps past its retention, and a fetch that goes back to the
  /// network when the body is gone. The retention is short here. A chunk read after it answers
  /// expired, and the server sees no second request.
  func testAnExpiredBodyIsGoneAndTheServerIsNeverAskedAgain() async throws {
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain")], body: Data("kept briefly".utf8))
    }

    let id = try await load("/brief", in: rig)
    let client = try XCTUnwrap(rig.session.live?.session?.client)
    let opened = try await client.deliver([
      "op": "body-open", "transfer": 41, "ref": id, "retentionMs": 150,
    ])

    XCTAssertEqual(opened["ok"] as? Bool, true)

    let ready = await until {
      let stats = try? await client.deliver(["op": "stats"])

      return (stats?["body"] as? String) == "ready"
    }

    _ = ready

    try await Task.sleep(for: .milliseconds(500))

    let late = try await client.deliver(["op": "body-chunk", "transfer": 41, "offset": 0])

    XCTAssertEqual(late["ok"] as? Bool, false)
    XCTAssertEqual(late["error"] as? String, "expired")
    XCTAssertEqual(hits("/brief", in: rig), 1)

    await finish(rig)
  }

  /// Catches two transfers at once on one tab, which would double what the host and the frontend
  /// hold.
  func testASecondTransferWhileOneRunsIsRefusedAsBusy() async throws {
    let big = Self.pattern(NetworkLimits.bodyBytes)
    let rig = try await rig { request in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "application/octet-stream")],
        body: request.path == "/big" ? big : Data("x".utf8))
    }

    let bigID = try await load("/big", in: rig)
    let smallID = try await load("/small", in: rig)
    let first = Task { try await rig.watch.body(of: bigID) }

    let running = await until(5) { rig.session.live?.session?.body != nil }

    XCTAssertTrue(running)

    do {
      _ = try await rig.watch.body(of: smallID)

      XCTFail("a second transfer started")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error, .busy)
    }

    let done = try await first.value

    XCTAssertEqual(done.data.count, NetworkLimits.bodyBytes)

    await finish(rig)
  }

  /// Catches a body read that never answers and holds the tab's one transfer slot forever. The
  /// frontend is told to open the body and then says nothing. The slot stays taken until the
  /// body timeout, the read fails as timed out, the slot is free, and the next read works.
  func testAReadThatNeverAnswersHoldsTheSlotUntilTheTimeoutThenFreesIt() async throws {
    var timeouts = InspectorConnection.Timeouts()

    timeouts.body = .milliseconds(600)

    let log = LinkLog()
    let rig = try await rig(timeouts: timeouts, log: log) { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain")], body: Data("after the hang".utf8))
    }

    let id = try await load("/hang", in: rig)
    let link = try XCTUnwrap(log.links.last)

    link.cannedAnswers["body-open"] = ["ok": true]

    let started = Date()
    let read = Task { try await rig.watch.body(of: id) }

    let held = await until(5) { rig.session.live?.session?.body != nil }

    XCTAssertTrue(held, "the transfer never took the slot")

    try await Task.sleep(for: .milliseconds(250))

    XCTAssertNotNil(rig.session.live?.session?.body, "the slot was freed before the timeout")
    XCTAssertTrue(
      rig.watch.bodyProgress?.contains("on the ready message, after 0 chunks") == true,
      "a stalled read does not name what it waits on: \(rig.watch.bodyProgress ?? "nil")")

    switch await read.result {
    case .success: XCTFail("a read that never answered succeeded")

    case .failure(let error):
      XCTAssertEqual(error as? NetworkBodyError, .timedOut)
    }

    XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.55)
    XCTAssertNil(rig.session.live?.session?.body, "the slot stays taken after the timeout")
    XCTAssertTrue(
      rig.watch.bodyProgress?.contains("on the ready message") == true
        && rig.watch.bodyProgress?.contains("then failed: timed-out") == true,
      "a failed read does not keep where it stopped: \(rig.watch.bodyProgress ?? "nil")")

    link.cannedAnswers = [:]

    let next = try await rig.watch.body(of: id)

    XCTAssertEqual(String(decoding: next.data, as: UTF8.self), "after the hang")

    await finish(rig)
  }

  /// Catches a request table that grows without bound, and a reference to an evicted request that
  /// still reads. The table holds 1,024 requests. The oldest is evicted, and a body of it is
  /// expired with no command sent.
  func testAnEvictedRequestIsExpiredAndSendsNothing() async throws {
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain")], body: Data("t".utf8))
    }

    let first = try await load("/t?i=0", in: rig)

    _ = try await rig.fixture.webView.evaluateJavaScript(
      "for (let i = 1; i <= 1100; i++) { fetch('/t?i=' + i) }; 0")

    let client = try XCTUnwrap(rig.session.live?.session?.client)

    let evicted = await until {
      let stats = try? await client.deliver(["op": "stats"])

      return ((stats?["evicted"] as? Int) ?? 0) >= 77
    }

    XCTAssertTrue(evicted)

    let stats = try await client.deliver(["op": "stats"])

    XCTAssertLessThanOrEqual((stats["tracked"] as? Int) ?? 0, NetworkLimits.requestsTracked)

    let connection = try XCTUnwrap(rig.session.live)

    do {
      _ = try await connection.fetchBody(requestID: first)

      XCTFail("an evicted request was fetched")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error, .expired)
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 0)

    await finish(rig)
  }

  // MARK: What WebKit returns, and what is known

  /// Catches a script served under a binary content type that takes the 8 MiB limit. WebKit returns
  /// a script as text whatever the page declared, and 3 MiB of control characters would relay at
  /// six times its size. Only a fetch or an XHR with a binary type may take the binary limit, so the
  /// script is refused before any command is sent. The same bytes in a fetch pass.
  func testAMislabeledScriptTakesTheTextLimitAndAMislabeledFetchStillMayNot() async throws {
    let bytes = Data(repeating: 0x01, count: 3 * 1024 * 1024)
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "image/png")], body: bytes)
    }

    _ = try await rig.fixture.webView.evaluateJavaScript(
      "var s = document.createElement('script'); s.src = '/evil.js'; document.head.appendChild(s); 0"
    )

    let scriptEnded = await until { rig.heard.finished("/evil.js") != nil }

    XCTAssertTrue(scriptEnded)

    let scriptID = try XCTUnwrap(rig.heard.id("/evil.js"))

    do {
      _ = try await rig.watch.body(of: scriptID)

      XCTFail("a mislabeled script took the binary limit")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(
        error, .tooLarge(size: bytes.count, limit: NetworkLimits.textBodyBytes))
    }

    let connection = try XCTUnwrap(rig.session.live)

    do {
      _ = try await connection.fetchBody(requestID: scriptID)

      XCTFail("the frontend let the mislabeled script through")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error.name, "too-large")
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 0, "a refused script sends no command")

    let fetchID = try await load("/evil.bin", in: rig)
    let fetched = try await rig.watch.body(of: fetchID)

    XCTAssertEqual(fetched.data, bytes)
    XCTAssertFalse(fetched.isText, "a fetch is encoded by its content type")

    await finish(rig)
  }

  /// Catches a size of zero that counts as known. A cached response can report no bytes received,
  /// so a zero is never trusted. A body of nothing is refused as unknown in size, both by the host's
  /// table and by the frontend, with no command sent.
  func testASizeOfZeroIsNotKnown() async throws {
    let rig = try await rig { _ in
      FixtureServer.Response(status: 200, headers: [("Content-Type", "text/plain")], body: Data())
    }

    let id = try await load("/empty", in: rig)

    XCTAssertEqual(rig.heard.finished("/empty")?.sizeKnown, false)

    do {
      _ = try await rig.watch.body(of: id)

      XCTFail("a size of zero was trusted")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error, .sizeUnknown)
    }

    let connection = try XCTUnwrap(rig.session.live)

    do {
      _ = try await connection.fetchBody(requestID: id)

      XCTFail("the frontend trusted a size of zero")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error, .sizeUnknown)
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 0)

    await finish(rig)
  }

  /// Catches a request table that survives a swap of the page target. Once the frontend has
  /// replaced the target after a cross-site navigation, it holds none of the old page's requests, so
  /// a read of one is expired and no command is sent.
  func testARequestOfAnOldTargetIsExpiredAfterACrossSiteSwap() async throws {
    let rig = try await rig { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/plain")], body: Data("old".utf8))
    }

    let id = try await load("/old", in: rig)
    let other = URL(string: "http://localhost:\(rig.server.url("/").port ?? 0)/other")!
    let connection = try XCTUnwrap(rig.session.live)
    let old = try XCTUnwrap(connection.targetID)

    await rig.fixture.load(url: other)

    // The navigation finishes before the frontend hears that the page target was replaced. A read
    // in that gap still finds the old request and sends its command to the old target.
    let replaced = await until {
      connection.state == .ready && connection.targetID != nil && connection.targetID != old
    }

    XCTAssertTrue(replaced, "the new page target was never validated: \(connection.state)")

    do {
      _ = try await connection.fetchBody(requestID: id)

      XCTFail("the old page's body was read after its target was replaced")
    } catch let error as NetworkBodyError {
      XCTAssertEqual(error, .expired)
    }

    let sent = try await bodiesSent(rig)

    XCTAssertEqual(sent, 0)

    await finish(rig)
  }
}
