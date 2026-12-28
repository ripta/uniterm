import AppKit
import AppletKit
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import LookupTestSupport
import LookupWire
import Synchronization
import Theme
import XCTest

@testable import FileExplorerApplet

private final class AskedFolders: Sendable {
  let folders = Mutex<[String]>([])
}

/// A drag that is refused: nothing of it travels, and a popover beside the pressed row says why. No
/// drag session runs here, and the Escape key is not typed. `FileExplorerUITests` does both in the
/// app. The names that are not UTF-8 are made up, since a local disk refuses them.
@MainActor
final class DragRefusalTests: XCTestCase {
  private var panes: [ExplorerPane] = []
  private let streams = FakeFolderStreams()

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  /// A pane in a window that is on screen, far off it, since a popover shows only from such a one.
  private func pane(lister: FolderLister) async -> ExplorerPane {
    let pane = ExplorerPane("/s", lister: lister)
    panes.append(pane)
    pane.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    pane.window.orderFront(nil)
    await pane.open()
    pane.view.layoutSubtreeIfNeeded()

    return pane
  }

  private func pane(
    _ folders: FakeFolders, reach: FakeReach? = nil,
    dragWaiting: @escaping DragWaiting = DragCheck.systemWaiting
  ) async -> ExplorerPane {
    await pane(
      lister: folders.lister(
        settingApplies: false, watching: streams.watching, reach: reach, dragWaiting: dragWaiting))
  }

  /// A `reach` that records the folder asked about.
  private func recording(_ asked: AskedFolders) -> FakeReach {
    { folder, _ in
      asked.folders.withLock { $0.append(folder) }

      return .success([])
    }
  }

  private func refresh(
    _ pane: ExplorerPane, _ folders: FakeFolders, to entries: [FolderEntry]
  ) async {
    folders.set("/s", to: entries)
    streams.change("a", in: "/s")
    await pane.applet.settle()
  }

  private func repaired(_ name: String, _ byte: UInt8 = 0xFF) -> FolderEntry {
    FolderEntry.file(name).repaired(byte)
  }

  private func row(_ pane: ExplorerPane, _ name: String, exact: Bool = true) throws -> Int {
    try XCTUnwrap(
      pane.view.listing.entries.firstIndex {
        $0.name.utf8.elementsEqual(name.utf8) && $0.hasExactName == exact
      }, "no row \(name.debugDescription)")
  }

  private func pickAll(_ pane: ExplorerPane) {
    pane.table.selectRowIndexes(
      IndexSet(integersIn: 0..<pane.table.numberOfRows), byExtendingSelection: false)
  }

  /// Presses `row` and drags, asking for each row as AppKit does, the first picked one first. It
  /// returns how many files the drag carries. The press puts the keyboard on the table, as a click
  /// does.
  @discardableResult
  private func drag(_ pane: ExplorerPane, from row: Int) -> Int {
    let listing = pane.view.listing
    pane.window.makeFirstResponder(pane.table)
    listing.pressBegan(row: row, clicks: 1)

    let picked = pane.table.selectedRowIndexes
    let rows = picked.contains(row) ? picked : [row]
    let carried = rows.compactMap { listing.tableView(pane.table, pasteboardWriterForRow: $0) }

    listing.pressEnded()

    return carried.count
  }

  private func popover(
    _ pane: ExplorerPane, file: StaticString = #filePath, line: UInt = #line
  ) throws -> DragRefusalPopover {
    let popover = try XCTUnwrap(
      pane.view.listing.refusalPopover, "no popover", file: file, line: line)
    XCTAssertTrue(popover.popover.isShown, "the popover does not show", file: file, line: line)

    return popover
  }

  private func words(_ popover: DragRefusalPopover) -> [String] {
    ([popover.titleLabel, popover.reasonLabel] + popover.nameLabels).map(\.stringValue)
  }

  private func pickedKeys(_ pane: ExplorerPane) -> Set<[UInt8]> {
    Set(pane.table.selectedRowIndexes.map { pane.view.listing.entries[$0].rowKey })
  }

  private var mixed: [FolderEntry] {
    [.file("b"), .file("c"), repaired("a\u{FFFD}", 0xFF), repaired("a\u{FFFD}", 0xFE)]
  }

