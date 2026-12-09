import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import XCTest

@testable import BrowserApplet

/// What a restored pane loads, and when. A restore loads only the selected tab. A refused stored
/// address explains itself in the pane and keeps its text.
@MainActor
final class BrowserLazyRestoreTests: XCTestCase {
  private nonisolated static func titled() -> FixtureServer.Handler {
    { request in Pages.page(String(request.path.dropFirst()).uppercased()) }
  }

  private func restore(
    _ records: [BrowserDescription.Tab], selected: Int = 0
  ) throws -> BrowserApplet {
    let description = AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: try JSONValue(encoding: BrowserDescription(tabs: records, selected: selected)))

    return try BrowserApplet(
      restoring: description, dataStore: .nonPersistent(), services: .testing())
  }

  private func records(_ server: FixtureServer, _ paths: [String]) -> [BrowserDescription.Tab] {
    paths.map {
      BrowserDescription.Tab(url: server.url($0).absoluteString, title: String($0.dropFirst()))
    }
  }

  /// Catches a restore pair that drops the closed tabs, the saved history, or a record's tree. The
  /// registered step runs off the main thread. The value carries every record's tree for a build
  /// that adopts them, and the build keeps the closed tab that undo carries.
  func testTheRegisteredPairKeepsTheClosedTabsAndCarriesEachRecordsTree() async throws {
    let tabs: [BrowserDescription.Tab] = [
      .init(url: "https://example.test/a", title: "A"),
      .init(url: "https://example.test/b", title: "B"),
    ]

    let closed = BrowserDescription.ClosedTab(
      stamp: 7, index: 1, title: "Gone", tab: .init(url: "https://example.test/c", title: "C"),
      interactionState: nil)

    let description = AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: try JSONValue(encoding: BrowserDescription(tabs: tabs, selected: 1)),
      undoState: AppletUndoState(BrowserDescription.UndoState(closedTabs: [closed])))

    let value = try await Task.detached { try BrowserRestoreValue(description) }.value

    XCTAssertEqual(value.recordTrees.count, 2)
    XCTAssertEqual(value.recordTrees[1], try JSONValue(encoding: tabs[1]))

    let restorers = AppletRestorers([
      BrowserApplet.restoration(dataStore: .nonPersistent(), services: .testing())
    ])

    let prepared = await Task.detached { restorers.prepare(description) }.value

    MainThreadDecodeProbe.reset()

    let applet = try XCTUnwrap(try prepared.build() as? BrowserApplet)
    defer { applet.close() }

    XCTAssertEqual(MainThreadDecodeProbe.count, 0, "the build decoded on the main thread")

    let state = try XCTUnwrap(
      applet.describe().undoState?.value(as: BrowserDescription.UndoState.self))

    XCTAssertEqual(state.closedTabs.map(\.stamp), [7])
    XCTAssertEqual(applet.tabs.count, 2)
    XCTAssertEqual(applet.selectedIndex, 1)
  }

  /// Catches a restore that encodes each tab's record again, or a first save that does. A stored
  /// tree that equals the canonical tree for its record is adopted as it is, so the step encodes
  /// nothing, the build encodes nothing, and the first save encodes nothing. A tree with an
  /// explicit null or a key this build does not know is not canonical. The step encodes that one
  /// tab, off the main thread, and the saved payload holds the fresh encode and not the stored tree.
  func testARestoreEncodesNoRecordOnTheMainThreadAndTheFirstSaveEncodesNone() async throws {
    let tabs: [BrowserDescription.Tab] = [
      .init(url: "https://example.test/a", title: "A"),
      .init(url: "https://example.test/b"),
      .init(title: "C"),
    ]

    let canonical = AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: try JSONValue(encoding: BrowserDescription(tabs: tabs, selected: 1)))

    let value = try await Task.detached { try BrowserRestoreValue(canonical) }.value

    XCTAssertEqual(value.reencoded, 0)
    XCTAssertEqual(value.recordTrees, try tabs.map { try JSONValue(encoding: $0) })

    let applet = BrowserApplet(
      restored: value, dataStore: .nonPersistent(), services: .testing())
    defer { applet.close() }

    XCTAssertEqual(applet.tabs.map(\.recordEncodes), [0, 0, 0])

    let saved = applet.savedDescription()

    XCTAssertEqual(saved.payload, canonical.payload)
    XCTAssertEqual(applet.tabs.map(\.recordEncodes), [0, 0, 0], "the first save encoded")

    let messy = AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: .object([
        "selected": .number(0),
        "tabs": .array([
          .object(["url": .string("https://example.test/a"), "title": .string("A")]),
          .object([
            "url": .string("https://example.test/b"), "title": .null, "extra": .number(1),
          ]),
        ]),
      ]))

    let reencoded = try await Task.detached { try BrowserRestoreValue(messy) }.value

    XCTAssertEqual(reencoded.reencoded, 1)
    XCTAssertEqual(reencoded.recordTrees[0], try JSONValue(encoding: reencoded.description.tabs[0]))
    XCTAssertEqual(reencoded.recordTrees[1], try JSONValue(encoding: reencoded.description.tabs[1]))

    let rebuilt = BrowserApplet(
      restored: reencoded, dataStore: .nonPersistent(), services: .testing())
    defer { rebuilt.close() }

    XCTAssertEqual(rebuilt.tabs.map(\.recordEncodes), [0, 0])
    XCTAssertEqual(
      rebuilt.savedDescription().payload,
      try JSONValue(encoding: BrowserDescription(tabs: reencoded.description.tabs, selected: 0)))
  }

  /// Catches a refused stored address that leaves the pane blank and silent. The pane shows an
  /// explanation that names the address. The history gets one warning with no turn on the bar,
  /// since the pane already says it, and the description keeps the address through a save.
  func testARefusedStoredAddressExplainsItselfInThePaneAndKeepsItsText() throws {
    let applet = try restore([.init(url: "file:///etc/hosts", title: "Hosts")])
    let host = EventHost()
    applet.host = host
    defer { applet.close() }

    XCTAssertTrue(applet.content.errorPage.isHidden)

    applet.start(origin: .restore)

    let page = applet.content.errorPage

    XCTAssertFalse(page.isHidden, "the pane has no explanation")
    XCTAssertTrue(page.detailLabel.stringValue.contains("file:///etc/hosts"))
    XCTAssertTrue(page.actionButton.isHidden)

    XCTAssertEqual(host.recording.records.filter { $0.level == .warning }.count, 1)
    XCTAssertTrue(host.recording.posts.isEmpty, "the explanation also took a turn on the bar")

    let stored = try applet.describe().payload.decoded(as: BrowserDescription.self)

    XCTAssertEqual(stored.tabs, [.init(url: "file:///etc/hosts", title: "Hosts")])
  }

  /// Catches an explanation that outlives the user's own address, or a stored address dropped
  /// before the user navigates. A typed address clears the pane's explanation and replaces the
  /// stored address once the page commits.
  func testTheExplanationGoesAwayWhenTheUserNavigates() async throws {
    let server = try await FixtureServer.start(handler: Self.titled())
    defer { server.stop() }

    let applet = try restore([.init(url: "ftp://example.com/x", title: "Old")])
    let harness = BrowserHarness(server: server, applet: applet, starting: false)
    defer { harness.stop() }

    applet.start(origin: .restore)

    XCTAssertFalse(applet.content.errorPage.isHidden)

    applet.reload()

    XCTAssertFalse(applet.content.errorPage.isHidden, "Reload cleared a refused explanation")
    XCTAssertTrue(server.requests.isEmpty)

    await harness.load("/typed", expecting: "TYPED")

    XCTAssertTrue(applet.content.errorPage.isHidden)

    let stored = try applet.describe().payload.decoded(as: BrowserDescription.self)

    XCTAssertEqual(stored.tabs.first?.url, server.url("/typed").absoluteString)
  }

  /// Catches an explanation that follows the pane and not the tab. The refused tab explains
  /// itself. A tab selected from it shows its own page.
  func testTheExplanationBelongsToTheRefusedTab() async throws {
    let server = try await FixtureServer.start(handler: Self.titled())
    defer { server.stop() }

    var tabs = records(server, ["/ok"])
    tabs.insert(.init(url: "javascript:alert(1)", title: "Bad"), at: 0)

    let applet = try restore(tabs, selected: 0)
    let harness = BrowserHarness(server: server, applet: applet, starting: false)
    defer { harness.stop() }

    applet.start(origin: .restore)
    XCTAssertFalse(applet.content.errorPage.isHidden)

    applet.selectTab(at: 1)
    await harness.host.until("the second tab loads") {
      applet.title == "OK" && !applet.tab.isLoading
    }

    XCTAssertTrue(applet.content.errorPage.isHidden)

    applet.selectTab(at: 0)

    XCTAssertFalse(applet.content.errorPage.isHidden)
  }

  /// Catches a close that leaves the tab it selects unloaded, or loads it twice. The neighbour was
  /// restored and never looked at, so the close is its first selection, and it loads once.
  func testClosingATabLoadsTheNeighbourItSelectsOnce() async throws {
    let server = try await FixtureServer.start(handler: Self.titled())
    defer { server.stop() }

    let applet = try restore(records(server, ["/a", "/b", "/c"]), selected: 0)
    let harness = BrowserHarness(server: server, applet: applet, starting: false)
    defer { harness.stop() }

    applet.start(origin: .restore)
    await harness.host.until("the first tab loads") { applet.title == "A" && !applet.tab.isLoading }

    let closedResult = await applet.closeTab(at: 0)

    XCTAssertEqual(closedResult, .closed)

    await harness.host.until("the neighbour loads") { applet.title == "B" && !applet.tab.isLoading }

    XCTAssertEqual(server.requests.map(\.path), ["/a", "/b"])
  }

  /// Catches a refused tab that warns again each time it is selected. The first selection warned
  /// once, and a second visit adds nothing and keeps the explanation.
  func testReselectingARefusedTabAddsNoSecondWarning() async throws {
    let server = try await FixtureServer.start(handler: Self.titled())
    defer { server.stop() }

    var tabs = records(server, ["/ok"])
    tabs.insert(.init(url: "file:///etc/hosts", title: "Bad"), at: 0)

    let applet = try restore(tabs, selected: 0)
    let harness = BrowserHarness(server: server, applet: applet, starting: false)
    defer { harness.stop() }

    applet.start(origin: .restore)
    applet.selectTab(at: 1)
    applet.selectTab(at: 0)

    XCTAssertEqual(harness.host.recording.records.filter { $0.level == .warning }.count, 1)
    XCTAssertFalse(applet.content.errorPage.isHidden)
  }

  /// Catches an undo-only part from another shape that is applied to the wrong tabs. Records for
  /// two tabs do not fit a pane of one, so the tab loads fresh from its address with no history.
  func testRecordsThatDoNotFitTheTabsAreIgnoredAndTheTabLoadsFresh() async throws {
    let first = try await BrowserHarness.make(handler: Self.titled())
    defer { first.stop() }

    await first.load("/a", expecting: "A")
    await first.load("/b", expecting: "B")

    let described = first.applet.describe()
    let state = try XCTUnwrap(described.undoState?.value(as: BrowserDescription.UndoState.self))
    let record = try XCTUnwrap(state.tabStates.first ?? nil)

    first.applet.close()

    let skewed = AppletDescription(
      type: described.type, version: described.version, payload: described.payload,
      undoState: AppletUndoState(
        BrowserDescription.UndoState(closedTabs: [], tabStates: [record, record])))
    let rebuilt = try BrowserApplet(
      restoring: skewed, dataStore: .nonPersistent(), services: .testing())
    let second = BrowserHarness(server: first.server, applet: rebuilt, starting: false)
    defer { rebuilt.close() }

    rebuilt.start(origin: .restore)
    await second.host.until("the tab loads fresh") {
      rebuilt.title == "B" && !rebuilt.tab.isLoading
    }

    XCTAssertFalse(rebuilt.canGoBack, "records for another shape were applied")
  }

  /// Catches a refused address that reaches the pane as a stored layout wrote it. A bidirectional
  /// override, a line break, and a long run of combining marks never show.
  func testARefusedAddressIsCleanedBeforeItReachesThePane() throws {
    let hostile =
      "ftp://x/\u{202E}exe.txt\nsecond" + String(repeating: "\u{0301}", count: 5000)
    let applet = try restore([.init(url: hostile, title: "Bad")])
    let host = EventHost()
    applet.host = host
    defer { applet.close() }

    applet.start(origin: .restore)

    let detail = applet.content.errorPage.detailLabel.stringValue

    XCTAssertFalse(detail.contains("\u{202E}"))
    XCTAssertFalse(detail.contains("\n\n"))
    XCTAssertFalse(detail.contains("exe.txt\nsecond"))
    XCTAssertLessThan(detail.utf8.count, 1000)

    let recorded = host.recording.records.first?.text ?? ""

    XCTAssertFalse(recorded.contains("\u{202E}"))
    XCTAssertLessThan(recorded.utf8.count, 1000)
  }

  /// Catches a restore origin that outlives the restore load. The user's real click on a link in a
  /// restored tab is a user action, so it goes to the window as the user's. The window refuses a
  /// scheme no app handles and posts that as a turn on the bar, so the pane posts nothing of its
  /// own, and in particular nothing as the lesser unseen signal the restore's notices use.
  func testARealClickInARestoredTabGoesToTheWindowAsTheUsersAndPostsNoDemotedNotice() async throws {
    let server = try await FixtureServer.start { request in
      Pages.page("Link", "<a id=l href=\"ftp://example.invalid/x\">x</a>")
    }
    defer { server.stop() }

    let applet = try restore([.init(url: server.url("/link").absoluteString, title: "Link")])
    let harness = BrowserHarness(server: server, applet: applet, starting: false)
    defer { harness.stop() }

    applet.start(origin: .restore)

    await harness.host.until("the restored page loads") {
      applet.title == "Link" && !applet.tab.isLoading
    }

    harness.host.recording.linkOutcome = .refused
    harness.host.recording.forgetSent()
    harness.tab.noteMouseUp()
    await harness.run("document.getElementById('l').click()")
    await harness.host.until("the window is asked") {
      !harness.host.recording.openedLinks.isEmpty && !harness.tab.isAskingToOpenApp
    }

    let request = try XCTUnwrap(harness.host.recording.requests.first)

    XCTAssertEqual(request.caller, .user)
    XCTAssertEqual(request.url.absoluteString, "ftp://example.invalid/x")
    XCTAssertTrue(harness.host.recording.attentions.isEmpty)
    XCTAssertTrue(harness.posts.isEmpty, "the refusal is the window's to post")
  }
}
