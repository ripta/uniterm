import Foundation
import XCTest

@testable import QuestionForm

/// A 254-byte address: a 64-byte local part, an `@`, and a 189-byte domain.
let longestAddress =
  String(repeating: "l", count: 64) + "@"
  + [62, 62, 63].map { String(repeating: "d", count: $0) }.joined(separator: ".")

/// A URL of exactly `bytes` bytes.
func url(ofBytes bytes: Int) -> String {
  let start = "https://example.com/"

  return start + String(repeating: "a", count: bytes - start.utf8.count)
}

/// Proves what the two grammars accept and refuse, as tables of cases from RFC 5321's `Mailbox`
/// and RFC 3986's `URI`. The tables are the contract, so they hold the odd strings each grammar
/// takes too. It cannot prove that no other input is read wrongly.
final class AddressGrammarTests: XCTestCase {
  func testMailboxAccepts() {
    let cases = [
      "user@example.com", "a@b", "first.last+tag@sub.example.co", "user@1.2.3.4", "a-b@c-d.e",
      "!#$%&'*+-/=?^_`{|}~@example.com",
      // Quoted local parts, the empty one included.
      #""john doe"@example.com"#, #""a\"b"@example.com"#, #""a\\"@example.com"#,
      #""a@b"@example.com"#, #"""@example.com"#,
      // Address literals.
      "user@[192.168.0.1]", "user@[010.0.0.001]", "user@[IPv6:2001:db8::1]", "user@[IPv6:::1]",
      "user@[ipv6:::]", "user@[IPv6:1:2:3:4:5:6:7:8]", "user@[IPv6:1:2:3:4:5:6::]",
      "user@[IPv6:::ffff:192.0.2.1]", "user@[IPv6:1:2:3:4:5:6:192.0.2.1]",
      "user@[tag:content]", "user@[x-1:!a:b~]", "user@[IPv6x:zzz]",
      longestAddress,
    ]

    for text in cases { XCTAssertNil(MailboxGrammar.failure(in: text), text) }

    XCTAssertEqual(longestAddress.utf8.count, FormLimits.maxEmailAddressBytes)
  }

  func testMailboxRefuses() {
    let malformed = [
      "", "plainaddress", "@example.com", "user@", "a@b@c.com", "a..b@example.com",
      ".a@example.com", "a.@example.com", "user@-example.com", "user@example-.com",
      "user@exa_mple.com", "user@example..com", "user@example.com.", "user@.example.com",
      "user name@example.com", #""open@example.com"#, #""a"b@example.com"#, "\"a\tb\"@x.com",
      #""a\"@example.com"#, "a(c)@example.com",
      "user@[192.168.0.256]", "user@[192.168.0]", "user@[192.168.0.1.2]", "user@[]", "user@[",
      "user@[192.168.0.1", "user@[192.168.0.1]x", "user@[zzz]",
      "user@[IPv6:zzz]", "user@[IPv6:]", "user@[IPv6:1:2:3:4:5:6:7]",
      "user@[IPv6:1:2:3:4:5:6:7:8:9]", "user@[IPv6:1::2::3]", "user@[IPv6:12345::]",
      "user@[IPv6:1:2:3:4:5:6::7]", "user@[IPv6:1:2:3:4:5::192.0.2.1]", "user@[IPv6:1:]",
      "user@[IPv6::1]", "user@[IPv6::::1]", "user@[IPv6:::256.0.0.1]",
      "user@[tag:]", "user@[tag-:x]", "user@[:x]", "user@[t_g:x]", "user@[tag:a b]",
      "user@[tag:a]b]", "user@[tag:a\\b]",
      " user@example.com", "user@example.com ", "user@example.com\n", "<user@example.com>",
    ]

    for text in malformed {
      XCTAssertEqual(MailboxGrammar.failure(in: text), .malformed, text)
    }

    XCTAssertEqual(MailboxGrammar.failure(in: "\u{FC}ser@example.com"), .notASCII)
    XCTAssertEqual(MailboxGrammar.failure(in: "user@ex\u{E4}mple.com"), .notASCII)
    XCTAssertEqual(MailboxGrammar.failure(in: longestAddress + "d"), .tooLong)
    XCTAssertEqual(
      MailboxGrammar.failure(in: String(repeating: "l", count: 65) + "@example.com"),
      .localPartTooLong)

    // The quotes of a quoted local part are two of its 64 bytes.
    XCTAssertNil(MailboxGrammar.failure(in: "\"" + String(repeating: "l", count: 62) + "\"@x"))
    XCTAssertEqual(
      MailboxGrammar.failure(in: "\"" + String(repeating: "l", count: 63) + "\"@x"),
      .localPartTooLong)
  }