  /// Catches a drag that carries the good files of a pick and leaves the rest behind, a popover or
  /// status line that does not say why, and a look at the files of a drag refused for their names.
  func testAPickWithABadNameDragsNothingAndSaysWhy() async throws {
    let asked = AskedFolders()
    let pane = await pane(FakeFolders(["/s": mixed]), reach: recording(asked))
    var said: [String] = []
    pane.view.postAnnouncement = { said.append($0) }
    pickAll(pane)
    let picked = pickedKeys(pane)
    let pressed = try row(pane, "c")

    XCTAssertEqual(drag(pane, from: pressed), 0)

    let popover = try popover(pane)
    XCTAssertEqual(
      words(popover),
      [
        "Nothing was dragged", "2 of 4 files have names with invalid characters.", "a\u{FFFD}",
        "a\u{FFFD}",
      ])
    XCTAssertEqual(popover.deselectButton?.title, "Deselect Them")
    XCTAssertEqual(
      popover.popover.positioningRect.midY, pane.table.rect(ofRow: pressed).midY,
      "the popover does not point at the pressed row")

    let status =
      "Nothing was dragged, since 2 of 4 files have names with invalid characters: "
      + "a\u{FFFD}, a\u{FFFD}"
    XCTAssertEqual(pane.view.status.stringValue, status)
    XCTAssertEqual(said, [status], "read more than once, or not at all")
    XCTAssertEqual(pickedKeys(pane), picked, "the refusal changed the pick")
    XCTAssertEqual(asked.folders.withLock { $0 }, [], "the files were looked at")
  }

  /// Catches a button that takes rows out of the pick by where they stood, takes a real file whose
  /// name reads like a repaired one, or leaves a pick that still cannot be dragged.
  func testDeselectThemTakesOutTheNamedEntriesByTheirBytes() async throws {
    let real = FolderEntry.file("a\u{FFFD}")
    let folders = FakeFolders(["/s": mixed + [real]])
    let pane = await pane(folders)
    pickAll(pane)
    drag(pane, from: try row(pane, "c"))

    let button = try XCTUnwrap(popover(pane).deselectButton)
    let before = try row(pane, "c")
    await refresh(pane, folders, to: mixed + [real, .file("0"), .file("00")])
    let after = try row(pane, "c")
    XCTAssertNotEqual(before, after, "the refresh moved no row")
    XCTAssertEqual(
      try popover(pane).popover.positioningRect.midY, pane.table.rect(ofRow: after).midY,
      "the popover did not follow its row")

    button.performClick(nil)

    XCTAssertEqual(pickedKeys(pane), Set([FolderEntry.file("b"), .file("c"), real].map(\.rowKey)))
    XCTAssertEqual(pane.tab.picked, pickedKeys(pane))
    XCTAssertNil(pane.view.listing.refusalPopover)
    XCTAssertTrue(pane.window.firstResponder === pane.table, "the keyboard left the table")
    XCTAssertEqual(pane.view.status.stringValue, "7 items in s")
    XCTAssertEqual(drag(pane, from: try row(pane, "c")), 3)
  }

  /// Catches a button that would leave nothing picked, and a count worded for many about one.
  func testAPickOfOnlyBadNamesOffersNoButton() async throws {
    let pane = await pane(FakeFolders(["/s": [repaired("x\u{FFFD}"), repaired("y\u{FFFD}")]]))

    pickAll(pane)
    XCTAssertEqual(drag(pane, from: 0), 0)
    XCTAssertEqual(
      try popover(pane).reasonLabel.stringValue, "2 of 2 files have names with invalid characters.")
    XCTAssertNil(try popover(pane).deselectButton)

    pane.pick()
    pane.table.selectRowIndexes([0], byExtendingSelection: false)
    XCTAssertEqual(drag(pane, from: 0), 0)
    XCTAssertEqual(
      words(try popover(pane)),
      ["Nothing was dragged", "The name has invalid characters.", "x\u{FFFD}"])
    XCTAssertNil(try popover(pane).deselectButton)
  }

  /// Catches a popover that grows without bound with the number or the length of the names, and a
  /// button that keeps picked the names it only counted.
  func testManyLongNamesAreCutAndCounted() async throws {
    let long = String(repeating: "n", count: 300)
    let bad = (0..<8).map { repaired("\($0)\(long)\u{FFFD}") }
    let pane = await pane(FakeFolders(["/s": [.folder("d")] + bad]))
    pickAll(pane)

    XCTAssertEqual(drag(pane, from: 0), 0)

    let popover = try popover(pane)
    XCTAssertEqual(
      popover.reasonLabel.stringValue, "8 of 9 items have names with invalid characters.")
    XCTAssertEqual(popover.nameLabels.count, DragRefusal.namesListed + 1)
    XCTAssertEqual(popover.nameLabels.last?.stringValue, "and 3 more")
    XCTAssertTrue(
      popover.nameLabels.allSatisfy { $0.stringValue.utf8.count <= DragRefusal.nameBytes })
    XCTAssertTrue(pane.view.status.stringValue.hasSuffix(", and 3 more"))

    try XCTUnwrap(popover.deselectButton).performClick(nil)
    XCTAssertEqual(pickedKeys(pane), [FolderEntry.folder("d").rowKey])
  }

