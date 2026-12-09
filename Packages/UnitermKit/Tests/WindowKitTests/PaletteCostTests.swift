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

/// What the command palette's tab work costs on the main thread as one browser pane grows. Each row
/// prints milliseconds and asserts counts, never times. The printed numbers go in the proposal's
/// As built block, where a later change compares against them.
///
/// The test runs only when `UNITERM_PALETTE_COST` is set, so an ordinary package run skips it. It
/// belongs in an optimized build, which `make palette-cost` makes. The palette wake is injected, so
/// nothing arms a real timer or sleeps.
///
/// The rows:
/// - `rebuild`: one `refreshCommandPalette` at an empty query. It lists every tab and command,
///   ranks them, and hands the rows to the view.
/// - `rebuild_one_letter`: the same at a one-letter query that matches nearly every tab.
/// - `view_update`: the view taking its own rows again, which is the view's share of a rebuild.
/// - `keystroke`: one edit of the field, through the field's own delegate call. It is the rebuild,
///   the ranking, and the view's update together.
/// - `in_place`: the refresh a background change runs after the wake, which lists every tab and
///   updates the rows where they stand, with no ranking.
/// - `report`: one title change in a background tab, from the applet's refresh through the window's
///   `appletTabsDidChange`. The window hears of the change without the page, so the tab's entry is
///   moved off its title first and the refresh puts it back. A page's title change takes the same
///   refresh path.
///
/// `title_change_per_second` is derived, not timed: at a stated rate of changes per second, each
/// change costs one report, and the wake runs at most once per refresh interval.
@MainActor
final class PaletteCostTests: XCTestCase {
  private static let gate = "UNITERM_PALETTE_COST"
  private static let samples = 7

  private var fixture: WindowFixture!
  private var wake: WakeScheduler!

  override func tearDown() async throws {
    fixture?.cleanUp()
  }

  private func requireGate() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[Self.gate] != nil, "set \(Self.gate) to measure")
  }

  private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
      + Double(duration.components.attoseconds) / 1_000_000_000_000_000
  }

  private func sample(_ work: () -> Void) -> [Double] {
    (0..<Self.samples).map { _ in milliseconds(ContinuousClock().measure(work)) }
  }

  private func summary(_ values: [Double]) -> (min: Double, median: Double, max: Double) {
    let sorted = values.sorted()

    return (sorted[0], sorted[sorted.count / 2], sorted[sorted.count - 1])
  }

  private func row(_ name: String, _ values: [Double]) -> String {
    let (low, middle, high) = summary(values)

    return String(format: "%@_ms=%.3f/%.3f/%.3f", name, low, middle, high)
  }

  private func measure(_ count: Int) throws {
    let services = BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]))
    let store = WKWebsiteDataStore.nonPersistent()

    let tabs = (0..<count).map {
      BrowserDescription.Tab(
        url: "https://example.test/page/" + String(format: "%024d", $0),
        title: "Tab title number " + String(format: "%08d", $0))
    }

    let description = try AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: JSONValue(encoding: BrowserDescription(tabs: tabs, selected: 0)))

    let browser = try BrowserApplet(restoring: description, dataStore: store, services: services)

    fixture = try WindowFixture(
      appletTypes: [BrowserApplet.typeDeclaration], firstApplet: { browser })
    wake = WakeScheduler()

    let wake = wake!
    let controller = fixture.controller
    let palette = controller.contentController.commandPalette

    controller.paletteWake = { delay, action in _ = wake.schedule(delay, action) }

    func type(_ text: String) {
      palette.field.stringValue = text
      palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    controller.showCommandPalette()
    type("")

    XCTAssertEqual(palette.entries.filter { $0.kind == .tab }.count, count)
    XCTAssertEqual(browser.publishedTabs.count, count)

    let rebuild = sample { controller.refreshCommandPalette() }
    let viewUpdate = sample { palette.setEntries(palette.entries) }

    type("t")
    let rebuildOneLetter = sample { controller.refreshCommandPalette() }

    var flip = false

    let keystroke = sample {
      flip.toggle()
      type(flip ? "t" : "ta")
    }

    type("")

    let inPlace = sample { controller.updateCommandPaletteInPlace() }

    let target = browser.tabs[count / 2]

    var report: [Double] = []
    var wakes: [Double] = []

    for _ in 0..<Self.samples {
      _ = target.entry.update(title: "moved off the title", markers: AppletMarkerSet())

      report.append(
        milliseconds(
          ContinuousClock().measure { browser.refresh(BrowserApplet.Change.tab(target)) }))
      XCTAssertEqual(wake.pending.count, 1, "a change schedules one wake")

      wakes.append(milliseconds(ContinuousClock().measure { wake.fire() }))
      XCTAssertTrue(wake.pending.isEmpty)
    }

    let reportMedian = summary(report).median
    let wakeMedian = summary(wakes).median

    let info = ProcessInfo.processInfo

    print(
      "PALETTE-COST machine cores=\(info.activeProcessorCount) "
        + "memory_gib=\(info.physicalMemory / (1 << 30)) os=\(info.operatingSystemVersionString)")

    print(
      "PALETTE-COST tabs=\(count) samples=\(Self.samples) "
        + "(min/median/max) \(row("rebuild", rebuild)) \(row("rebuild_one_letter", rebuildOneLetter)) "
        + "\(row("view_update", viewUpdate)) \(row("keystroke", keystroke)) "
        + "\(row("in_place", inPlace)) \(row("report", report)) \(row("wake_in_place", wakes))")

    for rate in [1.0, 10.0] {
      let wakesPerSecond = min(rate, 1 / MainWindowController.paletteRefreshInterval)
      let perSecond = rate * reportMedian + wakesPerSecond * wakeMedian

      print(
        "PALETTE-COST tabs=\(count) title_change_per_second "
          + String(format: "rate=%.0f/s main_thread_ms_per_s=%.3f", rate, perSecond))
    }

    fixture.cleanUp()
    fixture = nil
    browser.close()
  }

  func testPaletteCostByTabCount() throws {
    try requireGate()

    for count in [1_000, 10_000] { try measure(count) }
  }
}
