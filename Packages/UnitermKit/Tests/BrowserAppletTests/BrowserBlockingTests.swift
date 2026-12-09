import AppletKit
import BrowserModel
import BrowserTestSupport
import StatusKit
import WebKit
import XCTest

@testable import BrowserApplet

/// Content blocking through the tab: what a list blocks, what a toggle changes, when a load waits
/// for the lists, and how each wait ends. The pages carry an image the list blocks and one it does
/// not, so the server's log says what a page asked for.
@MainActor
final class BrowserBlockingTests: XCTestCase {
  private static let rules = Data(
    #"[{"trigger":{"url-filter":"/blocked/"},"action":{"type":"block"}}]"#.utf8)

  private nonisolated static func handler(
    hold: FixtureServer.Hold = FixtureServer.Hold(),
    stall: FixtureServer.Hold = FixtureServer.Hold()
  ) -> FixtureServer.Handler {
    { request in
      let parts = request.path.split(separator: "/").map(String.init)

      switch (request.method, parts.first) {
      case ("GET", "page"):
        let tag = parts.dropFirst().first ?? "x"

        return Pages.page(
          "page-\(tag)", "<img src=/blocked/early-\(tag)><img src=/ok/early-\(tag)>")

      case ("GET", "blocked"), ("GET", "ok"):
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
          body: Data(repeating: 0, count: 8))

      case ("GET", "opener"):
        return Pages.page("opener", "<button onclick=\"window.open('/page/pop')\">go</button>")

      case ("GET", "form"):
        return Pages.page("Form", "<form method=post action=/result><input name=a value=1></form>")

      case ("POST", "result"):
        return Pages.page("Posted", "<img src=/blocked/early-posted>")

      case ("GET", "redir"):
        return FixtureServer.Response(
          status: 302, headers: [("Location", "/page/redirected"), ("Cache-Control", "no-store")])

      case ("GET", "download"):
        return FixtureServer.Response(
          status: 200,
          headers: [
            ("Content-Type", "application/octet-stream"),
            ("Content-Disposition", "attachment; filename=\"a.bin\""),
          ], body: Data(repeating: 1, count: 16))

      case ("GET", "held"):
        return FixtureServer.Response(
          status: 200, headers: Pages.noStore, body: Data(), hold: hold,
          tail: Data("<title>held</title>".utf8))

      case ("GET", "slow"):
        return FixtureServer.Response(
          status: 200, headers: Pages.noStore, body: Data("<title>slow</title>".utf8), stall: stall)

      case ("GET", "framed"):
        return Pages.page("framed-host", "<iframe src=/frame-body></iframe>")

      case ("GET", "frame-body"):
        return FixtureServer.Response(
          status: 200, headers: Pages.noStore, body: Data("<title>inner</title>".utf8),
          stall: stall)

      case ("GET", "hash"):
        return Pages.page(
          "hash",
          "<a id=l href=\"#two\">go</a>"
            + "<script>addEventListener('hashchange', () => { document.title = 'hashed'; })</script>"
        )

      default:
        return Pages.page("Other")
      }
    }
  }

  /// Records the timers the pane schedules, so a test fires a bound by hand.
  @MainActor
  private final class Timers {
    var scheduled: [(seconds: Double, action: @MainActor () -> Void)] = []
    var cancelled = 0

    func fire(seconds: Double) {
      let due = scheduled.filter { $0.seconds == seconds }

      scheduled.removeAll { $0.seconds == seconds }

      for timer in due { timer.action() }
    }
  }

  private var folders: [URL] = []

  override func tearDown() async throws {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }

