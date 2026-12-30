import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import SourceTestSupport
import StatusKit
import TableData
import XCTest

@testable import DataViewerApplet

/// Holds a scripted load at a chosen point until a test lets it go.
actor LoadGate {
  private var isOpen = false
  private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

  func wait() async {
    let id = UUID()

    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if isOpen || Task.isCancelled {
          continuation.resume()
        } else {
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { await self.drop(id) }
    }
  }

  func release() {
    isOpen = true

    for waiter in waiters.values { waiter.resume() }

    waiters = [:]
  }

  private func drop(_ id: UUID) {
    waiters.removeValue(forKey: id)?.resume()
  }
}

/// Stands in for the session's file reader. A file with no plan reads for real, and the script
/// counts each read. A planned file reads for real too, but its events reach the session when the
/// test says.
final class LoadScript: @unchecked Sendable {
  enum Ending {
    case completes
    case fails(TableLoadError)
    case stopsWithRows
    case stopsWithNoRows
  }

  private enum Plan {
    case streams(LoadGate, Ending)
    case holds(LoadGate)
  }

  private let lock = NSLock()
  private var plans: [String: Plan] = [:]
  private var counts: [String: Int] = [:]

  /// The file's first rows reach the session at once, and its ending waits for the gate.
  func streams(_ name: String, ending: Ending) -> LoadGate {
    let gate = LoadGate()

    lock.withLock { plans[name] = .streams(gate, ending) }

    return gate
  }

  /// The file's read waits for the gate, and then runs for real.
  func holds(_ name: String) -> LoadGate {
    let gate = LoadGate()

    lock.withLock { plans[name] = .holds(gate) }

    return gate
  }

  func reads(of name: String) -> Int {
    lock.withLock { counts[name, default: 0] }
  }

  private func begin(_ name: String) -> Plan? {
    lock.withLock {
      counts[name, default: 0] += 1

      return plans.removeValue(forKey: name)
    }
  }

  var loader: TableSession.Loader {
    { [self] read, emit in
      guard let url = read.url, let plan = begin(url.lastPathComponent) else {
        await TableLoader.load(read, emit: emit)
        return
      }

      switch plan {
      case .holds(let gate):
        await gate.wait()
        await TableLoader.load(read, emit: emit)

      case .streams(let gate, let ending):
        var rows: (snapshot: TableSnapshot, progress: LoadProgress)?

        TableLoader.loadBlocking(.file(url), lease: read.lease, pageTarget: read.pageTarget) {
          event in
          if case .finished(let snapshot, _, let progress) = event { rows = (snapshot, progress) }
        }

        guard let rows else { return }

        emit(.snapshot(rows.snapshot, rows.progress))

        await gate.wait()

        switch ending {
        case .completes: emit(.finished(rows.snapshot, .completed, rows.progress))
        case .fails(let error): emit(.finished(.empty, .failed(error), rows.progress))
        case .stopsWithRows: emit(.finished(rows.snapshot, .stoppedAtBudget, rows.progress))
        case .stopsWithNoRows: emit(.finished(.empty, .stoppedLowMemory, rows.progress))
        }
      }
    }
  }
}

/// A file a program sends loads beside the table on screen. The new table shows
/// at its first rows and streams the rest, and a failure puts the old table back. The loads are
/// scripted through the session's reader, so each test holds one at a chosen point. The waits poll
/// the applet's own state, as the applet tests do.
@MainActor
final class DataAsideLoadTests: XCTestCase {
  private struct Rig {
    let applet: DataViewerApplet
    let host: RecordingHost
    let script: LoadScript
    let budget: TableBudget
    let scratch: Scratch
    let old: URL
  }

  private let key = ColumnIdentity.named("key")

  private func csv(_ rows: Int) -> String {
    var text = "id,key\n"
    for index in 0..<rows { text += "\(index),\((index * 7919) % 10007)\n" }

    return text
  }

