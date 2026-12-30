import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import ImageTestSupport
import ImageViewerModel
import SourceAccess
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

/// The image viewer with several tabs. Each test names the regression it catches. Every wait is on
/// a state the tab reaches, through `untilQuiet`.
@MainActor
final class ImageViewerTabsTests: XCTestCase {
  private var folder: URL!
  private var panes: PaneFactory!

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
    panes = PaneFactory(folder: folder)

    for name in ["a.png", "b.png", "c.png"] {
      try ImageFixtures.write(ImageFixtures.png(width: 64, height: 32), named: name, in: folder)
    }
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

  private func accountedBytes(_ tab: ImageTab) -> Int {
    let kept = [tab.cache.previous, tab.cache.prefetched].compactMap { $0?.value.bytes }

    return (tab.shot?.bytes ?? 0) + kept.reduce(0, +) + tab.frames.values.map(\.bytes).reduce(0, +)
      + tab.tiles.bytes
  }

  private func titles(_ pane: ImageViewerApplet) -> [String] {
    pane.publishedTabs.all.map(\.title)
  }

  private func shows(_ tab: ImageTab, _ name: String) async -> Bool {
    await tab.untilQuiet()

    return tab.phase == .showing && tab.committedName == name
  }

  /// A pane that shows a.png, with one tab for each name after it.
  private func rig(adding names: [String] = []) async throws -> (ImageViewerApplet, RecordingHost) {
    let pane = panes.makePane()
    let (first, host) = panes.prepare(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    try pane.replaceSource(with: file("a.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    let shown = await shows(first, "a.png")
    XCTAssertTrue(shown)

    for name in names {
      let id = pane.addTab(opening: file(name), startDirectory: folder.path, for: nil)
      let tab = try XCTUnwrap(pane.tabByID[id])
      let loaded = await shows(tab, name)

      XCTAssertTrue(loaded, name)
    }

    return (pane, host)
  }

  // MARK: Adding

  /// Catches an open that replaces the image, one that loses its owner, and one that does not
  /// select the new tab. A second file adds a tab beside the first, and the first keeps its file.
  func testAnAddedTabSitsBesideTheImageIsOwnedByItsOpenerAndIsSelected() async throws {
    let (pane, _) = try await rig()
    let first = pane.publishedTabs.first.id
    let caller = AppletCaller(grant: "connection 1")

    let second = pane.addTab(opening: file("b.png"), startDirectory: folder.path, for: caller)
    let tab = try XCTUnwrap(pane.tabByID[second])
    let loaded = await shows(tab, "b.png")

    XCTAssertTrue(loaded)
    XCTAssertEqual(titles(pane), ["a.png", "b.png"])
    XCTAssertEqual(pane.publishedTabs.selected, second)
    XCTAssertEqual(pane.tabOwner(of: second), caller)
    XCTAssertNil(pane.tabOwner(of: first))
    XCTAssertEqual(pane.tabByID[first]?.committedName, "a.png")
  }

  /// Catches a placeholder tab that keeps its ID and its owner when the first file opens. The file
  /// takes the placeholder's place with a new ID, so the opener never inherits the old owner.
  func testTheFirstFileTakesThePlaceholdersPlaceWithANewTab() async throws {
    let pane = panes.makePane()
    let (_, host) = panes.prepare(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    let placeholder = pane.publishedTabs.first.id
    let previous = AppletCaller(grant: "connection 1")
    let opener = AppletCaller(grant: "connection 2")

    pane.adoptFirstTab(for: previous)

    let made = pane.addTab(opening: file("a.png"), startDirectory: folder.path, for: opener)

    XCTAssertNotEqual(made, placeholder)
    XCTAssertEqual(pane.publishedTabs.all.map(\.id), [made])
    XCTAssertEqual(pane.tabOwner(of: made), opener)
    XCTAssertNil(pane.tabOwner(of: placeholder))
  }

  /// Catches a new tab that inherits the zoom of the tab before it, or any other hidden state. A new
  /// tab starts with its own record: fit zoom, no position, and the folder it was opened in.
  func testANewTabInheritsNothingFromTheTabBeforeIt() async throws {
    let (pane, _) = try await rig()

    pane.selected.zoomIn()

    let id = pane.addTab(opening: file("b.png"), startDirectory: folder.path, for: nil)
    let tab = try XCTUnwrap(pane.tabByID[id])
    let loaded = await shows(tab, "b.png")

    XCTAssertTrue(loaded)
    XCTAssertTrue(tab.content.viewport?.isFit == true, "the new tab opened with the old zoom")
    XCTAssertFalse(pane.tabs[0].content.viewport?.isFit ?? true)
  }

  // MARK: Selection

  /// Catches a step that stops at an end, a number that selects the wrong tab, and 9 that selects
  /// the ninth tab instead of the last. Stepping wraps both ways, a number counts from 1, and 9 is
  /// the last tab.
  func testStepNumberAndLastTabSelectTheRightTab() async throws {
    let (pane, _) = try await rig(adding: ["b.png", "c.png"])
    let ids = pane.publishedTabs.all.map(\.id)

    pane.select(pane.tabs[0])
    pane.step(by: -1)
    XCTAssertEqual(pane.publishedTabs.selected, ids[2])
    pane.step(by: 1)
    XCTAssertEqual(pane.publishedTabs.selected, ids[0])

    pane.selectTab(number: 2)
    XCTAssertEqual(pane.publishedTabs.selected, ids[1])
    pane.selectTab(number: 9)
    XCTAssertEqual(pane.publishedTabs.selected, ids[2])
    pane.selectTab(number: 7)
    XCTAssertEqual(pane.publishedTabs.selected, ids[2], "a number past the tabs moved it")
  }

  // MARK: Closing

  /// Catches a close that keeps a closed tab's image, and a reopen that brings the tab back
  /// anywhere but its place. The closed tab drops its bitmaps and ends its work. The reopened tab
  /// sits where the closed one did and reads its file again.
  func testAClosedTabReleasesItsWorkAndReopensAtItsPlace() async throws {
    let (pane, _) = try await rig(adding: ["b.png", "c.png"])
    let middle = pane.tabs[1]

    pane.select(middle)

    let closed = await pane.closeCurrentTab()

    XCTAssertEqual(closed, .closed)
    XCTAssertTrue(middle.closed)
    XCTAssertEqual(accountedBytes(middle), 0, "a closed tab kept its image")
    XCTAssertEqual(
      pane.bitmapBudget.held(by: pane.lease), pane.tabs.map(accountedBytes).reduce(0, +))
    XCTAssertEqual(titles(pane), ["a.png", "c.png"])

    let stamp = try XCTUnwrap(pane.closedTabStamps.first)
    let reopened = pane.reopenTab(stamp: stamp, startingIn: .none, select: true)

    XCTAssertEqual(reopened, .reopened(title: "b.png"))
    XCTAssertEqual(titles(pane), ["a.png", "b.png", "c.png"])

    let loaded = await shows(pane.selected, "b.png")

    XCTAssertTrue(loaded)
  }

  /// Catches a close of the last tab, which would leave the pane with nothing to show. The host owns
  /// closing the pane, so the pane keeps its only tab.
  func testTheOnlyTabIsNeverClosed() async throws {
    let (pane, _) = try await rig()

    let result = await pane.closeCurrentTab()

    XCTAssertEqual(result, .nothingToClose)
    XCTAssertEqual(pane.tabCount, 1)
  }

  // MARK: Saved state

  /// Catches a single tab that writes the next version, which an older build would refuse, and
  /// several tabs that write the old one. One tab is its own record at version 1. Several are a tab
  /// list and a selection at version 2.
  func testTheSavedFormIsTheRecordForOneTabAndTheListForSeveral() async throws {
    let (pane, _) = try await rig()

    XCTAssertEqual(pane.describe().version, 1)

    let id = pane.addTab(opening: file("b.png"), startDirectory: folder.path, for: nil)
    let loaded = await shows(try XCTUnwrap(pane.tabByID[id]), "b.png")

    XCTAssertTrue(loaded)

    let saved = pane.describe()

    XCTAssertEqual(saved.version, 2)

    guard case .object(let fields) = saved.payload else { return XCTFail("not an object") }

    XCTAssertEqual(Set(fields.keys), ["tabs", "selected"])
    XCTAssertEqual(fields["selected"], .number(1))

    _ = await pane.closeCurrentTab()

    XCTAssertEqual(pane.describe().version, 1)
  }

  /// Catches a restore that loses a tab, or one that reads a tab nobody selected. Every tab comes
  /// back in its place with the selection kept, and only the selected tab reads its file.
  func testARestoredPaneReadsOnlyTheSelectedTab() async throws {
    let (pane, _) = try await rig(adding: ["b.png", "c.png"])

    pane.select(pane.tabs[1])

    let restored = try ImageViewerApplet(
      restoring: pane.describe(), settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
      directories: DirectoryResolver.testing(), sources: .testing())

    let (_, restoredHost) = panes.prepare(restored)

    TabReportReplayer.attach(to: restoredHost, for: restored) { XCTFail($0) }
    restored.start(origin: .restore)

    XCTAssertEqual(titles(restored), ["a.png", "b.png", "c.png"])
    XCTAssertEqual(restored.selectedPosition, 1)

    let loaded = await shows(restored.selected, "b.png")

    XCTAssertTrue(loaded)

    for position in [0, 2] {
      let hidden = restored.tabs[position]

      XCTAssertEqual(hidden.phase, .empty, "a tab nobody selected read its file")
      XCTAssertTrue(hidden.isOffScreen)
    }

    restored.select(restored.tabs[2])

    let later = await shows(restored.tabs[2], "c.png")

    XCTAssertTrue(later)
  }

  /// Catches a payload with one bad entry that restores the others, which drops a file the user
  /// opened. One bad entry refuses the whole pane, and so does a newer version and a selection past
  /// the list. The pane reads versions 1 and 2.
  func testOneBadEntryRefusesTheWholePaneAndTheVersionsKeepTheirForms() throws {
    let good = try ImageViewerDescription(startDirectory: "/d", path: "/d/a.png")
      .appletDescription().payload
    let bad = JSONValue.object(["path": .string("rel.png")])

    for payload in [
      JSONValue.object(["tabs": .array([good, bad]), "selected": .number(0)]),
      .object(["tabs": .array([]), "selected": .number(0)]),
      .object(["tabs": .array([good]), "selected": .number(1)]),
      .object(["selected": .number(0)]),
    ] {
      let description = AppletDescription(type: "image-viewer", version: 2, payload: payload)

      XCTAssertThrowsError(try ImageViewerPane(description), "\(payload)") {
        guard case .corrupt? = $0 as? AppletRestoreError else {
          return XCTFail("expected corrupt for \(payload)")
        }
      }
    }

    let newer = AppletDescription(type: "image-viewer", version: 3, payload: .object([:]))

    XCTAssertThrowsError(try ImageViewerPane(newer)) {
      XCTAssertEqual($0 as? AppletRestoreError, .newerVersion(found: 3, supported: 2))
    }

    let several = AppletDescription(
      type: "image-viewer", version: 2,
      payload: .object(["tabs": .array([good, good]), "selected": .number(1)]))

    XCTAssertEqual(try ImageViewerPane(several).tabs.count, 2)
    XCTAssertEqual(try ImageViewerPane(several).selected, 1)

    let one = AppletDescription(type: "image-viewer", version: 1, payload: good)

    XCTAssertEqual(try ImageViewerPane(one).tabs.count, 1)
  }

  // MARK: Hidden backdrops

  /// Catches a hidden tab whose backdrop is never taken back, which would hold memory for every tab
  /// nobody looks at, and a return that shows a blank tab. The budget takes the backdrop of a hidden
  /// tab, and the tab loads its image again when it is selected.
  func testAHiddenTabsBackdropIsReclaimedAndComesBackOnSelection() async throws {
    let (pane, _) = try await rig(adding: ["b.png"])
    let hidden = pane.tabs[0]

    XCTAssertTrue(hidden.isOffScreen)
    XCTAssertGreaterThan(accountedBytes(hidden), 0)

    let before = pane.bitmapBudget.held(by: pane.lease)

    XCTAssertTrue(pane.bitmapBudget.hidden.releaseOldest())
    XCTAssertEqual(accountedBytes(hidden), 0, "the backdrop was not given back")
    XCTAssertLessThan(pane.bitmapBudget.held(by: pane.lease), before)

    XCTAssertEqual(hidden.content.messageText, "Opening\u{2026}", "a reclaimed tab shows a blank")

    pane.select(hidden)

    let back = await shows(hidden, "a.png")

    XCTAssertTrue(back, "the tab came back blank")
    XCTAssertGreaterThan(accountedBytes(hidden), 0)
  }

  /// Catches a tab that is selected and still on the budget's list of hidden backdrops, which would
  /// let another tab's load take the image the user is looking at.
  func testTheSelectedTabIsNeverOnTheHiddenList() async throws {
    let (pane, _) = try await rig(adding: ["b.png"])

    XCTAssertEqual(pane.bitmapBudget.hidden.count, 1)

    pane.select(pane.tabs[0])

    XCTAssertEqual(pane.bitmapBudget.hidden.count, 1)
    XCTAssertFalse(pane.selected.isOffScreen)

    let closedResult = await pane.closeTabs(ids: [pane.tabs[1].id])

    XCTAssertEqual(closedResult, .closed)
    XCTAssertEqual(pane.bitmapBudget.hidden.count, 0, "a closed tab stayed on the list")
  }

  /// Catches a test of characters, which reads a name in `/` that starts with a combining mark as
  /// relative, and passes over a slash before such a mark in the current image's name.
  func testAMarkedNameIsReadAsTheKernelReadsIt() throws {
    for record in [
      ImageViewerDescription(path: "/\u{301}x"),
      ImageViewerDescription(startDirectory: "/\u{301}x"),
    ] {
      XCTAssertNoThrow(
        try ImageViewerDescription.decode(entry: record.appletDescription().payload), "\(record)")
    }

    let hidden = try ImageViewerDescription(current: "a/\u{301}b").appletDescription().payload

    XCTAssertThrowsError(try ImageViewerDescription.decode(entry: hidden)) {
      guard case .corrupt? = $0 as? AppletRestoreError else { return XCTFail("expected corrupt") }
    }
  }
}
