import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// What the browser's tab bar and refresh cost as the tab count grows. The rows print milliseconds
/// and assert counts, never times. The printed numbers go in the proposal's As built block.
///
/// The whole file runs only when `UNITERM_BROWSER_TAB_COST` is set, since a 50,000-tab restore
/// takes several seconds in a debug build. Each row isolates one cost: the tab objects alone, the
/// whole restoring init, a repeat refresh for each kind of change, the bar's first update, a
/// selection-only update, a layout pass, a theme apply, one open, and one close.
@MainActor
final class BrowserTabScaleTests: XCTestCase {
  private static let gate = "UNITERM_BROWSER_TAB_COST"

  private func requireGate() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[Self.gate] != nil, "set \(Self.gate) to measure")
  }

  private func records(_ count: Int) -> [BrowserDescription.Tab] {
    (0..<count).map {
      .init(
        url: "https://example.test/page/" + String(format: "%024d", $0),
        title: "Tab title number " + String(format: "%08d", $0))
    }
  }

  private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
      + Double(duration.components.attoseconds) / 1_000_000_000_000_000
  }

  private func time(_ work: () -> Void) -> Double {
    milliseconds(ContinuousClock().measure(work))
  }

  private func fastest(_ runs: Int = 5, _ work: () -> Void) -> Double {
    (0..<runs).map { _ in time(work) }.min() ?? 0
  }

  private func format(_ value: Double) -> String {
    String(format: "%.3f", value)
  }

  private func measure(_ count: Int) async throws {
    let services = BrowserServices.testing()
    let store = WKWebsiteDataStore.nonPersistent()
    let source = records(count)
    let trees = source.map(\.encodedTree)

    let objects = fastest(3) {
      let built = zip(source, trees).map { record, tree in
        BrowserTab(
          id: .make(), record: record, encoded: tree, dataStore: store, hsts: services.hsts,
          clock: services.clock, hang: services.hang)
      }

      XCTAssertEqual(built.count, count)
    }

    let description = try AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: JSONValue(encoding: BrowserDescription(tabs: source, selected: 0)))
    let value = try BrowserRestoreValue(description)

    var applet: BrowserApplet?

    let restoreInit = time {
      applet = BrowserApplet(restored: value, dataStore: store, services: services)
    }

    let built = try XCTUnwrap(applet)
    defer { built.close() }

    let paneRefresh = fastest(3) { built.refresh(.pane) }
    let tabRefresh = fastest(3) { built.refresh(.tab(built.tabs[count / 2])) }
    let noTabRefresh = fastest(3) { built.refresh(.noTab) }
    let selectionRefresh = fastest(3) { built.refresh(.selection) }

    let bar = AppletTabBar(frame: NSRect(x: 0, y: 0, width: 1200, height: AppletTabBar.height))
    let barFirst = time {
      bar.update(list: built.publishedTabs, canOpenTab: true)
      bar.layoutSubtreeIfNeeded()
    }

    let barSelection = fastest {
      bar.update(list: built.publishedTabs, canOpenTab: true)
      bar.layoutSubtreeIfNeeded()
    }

    let barLayout = fastest {
      bar.needsLayout = true
      bar.layoutSubtreeIfNeeded()
    }

    let barTheme = fastest { bar.apply(.mocha) }

    var step = 0

    let select = fastest {
      step += 1
      built.selectTab(at: (count / 3) + step)
    }

    let open = fastest { built.openTab() }
    var closeSamples: [Double] = []

    for _ in 0..<3 {
      let start = ContinuousClock.now
      _ = await built.closeTab(at: count / 2)
      closeSamples.append(milliseconds(ContinuousClock.now - start))
    }

    print(
      "TAB-SCALE tabs=\(count) tab_objects_ms=\(format(objects)) restoring_init_ms=\(format(restoreInit)) "
        + "pane_refresh_ms=\(format(paneRefresh)) tab_refresh_ms=\(format(tabRefresh)) "
        + "no_tab_refresh_ms=\(format(noTabRefresh)) selection_refresh_ms=\(format(selectionRefresh)) "
        + "bar_first_update_ms=\(format(barFirst)) bar_repeat_update_ms=\(format(barSelection)) "
        + "bar_layout_ms=\(format(barLayout)) bar_theme_ms=\(format(barTheme)) "
        + "select_ms=\(format(select)) open_ms=\(format(open)) "
        + "close_ms=\(format(closeSamples.min() ?? 0))")
  }

  func testTabCostByTabCount() async throws {
    try requireGate()

    for count in [1_000, 10_000] { try await measure(count) }
  }

  func testTabCostAtFiftyThousandTabs() async throws {
    try requireGate()

    try await measure(50_000)
  }
}
