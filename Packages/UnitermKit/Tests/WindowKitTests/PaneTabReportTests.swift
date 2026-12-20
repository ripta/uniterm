import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import PaneModel
import WebKit
import XCTest

@testable import BrowserApplet
@testable import WindowKit

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}

/// What the window does with an applet's tab report, against a real browser pane of 1,000 tabs.
/// Each test counts the entries the report makes anyone read, and asserts a constant, never a time.
/// The palette's wake is injected and left unfired, so the counts are the report handler's alone.
@MainActor
final class PaneTabReportTests: XCTestCase {
  private static let large = 1_000

  private var fixture: WindowFixture!
  private var browser: BrowserApplet!
  private var wake: WakeScheduler!
  private var updates: [(pane: NodeID, update: PaneTabUpdate)] = []

  override func tearDown() async throws {
    fixture?.cleanUp()
    fixture = nil
    browser = nil
    wake = nil
  }

  private var controller: MainWindowController { fixture.controller }

  override func setUpWithError() throws {
    let services = BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]))

    let tabs = (0..<Self.large).map {
      BrowserDescription.Tab(url: "https://example.test/page/\($0)", title: "Tab title \($0)")
    }

    let description = try AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: JSONValue(encoding: BrowserDescription(tabs: tabs, selected: 0)))

    browser = try BrowserApplet(
      restoring: description, dataStore: WKWebsiteDataStore.nonPersistent(), services: services)

    let made = browser!

    fixture = try WindowFixture(
      appletTypes: [BrowserApplet.typeDeclaration], firstApplet: { made })
    wake = WakeScheduler()

    let wake = wake!

    controller.paletteWake = { delay, action in _ = wake.schedule(delay, action) }
    controller.paneTabUpdateSink = { [unowned self] pane, update in
      updates.append((pane, update))
    }

    controller.showCommandPalette()
  }

  private var held: Int {
    controller.placeIdentities.tabIdentityCount(
      in: controller.focusedPane, of: controller.scriptWindowID)
  }

  /// Catches a window that reads more than the tab a report names. One retitle of one tab reads one
  /// entry for the window and walks no other, at 1,000 tabs. The value the sink gets names that tab
  /// with its title, and carries no whole list.
  func testAReportNamingOneTabReadsOneTabWithNoScan() throws {
    let target = browser.tabs[500]

    _ = target.entry.update(title: "moved off the title", markers: AppletMarkerSet())

    let before = browser.store.entryReads

    browser.refresh(.changed(target.id))

    let update = try XCTUnwrap(updates.first?.update)

    XCTAssertEqual(updates.count, 1)
    XCTAssertEqual(update.changed.map(\.id), [target.id])
    XCTAssertEqual(update.changed.first?.title, "Tab title 500")
    XCTAssertNil(update.whole)
    XCTAssertTrue(update.inserted.isEmpty)
    XCTAssertTrue(update.removed.isEmpty)
    XCTAssertEqual(update.count, Self.large)
    XCTAssertEqual(wake.pending.count, 1, "the report schedules one wake and runs none")
    XCTAssertLessThanOrEqual(browser.store.entryReads - before, 40)
  }

  /// Catches a report that names no tab but makes the window read one, drop an identity, or wake
  /// the palette. A change that names no tab returns at once. A selection move names no tab either.
  func testAReportThatNamesNoTabTouchesNoTab() {
    let id = browser.tabs[3].id
    let identity = controller.placeIdentities.tab(
      id, in: controller.focusedPane, of: controller.scriptWindowID)
    let before = browser.store.entryReads

    controller.appletTabsDidChange(browser, change: .none)

    XCTAssertTrue(updates.isEmpty)
    XCTAssertTrue(wake.pending.isEmpty)
    XCTAssertEqual(browser.store.entryReads, before)
    XCTAssertEqual(held, 1)
    XCTAssertNotNil(controller.placeIdentities.place(of: identity))

    controller.appletTabsDidChange(browser, change: .selection)

    XCTAssertEqual(updates.count, 1)
    XCTAssertTrue(updates[0].update.changed.isEmpty)
    XCTAssertTrue(updates[0].update.inserted.isEmpty)
    XCTAssertNil(updates[0].update.whole)
    XCTAssertEqual(browser.store.entryReads, before)
    XCTAssertEqual(held, 1)
  }

  /// Catches an insert the window reads by scanning. A tab that opens is read by its position.
  func testAnInsertIsReadByPosition() throws {
    browser.selectTab(at: 7)
    updates = []

    let opened = try XCTUnwrap(browser.openTab(startingIn: nil, for: nil))
    let update = try XCTUnwrap(updates.first?.update)

    XCTAssertEqual(updates.count, 1)
    XCTAssertEqual(update.inserted.map(\.position), [8])
    XCTAssertEqual(update.inserted.map(\.tab.id), [opened])
    XCTAssertEqual(update.selected, opened)
    XCTAssertEqual(update.count, Self.large + 1)
  }

  /// Catches a closed tab that does not reach the window by ID. One close reaches it with the ID, and
  /// the closed tab's identity goes. A tab the report does not name keeps its identity.
  func testAClosedBrowserTabReachesTheWindowByIDAndDropsItsIdentity() async throws {
    let pane = controller.focusedPane
    let window = controller.scriptWindowID
    let closing = browser.tabs[600].id
    let staying = browser.tabs[601].id

    let closedText = controller.placeIdentities.tab(closing, in: pane, of: window)
    let keptText = controller.placeIdentities.tab(staying, in: pane, of: window)

    _ = await browser.closeTabs(ids: [closing])

    XCTAssertEqual(updates.count, 1)
    XCTAssertEqual(updates[0].update.removed, [closing])
    XCTAssertNil(controller.placeIdentities.place(of: closedText))
    XCTAssertNotNil(controller.placeIdentities.place(of: keptText))
    XCTAssertEqual(held, 1)
  }

  /// Catches a Close Other Tabs that reaches the window as many reports, or as the whole list. Closing
  /// 999 tabs is one report naming every ID, and every one of their identities goes in that pass.
  func testCloseOtherTabsReachesTheWindowAsOneReportAndDropsEveryIdentity() async throws {
    let pane = controller.focusedPane
    let window = controller.scriptWindowID
    let kept = browser.tab.id
    let doomed = browser.tabs.map(\.id).filter { $0 != kept }

    let texts = doomed.prefix(50).map { controller.placeIdentities.tab($0, in: pane, of: window) }
    let keptText = controller.placeIdentities.tab(kept, in: pane, of: window)

    XCTAssertEqual(held, 51)

    let result = await browser.closeTabs(ids: doomed)

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(updates.count, 1)
    XCTAssertEqual(updates[0].update.removed, Set(doomed))
    XCTAssertNil(updates[0].update.whole)
    XCTAssertTrue(texts.allSatisfy { controller.placeIdentities.place(of: $0) == nil })
    XCTAssertNotNil(controller.placeIdentities.place(of: keptText))
    XCTAssertEqual(held, 1)
  }

  /// Catches a whole-list report that walks every identity in the app. It asks the table about the
  /// pane's own tabs only, and prunes the ones the pane no longer lists. A tab the pane still lists
  /// keeps its identity.
  func testTheWholeListPrunesOnlyThisPanesIdentities() throws {
    let pane = controller.focusedPane
    let window = controller.scriptWindowID
    let live = browser.tabs[2].id
    let ghost = AppletTabID.make()

    let liveText = controller.placeIdentities.tab(live, in: pane, of: window)
    let ghostText = controller.placeIdentities.tab(ghost, in: pane, of: window)
    let elsewhere = controller.placeIdentities.tab(ghost, in: NodeID(rawValue: 9_999), of: window)

    controller.appletTabsDidChange(browser, change: .all)

    XCTAssertNotNil(controller.placeIdentities.place(of: liveText))
    XCTAssertNil(controller.placeIdentities.place(of: ghostText))
    XCTAssertNotNil(controller.placeIdentities.place(of: elsewhere))
    XCTAssertEqual(updates.last?.update.whole?.count, Self.large)
  }
}
