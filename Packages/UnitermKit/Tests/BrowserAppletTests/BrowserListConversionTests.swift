import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// Real WebKit against the rules the EasyList converter writes. The converter's own tests read its
/// bytes, and these load pages, so a rule WebKit reads another way than the converter means it
/// shows here.
@MainActor
final class BrowserListConversionTests: XCTestCase {
  private var folders: [URL] = []

  override func tearDown() async throws {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }

    folders = []
  }

  private func folder() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-conversion-test-\(UUID().uuidString)", directoryHint: .isDirectory)

    folders.append(url)

    return url
  }

  private func settle(_ catalog: ContentBlockingCatalog) async {
    await withCheckedContinuation { continuation in
      catalog.whenSettled { _ in continuation.resume() }
    }
  }

  private nonisolated static func handler() -> FixtureServer.Handler {
    { request in
      let parts = request.path.split(separator: "/").map(String.init)

      switch parts.first {
      case "page":
        return Pages.page(
          "page-\(parts.dropFirst().first ?? "x")",
          "<style>#gone{display:block}</style><p id=gone>text</p><img src=/ads/pic.png>")

      default:
        return Pages.page("Other")
      }
    }
  }

  private func harness(importing rules: String) async throws -> BrowserHarness {
    let catalog = ContentBlockingCatalog(directory: folder())

    catalog.start()
    await settle(catalog)
    try await catalog.importList(Data(rules.utf8), name: "Mine")

    return try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), hosting: .window, handler: Self.handler())
  }

  private func harness(texts: [String]) async throws -> BrowserHarness {
    let catalog = ContentBlockingCatalog(directory: folder(), converter: LibraryConverter())

    catalog.start()
    await settle(catalog)

    for (index, text) in texts.enumerated() {
      try await catalog.importList(
        Data(("[Adblock Plus 2.0]\n" + text).utf8), name: "List \(index)")
    }

    return try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), hosting: .window, handler: Self.handler())
  }

  private func display(_ harness: BrowserHarness) async -> String? {
    await harness.run("getComputedStyle(document.getElementById('gone')).display") as? String
  }

  /// Decides how the converter bounds a page exception that names no one host. A rule that cancels
  /// the earlier rules on the pages whose top address matches must lift blocks and hiding there,
  /// and leave every other page as it was. It is the last rule of the list, after the hiding.
  func testAnIgnoreRuleWithATopAddressLiftsBlocksAndHidingOnMatchingPagesOnly() async throws {
    let rules = """
      [{"trigger":{"url-filter":"/ads/"},"action":{"type":"block"}},
       {"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":"#gone"}},
       {"trigger":{"url-filter":".*","if-top-url":["/page/exempt"]},\
      "action":{"type":"ignore-previous-rules"}}]
      """

    let harness = try await harness(importing: rules)

    defer { harness.stop() }

    await harness.load("/page/exempt", expecting: "page-exempt")

    let exemptDisplay = await display(harness)

    XCTAssertEqual(harness.count("GET", "/ads/pic.png"), 1, "the exempt page's image was blocked")
    XCTAssertEqual(exemptDisplay, "block", "the exempt page's element was hidden")

    await harness.load("/page/other", expecting: "page-other")

    let otherDisplay = await display(harness)

    XCTAssertEqual(harness.count("GET", "/ads/pic.png"), 1, "the other page's image loaded")
    XCTAssertEqual(otherDisplay, "none", "the other page's element showed")
  }

  /// Catches filter text that converts and saves but never blocks a load.
  func testAnImportedFilterListBlocksTheNextLoadAndAnExceptionLiftsIt() async throws {
    let blocking = try await harness(texts: ["/ads/pic.png\n"])

    defer { blocking.stop() }

    await blocking.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocking.count("GET", "/ads/pic.png"), 0, "the listed image reached the server")

    let lifted = try await harness(texts: ["/ads/pic.png\n@@/ads/pic.png\n"])

    defer { lifted.stop() }

    await lifted.load("/page/a", expecting: "page-a")

    XCTAssertEqual(lifted.count("GET", "/ads/pic.png"), 1, "the exception did not lift the block")
  }

  /// Catches an exception WebKit cannot name that is dropped, which would leave a broader block
  /// active. The converter writes it for its whole pattern instead.
  func testAnExceptionWithADomainWebKitCannotMatchStillLiftsItsBlock() async throws {
    let harness = try await harness(texts: ["/ads/pic.png\n@@/ads/pic.png$domain=a.*|b.*\n"])

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(harness.count("GET", "/ads/pic.png"), 1)
  }

  /// Catches a page exception that names one page and not its whole host, and then lifts the rules
  /// on every page of the host, or on none.
  func testAPageExceptionThatNamesOnePageLiftsRulesOnThatPageOnly() async throws {
    let harness = try await harness(
      texts: ["/ads/pic.png\n@@||127.0.0.1^*/page/exempt$document\n"])

    defer { harness.stop() }

    await harness.load("/page/exempt", expecting: "page-exempt")

    XCTAssertEqual(harness.count("GET", "/ads/pic.png"), 1, "the exempt page's image was blocked")

    await harness.load("/page/other", expecting: "page-other")

    XCTAssertEqual(harness.count("GET", "/ads/pic.png"), 1, "the other page's image loaded")
  }

  /// Catches a cosmetic exception that takes an unrelated selector with it.
  func testACosmeticExceptionRemovesOnlyItsOwnSelector() async throws {
    let harness = try await harness(texts: ["###gone\n##.unrelated\n#@#.unrelated\n"])

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    let hidden = await display(harness)

    XCTAssertEqual(hidden, "none")
  }

  /// Catches an exception in one source that lifts a block from another source, which WebKit does
  /// not allow across lists.
  func testAnExceptionInOneSourceNeverLiftsABlockFromAnother() async throws {
    let harness = try await harness(texts: ["/ads/pic.png\n", "@@/ads/pic.png\n"])

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(harness.count("GET", "/ads/pic.png"), 0)
  }
}