  /// Catches a refusal for too many files, or an unknown real path, with no popover or with a
  /// button that could not help.
  func testTheOtherRefusalsShowThePopoverWithNoButton() async throws {
    let names = (0...ExplorerTab.dragLimit).map { FolderEntry.file("f\($0)") }
    let large = await pane(FakeFolders(["/s": names]))
    pickAll(large)

    XCTAssertEqual(drag(large, from: 0), 0)
    XCTAssertEqual(
      words(try popover(large)),
      ["Nothing was dragged", "A drag carries at most 500 items, and this one had 501."])
    XCTAssertNil(try popover(large).deselectButton)

    let pathless = await pane(
      lister: FolderLister(read: { _, _, report in
        report(.opened(realPath: nil))
        report(.entries([.file("a")]))
        return 0
      }))

    XCTAssertEqual(drag(pathless, from: 0), 0)
    XCTAssertEqual(
      words(try popover(pathless)), ["Nothing was dragged", "The real path of s is not known."])
    XCTAssertNil(try popover(pathless).deselectButton)
  }

  /// Catches a refusal for files that do not answer, or for checks stuck, with no popover.
  func testADragOfFilesThatDoNotAnswerShowsThePopover() async throws {
    let files = (0..<5).map { FolderEntry.file("f\($0)") }
    let stuck = StuckReach()
    defer { stuck.release() }
    let pane = await pane(
      FakeFolders(["/s": files]), reach: stuck.reach, dragWaiting: stuck.waiting)

    XCTAssertEqual(drag(pane, from: 0), 0)
    XCTAssertEqual(
      words(try popover(pane)), ["Nothing was dragged", "s has not answered in time."])
    XCTAssertNil(try popover(pane).deselectButton)

    for row in 1..<4 { drag(pane, from: row) }

    stuck.expectAnswers()
    drag(pane, from: 4)

    XCTAssertEqual(
      words(try popover(pane)),
      ["Nothing was dragged", "Earlier drags still wait for files that do not answer."])
    XCTAssertNil(try popover(pane).deselectButton)
  }

  /// Catches a refusal that does not say what happened: one that blames a drive or the folder for
  /// something else, or runs a sentence of its own into the title's.
  func testEachRefusalSaysWhatHappened() {
    let cases: [(DragRefusal.Cause, String, String)] = [
      (
        .noAnswer(what: "s", others: 0), "s has not answered in time.",
        "Nothing was dragged, since s has not answered in time"
      ),
      (
        .noAnswer(what: "x", others: 1), "x and 1 other item have not answered in time.",
        "Nothing was dragged, since x and 1 other item have not answered in time"
      ),
      (
        .noAnswer(what: "x", others: 2), "x and 2 other items have not answered in time.",
        "Nothing was dragged, since x and 2 other items have not answered in time"
      ),
      (
        .notChecked(.failed(EIO), what: "x"),
        "x could not be checked. The drive is not answering.",
        "Nothing was dragged. x could not be checked. The drive is not answering."
      ),
      (
        .notChecked(.failed(EMFILE), what: "x"),
        "x could not be checked. The lookup failed: Too many open files.",
        "Nothing was dragged. x could not be checked. The lookup failed: Too many open files."
      ),
      (
        .notChecked(.cannotStart, what: "s"),
        "s could not be checked. The lookup helper could not start. Relaunch uniterm.",
        "Nothing was dragged. s could not be checked. The lookup helper could not start. "
          + "Relaunch uniterm."
      ),
      (
        .notChecked(.quitting, what: "s"), "s could not be checked. uniterm is quitting.",
        "Nothing was dragged. s could not be checked. uniterm is quitting."
      ),
    ]

    for (cause, sentence, status) in cases {
      let refusal = DragRefusal(cause: cause, dragged: [.file("x")])

      XCTAssertEqual(refusal.sentence, sentence)
      XCTAssertEqual(refusal.statusText, status)
      XCTAssertEqual(refusal.deselects, [], "\(cause)")
    }
  }

  /// Catches an error on one file said of the whole folder, or worded unlike a pane words it.
  func testAFileThatCouldNotBeCheckedIsNamed() async throws {
    let pane = await pane(
      FakeFolders(["/s": [.file("a"), .file("b")]]),
      reach: { _, _ in .failure(LookupReachFailure(row: 1, failure: .posix(EIO))) })
    pickAll(pane)

    XCTAssertEqual(drag(pane, from: 0), 0)
    XCTAssertEqual(
      try popover(pane).reasonLabel.stringValue,
      "b could not be checked. The drive is not answering.")
  }

