import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// Catches the maps and the positions drifting from the tab array. A seeded random sequence of
/// opens, closes, selections, and owner changes runs against one pane. After each step the
/// published entries, the ID map, the positions, and the selection are compared against a full
/// rebuild from the tab array.
@MainActor
final class BrowserTabDriftTests: XCTestCase {
  private struct Generator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407

      return state
    }
  }

  /// The title a tab should show, worked out from the tab's own fields. The titles this test
  /// writes are plain, so no cleaning applies.
  private static func expectedTitle(of tab: BrowserTab) -> String {
    tab.pageTitle ?? tab.record.title ?? tab.currentURL?.host(percentEncoded: false)
      ?? tab.record.url.flatMap { URL(string: $0)?.host(percentEncoded: false) } ?? "Browser"
  }

  private func expectedMarkers(of tab: BrowserTab, in applet: BrowserApplet) -> AppletMarkerSet {
    var markers = AppletMarkerSet()

    if let marker = applet.authority.marker(forTabOwnedBy: applet.tabOwners[tab.id]) {
      markers.insert(marker)
    }

    if tab.isPausedByDebugger { markers.insert(AppletMarker(kind: .paused)) }

    if (applet.sparedTabs.contains(tab.id) || applet.rebuildWaiting.contains(tab.id))
      && tab.isScripted
    {
      markers.insert(AppletMarker(kind: .runEnded, actions: [.rebuildTab]))
    }

    return markers
  }

  private func assertAgrees(
    _ applet: BrowserApplet, step: Int, file: StaticString = #filePath, line: UInt = #line
  ) {
    let tabs = applet.tabs
    let entries = applet.store.entries

    XCTAssertEqual(entries.map(\.id), tabs.map(\.id), "step \(step)", file: file, line: line)
    XCTAssertEqual(
      entries.map(\.position), Array(tabs.indices), "step \(step)", file: file, line: line)
    XCTAssertEqual(
      Set(applet.tabByID.keys), Set(tabs.map(\.id)), "step \(step)", file: file, line: line)
    XCTAssertEqual(
      applet.store.selected, tabs[applet.selectedIndex].id, "step \(step)", file: file, line: line)
    XCTAssertEqual(
      applet.publishedTabs.selected, applet.tab.id, "step \(step)", file: file, line: line)
    XCTAssertEqual(
      entries.map(\.title), tabs.map { Self.expectedTitle(of: $0) }, "step \(step)", file: file,
      line: line)
    XCTAssertEqual(
      entries.map(\.markers), tabs.map { expectedMarkers(of: $0, in: applet) }, "step \(step)",
      file: file, line: line)

    var rebuilt: [AppletTabID: AppletCaller] = [:]

    for (id, owner) in applet.tabOwners { rebuilt[id] = owner }

    for owner in Set(applet.tabOwners.values) {
      XCTAssertEqual(
        Set(applet.ownedTabs(of: owner)),
        Set(applet.tabOwners.filter { $0.value == owner }.keys), "step \(step)", file: file,
        line: line)
    }

    XCTAssertEqual(
      applet.scriptOpenedCount, tabs.filter(\.isScriptOpened).count, "step \(step)", file: file,
      line: line)
  }

  func testARandomSequenceKeepsEveryMapAgreeingWithTheTabArray() async throws {
    let applet = try BrowserTabBoundTests.restored(12)
    defer { applet.close() }

    var random = Generator(state: 20_261_208)
    let owners = [AppletCaller(grant: "connection 1"), AppletCaller(grant: "connection 2")]

    for step in 0..<300 {
      switch Int.random(in: 0..<8, using: &random) {
      case 0:
        if applet.tabs.count < 40 { applet.openTab() }

      case 1:
        let ids = applet.tabs.map(\.id).shuffled(using: &random).prefix(
          Int.random(in: 1...3, using: &random))

        _ = await applet.closeTabs(ids: Array(ids))

      case 2:
        applet.selectTab(at: Int.random(in: 0..<applet.tabs.count, using: &random))

      case 3:
        let id = applet.tabs[Int.random(in: 0..<applet.tabs.count, using: &random)].id

        applet.setOwner(owners.randomElement(using: &random), for: id)

      case 4:
        let index = Int.random(in: 0..<applet.tabs.count, using: &random)

        applet.refresh(.changed(applet.tabs[index].id))

      case 5:
        let links = Int.random(in: 2...5, using: &random)

        for number in 0..<links where applet.tabs.count < 40 {
          applet.openLink(URL(string: "https://example.test/link/\(step)/\(number)")!)
        }

      case 6:
        let tab = applet.tabs[Int.random(in: 0..<applet.tabs.count, using: &random)]

        tab.webViewWebContentProcessDidTerminate(tab.webView)

      default:
        let opener = applet.tabs[Int.random(in: 0..<applet.tabs.count, using: &random)]

        if applet.tabs.count < 40 {
          _ = applet.tab(
            opener, openWindowWith: WKWebViewConfiguration(),
            for: BrowserTabBoundTests.FakeAction(URL(string: "https://example.test/pop/\(step)")!),
            byUser: Bool.random(using: &random), program: nil)
        }
      }

      assertAgrees(applet, step: step)
    }
  }

  /// Catches a title or an address change that leaves the entry behind. Pages with their own titles
  /// load in two tabs, then the first navigates to a page with another title. After each settle
  /// the entries match the page titles read from the web views.
  func testATitleAndAnAddressChangeReachTheEntry() async throws {
    let harness = try await BrowserHarness.make(
      hosting: .window,
      handler: { request in Pages.page(String(request.path.dropFirst()).uppercased()) })
    defer { harness.stop() }

    await harness.load("/one", expecting: "ONE")

    harness.applet.openTab()
    await harness.load("/two", expecting: "TWO")
    assertAgrees(harness.applet, step: 0)
    XCTAssertEqual(harness.applet.store.entries.map(\.title), ["ONE", "TWO"])

    harness.applet.selectTab(at: 0)
    await harness.load("/three", expecting: "THREE")
    assertAgrees(harness.applet, step: 1)
    XCTAssertEqual(harness.applet.store.entries.map(\.title), ["THREE", "TWO"])
  }
}
