import XCTest

@testable import BrowserApplet

/// The rules for which cookies an origin sees and which a write may make, proved without a page.
/// WebKit's own cookie store stores a cookie for `com` or for any host, so these rules are the only
/// guard. Every host name here is synthetic.
final class CookieRulesTests: XCTestCase {
  private func origin(_ text: String) throws -> CookieOrigin {
    try XCTUnwrap(CookieOrigin(text: text), text)
  }

  private func cookie(_ draft: CookieDraft, at text: String) throws -> HTTPCookie {
    try CookieRules.cookie(for: draft, at: try origin(text))
  }

  private func refusal(_ draft: CookieDraft, at text: String) throws -> String? {
    do {
      _ = try cookie(draft, at: text)

      return nil
    } catch let failure as CookieRefusal {
      return failure.message
    }
  }

  private let draft = CookieDraft(name: "n", value: "v")

  // MARK: Origins

  /// Catches an origin that treats another scheme as loaded, or two spellings of one origin as
  /// two. Only http and https have one, a default port is filled in, case and a trailing dot fold,
  /// and an address with a user name has none.
  func testAnOriginIsSchemeHostAndPortAndOnlyHttpHasOne() throws {
    XCTAssertEqual(try origin("https://A.Test./x?y"), try origin("https://a.test:443/"))
    XCTAssertEqual(try origin("http://a.test").port, 80)
    XCTAssertNotEqual(try origin("http://a.test"), try origin("https://a.test"))
    XCTAssertNotEqual(try origin("http://a.test:8080"), try origin("http://a.test"))

    for text in [
      "about:blank", "file:///tmp/x", "ftp://a.test/", "https://u:p@a.test/", "a.test", "",
    ] {
      XCTAssertNil(CookieOrigin(text: text), text)
    }
  }

  // MARK: Matching

  /// Catches a domain match that takes a longer host name for a subdomain, or that lets an address
  /// share a cookie with another address. RFC 6265 section 5.1.3 needs a dot before the suffix, and
  /// never matches an address by suffix.
  func testDomainMatchingNeedsADotBoundaryAndNeverMatchesAnAddressBySuffix() {
    let cases: [(host: String, domain: String, matches: Bool)] = [
      ("a.test", "a.test", true), ("www.a.test", "a.test", true), ("x.y.a.test", "a.test", true),
      ("nota.test", "a.test", false), ("a.test", "www.a.test", false), ("a.test", "test", true),
      ("127.0.0.1", "127.0.0.1", true), ("127.0.0.1", "0.0.1", false), ("::1", "1", false),
    ]

    for item in cases {
      XCTAssertEqual(
        CookieRules.domainMatches(host: item.host, domain: item.domain), item.matches,
        "\(item.host) in \(item.domain)")
    }
  }

  /// Catches a read that returns a cookie the origin would not send. A host-only cookie meets only
  /// its own host, a domain cookie meets the host and its subdomains, and a secure cookie never
  /// meets an http origin.
  func testAnOriginSeesHostOnlyDomainAndSecureCookiesAsABrowserWouldSend() throws {
    func made(_ domain: String, secure: Bool = false) throws -> HTTPCookie {
      var properties: [HTTPCookiePropertyKey: Any] = [
        .name: "n", .value: "v", .path: "/", .domain: domain,
      ]

      if secure { properties[.secure] = "TRUE" }

      return try XCTUnwrap(HTTPCookie(properties: properties))
    }

    let www = try origin("https://www.a.test")

    XCTAssertTrue(CookieRules.applies(try made("www.a.test"), to: www))
    XCTAssertFalse(
      CookieRules.applies(try made("a.test"), to: www), "a host-only cookie of a parent")
    XCTAssertTrue(CookieRules.applies(try made(".a.test"), to: www))
    XCTAssertFalse(CookieRules.applies(try made(".www.a.test"), to: try origin("https://a.test")))
    XCTAssertFalse(CookieRules.applies(try made(".b.test"), to: www))
    XCTAssertTrue(CookieRules.applies(try made(".a.test", secure: true), to: www))
    XCTAssertFalse(
      CookieRules.applies(try made(".a.test", secure: true), to: try origin("http://www.a.test")))
  }

  // MARK: Domain