  private func rig(
    rows: Int = 3, policy: TableBudget.Policy = .stateGuard, floor: Int = 1 << 20
  ) async throws -> Rig {
    let scratch = try Scratch(self)
    let old = try scratch.write("a.csv", csv(rows))
    let script = LoadScript()
    let budget = TableBudget(limit: 1 << 30, floor: floor, policy: policy)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: budget, directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()

    applet.host = host
    applet.sessionLoader = script.loader

    try applet.replaceSource(with: old, startDirectory: scratch.url.path)

    let done = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(done)

    return Rig(
      applet: applet, host: host, script: script, budget: budget, scratch: scratch, old: old)
  }

  private func savedPath(_ applet: DataViewerApplet) throws -> String? {
    try DataViewerDescription.decode(applet.describe()).path
  }

  private func warnings(_ host: RecordingHost, mentioning text: String) -> [String] {
    host.sent.filter { $0.level == .warning && $0.text.contains(text) }.map(\.text)
  }

  private func choose(_ name: String, _ text: String, in rig: Rig) throws -> URL {
    try rig.scratch.write(name, text)
  }

  // MARK: Taking over and committing

  /// Catches a new table that waits for its whole load, one that closes the old session at its
  /// first rows, and a description that follows the table before the load ends. The new table
  /// shows at its first rows, and the title, the pane listing, the read scope, and the current
  /// directory follow it. The old session stays loaded in memory, and the description names the
  /// old file until the load completes. Then the old session closes and the description follows.
  func testTheNewTableShowsAtItsFirstRowsAndTheDescriptionFollowsOnlyAtTheEnd() async throws {
    let rig = try await rig()
    let folder = rig.scratch.url.appendingPathComponent("more", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let new = folder.appendingPathComponent("b.csv")
    try Data("x\n7\n8\n".utf8).write(to: new)
    let gate = rig.script.streams("b.csv", ending: .completes)
    let applet = rig.applet
    let oldSession = applet.session

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { applet.title == "b.csv" }
    XCTAssertTrue(shown)

    XCTAssertFalse(applet.session === oldSession)
    XCTAssertEqual(applet.session.phase, .loading)
    XCTAssertEqual(applet.session.snapshot.rowCount, 2)
    XCTAssertEqual(oldSession.phase, .loaded)
    XCTAssertEqual(oldSession.snapshot.rowCount, 3)
    XCTAssertEqual(applet.userFileSource, new.path)
    XCTAssertEqual(applet.currentDirectory, folder.path)
    XCTAssertEqual(applet.content.body, .table)
    XCTAssertEqual(try savedPath(applet), rig.old.path)
    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Opening") })

    await gate.release()
    _ = await swap.result

    XCTAssertTrue(applet.session.phase == .loaded)
    XCTAssertEqual(try savedPath(applet), new.path)
    XCTAssertEqual(oldSession.phase, .idle)
    XCTAssertEqual(oldSession.snapshot.rowCount, 0)
    XCTAssertTrue(rig.host.sent.filter { $0.level == .warning }.isEmpty, "\(rig.host.sent)")
  }

  /// Catches a pane that shows nothing of the new file until it has rows, or one that never says it
  /// is opening. The status bar names the file until the first rows take the screen, and the old
  /// table stays on screen meanwhile.
  func testTheOpeningSegmentNamesTheFileUntilItsFirstRows() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "x\n1\n", in: rig)
    let gate = rig.script.holds("b.csv")
    let applet = rig.applet

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let opening = await eventually {
      applet.segments.contains { $0.text == "Opening b.csv" }
    }
    XCTAssertTrue(opening, "\(applet.segments)")
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(applet.session.snapshot.rowCount, 3)

