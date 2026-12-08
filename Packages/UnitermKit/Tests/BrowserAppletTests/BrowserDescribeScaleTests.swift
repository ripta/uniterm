import AppletKit
import BrowserModel
import BrowserTestSupport
import XCTest

@testable import BrowserApplet

/// What the browser's description costs as the tab count grows. These tests print milliseconds and
/// assert counts, never times, so a slow machine never fails them. The printed numbers go in the
/// proposal's As built block, where a later change compares against them.
///
/// Every test here only measures, and the contracts it touches have owners elsewhere. A history
/// read that happens once and then stays kept belongs to `BrowserDescribeCostTests`. So the whole
/// file runs only when `UNITERM_BROWSER_DESCRIBE_COST` is set, and an ordinary package run skips
/// it. The 50,000-tab applet build is the slow part. Its setup is about 11 s in a debug build, and
/// the whole test took about 32 s on 2026-12-08.
///
/// Each row isolates one cost. The full `describe()` and the record encode are timed apart, so the
/// difference is what the description pays beyond the encode. The pass over kept records is timed
/// through a stand-in until the applet keeps its records. The close is timed cold, which is the
/// close after M2, and quiet, which is today's close after a save filled the undo cache. The WebKit
/// read per loaded tab is timed from a small group of real tabs. Nothing arms a real timer or
/// sleeps.
@MainActor
final class BrowserDescribeScaleTests: XCTestCase {
  private static let gate = "UNITERM_BROWSER_DESCRIBE_COST"

  private nonisolated static func handler() -> FixtureServer.Handler {
    { request in Pages.page(String(request.path.dropFirst()).uppercased()) }
  }

