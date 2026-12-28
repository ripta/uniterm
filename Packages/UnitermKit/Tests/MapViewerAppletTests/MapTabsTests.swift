import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet
@testable import PlaceSearch

/// The map viewer with several tabs. Each test names the regression it catches. Every wait is on
/// a state the tab or the gate reaches.
@MainActor
final class MapTabsTests: XCTestCase {
  private var scratch: GeoScratch!
  private var panes: [MapViewerApplet] = []

  override func setUp() async throws {
    scratch = try GeoScratch(self)
  }

  override func tearDown() async throws {
    for pane in panes { pane.close() }

    panes = []
  }

  private func url(_ name: String) -> URL { scratch.url.appendingPathComponent(name) }

  private func write(_ name: String) throws -> URL {
    if FileManager.default.fileExists(atPath: url(name).path) { return url(name) }

    return try scratch.write(name, GeoFixtures.collection([GeoFixtures.point(name, 1, 1)]))
  }

  /// A pane with one tab for each name, the last of them selected. Every tab has read its file.
  private func rig(
    _ names: [String], places: PlaceServices = PlaceServices(), origin: StartOrigin = .user
  ) async throws -> (MapViewerApplet, RecordingHost) {
    let pane = MapViewerApplet(
      startDirectory: nil, places: places, directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()

    pane.host = host
    panes.append(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    pane.start(origin: origin)

    for name in names {
      pane.addTab(opening: try write(name), startDirectory: scratch.url.path, for: nil)
    }

    for tab in pane.tabs { await tab.untilSettled() }

    return (pane, host)
  }

  private func edit(_ pane: MapViewerApplet, tab position: Int) async {
    pane.select(pane.tabs[position])
    pane.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await pane.tabs[position].editing?.value
  }

  // MARK: Turns

  /// Catches a tab the viewers' shared add path opens that reads outside its drive's turns.
  func testAnAddedTabReadsInItsDrivesTurn() async throws {
    let reads = DriveReads()
    let pane = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: .testing(), reads: reads))

    pane.host = RecordingHost()
    panes.append(pane)

    let file = try write("a.geojson")
    var found = stat()

    XCTAssertEqual(stat(file.path, &found), 0)

    let held = await HeldDrive(reads, device: FileIdentity(found).device)

    pane.addTab(opening: file, startDirectory: scratch.url.path, for: nil)

    let deadline = ContinuousClock.now + .seconds(10)

    while reads.waiting == 0, ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertEqual(reads.waiting, 1)
    XCTAssertEqual(pane.filePinsShown.count, 0)

    await held.release()
    await pane.selected.untilSettled()

    XCTAssertEqual(pane.filePinsShown.map(\.label), ["a.geojson"])

    while reads.held > 0, ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertEqual(reads.held, 0)
  }

  // MARK: Adding

  /// Catches an open that replaces the file, and a first open that leaves the empty placeholder
  /// beside the new tab. The first open fills the empty tab. A second adds a tab and selects it.
  func testOpensAddTabsAndTheFirstFillsTheEmptyPane() async throws {
    let (pane, _) = try await rig(["a.geojson", "b.geojson"])

    XCTAssertEqual(pane.tabCount, 2)
    XCTAssertEqual(pane.tabs.map(\.displayName), ["a.geojson", "b.geojson"])
    XCTAssertEqual(pane.selected.displayName, "b.geojson")
    XCTAssertEqual(pane.tabs[0].filePinsShown.map(\.label), ["a.geojson"])
  }

  /// Catches a pin list that closes whenever the user adds or selects a tab, since each tab owns a
  /// map view. The choice belongs to the pane, so every tab the user shows follows it.
  func testThePinListChoiceFollowsTheUserFromTabToTab() async throws {
    let (pane, _) = try await rig(["a.geojson"])

    pane.togglePinList()

    XCTAssertTrue(pane.content.showsPinList)

    pane.addTab(opening: try write("b.geojson"), startDirectory: scratch.url.path, for: nil)

    XCTAssertTrue(pane.content.showsPinList, "the new tab dropped the pin list")

    pane.select(pane.tabs[0])

    XCTAssertTrue(pane.content.showsPinList)

    pane.togglePinList()
    pane.select(pane.tabs[1])

    XCTAssertFalse(pane.content.showsPinList, "a hidden list came back with the tab")
  }

  // MARK: Unsaved work