  func testURIAccepts() {
    let cases = [
      "https://example.com", "https://example.com/doc#s2",
      "http://user:pass@example.com:8080/a/b?x=1&y=2#frag", "https://example.com/a%20b",
      "HTTPS://EXAMPLE.COM/%C3%A9", "mailto:user@example.com", "urn:isbn:0451450523",
      "tel:+1-816-555-1212", "file:///etc/hosts", "data:text/plain,hi", "a+b-c.1:x",
      "http://[2001:db8::1]:80/", "http://[::1]", "http://[::ffff:192.0.2.1]/",
      "http://[v1.fe80:a]/", "http://[1:2:3:4:5:6::7]/", "http://[1:2:3:4:5::192.0.2.1]/",
      "https://example.com?", "https://example.com#", "https://example.com:",
      "https://example.com/?q=a/b?c#d/e?f", "https://@example.com", "x:/a//b",
      // Odd strings the grammar takes. It asks for a scheme and nothing more.
      "https://", "x:", "example.com:8080/path", "localhost:3000", "http://256.256.256.256/",
      "http://-_~!$&'()*+,;=/",
      url(ofBytes: FormLimits.maxURLAnswerBytes),
    ]

    for text in cases { XCTAssertNil(URIGrammar.failure(in: text), text) }
  }

  func testURIRefuses() {
    let noScheme = [
      "", "example.com", "www.example.com/path", "//example.com/x", "/relative", "://x",
      "1http://x", "ht tp://x", " https://example.com", "exa_mple:x",
    ]

    for text in noScheme { XCTAssertEqual(URIGrammar.failure(in: text), .noScheme, text) }

    let malformed = [
      "https://example.com/a b", "https://example.com/a%2", "https://example.com/a%",
      "https://example.com/a%zz", "https://example.com/#a#b", "https://example.com/a|b",
      "https://example.com/[x]", "https://example.com/?[", "https://example.com/#[",
      "https://example.com:80a/", "https://a@b@c/", "https://exa mple.com", "https://ex%zz/",
      "https://us[er@example.com/", "https://example.com ", "https://example.com/\nx",
      "https://example.com/\\", "https://<x>/",
      "http://[::1", "http://[::1]x/", "http://[]/", "http://a[::1]/", "http://[1::2::3]/",
      "http://[12345::]/", "http://[::256.0.0.1]/", "http://[::01.2.3.4]/",
      "http://[1:2:3:4:5:6:7]/", "http://[1:2:3:4:5:6:7::8]/", "http://[v.x]/",
      "http://[v1]/", "http://[v1.]/", "http://[vg.x]/", "http://[v1.a%20]/",
      "http://[IPv6:::1]/",
    ]

    for text in malformed { XCTAssertEqual(URIGrammar.failure(in: text), .malformed, text) }

    XCTAssertEqual(URIGrammar.failure(in: "https://example.com/\u{E9}"), .notASCII)
  }

  /// Inputs built to make a backtracking matcher try every split. Each is refused. The mailbox
  /// inputs stay within the address's length, so the scanner reads them rather than the length
  /// check.
  func testAdversarialInputsAreRefused() {
    for text in adversarialURLs {
      XCTAssertNotNil(URIGrammar.failure(in: text), String(text.prefix(12)))
    }

    for text in adversarialMailboxes {
      XCTAssertLessThanOrEqual(text.utf8.count, FormLimits.maxEmailAddressBytes)
      XCTAssertEqual(MailboxGrammar.failure(in: text), .malformed, String(text.prefix(80)))
    }
  }
}

/// Long inputs that are no URL.
let adversarialURLs = [
  "a@", "%", "[::::", "\"\\", "a.", "a-.", "::1.", "x:%%", "x://[", "x://@@", "a@[IPv6:1:",
].map { repeated($0, to: 4096) }

/// Short enough to be scanned. A 64-byte local part of the bytes the local part's rules turn on,
/// each before a plain domain, and a plain local part before domains of the bytes a domain's and a
/// literal's rules turn on.
let adversarialMailboxes =
  ["\"", "\\", ".", "@", "\"\\", "a.", "\".", ".\""].map { repeated($0, to: 64) + "@b" }
  + ["[", "]", ":", ".", "[:", "a.", "-.", "[IPv6:", "::", "[::."].flatMap {
    let local = String(repeating: "l", count: 64) + "@"

    return [local + repeated($0, to: 188), local + "[" + repeated($0, to: 187) + "\u{5B}"]
  }
  + ["[IPv6:" + repeated("1:", to: 180) + "]", "[" + repeated("1.", to: 180) + "]"].map {
    "l@" + $0
  }

private func repeated(_ unit: String, to count: Int) -> String {
  String(String(repeating: unit, count: count).prefix(count))
}
