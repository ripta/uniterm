import AppKit
import AppletKit
import AppletTestSupport
import BrowserModel
import BrowserTestSupport
import XCTest

@testable import BrowserApplet

/// Plays the window's side of the saved-state revision against a real applet. It keeps the revision
/// and the content as of the last simulated save. A change report that sees a revision other than
/// the recorded one is a report the window would turn into a save. At the end of each operation,
/// content that differs from the last save must have been reported that way at least once, and the
/// revision must differ. A move that came after the report that needed it fails this check, since
/// the window saw no change and no later report arrives.
@MainActor
final class SavedStateWatch {
  let applet: BrowserApplet
  private var mark: UInt64
  private var saved: JSONValue
  private(set) var reportedChange = false
  private(set) var reports = 0

  init(applet: BrowserApplet, host: RecordingHost) throws {
    self.applet = applet
    self.mark = applet.savedStateRevision ?? 0
    self.saved = try Self.encode(applet)

    host.onChange = { [unowned self] _ in self.reported() }
  }

  static func encode(_ applet: BrowserApplet) throws -> JSONValue {
    try JSONValue(
      encoding: BrowserDescription(
        tabs: applet.tabs.map(\.record), selected: applet.selectedIndex))
  }

  private func reported() {
    reports += 1

    if applet.savedStateRevision != mark { reportedChange = true }
  }

  /// The checks that hold after every operation, then the simulated save. `quiet` says the
  /// operation changed nothing the layout holds.
  func settle(
    _ label: String, quiet: Bool = false, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let fresh = try Self.encode(applet)
    let saved = applet.savedDescription()

    XCTAssertEqual(
      saved.payload, fresh, "\(label): the kept payload drifted", file: file, line: line)
    XCTAssertEqual(
      saved, applet.describe().withoutUndoState, "\(label): saved differs from describe",
      file: file, line: line)

    if fresh != self.saved {
      XCTAssertTrue(
        reportedChange, "\(label): no report saw the moved revision, so the save never happens",
        file: file, line: line)
      XCTAssertNotEqual(
        applet.savedStateRevision, mark, "\(label): content changed and the revision did not",
        file: file, line: line)
    }

    if quiet {
      XCTAssertEqual(
        applet.savedStateRevision, mark, "\(label): a no-op moved the revision", file: file,
        line: line)
      XCTAssertFalse(reportedChange, "\(label): a no-op reported a change", file: file, line: line)
    }

    mark = applet.savedStateRevision ?? 0
    self.saved = fresh
    reportedChange = false
  }
}