    await gate.release()
    _ = await swap.result

    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Opening") })
    XCTAssertEqual(applet.title, "b.csv")
  }

  /// Catches a stop that keeps its rows and still leaves the old file saved. A load that stops
  /// early with rows commits, and the description follows.
  func testAStopWithRowsCommitsTheNewTable() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "x\n1\n2\n", in: rig)
    let gate = rig.script.streams("b.csv", ending: .stopsWithRows)

    let swap = try rig.applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { rig.applet.title == "b.csv" }
    XCTAssertTrue(shown)

    await gate.release()
    _ = await swap.result

    XCTAssertEqual(rig.applet.session.phase, .stoppedAtBudget)
    XCTAssertEqual(try savedPath(rig.applet), new.path)
    XCTAssertTrue(
      rig.host.sent.filter { $0.level == .warning && $0.text.contains("could not") }.isEmpty)
  }

  // MARK: Failing

  /// Catches a late failure that leaves the pane with neither file, or one that re-reads the old
  /// file and loses its sort, filter, and scroll. After rows showed, the load fails. The old
  /// session is back as it was, nothing re-read the old file, the description names it with its
  /// sort and filter, and the status bar names the file that failed.
  func testALateFailureSwapsBackToTheOldTableWithItsSortFilterAndScroll() async throws {
    let rig = try await rig(rows: 300)
    let applet = rig.applet
    let oldSession = applet.session

    applet.view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
    applet.view.layoutSubtreeIfNeeded()
    oldSession.setSort(SortSpec(column: key, ascending: false))
    oldSession.setFilter("1")

    let ready = await eventually { oldSession.selection != .all(count: 300) }
    XCTAssertTrue(ready)

    let visible = oldSession.visibleCount
    let restingOrigin =
      applet.content.tableView.enclosingScrollView?.contentView.bounds.origin.y ?? 0
    let clip = try XCTUnwrap(applet.content.tableView.enclosingScrollView?.contentView)
    clip.scroll(to: NSPoint(x: 0, y: 330))
    applet.content.tableView.enclosingScrollView?.reflectScrolledClipView(clip)
    XCTAssertEqual(clip.bounds.origin.y, 330)

    let new = try choose("b.json", "[{\"a\":1},{\"a\":2}]", in: rig)
    let gate = rig.script.streams(
      "b.json", ending: .fails(.invalidJSON(path: new.path, reason: "it ends early", line: 0)))

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { applet.title == "b.json" }
    XCTAssertTrue(shown)
    XCTAssertEqual(clip.bounds.origin.y, restingOrigin)

    await gate.release()
    _ = await swap.result

    XCTAssertTrue(applet.session === oldSession)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(oldSession.phase, .loaded)
    XCTAssertEqual(
      oldSession.query, TableQuery(sort: SortSpec(column: key, ascending: false), filter: "1"))
    XCTAssertEqual(oldSession.visibleCount, visible)
    XCTAssertEqual(rig.script.reads(of: "a.csv"), 1)
    XCTAssertEqual(clip.bounds.origin.y, 330)
    XCTAssertEqual(applet.userFileSource, rig.old.path)

    let saved = try DataViewerDescription.decode(applet.describe())
    XCTAssertEqual(saved.path, rig.old.path)
    XCTAssertEqual(saved.sort, SortSpec(column: key, ascending: false))
    XCTAssertEqual(saved.filter, "1")
    XCTAssertEqual(warnings(rig.host, mentioning: "b.json").count, 1, "\(rig.host.sent)")
    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Loading") })
  }

  /// Catches a value popover of the new table that stays open over the old table after a swap
  /// back. The popover belongs to the table that showed it, so it closes when that table leaves.
  func testAPopoverOnTheNewTableClosesWhenTheTableLeaves() async throws {
    let rig = try await rig()
    let applet = rig.applet
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { window.close() }

    let new = try choose("b.csv", "id,note\n1,hello\n", in: rig)
    let gate = rig.script.streams("b.csv", ending: .fails(.unreadable(path: new.path, reason: "x")))

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { applet.title == "b.csv" }
    XCTAssertTrue(shown)

    let columns = await eventually { applet.content.tableView.numberOfColumns == 2 }
    XCTAssertTrue(columns)

    applet.content.openCell(row: 0, column: 1)
    XCTAssertNotNil(applet.valuePopover)

    await gate.release()
    _ = await swap.result

    XCTAssertNil(applet.valuePopover, "the new table's popover stayed over the old table")
  }

  /// Catches a stop under the state guard, which the app runs, that shows an empty new table, loses
  /// the old one, or goes on to load the abandoned file later. A file that pressure stops before any
  /// row never takes the screen. The old table stays and stays saved, and the status bar says the
  /// file could not open for lack of memory. The send is over, so the level returning to normal
  /// brings nothing in and the stopped table holds no budget.
  func testAStateGuardStopWithNoRowsKeepsTheOldTableAndAbandonsTheNewOne() async throws {
    let rig = try await rig(floor: 0)
    let held = rig.budget.used
    let new = try choose("b.csv", "x\n1\n2\n", in: rig)
    let gate = rig.script.holds("b.csv")
    let applet = rig.applet
    let oldSession = applet.session

    _ = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let waiting = await eventually { applet.aside != nil }
    XCTAssertTrue(waiting)

    rig.budget.setPressureLevel(.warning)
    await gate.release()

    let said = await eventually {
      rig.host.sent.contains {
        $0.level == .warning && $0.text.contains("memory is in short supply")
      }
    }
    XCTAssertTrue(said, "\(rig.host.sent.map(\.text))")
    XCTAssertTrue(applet.session === oldSession)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(try savedPath(applet), rig.old.path)

    rig.budget.setPressureLevel(.normal)

    let gone = await eventually { applet.aside == nil }
    XCTAssertTrue(gone)
    XCTAssertEqual(applet.title, "a.csv", "the abandoned file came back at normal")
    XCTAssertTrue(applet.session === oldSession)
    XCTAssertEqual(rig.budget.used, held, "the abandoned table still holds budget")
    XCTAssertEqual(try savedPath(applet), rig.old.path)
  }

  /// Catches a stop with no rows that shows an empty new table, or one that keeps the old file
  /// saved as the new one, under the event fallback. The fallback ends the load for good, with no
  /// resume, which the state guard's test above does not. The title never changes, the old table
  /// stays, and the status bar says why.
  func testAStopWithNoRowsNeverShowsTheNewTable() async throws {
    let rig = try await rig(policy: .eventFallback)
    let new = try choose("b.csv", "x\n1\n2\n", in: rig)
    let gate = rig.script.holds("b.csv")
    let applet = rig.applet
    let oldSession = applet.session
    let titleChanges = rig.host.tabChanges

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    // The aside shows before the new table's lease exists, since the lease is made only once the
    // source resolves off the main actor. A warning before the lease ends no load, so the warning
    // waits for the read, which starts after the lease is made.
    let reading = await eventually { rig.script.reads(of: "b.csv") == 1 }
    XCTAssertTrue(reading)

    rig.budget.setPressureLevel(.warning)
    await gate.release()
    _ = await swap.result

    XCTAssertTrue(applet.session === oldSession)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(rig.host.tabChanges, titleChanges, "the new table took the screen")
    XCTAssertEqual(try savedPath(applet), rig.old.path)
    XCTAssertEqual(warnings(rig.host, mentioning: "memory is in short supply").count, 1)
    XCTAssertEqual(warnings(rig.host, mentioning: "b.csv").count, 1, "\(rig.host.sent)")
  }

  /// Catches a new table that gives its lease back late. The load fails, the old session and
  /// nothing else holds budget, and the failed one holds none.
  func testAFailedNewTableGivesItsBudgetBack() async throws {
    let rig = try await rig()
    let held = rig.budget.used
    let new = try choose("b.csv", "x\n1\n2\n", in: rig)
    let gate = rig.script.streams("b.csv", ending: .fails(.unreadable(path: new.path, reason: "x")))

    let swap = try rig.applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { rig.applet.title == "b.csv" }
    XCTAssertTrue(shown)
    XCTAssertGreaterThan(rig.budget.used, held)

    await gate.release()
    _ = await swap.result

    XCTAssertEqual(rig.budget.used, held)
  }

  /// Catches a pane that closes while a new table streams and keeps its lease. Both sessions give
  /// their bytes back, and the load says nothing.
  func testClosingThePaneDuringAnAsideLoadReleasesWhatItHolds() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "x\n1\n2\n", in: rig)
    _ = rig.script.streams("b.csv", ending: .completes)

    let swap = try rig.applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { rig.applet.title == "b.csv" }
    XCTAssertTrue(shown)

    rig.applet.close()
    _ = await swap.result

    XCTAssertEqual(rig.budget.used, 0)
    XCTAssertTrue(rig.host.sent.filter { $0.level == .warning }.isEmpty, "\(rig.host.sent)")
  }

  // MARK: A second send

  /// Catches a second send that leaves the streaming table on screen, or one that swaps back to
  /// a table that never ended. The streaming table leaves at once, the last table whose load ended
  /// shows until the next one has rows, and the earlier send says nothing.
  func testASecondSendSwapsBackToTheLastTableThatEnded() async throws {
    let rig = try await rig()
    let first = try choose("b.csv", "x\n1\n2\n", in: rig)
    let second = try choose("c.csv", "y\n9\n", in: rig)
    _ = rig.script.streams("b.csv", ending: .completes)
    let gate = rig.script.holds("c.csv")
    let applet = rig.applet
    let oldSession = applet.session

    let earlier = try applet.replaceSource(
      withSent: first, startDirectory: first.deletingLastPathComponent().path)

    let shown = await eventually { applet.title == "b.csv" }
    XCTAssertTrue(shown)

    let later = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)
    _ = await earlier.result

    XCTAssertTrue(applet.session === oldSession)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertTrue(rig.host.sent.filter { $0.level == .warning }.isEmpty, "\(rig.host.sent)")

    await gate.release()
    _ = await later.result

    XCTAssertEqual(applet.title, "c.csv")
    XCTAssertEqual(try savedPath(applet), second.path)
  }

  /// Catches a swap back that drops the user's work on the new table without a word. After the user
  /// sorted or filtered the new table, a swap back posts a warning that names the file and says
  /// its rows were dropped. A swap back with no such work posts none.
  func testASwapBackAfterSortingTheNewTableWarnsThatItsRowsWereDropped() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "id,key\n1,5\n2,4\n", in: rig)
    let gate = rig.script.streams("b.csv", ending: .fails(.unreadable(path: new.path, reason: "x")))
    let applet = rig.applet

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { applet.title == "b.csv" }
    XCTAssertTrue(shown)

    applet.session.setFilter("2")
    await gate.release()
    _ = await swap.result

    let dropped = warnings(rig.host, mentioning: "were dropped")
    XCTAssertEqual(dropped.count, 1, "\(rig.host.sent)")
    XCTAssertTrue(dropped.first?.contains("b.csv") == true)
    XCTAssertTrue(dropped.first?.contains("a.csv") == true)
  }

  /// Catches a warning about dropped rows when the user did nothing to the new table.
  func testASwapBackWithoutSortingOrFilteringSaysNothingAboutDroppedRows() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "id,key\n1,5\n", in: rig)
    let gate = rig.script.streams("b.csv", ending: .fails(.unreadable(path: new.path, reason: "x")))

    let swap = try rig.applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let shown = await eventually { rig.applet.title == "b.csv" }
    XCTAssertTrue(shown)

    await gate.release()
    _ = await swap.result

    XCTAssertTrue(warnings(rig.host, mentioning: "were dropped").isEmpty)
  }

  // MARK: A restored pane

  private func restoredPane(_ script: LoadScript, in scratch: Scratch) throws -> (
    applet: DataViewerApplet, old: URL, host: RecordingHost
  ) {
    let old = try scratch.write("a.csv", csv(3))
    let description = DataViewerDescription(startDirectory: scratch.url.path, path: old.path)
    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(), sources: .testing())

    let host = RecordingHost()

    applet.host = host
    applet.sessionLoader = script.loader

    return (applet, old, host)
  }

  /// Catches a start that cancels a send that came first, and loads the restored file
  /// over it. A pane that has not started yet takes a send. When the start arrives while the
  /// send loads, the send wins, and the restored file is never read.
  func testAStartThatArrivesDuringASendLeavesTheSendInPlace() async throws {
    let scratch = try Scratch(self)
    let script = LoadScript()
    let (applet, _, host) = try restoredPane(script, in: scratch)
    let new = try scratch.write("b.csv", "x\n1\n")
    let gate = script.holds("b.csv")

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let waiting = await eventually { applet.aside != nil }
    XCTAssertTrue(waiting)

    applet.start(origin: .restore)

    await gate.release()
    _ = await swap.result

    XCTAssertEqual(applet.title, "b.csv")
    XCTAssertEqual(try savedPath(applet), new.path)
    XCTAssertEqual(script.reads(of: "a.csv"), 0)
    XCTAssertTrue(warnings(host, mentioning: "").isEmpty, "\(host.sent)")
  }

  /// Catches a start that is lost because a send was in flight. When the send fails, the pane
  /// still restores its old file, as a start with no send would have.
  func testAFailedSendStillLetsAPendingStartRestoreTheOldFile() async throws {
    let scratch = try Scratch(self)
    let script = LoadScript()
    let (applet, old, host) = try restoredPane(script, in: scratch)
    let new = try scratch.write("b.csv", "x\n1\n")
    let gate = script.streams("b.csv", ending: .fails(.unreadable(path: new.path, reason: "x")))

    let swap = try applet.replaceSource(
      withSent: new, startDirectory: new.deletingLastPathComponent().path)

    let waiting = await eventually { applet.aside != nil }
    XCTAssertTrue(waiting)

    applet.start(origin: .restore)

    await gate.release()
    _ = await swap.result

    let restored = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(restored)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(try savedPath(applet), old.path)
    XCTAssertEqual(script.reads(of: "a.csv"), 1)
    XCTAssertEqual(warnings(host, mentioning: "b.csv").count, 1, "\(host.sent)")
  }

  // MARK: A sent file

  /// Catches a send that replaces the pane at once, and a failed send that takes the old table and
  /// the saved path. A good CSV is sent, then a JSON file cut off near its end. The pane keeps the
  /// table, the description, and the first sent file, and the status bar warns once.
  func testASentFileCutOffNearItsEndKeepsTheOldTableAndTheFirstSentFile() async throws {
    let scratch = try Scratch(self)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()
    applet.host = host

    let good = try scratch.write("sent-a.csv", "amount\n3\n1\n2\n")
    let cut = try scratch.write(
      "sent-b.json", "[" + (0..<200).map { "{\"amount\":\($0)}" }.joined(separator: ",") + ",")

    try await applet.replaceSource(withSent: good, startDirectory: scratch.url.path).value

    XCTAssertEqual(applet.title, "sent-a.csv")
    XCTAssertEqual(applet.session.phase, .loaded)

    let failed = try applet.replaceSource(withSent: cut, startDirectory: scratch.url.path)

    do {
      try await failed.value
      XCTFail("a file cut off committed")
    } catch is CancellationError {
      XCTFail("a failure was reported as a cancel")
    } catch {}

    XCTAssertEqual(applet.title, "sent-a.csv")
    XCTAssertEqual(applet.session.phase, .loaded)
    XCTAssertEqual(applet.session.snapshot.rowCount, 3)
    XCTAssertEqual(try savedPath(applet), good.path)
    XCTAssertEqual(warnings(host, mentioning: "sent-b.json").count, 1, "\(host.sent)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: good.path))
  }

  /// Catches a send that supersedes the table the pane keeps, or a failed send that swaps back to
  /// the streaming table. A send while a new table streams supersedes that table only. The failed
  /// send swaps back to the last table whose load ended.
  func testASendWhileANewTableStreamsSupersedesTheStreamingTableOnly() async throws {
    let rig = try await rig()
    let first = try choose("b.csv", "x\n1\n2\n", in: rig)
    let sent = try choose("sent.json", "[1,", in: rig)
    _ = rig.script.streams("b.csv", ending: .completes)
    let applet = rig.applet
    let oldSession = applet.session

    let swap = try applet.replaceSource(
      withSent: first, startDirectory: first.deletingLastPathComponent().path)

    let shown = await eventually { applet.title == "b.csv" }
    XCTAssertTrue(shown)

    let load = try applet.replaceSource(withSent: sent, startDirectory: rig.scratch.url.path)

    XCTAssertTrue(applet.session === oldSession)

    do {
      try await load.value
      XCTFail("a bad file committed")
    } catch is CancellationError {
      XCTFail("a failure was reported as a cancel")
    } catch {}

    _ = await swap.result

    XCTAssertTrue(applet.session === oldSession)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(try savedPath(applet), rig.old.path)
    XCTAssertEqual(warnings(rig.host, mentioning: "sent.json").count, 1, "\(rig.host.sent)")
    XCTAssertTrue(warnings(rig.host, mentioning: "b.csv").isEmpty, "\(rig.host.sent)")
  }

  /// Catches a failed send that closes the table the pane was still loading. A pane in its first
  /// load has no table whose load ended. A send that fails swaps back to the table still loading,
  /// and that table finishes.
  func testAFailedSendBeforeAnyTableEndedSwapsBackToTheTableStillLoading() async throws {
    let scratch = try Scratch(self)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: .testing())
    let host = RecordingHost()
    let script = LoadScript()
    let gate = script.holds("a.csv")

    applet.host = host
    applet.sessionLoader = script.loader

    let first = try scratch.write("a.csv", "x\n1\n2\n")
    let sent = try scratch.write("sent.json", "[1,")

    try applet.replaceSource(with: first, startDirectory: scratch.url.path)

    let loading = applet.session

    // The first load starts only once its source resolves off the main actor. Until then the
    // session is idle, and a send that fails first would find no table loading.
    let started = await eventually { loading.phase == .loading }
    XCTAssertTrue(started, "the first table starts loading")

    let load = try applet.replaceSource(withSent: sent, startDirectory: scratch.url.path)

    do {
      try await load.value
      XCTFail("a bad file committed")
    } catch {}

    XCTAssertTrue(applet.session === loading)
    XCTAssertEqual(loading.phase, .loading)

    await gate.release()

    let done = await eventually { loading.phase == .loaded }
    XCTAssertTrue(done)
    XCTAssertEqual(applet.title, "a.csv")
    XCTAssertEqual(try savedPath(applet), first.path)
  }

  // MARK: One read

  /// Catches a sent file that is read before its load, since the check read it once already.
  /// Each sent file is read once, by the session that shows it.
  func testASentFileIsReadOnce() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "x\n1\n", in: rig)

    _ = await
      (try rig.applet.replaceSource(
        withSent: new, startDirectory: new.deletingLastPathComponent().path)).result

    XCTAssertEqual(rig.script.reads(of: "b.csv"), 1)
    XCTAssertEqual(rig.script.reads(of: "a.csv"), 1)
    XCTAssertEqual(rig.applet.title, "b.csv")
  }

  /// Catches a closed pane that still starts an aside load, which sets aside state, refreshes the
  /// pane, and holds a table. The load throws a cancellation and starts nothing.
  func testAClosedPaneStartsNoAsideLoad() async throws {
    let rig = try await rig()
    let new = try choose("b.csv", "x\n1\n2\n", in: rig)
    let applet = rig.applet

    applet.close()

    let load = applet.beginAsideLoad(of: new, startDirectory: new.deletingLastPathComponent().path)

    XCTAssertNil(applet.aside)
    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Loading") })

    do {
      try await load.value
      XCTFail("a closed pane's load committed")
    } catch is CancellationError {
    } catch {
      XCTFail("a closed pane's load failed instead of cancelling: \(error)")
    }

    XCTAssertEqual(rig.script.reads(of: "b.csv"), 0)
    XCTAssertTrue(rig.host.sent.filter { $0.level == .warning }.isEmpty, "\(rig.host.sent)")
  }
}
