import Darwin
import SourceAccess
import XCTest

@testable import TerminalApplet

/// The rules that decide what a click on terminal text may open. A program chose the text, so
/// every rule here is about refusing a path that is not exactly the file the user was shown.
final class TerminalLinkTargetTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appending(path: "uniterm-links-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  // MARK: Classification

  /// Catches an absolute path or a local file link that a click would refuse, and a file link
  /// whose percent escapes are not decoded before the path is compared.
  func testAnAbsolutePathAndALocalFileLinkOpenAsTheirDecodedPath() {
    XCTAssertEqual(TerminalLinkTarget.classify("/Users/me/a.txt"), .file("/Users/me/a.txt"))
    XCTAssertEqual(TerminalLinkTarget.classify("file:///Users/me/a.txt"), .file("/Users/me/a.txt"))
    XCTAssertEqual(TerminalLinkTarget.classify("FILE:///Users/me/a.txt"), .file("/Users/me/a.txt"))
    XCTAssertEqual(
      TerminalLinkTarget.classify("file://localhost/Users/me/a.txt"), .file("/Users/me/a.txt"))
    XCTAssertEqual(
      TerminalLinkTarget.classify("file://LocalHost/Users/me/a.txt"), .file("/Users/me/a.txt"))
    XCTAssertEqual(
      TerminalLinkTarget.classify("file:///Users/me/My%20Notes%20%C3%A9.txt"),
      .file("/Users/me/My Notes \u{E9}.txt"))
  }

  /// Catches a file link that names another host reaching a local file of the same path. The host
  /// is compared after the scheme, and an address is not the local host.
  func testAFileLinkNamingAnotherHostIsRefused() {
    for text in [
      "file://server.example/Users/me/a.txt", "file://127.0.0.1/Users/me/a.txt",
      "file://[::1]/Users/me/a.txt", "file://localhost.example/a", "file://host:22/a",
    ] {
      let target = TerminalLinkTarget.classify(text)
      XCTAssertTrue(
        target == .refused(.otherHost) || target == .refused(.notPlain), "\(text): \(target)")
    }

    XCTAssertEqual(
      TerminalLinkTarget.classify("file://server.example/Users/me/a.txt"), .refused(.otherHost))
  }

  /// Catches a relative path, a home path, and a variable path that a click would join to some
  /// directory. The text may come from a remote `ls` or from before a `cd`.
  func testARelativePathIsRefused() {
    for text in [
      "notes.txt", "./notes.txt", "../notes.txt", "src/notes.txt", "~/notes.txt", "~",
      "$HOME/notes.txt", "file:notes.txt",
    ] {
      XCTAssertEqual(TerminalLinkTarget.classify(text), .refused(.relative), text)
    }
  }

  /// Catches a scheme filter that opens more than web addresses and files, or fewer. A program
  /// printed the text, and any other scheme would start another app. `http` and `https` in any
  /// case open as web links, and `file:` opens as a path.
  func testTheSchemeFilterOpensOnlyWebAddressesAndFiles() throws {
    for text in [
      "https://example.com/a.txt", "http://example.com", "HTTPS://example.com/x",
      "http://127.0.0.1:8080/a?q=1#f",
    ] {
      let url = try XCTUnwrap(URL(string: text))
      XCTAssertEqual(TerminalLinkTarget.classify(text), .web(url), text)
    }

    XCTAssertEqual(TerminalLinkTarget.classify("file:///Users/me/a.txt"), .file("/Users/me/a.txt"))

    for text in [
      "ssh://host/path", "mailto:a@b.example", "ftp://host/a", "javascript:alert(1)",
      "data:text/html,x", "about:blank", "vscode://file/a", "",
    ] {
      XCTAssertEqual(TerminalLinkTarget.classify(text), .notAFile, text)
    }
  }

  /// Catches a web address that opens with a user name before its host, or with text the overlay
  /// would show as something else. `trusted.example@evil.example` reads as the first host and
  /// loads the second, and a middle-cut overlay could hide which one follows.
  func testAWebAddressTheOverlayCouldNotShowAsItIsIsRefused() {
    for text in [
      "https://user@example.com/", "https://a:b@example.com/",
      "http:\\\\trusted.example@evil.example/",
      "https://example.com/a\u{202E}b", "https://example.com/a\u{200B}b",
      "https://example.com/\u{7}",
    ] {
      XCTAssertEqual(
        TerminalLinkTarget.classify(text), .refused(.notPlainAddress), text.debugDescription)
    }
  }

  /// Catches an overlay that shows text other than the address the window receives. Foundation
  /// encodes a non-ASCII host and a space, and the target carries the encoded form.
  func testAWebAddressIsTheFormTheWindowReceives() {
    guard case .web(let url) = TerminalLinkTarget.classify("http://b\u{FC}cher.example/a b") else {
      return XCTFail("a printable web address was not a web link")
    }

    XCTAssertEqual(url.absoluteString, "http://xn--bcher-kva.example/a%20b")
  }

  /// Catches text that would show as another path in the overlay. Control and format characters
  /// hide or reorder text, a query or fragment is not part of a path, and a decoded control
  /// character is no better than a typed one.
  func testTextThatCouldShowAsAnotherPathIsRefused() {
    for text in [
      "/Users/me/a\u{0}b", "/Users/me/a\nb", "/Users/me/a\u{202E}txt.exe", "/Users/me/a\u{200B}b",
      "/Users/me/a\u{2028}b", "file:///Users/me/a.txt?x=1", "file:///Users/me/a.txt#L10",
      "file:///Users/me/a%0Ab", "file:///Users/me/a%E2%80%AEb", "file://user@localhost/a",
    ] {
      XCTAssertEqual(TerminalLinkTarget.classify(text), .refused(.notPlain), text.debugDescription)
    }
  }

  // MARK: Normalization

  /// Catches a comparison that treats `/tmp` and `/private/tmp` as different files. The system
  /// reports the real path under `/private` for all three aliases.
  func testThePrivateAliasesNormalizeToTheirTargets() {
    XCTAssertEqual(PrivateAliases.expanded("/tmp/a"), "/private/tmp/a")
    XCTAssertEqual(PrivateAliases.expanded("/var/folders/x"), "/private/var/folders/x")
    XCTAssertEqual(PrivateAliases.expanded("/etc/hosts"), "/private/etc/hosts")
    XCTAssertEqual(PrivateAliases.expanded("/tmp"), "/private/tmp")
    XCTAssertEqual(PrivateAliases.expanded("/private/tmp/a"), "/private/tmp/a")
    XCTAssertEqual(PrivateAliases.expanded("/tmp/dir/"), "/private/tmp/dir")
    XCTAssertEqual(PrivateAliases.expanded("/"), "/")
  }

  /// Catches a prefix match that rewrites `/tmpfiles` or `/variable` as an alias.
  func testANameThatOnlyStartsLikeAnAliasIsLeftAlone() {
    XCTAssertEqual(PrivateAliases.expanded("/tmpfiles/a"), "/tmpfiles/a")
    XCTAssertEqual(PrivateAliases.expanded("/variable"), "/variable")
    XCTAssertEqual(PrivateAliases.expanded("/Users/me/tmp/a"), "/Users/me/tmp/a")
  }

  /// Catches a click on a name in `/` that starts with a combining mark refused as a relative path.
  func testAMarkedNameInTheRootIsNotARelativePath() {
    XCTAssertEqual(TerminalLinkTarget.classify("/\u{301}x"), .file("/\u{301}x"))
    XCTAssertEqual(TerminalLinkTarget.classify("file:///%CC%81x"), .file("/\u{301}x"))
  }

  /// Catches an alias followed by a marked name left outside `/private`, and a trailing slash that
  /// stays, or takes its neighbor with it, after a name that ends in U+0600.
  func testAnAliasAndATrailingSlashAreReadAtTheSlashByte() {
    XCTAssertEqual(
      Array(PrivateAliases.expanded("/tmp/\u{301}x").utf8), Array("/private/tmp/\u{301}x".utf8))
    XCTAssertEqual(Array(PrivateAliases.expanded("/a/b\u{600}/").utf8), Array("/a/b\u{600}".utf8))
  }
}
