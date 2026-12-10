import BrowserModel
import BrowserTestSupport
import Foundation
import XCTest

@testable import BrowserApplet

/// The live fetcher against a local server. Each test proves one thing the fetcher promises about a
/// server it does not trust. The server runs on the loopback address, so no request leaves the
/// machine. No test sleeps. A stalled server is released or dropped by the test.
final class BrowserSubscriptionFetchTests: XCTestCase {
  private static let list = Data(
    #"[{"trigger":{"url-filter":"/blocked/"},"action":{"type":"block"}}]"#.utf8)

  private func request(
    _ server: FixtureServer, _ path: String = "/list.json", etag: String? = nil,
    modified: String? = nil, maxBytes: Int = ContentBlockingBounds.maxListBytes
  ) -> SubscriptionRequest {
    SubscriptionRequest(
      url: server.url(path), etag: etag, modified: modified, maxBytes: maxBytes)
  }

  private func loopback() -> URLSessionContentFetcher {
    URLSessionContentFetcher(policy: .httpsOrLoopbackHTTP)
  }

  /// Catches a fetcher the system's transport rules would refuse on a loopback address. A plain
  /// http fixture is reached, so the debug and test policy can name it.
  func testTheLiveFetcherReachesALoopbackFixture() async throws {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(
        status: 200,
        headers: [("ETag", "\"v1\""), ("Last-Modified", "Mon, 01 Jan 2024 00:00:00 GMT")],
        body: Self.list)
    }

    defer { server.stop() }

    let response = try await loopback().fetch(request(server))

    XCTAssertEqual(response.status, 200)
    XCTAssertEqual(response.body, Self.list)
    XCTAssertEqual(response.etag, "\"v1\"")
    XCTAssertEqual(response.modified, "Mon, 01 Jan 2024 00:00:00 GMT")
  }

  /// Catches a request that drops the accepted version's validators, and a 304 that does not
  /// reach the caller as a 304.
  func testTheValidatorsGoOutAndANotModifiedAnswerComesBack() async throws {
    let server = try await FixtureServer.start { request in
      request.headers["if-none-match"] == "\"v1\""
        ? FixtureServer.Response(status: 304, headers: [("ETag", "\"v1\"")])
        : FixtureServer.Response(status: 200, body: Self.list)
    }

    defer { server.stop() }

    let response = try await loopback().fetch(
      request(server, etag: "\"v1\"", modified: "Mon, 01 Jan 2024 00:00:00 GMT"))

    XCTAssertEqual(response.status, 304)
    XCTAssertEqual(server.requests.first?.headers["if-none-match"], "\"v1\"")
    XCTAssertEqual(
      server.requests.first?.headers["if-modified-since"], "Mon, 01 Jan 2024 00:00:00 GMT")
  }

  /// Catches a server's retry delay that is dropped before the catalog can honor it.
  func testARetryDelayReachesTheCaller() async throws {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(status: 503, headers: [("Retry-After", "120")])
    }

    defer { server.stop() }

    let response = try await loopback().fetch(request(server))