  /// Catches a popover that stays up over another folder or tab, after its tab or pane has gone,
  /// after the pick it counts has changed, or through the next press.
  func testThePopoverClosesWhenWhatItIsAboutGoesAway() async throws {
    let folders = FakeFolders(["/s": mixed, "/t": [.file("t")]])
    let pane = await pane(folders)
    let listing = pane.view.listing
    let first = pane.tab.id

    func refuse() throws -> DragRefusalPopover {
      if pane.applet.currentDirectory != "/s" { pane.tab.goBack() }

      pickAll(pane)
      drag(pane, from: try row(pane, "c"))

      return try popover(pane)
    }

    func assertClosed(_ popover: DragRefusalPopover, _ step: String) {
      XCTAssertNil(listing.refusalPopover, step)
      XCTAssertFalse(popover.popover.isShown, step)
    }

    var shown = try refuse()
    listing.pressBegan(row: 0, clicks: 1)
    assertClosed(shown, "the next press")
    listing.pressEnded()

    shown = try refuse()
    listing.dragBegan()
    assertClosed(shown, "a new drag")
    listing.dragEnded()

    shown = try refuse()
    pane.table.selectRowIndexes([0], byExtendingSelection: false)
    assertClosed(shown, "a changed pick")

    shown = try refuse()
    pane.tab.go(to: "/t")
    await pane.applet.settle()
    assertClosed(shown, "another folder")
    pane.tab.goBack()
    await pane.applet.settle()

    shown = try refuse()
    let second = try XCTUnwrap(
      pane.applet.openTab(startingIn: .testing("/t"), for: nil, byGroupOwner: false))
    await pane.applet.settle()
    assertClosed(shown, "another tab")
    _ = pane.applet.selectTab(id: first)

    shown = try refuse()
    _ = await pane.applet.closeTabs(ids: [first])
    assertClosed(shown, "a closed tab")
    XCTAssertEqual(pane.tab.id, second)
  }

  /// Catches a popover that outlives its pane.
  func testThePopoverClosesWithItsPane() async throws {
    let pane = await pane(FakeFolders(["/s": mixed]))
    pickAll(pane)
    drag(pane, from: 0)
    let shown = try popover(pane)

    pane.applet.close()

    XCTAssertNil(pane.view.listing.refusalPopover)
    XCTAssertFalse(shown.popover.isShown)
  }

  /// Catches a popover that goes on naming or counting files the folder no longer lists, and one
  /// that any change of the folder closes.
  func testThePopoverClosesOnlyWhenTheListingNoLongerMatchesIt() async throws {
    let folders = FakeFolders(["/s": mixed])
    let pane = await pane(folders)
    pickAll(pane)
    drag(pane, from: try row(pane, "c"))
    let shown = try popover(pane)

    await refresh(pane, folders, to: mixed + [.file("new")])
    XCTAssertTrue(pane.view.listing.refusalPopover === shown, "an unrelated change closed it")

    await refresh(pane, folders, to: Array(mixed.dropLast()) + [.file("new")])
    XCTAssertNil(pane.view.listing.refusalPopover, "a named file was gone")
    XCTAssertFalse(shown.popover.isShown)
  }

  /// Catches rows held during the refused press that show the drag's files gone only at its release.
  func testAListingThatChangedDuringTheRefusedPressClosesThePopoverAtItsRelease() async throws {
    let folders = FakeFolders(["/s": mixed])
    let pane = await pane(folders)
    let listing = pane.view.listing
    pickAll(pane)

    listing.pressBegan(row: 0, clicks: 1)
    XCTAssertNil(listing.tableView(pane.table, pasteboardWriterForRow: 0))
    XCTAssertEqual(
      listing.tableView(pane.table, selectionIndexesForProposedSelection: [1]),
      pane.table.selectedRowIndexes, "a refused drag sweeps the pick")
    await refresh(pane, folders, to: [.file("b")])
    XCTAssertNotNil(listing.refusalPopover, "closed while its rows still showed")

    listing.pressEnded()
    XCTAssertNil(listing.refusalPopover)
  }

