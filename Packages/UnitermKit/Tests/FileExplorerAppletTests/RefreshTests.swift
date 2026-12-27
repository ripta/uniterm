import AppKit
import AppletKit
import CoreServices
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// The listing refreshing in its pane: after a change its watch reports and after focus. These
/// cannot show how it looks. `FileExplorerUITests` sees it in the app.
@MainActor
final class RefreshTests: XCTestCase {
  private var panes: [ExplorerPane] = []
  private let streams = FakeFolderStreams()
  private let scheduler = ManualScheduler()

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func pane(
    _ folder: String = "/s", lister: FolderLister, directories: DirectoryResolver = .testing(),
    height: CGFloat = 300
  ) -> ExplorerPane {
    let pane = ExplorerPane(
      folder, lister: lister, directories: directories, scheduler: scheduler, height: height)
    panes.append(pane)

    return pane
  }

  private func watched(_ folders: FakeFolders) -> FolderLister {
    folders.lister(settingApplies: false, watching: streams.watching)
  }

  private func text(_ pane: ExplorerPane, column: Int, row: Int) throws -> String {
    let cell = try XCTUnwrap(
      pane.table.view(atColumn: column, row: row, makeIfNecessary: true) as? FolderCell)

    return cell.label.stringValue
  }

  private func topName(_ pane: ExplorerPane) -> String {
    pane.view.listing.entries[pane.table.rows(in: pane.table.visibleRect).location].name
  }

  private var numbered: [FolderEntry] {
    (100..<200).map { .file("f\($0)") }
  }

  /// Catches a reported change that is not listed, and a write that leaves a row's time or size as
  /// it was.
  func testAReportedChangeShowsAddedRemovedRenamedAndWrittenEntries() async throws {
    let folders = FakeFolders(["/s": [.file("a", size: 1), .file("b")]])
    let pane = pane(lister: watched(folders))
    await pane.open()
    XCTAssertEqual(streams.live, ["/s"])

    for (name, entries) in [
      ("added", [.file("a", size: 1), .file("b"), .file("c")]),
      ("removed", [.file("a", size: 1), .file("c")]),
      ("renamed", [.file("a", size: 1), .file("d")]),
    ] as [(String, [FolderEntry])] {
      folders.set("/s", to: entries)
      streams.change(name, in: "/s")
      await pane.applet.settle()

      XCTAssertEqual(pane.names, entries.map(\.name), name)
      XCTAssertEqual(pane.table.numberOfRows, entries.count, name)
    }

    XCTAssertEqual(try text(pane, column: 2, row: 0), "1 byte")
    let before = try text(pane, column: 1, row: 0)

    folders.set("/s", to: [.file("a", modified: 500_000_000, size: 2_000), .file("d")])
    streams.change("a", in: "/s")
    await pane.applet.settle()

    XCTAssertEqual(try text(pane, column: 2, row: 0), "2 KB")
    XCTAssertNotEqual(try text(pane, column: 1, row: 0), before)
  }

  /// Catches a refresh that loses the picked row or moves what is on screen: a row added above, the
  /// top row removed, and the picked row removed.
  func testThePickAndTheScrollPositionHoldAcrossARefresh() async throws {
    let folders = FakeFolders(["/s": numbered])
    let pane = pane(lister: watched(folders))
    await pane.open()
    pane.table.scrollRowToVisible(60)
    pane.pick("f155")
    let top = topName(pane)
    let index = try XCTUnwrap(numbered.firstIndex { $0.name == top })

    var entries = [.file("a0"), .file("a1")] + numbered
    folders.set("/s", to: entries)
    streams.change("a0", in: "/s")
    await pane.applet.settle()

    XCTAssertEqual(topName(pane), top, "rows added above")
    XCTAssertEqual(pane.picked, ["f155"])

    // With the top row gone, the next one in view stays where it is.
    let next = numbered[index + 1].name
    let onScreen = { () throws -> CGFloat in
      let row = try XCTUnwrap(pane.view.listing.entries.firstIndex { $0.name == next })

      return pane.table.rect(ofRow: row).minY - pane.table.visibleRect.minY
    }
    let place = try onScreen()

    entries.removeAll { $0.name == top }
    folders.set("/s", to: entries)
    streams.change(top, in: "/s")
    await pane.applet.settle()

    XCTAssertEqual(try onScreen(), place, "the top row removed")
    XCTAssertEqual(pane.picked, ["f155"])

    entries.removeAll { $0.name == "f155" }
    folders.set("/s", to: entries)
    streams.change("f155", in: "/s")
    await pane.applet.settle()

    XCTAssertEqual(pane.picked, [])
    XCTAssertEqual(pane.tab.picked, [])
  }

