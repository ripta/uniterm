import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A rule list never stops a page from loading as the top document. It stops what the page asks
/// for. The tests cover the first load and the later ones, since the lists stay installed in a tab
/// after the first load.
@MainActor
final class BrowserBlockingTopLevelTests: XCTestCase {
  private static let rules = Data(
    #"[{"trigger":{"url-filter":"/blocked/"},"action":{"type":"block"}}]"#.utf8)

  private var folders: [URL] = []

  override func tearDown() async throws {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }

    folders = []
  }

  private func folder() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-toplevel-test-\(UUID().uuidString)", directoryHint: .isDirectory)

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
          "<style>#gone{display:block}</style><p id=gone>text</p>"
            + "<iframe src=/blocked/frame></iframe>")

      case "opener":
        return Pages.page("opener", "<p>opener</p>")

      case "blocked":
        return Pages.page("blocked-\(parts.dropFirst().first ?? "x")", "<p>top</p>")

      default:
        return Pages.page("Other")
      }
    }
  }

  private func harness(_ catalog: ContentBlockingCatalog) async throws -> BrowserHarness {
    try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), hosting: .window, handler: Self.handler())
  }

  private func importedCatalog(_ rules: Data = BrowserBlockingTopLevelTests.rules)
    async throws -> ContentBlockingCatalog
  {
    let catalog = ContentBlockingCatalog(directory: folder())

    catalog.start()
    await settle(catalog)
    try await catalog.importList(rules, name: "Mine")

    return catalog
  }

  /// Catches a list that blocks a navigation to a matching address once it is installed in the
  /// tab. A bare rule matches the document type too, so the second load of a tab, such as a click
  /// on a link, would fail where the first load of the same address succeeds.
  func testAnImportedListNeverBlocksATopLevelNavigationOnTheFirstOrALaterLoad() async throws {
    let harness = try await harness(try await importedCatalog())

    defer { harness.stop() }

    await harness.load("/blocked/first", expecting: "blocked-first")
    await harness.load("/page/a", expecting: "page-a")
    await harness.load("/blocked/second", expecting: "blocked-second")

    XCTAssertEqual(harness.count("GET", "/blocked/first"), 1)
    XCTAssertEqual(harness.count("GET", "/blocked/second"), 1)
  }

  /// Catches a fix that exempts every document, which would let a matching page frame load.
  func testAFrameThatAMatchingRuleCoversIsStillBlocked() async throws {
    let harness = try await harness(try await importedCatalog())

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")
    await harness.load("/page/b", expecting: "page-b")

    XCTAssertEqual(
      harness.count("GET", "/blocked/frame"), 0, "the covered frame document was requested")
  }

  /// Catches an exemption that cancels the rules that hide elements. The page's address matches
  /// the exemption's trigger, so the rule has to leave hiding alone, or sit where it cannot reach it.
  func testHidingStillAppliesWithTheExemptionAdded() async throws {
    let rules = Data(
      ##"[{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":"#gone"}}]"##
        .utf8)
    let harness = try await harness(try await importedCatalog(rules))

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    let first = await harness.run("getComputedStyle(document.getElementById('gone')).display")

    XCTAssertEqual(first as? String, "none")

    await harness.load("/page/b", expecting: "page-b")

    let second = await harness.run("getComputedStyle(document.getElementById('gone')).display")

    XCTAssertEqual(second as? String, "none")
  }

  /// Catches an exemption that also frees a frame document that a typed rule names.
  func testARuleForChildFrameDocumentsStillBlocksTheFrame() async throws {
    let rules = Data(
      (#"[{"trigger":{"url-filter":"/blocked/","resource-type":["document"],"#
        + #""load-context":["child-frame"]},"action":{"type":"block"}}]"#).utf8)
    let harness = try await harness(try await importedCatalog(rules))

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")
    await harness.load("/page/b", expecting: "page-b")
    await harness.load("/blocked/top", expecting: "blocked-top")

    XCTAssertEqual(harness.count("GET", "/blocked/frame"), 0)
  }

  /// Catches a pop-up that a bare rule stops from loading. A pop-up is a new top document, so it
  /// follows the same rule.
  func testAPopUpToAMatchingAddressLoads() async throws {
    let harness = try await harness(try await importedCatalog())

    defer { harness.stop() }

    await harness.load("/opener", expecting: "opener")
    await harness.run("window.open('/blocked/pop')")
    await harness.host.until("the pop-up loads") {
      harness.applet.tabCount == 2 && harness.applet.title == "blocked-pop"
        && !harness.tab.isLoading
    }

    XCTAssertEqual(harness.count("GET", "/blocked/pop"), 1)
  }

  private func compiled(_ rules: String) throws -> [[String: Any]] {
    let validated = try ContentBlockingRules.validate(Data(rules.utf8))

    return try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(validated.text.utf8)) as? [[String: Any]])
  }

  private func kinds(_ rules: [[String: Any]]) -> [String] {
    rules.map { ($0["action"] as? [String: Any])?["type"] as? String ?? "?" }
  }

  /// Catches an exemption in the wrong place. It has to follow the last block, take hiding rules
  /// from before it along, and leave a list that blocks nothing alone.
  func testTheExemptionFollowsTheLastBlockAndMovesEarlierHidingAfterIt() throws {
    let block = #"{"trigger":{"url-filter":"a"},"action":{"type":"block"}}"#
    let hide =
      ##"{"trigger":{"url-filter":"b"},"action":{"type":"css-display-none","selector":"#x"}}"##
    let allow = #"{"trigger":{"url-filter":"c"},"action":{"type":"ignore-previous-rules"}}"#

    XCTAssertEqual(
      kinds(try compiled("[\(hide),\(block),\(allow),\(hide)]")),
      [
        "block", "ignore-previous-rules", "css-display-none", "ignore-previous-rules",
        "css-display-none",
      ])

    XCTAssertEqual(
      kinds(try compiled("[\(block),\(hide)]")),
      ["block", "ignore-previous-rules", "css-display-none"])

    XCTAssertEqual(
      kinds(try compiled("[\(hide),\(allow)]")), ["css-display-none", "ignore-previous-rules"])
  }

  func testTheSourceIsDescribedByItsOwnBytes() throws {
    let validated = try ContentBlockingRules.validate(Self.rules)

    XCTAssertEqual(validated.ruleCount, 1)
    XCTAssertEqual(validated.byteCount, Self.rules.count)
    XCTAssertEqual(validated.hash, ContentBlockingRules.hexDigest(of: Self.rules))
    XCTAssertEqual(try compiled(String(decoding: Self.rules, as: UTF8.self)).count, 2)
  }

  /// A copy compiled from other text is never reused.
  func testTheCompiledNameCarriesTheFormat() {
    let source = ContentBlockingSource(
      id: UUID(), name: "x", hash: String(repeating: "a", count: 64), byteCount: 1, ruleCount: 1,
      added: 0)

    XCTAssertTrue(source.compiledIdentifier.hasSuffix("-f\(ContentBlockingRules.compileFormat)"))
  }

  /// Catches a rewrite that reads and writes the rules again, which would change what a rule that
  /// repeats a key means to WebKit. Each rule has to reach the compile as the bytes it was written
  /// with, spaces and key order included.
  func testEachRuleKeepsItsOwnBytesInTheCompiledText() throws {
    let first = #"{ "trigger" : {"url-filter":"a"} ,"action":{"type":"block"} }"#
    let second =
      #"{"trigger":{"url-filter":"x"},"trigger":{"url-filter":"b,]\"{"},"action":{"type":"block"}}"#
    let hide =
      ##"{"trigger":{"url-filter":"c"},"action":{"type":"css-display-none","selector":"#h"}}"##

    let validated = try ContentBlockingRules.validate(
      Data("[ \(hide) , \(first),\n\(second) ]".utf8))

    XCTAssertEqual(
      validated.text,
      "[\(first),\(second),\(ContentBlockingRules.topDocumentExemption),\(hide)]")
  }
}
