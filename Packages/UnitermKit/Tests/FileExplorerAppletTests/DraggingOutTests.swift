import AppKit
import AppletKit
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// Rows dragged out of the listing: what each puts on the pasteboard, what a drop may do with it,
/// and what the listing holds back while a drag runs. No drag session runs here, so these cannot
/// show that AppKit starts one or that another pane or app takes it. `FileExplorerUITests` drags
/// between panes in the app.
@MainActor
final class DraggingOutTests: XCTestCase {
  private var panes: [ExplorerPane] = []
  private let streams = FakeFolderStreams()

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func pane(_ folder: String = "/s", lister: FolderLister) -> ExplorerPane {
    let pane = ExplorerPane(folder, lister: lister)
    panes.append(pane)

    return pane
  }

  private func watched(_ folders: FakeFolders) -> FolderLister {
    folders.lister(settingApplies: false, watching: streams.watching)
  }

  private func writer(_ pane: ExplorerPane, row: Int) -> (any NSPasteboardWriting)? {
    pane.view.listing.tableView(pane.table, pasteboardWriterForRow: row)
  }

  private func item(_ pane: ExplorerPane, _ name: String) throws -> NSPasteboardItem {
    let row = try XCTUnwrap(
      pane.names.firstIndex { $0.utf8.elementsEqual(name.utf8) }, "no row \(name.debugDescription)")

    return try XCTUnwrap(writer(pane, row: row) as? NSPasteboardItem, "no item for \(name)")
  }

  /// The bytes of the path a written URL names.
  private func pathBytes(_ item: NSPasteboardItem) throws -> [UInt8] {
    let text = try XCTUnwrap(item.string(forType: .fileURL))
    XCTAssertTrue(text.hasPrefix("file:///"), text)
    XCTAssertFalse(text.hasSuffix("/"), text)
    XCTAssertNil(text.rangeOfCharacter(from: CharacterSet(charactersIn: " #\n")), text)

    let path = try XCTUnwrap(String(text.dropFirst("file://".count)).removingPercentEncoding)

    return Array(path.utf8)
  }

  /// Reads the pasteboard as the viewers read a drop.
  private func dropped(_ writers: [any NSPasteboardWriting]) -> [String] {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }

    pasteboard.clearContents()
    XCTAssertTrue(pasteboard.writeObjects(writers))

