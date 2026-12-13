import BrowserModel
import XCTest

/// Which web addresses name a host that resolves on this Mac, read as WebKit reads them. The
/// terminal's hover notice rests on it. Each row is a form the WHATWG host parser maps to a local
/// address, so a check of Foundation's host string, or of four decimal parts, misses it.
final class LocalHostClassifierTests: XCTestCase {
  /// Catches a short, numeric, octal, hex, encoded, full-width, or schemeless-slash form of a local
  /// address that gets no notice, and a mapped IPv6 form judged by its outer bits.
  func testEveryFormWebKitReadsAsALocalAddressIsLocal() {
    let rows: [(String, LocalHostKind)] = [
      ("http://127.1/", .loopback),
      ("http://2130706433/", .loopback),
      ("http://0x7f.1/", .loopback),
      ("http://0177.0.0.1/", .loopback),
      ("http://0x7F000001/", .loopback),
      ("http://127.0.0.1./", .loopback),
      ("http://%31%32%37.0.0.1/", .loopback),
      (
        "http://\u{FF11}\u{FF12}\u{FF17}\u{FF0E}\u{FF10}\u{FF0E}\u{FF10}\u{FF0E}\u{FF11}/",
        .loopback
      ),
      ("http://127\u{3002}0\u{3002}0\u{3002}1/", .loopback),
      ("http://127.0.0\u{AD}.1/", .loopback),
      ("http:127.1", .loopback),
      ("http:/127.1/", .loopback),
      ("http:\\\\127.1", .loopback),
      ("HTTP://LOCALHOST/", .loopback),
      ("http://localhost./", .loopback),
      ("http://a.localhost:8080/", .loopback),
      ("http://user:pass@127.1/", .loopback),
      ("http://example.com@127.1/", .loopback),
      ("http://[::1]:3000/", .loopback),
      ("http://[::ffff:127.0.0.1]/", .loopback),
      ("http://[::ffff:7f00:1]/", .loopback),
      ("http://[::127.0.0.1]/", .loopback),
      ("http://0.0.0.0/", .unspecified),
      ("http://0/", .unspecified),
      ("http://[::]/", .unspecified),
      ("http://169.254.1.1/", .linkLocal),
      ("http://[fe80::1]/", .linkLocal),
      ("http://10.0.0.1/", .privateRange),
      ("http://172.16.0.1/", .privateRange),
      ("http://172.31.255.255/", .privateRange),
      ("http://192.168.1.1/", .privateRange),
      ("http://100.64.0.1/", .privateRange),
      ("http://[::ffff:10.0.0.1]/", .privateRange),
      ("http://[fd00::1]/", .privateRange),
      ("http://[fec0::1]/", .privateRange),
      ("https://192.168.1.1:8443/path?q#f", .privateRange),
    ]

    for (address, kind) in rows {
      XCTAssertEqual(LocalHostClassifier.kind(ofWebAddress: address), kind, address)
    }
  }

  /// Catches an authority prefix that ends inside the host WebKit loads, or past it. The terminal's
  /// overlay never cuts this prefix, so a prefix that stops early would let a cut hide the host.
  /// The host ends where WebKit's does, after backslashes and userinfo too, and an address WebKit
  /// would first clean of spaces has no prefix.
  func testTheAuthorityPrefixEndsWhereWebKitsHostAndPortEnd() {
    let rows: [(String, String?)] = [
      (
        "https://accounts.example.com.attacker.example/a/b",
        "https://accounts.example.com.attacker.example"
      ),
      ("http://example.com:8080/x?q#f", "http://example.com:8080"),
      ("http://[::1]:3000/", "http://[::1]:3000"),
      ("http://example.com", "http://example.com"),
      ("http://example.com?q=/", "http://example.com"),
      ("http:127.1", "http:127.1"),
      ("http:\\\\a.example\\b", "http:\\\\a.example"),
      ("http://a.example%5C@b.example/x", "http://a.example%5C@b.example"),
      (" http://example.com/", nil),
      ("ftp://example.com/", nil),
    ]

    for (address, prefix) in rows {
      XCTAssertEqual(
        LocalHostClassifier.authorityPrefix(ofWebAddress: address), prefix, address.debugDescription
      )
    }
  }

  /// Catches a notice on a public host, or on a name that only starts or ends like a local one.
  func testPublicHostsAndLookalikeNamesAreNotLocal() {
    for address in [
      "http://172.32.0.1/", "http://172.15.255.255/", "http://100.128.0.1/", "http://8.8.8.8/",
      "https://example.com/", "http://127.0.0.1.example.com/", "http://localhost.example/",
      "http://mylocalhost/", "http://b\u{FC}cher.de/", "http://[2001:db8::1]/",
      "http://[64:ff9b::7f00:1]/", "http://[::ffff:8.8.8.8]/",
    ] {
      XCTAssertNil(LocalHostClassifier.kind(ofWebAddress: address), address)
    }
  }

  /// Catches a host this parser cannot read that passes as public. WebKit refuses these too, but
  /// where the two readings could part, the answer leans toward local.
  func testAHostThatCannotBeReadCountsAsLocal() {
    for address in [
      "http://256.0.0.1/", "http://1.2.3.4.5/", "http://08.0.0.1/", "http://example.123/",
      "http:///", "http://user@/", "http://[::1/", "http://[fe80::1%25en0]/", "http://%ff/",
      "http://\u{AD}/",
    ] {
      XCTAssertEqual(LocalHostClassifier.kind(ofWebAddress: address), .unreadable, address)
    }
  }

  /// Catches a classifier that judges an address of another scheme. Only web addresses load in
  /// the browser, so only they get a notice.
  func testOnlyWebAddressesAreJudged() {
    for address in [
      "file://localhost/etc/hosts", "ftp://127.0.0.1/", "127.0.0.1", "", "ssh://[::1]",
    ] {
      XCTAssertNil(LocalHostClassifier.kind(ofWebAddress: address), address)
    }
  }

  /// Catches credentials hidden where the terminal's overlay would not show them, including after
  /// backslashes that Foundation does not read as an authority.
  func testCredentialsAreFoundBeforeTheHost() {
    XCTAssertTrue(LocalHostClassifier.carriesCredentials("http://user@example.com/"))
    XCTAssertTrue(LocalHostClassifier.carriesCredentials("https://a:b@example.com:8443/"))
    XCTAssertTrue(LocalHostClassifier.carriesCredentials("http:\\\\trusted.example@evil.example/"))
    XCTAssertFalse(LocalHostClassifier.carriesCredentials("https://example.com/@user"))
    XCTAssertFalse(LocalHostClassifier.carriesCredentials("https://example.com/?to=a@b"))
    XCTAssertFalse(LocalHostClassifier.carriesCredentials("mailto:a@b.example"))
  }
}