  /// Catches rows that move under a press, so the release or the second click of a double-click acts
  /// on another entry than the first was on.
  func testAPressActsOnTheRowItWasMadeOn() async throws {
    let folders = FakeFolders(["/s": [.folder("m"), .folder("n")], "/s/m": [], "/s/n": []])
    let pane = pane(lister: watched(folders))
    await pane.open()
    let listing = pane.view.listing

    listing.pressBegan(row: 0, clicks: 1)
    folders.set("/s", to: [.folder("a"), .folder("m"), .folder("n")])
    streams.change("a", in: "/s")
    await pane.applet.settle()
    XCTAssertEqual(pane.names, ["m", "n"], "rows moved during a press")

    pane.pick("m")
    listing.pressEnded()
    XCTAssertEqual(pane.names, ["a", "m", "n"])
    XCTAssertEqual(pane.picked, ["m"])

    // The second click of the double-click lands where "m" was, which now holds "a".
    listing.pressBegan(row: 0, clicks: 2)
    listing.openClicked(row: 0)
    listing.pressEnded()
    await pane.applet.settle()
    XCTAssertEqual(pane.applet.currentDirectory, "/s")

    listing.pressBegan(row: 1, clicks: 1)
    listing.pressEnded()
    listing.pressBegan(row: 1, clicks: 2)
    listing.openClicked(row: 1)
    listing.pressEnded()
    await pane.applet.settle()
    XCTAssertEqual(pane.applet.currentDirectory, "/s/m")
  }

