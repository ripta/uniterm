import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import ImageTestSupport
import ImageViewerModel
import SourceAccess
import XCTest

@testable import ImageViewerApplet

/// What a tab that is not on screen holds and does. Each test names the regression it catches. Every
/// wait is on a state the tab reaches.
@MainActor
final class ImageHiddenTabsTests: XCTestCase {
  private var folder: URL!
  private var panes: PaneFactory!

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
    panes = PaneFactory(folder: folder)

    for name in ["a", "b", "c", "d", "e", "f", "g"] {
      try ImageFixtures.write(
        ImageFixtures.png(width: 64, height: 32), named: "\(name).png", in: folder)
    }
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

  private func shows(_ tab: ImageTab, _ name: String) async -> Bool {
    await tab.untilQuiet()

    return tab.phase == .showing && tab.committedName == name
  }

  private func warnings(_ host: RecordingHost) -> [String] {
    host.sent.filter { $0.level == .warning }.map(\.text)
  }

  private func rig(
    adding names: [String] = [], bitmapBudget: ImageBitmapBudget? = nil
  ) async throws -> (ImageViewerApplet, RecordingHost) {
    let pane = panes.makePane(
      bitmapBudget: bitmapBudget ?? ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20))
    let (first, host) = panes.prepare(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    try pane.replaceSource(with: file("a.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    let shown = await shows(first, "a.png")
    XCTAssertTrue(shown)

    for name in names {
      let id = pane.addTab(opening: file(name), startDirectory: folder.path, for: nil)
      let loaded = await shows(try XCTUnwrap(pane.tabByID[id]), name)

      XCTAssertTrue(loaded, name)
    }

    return (pane, host)
  }

  /// What the tab's own state says the budget holds for it.
  private func accounted(_ tab: ImageTab) -> Int {
    let kept = [tab.cache.previous, tab.cache.prefetched].compactMap { $0?.value.bytes }

    return (tab.shot?.bytes ?? 0) + kept.reduce(0, +) + tab.frames.values.map(\.bytes).reduce(0, +)
      + tab.tiles.bytes
  }

  // MARK: One lease

  /// Catches a tab that reserves under a lease of its own, which would let each tab claim the
  /// pane's floor again. Every tab shares the pane's lease, and the lease holds what the tabs hold.
  func testEveryTabsBytesAreHeldUnderThePanesOneLease() async throws {
    let (pane, _) = try await rig(adding: ["b.png", "c.png"])

    func check(_ step: String) {
      XCTAssertEqual(
        pane.bitmapBudget.held(by: pane.lease), pane.tabs.map(accounted).reduce(0, +), step)
    }

    for tab in pane.tabs { XCTAssertEqual(tab.lease, pane.lease) }

    check("after three tabs")

    pane.select(pane.tabs[0])
    await pane.tabs[0].untilQuiet()
    check("after selecting the first")

    pane.selected.step(.next)
    await pane.selected.untilQuiet()
    check("after a step")

    _ = await pane.closeTabs(ids: [pane.tabs[1].id])
    check("after closing one")

    let held = pane.bitmapBudget.held(by: pane.lease)

    XCTAssertGreaterThan(held, 0)

    pane.close()

    XCTAssertEqual(pane.bitmapBudget.used, 0, "the pane kept bytes after it closed")
  }

  // MARK: Reclaim registration

  /// Catches tabs that load while hidden and are never offered for reclaim, which a six-file drop
  /// does. A hidden tab holds a backdrop and sits on the budget's list once it has one.
  func testTabsThatLoadWhileHiddenAreOnTheReclaimList() async throws {
    let pane = panes.makePane()
    let (first, host) = panes.prepare(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    try pane.replaceSource(with: file("a.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    let shown = await shows(first, "a.png")
    XCTAssertTrue(shown)

    let adds = pane.addTabs(dropped: ["b", "c", "d", "e", "f"].map { file("\($0).png") })

    for add in adds { await add.value }

    for tab in pane.tabs { await tab.untilQuiet() }

    XCTAssertEqual(pane.tabs.count, 6)

    for tab in pane.tabs {
      XCTAssertEqual(tab.phase, .showing, tab.title)
    }

    XCTAssertTrue(warnings(host).isEmpty, "\(warnings(host))")
    XCTAssertEqual(pane.bitmapBudget.hidden.count, 5, "hidden tabs with a backdrop are not listed")
  }

  /// Catches a reclaim that only works when a test calls the registry. A tab on screen in another
  /// pane that cannot reserve takes the hidden backdrop through the shared budget. The hidden tab
  /// keeps its place and its record, and loads again when it is selected.
  func testAnotherPanesReservationTakesAHiddenBackdropAndSelectionBringsItBack() async throws {
    let probe = panes.makePane()
    let (probeTab, _) = panes.prepare(probe)

    try probe.replaceSource(with: file("a.png"), startDirectory: folder.path)
    probe.start(origin: .user)
    let probed = await shows(probeTab, "a.png")
    XCTAssertTrue(probed)

    let size = try XCTUnwrap(probeTab.shot).bytes

    probe.close()

    let budget = ImageBitmapBudget(limit: size * 2 + size / 2, floor: 0)
    let (one, _) = try await rig(adding: ["b.png"], bitmapBudget: budget)
    let hidden = one.tabs[0]

    XCTAssertEqual(budget.hidden.count, 1)
    XCTAssertNotNil(hidden.shot)

    let other = panes.makePane(bitmapBudget: budget)
    let (otherTab, _) = panes.prepare(other)

    try other.replaceSource(with: file("c.png"), startDirectory: folder.path)
    other.start(origin: .user)

    let loaded = await shows(otherTab, "c.png")

    XCTAssertTrue(loaded, "the pane on screen could not take the hidden backdrop")
    XCTAssertNil(hidden.shot, "the hidden backdrop stayed")
    XCTAssertEqual(budget.hidden.count, 0)

    one.select(hidden)

    let back = await shows(hidden, "a.png")

    XCTAssertTrue(back)
    XCTAssertNotNil(hidden.shot)
  }

  /// Catches a reclaimed hidden tab that loads a file beside its record and then decodes the same
  /// file again when it is selected, because the reclaim flag outlived the load. The load puts the
  /// tab back on the reclaim list, and the selection starts no load.
  func testALoadIntoAReclaimedHiddenTabClearsTheReclaimAndSelectionDecodesNothingMore() async throws
  {
    let budget = ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20)
    let (one, _) = try await rig(adding: ["b.png"], bitmapBudget: budget)
    let hidden = one.tabs[0]

    XCTAssertEqual(budget.hidden.count, 1)

    hidden.reclaimBackdrop()

    XCTAssertNil(hidden.shot, "the setup did not reclaim the hidden backdrop")
    XCTAssertTrue(hidden.backdropReclaimed)
    XCTAssertEqual(budget.hidden.count, 0)

    try await hidden.beginAsideLoad(of: file("d.png"), startDirectory: folder.path).value
    await hidden.untilQuiet()

    XCTAssertEqual(hidden.shot?.name, "d.png")
    XCTAssertFalse(hidden.backdropReclaimed, "the load left the reclaim flag set")
    XCTAssertEqual(budget.hidden.count, 1, "the reloaded tab is not back on the reclaim list")

    one.select(hidden)

    XCTAssertFalse(hidden.loadInFlight, "the selection decoded the file again")
    XCTAssertEqual(hidden.phase, .showing)
    XCTAssertEqual(hidden.committedName, "d.png")
  }

  /// Catches a hidden tab that loads and takes the other hidden tabs' backdrops. Only content on
  /// screen reclaims, so a drop of many files never empties the tabs beside it.
  func testAHiddenTabsLoadNeverReclaimsOtherHiddenBackdrops() async throws {
    let probe = panes.makePane()
    let (probeTab, _) = panes.prepare(probe)

    try probe.replaceSource(with: file("a.png"), startDirectory: folder.path)
    probe.start(origin: .user)
    let probed = await shows(probeTab, "a.png")
    XCTAssertTrue(probed)

    let size = try XCTUnwrap(probeTab.shot).bytes

    probe.close()

    let budget = ImageBitmapBudget(limit: size * 2 + size / 2, floor: 0)
    let (pane, _) = try await rig(bitmapBudget: budget)

    _ = pane.addTab(opening: file("b.png"), startDirectory: folder.path, for: nil)
    await pane.tabs[1].untilQuiet()

    let kept = pane.tabs[0]
    let shown = pane.tabs[1]

    XCTAssertNotNil(kept.shot)

    let third = pane.addTab(opening: file("c.png"), startDirectory: folder.path, for: nil)

    pane.select(shown)

    let loading = try XCTUnwrap(pane.tabByID[third])

    XCTAssertTrue(loading.isOffScreen)

    await loading.untilQuiet()

    XCTAssertNotNil(kept.shot, "a hidden load took another hidden tab's backdrop")
    XCTAssertNotNil(shown.shot, "a hidden load took the backdrop on screen")
  }

  // MARK: Leaving the screen

  /// Catches a tab that leaves the screen holding its neighbors, its frames, and its tiles. A hidden
  /// tab keeps its one backdrop, so the budget is not spent on images nobody sees.
  func testALeavingTabKeepsOnlyItsBackdrop() async throws {
    let (pane, _) = try await rig()
    let first = pane.selected

    first.step(.next)
    await first.untilQuiet()

    XCTAssertFalse(first.cache.isEmpty, "the setup left nothing to give back")

    first.zoomIn()

    _ = pane.addTab(opening: file("c.png"), startDirectory: folder.path, for: nil)

    XCTAssertTrue(first.isOffScreen)
    XCTAssertNotNil(first.shot)
    XCTAssertEqual(first.frames.count, 1)
    XCTAssertTrue(first.cache.isEmpty, "the neighbors stayed")
    XCTAssertTrue(first.tiles.entries.isEmpty)
    XCTAssertNil(first.zoomLevel)
    XCTAssertEqual(accounted(first), first.shot?.bytes)
  }

  // MARK: Size

  /// Catches a tab that loads while hidden at the size of a view nobody laid out, which decodes the
  /// image far larger than the pane shows. A hidden tab fits to the pane's body.
  func testATabThatLoadsWhileHiddenDecodesAtThePanesSize() async throws {
    try ImageFixtures.write(
      ImageFixtures.png(width: 2000, height: 1000), named: "big.png", in: folder)

    let (pane, _) = try await rig()

    let first = pane.addTab(opening: file("big.png"), startDirectory: folder.path, for: nil)
    let second = pane.addTab(opening: file("big.png"), startDirectory: folder.path, for: nil)
    let hidden = try XCTUnwrap(pane.tabByID[first])
    let shown = try XCTUnwrap(pane.tabByID[second])

    await hidden.untilQuiet()
    await shown.untilQuiet()

    pane.view.layoutSubtreeIfNeeded()

    let hiddenSize = try XCTUnwrap(hidden.shot).pixels
    let shownSize = try XCTUnwrap(shown.shot).pixels

    XCTAssertLessThan(hiddenSize.width, 2000, "the hidden tab decoded at full size")
    XCTAssertEqual(hiddenSize, shownSize)
    XCTAssertEqual(hidden.content.frame.size, shown.content.frame.size)
  }

  // MARK: The helper's mirror

  /// Catches a hidden tab that shows an error for a source the helper dropped for another tab. A
  /// request that waits for a source that is gone ends quietly. The tab keeps what it shows and
  /// opens the file again when it is selected.
  func testAHiddenTabsRequestForAnEvictedSourceReopensQuietly() async throws {
    let (pane, host) = try await rig(adding: ["b.png"])
    let hidden = pane.tabs[0]
    let shown = pane.tabs[1]

    await shown.untilQuiet()

    XCTAssertNotNil(shown.client.decode(maxPixel: 64, frame: 0, kind: .still))
    XCTAssertNotNil(hidden.client.decode(maxPixel: 32, frame: 0, kind: .still))

    for name in ["c.png", "d.png", "e.png", "f.png"] {
      let opened = try SourceOpener.open(path: file(name).path).get()

      guard case .file(let image) = opened else { return XCTFail("not a file") }

      shown.client.open(image, role: .prefetch)
    }

    XCTAssertFalse(pane.connection.holds(source: hidden.client.displaySource))

    await hidden.untilQuiet()

    XCTAssertEqual(hidden.phase, .showing, "the hidden tab showed an error")
    XCTAssertTrue(warnings(host).isEmpty, "\(warnings(host))")

    pane.select(hidden)
    await hidden.untilQuiet()
    await shown.untilQuiet()

    XCTAssertEqual(hidden.phase, .showing)
    XCTAssertEqual(hidden.committedName, "a.png")
    XCTAssertTrue(hidden.content.viewport?.isFit == true)
    XCTAssertTrue(warnings(host).isEmpty, "\(warnings(host))")
  }

  /// Catches a lost source that reopens the file on screen for a step that waits on a prefetch. The
  /// step's own image loads, never the one the pane left.
  func testALostSourceDuringAPromotedPrefetchLoadsTheImageTheUserSteppedTo() async throws {
    let pane = panes.makePane()
    let (tab, host) = panes.prepare(pane)
    let gate = OpenGate()

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    tab.prefetchOpener = { folder, name in
      await gate.wait()

      return await SourceLoader.openImage(in: folder, named: name)
    }

    try pane.replaceSource(with: file("a.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    await tab.untilSettled()

    XCTAssertEqual(tab.committedName, "a.png")

    XCTAssertNotNil(tab.prefetch, "the setup had no prefetch to promote")

    tab.step(.next)

    XCTAssertEqual(tab.prefetch?.promoted, true)

    tab.sourcesLost()

    XCTAssertNil(tab.prefetch, "the promoted prefetch stayed")
    XCTAssertFalse(tab.loadReopened, "the old file was opened again")

    guard tab.prefetch == nil else { return }

    await tab.untilQuiet()

    XCTAssertEqual(tab.committedName, "b.png")
    XCTAssertEqual(tab.phase, .showing)

    await gate.release()
  }
}
