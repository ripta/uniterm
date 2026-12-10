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

/// What the command palette's tab work costs as one browser pane grows. Each row prints
/// milliseconds and asserts counts, never times. The printed numbers go in the proposal's As built
/// block, where a later change compares against them.
///
/// The test runs only when `UNITERM_PALETTE_COST` is set, so an ordinary package run skips it. It
/// belongs in an optimized build, which `make palette-cost` makes. The palette wake is injected and
/// the worker runs under a stepped executor, so nothing arms a real timer or sleeps, and the main
/// thread's share is timed apart from the worker's.
///
/// The main-thread rows:
/// - `rebuild_send`: one `refreshCommandPalette` at an empty query, which sends the query to the
///   worker. The window hands over the commands and the recency, and ranks nothing.
/// - `rebuild_send_one_letter`: the same at a one-letter query that matches nearly every tab.
/// - `rebuild_apply`: the window taking the worker's first page of rows and the view setting them.
/// - `view_update`: the view taking its own rows again, which is the view's share of an apply.
/// - `keystroke_send` and `keystroke_apply`: one edit of the field through the field's own delegate
///   call, sent, then applied.
/// - `in_place_send` and `in_place_apply`: the refresh a background change runs after the wake.
/// - `report`: one title change in a background tab, from the applet's refresh through the window's
///   `appletTabsDidChange`, which reads the named tab and sends the update. The window hears of the
///   change without the page, so the tab's entry is moved off its title first and the update puts it
///   back.
///
/// The worker rows, off the main thread:
/// - `worker_rank`: ranking every tab for a query and freezing the listing.
/// - `worker_refresh`: updating the frozen rows where they stand.
/// - `worker_update`: applying one title change to the index.
///
/// `title_change_per_second` is derived, not timed: at a stated rate of changes per second, each
/// change costs one report. The wake runs at most once per refresh interval, and costs `wake_send`
/// plus `in_place_apply`.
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

    let stepped = SteppedPaletteExecutor()

    fixture = try WindowFixture(
      appletTypes: [BrowserApplet.typeDeclaration], firstApplet: { browser },
      paletteExecutor: stepped.executor)
    wake = WakeScheduler()

    let wake = wake!
    let controller = fixture.controller
    let palette = controller.contentController.commandPalette

    controller.paletteWake = { delay, action in _ = wake.schedule(delay, action) }

    func type(_ text: String) {
      palette.field.stringValue = text
      palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    func send(_ work: () -> Void) -> Double {
      milliseconds(ContinuousClock().measure(work))
    }

    func step() -> (worker: Double, apply: Double) {
      let worker = milliseconds(
        ContinuousClock().measure { stepped.runWorker(stepped.pendingWorkerJobs) })
      let apply = milliseconds(
        ContinuousClock().measure { stepped.runMain(stepped.pendingAnswers) })

      return (worker, apply)
    }

    controller.showCommandPalette()
    type("")
    stepped.drain()

    XCTAssertEqual(
      palette.totalCount,
      count + controller.paletteNonTabCandidates(target: controller.focusedPane).count)
    XCTAssertEqual(browser.publishedTabs.count, count)
    XCTAssertEqual(palette.entries.count, palette.pageSize, "the view holds one page")

    var rebuildSend: [Double] = []
    var rebuildApply: [Double] = []
    var rank: [Double] = []

    for _ in 0..<Self.samples {
      rebuildSend.append(send { controller.refreshCommandPalette() })

      let (worker, apply) = step()

      rank.append(worker)
      rebuildApply.append(apply)
    }

    let viewUpdate = sample { palette.setEntries(palette.entries) }

    type("t")
    stepped.drain()

    var oneLetterSend: [Double] = []

    for _ in 0..<Self.samples {
      oneLetterSend.append(send { controller.refreshCommandPalette() })
      _ = step()
    }

    var flip = false
    var keystrokeSend: [Double] = []
    var keystrokeApply: [Double] = []

    for _ in 0..<Self.samples {
      flip.toggle()
      keystrokeSend.append(send { type(flip ? "t" : "ta") })

      let (_, apply) = step()

      keystrokeApply.append(apply)
    }

    type("")
    stepped.drain()

    var inPlaceSend: [Double] = []
    var inPlaceApply: [Double] = []
    var refresh: [Double] = []

    for _ in 0..<Self.samples {
      inPlaceSend.append(send { controller.updateCommandPaletteInPlace() })

      let (worker, apply) = step()

      refresh.append(worker)
      inPlaceApply.append(apply)
    }

    let target = browser.tabs[count / 2]

    _ = target.entry.update(title: "moved off the title", markers: AppletMarkerSet())

    let readsBefore = browser.store.entryReads

    controller.appletTabsDidChange(browser, change: .changed(target.id))
    XCTAssertEqual(browser.store.entryReads - readsBefore, 1, "one retitle reads one tab")
    stepped.drain()
    wake.fire()
    stepped.drain()

    let typingReads = browser.store.entryReads

    type("ta")
    stepped.drain()
    XCTAssertLessThanOrEqual(browser.store.entryReads - typingReads, 16, "typing walks no tabs")

    let before = controller.paletteWorker.probes

    var report: [Double] = []
    var update: [Double] = []
    var wakes: [Double] = []

    for _ in 0..<Self.samples {
      _ = target.entry.update(title: "moved off the title", markers: AppletMarkerSet())

      report.append(send { browser.refresh(.changed(target.id)) })
      XCTAssertEqual(wake.pending.count, 1, "a change schedules one wake")

      update.append(step().worker)

      wakes.append(send { wake.fire() })
      _ = step()
      XCTAssertTrue(wake.pending.isEmpty)
    }

    let after = controller.paletteWorker.probes

    XCTAssertEqual(after.updates - before.updates, Self.samples)
    XCTAssertEqual(after.ranks, before.ranks, "a title change ranks nothing")
    XCTAssertEqual(after.neutralizations - before.neutralizations, Self.samples)
    XCTAssertEqual(after.rereads, before.rereads)

    let info = ProcessInfo.processInfo

    print(
      "PALETTE-COST machine cores=\(info.activeProcessorCount) "
        + "memory_gib=\(info.physicalMemory / (1 << 30)) os=\(info.operatingSystemVersionString)")

    print(
      "PALETTE-COST tabs=\(count) samples=\(Self.samples) "
        + "(min/median/max) \(row("rebuild_send", rebuildSend)) "
        + "\(row("rebuild_send_one_letter", oneLetterSend)) \(row("rebuild_apply", rebuildApply)) "
        + "\(row("view_update", viewUpdate)) \(row("keystroke_send", keystrokeSend)) "
        + "\(row("keystroke_apply", keystrokeApply)) \(row("in_place_send", inPlaceSend)) "
        + "\(row("in_place_apply", inPlaceApply)) \(row("report", report)) "
        + "\(row("wake_send", wakes))")

    print(
      "PALETTE-COST tabs=\(count) worker (min/median/max) \(row("worker_rank", rank)) "
        + "\(row("worker_refresh", refresh)) \(row("worker_update", update))")

    let reportMedian = summary(report).median
    let wakeMedian = summary(wakes).median
    let applyMedian = summary(inPlaceApply).median

    for rate in [1.0, 10.0] {
      let wakesPerSecond = min(rate, 1 / MainWindowController.paletteRefreshInterval)
      let perSecond = rate * reportMedian + wakesPerSecond * (wakeMedian + applyMedian)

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