  /// Catches a popover that takes the keyboard from its pane, which leaves the menus with no pane to
  /// act on, and a button that needs a click to take its window first. A test process is never the
  /// active app, so no window of it is key, and `FileExplorerUITests` checks a command.
  func testThePopoverLeavesTheKeyboardOnTheListing() async throws {
    let pane = await pane(FakeFolders(["/s": mixed]))
    pickAll(pane)
    drag(pane, from: 0)
    let shown = try popover(pane)

    XCTAssertTrue(pane.window.firstResponder === pane.table)
    XCTAssertFalse(shown.content.window?.firstResponder === shown.content, "it took the keyboard")
    XCTAssertTrue(try XCTUnwrap(shown.deselectButton).acceptsFirstMouse(for: nil))
  }

  /// Catches Escape that leaves the popover, loses the pick, or moves the keyboard.
  func testEscapeOnTheListingClosesThePopover() async throws {
    let pane = await pane(FakeFolders(["/s": mixed]))
    pickAll(pane)
    let picked = pickedKeys(pane)
    drag(pane, from: 0)
    let shown = try popover(pane)

    try pane.press("\u{1b}", keyCode: 53)

    XCTAssertNil(pane.view.listing.refusalPopover)
    XCTAssertFalse(shown.popover.isShown)
    XCTAssertTrue(pane.window.firstResponder === pane.table)
    XCTAssertEqual(pickedKeys(pane), picked)
  }

  /// Catches Return that opens the pick while the popover offers to change it.
  func testReturnOnTheListingPressesDeselectThem() async throws {
    let folders = FakeFolders(["/s": mixed])
    let pane = await pane(folders)

    for (characters, keyCode) in [("\r", UInt16(36)), ("\u{3}", 76)] {
      pickAll(pane)
      drag(pane, from: 0)
      _ = try popover(pane)

      try pane.press(characters, keyCode: keyCode)
      await pane.applet.settle()

      XCTAssertNil(pane.view.listing.refusalPopover)
      XCTAssertEqual(
        pickedKeys(pane), Set([FolderEntry.file("b"), .file("c")].map(\.rowKey)), "\(keyCode)")
      XCTAssertEqual(pane.host.openedFiles, [])
      XCTAssertTrue(pane.window.firstResponder === pane.table)
    }
  }

  /// Catches a popover with no button that takes Return from the listing.
  func testReturnOpensAsUsualWithNoButton() async throws {
    let stuck = StuckReach()
    defer { stuck.release() }
    let pane = await pane(
      FakeFolders(["/s": [.file("a")]]), reach: stuck.reach, dragWaiting: stuck.waiting)
    pickAll(pane)
    drag(pane, from: 0)
    XCTAssertNil(try popover(pane).deselectButton)

    try await pane.pressReturn()

    XCTAssertEqual(pane.host.openedFiles.map(\.path), ["/s/a"])
  }

  /// Catches a popover left up over another pane, which a zoom makes by hiding this one where it
  /// stands, and a close for that which takes the keyboard from where it has gone.
  func testThePopoverClosesWhenItsPaneIsHidden() async throws {
    let pane = await pane(FakeFolders(["/s": mixed]))
    pickAll(pane)
    drag(pane, from: 0)
    let shown = try popover(pane)
    XCTAssertTrue(pane.window.makeFirstResponder(nil))

    pane.applet.view.isHidden = true

    XCTAssertNil(pane.view.listing.refusalPopover)
    XCTAssertFalse(shown.popover.isShown)
    XCTAssertTrue(pane.window.firstResponder === pane.window, "the keyboard moved")
  }

  /// Catches a popover drawn in the system's colors in a themed app, or one that keeps the old
  /// theme's colors when the theme changes while it shows.
  func testThePopoverFollowsTheTheme() async throws {
    let pane = await pane(FakeFolders(["/s": mixed]))
    pane.applet.apply(.mocha)
    pickAll(pane)
    drag(pane, from: 0)

    for palette in [ThemePalette.mocha, .latte, .mocha] {
      pane.applet.apply(palette)
      let shown = try popover(pane)

      XCTAssertEqual(
        shown.popover.appearance?.name, palette.flavor.isDark ? .darkAqua : .aqua)
      XCTAssertEqual(shown.content.layer?.backgroundColor, palette[.base].cgColor)
      XCTAssertEqual(shown.titleLabel.textColor, palette[.text].nsColor)
      XCTAssertEqual(shown.nameLabels.first?.textColor, palette[.text].nsColor)
    }
  }

  /// Catches a press that is no drag and still shows the popover.
  func testAPressThatIsNoDragShowsNothing() async throws {
    let pane = await pane(FakeFolders(["/s": mixed]))
    pickAll(pane)

    try pane.trackedClick(row: 1)

    XCTAssertNil(pane.view.listing.refusalPopover)
  }
}