    folders = []
  }

  private func folder() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-blocking-test-\(UUID().uuidString)", directoryHint: .isDirectory)

    folders.append(url)

    return url
  }

  private func settle(_ catalog: ContentBlockingCatalog) async {
    await withCheckedContinuation { continuation in
      catalog.whenSettled { _ in continuation.resume() }
    }
  }

  /// A catalog over `directory`, started and settled, with the standard list imported.
  private func catalog(
    in directory: URL, importing: Bool = true
  ) async throws -> ContentBlockingCatalog {
    let catalog = ContentBlockingCatalog(directory: directory)

    catalog.start()

    await settle(catalog)

    if importing { try await catalog.importList(Self.rules, name: "Test list") }

    return catalog
  }

  private func harness(
    _ catalog: ContentBlockingCatalog, timers: Timers? = nil,
    hold: FixtureServer.Hold = FixtureServer.Hold(),
    stall: FixtureServer.Hold = FixtureServer.Hold()
  ) async throws -> BrowserHarness {
    addTeardownBlock {
      hold.abort()
      stall.abort()
    }

    let services = BrowserServices.testing(
      contentBlocking: catalog,
      waitScheduler: { seconds, action in
        timers?.scheduled.append((seconds, action))

        return { timers?.cancelled += 1 }
      })

    return try await BrowserHarness.make(
      services: services, hosting: .window, handler: Self.handler(hold: hold, stall: stall))
  }

  private func blocked(_ harness: BrowserHarness, _ tag: String) -> Int {
    harness.count("GET", "/blocked/early-\(tag)")
  }

  // MARK: Lists

  func testAValidImportedListBlocksAMatchingResourceAndLeavesOthersLoadable() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocked(harness, "a"), 0, "the listed resource never reached the server")
    XCTAssertEqual(harness.count("GET", "/ok/early-a"), 1)
  }

  func testAnInvalidListReportsAnErrorAndLeavesTheActiveRulesAvailable() async throws {
    let catalog = try await catalog(in: folder())
    let generation = catalog.published.generation

    let broken = Data(#"[{"trigger":{"url-filter":"(?=a)"},"action":{"type":"block"}}]"#.utf8)

    do {
      try await catalog.importList(broken, name: "Broken")
      XCTFail("WebKit rejects the list")
    } catch {
      if case .compileFailed = error {} else { XCTFail("the error names the compile: \(error)") }
    }

    do {
      try await catalog.importList(Data("[1]".utf8), name: "Shallow")
      XCTFail("the shallow check rejects the list")
    } catch {
      if case .notARuleList = error {} else { XCTFail("the error names the shape: \(error)") }
    }

    XCTAssertEqual(catalog.rows.count, 1)
    XCTAssertEqual(catalog.published.generation, generation, "a failed import publishes nothing")

    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocked(harness, "a"), 0, "the earlier list still blocks")
  }

  func testTheImportedJSONStaysAvailableAndACompiledListIsReusedAfterARelaunch() async throws {
    let directory = folder()
    let first = try await catalog(in: directory)
    let source = try XCTUnwrap(first.rows.first?.source)

    let sourceFile = directory.appending(path: "Sources").appending(path: source.sourceFileName)

    XCTAssertEqual(try Data(contentsOf: sourceFile), Self.rules, "the bytes stay for a recompile")

    try FileManager.default.removeItem(at: sourceFile)

    let reused = try await catalog(in: directory, importing: false)

    XCTAssertEqual(
      reused.rows.map(\.status), [.ready],
      "with no source left the list can only come from the compiled copy")

    try Self.rules.write(to: sourceFile)
    try FileManager.default.removeItem(at: directory.appending(path: "Compiled"))

    let recompiled = try await catalog(in: directory, importing: false)

    XCTAssertEqual(recompiled.rows.map(\.status), [.ready], "a missing compiled copy is rebuilt")
    XCTAssertEqual(recompiled.published.lists.count, 1)
  }

  func testAListWhoseSourceAndCompiledCopyAreBothGoneFailsAndFailsAReadinessCheck() async throws {
    let directory = folder()
    let first = try await catalog(in: directory)
    let source = try XCTUnwrap(first.rows.first?.source)

    try FileManager.default.removeItem(
      at: directory.appending(path: "Sources").appending(path: source.sourceFileName))
    try FileManager.default.removeItem(at: directory.appending(path: "Compiled"))

    let relaunched = try await catalog(in: directory, importing: false)

    guard case .failed = relaunched.rows.first?.status else { return XCTFail("the list failed") }

    XCTAssertEqual(relaunched.readiness, .failed(#"The list "Test list" could not be prepared."#))
    XCTAssertTrue(relaunched.published.lists.isEmpty)
  }

  func testARemovedSourceLeavesTheCatalogTheFilesAndEveryLaterLoad() async throws {
    let directory = folder()
    let catalog = try await catalog(in: directory)
    let source = try XCTUnwrap(catalog.rows.first?.source)
    let harness = try await harness(catalog)
    defer { harness.stop() }

    try await catalog.remove(source.id)

    XCTAssertTrue(catalog.rows.isEmpty)
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: directory.appending(path: "Sources").appending(path: source.sourceFileName).path))

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocked(harness, "a"), 1, "no list is left to block it")

    let relaunched = try await self.catalog(in: directory, importing: false)

    XCTAssertTrue(relaunched.rows.isEmpty, "the removal reached the file")
  }

  func testClearingWebsiteDataLeavesTheCatalogAvailable() async throws {
    let catalog = try await catalog(in: folder())
    let services = BrowserServices.testing(contentBlocking: catalog)
    let data = BrowserWebsiteData.live(services: services, inMemory: true)

    try await data.clear()

    XCTAssertEqual(catalog.rows.count, 1)
    XCTAssertEqual(catalog.published.lists.count, 1)
  }

  // MARK: What this build cannot read

  func testAnEntryThisBuildCannotReadSurvivesEveryChangeAsExactBytes() async throws {
    let directory = folder()
    let first = try await catalog(in: directory)
    let source = try XCTUnwrap(first.rows.first?.source)
    let file = directory.appending(path: "catalog.json")

    let future =
      #"{"kind":"easylist","id":"11111111-1111-1111-1111-111111111111","x":[1, {"y":"}"}]}"#
    var text = String(decoding: try Data(contentsOf: file), as: UTF8.self)

    text.removeLast(2)
    text += ",\(future)]}"

    try Data(text.utf8).write(to: file)

    let second = try await catalog(in: directory, importing: false)

    XCTAssertEqual(second.unreadableCount, 1)
    XCTAssertEqual(second.rows.count, 1, "the readable entry is still used")

    try await second.importList(Self.rules, name: "Second")
    try await second.remove(source.id)

    let kept = String(decoding: try Data(contentsOf: file), as: UTF8.self)

    XCTAssertTrue(kept.contains(future), "the unread entry is written back unchanged")
    XCTAssertEqual(second.rows.map(\.source.name), ["Second"])
  }

  func testACatalogFromANewerBuildIsLeftAloneAndNothingChangesIt() async throws {
    let directory = folder()

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let file = directory.appending(path: "catalog.json")
    let newer = Data(#"{"version":2,"entries":[{"future":true}]}"#.utf8)

    try newer.write(to: file)

    let catalog = try await catalog(in: directory, importing: false)

    XCTAssertTrue(catalog.isReadOnly)
    XCTAssertNotNil(catalog.notice)

    do {
      try await catalog.importList(Self.rules, name: "Late")
      XCTFail("the import is refused")
    } catch {
      XCTAssertEqual(error, .storedByNewerBuild)
    }

    XCTAssertEqual(try Data(contentsOf: file), newer, "the newer build's file is untouched")
  }

  func testACatalogFileThatIsNotACatalogIsSetAsideNotOverwritten() async throws {
    let directory = folder()

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: directory.appending(path: "catalog.json"))

    let catalog = try await catalog(in: directory)
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)

    XCTAssertTrue(names.contains { $0.hasPrefix("catalog.unreadable-") })
    XCTAssertNotNil(catalog.notice)
    XCTAssertEqual(catalog.rows.count, 1, "the catalog works again from empty")
  }

  // MARK: Bounds

  func testAnOversizedListAndATooFullCatalogAreRefusedWithNoChange() async throws {
    let catalog = try await catalog(in: folder(), importing: false)

    let big = Data(repeating: 0x20, count: ContentBlockingBounds.maxListBytes + 1)

    do {
      try await catalog.importList(big, name: "Big")
      XCTFail("the list is too big")
    } catch {
      XCTAssertEqual(error, .tooLarge(bytes: big.count))
    }

    for index in 0..<ContentBlockingBounds.maxSources {
      try await catalog.importList(Self.rules, name: "List \(index)")
    }

    do {
      try await catalog.importList(Self.rules, name: "One too many")
      XCTFail("the catalog is full")
    } catch {
      if case .catalogFull = error {} else { XCTFail("wrong error: \(error)") }
    }

    XCTAssertEqual(catalog.rows.count, ContentBlockingBounds.maxSources)
  }

  // MARK: The toggle

  func testToggleLeavesThePageAloneAndTheNextLoadTakesTheChoice() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocked(harness, "a"), 0)

    let changes = harness.host.recording.changes

    harness.applet.toggleBlocking()

    XCTAssertTrue(harness.applet.isBlockingBypassed)
    XCTAssertEqual(harness.host.recording.changes, changes, "a toggle reports nothing to the pane")

    let late = try? await harness.tab.webView.callAsyncJavaScript(
      "try { await fetch('/blocked/late'); return 'reached'; } catch (e) { return 'blocked'; }",
      arguments: [:], in: nil, contentWorld: .page)

    XCTAssertEqual(late as? String, "blocked", "the page on screen keeps its policy")

    harness.applet.reload()
    await harness.host.until("the reload loads") {
      harness.count("GET", "/page/a") == 2 && !harness.tab.isLoading
    }

    XCTAssertEqual(blocked(harness, "a"), 1, "the reload took the choice and loaded the image")

    harness.applet.toggleBlocking()
    harness.applet.reload()
    await harness.host.until("the second reload loads") {
      harness.count("GET", "/page/a") == 3 && !harness.tab.isLoading
    }

    XCTAssertEqual(blocked(harness, "a"), 1, "blocking is back on for the next load")
  }

  func testAToggleInOneTabLeavesAnotherTabBlocking() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.openTab()
    harness.applet.selectTab(at: 0)
    harness.applet.toggleBlocking()

    XCTAssertTrue(harness.applet.tabs[0].blocking.bypassed)
    XCTAssertFalse(harness.applet.tabs[1].blocking.bypassed)

    harness.applet.selectTab(at: 1)
    await harness.load("/page/other", expecting: "page-other")

    XCTAssertEqual(blocked(harness, "other"), 0, "the other tab still blocks")

    harness.applet.selectTab(at: 0)
    await harness.load("/page/mine", expecting: "page-mine")

    XCTAssertEqual(blocked(harness, "mine"), 1, "the toggled tab does not")
  }

  func testACatalogChangeNeverTouchesAnOpenTab() async throws {
    let catalog = try await catalog(in: folder(), importing: false)
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.openTab()
    harness.applet.openTab()

    let changes = harness.host.recording.changes
    let tabChanges = harness.host.recording.tabChanges

    try await catalog.importList(Self.rules, name: "Late")

    XCTAssertEqual(harness.host.recording.changes, changes)
    XCTAssertEqual(harness.host.recording.tabChanges, tabChanges)
  }

  func testAViewRebuiltForATabKeepsItsChoiceAndAppliesItBeforeLoading() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    harness.applet.toggleBlocking()

    let tab = harness.tab

    tab.webViewWebContentProcessDidTerminate(tab.webView)

    XCTAssertTrue(tab.blocking.bypassed, "the choice outlives the web view")

    harness.applet.submit(address: harness.server.url("/page/b").absoluteString)
    await harness.host.until("the rebuilt view loads") {
      harness.applet.title == "page-b" && !harness.tab.isLoading
    }

    XCTAssertEqual(blocked(harness, "b"), 1, "the new view loaded under the tab's choice")
  }

  func testAPopUpStartsWithTheDefaultPolicyWhateverItsOpenerChose() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/opener", expecting: "opener")

    harness.applet.toggleBlocking()

    await harness.run("window.open('/page/pop')")
    await harness.host.until("the pop-up loads") {
      harness.applet.tabCount == 2 && harness.applet.title == "page-pop" && !harness.tab.isLoading
    }

    XCTAssertTrue(harness.tab.isPopup)
    XCTAssertFalse(harness.tab.blocking.bypassed)
    XCTAssertEqual(blocked(harness, "pop"), 0, "the pop-up blocks though its opener did not")
  }

  // MARK: The wait

  /// A catalog over a folder that holds the standard list, built but not started. It stays
  /// unsettled until the test starts it, which stands in for a launch whose read has not ended.
  private func unsettled() async throws -> ContentBlockingCatalog {
    let directory = folder()

    _ = try await catalog(in: directory)

    return ContentBlockingCatalog(directory: directory)
  }

  func testTheFirstAllowedLoadWaitsForTheListsThenLoadsUnderThem() async throws {
    let catalog = try await unsettled()
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/page/a").absoluteString)

    await harness.eventually("the load waits") { harness.tab.blocking.isWaiting }

    XCTAssertTrue(
      harness.server.requests.isEmpty, "nothing was sent while the lists were not ready")

    catalog.start()

    await harness.host.until("the page loads") {
      harness.applet.title == "page-a" && !harness.tab.isLoading
    }

    XCTAssertEqual(blocked(harness, "a"), 0, "the first load was protected")
    XCTAssertFalse(harness.tab.blocking.isWaiting)
  }

  func testATabWithBlockingOffNeverWaits() async throws {
    let catalog = try await unsettled()
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.toggleBlocking()

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocked(harness, "a"), 1)
  }

  func testATimeoutShowsWhyLeavesThePageAndSendsNothingLater() async throws {
    let catalog = try await unsettled()
    let timers = Timers()
    let harness = try await harness(catalog, timers: timers)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/page/a").absoluteString)

    await harness.eventually("the load waits") { harness.tab.blocking.isWaiting }

    timers.fire(seconds: 10)

    await harness.host.until("the failure is posted") {
      harness.posts.contains { $0.text.contains("were not ready") }
    }

    XCTAssertFalse(harness.tab.blocking.isWaiting)

    catalog.start()
    await settle(catalog)
    await Task.yield()

    XCTAssertTrue(harness.server.requests.isEmpty, "the answer came late and sent no request")
  }

  func testAFailedListShowsAnErrorAndAnotherLoadTriesItAgain() async throws {
    let directory = folder()
    let first = try await catalog(in: directory)
    let source = try XCTUnwrap(first.rows.first?.source)
    let sourceFile = directory.appending(path: "Sources").appending(path: source.sourceFileName)
    let held = try Data(contentsOf: sourceFile)

    try FileManager.default.removeItem(at: sourceFile)
    try FileManager.default.removeItem(at: directory.appending(path: "Compiled"))

    let catalog = try await catalog(in: directory, importing: false)
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/page/a").absoluteString)

    await harness.host.until("the failure is posted") {
      harness.posts.contains { $0.text.contains("could not be prepared") }
    }

    XCTAssertTrue(harness.server.requests.isEmpty)

    try held.write(to: sourceFile)

    harness.applet.submit(address: harness.server.url("/page/b").absoluteString)
    await harness.host.until("the retry loads the page") {
      harness.applet.title == "page-b" && !harness.tab.isLoading
    }

    XCTAssertEqual(blocked(harness, "b"), 0, "the retry recompiled the list and protected the load")
  }

  func testANewerLoadTakesThePlaceOfTheOneThatWaited() async throws {
    let catalog = try await unsettled()
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/page/old").absoluteString)
    await harness.eventually("the first load waits") { harness.tab.blocking.isWaiting }

    harness.applet.submit(address: harness.server.url("/page/new").absoluteString)

    catalog.start()

    await harness.host.until("the newer page loads") {
      harness.applet.title == "page-new" && !harness.tab.isLoading
    }

    XCTAssertEqual(harness.count("GET", "/page/old"), 0, "the older load sent no request")
    XCTAssertEqual(harness.count("GET", "/page/new"), 1)
  }

  func testClosingTheTabEndsTheWaitWithNoRequest() async throws {
    let catalog = try await unsettled()
    let harness = try await harness(catalog)

    harness.applet.submit(address: harness.server.url("/page/a").absoluteString)
    await harness.eventually("the load waits") { harness.tab.blocking.isWaiting }

    let blocking = harness.tab.blocking

    harness.applet.close()

    XCTAssertFalse(blocking.isWaiting)

    catalog.start()
    await settle(catalog)
    await Task.yield()

    XCTAssertTrue(harness.server.requests.isEmpty)

    harness.server.stop()
  }

  func testAPopUpFromABypassedOpenerWaitsForTheListsLikeAnyFirstLoad() async throws {
    let catalog = try await unsettled()
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.toggleBlocking()

    await harness.load("/opener", expecting: "opener")
    await harness.run("window.open('/page/pop')")
    await harness.host.until("the pop-up opens") { harness.applet.tabCount == 2 }

    let popup = harness.tab

    await harness.eventually("the pop-up waits") { popup.blocking.isWaiting }

    XCTAssertEqual(harness.count("GET", "/page/pop"), 0)

    catalog.start()

    await harness.host.until("the pop-up loads") {
      harness.applet.title == "page-pop" && !popup.isLoading
    }

    XCTAssertEqual(blocked(harness, "pop"), 0)
  }

  func testAConfirmedResendPassesTheSameReadinessCheckAndKeepsItsQuestion() async throws {
    let catalog = try await unsettled()
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.host.recording.answer = true

    harness.applet.toggleBlocking()

    await harness.postResult(from: "/form")

    XCTAssertEqual(harness.count("POST", "/result"), 1)

    harness.applet.toggleBlocking()
    harness.applet.reload()

    await harness.eventually("the confirmed resend waits for the lists") {
      harness.tab.blocking.isWaiting
    }

    XCTAssertEqual(harness.host.recording.confirmations.count, 1, "the question still came first")
    XCTAssertEqual(harness.count("POST", "/result"), 1, "the form was not sent while waiting")

    catalog.start()

    await harness.eventually("the form is sent once the lists are ready") {
      harness.count("POST", "/result") == 2
    }
  }

  // MARK: One resolution

  func testEveryEndOfAWaitResolvesItExactlyOnce() async throws {
    let timers = Timers()
    let catalog = try await unsettled()
    let services = BrowserServices.testing(
      contentBlocking: catalog,
      waitScheduler: { seconds, action in
        timers.scheduled.append((seconds, action))

        return { timers.cancelled += 1 }
      })

    func outcomes(_ end: (TabBlocking) -> Void) -> [String] {
      let catalog = ContentBlockingCatalog(directory: folder())
      let blocking = TabBlocking(
        catalog: catalog, schedule: services.waitScheduler, timeout: 10)

      var seen: [String] = []

      blocking.gate {
        switch $0 {
        case .proceed: seen.append("proceed")
        case .failed: seen.append("failed")
        case .superseded: seen.append("superseded")
        }
      }

      end(blocking)

      timers.fire(seconds: 10)
      catalog.start()

      return seen
    }

    XCTAssertEqual(outcomes { _ in }, ["failed"], "the timeout ends it once")
    XCTAssertEqual(outcomes { $0.cancelWait() }, ["superseded"], "a close ends it once")
    XCTAssertEqual(
      outcomes { $0.gate { _ in } }, ["superseded"], "a newer load ends it once")
  }

  func testAReadyAnswerResolvesOnceAndCancelsTheTimer() async throws {
    let timers = Timers()
    let catalog = ContentBlockingCatalog(directory: folder())

    let blocking = TabBlocking(
      catalog: catalog,
      schedule: { seconds, action in
        timers.scheduled.append((seconds, action))

        return { timers.cancelled += 1 }
      }, timeout: 10)

    var seen: [String] = []

    blocking.gate { outcome in
      if case .proceed = outcome { seen.append("proceed") } else { seen.append("other") }
    }

    catalog.start()
    await settle(catalog)

    timers.fire(seconds: 10)

    XCTAssertEqual(seen, ["proceed"])
    XCTAssertEqual(timers.cancelled, 1, "the answer cancelled the bound")
  }

  // MARK: The tab's own wiring

  /// A fetch from the page on screen. A blocked fetch rejects, so the answer names which it was.
  private func lateFetch(_ harness: BrowserHarness, _ path: String) async -> String {
    let script = """
      try { await fetch('\(path)'); return 'reached'; } catch (error) { return 'blocked'; }
      """

    let result = try? await harness.tab.webView.callAsyncJavaScript(
      script, arguments: [:], in: nil, contentWorld: .page)

    return result as? String ?? "failed"
  }

  func testARedirectedLoadTakesTheChoiceOnceAtItsFinalResponse() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/redir").absoluteString)

    await harness.host.until("the redirect target shows") {
      harness.applet.title == "page-redirected" && !harness.tab.isLoading
    }

    XCTAssertTrue(harness.tab.blocking.holdsLists)
    XCTAssertEqual(blocked(harness, "redirected"), 0)
    XCTAssertEqual(harness.count("GET", "/ok/early-redirected"), 1)
  }

  /// Catches a download response that changes the page it leaves behind. The page keeps the
  /// policy it loaded under, even though the choice was turned off before the download.
  func testADownloadResponseLeavesThePageOnScreenUnderItsPolicy() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    harness.applet.toggleBlocking()
    harness.applet.submit(address: harness.server.url("/download").absoluteString)

    await harness.eventually("the download is saved") { !harness.files().isEmpty }

    XCTAssertTrue(harness.tab.blocking.holdsLists)

    let reached = await lateFetch(harness, "/blocked/late-download")

    XCTAssertEqual(reached, "blocked")
    XCTAssertEqual(harness.applet.title, "page-a")
  }

  /// Catches a load the tab refuses at the action step that changes the page it leaves behind.
  func testARefusedLoadLeavesThePageOnScreenUnderItsPolicy() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    harness.applet.toggleBlocking()

    await harness.run("window.location.href = 'nosuchapp://x'")
    await harness.host.until("the refusal is posted") { !harness.posts.isEmpty }

    XCTAssertTrue(harness.tab.blocking.holdsLists)

    let reached = await lateFetch(harness, "/blocked/late-refused")

    XCTAssertEqual(reached, "blocked")
  }

  /// Catches a load that fails after its response was allowed, which would leave the page on
  /// screen under the policy the failed load chose. The response changed the controller, and the
  /// failure puts back what the page loaded under.
  func testALoadThatFailsAfterItsResponseRestoresThePolicyOfThePageOnScreen() async throws {
    let hold = FixtureServer.Hold()
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog, hold: hold)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertTrue(harness.tab.blocking.holdsLists)

    harness.applet.toggleBlocking()
    harness.applet.submit(address: harness.server.url("/held").absoluteString)

    await harness.eventually("the response took the choice") { !harness.tab.blocking.holdsLists }

    hold.abort()

    await harness.eventually("the load ends") { !harness.tab.isLoading }

    XCTAssertEqual(harness.applet.title, "page-a")
    XCTAssertTrue(harness.tab.blocking.holdsLists, "the failed load's choice was undone")

    let reached = await lateFetch(harness, "/blocked/late-failed")

    XCTAssertEqual(reached, "blocked")
  }

  /// Catches a slow load that takes the choice made when it ends, not the one made when it began.
  func testASlowLoadTakesTheChoiceMadeWhenItStartedNotWhenItEnded() async throws {
    let stall = FixtureServer.Hold()
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog, stall: stall)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    harness.applet.toggleBlocking()
    harness.applet.submit(address: harness.server.url("/slow").absoluteString)

    await harness.eventually("the slow request arrives") { harness.count("GET", "/slow") == 1 }

    XCTAssertTrue(harness.tab.blocking.holdsLists, "nothing changes before the response")

    harness.applet.toggleBlocking()
    stall.release()

    await harness.host.until("the slow page shows") {
      harness.applet.title == "slow" && !harness.tab.isLoading
    }

    XCTAssertFalse(harness.tab.blocking.holdsLists, "the load took the choice it started with")
  }

  /// Catches a page restored from the page cache that keeps the policy it left under. Such a page
  /// sends no request and gets no response decision, so only the commit can apply the choice.
  func testAStepBackAppliesTheChoiceMadeSinceThePageWasLeft() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")
    await harness.load("/page/b", expecting: "page-b")

    harness.applet.toggleBlocking()
    harness.applet.goBack()

    await harness.host.until("the earlier page shows") {
      harness.applet.title == "page-a" && !harness.tab.isLoading
    }

    XCTAssertFalse(harness.tab.blocking.holdsLists)

    let reached = await lateFetch(harness, "/blocked/late-back")

    XCTAssertEqual(reached, "reached")
  }

  func testRestoredHistoryLoadsUnderTheTabsChoice() async throws {
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")
    await harness.load("/page/b", expecting: "page-b")

    let state = try XCTUnwrap(harness.tab.webView.interactionState as? Data)

    harness.applet.openTab()

    let restored = harness.tab

    restored.webView.interactionState = state

    await harness.host.until("the restored page shows") {
      harness.applet.title == "page-b" && !restored.isLoading
    }

    XCTAssertTrue(restored.blocking.holdsLists)
    XCTAssertEqual(blocked(harness, "b"), 0, "the restored load's image was blocked too")
  }

  /// Catches a sub-frame's response that changes the page's policy. The page keeps its own
  /// policy after a toggle, and a frame that finishes later must not apply it.
  func testASubFramesResponseNeverChangesThePolicyOfThePage() async throws {
    let stall = FixtureServer.Hold()
    let catalog = try await catalog(in: folder())
    let harness = try await harness(catalog, stall: stall)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/framed").absoluteString)

    await harness.eventually("the frame is asked for") {
      harness.applet.title == "framed-host" && harness.count("GET", "/frame-body") == 1
    }

    XCTAssertTrue(harness.tab.blocking.holdsLists)

    harness.applet.toggleBlocking()
    stall.release()

    await harness.eventually("the frame finishes") { !harness.tab.isLoading }

    XCTAssertTrue(harness.tab.blocking.holdsLists)

    let reached = await lateFetch(harness, "/blocked/late-frame")

    XCTAssertEqual(reached, "blocked")
  }

  // MARK: A link inside the page

  /// Catches a link to a fragment that waits for the lists, and so is cancelled when they failed.
  /// The page on screen is the same document afterward, so nothing needs preparing.
  func testALinkToAFragmentOfThePageNeverWaitsForTheLists() async throws {
    let directory = folder()
    let first = try await catalog(in: directory)
    let source = try XCTUnwrap(first.rows.first?.source)

    try FileManager.default.removeItem(
      at: directory.appending(path: "Sources").appending(path: source.sourceFileName))
    try FileManager.default.removeItem(at: directory.appending(path: "Compiled"))

    let catalog = try await catalog(in: directory, importing: false)

    guard case .failed = catalog.readiness else { return XCTFail("the lists failed to prepare") }
    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.toggleBlocking()

    await harness.load("/hash", expecting: "hash")

    harness.applet.toggleBlocking()

    await harness.run("document.getElementById('l').click()")

    await harness.host.until("the page moves to the fragment") {
      harness.applet.title == "hashed"
    }

    await harness.eventually("the link's decision is made") { !harness.tab.blocking.isWaiting }

    XCTAssertFalse(harness.posts.contains { $0.text.contains("Did not load") })
  }

  // MARK: Changes before the read, and two builds

  /// Catches a change made before the catalog's read ends, which would write a catalog that holds
  /// only the new list over the one on disk.
  func testAnImportBeforeTheCatalogHasReadItsFileKeepsTheListsOnDisk() async throws {
    let directory = folder()

    _ = try await catalog(in: directory)

    let fresh = ContentBlockingCatalog(directory: directory)

    try await fresh.importList(Self.rules, name: "Second")

    XCTAssertEqual(fresh.rows.map(\.source.name), ["Test list", "Second"])

    let again = try await catalog(in: directory, importing: false)

    XCTAssertEqual(again.rows.map(\.source.name), ["Test list", "Second"])
  }

  func testARemovalBeforeTheCatalogHasReadItsFileRemovesTheNamedList() async throws {
    let directory = folder()
    let seeded = try await catalog(in: directory)
    let id = try XCTUnwrap(seeded.rows.first?.source.id)

    let fresh = ContentBlockingCatalog(directory: directory)

    try await fresh.remove(id)

    XCTAssertTrue(fresh.rows.isEmpty)

    let again = try await catalog(in: directory, importing: false)

    XCTAssertTrue(again.rows.isEmpty)
  }

  /// Catches a save that writes the launch snapshot over the file. Two builds on one folder each
  /// add a list. The file keeps both, and the lists it held before.
  func testTwoCatalogsOnOneFolderNeverOverwriteEachOthersLists() async throws {
    let directory = folder()

    _ = try await catalog(in: directory)

    let one = try await catalog(in: directory, importing: false)
    let two = try await catalog(in: directory, importing: false)

    try await one.importList(Self.rules, name: "From one")
    try await two.importList(Self.rules, name: "From two")

    let third = try await catalog(in: directory, importing: false)

    XCTAssertEqual(third.rows.map(\.source.name), ["Test list", "From one", "From two"])

    let removed = try XCTUnwrap(one.rows.first(where: { $0.source.name == "From one" })?.source.id)

    try await one.remove(removed)

    let fourth = try await catalog(in: directory, importing: false)

    XCTAssertEqual(fourth.rows.map(\.source.name), ["Test list", "From two"])
  }

  func testTheRoomIsCountedOnTheFileNotOnWhatOneCatalogLoaded() async throws {
    let directory = folder()
    let one = try await catalog(in: directory, importing: false)
    let two = try await catalog(in: directory, importing: false)

    for index in 0..<(ContentBlockingBounds.maxSources - 1) {
      try await one.importList(Self.rules, name: "One \(index)")
    }

    try await two.importList(Self.rules, name: "Two")

    do {
      try await one.importList(Self.rules, name: "Over")
      XCTFail("the file is full")
    } catch {
      if case .catalogFull = error {} else { XCTFail("wrong error: \(error)") }
    }

    let third = try await catalog(in: directory, importing: false)

    XCTAssertEqual(third.rows.count, ContentBlockingBounds.maxSources)
  }

  func testACatalogThatBecameNewerWhileRunningIsNotWrittenOver() async throws {
    let directory = folder()
    let catalog = try await catalog(in: directory, importing: false)
    let file = directory.appending(path: "catalog.json")
    let newer = Data(#"{"version":2,"entries":[{"future":true}]}"#.utf8)

    try newer.write(to: file)

    do {
      try await catalog.importList(Self.rules, name: "Late")
      XCTFail("the import is refused")
    } catch {
      XCTAssertEqual(error, .storedByNewerBuild)
    }

    XCTAssertEqual(try Data(contentsOf: file), newer)
  }

  // MARK: A catalog that did not read

  /// Catches a catalog whose file failed to read that fails every load until relaunch. A load
  /// that meets the failure reads the file again.
  func testAFailedReadOfTheCatalogIsTriedAgainByTheNextLoad() async throws {
    let directory = folder()
    let file = directory.appending(path: "catalog.json")

    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)

    let catalog = ContentBlockingCatalog(directory: directory)

    catalog.start()
    await settle(catalog)

    XCTAssertEqual(catalog.readiness, .failed("The saved list catalog could not be read."))

    let harness = try await harness(catalog)
    defer { harness.stop() }

    harness.applet.submit(address: harness.server.url("/page/a").absoluteString)

    await harness.host.until("the failure is posted") {
      harness.posts.contains { $0.text.contains("The saved list catalog could not be read.") }
    }

    let notice = try XCTUnwrap(harness.posts.last?.text)

    XCTAssertTrue(notice.contains("Window > Content Blocking Lists"), notice)
    XCTAssertTrue(harness.server.requests.isEmpty)

    try FileManager.default.removeItem(at: file)

    let seed = ContentBlockingCatalog(directory: directory)

    try await seed.importList(Self.rules, name: "Seeded")

    harness.applet.submit(address: harness.server.url("/page/b").absoluteString)

    await harness.host.until("the retry loads the page") {
      harness.applet.title == "page-b" && !harness.tab.isLoading
    }

    XCTAssertEqual(blocked(harness, "b"), 0, "the second load read the catalog and was protected")
    XCTAssertEqual(catalog.rows.map(\.source.name), ["Seeded"])
    XCTAssertFalse(catalog.isReadOnly)
  }

  // MARK: What a rule list means to each reader

  /// Pins what the checks rely on. A rule that repeats a key reads the same in the check and in
  /// WebKit, so a list never passes the check as one thing and compiles as another. Both readers
  /// keep the last of two equal keys.
  func testARepeatedKeyInARuleMeansTheSameToTheCheckAndToWebKit() async throws {
    let lastBlocks = Data(
      #"[{"trigger":{"url-filter":"/never/"},"trigger":{"url-filter":"/blocked/"},"action":{"type":"block"}}]"#
        .utf8)
    let firstBlocks = Data(
      #"[{"trigger":{"url-filter":"/blocked/"},"trigger":{"url-filter":"/never/"},"action":{"type":"block"}}]"#
        .utf8)

    let catalog = try await catalog(in: folder(), importing: false)

    try await catalog.importList(lastBlocks, name: "Last")

    let harness = try await harness(catalog)
    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(blocked(harness, "a"), 0, "the last trigger is the one WebKit used")

    try await catalog.remove(try XCTUnwrap(catalog.rows.first?.source.id))
    try await catalog.importList(firstBlocks, name: "First")

    await harness.load("/page/c", expecting: "page-c")

    XCTAssertEqual(blocked(harness, "c"), 1, "the first trigger was not the one WebKit used")
  }
}