    XCTAssertEqual(response.status, 503)
    XCTAssertEqual(response.retryAfter, "120")
  }

  /// Catches a production policy that sends a request to a plain http address. The server sees
  /// nothing.
  func testTheHttpsOnlyPolicyRefusesPlainHTTPBeforeSendingAnything() async throws {
    let server = try await FixtureServer.start()

    defer { server.stop() }

    do {
      _ = try await URLSessionContentFetcher(policy: .httpsOnly).fetch(request(server))

      XCTFail("a plain http address was fetched")
    } catch {
      guard case .refused = error else { return XCTFail("wrong error \(error)") }
    }

    XCTAssertEqual(server.requests.count, 0)
  }

  /// Catches a fetcher that trusts a certificate nothing vouches for. The server speaks TLS with a
  /// self-signed identity, and nothing here overrides trust.
  func testACertificateNoSystemTrustsIsRefused() async throws {
    let server = try await FixtureServer.start(mode: .tls) { _ in
      FixtureServer.Response(status: 200, body: Self.list)
    }

    defer { server.stop() }

    do {
      _ = try await URLSessionContentFetcher(policy: .httpsOnly).fetch(request(server))

      XCTFail("an untrusted certificate was accepted")
    } catch {
      guard case .failed = error else { return XCTFail("wrong error \(error)") }
    }

    XCTAssertEqual(server.requests.count, 0)
  }

  /// Catches a redirect to an address the policy refuses. The server redirects to a public http
  /// address, and the fetch ends with one request seen.
  func testARedirectThePolicyRefusesIsNotFollowed() async throws {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(
        status: 302, headers: [("Location", "http://example.invalid/list.json")])
    }

    defer { server.stop() }

    do {
      _ = try await loopback().fetch(request(server))

      XCTFail("the redirect was followed")
    } catch {
      guard case .refused = error else { return XCTFail("wrong error \(error)") }
    }

    XCTAssertEqual(server.requests.count, 1)
  }

  /// Catches a redirect chain with no end. Five hops are followed and the sixth is refused.
  func testAtMostFiveRedirectsAreFollowed() async throws {
    let server = try await FixtureServer.start { request in
      let hop = Int(request.path.dropFirst(4)) ?? 0

      return hop >= 5
        ? FixtureServer.Response(status: 200, body: Self.list)
        : FixtureServer.Response(status: 302, headers: [("Location", "/hop\(hop + 1)")])
    }

    defer { server.stop() }

    let reached = try await loopback().fetch(request(server, "/hop0"))

    XCTAssertEqual(reached.status, 200)

    let endless = try await FixtureServer.start { request in
      let hop = Int(request.path.dropFirst(4)) ?? 0

      return FixtureServer.Response(status: 302, headers: [("Location", "/hop\(hop + 1)")])
    }

    defer { endless.stop() }

    do {
      _ = try await loopback().fetch(request(endless, "/hop0"))

      XCTFail("an endless chain was followed")
    } catch {
      guard case .refused = error else { return XCTFail("wrong error \(error)") }
    }

    XCTAssertEqual(endless.requests.count, ContentBlockingBounds.maxRedirects + 1)
  }

  /// Catches a body that is read past the bound when the server says how big it is.
  func testABodyThatDeclaresMoreThanTheBoundIsRefused() async throws {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(status: 200, body: Data(repeating: 0x20, count: 4096))
    }

    defer { server.stop() }

    do {
      _ = try await loopback().fetch(request(server, maxBytes: 1024))

      XCTFail("an oversized body was accepted")
    } catch {
      XCTAssertEqual(error, .tooLarge)
    }
  }

  /// Catches a bound counted on the bytes on the wire. A body of 3 MiB of one byte compresses to a
  /// few kilobytes. The server declares only those, and the decoded bytes pass the 1 MiB bound.
  func testAGzipBodyIsCappedOnItsDecodedSize() async throws {
    let packed = Self.gzip(Data(repeating: 0x20, count: 3 * 1024 * 1024))

    XCTAssertLessThan(packed.count, 64 * 1024)

    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Encoding", "gzip")], body: packed)
    }

    defer { server.stop() }

    do {
      _ = try await loopback().fetch(request(server, maxBytes: 1024 * 1024))

      XCTFail("a decoded body past the bound was accepted")
    } catch {
      XCTAssertEqual(error, .tooLarge)
    }
  }

  /// Catches a session that keeps a cookie, answers a login challenge, or reads a cache. The server
  /// sets a cookie and allows caching, and then it asks for a login. The second request carries no
  /// cookie and reaches the server again. The login is never answered.
  func testNoCookieNoCredentialAndNoCacheSurviveAFetch() async throws {
    let server = try await FixtureServer.start { request in
      if request.path == "/login" {
        return FixtureServer.Response(
          status: 401, headers: [("WWW-Authenticate", "Basic realm=\"x\"")])
      }

      return FixtureServer.Response(
        status: 200,
        headers: [("Set-Cookie", "session=abc; Path=/"), ("Cache-Control", "max-age=3600")],
        body: Self.list)
    }

    defer { server.stop() }

    _ = try await loopback().fetch(request(server))
    _ = try await loopback().fetch(request(server))

    XCTAssertEqual(server.requests.count, 2, "the second fetch was answered from a cache")
    XCTAssertNil(server.requests[1].headers["cookie"])

    do {
      _ = try await loopback().fetch(request(server, "/login"))

      XCTFail("a login challenge was answered")
    } catch {}

    XCTAssertNil(server.requests.last?.headers["authorization"])
  }

  /// Catches a cancelled fetch that waits for a server that never answers. The test cancels the
  /// task once the server holds the request, and the fetch ends at once as cancelled.
  func testCancellingAFetchEndsItWhileTheServerStalls() async throws {
    let stall = FixtureServer.Hold()
    let arrived = expectation(description: "the server holds the request")

    let server = try await FixtureServer.start { _ in
      arrived.fulfill()

      return FixtureServer.Response(status: 200, body: Self.list, stall: stall)
    }

    defer {
      stall.abort()
      server.stop()
    }

    let fetcher = loopback()
    let target = request(server)

    let task = Task { () -> SubscriptionFetchError? in
      do throws(SubscriptionFetchError) {
        _ = try await fetcher.fetch(target)

        return nil
      } catch {
        return error
      }
    }

    await fulfillment(of: [arrived], timeout: 10)

    task.cancel()

    let outcome = await task.value

    XCTAssertEqual(outcome, .cancelled)
  }

  // MARK: Gzip

  /// A gzip stream of `data`, built from raw deflate, since Foundation writes no gzip header.
  static func gzip(_ data: Data) -> Data {
    let raw = try! (data as NSData).compressed(using: .zlib) as Data

    var out = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xFF])

    out.append(raw)

    for value in [crc32(data), UInt32(truncatingIfNeeded: data.count)] {
      for shift in stride(from: 0, to: 32, by: 8) {
        out.append(UInt8((value >> UInt32(shift)) & 0xFF))
      }
    }

    return out
  }

  private static let crcTable: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)

    for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }

    return value
  }

  private static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF

    for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }

    return crc ^ 0xFFFF_FFFF
  }
}