  /// Catches a close that asks once for each dirty tab, and a cancel that closes some of them. One
  /// question names every dirty tab in tab order. Cancel closes none.
  func testClosingSeveralDirtyTabsAsksOnceAndCancelClosesNone() async throws {
    let (pane, host) = try await rig(["a.geojson", "b.geojson", "c.geojson"])

    await edit(pane, tab: 0)
    await edit(pane, tab: 2)

    host.unsavedAnswer = .cancel

    let result = await pane.closeTabs(ids: pane.tabs.map(\.id).filter { $0 != pane.tabs[1].id })

    XCTAssertEqual(result, .declined)
    XCTAssertEqual(pane.tabCount, 3)
    XCTAssertEqual(host.unsavedQuestions.count, 1)
    XCTAssertEqual(host.unsavedQuestions[0].labels, ["a.geojson", "c.geojson"])
  }

  /// Catches Don't Save that drops the pins for good. The tab closes, and Reopen brings it back
  /// with its unsaved pins.
  func testDontSaveClosesTheTabAndReopenKeepsItsPins() async throws {
    let (pane, host) = try await rig(["a.geojson", "b.geojson"])

    await edit(pane, tab: 0)

    let edited = try XCTUnwrap(pane.tabs[0].document)

    host.unsavedAnswer = .discard

    let result = await pane.closeTabs(ids: [pane.tabs[0].id])

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(pane.tabCount, 1)

    let stamp = try XCTUnwrap(pane.closedTabStamps.first)

    let reopened = pane.reopenTab(stamp: stamp, startingIn: .none, select: true)

    XCTAssertEqual(reopened, .reopened(title: "a.geojson \u{2014} Edited"))
    XCTAssertEqual(pane.tabCount, 2)

    await pane.selected.untilSettled()

    XCTAssertEqual(pane.selected.document, edited)
    XCTAssertTrue(pane.selected.isDirty)
  }

  /// Catches a pane whose unsaved work names one tab. Each dirty tab is its own entry, labelled with
  /// its file, and a clean tab adds none.
  func testEachDirtyTabIsItsOwnUnsavedWork() async throws {
    let (pane, _) = try await rig(["a.geojson", "b.geojson", "c.geojson"])

    XCTAssertTrue(pane.unsavedWork.isEmpty)

    await edit(pane, tab: 0)
    await edit(pane, tab: 1)

    XCTAssertEqual(pane.unsavedWork.map(\.label), ["a.geojson", "b.geojson"])
    XCTAssertEqual(pane.unsavedWork.map(\.tab), [pane.tabs[0].id, pane.tabs[1].id])
  }

  /// Catches a Save that stops the close but loses the tabs it already saved, and one that closes
  /// tabs whose save was cancelled. The first dirty tab saves to its file. The second has no file, so
  /// its Save As panel is cancelled. Nothing closes, the first tab is clean, and the second still
  /// holds its pin.
  func testACancelledSavePartwayLeavesEarlierTabsSavedAndClosesNothing() async throws {
    let (pane, host) = try await rig(["a.geojson"])
    let first = pane.tabs[0]
    let blank = pane.insertEmptyTab(startDirectory: scratch.url.path, for: nil)

    pane.addTab(opening: try write("c.geojson"), startDirectory: scratch.url.path, for: nil)

    await pane.tabs[2].untilSettled()
    await edit(pane, tab: 0)
    await edit(pane, tab: 1)

    var panels: [SavePanelRequest] = []

    pane.chooseSaveLocation = { request, _ in
      panels.append(request)
      return nil
    }

    let before = try XCTUnwrap(first.document)

    host.unsavedAnswer = .save

    let result = await pane.closeTabs(ids: [first.id, blank.id])

    XCTAssertEqual(result, .declined)
    XCTAssertEqual(pane.tabCount, 3)
    XCTAssertEqual(pane.tabs.map(\.id).prefix(2), [first.id, blank.id])
    XCTAssertFalse(first.isDirty, "the earlier tab was not saved")
    XCTAssertEqual(try Data(contentsOf: url("a.geojson")), before)
    XCTAssertTrue(blank.isDirty)
    XCTAssertEqual(panels.count, 1)
  }

  /// Catches a Save that closes with a tab's pins unwritten. Two dirty tabs save to their own files
  /// and both close.
  func testSaveForTwoTabsWritesBothAndClosesBoth() async throws {
    let (pane, host) = try await rig(["a.geojson", "b.geojson", "c.geojson"])

    await edit(pane, tab: 0)
    await edit(pane, tab: 1)

    let first = try XCTUnwrap(pane.tabs[0].document)
    let second = try XCTUnwrap(pane.tabs[1].document)
    let ids = [pane.tabs[0].id, pane.tabs[1].id]

    host.unsavedAnswer = .save

    let result = await pane.closeTabs(ids: ids)

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(pane.tabCount, 1)
    XCTAssertEqual(try Data(contentsOf: url("a.geojson")), first)
    XCTAssertEqual(try Data(contentsOf: url("b.geojson")), second)
  }

