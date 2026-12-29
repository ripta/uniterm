import AppKit
import AppletKit
import DirectoryTestSupport
import SourceAccess
import SourceTestSupport
import Synchronization
import TableData
import XCTest

@testable import DataViewerApplet

/// A switch that a lookup reads off the main actor.
private final class Flag: Sendable {
  private let up = Atomic(false)

  var isUp: Bool { up.load(ordering: .relaxed) }
  func raise() { up.store(true, ordering: .relaxed) }
}

/// The turns a data tab's reads take on its file's drive. A drive is filled by reads that do not
/// return, as one that stopped answering is.
@MainActor
final class DataDriveReadTests: XCTestCase {
  private let reads = DriveReads(volumes: { [] })
  private var scratch: Scratch!

  override func setUp() async throws {
    scratch = try Scratch(self)
  }

  override func tearDown() async throws {
    await settle("every place given back") { self.reads.held == 0 && self.reads.waiting == 0 }

    // A cancelled read leaves the line at once, and lets go of its file only as its task ends.
    await settle("every looked-at file let go") { self.reads.lookedFiles.held == 0 }
  }

  private func applet(_ lookups: SourceLookups = .testing()) -> DataViewerApplet {
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups, reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    return applet
  }

  private func device(of url: URL) throws -> UInt64 {
    try XCTUnwrap(FileIdentity.at(path: url.path), "the fixture could not be looked at").device
  }

  private func settle(
    _ what: String, file: StaticString = #filePath, line: UInt = #line,
    _ condition: @escaping @MainActor () -> Bool
  ) async {
    let met = await eventually(condition)

    XCTAssertTrue(met, what, file: file, line: line)
  }

  /// Catches a tab that waits and says nothing, a file added by its path that is read outside its
  /// drive's turns, and words that stay once it has its place.
  func testAWaitingTabSaysWhatItWaitsFor() async throws {
    let file = try scratch.write("a.csv", "n\n1\n")
    let applet = applet()
    let held = await HeldDrive(reads, device: try device(of: file))

    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    let tab = applet.selected
    tab.readWait.patience = {}

    await settle("the words of the wait") { tab.readWait.text != nil }
    XCTAssertEqual(reads.waiting, 1)
    XCTAssertTrue(tab.view?.readWait === tab.readWait)
    XCTAssertTrue(tab.readWait.isDescendant(of: applet.view))

    await held.release()

    await settle("the table") { tab.session.phase == .loaded }
    XCTAssertNil(tab.readWait.text)
  }