/// The browser's saved-state revision and the encoded records it builds the saved description from.
/// A move that is missing or late is a save that never happens, and the user's tabs are gone at the
/// next launch. So the script test drives every command that changes the tab list, the selection, or
/// a tab's record, and checks each one against what a fresh encode gives.
@MainActor
final class BrowserSavedStateTests: XCTestCase {
  private nonisolated static let handler: FixtureServer.Handler = { request in
    switch request.path {
    case "/opener":
      return Pages.page(
        "OPENER",
        """
        <button id=go onclick="window.open('/signin')">go</button>
        <script>
        window.addEventListener('message', function (e) { document.title = 'got:' + e.data; });
        </script>
        """)

    case "/signin":
      return Pages.page(
        "SIGNIN", "<script>window.opener.postMessage('hello', '*'); window.close();</script>")

    case "/long1":
      return Pages.page(String(repeating: "x", count: 600) + "1")

    case "/same1", "/same2":
      return Pages.page("SAME")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private func make() async throws -> (BrowserHarness, SavedStateWatch) {
    let harness = try await BrowserHarness.make(hosting: .window, handler: Self.handler)
    let watch = try SavedStateWatch(applet: harness.applet, host: harness.host.recording)

    return (harness, watch)
  }

  private func step(
    _ watch: SavedStateWatch, _ label: String, quiet: Bool = false,
    file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void
  ) async throws {
    try await body()
    try watch.settle(label, quiet: quiet, file: file, line: line)
  }

  /// Catches an operation that changes the tab list, the selection, or a record and leaves the
  /// revision behind, or moves it after the report the window needs. The pane saves only when the
  /// revision moved, so a miss loses the change at the next launch. The script runs every command
  /// that writes `tabs`, `selectedIndex`, or a record. After each one the kept payload equals a
  /// fresh encode, the saved description equals the description without its undo part, and the
  /// window's own rule would have scheduled a save. The test asserts that the revision differs, not
  /// by how much.
  func testEveryMutatingCommandKeepsThePayloadAndMovesTheRevision() async throws {
    let (harness, watch) = try await make()
    defer { harness.stop() }

    let applet = harness.applet
    let server = harness.server

    try await step(watch, "load the first page") {
      await harness.load("/opener", expecting: "OPENER")
    }

    try await step(watch, "open a tab") { applet.openTab() }

    try await step(watch, "open a link") {
      XCTAssertTrue(applet.openLink(server.url("/a")))
      await harness.host.until("the link loads") {
        applet.title == "A" && !applet.tab.isLoading
      }
    }

    XCTAssertEqual(applet.tabCount, 3)

    try await step(watch, "select by index") { applet.selectTab(at: 0) }

    try await step(watch, "select by id") {
      XCTAssertTrue(applet.selectTab(id: applet.tabs[1].id))
    }

    try await step(watch, "select by number") { applet.selectTab(number: 3) }

    try await step(watch, "step forward") { applet.step(by: 1) }

    try await step(watch, "step back") { applet.step(by: -1) }

    try await step(watch, "reselect the selected tab", quiet: true) {
      applet.selectTab(at: applet.selectedTabIndex)
    }

    try await step(watch, "select the opener") { applet.selectTab(at: 0) }

    let tabsBeforePopup = applet.tabCount

    try await step(watch, "a pop-up from the selected tab") {
      await harness.run("window.open('/popup')")
      await harness.host.until("the pop-up loads") {
        applet.tabCount == tabsBeforePopup + 1 && applet.title == "POPUP" && !applet.tab.isLoading
      }
    }

    try await step(watch, "a pop-up from a background tab") {
      let background = applet.tabs[0]

      applet.selectTab(at: applet.tabCount - 1)
      _ = try await background.webView.evaluateJavaScript("window.open('/popup2'); void 0")

      await harness.eventually("the background pop-up opens and loads") {
        applet.tabCount == tabsBeforePopup + 2
          && applet.tabs.contains { $0.pageTitle == "POPUP2" && !$0.isLoading }
      }
    }

    try await step(watch, "a pop-up that closes itself") {
      applet.selectTab(at: 0)
      await harness.run("document.getElementById('go').click()")
      await harness.host.until("the sign-in pop-up came and went") {
        applet.tabCount == tabsBeforePopup + 2 && applet.title == "got:hello"
      }
    }

    try await step(watch, "close the selected tab") {
      applet.selectTab(at: applet.tabCount - 1)

      let result = await applet.closeTab(at: applet.selectedTabIndex)

      XCTAssertEqual(result, .closed)
    }

    try await step(watch, "close a tab left of the selection") {
      applet.selectTab(at: applet.tabCount - 1)

      let result = await applet.closeTab(at: 1)

      XCTAssertEqual(result, .closed)
    }

    try await step(watch, "close a tab right of the selection") {
      applet.selectTab(at: 0)

      let result = await applet.closeTab(at: applet.tabCount - 1)

      XCTAssertEqual(result, .closed)
    }

    try await step(watch, "close several tabs by id") {
      applet.openTab()
      applet.openTab()

      let result = await applet.closeTabs(ids: applet.tabs.suffix(2).map(\.id))

      XCTAssertEqual(result, .closed)
    }

    try await step(watch, "reopen a tab without selecting it") {
      let stamp = try XCTUnwrap(applet.closedTabStamps.first)

      XCTAssertNotEqual(
        applet.reopenTab(stamp: stamp, startingIn: .none, select: false), .missing)
    }

    try await step(watch, "reopen a tab and select it") {
      let stamp = try XCTUnwrap(applet.closedTabStamps.first)

      XCTAssertNotEqual(
        applet.reopenTab(stamp: stamp, startingIn: .none, select: true), .missing)
    }

    try await step(watch, "a background tab changes its address and title") {
      let background = applet.tabs[0]

      applet.selectTab(at: applet.tabCount - 1)

      _ = try await background.webView.evaluateJavaScript("location.href = '/moved'; void 0")

      await harness.eventually("the background tab moves") {
        background.record.url == server.url("/moved").absoluteString
          && background.record.title == "MOVED" && !background.isLoading
      }
    }

    try await step(watch, "a background tab changes only its title") {
      let background = applet.tabs[0]

      _ = try await background.webView.evaluateJavaScript("document.title = 'renamed'; void 0")

      await harness.eventually("the background title changes") {
        background.record.title == "renamed"
      }
    }
  }

  /// Catches a move that comes after the report in a command that reports in the middle. Selecting
  /// a restored tab whose stored address is refused loads it at once, and the refusal reports a
  /// change before the selection command returns. The selection write is the first write, so the
  /// move sits right after it. A move placed after the load would leave this report without it.
  func testSelectingARefusedRestoredTabMovesTheRevisionBeforeItsMidCommandReport() throws {
    let payload = try JSONValue(
      encoding: BrowserDescription(
        tabs: [
          .init(url: "https://example.test/ok", title: "Ok"),
          .init(url: "file:///etc/hosts", title: "Bad"),
        ], selected: 0))

    let applet = try BrowserApplet(
      restoring: AppletDescription(
        type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
        payload: payload),
      dataStore: .nonPersistent(), services: .testing())
    let host = EventHost()
    applet.host = host
    defer { applet.close() }

    let watch = try SavedStateWatch(applet: applet, host: host.recording)

    applet.start(origin: .restore)
    try watch.settle("start")

    applet.selectTab(at: 1)
    try watch.settle("select the refused tab")

    XCTAssertEqual(applet.selectedTabIndex, 1)
  }

  /// Catches held script tabs that are inserted before a move, since the loop loads each tab right
  /// after it inserts. A page opens past the limit, the pane asks, and a yes opens the rest. Each
  /// insert moves the revision before the load that follows it.
  func testAYesToHeldScriptTabsMovesTheRevisionForEachOpenedTab() async throws {
    let (harness, watch) = try await make()
    defer { harness.stop() }

    harness.host.recording.holdsQuestions = true

    await harness.load("/page", expecting: "PAGE")
    try watch.settle("load")

    let page = harness.tab

    _ = try await page.webView.evaluateJavaScript(
      """
      var opened = 0;
      for (var i = 0; i < 15; i++) { if (window.open('/p/' + i)) { opened += 1; } }
      opened
      """)

    await harness.host.until("the pane asks") {
      !harness.host.recording.confirmations.isEmpty
    }
    try watch.settle("the first ten open")

    harness.host.recording.pendingAnswer?.resume(returning: true)
    harness.host.recording.pendingAnswer = nil

    await harness.host.until("the rest open") { harness.applet.tabCount == 16 }
    try watch.settle("a yes opens the rest")
  }

  /// Catches a record or a payload that drifts from the layout's own encoding when a field is added.
  /// The kept form is built field by field, so the fields are pinned here. A new field on the
  /// description or the record fails this test, and the author then extends the kept form.
  func testTheKeptFormCoversEveryFieldOfTheDescriptionAndItsRecord() throws {
    XCTAssertEqual(
      Mirror(reflecting: BrowserDescription()).children.compactMap(\.label), ["tabs", "selected"])
    XCTAssertEqual(
      Mirror(reflecting: BrowserDescription.Tab()).children.compactMap(\.label),
      ["url", "title", "openedByGroupOwner"])

    let records: [BrowserDescription.Tab] = [
      .init(), .init(url: "https://example.test/a"), .init(title: "T"),
      .init(url: "https://example.test/b", title: "B"),
      .init(url: "https://example.test/c", title: "C", openedByGroupOwner: true),
      .init(openedByGroupOwner: true),
    ]

    for record in records {
      XCTAssertEqual(record.canonicalTree, try JSONValue(encoding: record))
      XCTAssertEqual(record.encodedTree, try JSONValue(encoding: record))
    }
  }

  /// Catches a saved description that differs from the layout's encoding for a pane with every
  /// field set. The protocol requirement reaches the browser's own answer through `any Applet`, and
  /// that answer builds no undo part. The default would call `describe()` and build one.
  func testTheSavedDescriptionEqualsAFreshEncodeAndBuildsNoUndoPart() throws {
    let tabs: [BrowserDescription.Tab] = (0..<4).map {
      .init(url: "https://example.test/\($0)", title: "Title \($0)")
    }
    let source = BrowserDescription(tabs: tabs, selected: 2)

    let applet = try BrowserApplet(
      restoring: AppletDescription(
        type: BrowserDescription.typeID, version: BrowserDescription.baseVersion,
        payload: try JSONValue(encoding: source)),
      dataStore: .nonPersistent(), services: .testing())
    defer { applet.close() }

    let held: any Applet = applet
    let undoBuilds = applet.undoPartBuilds
    let payloadBuilds = applet.payloadBuilds

    let saved = held.savedDescription()

    XCTAssertEqual(saved.payload, try JSONValue(encoding: source))
    XCTAssertEqual(saved.type, BrowserDescription.typeID)
    XCTAssertEqual(saved.version, BrowserDescription.baseVersion)
    XCTAssertNil(saved.undoState)
    XCTAssertEqual(applet.payloadBuilds, payloadBuilds + 1)
    XCTAssertEqual(applet.undoPartBuilds, undoBuilds, "the save built an undo part")
    XCTAssertEqual(held.savedStateRevision, applet.revision)
  }

  /// Catches a commit that does not move the revision, and a title that does when its stored form
  /// is unchanged. A page commits at a new address with the same title, so no title event follows,
  /// and the address alone must move the revision. A second title that differs only past the bound
  /// stores the same record, and moves nothing and encodes nothing.
  func testACommitMovesTheRevisionAndAnEqualBoundedTitleMovesNothing() async throws {
    let harness = try await BrowserHarness.make(handler: Self.handler)
    defer { harness.stop() }

    let applet = harness.applet

    func go(_ path: String) async {
      let address = harness.server.url(path).absoluteString

      applet.submit(address: address)
      await harness.eventually("\(path) commits") {
        harness.tab.record.url == address && !harness.tab.isLoading
          && harness.tab.pageTitle != nil
      }
    }

    await go("/same1")

    let before = try XCTUnwrap(applet.savedStateRevision)
    let encodes = harness.tab.recordEncodes

    await go("/same2")

    XCTAssertNotEqual(applet.savedStateRevision, before, "a commit moved nothing")
    XCTAssertGreaterThan(harness.tab.recordEncodes, encodes)

    await go("/long1")

    let bounded = try XCTUnwrap(harness.tab.record.title)

    XCTAssertEqual(bounded.count, BrowserDescription.maximumTitleCharacters)

    let settled = applet.savedStateRevision
    let settledEncodes = harness.tab.recordEncodes

    let longer = String(repeating: "x", count: 600) + "2"

    await harness.run("document.title = '\(longer)'")
    await harness.eventually("the page title changes") { harness.tab.pageTitle == longer }

    XCTAssertEqual(harness.tab.record.title, bounded)
    XCTAssertEqual(applet.savedStateRevision, settled, "an equal stored title moved the revision")
    XCTAssertEqual(harness.tab.recordEncodes, settledEncodes, "an equal stored title encoded")
  }

  /// The contract is that no cost of a change grows with the tab count. A small count cannot show
  /// that, since a walk over 10 tabs looks the same as no walk. The 10,000-tab size makes a walk or
  /// a whole-description rebuild show in the counts.
  ///
  /// Catches a title change that costs more than its own tab, or that builds a description. A burst
  /// of title changes in the selected tab moves the revision at each one and re-encodes that tab's
  /// record each time. No other tab encodes anything, and neither the saved description nor the undo
  /// part is built. The counts are the same at 10 tabs and at 10,000, which shows the change
  /// itself scales with nothing. `refresh` and the tab bar still walk every tab, and they belong to
  /// another proposal. This test does not time either.
  func testABurstOfTitleChangesCostsOneTabsEncodeAtAnyTabCount() async throws {
    let server = try await FixtureServer.start(handler: Self.handler)
    defer { server.stop() }

    for count in [10, 10_000] {
      var records: [BrowserDescription.Tab] = [
        .init(url: server.url("/start").absoluteString, title: "START")
      ]

      records += (1..<count).map {
        .init(url: "https://example.test/\($0)", title: "Tab \($0)")
      }

      let applet = try BrowserApplet(
        restoring: AppletDescription(
          type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
          payload: try JSONValue(encoding: BrowserDescription(tabs: records, selected: 0))),
        dataStore: .nonPersistent(), services: .testing())
      let harness = BrowserHarness(server: server, applet: applet, starting: false)

      applet.start(origin: .restore)

      await harness.eventually("the first tab loads") {
        applet.tab.pageTitle == "START" && !applet.tab.isLoading
      }

      let encodes = applet.tabs.map(\.recordEncodes)
      let payloadBuilds = applet.payloadBuilds
      let undoBuilds = applet.undoPartBuilds
      var revision = try XCTUnwrap(applet.savedStateRevision)

      XCTAssertEqual(encodes.dropFirst().reduce(0, +), 0, "a restored tab encoded at \(count) tabs")

      for index in 0..<20 {
        await harness.run("document.title = 't\(index)'")
        await harness.eventually("title \(index) is stored") {
          harness.tab.record.title == "t\(index)"
        }

        XCTAssertNotEqual(applet.savedStateRevision, revision, "title \(index) at \(count) tabs")

        revision = try XCTUnwrap(applet.savedStateRevision)
      }

      XCTAssertEqual(applet.tabs[0].recordEncodes, encodes[0] + 20, "at \(count) tabs")
      XCTAssertEqual(
        applet.tabs.map(\.recordEncodes).dropFirst().reduce(0, +), 0,
        "another tab encoded at \(count) tabs")
      XCTAssertEqual(applet.payloadBuilds, payloadBuilds, "a change built a saved description")
      XCTAssertEqual(applet.undoPartBuilds, undoBuilds, "a change built an undo part")

      harness.applet.close()
    }
  }
}