  /// Catches a Save that reads a reopened tab as a restore. The user brought the tab back, so a
  /// failure to read its file is a message on the status bar, as the tab's own first read would
  /// say it. A pane that started from a restore would hide it in the history.
  func testSaveReadsAReopenedTabWithTheUsersOrigin() async throws {
    _ = try scratch.write(
      "a.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1), GeoFixtures.line]))

    let (pane, host) = try await rig(["a.geojson", "b.geojson", "c.geojson"], origin: .restore)

    await edit(pane, tab: 0)

    host.unsavedAnswer = .discard
    _ = await pane.closeTabs(ids: [pane.tabs[0].id])

    let stamp = try XCTUnwrap(pane.closedTabStamps.first)

    _ = pane.reopenTab(stamp: stamp, startingIn: .none, select: false)
    host.unsavedAnswer = .save

    let reopened = try XCTUnwrap(pane.tabs.first { $0.displayName == "a.geojson" })
    let before = host.sent.count

    _ = await pane.closeTabs(ids: [reopened.id])

    let sent = host.sent.dropFirst(before)

    XCTAssertFalse(sent.isEmpty, "the save read said nothing")
    XCTAssertFalse(
      sent.contains { $0.delivery == .attention },
      "the read for the save was taken as a restore: \(Array(sent))")
  }

  /// Catches a Save As panel that names the wrong tab. Each panel's message names the file of the
  /// tab it saves, whichever tab is selected when it is asked.
  func testEachSaveAsPanelNamesTheFileOfItsTab() async throws {
    let (pane, _) = try await rig(["a.geojson", "b.geojson"])

    await edit(pane, tab: 0)
    await edit(pane, tab: 1)

    var messages: [String] = []

    pane.chooseSaveLocation = { request, _ in
      messages.append(request.message)
      return nil
    }

    _ = await pane.tabs[0].saveAs()
    _ = await pane.tabs[1].saveAs()

    XCTAssertEqual(messages, ["Save \u{201C}a.geojson\u{201D}", "Save \u{201C}b.geojson\u{201D}"])
    XCTAssertEqual(pane.selected.id, pane.tabs[1].id)
  }

  // MARK: Hidden tabs

  /// Catches a hidden tab's alert that does not say which file it is about, and a selected tab's
  /// alert that names its own file for no reason. The hidden tab's text names its file.
  func testAHiddenTabsAlertNamesItsFileAndTheSelectedTabsDoesNot() async throws {
    let (pane, host) = try await rig(["a.geojson", "b.geojson"])

    pane.tabs[0].alert(.warning, "hidden trouble")
    pane.tabs[1].alert(.warning, "shown trouble")

    let texts = host.posts.map(\.text)
    let hidden = try XCTUnwrap(texts.first { $0.contains("hidden trouble") })
    let shown = try XCTUnwrap(texts.first { $0.contains("shown trouble") })

    XCTAssertTrue(hidden.contains("a.geojson"), hidden)
    XCTAssertFalse(shown.contains("b.geojson"), shown)
  }

  /// Catches a hidden tab that asks Apple for the name of a place nobody sees. A settle on a hidden
  /// tab asks nothing, and selecting the tab asks once.
  func testAHiddenTabsPlaceNameIsAskedOnlyOnceItIsSelected() async throws {
    let places = ScriptedPlaces()
    let (pane, _) = try await rig(
      ["a.geojson", "b.geojson"], places: PlaceServices(names: places.lookup))

    pane.tabs[1].content.layoutSubtreeIfNeeded()
    await pane.tabs[1].places.pending?.value

    let region = try XCTUnwrap(
      GeoRegion(
        center: GeoCoordinate(latitude: 48.85, longitude: 2.35),
        span: GeoSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)))
    let asked = places.asked.count

    pane.tabs[0].content.onRegionShown?(region)
    await pane.tabs[0].places.pending?.value

    XCTAssertEqual(places.asked.count, asked, "a hidden tab asked for a place name")

    pane.select(pane.tabs[0])
    await pane.tabs[0].places.pending?.value

    XCTAssertEqual(places.asked.count, asked + 1, "selecting the tab did not ask")
  }

  // MARK: Style and region