    let read = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])

    return (read as? [URL] ?? []).map(\.path)
  }

  /// Catches a row whose URL names another file than the row does, as one that loses a character a
  /// URL gives a meaning, changes the form of an accented letter, ends a folder or a link to one in
  /// a slash, or follows a link. Also catches text beside the URL, which a shell could run.
  func testEachRowCarriesOnlyTheURLOfItsOwnEntry() async throws {
    let folder = try makeRealFolder()
    let manager = FileManager.default
    let files = ["a b", "c#d", "e%f", "g\nh", "caf\u{e9}", "nai\u{308}ve", "\u{301}lead"]

    // Made by the system call, so each name is on disk in these bytes. Foundation would decompose
    // its accents on the way.
    for name in files {
      let descriptor = open(folder + "/" + name, O_CREAT | O_EXCL | O_WRONLY, 0o600)
      XCTAssertGreaterThanOrEqual(descriptor, 0, name.debugDescription)
      close(descriptor)
    }

    for name in ["sub", "Thing.app"] {
      try manager.createDirectory(atPath: folder + "/" + name, withIntermediateDirectories: false)
    }

    for (link, target) in [("to-file", "a b"), ("to-folder", "sub"), ("dangling", "gone")] {
      try manager.createSymbolicLink(
        atPath: folder + "/" + link, withDestinationPath: folder + "/" + target)
    }

    let pane = pane(folder, lister: FolderLister())
    await pane.open()
    let names = files + ["sub", "Thing.app", "to-file", "to-folder", "dangling"]
    XCTAssertEqual(pane.names.count, names.count)

    for name in names {
      let item = try item(pane, name)

      XCTAssertEqual(item.types, [.fileURL], name.debugDescription)
      XCTAssertEqual(try pathBytes(item), Array("\(folder)/\(name)".utf8), name.debugDescription)
    }
  }

  /// Catches a drag from a folder shown through a link that carries the link's path, which another
  /// program can point at another folder before the file is moved.
  func testARowOfALinkedFolderCarriesTheRealFoldersPath() async throws {
    let folder = try makeRealFolder()
    let manager = FileManager.default
    try manager.createDirectory(atPath: folder + "/target", withIntermediateDirectories: false)
    XCTAssertTrue(manager.createFile(atPath: folder + "/target/a", contents: nil))
    try manager.createSymbolicLink(
      atPath: folder + "/link", withDestinationPath: folder + "/target")

    let pane = pane(folder + "/link", lister: FolderLister())
    await pane.open()

    XCTAssertEqual(pane.applet.currentDirectory, folder + "/link")
    XCTAssertEqual(try pathBytes(item(pane, "a")), Array((folder + "/target/a").utf8))
  }

  /// Catches rows of several that lose their order or their files on the way to a viewer. The
  /// folders exist only here, so it also catches a drag that reads the disk to make its URLs.
  func testRowsReadBackAsTheirFilesInTheListingsOrder() async throws {
    let folders = FakeFolders(["/synthetic/s": [.folder("m"), .file("a"), .file("b")]])
    let pane = pane("/synthetic/s", lister: watched(folders))
    await pane.open()

    let writers = try (0..<3).map { try XCTUnwrap(writer(pane, row: $0)) }

    XCTAssertEqual(dropped(writers), ["/synthetic/s/m", "/synthetic/s/a", "/synthetic/s/b"])
    XCTAssertNil(writer(pane, row: -1))
    XCTAssertNil(writer(pane, row: 3))
  }

  /// Catches a row with a repaired name that travels, whose URL names no file or another one.
  func testARowWhoseNameIsNotItsBytesStaysBehind() async throws {
    var repaired = FolderEntry.file("a\u{FFFD}")
    repaired.hasExactName = false
    let pane = pane(lister: watched(FakeFolders(["/s": [repaired, .file("b")]])))
    await pane.open()

    XCTAssertNil(writer(pane, row: try XCTUnwrap(pane.names.firstIndex(of: "a\u{FFFD}"))))
    XCTAssertEqual(try pathBytes(item(pane, "b")), Array("/s/b".utf8))
  }

  /// Catches a reader that takes a repaired name for the entry's own.
  func testANameThatIsNotUTF8IsNotExact() {
    func read(_ bytes: [UInt8]) -> (text: String, isExact: Bool) {
      (bytes + [0]).map { CChar(bitPattern: $0) }.withUnsafeBufferPointer {
        FolderReader.name($0.baseAddress!)
      }
    }

    XCTAssertTrue(read(Array("caf\u{e9}".utf8)).isExact)
    XCTAssertTrue(read(Array("a\u{FFFD}".utf8)).isExact)

    let latin = read([0x63, 0x61, 0x66, 0xE9])
    XCTAssertFalse(latin.isExact)
    XCTAssertEqual(latin.text, "caf\u{FFFD}")
  }

  /// Catches a drag that sends the folder as typed when its real path is not known, which may lead
  /// somewhere else by the time another app takes the file.
  func testNoRowTravelsFromAFolderWhoseRealPathIsUnknown() async {
    let lister = FolderLister(read: { _, _, report in
      report(.opened(realPath: nil))
      report(.entries([.file("a")]))
      return 0
    })
    let pane = pane(lister: lister)
    await pane.open()

    XCTAssertEqual(pane.names, ["a"])
    XCTAssertNil(writer(pane, row: 0))
  }

  /// Catches a drag that offers to delete, or a move inside uniterm with nowhere to put it.
  func testAnotherAppMayMoveOrCopyAndUnitermMayOnlyCopy() {
    XCTAssertEqual(KeyboardTableView.dragOperations(for: .outsideApplication), [.copy, .move])
    XCTAssertEqual(KeyboardTableView.dragOperations(for: .withinApplication), .copy)
  }

  /// Catches a data source method whose name AppKit does not call, which compiles all the same.
  func testTheTableIsAskedForEachRowAndToldOfTheDrag() async {
    let pane = pane(lister: watched(FakeFolders(["/s": []])))
    let source = pane.view.listing

    for selector in [
      #selector(NSTableViewDataSource.tableView(_:pasteboardWriterForRow:)),
      #selector(NSTableViewDataSource.tableView(_:draggingSession:willBeginAt:forRowIndexes:)),
      #selector(NSTableViewDataSource.tableView(_:draggingSession:endedAt:operation:)),
      #selector(NSTableViewDelegate.tableView(_:selectionIndexesForProposedSelection:)),
    ] {
      XCTAssertTrue(source.responds(to: selector), NSStringFromSelector(selector))
    }
  }

  // MARK: What a drag or an open leaves behind

  private func repaired(_ entry: FolderEntry) -> FolderEntry {
    var entry = entry
    entry.hasExactName = false

    return entry
  }

  /// Starts a drag of the picked rows as AppKit does, asking for each. True when any row travels.
  private func drag(_ pane: ExplorerPane) -> Bool {
    !pane.table.selectedRowIndexes.compactMap { writer(pane, row: $0) }.isEmpty
  }

  private var status: (ExplorerPane) -> String {
    { $0.view.status.stringValue }
  }

  /// Catches Return on a repaired name that enters another folder, which really has that name.
  func testAFolderWithARepairedNameIsNotEntered() async throws {
    let folders = FakeFolders([
      "/s": [repaired(.folder("d\u{FFFD}"))], "/s/d\u{FFFD}": [.file("another")],
    ])
    let pane = pane(lister: watched(folders))
    await pane.open()
    pane.pick("d\u{FFFD}")

    try await pane.pressReturn()

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(pane.names, ["d\u{FFFD}"])
    XCTAssertEqual(status(pane), "Not opened, since the name is not valid UTF-8: d\u{FFFD}")

    pane.tab.refresh(.event)
    await pane.applet.settle()
    XCTAssertEqual(status(pane), "Not opened, since the name is not valid UTF-8: d\u{FFFD}")

    pane.pick()
    XCTAssertEqual(status(pane), "1 item in s")
  }

  /// Catches a pick that opens a file or a folder which only has a repaired name of one picked, or
  /// that drops it without a word.
  func testAPickOpensWhatItCanAndNamesTheRest() async throws {
    let folders = FakeFolders([
      "/s": [
        repaired(.folder("d\u{FFFD}")), .folder("e"), repaired(.file("f\u{FFFD}")), .file("g"),
      ],
      "/s/e": [],
    ])
    let pane = pane(lister: watched(folders))
    await pane.open()
    pane.pick("d\u{FFFD}", "e", "f\u{FFFD}", "g")

    try await pane.pressReturn()

    XCTAssertEqual(pane.titles, ["s", "e"])
    XCTAssertEqual(pane.host.openedFiles.map(\.path), ["/s/g"])

    XCTAssertEqual(
      status(pane), "Not opened, since the names are not valid UTF-8: d\u{FFFD}, f\u{FFFD}")
  }

  /// Catches rows that stay behind a drag without a word.
  func testADragNamesTheRowsItLeavesBehind() async {
    let folders = FakeFolders(["/s": [repaired(.file("a\u{FFFD}")), .file("b")]])
    let pane = pane(lister: watched(folders))
    await pane.open()

    pane.pick("a\u{FFFD}", "b")

    XCTAssertTrue(drag(pane))
    XCTAssertEqual(status(pane), "Not dragged, since the name is not valid UTF-8: a\u{FFFD}")

    pane.pick("a\u{FFFD}")
    pane.view.listing.pressBegan(row: 0, clicks: 1)
    XCTAssertFalse(drag(pane))
    XCTAssertEqual(status(pane), "Not dragged, since the name is not valid UTF-8: a\u{FFFD}")
  }

  /// Catches a drag from a folder whose real path is not known that does nothing without a word.
  func testADragWithNoRealPathSaysWhy() async {
    let lister = FolderLister(read: { _, _, report in
      report(.opened(realPath: nil))
      report(.entries([.file("a")]))
      return 0
    })
    let pane = pane(lister: lister)
    await pane.open()

    pane.pick("a")

    XCTAssertFalse(drag(pane))
    XCTAssertEqual(status(pane), "Nothing was dragged, since the real path of s is not known")
  }

  /// Catches a drag of so many rows that AppKit's look at each holds the app, and a refusal that
  /// carries part of the pick or does not give the limit.
  func testADragOfMoreRowsThanTheLimitIsRefused() async {
    let names = (0...ExplorerTab.dragLimit).map { "f\($0)" }
    let pane = pane(lister: watched(FakeFolders(["/s": names.map { .file($0) }])))
    await pane.open()
    let table = pane.table

    table.selectRowIndexes(IndexSet(integersIn: 0..<names.count), byExtendingSelection: false)
    XCTAssertFalse(drag(pane))
    XCTAssertEqual(
      status(pane), "Nothing was dragged. A drag carries at most 500 items, and this one had 501")
    XCTAssertEqual(
      pane.view.listing.tableView(table, selectionIndexesForProposedSelection: [3]),
      table.selectedRowIndexes, "a refused drag sweeps the pick")
    pane.view.listing.pressEnded()
    XCTAssertEqual(
      pane.view.listing.tableView(table, selectionIndexesForProposedSelection: [3]), [3])

    table.selectRowIndexes(
      IndexSet(integersIn: 0..<ExplorerTab.dragLimit), byExtendingSelection: false)
    XCTAssertNotNil(writer(pane, row: 0))
    XCTAssertNotNil(writer(pane, row: ExplorerTab.dragLimit - 1))
    XCTAssertNotNil(writer(pane, row: ExplorerTab.dragLimit), "a row outside the pick drags alone")
  }

  /// Catches a drag started on a folder that has stopped answering, where AppKit's look at each
  /// file would hold the app for as long as the mount does, and a check run on the main thread.
  func testNoDragStartsUntilItsFilesAnswer() async {
    let pane = pane(lister: watched(FakeFolders(["/s": [.file("a")]])))
    await pane.open()

    let answers = DispatchSemaphore(value: 0)
    defer { answers.signal() }
    let asked = Mutex<[String]>([])
    let askedOnMain = Mutex(false)
    pane.tab.patience = 0.05
    pane.tab.reachProbe = { path in
      asked.withLock { $0.append(path) }
      if Thread.isMainThread { askedOnMain.withLock { $0 = true } }
      answers.wait()
      answers.signal()

      return true
    }

    pane.pick("a")

    XCTAssertFalse(drag(pane))
    XCTAssertEqual(status(pane), "Nothing was dragged, since s is not answering")
    XCTAssertFalse(askedOnMain.withLock { $0 })

    pane.view.listing.pressBegan(row: 0, clicks: 1)
    answers.signal()
    pane.tab.patience = 10
    XCTAssertTrue(drag(pane))
    XCTAssertEqual(asked.withLock { $0 }, ["/s", "/s/a"], "a check still out was started again")
  }

  /// Catches a check that starts only once the drag does, which a slow volume then fails.
  func testThePressStartsTheCheckOfWhatItWouldDrag() async {
    let pane = pane(lister: watched(FakeFolders(["/s": [.file("a"), .file("b"), .file("c")]])))
    await pane.open()

    let asked = Mutex<[String]>([])
    let done = expectation(description: "asked")
    pane.tab.reachProbe = { path in
      asked.withLock { $0.append(path) }
      if path == "/s/b" { done.fulfill() }

      return true
    }
    pane.pick("a", "b")

    pane.view.listing.pressBegan(row: 1, clicks: 1)
    await fulfillment(of: [done])
    XCTAssertTrue(drag(pane))
    pane.view.listing.pressEnded()

    XCTAssertEqual(asked.withLock { $0 }, ["/s", "/s/a", "/s/b"])
  }

  // MARK: A click on one of several picked rows

  private func pickedBoth() async -> (FakeFolders, ExplorerPane) {
    let (folders, pane) = await opened()
    pane.view.layoutSubtreeIfNeeded()
    pane.pick("m", "n")

    return (folders, pane)
  }

  /// Catches a click that narrows the pick only after a delay, which a refresh that arrived during
  /// the press cancels, so that Return and a drag act on every row still picked.
  func testAClickOnAPickedRowPicksItAloneAtItsRelease() async throws {
    let (_, pane) = await pickedBoth()

    try pane.trackedClick(row: 1) {
      pane.view.listing.show(
        [.file("a"), .file("m"), .file("n")], picked: pane.tab.picked, visit: pane.tab.visit)
    }

    XCTAssertEqual(pane.names, ["a", "m", "n"])
    XCTAssertEqual(pane.picked, ["n"])
    XCTAssertEqual(pane.tab.picked, [Array("n".utf8)])
  }

  /// Catches a narrowing that takes the pick from a drag, or from a click that builds or opens one.
  func testAPressThatDragsOrBuildsAPickKeepsIt() async {
    let (_, pane) = await pickedBoth()
    let listing = pane.view.listing

    listing.pressBegan(row: 0, clicks: 1)
    XCTAssertTrue(drag(pane))
    listing.pressEnded()
    XCTAssertEqual(pane.picked, ["m", "n"], "a drag")

    for modifiers in [NSEvent.ModifierFlags.command, .shift, .control, .option] {
      listing.pressBegan(row: 0, clicks: 1, modifiers: modifiers)
      listing.pressEnded()
      XCTAssertEqual(pane.picked, ["m", "n"], "a click with \(modifiers.rawValue)")
    }

    listing.pressBegan(row: 0, clicks: 2)
    listing.pressEnded()
    XCTAssertEqual(pane.picked, ["m", "n"], "a second click")
  }

  // MARK: Rows held during a drag

  private func refresh(_ pane: ExplorerPane, _ folders: FakeFolders, in path: String = "/s") async {
    folders.set(path, to: [.file("a"), .file("m"), .file("n")])
    streams.change("a", in: path)
    await pane.applet.settle()
  }

  private func opened() async -> (FakeFolders, ExplorerPane) {
    let folders = FakeFolders(["/s": [.file("m"), .file("n")], "/t": [.file("t")]])
    let pane = pane(lister: watched(folders))
    await pane.open()

    return (folders, pane)
  }

  /// Catches rows that move under a drag, and a drag that ends and leaves the listing as it was.
  func testARefreshDuringADragWaitsForItsEnd() async {
    let (folders, pane) = await opened()
    pane.pick("m")

    pane.view.listing.dragBegan()
    await refresh(pane, folders)
    XCTAssertEqual(pane.names, ["m", "n"], "rows moved during a drag")

    pane.view.listing.dragEnded()
    XCTAssertEqual(pane.names, ["a", "m", "n"])
    XCTAssertEqual(pane.picked, ["m"])
  }

  /// Catches a press whose release draws rows that a drag still holds.
  func testAPressEndingUnderADragReleasesNothing() async {
    let (folders, pane) = await opened()
    let listing = pane.view.listing

    listing.pressBegan(row: 0, clicks: 1)
    listing.dragBegan()
    await refresh(pane, folders)
    listing.pressEnded()
    XCTAssertEqual(pane.names, ["m", "n"])

    listing.dragEnded()
    XCTAssertEqual(pane.names, ["a", "m", "n"])
  }

  /// Catches a drag whose end is never told freezing the listing, and a release of it that moves
  /// rows under the next press.
  func testTheNextPressClearsADragThatNeverEnded() async {
    let (folders, pane) = await opened()
    let listing = pane.view.listing

    listing.dragBegan()
    await refresh(pane, folders)
    listing.pressBegan(row: 0, clicks: 1)
    XCTAssertEqual(pane.names, ["m", "n"], "rows moved under a press")

    listing.pressEnded()
    XCTAssertEqual(pane.names, ["a", "m", "n"])
  }

  /// Catches a drag that holds back the rows of a folder the tab has moved to.
  func testAMoveDuringADragShowsTheNewFolderAndItsChanges() async {
    let (folders, pane) = await opened()

    pane.view.listing.dragBegan()
    pane.tab.go(to: "/t")
    await pane.applet.settle()
    XCTAssertEqual(pane.names, ["t"])

    await refresh(pane, folders, in: "/t")
    XCTAssertEqual(pane.names, ["a", "m", "n"])

    pane.view.listing.dragEnded()
    XCTAssertEqual(pane.names, ["a", "m", "n"])
  }

  /// Catches a tab whose held rows are lost or drawn early when another tab is selected.
  func testATabLeftDuringADragDrawsWhatArrivedOnceTheDragEnds() async throws {
    let (folders, pane) = await opened()
    let first = pane.tab.id
    let listing = pane.view.listing

    listing.dragBegan()
    _ = try XCTUnwrap(
      pane.applet.openTab(startingIn: .testing("/t"), for: nil, byGroupOwner: false))
    await refresh(pane, folders)
    _ = pane.applet.selectTab(id: first)
    XCTAssertEqual(pane.names, ["m", "n"])

    listing.dragEnded()
    XCTAssertEqual(pane.names, ["a", "m", "n"])
  }

  /// Catches a drag that ends after its tab closed and brings the tab's listing back to life.
  func testADragThatOutlivesItsTabEndsQuietly() async throws {
    let (folders, pane) = await opened()
    let second = try XCTUnwrap(
      pane.applet.openTab(startingIn: .testing("/t"), for: nil, byGroupOwner: false))
    await pane.applet.settle()
    let listing = pane.view.listing

    listing.dragBegan()
    _ = await pane.applet.closeTabs(ids: [second])
    listing.dragEnded()
    await refresh(pane, folders)

    XCTAssertEqual(pane.names, ["a", "m", "n"])
    XCTAssertEqual(streams.live, ["/s"])
  }

  /// Catches rows of one folder shown while a program's read scope is judged on another, as when a
  /// link is pointed elsewhere and listed again during a drag.
  func testARetargetedLinkDuringADragChangesRowsAndPathTogether() async {
    let target = Mutex("/synthetic/one")
    let lister = FolderLister(
      read: { _, _, report in
        let real = target.withLock { $0 }
        report(.opened(realPath: real))
        report(.entries([.file((real as NSString).lastPathComponent)]))
        return 0
      }, watching: streams.watching)
    let pane = pane("/synthetic/link", lister: lister)
    await pane.open()

    pane.view.listing.dragBegan()
    target.withLock { $0 = "/synthetic/two" }
    pane.applet.focus()
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["one"])
    XCTAssertEqual(pane.applet.userFileSource, "/synthetic/one")

    pane.view.listing.dragEnded()
    XCTAssertEqual(pane.names, ["two"])
    XCTAssertEqual(pane.applet.userFileSource, "/synthetic/two")
  }
}