  /// Catches a write with no domain that reaches beyond its host. The cookie is host-only, with the
  /// path / unless one is given.
  func testAWriteWithNoDomainBelongsToTheHostAlone() throws {
    let made = try cookie(draft, at: "https://www.a.test")

    XCTAssertEqual(made.domain, "www.a.test")
    XCTAssertEqual(made.path, "/")
    XCTAssertFalse(made.domain.hasPrefix("."), "a leading dot would reach every subdomain")
  }

  /// Catches a write that names a domain. A domain cookie reaches the host's subdomains, and a
  /// parent's reaches the host's siblings, so every domain is refused with the same error: a
  /// parent, the host itself, a sibling, a public suffix, an address, and an empty one. The text
  /// says to leave the domain out.
  func testAWriteThatNamesAnyDomainIsRefused() throws {
    let host = "https://www.a.test"

    for attribute in [
      "a.test", ".a.test", "www.a.test", "b.a.test", "other.test", "com", "co.uk", "", "localhost",
    ] {
      var named = draft

      named.domain = attribute

      let message = try XCTUnwrap(try refusal(named, at: host), "\(attribute)")

      XCTAssertTrue(message.contains("not loaded"), "\(attribute): \(message)")
      XCTAssertTrue(message.contains("Leave domain out"), "\(attribute): \(message)")
    }

    var address = draft

    address.domain = "127.0.0.1"

    XCTAssertNotNil(try refusal(address, at: "http://127.0.0.1"), "an address names itself too")
    XCTAssertFalse(try cookie(draft, at: host).domain.hasPrefix("."), "host-only, never a domain")
  }

  // MARK: Fields

  /// Catches a write that lets a name or value break the cookie header it is sent in. A name takes
  /// no separator, space, or control character, a value takes no semicolon, newline, or non-ASCII
  /// byte, and the pair stays within the size RFC 6265bis sets.
  func testANameAndValueThatCouldBreakTheHeaderAreRefused() throws {
    for name in ["", "a b", "a;b", "a=b", "a,b", "a\nb", "é", "a\"b", "a(b"] {
      XCTAssertNotNil(try refusal(CookieDraft(name: name, value: "v"), at: "https://a.test"), name)
    }

    for value in ["a;b", "a\nb", "a\rb", "é", "a\u{7F}b"] {
      XCTAssertNotNil(
        try refusal(CookieDraft(name: "n", value: value), at: "https://a.test"), value)
    }

    XCTAssertNil(try refusal(CookieDraft(name: "n_1-x", value: ""), at: "https://a.test"))
    XCTAssertNil(try refusal(CookieDraft(name: "n", value: "a b=c,d"), at: "https://a.test"))
    XCTAssertNotNil(
      try refusal(
        CookieDraft(
          name: String(repeating: "n", count: 200), value: String(repeating: "v", count: 4000)),
        at: "https://a.test"))
  }

  /// Catches a secure cookie set from an origin that cannot keep it secret, and a path that is not
  /// a path. A secure write needs https, and a path starts with a slash and takes no semicolon.
  func testASecureCookieNeedsHttpsAndAPathNeedsASlash() throws {
    var secure = draft

    secure.secure = true

    XCTAssertNotNil(try refusal(secure, at: "http://a.test"))
    XCTAssertTrue(try cookie(secure, at: "https://a.test").isSecure)

    for path in ["x", "/a;b", "/\n"] {
      var named = draft

      named.path = path

      XCTAssertNotNil(try refusal(named, at: "https://a.test"), path)
    }

    var named = draft

    named.path = "/app"
    named.httpOnly = true
    named.sameSite = "strict"
    named.expires = Date().addingTimeInterval(86_400)

    let made = try cookie(named, at: "https://a.test")

    XCTAssertEqual(made.path, "/app")
    XCTAssertTrue(made.isHTTPOnly)
    XCTAssertEqual(made.sameSitePolicy, .sameSiteStrict)
    XCTAssertEqual(
      try XCTUnwrap(made.expiresDate?.timeIntervalSince1970), named.expires!.timeIntervalSince1970,
      accuracy: 1)

    named.expires = Date().addingTimeInterval(-1)

    XCTAssertNotNil(try refusal(named, at: "https://a.test"), "an expiry in the past")
  }
}