  /// Catches a double-click whose folder is entered while the press is still tracked, so its rows
  /// wait for the release.
  func testAFolderEnteredDuringAPressShowsAtOnce() async {
    let folders = FakeFolders(["/s": [.folder("m")], "/s/m": [.file("inside")]])
    let pane = pane(lister: watched(folders))
    await pane.open()

    pane.view.listing.pressBegan(row: 0, clicks: 2)
    pane.view.listing.openClicked(row: 0)
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["inside"])
    pane.view.listing.pressEnded()
    XCTAssertEqual(pane.names, ["inside"])
  }

  /// Catches an event during a listing that is lost, one that cuts the listing short, and two
  /// listings of one tab at once.
  func testEventsDuringAListingAskForExactlyOneMore() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let parks = Mutex(false)
    let lister = FolderLister(
      read: parked.read(parking: { _ in parks.withLock { $0 } }), watching: streams.watching)
    let pane = pane(lister: lister)
    await pane.open()
    let before = parked.calls.count

    parks.withLock { $0 = true }
    streams.change("a", in: "/s")
    await mainQueueTurn()
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    for name in ["b", "c", "d"] {
      streams.change(name, in: "/s")
      await mainQueueTurn()
    }

    pane.applet.focus()
    await mainQueueTurn()
    XCTAssertEqual(parked.calls.count, before + 1, "a listing was replaced or doubled")

    parks.withLock { $0 = false }
    parked.release()
    await pane.applet.settle()

    XCTAssertEqual(parked.calls.count, before + 2)
  }

  /// Catches a focus that lists nothing, one that lists twice for one gain, one that lists again
  /// while the first listing runs, and one lost during a later listing.
  func testFocusListsOnceAndJoinsTheFirstListing() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let pane = pane(lister: FolderLister(read: parked.read()))
    pane.applet.start(origin: .user)
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    pane.applet.focus()
    await mainQueueTurn()
    parked.release()
    await pane.applet.settle()
    XCTAssertEqual(parked.calls.count, 1, "the first listing was not joined")

    pane.applet.focus()
    await pane.applet.settle()
    XCTAssertEqual(parked.calls.count, 2)

    XCTAssertTrue(pane.window.makeFirstResponder(nil))
    XCTAssertTrue(pane.window.makeFirstResponder(pane.table))
    await pane.applet.settle()
    XCTAssertEqual(parked.calls.count, 3, "a click that gives the pane the keyboard")
  }

  /// Catches a word about reading again that comes and goes with each quick refresh, and one that a
  /// refresh after a slow one takes away for another half second.
  func testReadingAgainShowsOnlyOnceARefreshIsSlow() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let parks = Mutex(false)
    let lister = FolderLister(read: parked.read(parking: { _ in parks.withLock { $0 } }))
    let pane = pane(lister: lister)
    await pane.open()

    parks.withLock { $0 = true }
    pane.applet.focus()
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    scheduler.advance(by: ExplorerTab.slowRefresh - 0.01)
    XCTAssertEqual(pane.view.status.stringValue, "0 items in s")

    scheduler.advance(by: 0.01)
    XCTAssertEqual(pane.view.status.stringValue, "0 items in s, reading again")

    pane.applet.focus()
    await mainQueueTurn()
    parked.releaseOne()
    let followed = await parked.waitUntilParked()
    XCTAssertTrue(followed)
    XCTAssertEqual(pane.view.status.stringValue, "0 items in s, reading again")

    parks.withLock { $0 = false }
    parked.release()
    await pane.applet.settle()
    XCTAssertEqual(pane.view.status.stringValue, "0 items in s")
  }

  /// Catches a folder that says it is read again because the one the user just left was.
  func testAMoveAwayFromASlowRefreshSaysNothingOfReadingAgain() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let parks = Mutex(false)
    let lister = FolderLister(read: parked.read(parking: { _ in parks.withLock { $0 } }))
    let pane = pane(lister: lister)
    await pane.open()

    parks.withLock { $0 = true }
    pane.applet.focus()
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    scheduler.advance(by: ExplorerTab.slowRefresh)
    XCTAssertEqual(pane.view.status.stringValue, "0 items in s, reading again")

    pane.tab.go(to: "/s/m")
    XCTAssertTrue(pane.view.status.isHidden, pane.view.status.stringValue)
  }

  /// Catches a watch started after the entries are read, which misses a change made between the two.
  func testTheWatchIsLiveOnceTheFolderIsOpenAndBeforeItIsRead() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(
      read: { path, _, report in
        report(.opened(realPath: path))
        parked.park()
        return 0
      }, watching: streams.watching)
    let pane = pane(lister: lister)
    pane.applet.start(origin: .user)
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    XCTAssertEqual(streams.live, ["/s"])
  }

  /// Catches rows of one folder shown while a program's read scope is judged on another, as when a
  /// link is pointed elsewhere and listed again during a press.
  func testARetargetedLinkDuringAPressChangesRowsAndPathTogether() async {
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

    pane.view.listing.pressBegan(row: 0, clicks: 1)
    target.withLock { $0 = "/synthetic/two" }
    pane.applet.focus()
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["one"])
    XCTAssertEqual(pane.applet.userFileSource, "/synthetic/one")

    pane.view.listing.pressEnded()
    XCTAssertEqual(pane.names, ["two"])
    XCTAssertEqual(pane.applet.userFileSource, "/synthetic/two")
  }

  /// Catches a table that does not tell of a press it tracks, so rows move under it. The release is
  /// queued before the press, which the table's tracking then takes.
  func testARealPressHoldsTheRowsUntilItsRelease() async throws {
    let folders = FakeFolders(["/s": [.folder("m")], "/s/m": []])
    let pane = pane(lister: watched(folders))
    await pane.open()
    pane.view.layoutSubtreeIfNeeded()
    let table = try XCTUnwrap(pane.view.listing.tableView as? KeyboardTableView)

    var rowsDuringPress: [Int] = []
    let began = table.onPressBegan
    table.onPressBegan = { row, clicks in
      began?(row, clicks)
      pane.view.listing.show(
        [.folder("a"), .folder("m")], picked: [], visit: pane.tab.visit)
      rowsDuringPress.append(table.numberOfRows)
    }

    func click(count: Int) throws {
      let rect = table.rect(ofRow: 0)
      let point = table.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
      let event = { (type: NSEvent.EventType) in
        try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: pane.window.windowNumber, context: nil, eventNumber: 0,
            clickCount: count, pressure: 1))
      }

      NSApplication.shared.postEvent(try event(.leftMouseUp), atStart: false)
      table.mouseDown(with: try event(.leftMouseDown))
    }

    try click(count: 1)

    XCTAssertEqual(rowsDuringPress, [1])
    XCTAssertEqual(table.numberOfRows, 2)
  }

  /// Catches a link pointed at another folder that leaves the watch on the old one, so its changes
  /// refresh nothing, or rows and a read scope's path that disagree.
  func testARefreshOfARetargetedLinkMovesTheWatchWithTheRows() async {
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
    XCTAssertEqual(streams.live, ["/synthetic/one"])

    target.withLock { $0 = "/synthetic/two" }
    pane.applet.focus()
    await pane.applet.settle()

    XCTAssertEqual(streams.live, ["/synthetic/two"])
    XCTAssertEqual(pane.names, ["two"])
    XCTAssertEqual(pane.applet.userFileSource, "/synthetic/two")
    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/link")
  }

  /// Catches a watch kept for a folder the pane left, or a tab or pane that closed, and a shown tab
  /// or a hidden one that has none. Also catches a late event of a left folder listing anything.
  func testOnlyTheFoldersThatTabsShowAreWatched() async throws {
    let folders = FakeFolders(["/s": [.folder("m")], "/s/m": [], "/t": []])
    let pane = pane(lister: watched(folders))
    await pane.open()
    XCTAssertEqual(streams.live, ["/s"])

    let second = try XCTUnwrap(
      pane.applet.openTab(startingIn: .testing("/t"), for: nil, byGroupOwner: false))
    await pane.applet.settle()
    XCTAssertEqual(streams.live, ["/s", "/t"])

    _ = pane.applet.selectTab(id: pane.applet.publishedTabs.all[0].id)
    pane.tab.go(to: "/s/m")
    await pane.applet.settle()
    XCTAssertEqual(streams.live.sorted(), ["/s/m", "/t"])

    _ = await pane.applet.closeTabs(ids: [second])
    XCTAssertEqual(streams.live, ["/s/m"])

    _ = pane.applet.reopenTab(
      stamp: try XCTUnwrap(pane.applet.closedTabStamps.first), startingIn: nil, select: false)
    await pane.applet.settle()
    XCTAssertEqual(streams.live, ["/s/m", "/t"])

    pane.applet.close()
    XCTAssertEqual(streams.live, [])
  }

  /// Catches a hidden tab that is not refreshed, or whose refresh takes the pane over.
  func testAHiddenTabRefreshesAndShowsItWhenSelected() async throws {
    let folders = FakeFolders(["/s": [], "/t": []])
    let pane = pane(lister: watched(folders))
    await pane.open()
    let first = pane.tab.id
    let second = try XCTUnwrap(
      pane.applet.openTab(startingIn: .testing("/t"), for: nil, byGroupOwner: false))
    _ = pane.applet.selectTab(id: first)
    await pane.applet.settle()

    folders.set("/t", to: [.file("new")])
    streams.change("new", in: "/t")
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.publishedTabs.selected, first)
    XCTAssertEqual(pane.names, [])
    XCTAssertEqual(pane.applet.tabs[1].listing?.entries.map(\.name), ["new"])

    _ = pane.applet.selectTab(id: second)
    XCTAssertEqual(pane.names, ["new"])
  }

  /// Catches a removed folder whose old rows stay, and one that comes back and is not seen.
  func testARemovedFolderShowsTheMessageAndComesBack() async {
    let folders = FakeFolders(["/s": [.file("a")]])
    let pane = pane(lister: watched(folders))
    await pane.open()
    pane.pick("a")

    folders.fail("/s", with: ENOENT)
    streams.deliver(to: "/s", [("/s", kFSEventStreamEventFlagRootChanged)])
    streams.clock.advance(by: FolderWatcher.settle)
    await pane.applet.settle()

    XCTAssertTrue(pane.view.listing.isHidden)
    XCTAssertFalse(pane.view.message.isHidden)
    XCTAssertTrue(pane.view.message.stringValue.contains("/s"))
    XCTAssertEqual(pane.applet.userFileSource, UnreadableTabSource.path)
    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(streams.live, ["/s"])

    folders.recover("/s")
    streams.change("s", in: "/s")
    await pane.applet.settle()

    XCTAssertTrue(pane.view.message.isHidden)
    XCTAssertEqual(pane.names, ["a"])
    XCTAssertEqual(pane.picked, ["a"])
    XCTAssertEqual(streams.opened, ["/s", "/s"], "the stream of a moved folder was kept")
  }

  /// Catches a restored tab whose folder was gone never looking again, as after its volume is
  /// mounted.
  func testFocusListsARestoredTabWhoseFolderWasGone() async {
    let folders = FakeFolders(["/s": [.file("back")]])
    let directories = DirectoryResolver.testing(exists: { _ in false })
    let applet = FileExplorerApplet(
      restoring: .init(
        trees: [FileExplorerDescription.tree(folder: "/s")], selected: 0, folders: ["/s"]),
      directories: directories, lister: watched(folders), scheduler: scheduler)
    applet.start(origin: .restore)
    await applet.settle()
    XCTAssertFalse(applet.explorer.message.isHidden)
    XCTAssertEqual(folders.listed, [])
    XCTAssertEqual(streams.live, [])

    applet.focus()
    await applet.settle()

    XCTAssertTrue(applet.explorer.message.isHidden)
    XCTAssertEqual(applet.explorer.listing.entries.map(\.name), ["back"])
    XCTAssertEqual(streams.live, ["/s"])
    applet.close()
  }

  /// Catches a refresh that asks the window to save, which would loop for an explorer on the
  /// folder the layout is saved in.
  func testARefreshChangesNothingThatIsSaved() async {
    let folders = FakeFolders(["/s": []])
    let pane = pane(lister: watched(folders))
    await pane.open()
    let revision = pane.applet.savedStateRevision
    let saved = pane.applet.savedDescription()

    folders.set("/s", to: [.file("layout.json")])
    streams.change("layout.json", in: "/s")
    await pane.applet.settle()
    folders.fail("/s", with: EIO)
    pane.applet.focus()
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.savedStateRevision, revision)
    XCTAssertEqual(pane.applet.savedDescription(), saved)
  }

  /// Catches a watch started, or the events of one handled, on the main thread, and a pane that
  /// does not answer while a watch does not start.
  func testAWatchIsStartedAndHandledOffTheMainThread() async {
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let entered = DispatchSemaphore(value: 0)
    let onMain = Mutex<[Bool]>([])
    var watching = streams.watching
    let open = watching.open
    watching.open = { path, deliver in
      onMain.withLock { $0.append(Thread.isMainThread) }
      entered.signal()
      _ = release.wait(timeout: .now() + 10)

      return open(path, deliver)
    }
    let folders = FakeFolders(["/s": [.file("a")], "/synthetic/home": [.file("h")]])
    let pane = pane(
      lister: folders.lister(settingApplies: false, watching: watching))
    pane.applet.start(origin: .user)

    let isStarting = await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(returning: entered.wait(timeout: .now() + 10) == .success)
      }
    }
    XCTAssertTrue(isStarting)
    XCTAssertEqual(onMain.withLock { $0 }, [false])

    pane.tab.goHome()
    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/home")

    release.signal()
    release.signal()
    await pane.applet.settle()
    XCTAssertEqual(pane.names, ["h"])
  }

  /// Catches events of a real stream filtered or merged on the main thread.
  func testARealEventIsFilteredAndMergedOffTheMainThread() async throws {
    let folder = try makeRealFolder()
    let filtered = Mutex<[Bool]>([])
    let merged = Mutex<[Bool]>([])
    var watching = FolderWatching.system
    let open = watching.open
    watching.open = { path, deliver in
      open(path) { events in
        filtered.withLock { $0.append(Thread.isMainThread) }
        deliver(events)
      }
    }
    watching.clock = ThreadRecordingClock { onMain in merged.withLock { $0.append(onMain) } }

    let pane = pane(
      folder,
      lister: FolderLister(
        read: { path, isCancelled, report in
          FolderReader.read(path, isCancelled: isCancelled, report: report)
        }, watching: watching))
    await pane.open()

    let shown = expectation(description: "the change shows")
    shown.assertForOverFulfill = false
    let onChange = pane.tab.onChange
    pane.tab.onChange = { [weak tab = pane.tab] old in
      onChange?(old)

      if tab?.listing?.entries.map(\.name) == ["a"] { shown.fulfill() }
    }
    XCTAssertTrue(FileManager.default.createFile(atPath: folder + "/a", contents: nil))
    await fulfillment(of: [shown], timeout: 10)

    XCTAssertFalse(filtered.withLock { $0 }.isEmpty)
    XCTAssertFalse(merged.withLock { $0 }.isEmpty)
    XCTAssertEqual(filtered.withLock { $0.filter { $0 } }, [], "filtered on the main thread")
    XCTAssertEqual(merged.withLock { $0.filter { $0 } }, [], "merged on the main thread")
  }

  /// Catches a real folder whose changes reach no pane, a folder entered through a link included.
  /// Each wait is for the listing that shows the change.
  func testARealFolderEnteredThroughALinkRefreshes() async throws {
    let folder = try makeRealFolder()
    let manager = FileManager.default
    try manager.createDirectory(atPath: folder + "/target", withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      atPath: folder + "/link", withDestinationPath: folder + "/target")

    let pane = pane(folder + "/link", lister: FolderLister())
    await pane.open()

    func shows(_ names: [String], after change: () throws -> Void) async throws {
      let shown = expectation(description: names.joined(separator: " "))
      shown.assertForOverFulfill = false
      let onChange = pane.tab.onChange
      pane.tab.onChange = { [weak tab = pane.tab] old in
        onChange?(old)

        if tab?.listing?.entries.map(\.name) == names { shown.fulfill() }
      }

      try change()
      await fulfillment(of: [shown], timeout: 10)
      pane.tab.onChange = onChange
    }

    try await shows(["a"]) {
      XCTAssertTrue(manager.createFile(atPath: folder + "/target/a", contents: nil))
    }
    try await shows(["b"]) {
      try manager.moveItem(atPath: folder + "/target/a", toPath: folder + "/target/b")
    }
    try await shows([]) { try manager.removeItem(atPath: folder + "/target/b") }

    XCTAssertEqual(pane.names, [])
    XCTAssertEqual(pane.applet.userFileSource, folder + "/target")
  }

  private struct ThreadRecordingClock: WatchClock {
    let record: @Sendable (_ onMain: Bool) -> Void
    private let real = DispatchWatchClock()

    init(record: @escaping @Sendable (_ onMain: Bool) -> Void) {
      self.record = record
    }

    func now() -> Double {
      record(Thread.isMainThread)
      return real.now()
    }

    func schedule(after delay: Double, _ work: @escaping @Sendable () -> Void) {
      real.schedule(after: delay) { [record] in
        record(Thread.isMainThread)
        work()
      }
    }
  }

  private func mainQueueTurn() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    await Task.yield()
  }
}
