import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import FileWatchingTestSupport
import LookupPool
import LookupTestSupport
import LookupWire
import SourceAccess
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// The time the Modified column reads, in UTC, and the change notice a test sends by hand.
@MainActor
private final class Clock {
  private final class Instant: Sendable {
    let date = Mutex(Date(timeIntervalSince1970: 0))
  }

  private let instant = Instant()
  private(set) var changed: (@MainActor () -> Void)?

  func set(_ text: String) {
    let date = Date(timeIntervalSince1970: seconds(text))
    instant.date.withLock { $0 = date }
  }

  var times: ExplorerTimes {
    ExplorerTimes(
      now: { [instant] in instant.date.withLock { $0 } },
      calendar: { Calendar(identifier: .gregorian) }, timeZone: { .gmt })
  }

  var subscribe: TimeChangeObserver.Subscribe {
    { [self] handler in
      changed = handler
      return NSObject()
    }
  }
}

private func seconds(_ text: String) -> Double {
  let formatter = ISO8601DateFormatter()

  return formatter.date(from: text + "Z")!.timeIntervalSince1970
}

/// A lister whose every folder holds `entries`.
private func lister(holding entries: [FolderEntry]) -> FolderLister {
  FolderLister(read: { path, _, report in
    report(.opened(realPath: path))
    report(.entries(entries))
    return 0
  })
}

/// The pane's listing: what shows while it is read and after, what it says when it cannot be read,
/// and the table's text. These cannot show how the pane looks. `FileExplorerUITests` sees the rows
/// in the app.
@MainActor
final class ListingPaneTests: XCTestCase {
  private let scheduler = ManualScheduler()
  private let clock = Clock()
  private var windows: [NSWindow] = []

  override func tearDown() async throws {
    for window in windows { window.close() }
    windows = []
  }

  private func pane(
    _ folder: String = "/synthetic/spec", lister: FolderLister,
    width: CGFloat = 500
  ) -> FileExplorerApplet {
    let applet = FileExplorerApplet(
      start: .resolved(.testing(folder)), home: testHome, lister: lister,
      times: clock.times, subscribe: clock.subscribe, scheduler: scheduler)

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    applet.view.frame = NSRect(x: 0, y: 0, width: width, height: 300)
    window.contentView = applet.view
    windows.append(window)

    applet.view.layoutSubtreeIfNeeded()

    return applet
  }

  private func cell(_ applet: FileExplorerApplet, column: Int, row: Int) throws -> FolderCell {
    let table = applet.explorer.listing.tableView

    return try XCTUnwrap(
      table.view(atColumn: column, row: row, makeIfNecessary: true) as? FolderCell)
  }

  private func text(_ applet: FileExplorerApplet, column: Int, row: Int) throws -> String {
    try cell(applet, column: column, row: row).label.stringValue
  }

  /// Waits until the pane has drawn a change after which `holds` is true.
  private func wait(
    for applet: FileExplorerApplet, until holds: @escaping @MainActor () -> Bool
  ) async {
    guard !holds() else { return }

    let drawn = expectation(description: "the pane shows the awaited state")
    let onChange = applet.tab.onChange
    var fulfilled = false

    applet.tab.onChange = { old in
      onChange?(old)

      if !fulfilled, holds() {
        fulfilled = true
        drawn.fulfill()
      }
    }

    await fulfillment(of: [drawn], timeout: 30)
    applet.tab.onChange = onChange
  }

