import BrowserModel
import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserApplet

/// The starter list as the catalog's built-in source, and the exact asset the app ships. The
/// catalog's rules are tested with a small list of the test's own, since they do not depend on the
/// content. The asset's rules are tested through a web view with the real file.
@MainActor
final class BrowserStarterListTests: XCTestCase {
  private static let fakeID = UUID(uuidString: "00000000-0000-4000-8000-0000000000aa")!

  private var folders: [URL] = []

  override func tearDown() async throws {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }

    folders = []
  }

  private func folder() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-starter-test-\(UUID().uuidString)", directoryHint: .isDirectory)

    folders.append(url)

    return url
  }

  private func settle(_ catalog: ContentBlockingCatalog) async {
    await withCheckedContinuation { continuation in
      catalog.whenSettled { _ in continuation.resume() }
    }
  }

  private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var failing = false

    var reads: Int {
      lock.lock()
      defer { lock.unlock() }

      return count
    }

    func note() throws {
      lock.lock()
      defer { lock.unlock() }

      count += 1

      if failing { throw ContentBlockingError.unreadable("the starter list is gone") }
    }

    func fail(_ value: Bool) {
      lock.lock()
      failing = value
      lock.unlock()
    }
  }

  /// A small built-in list that blocks `/starter-blocked/`. The record's hash is the list's own, as
  /// the shipped sidecar's is.
  private func builtIn(
    blocking path: String = "/starter-blocked/", id: UUID = fakeID, bytes: Int? = nil,
    reads: Reads = Reads()
  ) -> ContentBlockingCatalog.BuiltIn {
    let data = Data(
      #"[{"trigger":{"url-filter":"\#(path)"},"action":{"type":"block"}}]"#.utf8)

    let source = ContentBlockingSource(
      id: id, name: "Starter", hash: ContentBlockingRules.hexDigest(of: data),
      byteCount: bytes ?? data.count, ruleCount: 1, added: 0)

    return ContentBlockingCatalog.BuiltIn(
      source: source,
      read: {
        try reads.note()

        return data
      })
  }

  private func importedList(_ index: Int) -> Data {
    Data(#"[{"trigger":{"url-filter":"/imported-\#(index)/"},"action":{"type":"block"}}]"#.utf8)
  }

  private func compiledIdentifiers(in directory: URL) async throws -> [String] {
    let store = try XCTUnwrap(
      WKContentRuleListStore(
        url: directory.appending(path: "Compiled", directoryHint: .isDirectory)))

    return (await store.availableIdentifiers() ?? []).sorted()
  }

  // MARK: The catalog's built-in source

  func testTheBuiltInListComesFirstAndIsPublishedBeforeTheUsersLists() async throws {
    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: builtIn())

    catalog.start()
    await settle(catalog)

    let imported = try await catalog.importList(importedList(1), name: "Mine")

    XCTAssertEqual(catalog.rows.map(\.source.name), ["Starter", "Mine"])
    XCTAssertEqual(catalog.rows.map(\.isBuiltIn), [true, false])
    XCTAssertEqual(catalog.rows.map(\.status), [.ready, .ready])
    XCTAssertEqual(catalog.published.lists.count, 2)
    XCTAssertEqual(catalog.published.lists.first?.identifier, builtIn().source.compiledIdentifier)
    XCTAssertEqual(catalog.published.lists.last?.identifier, imported.compiledIdentifier)
  }

  func testTheBuiltInListIsNeverWrittenToTheCatalogFile() async throws {
    let directory = folder()
    let catalog = ContentBlockingCatalog(directory: directory, builtIn: builtIn())

    catalog.start()
    await settle(catalog)
    try await catalog.importList(importedList(1), name: "Mine")

    let file = try Data(contentsOf: directory.appending(path: "catalog.json"))
    let text = String(decoding: file, as: UTF8.self)

    XCTAssertTrue(text.contains("Mine"))
    XCTAssertFalse(text.contains(Self.fakeID.uuidString.lowercased()))
    XCTAssertFalse(text.contains("Starter"))
  }

  func testTheBuiltInListCannotBeRemoved() async throws {
    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: builtIn())

    catalog.start()
    await settle(catalog)

    do {
      try await catalog.remove(Self.fakeID)
      XCTFail("the starter list was removed")
    } catch {
      XCTAssertEqual(error, .builtInList)
    }

    XCTAssertEqual(catalog.rows.count, 1)
    XCTAssertEqual(catalog.published.lists.count, 1)
  }

  func testAFullCatalogCountsTheBuiltInList() async throws {
    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: builtIn())

    catalog.start()
    await settle(catalog)

    for index in 1...(ContentBlockingBounds.maxSources - 1) {
      try await catalog.importList(importedList(index), name: "List \(index)")
    }

    XCTAssertEqual(catalog.rows.count, ContentBlockingBounds.maxSources)

    do {
      try await catalog.importList(importedList(99), name: "One too many")
      XCTFail("the catalog took a seventeenth source")
    } catch {
      guard case .catalogFull = error else { return XCTFail("\(error)") }
    }

    XCTAssertEqual(catalog.rows.count, ContentBlockingBounds.maxSources)
  }

  func testTheBuiltInListsBytesCountTowardTheTotal() async throws {
    let spaces = Data(repeating: 0x20, count: 2 * 1024 * 1024)
    let large = ContentBlockingBounds.maxTotalBytes - 1024 * 1024

    let withStarter = ContentBlockingCatalog(
      directory: folder(), builtIn: builtIn(bytes: large))

    withStarter.start()
    await settle(withStarter)

    do {
      try await withStarter.importList(spaces, name: "Too much")
      XCTFail("the import fit")
    } catch {
      guard case .catalogFull = error else { return XCTFail("\(error)") }
    }

    let alone = ContentBlockingCatalog(directory: folder())

    alone.start()
    await settle(alone)

    do {
      try await alone.importList(spaces, name: "Spaces")
      XCTFail("a list of spaces is not a rule list")
    } catch {
      guard case .invalidJSON = error else { return XCTFail("\(error)") }
    }
  }

  func testARelaunchReusesTheCompiledCopyWithoutReadingTheAsset() async throws {
    let directory = folder()
    let first = Reads()
    let second = Reads()

    let launch1 = ContentBlockingCatalog(directory: directory, builtIn: builtIn(reads: first))

    launch1.start()
    await settle(launch1)

    XCTAssertEqual(first.reads, 1)
    XCTAssertEqual(launch1.rows.first?.status, .ready)

    let launch2 = ContentBlockingCatalog(directory: directory, builtIn: builtIn(reads: second))

    launch2.start()
    await settle(launch2)

    XCTAssertEqual(launch2.rows.first?.status, .ready)
    XCTAssertEqual(launch2.published.lists.count, 1)
    XCTAssertEqual(second.reads, 0, "the second launch read the asset again")
  }

  func testAChangedAssetDropsTheStaleCompiledCopy() async throws {
    let directory = folder()
    let old = builtIn(blocking: "/old-path/")
    let new = builtIn(blocking: "/new-path/")

    XCTAssertNotEqual(old.source.hash, new.source.hash)

    let launch1 = ContentBlockingCatalog(directory: directory, builtIn: old)

    launch1.start()
    await settle(launch1)

    var found = try await compiledIdentifiers(in: directory)

    XCTAssertEqual(found, [old.source.compiledIdentifier])

    let launch2 = ContentBlockingCatalog(directory: directory, builtIn: new)

    launch2.start()
    await settle(launch2)

    found = try await compiledIdentifiers(in: directory)

    XCTAssertEqual(found, [new.source.compiledIdentifier], "the old compiled copy stayed")
  }

  func testACatalogFromANewerBuildLeavesTheOldCompiledCopyAndStillBlocks() async throws {
    let directory = folder()
    let old = builtIn(blocking: "/old-path/")
    let new = builtIn(blocking: "/new-path/")

    let launch1 = ContentBlockingCatalog(directory: directory, builtIn: old)

    launch1.start()
    await settle(launch1)

    try Data(#"{"version":99,"entries":[]}"#.utf8).write(
      to: directory.appending(path: "catalog.json"))

    let launch2 = ContentBlockingCatalog(directory: directory, builtIn: new)

    launch2.start()
    await settle(launch2)

    XCTAssertTrue(launch2.isReadOnly)
    XCTAssertEqual(launch2.rows.map(\.status), [.ready])
    XCTAssertEqual(launch2.published.lists.count, 1, "the starter list is prepared on every path")

    let found = try await compiledIdentifiers(in: directory)

    XCTAssertEqual(
      found, [old.source.compiledIdentifier, new.source.compiledIdentifier].sorted(),
      "a read-only catalog keeps the other build's copy")
  }

  func testTheBuiltInListIsPreparedWhenTheCatalogFileCannotBeRead() async throws {
    let directory = folder()

    try FileManager.default.createDirectory(
      at: directory.appending(path: "catalog.json"), withIntermediateDirectories: true)

    let catalog = ContentBlockingCatalog(directory: directory, builtIn: builtIn())

    catalog.start()
    await settle(catalog)

    XCTAssertEqual(catalog.rows.map(\.status), [.ready])
    XCTAssertEqual(catalog.published.lists.count, 1)

    guard case .failed = catalog.readiness else {
      return XCTFail("the unreadable catalog still reported ready")
    }
  }

  func testAnInMemoryCatalogWithABuiltInListStartsAndIsNotSettledBeforeIt() async throws {
    let catalog = ContentBlockingCatalog(builtIn: builtIn())

    XCTAssertNil(catalog.readiness, "the catalog claimed to be ready before it prepared the list")
    XCTAssertEqual(catalog.rows.map(\.status), [.compiling])

    catalog.start()
    await settle(catalog)

    XCTAssertEqual(catalog.readiness, .ready)
    XCTAssertEqual(catalog.published.lists.count, 1)
  }

  func testAnInMemoryCatalogWithNoBuiltInListStaysSettledAndEmpty() {
    let catalog = ContentBlockingCatalog()

    XCTAssertEqual(catalog.readiness, .ready)
    XCTAssertTrue(catalog.rows.isEmpty)
  }

  func testAnAssetThatCannotBeReadFailsReadinessAndTheRetryPreparesIt() async throws {
    let reads = Reads()

    reads.fail(true)

    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: builtIn(reads: reads))

    catalog.start()
    await settle(catalog)

    guard case .failed(let reason) = catalog.rows.first?.status else {
      return XCTFail("the row did not fail")
    }

    XCTAssertTrue(reason.contains("the starter list is gone"), reason)
    XCTAssertEqual(catalog.readiness, .failed("The list \"Starter\" could not be prepared."))
    XCTAssertTrue(catalog.published.lists.isEmpty, "a failed starter list blocked silently")

    reads.fail(false)
    catalog.retryFailed()
    await settle(catalog)

    XCTAssertEqual(catalog.readiness, .ready)
    XCTAssertEqual(catalog.published.lists.count, 1)
  }

  func testAMissingOrDamagedPackageShowsAFailedRowAndFailsReadiness() async throws {
    let empty = folder()

    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

    let catalog = ContentBlockingCatalog(builtIn: StarterList.builtIn(searching: [empty]))

    catalog.start()
    await settle(catalog)

    guard case .failed(let reason) = catalog.rows.first?.status else {
      return XCTFail("a package with no starter list did not fail the row")
    }

    XCTAssertTrue(reason.contains("missing"), reason)

    guard case .failed = catalog.readiness else { return XCTFail("readiness did not fail") }

    let bundle = empty.appending(path: StarterListResource.bundleName, directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: bundle.appending(path: StarterListResource.metaName))

    let damaged = ContentBlockingCatalog(builtIn: StarterList.builtIn(searching: [bundle]))

    damaged.start()
    await settle(damaged)

    guard case .failed = damaged.readiness else { return XCTFail("a damaged sidecar loaded") }
  }

  /// Catches a default that gives every caller the starter list, as the tests that build the live
  /// services once did, each compiling the 7.9 MB list and leaving its store behind.
  func testTheLiveServicesHaveNoBuiltInListUnlessAskedFor() {
    let directory = folder()

    let plain = BrowserServices.live(searchEngine: { .duckDuckGo }, directory: directory)

    XCTAssertTrue(plain.contentBlocking.rows.isEmpty)

    let asked = BrowserServices.live(
      searchEngine: { .duckDuckGo }, directory: directory, starterList: true)

    XCTAssertEqual(asked.contentBlocking.rows.map(\.isBuiltIn), [true])
  }

  func testTheSidecarIsReadStrictly() {
    let hash = String(repeating: "a", count: 64)

    func parse(_ text: String) -> Result<StarterListResource.Meta, StarterListResource.Failure> {
      StarterListResource.Meta.parse(Data(text.utf8))
    }

    let good =
      #"{"sha256":"\#(hash)","bytes":10,"rules":2,"snapshot":"abc","converter":1}"#

    XCTAssertEqual(
      try? parse(good).get(),
      StarterListResource.Meta(sha256: hash, bytes: 10, rules: 2, snapshot: "abc", converter: 1))

    for bad in [
      "[]", #"{"sha256":"\#(hash)"}"#,
      #"{"sha256":"\#(hash)","bytes":10,"rules":2,"snapshot":"abc","converter":1,"extra":1}"#,
      #"{"sha256":"short","bytes":10,"rules":2,"snapshot":"abc","converter":1}"#,
      #"{"sha256":"\#(hash.uppercased())","bytes":10,"rules":2,"snapshot":"abc","converter":1}"#,
      #"{"sha256":"\#(hash)","bytes":0,"rules":2,"snapshot":"abc","converter":1}"#,
      #"{"sha256":"\#(hash)","bytes":10,"rules":0,"snapshot":"abc","converter":1}"#,
      #"{"sha256":"\#(hash)","bytes":10,"rules":2,"snapshot":"","converter":1}"#,
      #"{"sha256":"\#(hash)","bytes":10,"rules":2,"snapshot":"abc","converter":0}"#,
    ] {
      XCTAssertThrowsError(try parse(bad).get(), bad)
    }
  }

  func testAFileInTheBundleThatIsTooLargeIsRefusedUnread() throws {
    let directory = folder()

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(repeating: 0x20, count: 100).write(to: directory.appending(path: "big.json"))

    XCTAssertEqual(
      StarterListResource.read("big.json", maxBytes: 10, searching: [directory]),
      .failure(.tooLarge(100)))
    XCTAssertEqual(
      StarterListResource.read("missing.json", maxBytes: 10, searching: [directory]),
      .failure(.missing))
  }

  func testAnAppReadsOnlyItsOwnResourcesFolder() {
    let planted = StarterListResource.searchDirectories(
      mainBundleURL: URL(filePath: "/Apps/uniterm.app"),
      mainResourceURL: URL(filePath: "/Apps/uniterm.app/Contents/Resources"),
      anchorBundleURL: URL(filePath: "/Apps/uniterm.app/Contents/Frameworks/Kit.framework"),
      anchorResourceURL: nil)

    XCTAssertEqual(
      planted.map(\.path),
      ["/Apps/uniterm.app/Contents/Resources/\(StarterListResource.bundleName)"])
  }

  func testTheShippedSidecarDescribesTheShippedAsset() throws {
    let data = try StarterListResource.readAsset().get()
    let meta = try StarterListResource.readMeta().get()
    let source = StarterList.builtIn().source

    XCTAssertEqual(meta.sha256, ContentBlockingRules.hexDigest(of: data))
    XCTAssertEqual(meta.bytes, data.count)
    XCTAssertEqual(meta.rules, (try ContentBlockingRules.validate(data)).ruleCount)
    XCTAssertEqual(source.hash, meta.sha256)
    XCTAssertEqual(source.id, StarterList.id)
  }

  func testTheManagersNoteReadsOneRuleAsOneRule() {
    func note(_ rules: Int) -> String {
      let source = ContentBlockingSource(
        id: UUID(), name: "Mine", hash: String(repeating: "b", count: 64), byteCount: 10,
        ruleCount: rules, added: 0)

      return ContentBlockingWindowController.importedNote(for: source)
    }

    XCTAssertEqual(note(1), "Imported Mine with 1 rule.")
    XCTAssertEqual(note(2), "Imported Mine with 2 rules.")
    XCTAssertEqual(note(1_500), "Imported Mine with 1500 rules.")
  }

  // MARK: Two sources in one load

  private nonisolated static func handler() -> FixtureServer.Handler {
    { request in
      let parts = request.path.split(separator: "/").map(String.init)

      switch (request.method, parts.first) {
      case ("GET", "page"):
        return Pages.page(
          "page-both",
          "<img src=/starter-blocked/a><img src=/imported-1/a><img src=/ok/a>")

      case ("GET", "starter-blocked"), ("GET", "imported-1"), ("GET", "ok"):
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
          body: Data(repeating: 0, count: 8))

      default:
        return Pages.page("Other")
      }
    }
  }

  func testTheStarterListAndAnImportedListEachBlockTheirOwnFixtureInOneLoad() async throws {
    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: builtIn())

    catalog.start()
    await settle(catalog)
    try await catalog.importList(importedList(1), name: "Mine")

    let harness = try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), hosting: .window, handler: Self.handler())

    defer { harness.stop() }

    await harness.load("/page/both", expecting: "page-both")

    XCTAssertEqual(harness.count("GET", "/starter-blocked/a"), 0, "the starter list did not block")
    XCTAssertEqual(harness.count("GET", "/imported-1/a"), 0, "the imported list did not block")
    XCTAssertEqual(harness.count("GET", "/ok/a"), 1)
  }

  func testAFirstLoadWaitsForTheBuiltInListToCompileAndThenBlocks() async throws {
    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: builtIn())

    catalog.start()

    let harness = try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), hosting: .window, handler: Self.handler())

    defer { harness.stop() }

    await harness.load("/page/both", expecting: "page-both")

    XCTAssertEqual(harness.count("GET", "/starter-blocked/a"), 0)
    XCTAssertEqual(harness.count("GET", "/ok/a"), 1)
  }

  // MARK: The shipped asset

  /// Evaluates the asset's rules for one request the way WebKit reads them, for the rule shapes
  /// the asset holds. It exists so a fixture that a pin bump has made meaningless fails with a
  /// message that says to pick another, and not with a page that loads unblocked.
  private struct AssetRules {
    let rules: [[String: Any]]

    init(_ data: Data) throws {
      rules = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private init(rules: [[String: Any]]) {
      self.rules = rules
    }

    /// The same rules with every exception left out.
    func withoutExceptions() -> AssetRules {
      AssetRules(
        rules: rules.filter {
          ($0["action"] as? [String: Any])?["type"] as? String != "ignore-previous-rules"
        })
    }

    private func matches(_ trigger: [String: Any], url: String, host: String, page: String) -> Bool
    {
      guard let filter = trigger["url-filter"] as? String else { return false }

      if let types = trigger["resource-type"] as? [String], !types.contains("image") {
        return false
      }

      if trigger["load-context"] != nil { return false }

      if let tops = trigger["if-top-url"] as? [String] {
        let top = "http://\(page)/"

        let hit = tops.contains {
          guard let expression = try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
          else { return false }

          return expression.firstMatch(in: top, range: NSRange(top.startIndex..., in: top)) != nil
        }

        if !hit { return false }
      }

      let thirdParty = Self.site(host) != Self.site(page)

      if let load = (trigger["load-type"] as? [String])?.first {
        if (load == "third-party") != thirdParty { return false }
      }

      if let included = trigger["if-domain"] as? [String] {
        guard included.contains(where: { Self.covers($0, page) }) else { return false }
      }

      if let excluded = trigger["unless-domain"] as? [String] {
        if excluded.contains(where: { Self.covers($0, page) }) { return false }
      }

      let options: NSRegularExpression.Options =
        (trigger["url-filter-is-case-sensitive"] as? Bool) == true ? [] : [.caseInsensitive]

      guard let expression = try? NSRegularExpression(pattern: filter, options: options) else {
        return false
      }

      return expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    private static func site(_ host: String) -> String {
      host.split(separator: ".").suffix(2).joined(separator: ".")
    }

    private static func covers(_ entry: String, _ page: String) -> Bool {
      let domain = entry.hasPrefix("*") ? String(entry.dropFirst()) : entry

      return page == domain || page.hasSuffix("." + domain)
    }

    /// Whether the request is blocked, and the first block rule that matched it.
    func decide(_ url: String, page: String) -> (blocked: Bool, byRule: String?) {
      guard let host = URL(string: url)?.host else { return (false, nil) }

      var blocking: String?

      for rule in rules {
        guard let trigger = rule["trigger"] as? [String: Any],
          let action = (rule["action"] as? [String: Any])?["type"] as? String
        else { continue }

        switch action {
        case "block":
          if blocking == nil, matches(trigger, url: url, host: host, page: page) {
            blocking = trigger["url-filter"] as? String
          }

        case "ignore-previous-rules":
          if blocking != nil, matches(trigger, url: url, host: host, page: page) { blocking = nil }

        default:
          continue
        }
      }

      return (blocking != nil, blocking)
    }
  }

  private nonisolated static let pageHost = "news.example.test"
  private nonisolated static let blockedURL = "http://ad.g.doubleclick.net/pixel/blocked.png"
  private nonisolated static let exceptedURL = "http://pubads.g.doubleclick.net/ssai/allowed.png"
  private nonisolated static let unrelatedURL = "http://static.example.test/ok.png"

  private nonisolated static func assetHandler() -> FixtureServer.Handler {
    { request in
      let image = FixtureServer.Response(
        status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
        body: Data(repeating: 0, count: 8))

      switch request.path {
      case "/page/starter":
        return Pages.page(
          "starting",
          "<img src=\"\(blockedURL)\"><img src=\"\(exceptedURL)\"><img src=\"\(unrelatedURL)\">"
            + "<script>addEventListener('load', () => { document.title = 'loaded'; })</script>")

      case "/pixel/blocked.png", "/ssai/allowed.png", "/ok.png":
        return image

      default:
        return Pages.page("Other")
      }
    }
  }

  private func requests(_ harness: BrowserHarness, host: String, path: String) -> Int {
    harness.server.requests.filter {
      $0.path == path && ($0.headers["host"] ?? "").hasPrefix(host)
    }.count
  }

  /// Catches an asset that does not compile, a first load that races the compile, a starter list
  /// that skips the shared path, an exception the compiled list drops, and a list that blocks what
  /// it should not. The fixtures are rules of the generated file, so the test first reads those
  /// rules and fails with a message that says to pick another when a pin bump removed one.
  ///
  /// It cannot prove the asset on macOS 26.0. The run on the oldest supported macOS is a separate
  /// check.
  func testTheShippedStarterListBlocksTheFirstLoadHonorsAnExceptionAndLeavesOtherContentLoadable()
    async throws
  {
    let asset = try AssetRules(try StarterListResource.readAsset().get())

    let blocked = asset.decide(Self.blockedURL, page: Self.pageHost)
    let excepted = asset.decide(Self.exceptedURL, page: Self.pageHost)
    let unrelated = asset.decide(Self.unrelatedURL, page: Self.pageHost)

    XCTAssertTrue(
      blocked.blocked, "the starter list no longer blocks \(Self.blockedURL). Pick a new fixture.")
    XCTAssertFalse(
      excepted.blocked,
      "the starter list no longer excepts \(Self.exceptedURL). Pick a new fixture.")
    XCTAssertFalse(unrelated.blocked, "the starter list now blocks \(Self.unrelatedURL).")

    let withoutExceptions = asset.withoutExceptions()

    XCTAssertTrue(
      withoutExceptions.decide(Self.exceptedURL, page: Self.pageHost).blocked,
      "no block rule covers \(Self.exceptedURL), so the exception proves nothing. Pick a new fixture."
    )

    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: StarterList.builtIn())

    catalog.start()

    let dataStore = WKWebsiteDataStore.nonPersistent()
    let harness = try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), dataStore: dataStore, hosting: .window,
      handler: Self.assetHandler())

    defer { harness.stop() }

    let relay = try await ConnectRelay.start(forwardingTo: harness.server.port)

    defer { relay.stop() }

    relay.configure(dataStore)

    harness.applet.submit(address: "http://\(Self.pageHost)/page/starter")

    await harness.host.until("the starter page finishes loading") { [applet = harness.applet] in
      applet.title == "loaded" && !applet.tab.isLoading
    }

    XCTAssertFalse(relay.tunneledHosts.isEmpty, "the page never went through the test's proxy")
    XCTAssertEqual(catalog.readiness, .ready)
    XCTAssertEqual(
      requests(harness, host: "ad.g.doubleclick.net", path: "/pixel/blocked.png"), 0,
      "the first load was not blocked")
    XCTAssertEqual(
      requests(harness, host: "pubads.g.doubleclick.net", path: "/ssai/allowed.png"), 1,
      "the exception did not hold")
    XCTAssertEqual(requests(harness, host: "static.example.test", path: "/ok.png"), 1)
  }

  /// Catches a starter list that blocks nothing on a page with no host to anchor to. The asset's
  /// generic path rules reach a loopback server, so the first load blocks one image and loads
  /// another. A later load of an address a bare rule matches still opens, as the top document, and
  /// the frame it holds at such an address does not. The UI test uses the same image path, so a pin
  /// bump that drops the rule fails here first.
  func testTheShippedStarterListBlocksAGenericPathOnTheFirstLoad() async throws {
    let asset = try AssetRules(try StarterListResource.readAsset().get())

    XCTAssertTrue(
      asset.decide("http://127.0.0.1:1/img/top-banner-ads-1.png", page: "127.0.0.1").blocked,
      "the starter list no longer blocks a path holding -banner-ads-. Pick a new fixture.")
    XCTAssertFalse(
      asset.decide("http://127.0.0.1:1/img/ok-img.png", page: "127.0.0.1").blocked,
      "the starter list now blocks the unrelated image.")

    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: StarterList.builtIn())

    catalog.start()

    let harness = try await BrowserHarness.make(
      services: .testing(contentBlocking: catalog), hosting: .window,
      handler: { request in
        switch request.path {
        case "/page/generic":
          return Pages.page(
            "generic",
            "<img src=/img/top-banner-ads-1.png><img src=/img/ok-img.png>"
              + "<script>addEventListener('load', () => { document.title = 'loaded'; })</script>")

        case "/doc/guide.html":
          return Pages.page("guide", "<iframe src=\"/frame/inner.html?clicktag=1\"></iframe>")

        case "/frame/inner.html":
          return Pages.page("inner")

        case "/img/top-banner-ads-1.png", "/img/ok-img.png":
          return FixtureServer.Response(
            status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
            body: Data(repeating: 0, count: 8))

        default:
          return Pages.page("Other")
        }
      })

    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/page/generic").absoluteString)

    await harness.host.until("the page finishes loading") { [applet = harness.applet] in
      applet.title == "loaded" && !applet.tab.isLoading
    }

    XCTAssertEqual(harness.count("GET", "/img/top-banner-ads-1.png"), 0)
    XCTAssertEqual(harness.count("GET", "/img/ok-img.png"), 1)

    let bare = asset.rules.contains {
      let trigger = $0["trigger"] as? [String: Any]

      return trigger?["url-filter"] as? String == #"\.html\?clicktag="#
        && trigger?["resource-type"] == nil && trigger?["if-domain"] == nil
        && ($0["action"] as? [String: Any])?["type"] as? String == "block"
    }

    XCTAssertTrue(
      bare, "the starter list has no bare rule for .html?clicktag=. Pick a new fixture.")

    harness.applet.submit(
      address: harness.server.url("/doc/guide.html?clicktag=1").absoluteString)

    await harness.host.until("the guide page loads") { [applet = harness.applet] in
      applet.title == "guide" && !applet.tab.isLoading
    }

    XCTAssertEqual(harness.count("GET", "/doc/guide.html"), 1)
    XCTAssertEqual(
      harness.count("GET", "/frame/inner.html"), 0,
      "a frame document the starter list covers loaded")
  }

  /// Catches a compile that holds the main thread for the whole wait. The starter list takes
  /// seconds to compile in a debug build, and main-queue work has to run in that time.
  func testMainQueueWorkRunsWhileTheStarterListCompiles() async throws {
    let catalog = ContentBlockingCatalog(directory: folder(), builtIn: StarterList.builtIn())

    catalog.start()

    var hops = 0

    while catalog.readiness == nil {
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }

      hops += 1
    }

    XCTAssertEqual(catalog.readiness, .ready)
    XCTAssertGreaterThan(hops, 50, "the main queue stood still while the list compiled")
  }
}
