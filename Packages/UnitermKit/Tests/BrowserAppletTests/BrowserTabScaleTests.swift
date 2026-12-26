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
final class BrowserTabScaleTests: XCTestCase, ScaleMeasuring {
  private static let gate = "UNITERM_BROWSER_TAB_COST"

  private func requireGate() throws {
    try requireCostGate(Self.gate)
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
          blocking: services.makeTabBlocking(), clock: services.clock, hang: services.hang)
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

    let paneRefresh = fastest(3) { built.refresh(.all) }
    let tabRefresh = fastest(3) { built.refresh(.changed(built.tabs[count / 2].id)) }
    let noTabRefresh = fastest(3) { built.refresh(.none) }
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

  /// Times the open of a tab-set file just under 32 MiB, from the file read to the pane's first tab
  /// shown, for two shapes: addresses near 1 KiB each, and short addresses, which make the most
  /// tabs a file of that size holds. Each row prints the read and parse with the records built,
  /// the trees built once the open goes ahead, the pane's init, and its start, which shows the
  /// selected tab.
  func testOpeningA32MiBTabSetFile() throws {
    try requireGate()

    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-tab-open-cost-\(UUID().uuidString)", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    for (shape, pad) in [("long", 1000), ("short", 0)] {
      let url = folder.appending(path: "\(shape).uniterm-tabs")
      let bytes = tabSetFile(nearly: TabSet.maximumFileBytes, pad: pad)

      try bytes.write(to: url)

      var prepared: PreparedSource?

      let read = time {
        prepared = try? BrowserApplet.prepareTabFile(
          url, type: TabSetFormat.tabSet.identifier, contents: try checked(url)
        )
        .get()
      }

      let source = try XCTUnwrap(prepared)
      var completed: PreparedSource?

      let trees = time { completed = BrowserApplet.completeTabFile(source) }

      let tabs = try XCTUnwrap(completed?.payload as? PreparedTabs)
      var applet: BrowserApplet?

      let build = time {
        applet = BrowserApplet(opening: tabs, dataStore: .nonPersistent(), services: .testing())
      }

      let built = try XCTUnwrap(applet)
      defer { built.close() }

      let start = time { built.start(origin: .user) }

      XCTAssertLessThanOrEqual(bytes.count, TabSet.maximumFileBytes)

      print(
        "TAB-OPEN shape=\(shape) bytes=\(bytes.count) tabs=\(tabs.tabs.count) "
          + "read_parse_ms=\(format(read)) trees_ms=\(format(trees)) init_ms=\(format(build)) "
          + "start_ms=\(format(start)) total_ms=\(format(read + trees + build + start))")
    }
  }

  /// A version-1 tab set as close to `limit` bytes as whole entries allow. The first tab, which is
  /// selected, is `about:blank`, so it shows without the network. Every other address is a web
  /// address that carries `pad` filler characters, and none of them loads, since only the selected
  /// tab does.
  private func tabSetFile(nearly limit: Int, pad: Int) -> Data {
    let filler = String(repeating: "p", count: pad)
    let head = Data(#"{"type": "dev.uniterm.tabs", "version": 1, "selected": 0, "tabs": ["#.utf8)
    let tail = Data("]}\n".utf8)
    var body = Data(#"{"url": "about:blank"}"#.utf8)
    var index = 1

    while true {
      let entry = Data(#",{"url": "https://example.test/\#(filler)\#(index)"}"#.utf8)

      guard head.count + body.count + entry.count + tail.count <= limit else { break }

      body.append(entry)
      index += 1
    }

    return head + body + tail
  }
}