  /// Catches a row with the wrong icon or size, a name that wraps in place of ending in an
  /// ellipsis, a row VoiceOver cannot tell the kind of, and a status line that miscounts.
  func testEachRowShowsItsEntry() async throws {
    let modified = seconds("2026-12-20T08:05:09")
    let applet = pane(
      lister: lister(holding: [
        .folder("docs", modified: modified), .file("notes", modified: modified, size: 2_000),
        FolderEntry(name: "Tool.app", isFolder: false, modified: modified, size: nil),
      ]))
    clock.set("2026-12-23T12:00:00")
    applet.start(origin: .user)
    await applet.settle()

    let table = applet.explorer.listing.tableView
    XCTAssertFalse(applet.explorer.listing.isHidden)
    XCTAssertEqual(table.numberOfRows, 3)
    XCTAssertEqual(table.tableColumns.map(\.title), ["Name", "Modified", "Size"])
    XCTAssertEqual(applet.explorer.status.stringValue, "3 items in spec")

    XCTAssertEqual(try text(applet, column: 0, row: 0), "docs")
    XCTAssertEqual(try text(applet, column: 2, row: 0), "")
    XCTAssertEqual(try text(applet, column: 2, row: 1), "2 KB")

    let folderIcon = try XCTUnwrap(try cell(applet, column: 0, row: 0).icon?.image)
    let fileIcon = try XCTUnwrap(try cell(applet, column: 0, row: 1).icon?.image)
    let symbol = {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.tiffRepresentation
    }
    XCTAssertNotEqual(symbol("folder.fill"), symbol("doc"))
    XCTAssertEqual(folderIcon.tiffRepresentation, symbol("folder.fill"))
    XCTAssertEqual(fileIcon.tiffRepresentation, symbol("doc"))

    let name = try cell(applet, column: 0, row: 1).label
    XCTAssertEqual(name.lineBreakMode, .byTruncatingTail)
    XCTAssertTrue(name.usesSingleLineMode)

    // VoiceOver reads a row's cells in order, and an icon by its description.
    for (row, spoken) in [
      (0, ["docs", "folder", "2026-12-20", ""]), (1, ["notes", "file", "2026-12-20", "2 KB"]),
      (2, ["Tool.app", "file", "2026-12-20", ""]),
    ] {
      let kind = try cell(applet, column: 0, row: row).icon?.image?.accessibilityDescription

      XCTAssertEqual(
        [
          try text(applet, column: 0, row: row), kind, try text(applet, column: 1, row: row),
          try text(applet, column: 2, row: row),
        ], spoken)
    }
  }

  /// Catches a name column that keeps its width in a pane made narrower, which pushes the time and
  /// the size out of sight.
  func testTheNameColumnGivesWayInANarrowPane() async throws {
    let applet = pane(lister: lister(holding: [.file("a-name-long-enough-to-need-cutting.txt")]))
    applet.start(origin: .user)
    await applet.settle()

    let table = applet.explorer.listing.tableView
    let clip = applet.explorer.listing.scrollView.contentView

    for width in [320.0, 700.0] {
      applet.view.window?.setContentSize(NSSize(width: width, height: 300))
      applet.view.layoutSubtreeIfNeeded()

      let last = table.rect(ofColumn: 2)
      XCTAssertEqual(last.maxX, clip.bounds.width, accuracy: 12, "at \(width) points")
    }

    // Narrower than the three columns at their least, the name column goes down to its least.
    for width in [473.0, 235.0] {
      applet.view.window?.setContentSize(NSSize(width: width, height: 300))
      applet.view.layoutSubtreeIfNeeded()
    }

    XCTAssertEqual(table.tableColumns[0].width, table.tableColumns[0].minWidth)

    // A restored pane is narrow from its first layout.
    let restored = pane(lister: lister(holding: [.file("only")]), width: 235)
    restored.start(origin: .restore)
    await restored.settle()
    restored.view.layoutSubtreeIfNeeded()

    let columns = restored.explorer.listing.tableView.tableColumns
    XCTAssertEqual(columns[0].width, columns[0].minWidth)
  }

  /// Catches a count that reads "1 items".
  func testTheStatusLineCountsOneItem() async {
    let applet = pane(lister: lister(holding: [.file("only")]))
    applet.start(origin: .user)
    await applet.settle()

    XCTAssertEqual(applet.explorer.status.stringValue, "1 item in spec")
  }

  /// Catches a time shown for an earlier day or a later one, a date shown for today, a tooltip that
  /// is not the full time, and a row that keeps its time after midnight passes.
  func testModifiedShowsATimeTodayAndADateOtherwise() async throws {
    clock.set("2026-12-23T12:00:00")

    let applet = pane(
      lister: lister(holding: [
        .file("a", modified: seconds("2026-12-22T23:59:59")),
        .file("b", modified: seconds("2026-12-23T00:00:00")),
        .file("c", modified: seconds("2026-12-25T09:00:00")),
      ]))
    applet.start(origin: .user)
    await applet.settle()

    let shown = { try (0..<3).map { try self.text(applet, column: 1, row: $0) } }

    XCTAssertEqual(try shown(), ["2026-12-22", "00:00:00", "2026-12-25"])
    XCTAssertEqual(try cell(applet, column: 1, row: 0).toolTip, "2026-12-22 23:59:59")
    XCTAssertEqual(try cell(applet, column: 1, row: 1).toolTip, "2026-12-23 00:00:00")

    clock.set("2026-12-24T00:00:01")
    try XCTUnwrap(clock.changed)()

    XCTAssertEqual(try shown(), ["2026-12-22", "2026-12-23", "2026-12-25"])
  }