  private func requireGate() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[Self.gate] != nil, "set \(Self.gate) to measure")
  }

  /// A 50-byte URL and a 25-character title, the shape the proposal's first measurement used.
  private func record(_ index: Int) -> BrowserDescription.Tab {
    .init(
      url: "https://example.test/page/" + String(format: "%024d", index),
      title: "Tab title number " + String(format: "%08d", index))
  }

  private func records(_ count: Int) -> [BrowserDescription.Tab] {
    (0..<count).map(record)
  }

  private func description(
    _ count: Int, history: Bool = false
  ) throws -> AppletDescription {
    let payload = try JSONValue(
      encoding: BrowserDescription(tabs: records(count), selected: 0))

    guard history else {
      return AppletDescription(
        type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
        payload: payload)
    }

    let blobs = (0..<count).map { Optional(Data(repeating: UInt8($0 & 0xff), count: 512)) }

    return AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: payload,
      undoState: AppletUndoState(
        BrowserDescription.UndoState(closedTabs: [], tabStates: blobs)))
  }

  /// A restored pane. It never starts, so only the selected tab holds a web view.
  private func applet(
    _ count: Int, history: Bool, timer: ManualHangTimer
  ) throws -> BrowserApplet {
    let applet = try BrowserApplet(
      restoring: try description(count, history: history), dataStore: .nonPersistent(),
      services: .testing(hang: timer.policy))

    XCTAssertEqual(applet.tabs.count, count)
    XCTAssertEqual(applet.tabs.filter(\.isMaterialized).count, 1)

    return applet
  }

  private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
      + Double(duration.components.attoseconds) / 1_000_000_000_000_000
  }

  private func time(_ work: () -> Void) -> Double {
    milliseconds(ContinuousClock().measure(work))
  }

  /// The smallest of several runs of work that repeats with the same result.
  private func fastest(_ runs: Int = 5, _ work: () -> Void) -> Double {
    (0..<runs).map { _ in time(work) }.min() ?? 0
  }

  private func report(_ row: String) {
    print("DESCRIBE-SCALE \(row)")
  }

  private func format(_ value: Double) -> String {
    String(format: "%.3f", value)
  }

  private func list(_ values: [Double]) -> String {
    values.map(format).joined(separator: ",")
  }

  private func measureDescribe(_ count: Int) throws {
    let applet = try applet(count, history: false, timer: ManualHangTimer())
    defer { applet.close() }

    var described = applet.describe()

    let full = fastest { described = applet.describe() }

    var encoded: JSONValue?

    let selected = applet.selectedIndex

    let encode = fastest {
      encoded = try? JSONValue(
        encoding: BrowserDescription(tabs: applet.tabs.map(\.record), selected: selected))
    }

    let encodedValue = try XCTUnwrap(encoded)

    XCTAssertEqual(described.payload, encodedValue)

    let tabs = try described.payload.decoded(as: BrowserDescription.self).tabs.count

    XCTAssertEqual(tabs, count)

    report(
      "describe tabs=\(count) full_ms=\(format(full)) record_encode_ms=\(format(encode)) "
        + "beyond_encode_ms(derived)=\(format(full - encode))")
  }

  func testDescribeCostByTabCount() throws {
    try requireGate()

    for count in [1_000, 10_000] { try measureDescribe(count) }
  }

  func testDescribeCostAtFiftyThousandTabs() throws {
    try requireGate()

    try measureDescribe(50_000)
  }

  /// A stand-in for the pass the applet makes once it keeps each tab's encoded record: one array
  /// built from the kept trees. The applet does not keep them yet, so this times the shape of the
  /// pass and not the applet's call. It needs no applet.
  func testThePassOverKeptRecords() throws {
    try requireGate()

    let count = 50_000
    let source = try description(count)

    let trees = try BrowserRestoreValue(source).recordTrees

    XCTAssertEqual(trees.count, count)

    final class Holder {
      let kept: JSONValue

      init(_ kept: JSONValue) { self.kept = kept }
    }

    let holders = trees.map(Holder.init)

    var built: JSONValue = .null

    let pass = fastest {
      built = .object(["tabs": .array(holders.map(\.kept)), "selected": .number(0)])
    }

    XCTAssertEqual(built, source.payload)

    report(
      "kept-record-pass tabs=\(count) pass_ms=\(format(pass)) stand_in=true "
        + "per_tab_us(derived)=\(format(pass * 1000 / Double(count)))")
  }

  /// The quiet close is what a close pays today. A save filled the undo cache first, so the close
  /// hits it, and the figure is the key build and compare. The cold close is the first
  /// `describe()` after a build, with the cache empty, which is what a close pays once a save no
  /// longer prepares it. The fixture is rebuilt for each cold sample, since a second cold call is
  /// warm. The undo part's build is the cold close minus the record encode, one value per sample.
  private func measureClose(_ count: Int, samples: Int = 3) throws {
    var cold: [Double] = []
    var quiet = 0.0
    var encode = 0.0

    for round in 0..<samples {
      let timer = ManualHangTimer()
      let applet = try applet(count, history: true, timer: timer)
      defer { applet.close() }

      var first = AppletDescription(type: "", version: 0, payload: .null)

      cold.append(time { first = applet.describe() })

      let state = try XCTUnwrap(first.undoState?.value(as: BrowserDescription.UndoState.self))

      XCTAssertEqual(state.tabStates.count, count)
      XCTAssertTrue(state.tabStates.allSatisfy { $0 != nil })
      XCTAssertEqual(timer.scheduled, 0)

      guard round == 0 else { continue }

      quiet = fastest { _ = applet.describe() }

      let selected = applet.selectedIndex

      encode = fastest {
        _ = try? JSONValue(
          encoding: BrowserDescription(tabs: applet.tabs.map(\.record), selected: selected))
      }
    }

    let builds = cold.map { $0 - encode }

    report(
      "close tabs=\(count) restored_history=true samples=\(samples) "
        + "quiet_cache_hit_ms=\(format(quiet)) record_encode_ms=\(format(encode)) "
        + "cold_without_webkit_reads_ms=\(list(cold)) "
        + "undo_part_build_ms(derived,cold_minus_encode)=\(list(builds))")
  }

  /// Every restored tab holds a history record, so the undo part has one entry per tab. The
  /// restored tabs need no WebKit read, so these cold closes leave out that cost. The next test
  /// measures it.
  func testACloseWithRestoredHistory() throws {
    try requireGate()

    for count in [1_000, 10_000] { try measureClose(count) }
  }

  /// A pane of loaded tabs: each holds a real page and a second one in its history.
  private func loadedGroup(
    _ count: Int, timer: ManualHangTimer
  ) async throws -> BrowserHarness {
    let harness = try await BrowserHarness.make(
      services: .testing(hang: timer.policy), handler: Self.handler())

    for index in 0..<count {
      if index > 0 { harness.applet.openTab() }

      await harness.load("/a\(index)", expecting: "A\(index)")
      await harness.load("/b\(index)", expecting: "B\(index)")
    }

    XCTAssertEqual(harness.applet.tabs.count, count)

    return harness
  }

  private func readCount(_ applet: BrowserApplet) throws -> Int {
    try applet.tabs.map { try XCTUnwrap($0.webView as? BrowserWebView).interactionStateReads }
      .reduce(0, +)
  }

  /// The WebKit read per loaded tab, from two groups of 8 real tabs, since a read is kept once made.
  /// A cold close with N loaded tabs adds N first reads to the cold close above, extrapolated from 8
  /// tabs.
  ///
  /// The first group is read tab by tab before any description, which times the first read alone.
  /// A second read of the same tab is timed too, as a lower bound. The second group's first
  /// description reads each tab once, and its time minus the next description's is a one-sample
  /// estimate that also holds the undo key build, the undo part's build, and first-use costs.
  func testAColdCloseReadsEachLoadedTabOnce() async throws {
    try requireGate()

    let group = 8

    let reading = try await loadedGroup(group, timer: ManualHangTimer())
    defer { reading.stop() }

    let before = try readCount(reading.applet)

    let firstReads = reading.applet.tabs.map { tab in time { _ = tab.liveInteractionData } }

    XCTAssertEqual(try readCount(reading.applet) - before, group)

    let repeatReads = reading.applet.tabs.map { tab in time { _ = tab.liveInteractionData } }

    XCTAssertEqual(try readCount(reading.applet) - before, 2 * group)

    let describing = try await loadedGroup(group, timer: ManualHangTimer())
    defer { describing.stop() }

    let applet = describing.applet
    let start = try readCount(applet)

    var first = AppletDescription(type: "", version: 0, payload: .null)

    let firstTime = time { first = applet.describe() }

    XCTAssertEqual(try readCount(applet) - start, group)

    let state = try XCTUnwrap(first.undoState?.value(as: BrowserDescription.UndoState.self))

    XCTAssertEqual(state.tabStates.count, group)
    XCTAssertTrue(state.tabStates.allSatisfy { $0 != nil })

    let afterFirst = try readCount(applet)

    let secondTime = fastest { _ = applet.describe() }

    XCTAssertEqual(try readCount(applet), afterFirst)

    let mean = { (values: [Double]) in values.reduce(0, +) / Double(values.count) }

    report(
      "webkit-read loaded_tabs=\(group) first_read_ms=\(list(firstReads)) "
        + "first_read_mean_ms=\(format(mean(firstReads))) "
        + "repeat_read_mean_ms(lower_bound)=\(format(mean(repeatReads))) "
        + "first_describe_ms=\(format(firstTime)) second_describe_ms=\(format(secondTime)) "
        + "per_tab_ms(derived,one_sample_upper)="
        + "\(format((firstTime - secondTime) / Double(group)))")
  }
}