  /// Catches a style or a region that belongs to the pane and not the tab, so choosing one in a tab
  /// changes the others. Each tab keeps the style and region chosen in it, whichever way the user
  /// switches.
  func testEachTabKeepsItsOwnStyleAndRegion() async throws {
    let (pane, _) = try await rig(["a.geojson", "b.geojson"])

    let paris = try XCTUnwrap(
      GeoRegion(
        center: GeoCoordinate(latitude: 48.85, longitude: 2.35),
        span: GeoSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)))
    let tokyo = try XCTUnwrap(
      GeoRegion(
        center: GeoCoordinate(latitude: 35.68, longitude: 139.69),
        span: GeoSpan(latitudeDelta: 0.5, longitudeDelta: 0.5)))

    pane.select(pane.tabs[0])
    pane.choose(style: .hybrid)
    pane.tabs[0].regionSettled(paris)

    pane.select(pane.tabs[1])
    pane.choose(style: .satellite)
    pane.tabs[1].regionSettled(tokyo)

    for _ in 0..<2 {
      pane.select(pane.tabs[0])

      XCTAssertEqual(pane.style, .hybrid)
      XCTAssertEqual(pane.selected.record.region, paris)

      pane.select(pane.tabs[1])

      XCTAssertEqual(pane.style, .satellite)
      XCTAssertEqual(pane.selected.record.region, tokyo)
    }
  }

  // MARK: Undo

  /// Catches an Undo in one tab that takes back another tab's edit. Each tab has its own undo
  /// history, so undoing in the second tab leaves the first tab's pin and its history alone.
  func testUndoInOneTabNeverUndoesAnotherTabsEdit() async throws {
    let (pane, _) = try await rig(["a.geojson", "b.geojson"])

    await edit(pane, tab: 0)
    await edit(pane, tab: 1)

    let secondEdited = try XCTUnwrap(pane.tabs[1].document)

    XCTAssertTrue(pane.tabs[0].undoManager.canUndo)

    pane.tabs[0].undoManager.undo()
    await pane.tabs[0].editing?.value

    XCTAssertFalse(pane.tabs[0].isDirty)
    XCTAssertEqual(pane.tabs[1].document, secondEdited)
    XCTAssertTrue(pane.tabs[1].isDirty)
    XCTAssertTrue(pane.tabs[1].undoManager.canUndo)
  }

  // MARK: Saved forms

  /// Catches a one-tab pane that writes the tab list, which an older build cannot read. One tab
  /// writes its own record at the base version. Several write the tab list and the selection.
  func testSavedFormsFollowTheTabCount() async throws {
    let (pane, _) = try await rig(["a.geojson"])

    XCTAssertEqual(pane.savedDescription().version, MapViewerDescription.baseVersion)

    pane.addTab(
      opening: try write("b.geojson"), startDirectory: scratch.url.path, for: nil)

    XCTAssertEqual(pane.savedDescription().version, MapViewerDescription.tabsVersion)
  }

  /// Catches a restore that builds a view for a tab nobody selected, and a save that changes what
  /// the unselected tab kept. The unselected tabs build no map view, and a second save is equal.
  func testRestoredUnselectedTabsBuildNoViewAndSaveUnchanged() async throws {
    let (pane, _) = try await rig(["a.geojson", "b.geojson", "c.geojson"])

    pane.select(pane.tabs[1])

    let written = pane.savedDescription()

    guard case .object(var fields) = written.payload,
      case .array(var entries)? = fields["tabs"],
      case .object(var first) = entries[0]
    else { return XCTFail("the saved payload has no tab list: \(written.payload)") }

    first["fieldFromANewerBuild"] = .string("kept")
    entries[0] = .object(first)
    fields["tabs"] = .array(entries)

    let saved = AppletDescription(
      type: written.type, version: written.version, payload: .object(fields))
    let restored = try MapViewerApplet(
      restoring: saved, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    restored.host = host
    panes.append(restored)

    TabReportReplayer.attach(to: host, for: restored) { XCTFail($0) }

    restored.start(origin: .restore)

    for tab in restored.tabs { await tab.untilSettled() }

    XCTAssertEqual(restored.tabCount, 3)
    XCTAssertEqual(restored.selectedPosition, 1)
    XCTAssertNotNil(restored.tabs[1].builtContent)
    XCTAssertNil(restored.tabs[0].builtContent)
    XCTAssertNil(restored.tabs[2].builtContent)
    XCTAssertEqual(restored.savedDescription(), saved, "a save changed the unselected tab's record")
  }

  /// Catches a one-tab description from an older build that no longer restores. It becomes a pane
  /// with one tab.
  func testAnOlderOneTabDescriptionRestoresOneTab() async throws {
    let (pane, _) = try await rig(["a.geojson"])
    let restored = try MapViewerApplet(
      restoring: pane.savedDescription(), directories: DirectoryResolver.testing(),
      sources: .testing())

    panes.append(restored)

    XCTAssertEqual(restored.tabCount, 1)
  }

  // MARK: The load gate

  /// Catches a drop of many files that reads them all at once. At most the gate's limit read, and
  /// the rest wait for a slot.
  func testADropOfManyFilesReadsAtMostFourAtOnce() async throws {
    let pane = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    let script = ReadScript()
    let names = (0..<6).map { "f\($0).geojson" }
    let holds = names.map { script.hold($0) }

    pane.host = host
    pane.readDocument = { await script.read($0, $1, $2) }
    panes.append(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    let (waits, signal) = AsyncStream.makeStream(of: Void.self)

    pane.loadGate.onWaiting = { signal.yield() }

    for name in names {
      pane.addTab(opening: try write(name), startDirectory: scratch.url.path, for: nil)
    }

    var seen = 0

    for await _ in waits {
      seen += 1

      if seen == 2 { break }
    }

    XCTAssertEqual(pane.loadGate.running, 4)
    XCTAssertEqual(pane.loadGate.waitingCount, 2)

    for hold in holds { await hold.open() }

    for tab in pane.tabs { await tab.untilSettled() }

    XCTAssertEqual(pane.loadGate.running, 0)
    XCTAssertEqual(names.map { script.reads(of: $0) }, Array(repeating: 1, count: 6))
  }

  /// A pane whose gate is full of held reads, with one more tab waiting for a slot.
  private func fullGate() async throws -> (
    pane: MapViewerApplet, script: ReadScript, holds: [ReadHold], waiter: MapTab
  ) {
    let pane = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    let script = ReadScript()
    let names = (0..<5).map { "held\($0).geojson" }
    let holds = names.map { script.hold($0) }

    pane.host = host
    pane.readDocument = { await script.read($0, $1, $2) }
    panes.append(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    let (waits, waiting) = AsyncStream.makeStream(of: Void.self)
    let (starts, started) = AsyncStream.makeStream(of: String.self)

    pane.loadGate.onWaiting = { waiting.yield() }
    script.notifyOnStart { started.yield($0) }

    for name in names {
      pane.addTab(opening: try write(name), startDirectory: scratch.url.path, for: nil)
    }

    for await _ in waits { break }

    var reading: Set<String> = []

    for await name in starts {
      reading.insert(name)

      if reading.count == 4 { break }
    }

    XCTAssertEqual(pane.loadGate.running, 4)
    XCTAssertEqual(pane.loadGate.waitingCount, 1)

    let waiter = try XCTUnwrap(pane.tabs.first { !reading.contains($0.displayName) })

    return (pane, script, holds, waiter)
  }

  /// Catches a tab closed while it waits for a read slot that still reads its whole file once the
  /// slot frees. The closed tab reads nothing and gives its slot back.
  func testATabClosedWhileItWaitsForASlotNeverReadsItsFile() async throws {
    let (pane, script, holds, waiter) = try await fullGate()
    let opening = try XCTUnwrap(waiter.opening)
    let name = waiter.displayName

    let result = await pane.closeTabs(ids: [waiter.id])

    XCTAssertEqual(result, .closed)

    for hold in holds { await hold.open() }

    await opening.value

    for tab in pane.tabs { await tab.untilSettled() }

    XCTAssertEqual(script.reads(of: name), 0, "the closed tab read its file")
    XCTAssertEqual(pane.loadGate.running, 0)
  }

  /// Catches a file chosen beside the map that is replaced while it waits for a slot, and still
  /// reads. The replaced load reads nothing.
  func testAnAsideLoadReplacedWhileItWaitsForASlotNeverReadsItsFile() async throws {
    let (pane, script, holds, waiter) = try await fullGate()
    let first = try write("first.geojson")
    let second = try write("second.geojson")

    let (waits, signal) = AsyncStream.makeStream(of: Void.self)

    pane.loadGate.onWaiting = { signal.yield() }

    let load = waiter.beginAsideLoad(of: first, startDirectory: scratch.url.path)

    for await _ in waits { break }

    let replacement = waiter.beginAsideLoad(of: second, startDirectory: scratch.url.path)

    for hold in holds { await hold.open() }

    _ = try? await load.value
    _ = try? await replacement.value

    XCTAssertEqual(script.reads(of: "first.geojson"), 0, "the replaced load read its file")
  }
}