  /// Catches a pane that hears none of the system's day, clock, or time zone notices, and one that
  /// goes on hearing them once let go.
  func testTheSystemsTimeNoticesReachThePane() {
    var heard = 0
    var observer: AnyObject? = TimeChangeObserver.system { heard += 1 }

    let names: [Notification.Name] = [
      .NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
    ]

    for name in names { NotificationCenter.default.post(name: name, object: nil) }

    XCTAssertEqual(heard, 3)

    withExtendedLifetime(observer) {}
    observer = nil
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)

    XCTAssertEqual(heard, 3)
  }

  /// Catches a listing macOS refuses showing as an empty folder.
  func testARefusedListingSaysTheFolderCouldNotBeRead() async {
    let applet = pane(lister: FolderLister(read: { _, _, _ in EPERM }))
    applet.start(origin: .user)
    await applet.settle()

    XCTAssertTrue(applet.explorer.listing.isHidden)
    XCTAssertTrue(applet.explorer.status.isHidden)
    XCTAssertFalse(applet.explorer.message.isHidden)
    XCTAssertEqual(
      applet.explorer.message.stringValue,
      "macOS has not allowed uniterm to read \u{201C}/synthetic/spec\u{201D}.")
    XCTAssertEqual(applet.userFileSource, UnreadableTabSource.path)
  }

  /// Catches rows left on screen from a read that failed part way, which would pass for the whole
  /// folder.
  func testAListingThatFailsAfterSomeEntriesShowsNone() async {
    let applet = pane(
      lister: FolderLister(read: { path, _, report in
        report(.opened(realPath: path))
        report(.entries([.file("early")]))
        return EIO
      }))
    applet.start(origin: .user)
    await applet.settle()

    XCTAssertEqual(applet.explorer.listing.tableView.numberOfRows, 0)
    XCTAssertTrue(applet.explorer.listing.isHidden)
    XCTAssertFalse(applet.explorer.message.isHidden)
    XCTAssertEqual(applet.userFileSource, UnreadableTabSource.path)
  }

  /// Catches a listing that blocks the main thread, a pane that shows nothing or an empty folder
  /// while it waits, and a Home button that does nothing for a listing that never returns.
  func testAListingThatNeverReturnsLeavesThePaneAnsweringAndHomeWorking() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let applet = pane(
      "/synthetic/share",
      lister: FolderLister(read: parked.read(parking: { $0 == "/synthetic/share" })))
    applet.start(origin: .user)

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    XCTAssertFalse(parked.readOnMainThread)
    XCTAssertFalse(applet.explorer.waitingView.isHidden)
    XCTAssertEqual(applet.explorer.waitingView.folder, "/synthetic/share")
    XCTAssertTrue(applet.explorer.listing.isHidden)
    XCTAssertTrue(applet.explorer.message.isHidden)
    XCTAssertEqual(applet.title, "share")

    applet.focus()
    XCTAssertTrue(applet.view.window?.firstResponder === applet.explorer.waitingView)

    applet.explorer.waitingView.pressStartInHome()
    await applet.settle()

    XCTAssertEqual(applet.currentDirectory, "/synthetic/home")
    XCTAssertTrue(applet.explorer.waitingView.isHidden)
    XCTAssertFalse(applet.explorer.listing.isHidden)
    XCTAssertTrue(applet.view.window?.firstResponder === applet.explorer.listing.tableView)
  }

  /// Catches a closed pane's listing that still waits for a slot and starts once one frees.
  func testAClosedPanesWaitingListingNeverStarts() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(read: parked.read(), maximumInFlight: 1)
    let panes = ["/synthetic/parked", "/synthetic/closed", "/synthetic/next"].map {
      pane($0, lister: lister)
    }

    panes[0].start(origin: .user)
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    panes[1].start(origin: .user)
    panes[1].close()
    panes[2].start(origin: .user)
    parked.releaseOne()

    let nextStarted = await parked.waitUntilParked()
    XCTAssertTrue(nextStarted)
    XCTAssertEqual(parked.calls, ["/synthetic/parked", "/synthetic/next"])

    parked.release()
    for pane in panes { await pane.settle() }
  }

  /// Catches a large folder shown only once it is all read, a table that does not scroll while it
  /// loads, and entries merged above the view or the picked row moving either.
  func testALargeFolderShowsAsItArrivesAndKeepsItsPlace() async throws {
    let released = DispatchSemaphore(value: 0)
    defer { released.signal() }

    let applet = pane(
      lister: FolderLister(read: { path, _, report in
        report(.opened(realPath: path))

        // The odd numbers come first, so every later entry merges between two that show.
        for half in [1, 0] {
          let numbers = stride(from: half, to: 50_000, by: 2)
          var batch: [FolderEntry] = []

          for number in numbers {
            batch.append(.file("file\(number)"))

            if batch.count == LookupProtocol.maxBatchEntries {
              report(.entries(batch))
              batch = []
            }
          }

          report(.entries(batch))

          if half == 1 { _ = released.wait(timeout: .now() + 30) }
        }

        return 0
      }))
    let table = applet.explorer.listing.tableView
    applet.start(origin: .user)

    await wait(for: applet) { table.numberOfRows == 25_000 }
    XCTAssertEqual(applet.explorer.status.stringValue, "25,000 items in spec so far")

    table.scrollRowToVisible(1_000)
    table.selectRowIndexes([995], byExtendingSelection: false)
    let top = table.rows(in: table.visibleRect).location
    XCTAssertGreaterThan(top, 900)
    let topName = try text(applet, column: 0, row: top)
    let pickedName = try text(applet, column: 0, row: 995)

    released.signal()
    await applet.settle()

    XCTAssertEqual(table.numberOfRows, 50_000)
    XCTAssertEqual(applet.explorer.status.stringValue, "50,000 items in spec")

    let newTop = table.rows(in: table.visibleRect).location
    XCTAssertEqual(try text(applet, column: 0, row: newTop), topName)
    XCTAssertGreaterThan(newTop, top)

    let picked = try XCTUnwrap(table.selectedRowIndexes.first)
    XCTAssertEqual(table.selectedRowIndexes.count, 1)
    XCTAssertEqual(try cell(applet, column: 0, row: picked).label.stringValue, pickedName)
  }

  /// Catches a focus that leaves the rows of one folder judged by the real path of another, since a
  /// link pointed elsewhere must change both together. Also catches old rows that pass for current
  /// while the new listing waits, a word about that before the listing is slow, and a host that is
  /// not told of the new real path.
  func testAFocusAfterALinkMovedListsAgainAndKeepsRowsAndPathTogether() async throws {
    let target = Mutex("/synthetic/one")
    let parked = ParkedRead()
    defer { parked.release() }

    let applet = pane(
      "/synthetic/link",
      lister: FolderLister(read: { _, _, report in
        let real = target.withLock { $0 }

        if real == "/synthetic/two" { parked.park() }

        report(.opened(realPath: real))
        report(.entries([.file((real as NSString).lastPathComponent)]))
        return 0
      }))
    let host = RecordingHost()
    applet.host = host
    applet.start(origin: .user)
    await applet.settle()

    target.withLock { $0 = "/synthetic/two" }
    applet.focus()

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    XCTAssertEqual(applet.userFileSource, "/synthetic/one")
    XCTAssertEqual(try text(applet, column: 0, row: 0), "one")
    XCTAssertEqual(applet.explorer.status.stringValue, "1 item in link")

    scheduler.advance(by: ExplorerTab.slowRefresh)
    XCTAssertFalse(applet.explorer.status.isHidden)
    XCTAssertEqual(applet.explorer.status.stringValue, "1 item in link, reading again")
    let changes = host.changes

    parked.release()
    await applet.settle()

    XCTAssertGreaterThan(host.changes, changes)
    XCTAssertEqual(applet.userFileSource, "/synthetic/two")
    XCTAssertEqual(try text(applet, column: 0, row: 0), "two")
    XCTAssertEqual(applet.explorer.status.stringValue, "1 item in link")
  }

  /// Catches rows and a real path that change apart when a folder stops being readable: the old pair
  /// stays while the listing waits, and a failure takes both away.
  func testAFolderThatNoLongerListsKeepsItsRowsAndPathUntilTheFailureArrives() async throws {
    let lists = Mutex(true)
    let parked = ParkedRead()
    defer { parked.release() }

    let applet = pane(
      lister: FolderLister(read: { path, _, report in
        guard lists.withLock({ $0 }) else {
          parked.park()
          return ENOENT
        }

        report(.opened(realPath: path))
        report(.entries([.file("early")]))
        return 0
      }))
    applet.start(origin: .user)
    await applet.settle()
    XCTAssertEqual(applet.userFileSource, "/synthetic/spec")

    lists.withLock { $0 = false }
    applet.focus()

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    scheduler.advance(by: ExplorerTab.slowRefresh)
    XCTAssertEqual(applet.userFileSource, "/synthetic/spec")
    XCTAssertEqual(try text(applet, column: 0, row: 0), "early")
    XCTAssertEqual(applet.explorer.status.stringValue, "1 item in spec, reading again")

    parked.release()
    await applet.settle()

    XCTAssertEqual(applet.userFileSource, UnreadableTabSource.path)
    XCTAssertTrue(applet.explorer.listing.isHidden)
    XCTAssertTrue(applet.explorer.status.isHidden)
    XCTAssertFalse(applet.explorer.message.isHidden)
  }

  /// Catches a failure message that looks final while the folder is read again.
  func testAFolderReadAgainAfterAFailureSaysSo() async {
    let reads = Mutex(0)
    let parked = ParkedRead()
    defer { parked.release() }

    let applet = pane(
      lister: FolderLister(read: { path, _, report in
        let number = reads.withLock {
          $0 += 1
          return $0
        }

        guard number > 1 else { return EPERM }

        parked.park()
        report(.opened(realPath: path))
        return 0
      }))
    applet.start(origin: .user)
    await applet.settle()

    applet.focus()

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    scheduler.advance(by: ExplorerTab.slowRefresh)
    XCTAssertFalse(applet.explorer.message.isHidden)
    XCTAssertFalse(applet.explorer.status.isHidden)
    XCTAssertEqual(applet.explorer.status.stringValue, "Reading spec again")

    parked.release()
    await applet.settle()

    XCTAssertTrue(applet.explorer.message.isHidden)
    XCTAssertEqual(applet.explorer.status.stringValue, "0 items in spec")
  }

  /// Catches a picked entry that a new listing drops because it moved to the folders, and a pick
  /// that spreads to a name that differs only in how its letters are composed.
  func testThePickStaysWithItsNameWhenTheFolderIsReadAgain() async throws {
    let target = Mutex("/synthetic/one")
    let composed = "\u{E9}"
    let decomposed = "e\u{301}"
    let applet = pane(
      lister: FolderLister(read: { _, _, report in
        let real = target.withLock { $0 }
        let changed: FolderEntry = real == "/synthetic/one" ? .file("b") : .folder("b")

        report(.opened(realPath: real))
        report(.entries([.file("a"), changed, .file(composed), .file(decomposed)]))
        return 0
      }))
    let table = applet.explorer.listing.tableView
    applet.start(origin: .user)
    await applet.settle()

    let names = { try table.selectedRowIndexes.map { try self.text(applet, column: 0, row: $0) } }
    let rows = try (0..<table.numberOfRows).filter {
      let name = try text(applet, column: 0, row: $0)

      return name == "b" || Array(name.utf8) == Array(composed.utf8)
    }
    table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)

    target.withLock { $0 = "/synthetic/two" }
    applet.focus()
    await applet.settle()

    XCTAssertEqual(try names().map { Array($0.utf8) }, [Array("b".utf8), Array(composed.utf8)])
  }

  /// Catches a focus that lists nothing, one that lists twice for one gain, and one that changes the
  /// spelling of the real path, which a read scope is checked against.
  func testAFocusListsAnUnchangedFolderAgainAndKeepsItsRealPath() async throws {
    let folder = try makeRealFolder()
    let refused = try makeRealFolder()
    XCTAssertEqual(chmod(refused, 0), 0)
    addTeardownBlock { _ = chmod(refused, 0o700) }

    // The data volume's own name for a folder, which a read scope never sees from the listing.
    for (named, source) in [
      ("/System/Volumes/Data" + folder, folder), (refused, UnreadableTabSource.path),
    ] {
      let reads = Mutex(0)
      let applet = pane(
        named,
        lister: FolderLister(
          looking: liveLookupPool(sent: { message in
            if case .list = message { reads.withLock { $0 += 1 } }
          })))
      applet.start(origin: .user)
      await applet.settle()
      XCTAssertEqual(applet.userFileSource, source, named)

      applet.focus()
      await applet.settle()

      XCTAssertEqual(reads.withLock { $0 }, 2, named)
      XCTAssertEqual(applet.userFileSource, source, named)
    }
  }

  /// Catches the Home button leaving the listing it replaced in line for a slot.
  func testGoingHomeWithdrawsAListingThatStillWaits() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(read: parked.read(), maximumInFlight: 1)
    let holding = pane("/synthetic/parked", lister: lister)
    let waiting = pane("/synthetic/waiting", lister: lister)

    holding.start(origin: .user)
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    waiting.start(origin: .user)
    waiting.explorer.waitingView.pressStartInHome()
    parked.releaseOne()

    let nextStarted = await parked.waitUntilParked()
    XCTAssertTrue(nextStarted)
    XCTAssertEqual(parked.calls, ["/synthetic/parked", "/synthetic/home"])

    parked.release()
    await holding.settle()
    await waiting.settle()
  }
}