  /// Catches opening words that name no drive for a file that a link leads to another drive.
  func testTheOpeningWordsNameADriveThatTheLookupReachesLater() async throws {
    let reads = LateDriveName().reads()
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: .testing(), reads: reads))
    addTeardownBlock { @MainActor in applet.close() }
    let file = try scratch.write("a.csv", "n\n1\n")
    let held = await HeldDrive(reads, device: try device(of: file))

    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    let tab = applet.selected

    await settle("the drive in the words") {
      tab.view?.body
        == .loading("Opening a.csv on \u{201C}share\u{201D}\u{2026}", fraction: nil)
    }

    await held.release()
    await settle("the table") { tab.session.phase == .loaded && reads.held == 0 }
  }

  /// Catches a Try Again that drops the saved sort and filter, where the path answered and only the
  /// open of the file did not.
  func testTryAgainAfterAnUncheckedOpenKeepsTheSavedSortAndFilter() async throws {
    let file = try scratch.write("a.csv", "n\n1\n2\n")
    let description = DataViewerDescription(
      startDirectory: scratch.url.path, path: file.path,
      sort: SortSpec(column: .named("n"), ascending: false), filter: "2")
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open

    lookups.folders.open = { path, ask in
      if !ask.again {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      return await open(path, ask)
    }

    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups, reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    applet.start(origin: .user)
    await settle("Try Again offered") { applet.canTryAgain }

    applet.tryAgain()

    await settle("the table") { applet.session.phase == .loaded }
    XCTAssertEqual(applet.session.query.sort, description.sort)
    XCTAssertEqual(applet.session.query.filter, "2")
  }

  /// Catches a Try Again that brings back the filter the pane was restored with, after the user
  /// cleared it and sorted the rows another way.
  func testTryAgainKeepsTheViewTheUserHasNow() async throws {
    let file = try scratch.write("a.csv", "n\n1\n2\n")
    let description = DataViewerDescription(
      startDirectory: scratch.url.path, path: file.path, filter: "2")
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open

    lookups.folders.open = { path, ask in
      if !ask.again {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      return await open(path, ask)
    }

    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups, reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    applet.start(origin: .user)
    await settle("Try Again offered") { applet.canTryAgain }

    let sort = SortSpec(column: .named("n"), ascending: false)
    applet.session.setFilter("")
    applet.session.setSort(sort)

    applet.tryAgain()

    await settle("the table") { applet.session.phase == .loaded }
    XCTAssertEqual(applet.session.query.filter, "")
    XCTAssertEqual(applet.session.query.sort, sort)
  }

  /// Catches a Try Again after a sheet change that puts the first sheet's saved filter on the other
  /// sheet.
  func testTryAgainAfterASheetChangeStartsTheSheetWithNoFilter() async throws {
    let file = scratch.url.appendingPathComponent("book.xlsx")
    try makeWorkbook([("First", [["a"], ["1"]]), ("Second", [["b"], ["2"]])]).write(to: file)

    let description = DataViewerDescription(
      startDirectory: scratch.url.path, path: file.path, filter: "1")
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open
    let fails = Atomic(false)

    lookups.folders.open = { path, ask in
      if fails.load(ordering: .relaxed), !ask.again {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      return await open(path, ask)
    }

    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups, reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    applet.start(origin: .user)
    await settle("the first sheet") { applet.session.phase == .loaded }

    applet.session.setSort(SortSpec(column: .named("a"), ascending: true))
    fails.store(true, ordering: .relaxed)
    applet.selected.view?.onSheet?("Second")
    await settle("Try Again offered") { applet.canTryAgain }

    applet.tryAgain()

    await settle("the second sheet") { applet.session.phase == .loaded }
    XCTAssertEqual(applet.session.selectedSheet, "Second")
    XCTAssertEqual(applet.session.query.filter, "")
    XCTAssertNil(applet.session.query.sort)
  }

  /// An applet whose one tab holds a table that low memory stopped. Its resumed load cannot check
  /// the file, until `failing` is put down or the user asks again.
  private func resumeThatCannotBeChecked(
    floor: Int, holdingTryAgain gate: LookupGate? = nil,
    text: String = "id,key\n" + (0..<3_000).map { "\($0),\($0 % 7)\n" }.joined(),
    pageTarget: Int = 1_000
  )
    async throws -> (
      applet: DataViewerApplet, budget: TableBudget, failing: Flag, held: Int
    )
  {
    let file = try scratch.write("a.csv", text)
    let budget = TableBudget(limit: 1 << 30, floor: floor)
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open
    let failing = Flag()

    lookups.folders.open = { path, ask in
      if failing.isUp, !ask.again {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      if ask.again { await gate?.wait() }

      return await open(path, ask)
    }

    let applet = DataViewerApplet(
      startDirectory: nil, budget: budget, pageTarget: pageTarget,
      directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups, reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    budget.setPressureLevel(.warning)
    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    await settle("the stop") { applet.session.phase == .stoppedLowMemory }
    await settle("the first place back") { self.reads.held == 0 }

    let held = applet.session.snapshot.rowCount

    failing.raise()
    budget.setPressureLevel(.normal)
    await settle("the resumed load heard") {
      self.reads.held == 0 && applet.selected.primary.isUnanswered
        && !applet.session.isWaitingForMemory
    }

    return (applet, budget, failing, held)
  }

  /// Catches a resumed load that waits for ever on a file it could not check, saying that it waits
  /// for memory, with no way to ask again.
  func testAResumeThatCouldNotBeCheckedKeepsTheRowsAndOffersTryAgain() async throws {
    let stopped = try await resumeThatCannotBeChecked(floor: 3_000)
    let applet = stopped.applet

    XCTAssertGreaterThan(stopped.held, 0)
    XCTAssertEqual(applet.session.snapshot.rowCount, stopped.held)
    XCTAssertTrue(applet.canTryAgain)

    let view = try XCTUnwrap(applet.selected.view)
    XCTAssertEqual(
      view.noticeText,
      DataViewerApplet.uncheckedText(
        "The drive is not answering.", shown: stopped.held, of: "the file"))

    let sort = SortSpec(column: .named("id"), ascending: false)
    applet.session.setSort(sort)
    applet.session.setFilter("1")

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { @MainActor in window.close() }
    applet.view.layoutSubtreeIfNeeded()
    await settle("the sorted rows") { applet.session.selection.count < stopped.held }
    view.tableView.scrollRowToVisible(40)
    let top = view.tableView.rows(in: view.tableView.visibleRect).location
    XCTAssertGreaterThan(top, 0)

    var fewest = Int.max
    let watched = applet.session
    let changed = watched.onChange
    watched.onChange = {
      fewest = min(fewest, watched.snapshot.rowCount)
      changed?()
    }

    applet.tryAgain()

    await settle("the whole file") { applet.session.phase == .loaded }
    XCTAssertTrue(applet.session === watched)
    XCTAssertGreaterThanOrEqual(fewest, stopped.held, "the rows left the screen")
    XCTAssertEqual(applet.session.snapshot.rowCount, 3_000)
    XCTAssertEqual(applet.session.query.sort, sort)
    XCTAssertEqual(applet.session.query.filter, "1")
    XCTAssertFalse(applet.canTryAgain)
    XCTAssertNil(view.noticeText)
    XCTAssertEqual(view.tableView.rows(in: view.tableView.visibleRect).location, top)
  }

  /// Catches the same resume with one row kept, whose sentence must count it in the singular.
  func testAResumeThatCouldNotBeCheckedWithOneRowCountsInTheSingular() async throws {
    let stopped = try await resumeThatCannotBeChecked(
      floor: 8_000, text: "id\n1\n" + String(repeating: "x", count: 100_000) + "\n",
      pageTarget: 1)

    XCTAssertEqual(stopped.held, 1)
    XCTAssertEqual(
      try XCTUnwrap(stopped.applet.selected.view).noticeText,
      "Loading stopped because the file could not be checked. The drive is not answering. "
        + "Showing the first 1 row of the file. Sorting, filtering, and search cover only this row."
    )
  }

  /// Catches a Try Again that keeps the rows and says nothing while its lookup gets no answer. A
  /// workbook's table reads through the same session.
  func testATryAgainThatWaitsForItsLookupSaysWhichDrive() async throws {
    let gate = LookupGate()
    let stopped = try await resumeThatCannotBeChecked(floor: 3_000, holdingTryAgain: gate)
    let applet = stopped.applet

    reads.askLookups { _ in .named("share") }
    applet.selected.readWait.patience = {}
    applet.tryAgain()

    await settle("the words") {
      applet.selected.readWait.text == "Waiting for \u{201C}share\u{201D}."
    }
    XCTAssertEqual(applet.session.snapshot.rowCount, stopped.held)

    await gate.release()

    await settle("the whole file") { applet.session.phase == .loaded }
    XCTAssertNil(applet.selected.readWait.text)
  }

  /// Catches the same resume of a table with no rows yet, which must show the failure in their
  /// place.
  func testAResumeThatCouldNotBeCheckedWithNoRowsShowsTheFailure() async throws {
    let stopped = try await resumeThatCannotBeChecked(floor: 0)

    XCTAssertEqual(stopped.held, 0)
    XCTAssertTrue(stopped.applet.canTryAgain)
    guard case .failed(.unchecked) = stopped.applet.session.phase else {
      return XCTFail("\(stopped.applet.session.phase)")
    }

    stopped.applet.tryAgain()

    await settle("the table") { stopped.applet.session.phase == .loaded }
  }

  /// Catches a reread that could not be checked and leaves no way to ask again.
  func testASheetThatCouldNotBeCheckedOffersTryAgain() async throws {
    let file = scratch.url.appendingPathComponent("book.xlsx")
    try makeWorkbook([("First", [["a"], ["1"]]), ("Second", [["b"], ["2"]])]).write(to: file)

    var lookups = SourceLookups.testing()
    let open = lookups.folders.open
    let fails = Atomic(false)

    lookups.folders.open = { path, ask in
      if fails.load(ordering: .relaxed), !ask.again {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      return await open(path, ask)
    }

    let applet = applet(lookups)

    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    let tab = applet.selected
    await settle("the first sheet") { tab.session.phase == .loaded }

    fails.store(true, ordering: .relaxed)
    tab.view?.onSheet?("Second")

    await settle("Try Again offered") { applet.canTryAgain }

    applet.tryAgain()

    await settle("the second sheet") { tab.session.phase == .loaded }
    XCTAssertEqual(tab.session.selectedSheet, "Second")
    XCTAssertFalse(applet.canTryAgain)
  }
}
