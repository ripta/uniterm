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
  func testNoDragStartsUntilItsFilesAnswer() async throws {
    let pane = pane(lister: watched(FakeFolders(["/s": [.file("a")]])))
    await pane.open()

    let answers = DispatchSemaphore(value: 0)
    defer { answers.signal() }
    let asked = Mutex<[String]>([])
    let askedOnMain = Mutex(false)
    let looking = expectation(description: "looking")
    looking.assertForOverFulfill = false
    pane.tab.patience = 0.05
    pane.tab.reachProbe = { path in
      asked.withLock { $0.append(path) }
      looking.fulfill()
      if Thread.isMainThread { askedOnMain.withLock { $0 = true } }
      answers.wait()
      answers.signal()

      return true
    }

    pane.pick("a")

    XCTAssertFalse(drag(pane))
    XCTAssertEqual(status(pane), "Nothing was dragged, since s has not answered in time")
    XCTAssertFalse(askedOnMain.withLock { $0 })

    await fulfillment(of: [looking])
    pane.view.listing.pressBegan(row: 0, clicks: 1)
    XCTAssertFalse(drag(pane))
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(asked.withLock { $0 }, ["/s"], "a check still out was started again")

    pane.view.listing.pressBegan(row: 0, clicks: 1)
    answers.signal()
    pane.tab.patience = 60
    XCTAssertTrue(drag(pane))
    XCTAssertEqual(status(pane), "1 item in s", "the refusal outlived the drag that started")
  }

  /// Catches a repeated refusal that VoiceOver reads only the first time, since its words are the
  /// same.
  func testEachRefusedAttemptIsAnnounced() async throws {
    let rows = [repaired(.file("a\u{FFFD}"))]
    let lister = FolderLister(read: { _, _, report in
      report(.opened(realPath: nil))
      report(.entries(rows))
      return 0
    })
    let pane = pane(lister: lister)
    var said: [String] = []
    pane.view.postAnnouncement = { said.append($0) }
    await pane.open()
    pane.pick("a\u{FFFD}")

    try await pane.pressReturn()
    try await pane.pressReturn()

    for _ in 0..<2 {
      pane.view.listing.pressBegan(row: 0, clicks: 1)
      XCTAssertFalse(drag(pane))
      pane.view.listing.pressEnded()
    }

    let open = "Not opened, since the name is not valid UTF-8: a\u{FFFD}"
    let dragged = "Nothing was dragged, since the real path of s is not known"
    XCTAssertEqual(said, [open, open, dragged, dragged])
  }

  /// Catches checks that pile up against a mount that does not answer, each holding a thread the
  /// whole app shares, and a listing that waits behind them. Also catches a check still out that is
  /// started again, and a refusal for want of a place that blames a folder never asked.
  func testDragsOnAMountThatNeverAnswersStartOnlyAFewChecks() async throws {
    let files = (0..<6).map { FolderEntry.file("f\($0)") }
    let folders = FakeFolders(["/s": files, "/t": [.file("t")]])
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let started = Mutex(0)
    let looking = expectation(description: "four checks look")
    looking.expectedFulfillmentCount = DragCheckSlots.limit
    looking.assertForOverFulfill = false
    let hang: @Sendable (String) -> Bool = { _ in
      started.withLock { $0 += 1 }
      looking.fulfill()
      release.wait()
      release.signal()

      return true
    }
    let slots = DragCheckSlots()
    let late = "Nothing was dragged, since s has not answered in time"
    let noPlace =
      "Nothing was dragged, since earlier drags still wait for files that do not answer"
    let panes = (0..<3).map { _ in pane(lister: watched(folders)) }
    XCTAssertTrue(panes.allSatisfy { $0.tab.dragSlots === DragCheckSlots.app })

    for pane in panes {
      await pane.open()
      pane.tab.dragSlots = slots
      pane.tab.reachProbe = hang
      pane.tab.patience = 0.01

      // The first row comes back after another, and after the last place is taken. The first four
      // rows have checks out, in every pane, and the others find no place.
      for row in [0, 1, 0, 2, 3, 4, 5, 0] {
        pane.pick("f\(row)")
        pane.view.listing.pressBegan(row: row, clicks: 1)
        XCTAssertFalse(drag(pane))
        pane.view.listing.pressEnded()
        XCTAssertEqual(status(pane), row < 4 ? late : noPlace, "row \(row)")
      }
    }

    // A refusal for want of a place started nothing, so no check but these four is on its way.
    await fulfillment(of: [looking])
    XCTAssertEqual(started.withLock { $0 }, 4)

    // A check that hangs keeps its place after its pane closed, and nothing else waits for it.
    panes[0].applet.close()
    panes[1].pick("f5")
    panes[1].view.listing.pressBegan(row: 5, clicks: 1)
    XCTAssertFalse(drag(panes[1]))
    XCTAssertEqual(status(panes[1]), noPlace)
    panes[1].view.listing.pressEnded()

    panes[2].tab.go(to: "/t")
    await panes[2].applet.settle()
    XCTAssertEqual(panes[2].names, ["t"])
    XCTAssertEqual(started.withLock { $0 }, 4)

    // Once the checks return, drags start again.
    release.signal()
    panes[2].pick("t")
    panes[2].tab.patience = 60

    var dragged = false

    for _ in 0..<500 where !dragged {
      panes[2].view.listing.pressBegan(row: 0, clicks: 1)
      dragged = drag(panes[2])
      panes[2].view.listing.pressEnded()

      if !dragged { try await Task.sleep(for: .milliseconds(10)) }
    }

    XCTAssertTrue(dragged, "a check that returned gave no place back")
  }

  /// Catches a tab that waits another time than its lister was made with, as when the hook by which
  /// a UI test raises the wait no longer reaches the drag.
  func testATabWaitsForItsDragAsLongAsItsListerSays() {
    XCTAssertEqual(FolderLister().dragPatience, 0.5, "the app's own wait")

    let lister = FolderLister(read: { _, _, _ in 0 }, dragPatience: 7)
    let applet = FileExplorerApplet(showing: "/s", directories: .testing(), lister: lister)
    defer { applet.close() }

    XCTAssertEqual(applet.tab.patience, 7)
  }

  /// Catches a press that is no drag and still looks at the files, which on a mount that does not
  /// answer holds a thread for a click. The click goes through the table's own tracking, so it also
  /// catches AppKit asking for a row's URL before the pointer moved.
  func testAPressThatIsNoDragAsksNothing() async throws {
    let pane = pane(lister: watched(FakeFolders(["/s": [.file("a"), .file("b")]])))
    await pane.open()
    pane.view.layoutSubtreeIfNeeded()

    let asked = Mutex<[String]>([])
    pane.tab.reachProbe = { path in
      asked.withLock { $0.append(path) }

      return true
    }
    pane.pick("a", "b")

    try pane.trackedClick(row: 1)
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertEqual(asked.withLock { $0 }, [])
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

extension DraggingOutTests {
  /// Catches a pick of a repaired row that also picks the entry which really has that name, and
  /// then opens it.
  func testARepairedRowDoesNotPickTheEntryThatReallyHasItsName() async throws {
    var repaired = FolderEntry.file("a\u{FFFD}")
    repaired.hasExactName = false
    let pane = pane(lister: watched(FakeFolders(["/s": [repaired, .file("a\u{FFFD}")]])))
    await pane.open()

    let row = try XCTUnwrap(pane.view.listing.entries.firstIndex { !$0.hasExactName })
    pane.table.selectRowIndexes([row], byExtendingSelection: false)

    XCTAssertEqual(pane.tab.pickedEntries, [repaired])

    try await pane.pressReturn()

    XCTAssertTrue(pane.host.openedFiles.isEmpty, "\(pane.host.openedFiles)")
  }

  /// Catches a pick of one repaired row that also picks another whose name repairs to the same text.
  func testTwoRowsRepairedToOneTextArePickedApart() async throws {
    var first = FolderEntry.file("a\u{FFFD}")
    first.hasExactName = false
    first.repairedFrom = [UInt8(ascii: "a"), 0xFF]
    var second = first
    second.repairedFrom = [UInt8(ascii: "a"), 0xFE]

    let pane = pane(lister: watched(FakeFolders(["/s": [first, second]])))
    await pane.open()

    pane.table.selectRowIndexes([0], byExtendingSelection: false)

    XCTAssertEqual(pane.tab.pickedEntries.count, 1)
  }
}
