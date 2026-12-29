import AppKit
import DirectoryTestSupport
import SourceTestSupport
import XCTest

@testable import DataViewerApplet
@testable import TableData

/// The rows the user highlighted, through everything that redraws the table.
@MainActor
final class DataViewerHighlightTests: XCTestCase {
  private var window: NSWindow!

  private func table(
    _ text: String, pageTarget: Int? = nil
  ) async throws -> (applet: DataViewerApplet, table: NSTableView) {
    let file = try Scratch(self).write("a.csv", text)
    let applet = makeApplet(pageTarget: pageTarget)

    try applet.replaceSource(with: file, startDirectory: file.deletingLastPathComponent().path)
    _ = await eventually { applet.session.phase == .loaded }

    return (applet, applet.content.tableView)
  }

  private func makeApplet(pageTarget: Int? = nil) -> DataViewerApplet {
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), pageTarget: pageTarget ?? 1 << 20,
      directories: DirectoryResolver.testing(), sources: .testing())

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    window.layoutIfNeeded()

    let hosted = window!
    addTeardownBlock { hosted.close() }

    return applet
  }

  private let people = "name,age\nbob,2\nann,3\ncid,1\ndee,4\n"

  /// The names of the highlighted rows, in the order they show.
  private func highlighted(_ applet: DataViewerApplet) -> [String] {
    applet.content.tableView.selectedRowIndexes.map { place in
      applet.session.snapshot.text(row: applet.session.selection.row(at: place), column: 0)
    }
  }

  private func highlight(_ places: [Int], in table: NSTableView) {
    table.selectRowIndexes(IndexSet(places), byExtendingSelection: false)
  }

  private func sort(_ applet: DataViewerApplet, first: String) async {
    applet.session.cycleSort(applet.session.snapshot.columns[0].identity)

    let shown = await eventually {
      applet.session.snapshot.text(row: applet.session.selection.row(at: 0), column: 0) == first
    }
    XCTAssertTrue(shown)
  }

  private func filter(_ applet: DataViewerApplet, _ text: String, shows count: Int) async {
    applet.session.setFilter(text)

    let shown = await eventually { applet.session.visibleCount == count }
    XCTAssertTrue(shown)
  }

  /// Catches a sort that drops the highlight, or leaves it on the places instead of the rows.
  func testAHighlightFollowsItsRowsThroughASort() async throws {
    let (applet, table) = try await table(people)

    highlight([0, 2], in: table)

    await sort(applet, first: "ann")
    XCTAssertEqual(highlighted(applet), ["bob", "cid"])

    await sort(applet, first: "dee")
    XCTAssertEqual(highlighted(applet), ["cid", "bob"])

    await sort(applet, first: "bob")
    XCTAssertEqual(highlighted(applet), ["bob", "cid"])
  }

  /// Catches a filter that drops the highlight, one that leaves a hidden row selected, and one that
  /// forgets a row it hid.
  func testARowAFilterHidesIsHighlightedAgainWhenItShows() async throws {
    let (applet, table) = try await table(people)

    highlight([0, 2], in: table)

    await filter(applet, "bob", shows: 1)
    XCTAssertEqual(highlighted(applet), ["bob"])

    await filter(applet, "zzz", shows: 0)
    XCTAssertEqual(table.selectedRowIndexes, IndexSet())

    await filter(applet, "", shows: 4)
    XCTAssertEqual(highlighted(applet), ["bob", "cid"])
  }

  /// Catches hidden rows that come back after the user highlighted something else.
  func testAChangeToTheHighlightForgetsTheRowsAFilterHid() async throws {
    let (applet, table) = try await table(people)

    highlight([0, 2], in: table)
    await filter(applet, "d", shows: 2)
    XCTAssertEqual(highlighted(applet), ["cid"])

    highlight([1], in: table)
    await filter(applet, "", shows: 4)

    XCTAssertEqual(highlighted(applet), ["dee"])
  }

  /// Catches the same after a click on the one row that is already selected, which changes no
  /// selection. AppKit asks nothing of the delegate then. This test sends the mouse down itself,
  /// and a UI test proves that a real click arrives there.
  func testAClickOnTheOneShownRowForgetsTheRowsAFilterHid() async throws {
    let (applet, table) = try await table(people)

    highlight([0, 2], in: table)
    await filter(applet, "bob", shows: 1)

    try click(row: 0, of: table)
    XCTAssertEqual(table.selectedRowIndexes, IndexSet([0]))

    await filter(applet, "", shows: 4)
    XCTAssertEqual(highlighted(applet), ["bob"])
  }

  /// Catches the same after Select All over rows that are all selected already.
  func testSelectAllOverTheShownRowsForgetsTheRowsAFilterHid() async throws {
    let (applet, table) = try await table(people)

    highlight([0, 2], in: table)
    await filter(applet, "bob", shows: 1)

    table.selectAll(nil)
    await filter(applet, "", shows: 4)

    XCTAssertEqual(highlighted(applet), ["bob"])
  }

  private func click(row: Int, of table: NSTableView) throws {
    table.layoutSubtreeIfNeeded()

    let frame = table.frameOfCell(atColumn: 0, row: row)
    let point = table.convert(NSPoint(x: frame.minX + 4, y: frame.midY), to: nil)

    let events = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1))
    }

    // The table tracks the mouse until the button comes up, so the release waits in the queue.
    NSApp.postEvent(events[1], atStart: false)
    table.mouseDown(with: events[0])
  }

  /// Catches Select All that a sort drops or cuts short, and a long table's highlight that lands on
  /// other rows.
  func testSelectAllAndALongHighlightSurviveASort() async throws {
    var text = "id\n"
    for index in 0..<5_000 { text += "\(index)\n" }

    let (applet, table) = try await table(text)

    table.selectAll(nil)
    await sort(applet, first: "0")
    await sort(applet, first: "4999")
    XCTAssertEqual(table.selectedRowIndexes, IndexSet(integersIn: 0..<5_000))

    highlight(Array(0..<100), in: table)
    let chosen = Set(highlighted(applet))

    await filter(applet, "9", shows: 1_355)
    await filter(applet, "", shows: 5_000)

    XCTAssertEqual(Set(highlighted(applet)), chosen)
  }

  /// Catches the arrow keys going on from another row than the one the user was on.
  func testTheRowTheUserWasOnStaysTheSelectedRow() async throws {
    let (applet, table) = try await table(people)

    highlight([2], in: table)
    table.selectRowIndexes([0], byExtendingSelection: true)
    XCTAssertEqual(table.selectedRow, 0)

    await sort(applet, first: "ann")

    XCTAssertEqual(highlighted(applet), ["bob", "cid"])
    XCTAssertEqual(table.selectedRow, 1, "the arrows go on from bob")
  }

  /// Catches the same when the highlighted rows only trade places among themselves, so the places
  /// highlighted do not change.
  func testTheRowTheUserWasOnIsFollowedAmongHighlightedRowsThatTradePlaces() async throws {
    let (applet, table) = try await table("name\nann\nbob\ncid\ndee\n")

    highlight([0], in: table)
    table.selectRowIndexes([3], byExtendingSelection: true)
    await sort(applet, first: "ann")
    await sort(applet, first: "dee")

    XCTAssertEqual(highlighted(applet), ["dee", "ann"])
    XCTAssertEqual(table.selectedRow, 0, "the arrows go on from dee")

    highlight([1, 2, 3], in: table)
    table.selectRowIndexes([0], byExtendingSelection: true)
    await sort(applet, first: "ann")

    XCTAssertEqual(table.selectedRowIndexes, IndexSet(integersIn: 0..<4))
    XCTAssertEqual(table.selectedRow, 3, "the arrows go on from dee after Select All")
  }

  /// Catches a redraw that selects the rows again, which tells VoiceOver of a change the user did
  /// not make, and one that scrolls the table.
  func testARedrawThatMovesNothingChangesNoSelection() async throws {
    var text = "id\n"
    for index in 0..<200 { text += "\(index)\n" }

    let (applet, table) = try await table(text)

    highlight([50, 60], in: table)
    table.scrollRowToVisible(100)
    let top = table.visibleRect.origin

    let changes = expectation(
      forNotification: NSTableView.selectionDidChangeNotification, object: table)
    changes.isInverted = true

    // A theme change, and the refresh a session asks for when something beside its rows moves.
    applet.apply(.mocha)
    applet.session.onChange?()

    await fulfillment(of: [changes], timeout: 0)

    XCTAssertEqual(table.selectedRowIndexes, IndexSet([50, 60]))
    XCTAssertEqual(table.visibleRect.origin, top)
  }

  /// Catches a load that drops the highlight as it adds rows and as it ends.
  func testAHighlightStaysWhileALoadAddsRowsAndEnds() async throws {
    var text = "id\n"
    for index in 0..<2_000 { text += "\(index)\n" }

    let file = try Scratch(self).write("a.csv", text)
    let applet = makeApplet(pageTarget: 1_000)
    let gate = Gate()

    applet.session.loader = { read, emit in
      let events = EventBox()
      await TableLoader.load(read, emit: events.add)

      // The loader times its own snapshots, so the partial one is cut from the finished table.
      guard case .finished(let final, _, let progress)? = events.all.last else { return }

      let first = TableSnapshot(columns: final.columns, pages: Array(final.pages.prefix(1)))
      emit(.snapshot(first, progress))

      await gate.wait()
      if let last = events.all.last { emit(last) }
    }

    try applet.replaceSource(with: file, startDirectory: file.deletingLastPathComponent().path)
    _ = await eventually { applet.session.snapshot.rowCount > 0 }

    let early = applet.session.snapshot.rowCount
    XCTAssertLessThan(early, 2_000)

    let table = applet.content.tableView
    highlight([1, 2], in: table)

    gate.open()
    let loaded = await eventually { applet.session.phase == .loaded }

    XCTAssertTrue(loaded)
    XCTAssertEqual(table.numberOfRows, 2_000)
    XCTAssertEqual(highlighted(applet), ["1", "2"])
  }

  /// Catches a new read of the file that highlights whatever rows now have the old numbers.
  func testANewReadOfTheFileDropsTheHighlight() async throws {
    let (applet, table) = try await table(people)

    highlight([0, 2], in: table)
    await filter(applet, "bob", shows: 1)

    let file = try Scratch(self).write("b.csv", "name\nzed\nyan\nxia\n")
    try applet.replaceSource(with: file, startDirectory: file.deletingLastPathComponent().path)
    _ = await eventually { applet.session.phase == .loaded }

    XCTAssertEqual(applet.content.tableView.selectedRowIndexes, IndexSet())
  }

  /// Catches a table that a new file covered and uncovered coming back with no highlight, and the
  /// new file's table getting the covered one's.
  func testACoveredTableComesBackWithItsHighlight() async throws {
    let scratch = try Scratch(self)
    let first = TableSession(budget: makeBudget(), sources: .testing())
    let second = TableSession(budget: makeBudget(), sources: .testing())
    first.load(.file(try scratch.write("a.csv", people)))
    second.load(.file(try scratch.write("b.csv", people)))
    _ = await eventually { first.phase == .loaded && second.phase == .loaded }

    let view = DataViewerView(session: first)
    view.show(.table, filter: "", sort: nil)
    highlight([1, 3], in: view.tableView)

    let covered = view.use(second)
    view.show(.table, filter: "", sort: nil)
    XCTAssertEqual(view.tableView.selectedRowIndexes, IndexSet())

    _ = view.use(first, restoring: covered)
    view.show(.table, filter: "", sort: nil)
    XCTAssertEqual(view.tableView.selectedRowIndexes, IndexSet([1, 3]))
  }
}

/// Holds a load open until the test lets it go on.
private final class Gate: Sendable {
  private let stream = AsyncStream.makeStream(of: Void.self)

  func open() { stream.continuation.finish() }

  func wait() async { for await _ in stream.stream {} }
}

private final class EventBox: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [LoadEvent] = []

  @Sendable func add(_ event: LoadEvent) {
    lock.withLock { events.append(event) }
  }

  var all: [LoadEvent] { lock.withLock { events } }
}
