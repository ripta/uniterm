import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// Real WebKit against the page exceptions of an EasyList-style list. A page exception turns
/// features off for the pages whose address it names. `$generichide` turns off generic hiding,
/// `$elemhide` turns off all hiding, and only `$document` turns off blocking. Each case loads a
/// page, and the fixture server's log says whether the listed image was asked for.
///
/// A page address can hold another address in its query, and a host can start with the digits of
/// an address. Neither may switch blocking off.
@MainActor
final class BrowserPageExceptionTests: XCTestCase {

  private nonisolated static func handler() -> FixtureServer.Handler {
    { request in
      let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""

      switch path {
      case "/", "/page/a", "/page/exempt", "/page/other":
        return Pages.page(
          "loaded",
          "<style>#gone,#also{display:block}</style><p id=gone>text</p><p id=also>text</p>"
            + "<img src=/ads/pic.png>")

      case "/ads/pic.png":
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
          body: Data(repeating: 0, count: 8))

      default:
        return Pages.page("Other")
      }
    }
  }

  struct Outcome {
    var imageRequests: Int
    var generic: String?
    var specific: String?
    var href: String?
  }

  /// Loads `path` on `host` with the list made from `text`. The host `127.0.0.1` is the fixture
  /// server. Any other host is reached through a relay to it.
  private func visit(_ text: String, host: String = "127.0.0.1", path: String) async throws
    -> Outcome
  {
    let catalog = ContentBlockingCatalog(directory: folder(), converter: LibraryConverter())

    catalog.start()
    await settle(catalog)
    try await catalog.importList(Data(("[Adblock Plus 2.0]\n" + text).utf8), name: "Mine")

    let dataStore = WKWebsiteDataStore.nonPersistent()
    let harness = try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), dataStore: dataStore, hosting: .window,
      handler: Self.handler())

    defer { harness.stop() }

    var address = "http://127.0.0.1:\(harness.server.port)\(path)"
    var relay: ConnectRelay?

    if host != "127.0.0.1" {
      let started = try await ConnectRelay.start(forwardingTo: harness.server.port)

      started.configure(dataStore)
      relay = started
      address = "http://\(host)\(path)"
    }

    defer { relay?.stop() }

    harness.applet.submit(address: address)

    // CI once saw two loads through the relay never finish, with no state to read. The relay's
    // trace shows the step a tunnel stopped at, and the server's log shows whether the page or
    // its image was asked for.
    func state() -> String {
      let served = harness.server.requests.map { "\($0.method) \($0.path)" }

      return "title \(String(describing: harness.applet.title)), "
        + "loading \(harness.tab.isLoading), url \(String(describing: harness.tab.webView.url)), "
        + "error page \(harness.tab.errorPage != nil), posts \(harness.posts.map(\.text)), "
        + "served \(served), relay \(relay?.trace ?? [])"
    }

    await harness.host.until("the page finishes loading, with \(state())") {
      [applet = harness.applet] in
      applet.title == "loaded" && !applet.tab.isLoading
    }

    let generic = await harness.run("getComputedStyle(document.getElementById('gone')).display")
    let specific = await harness.run("getComputedStyle(document.getElementById('also')).display")
    let href = await harness.run("location.href")

    return Outcome(
      imageRequests: harness.count("GET", "/ads/pic.png"), generic: generic as? String,
      specific: specific as? String, href: href as? String)
  }

  private static let lists = "/ads/pic.png\n###gone\n127.0.0.1###also\n"

  /// Catches a hiding-only exception that lifts blocks on a page whose query holds the address
  /// it names. Any site could switch the blocker off for itself that way.
  func testAHidingOnlyExceptionNeverLiftsBlocksForAnAddressInTheQuery() async throws {
    let outcome = try await visit(
      Self.lists + "@@://localhost/$generichide\n", path: "/page/a?r=http://localhost/")

    XCTAssertEqual(outcome.imageRequests, 0, "the query switched blocking off")
    XCTAssertEqual(outcome.generic, "none", "the query lifted hiding too")
  }

  /// Catches the same lift for a host that only starts with the digits an exception names.
  func testAHidingOnlyExceptionNeverLiftsBlocksOnAHostThatStartsWithItsDigits() async throws {
    let outcome = try await visit(
      Self.lists + "@@://10.0.0.$generichide\n", host: "10.0.0.1.example.test", path: "/page/a")

    XCTAssertEqual(outcome.imageRequests, 0, "the longer host switched blocking off")
  }

  /// Catches a `$document` exception that a page switches on by naming the host in its userinfo.
  /// The address `http://optout.example:x@evil.example/` holds the host and a colon before the
  /// real host, so a prefix that allows it lifts every block there.
  func testADocumentExceptionNeverLiftsBlocksForAPageWhoseUserinfoNamesItsHost() async throws {
    let outcome = try await visit(
      Self.lists + "@@||optout.example^$document\n", host: "optout.example:x@evil.example.test",
      path: "/page/a")

    XCTAssertEqual(outcome.imageRequests, 0, "the userinfo switched blocking off")
  }

  /// Settles whether WebKit's address of a page can end at its host. The host expressions end the
  /// host at `/`, `?`, or `#`, so a bare host has to read with its path.
  func testWebKitWritesTheSlashAfterABareHost() async throws {
    let outcome = try await visit(Self.lists, path: "")

    XCTAssertEqual(outcome.href?.hasSuffix("/"), true, outcome.href ?? "no address")
  }

  /// Catches an exception that lifts what its options do not name. A loopback page keeps its
  /// blocks and its address-specific hiding, and loses only the generic hiding.
  func testAGenericHideExceptionOnAHostLiftsGenericHidingAndNothingElse() async throws {
    let outcome = try await visit(Self.lists + "@@||127.0.0.1^$generichide\n", path: "/page/a")

    XCTAssertEqual(outcome.imageRequests, 0, "the block was lifted")
    XCTAssertEqual(outcome.generic, "block", "the generic hiding stayed")
    XCTAssertEqual(outcome.specific, "none", "the specific hiding was lifted")
  }

  /// Catches an `$elemhide` exception on a host that stops short of its hiding, or one that
  /// reaches the blocks.
  func testAnElementHideExceptionOnAHostLiftsAllHidingAndNoBlocks() async throws {
    let outcome = try await visit(Self.lists + "@@||127.0.0.1^$elemhide\n", path: "/page/a")

    XCTAssertEqual(outcome.imageRequests, 0, "the block was lifted")
    XCTAssertEqual(outcome.generic, "block")
    XCTAssertEqual(outcome.specific, "block")
  }

  /// Catches a hiding-only exception by address that lifts the blocks of the page it names. The
  /// converter leaves such an exception out, so the page keeps its hiding and its blocks.
  func testAHidingOnlyExceptionByAddressLeavesTheBlocksAndTheHidingOfThePageItNames() async throws {
    for option in ["generichide", "elemhide"] {
      let outcome = try await visit(Self.lists + "@@://127.0.0.1$\(option)\n", path: "/page/a")

      XCTAssertEqual(outcome.imageRequests, 0, "\(option) lifted the block")
      XCTAssertEqual(outcome.generic, "none", option)
      XCTAssertEqual(outcome.specific, "none", option)
    }
  }

  /// Catches a `$document` exception that does not lift blocks on its own pages, and one that
  /// lifts them on a page whose query only holds its address.
  func testADocumentExceptionLiftsBlocksOnItsOwnPagesOnly() async throws {
    let text = Self.lists + "@@||127.0.0.1^$document\n"

    let own = try await visit(text, path: "/page/exempt")

    XCTAssertEqual(own.imageRequests, 1, "the exempt page's image was blocked")
    XCTAssertEqual(own.generic, "block", "the exempt page's hiding stayed")

    let other = try await visit(text, host: "10.0.0.1.example.test", path: "/page/other")

    XCTAssertEqual(other.imageRequests, 0, "another host's image loaded")

    let plain = try await visit(text, host: "ads.example.test", path: "/page/other")

    XCTAssertEqual(plain.imageRequests, 0, "a plain host lost its blocks")

    let query = try await visit(
      text, host: "ads.example.test", path: "/page/other?r=http://127.0.0.1/")

    XCTAssertEqual(query.imageRequests, 0, "a query switched blocking off")
  }
}
