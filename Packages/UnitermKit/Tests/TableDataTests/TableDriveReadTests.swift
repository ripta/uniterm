import Darwin
import LookupWire
import SourceAccess
import SourceTestSupport
import Synchronization
import TableTestSupport
import XCTest

@testable import TableData

/// The turns that table loads take on a file's drive. A load is held inside its place by holding
/// the thread it reports from, as a drive that stopped answering holds it in a read.
@MainActor
final class TableDriveReadTests: XCTestCase {
  /// Holds the loads of the named files where they first report, until released.
  private final class Hold: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let state = Mutex<
      (arrived: [String], ends: [String: [LoadEnd]], read: [String: Int])
    >(([], [:], [:]))

    var arrived: [String] { state.withLock { $0.arrived } }
    func bytesRead(of name: String) -> Int? { state.withLock { $0.read[name] } }
    func ends(of name: String) -> [LoadEnd] { state.withLock { $0.ends[name] ?? [] } }

    func hold(_ name: String) {
      state.withLock { $0.arrived.append(name) }
      gate.wait()
      gate.signal()
    }

    /// The report of the body comes after the caller's own, and says how far the read got.
    func finished(_ name: String, _ end: LoadEnd, _ progress: LoadProgress) {
      state.withLock {
        $0.ends[name, default: []].append(end)
        $0.read[name] = progress.bytesRead
      }
    }

    func release() {
      gate.signal()
    }
  }

  private let reads = DriveReads(volumes: { [] })
  private var sessions: [TableSession] = []

  override func tearDown() async throws {
    for session in sessions { session.close() }

    sessions = []
    await settle("every place given back") { self.reads.held == 0 && self.reads.waiting == 0 }

    // A cancelled read leaves the line at once, and lets go of its file only as its task ends.
    await settle("every looked-at file let go") { self.reads.lookedFiles.held == 0 }
  }

  private func settle(
    _ what: String, file: StaticString = #filePath, line: UInt = #line,
    _ condition: @MainActor () -> Bool
  ) async {
    let deadline = ContinuousClock.now + .seconds(20)

    while !condition(), ContinuousClock.now < deadline { await Task.yield() }

    XCTAssertTrue(condition(), what, file: file, line: line)
  }

  private func makeBudget(floor: Int = 1 << 20) -> TableBudget {
    TableBudget(limit: 1 << 30, floor: floor)
  }

  private func session(
    _ budget: TableBudget, _ lookups: SourceLookups = .testing(), hold: Hold? = nil,
    holding: Set<String> = [], pageTarget: Int = TableLoader.defaultPageTarget
  ) -> TableSession {
    let session = TableSession(
      budget: budget, sources: SourceResolver(lookups: lookups, reads: reads),
      pageTarget: pageTarget)

    if let hold {
      session.loader = { read, emit in
        let name = read.url?.lastPathComponent ?? ""

        await TableLoader.load(read) { event in
          if case .read = event, holding.contains(name) { hold.hold(name) }
          if case .finished(_, let end, let progress) = event { hold.finished(name, end, progress) }

          emit(event)
        }
      }

      addTeardownBlock { hold.release() }
    }

    sessions.append(session)

    return session
  }

  private func device(of url: URL) throws -> UInt64 {
    try XCTUnwrap(FileIdentity.at(path: url.path), "the fixture could not be looked at").device
  }

  private func numbered(_ rows: Int, _ name: String, in scratch: Scratch) throws -> URL {
    var text = "id,key\n"
    for index in 0..<rows { text += "\(index),\(index % 7)\n" }

    return try scratch.write(name, text)
  }

  private func workbook(_ name: String, in scratch: Scratch) throws -> URL {
    let sheets = [
      SheetSpec("First", Workbook.row(1, #"<c r="A1"><v>1</v></c>"#)),
      SheetSpec("Second", Workbook.row(1, #"<c r="A1"><v>2</v></c>"#)),
    ]
    let url = scratch.url.appendingPathComponent(name)
    try Data(Workbook.bytes(sheets: sheets)).write(to: url)

    return url
  }

  /// Catches a load that no drive's limit counts, a closed tab that gives its place back while its
  /// read is still stuck, and memory that stays reserved.
  func testAClosedTabWithAStuckLoadKeepsItsPlaceUntilTheReadReturns() async throws {
    let scratch = try Scratch(self)
    let budget = makeBudget()
    let hold = Hold()
    let session = session(budget, hold: hold, holding: ["stuck.csv"])

    session.load(.file(try numbered(20, "stuck.csv", in: scratch)))
    await settle("the load in its read") { hold.arrived == ["stuck.csv"] }
    XCTAssertEqual(reads.held, 1)

    session.close()

    XCTAssertEqual(reads.held, 1)
    XCTAssertEqual(budget.used, 0)

    hold.release()

    await settle("the place back") { self.reads.held == 0 }
    XCTAssertEqual(budget.used, 0)
  }

  /// Catches a cancel that no reader hears from the thread its read runs on. Each format stops at
  /// its next chunk, and none reads the rest of its file. A compound file counts no bytes as it is
  /// walked, so the workbook loader's own tests show that its walk stops.
  func testACancelledLoadStopsAtItsNextChunkInEveryReader() async throws {
    let scratch = try Scratch(self)
    let rows = String(repeating: "1,2\n", count: 400_000)
    let objects = String(repeating: "{\"a\":1}\n", count: 200_000)
    let cells = (1...4_000).map { Workbook.row($0, #"<c r="A\($0)"><v>1</v></c>"#) }.joined()
    let book = scratch.url.appendingPathComponent("book.xlsx")
    try Data(Workbook.bytes(sheets: [SheetSpec("S", cells)])).write(to: book)
    let locked = scratch.url.appendingPathComponent("locked.xlsx")
    try Data(CompoundFixture.bytes(streams: ["Root Entry", "EncryptedPackage"])).write(to: locked)

    let files = [
      try scratch.write("big.csv", "a,b\n" + rows),
      try scratch.write("big.jsonl", objects),
      book, locked,
    ]

    for file in files {
      let name = file.lastPathComponent
      let hold = Hold()
      let session = session(makeBudget(), hold: hold, holding: [name])

      session.load(.file(file))
      await settle("\(name) in its read") { hold.arrived == [name] }

      session.close()
      hold.release()

      // The caller hears of the cancel at once, and the read reports again as it stops.
      await settle("\(name) ended") { hold.ends(of: name).count == 2 }
      XCTAssertEqual(hold.ends(of: name), [.cancelled, .cancelled], name)
      if file != locked {
        XCTAssertEqual(hold.bytesRead(of: name), 0, "\(name) was read past its cancel")
      }
    }
  }

  private struct WeakPage: Sendable {
    weak var page: RowPage?
  }

  /// Catches a load that is stuck on its drive and keeps every row it had parsed after its tab
  /// closed, which nothing counts by then.
  func testACancelledStuckLoadLetsGoOfTheRowsItParsed() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(400_000, "a.csv", in: scratch)
    let parsed = Mutex<[WeakPage]>([])
    let running = Hold()
    let stopping = Hold()
    let session = session(makeBudget(), pageTarget: 1_000)

    session.loader = { read, emit in
      await TableLoader.load(read) { event in
        switch event {
        case .snapshot(let snapshot, _) where running.arrived.isEmpty:
          parsed.withLock { $0 = snapshot.pages.dropLast().map { WeakPage(page: $0) } }
          running.hold("running")

        // The read's own report, which comes from its thread while that still has the load.
        case .finished(_, .cancelled, let progress) where progress.bytesRead > 0:
          stopping.hold("stopping")

        default:
          break
        }

        emit(event)
      }
    }

    addTeardownBlock {
      running.release()
      stopping.release()
    }

    session.load(.file(file))
    await settle("some rows parsed") { running.arrived == ["running"] }
    XCTAssertGreaterThan(parsed.withLock { $0.count }, 1)

    session.close()
    running.release()

    await settle("the read held again") { stopping.arrived == ["stopping"] }
    XCTAssertEqual(parsed.withLock { $0.filter { $0.page != nil }.count }, 0)

    stopping.release()
  }

  /// A source as an open hands it over, with the file already open.
  private func handed(_ url: URL) throws -> SourceFile {
    let identity = try XCTUnwrap(FileIdentity.at(path: url.path))
    let descriptor = Darwin.open(url.path, O_RDONLY)
    XCTAssertGreaterThanOrEqual(descriptor, 0)

    return SourceFile(
      url,
      checked: CheckedFile(
        file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity))
  }

  private func replace(_ url: URL, with text: String) throws {
    try Data(text.utf8).write(to: url, options: .atomic)
  }

  /// Catches a path that is looked at before the load waits for its place, which misses a file
  /// replaced during the wait.
  func testAFileReplacedWhileItsLoadWaitsIsNoticed() async throws {
    let scratch = try Scratch(self)
    let url = try numbered(5, "a.csv", in: scratch)
    let source = try handed(url)
    let held = await HeldDrive(reads, device: try device(of: url))
    let session = session(makeBudget())

    session.load(.opened(source, url))
    await settle("the load in line") { self.reads.waiting == 1 }

    try replace(url, with: "id,key\n9,9\n")
    await held.release()

    await settle("the table, with the notice") {
      session.phase == .loaded && session.replacement == .showingAsOpened
    }
    XCTAssertEqual(session.snapshot.rowCount, 5)
  }

  /// Catches a load that waits for the look at its path, and an answer after the load ended that
  /// is dropped.
  func testALookThatAnswersAfterTheLoadEndedIsStillReported() async throws {
    let scratch = try Scratch(self)
    let url = try numbered(5, "a.csv", in: scratch)
    let source = try handed(url)
    let gate = LookupGate()
    let session = session(
      makeBudget(), SourceLookups.testing().holdingLooks(of: url.path, at: gate))
    addTeardownBlock { await gate.release() }

    try replace(url, with: "id,key\n9,9\n")
    session.load(.opened(source, url))

    await settle("the table, with the look unanswered") { session.phase == .loaded }
    await settle("the place back") { self.reads.held == 0 }
    XCTAssertNil(session.replacement)

    await gate.release()

    await settle("the notice") { session.replacement == .showingAsOpened }
  }

  /// Catches an answer about a file that lands on a table that has since read another, or closed.
  func testALateLookChangesNothingAfterANewerReadOrAClose() async throws {
    let scratch = try Scratch(self)
    let first = try numbered(5, "a.csv", in: scratch)
    let second = try numbered(3, "b.csv", in: scratch)

    for isClosed in [false, true] {
      let source = try handed(first)
      let gate = LookupGate()
      var lookups = SourceLookups.testing()
      let look = lookups.look
      let answered = Atomic(false)

      // The look answers when the test says, whether or not it was withdrawn meanwhile.
      lookups.look = { path, ask in
        await Task.detached { await gate.wait() }.value
        let found = await look(path, ask)
        answered.store(true, ordering: .relaxed)

        return found
      }

      let session = session(makeBudget(), lookups)

      try replace(first, with: "id,key\n9,9\n")
      session.load(.opened(source, first))
      await settle("the first table") { session.phase == .loaded }

      if isClosed {
        session.close()
      } else {
        session.load(.file(second))
        await settle("the second table") { session.phase == .loaded }
      }

      await gate.release()
      await settle("the look answered") { answered.load(ordering: .relaxed) }
      for _ in 0..<200 { await Task.yield() }

      XCTAssertNil(session.replacement, isClosed ? "closed" : "read again")
    }
  }

  /// Catches a table that waits in one line for every drive, one that takes a drive's last place,
  /// and a selected table that waits behind a hidden one.
  func testThreeLoadsOfADriveRunAndTheNextTakesItsTurnSelectedFirst() async throws {
    let scratch = try Scratch(self)
    let budget = makeBudget()
    let holds = (0..<3).map { _ in Hold() }
    let names = ["a.csv", "b.csv", "c.csv"]

    for (name, hold) in zip(names, holds) {
      let session = session(budget, hold: hold, holding: [name])
      session.load(.file(try numbered(5, name, in: scratch)))
      await settle("\(name) in its read") { hold.arrived == [name] }
    }

    let started = Hold()
    let hidden = session(budget, hold: started, holding: ["hidden.csv", "shown.csv"])
    let shown = session(budget, hold: started, holding: ["hidden.csv", "shown.csv"])
    let small = try numbered(5, "hidden.csv", in: scratch)

    hidden.load(.file(small))
    await settle("the fourth in line") { self.reads.waiting == 1 }

    shown.isSelected = true
    shown.load(.file(try numbered(5, "shown.csv", in: scratch)))
    await settle("the fifth in line") { self.reads.waiting == 2 }

    XCTAssertEqual(reads.held, 3)
    XCTAssertEqual(started.arrived, [])

    // The place a table never takes is there for a file somebody opens as something else.
    let identity = FileIdentity(device: try device(of: small), inode: 1)
    let viewed = try await reads.run(onDriveOf: identity, as: .view) { _ in true }
    XCTAssertTrue(viewed)

    holds[0].release()

    await settle("the selected table first") { started.arrived == ["shown.csv"] }
    XCTAssertEqual(reads.waiting, 1)

    started.release()
    await settle("both loaded") { shown.phase == .loaded && hidden.phase == .loaded }

    holds[1].release()
    holds[2].release()
  }

  /// Catches a waiting load that outlives its tab, in the line or in memory.
  func testAClosedTableLeavesTheLine() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(5, "a.csv", in: scratch)
    let held = await HeldDrive(reads, device: try device(of: file))
    let session = session(makeBudget())

    session.load(.file(file))
    await settle("the load in line") { self.reads.waiting == 1 }

    session.close()

    await settle("the line empty") { self.reads.waiting == 0 }
    await held.release()
  }

  /// Catches a value held in memory that waits for a drive.
  func testAnEmbeddedTableTakesNoPlace() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(5, "a.csv", in: scratch)
    let held = await HeldDrive(reads, device: try device(of: file))
    let session = session(makeBudget())

    session.load(.embeddedJSON(name: "cell", bytes: Array("[1,2]".utf8)))

    await settle("the table") { session.phase == .loaded }
    XCTAssertEqual(reads.waiting, 0)
    XCTAssertEqual(reads.held, DriveReads.placesPerDrive)

    await held.release()
  }

  /// Catches a later read that opens by the path. The helper here opens another file than the one
  /// at the path, and every read must show what the helper opened.
  func testASheetChangeAndARestartTakeTurnsAndReadWhatTheHelperOpens() async throws {
    let scratch = try Scratch(self)
    let asked = scratch.url.appendingPathComponent("book.xlsx")
    try Data("not what the helper opens".utf8).write(to: asked)
    let served = try workbook("served.xlsx", in: scratch)
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open

    lookups.folders.open = { path, ask in
      await open(path == asked.path ? served.path : path, ask)
    }

    let session = session(makeBudget(), lookups)

    session.load(.file(asked))
    await settle("the first sheet") { session.phase == .loaded }
    XCTAssertEqual(session.sheets, ["First", "Second"])

    // A load shows its table a moment before it gives its place back.
    await settle("the first place back") { self.reads.held == 0 }

    let held = await HeldDrive(reads, device: try device(of: served))
    session.selectSheet("Second")

    await settle("the sheet in line") { self.reads.waiting == 1 }
    XCTAssertEqual(session.phase, .loading)

    await held.release()
    await settle("the second sheet") { session.phase == .loaded }
    XCTAssertEqual(session.snapshot.text(row: 0, column: 0), "2")
  }

  private func stoppedByPressure(
    _ session: TableSession, _ budget: TableBudget, _ file: URL
  ) async {
    budget.setPressureLevel(.warning)
    session.load(.file(file))
    await settle("the stop") { session.phase == .stoppedLowMemory }
  }

  /// Catches loads stopped for memory that all come back at once, one that resumes outside its
  /// drive's turns, and an ordinary load held back by one that waits to resume.
  func testLoadsStoppedForMemoryResumeOneAtATimeOnEachDrive() async throws {
    let scratch = try Scratch(self)
    let budget = makeBudget(floor: 3_000)
    let hold = Hold()
    let first = session(budget, pageTarget: 1_000)
    let second = session(budget, pageTarget: 1_000)

    await stoppedByPressure(first, budget, try numbered(3_000, "a.csv", in: scratch))
    await stoppedByPressure(second, budget, try numbered(3_000, "b.csv", in: scratch))

    for session in [first, second] {
      let loader = session.loader

      session.loader = { read, emit in
        await loader(read) { event in
          if case .read = event, read.kind == .resumedTableLoad { hold.hold("resumed") }

          emit(event)
        }
      }
    }

    addTeardownBlock { hold.release() }

    let held = first.snapshot.rowCount
    budget.setPressureLevel(.normal)

    await settle("one resumed, one in line") {
      hold.arrived.count == 1 && self.reads.waiting == 1
    }
    XCTAssertEqual(reads.held, 1)
    XCTAssertEqual(first.snapshot.rowCount, held, "the rows on screen left during the reload")

    let plain = session(budget)
    plain.load(.file(try numbered(5, "c.csv", in: scratch)))
    await settle("an ordinary load beside them") { plain.phase == .loaded }

    hold.release()
    await settle("both resumed") { first.phase == .loaded && second.phase == .loaded }
    XCTAssertEqual(budget.used > 0, true)
  }

  /// Catches a resumed load that drops the rows on screen because its file could not be checked,
  /// one that goes on waiting for memory, and a second refusal that leaves no way to ask again.
  func testAResumeThatCouldNotBeCheckedKeepsTheRows() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(3_000, "a.csv", in: scratch)
    let budget = makeBudget(floor: 3_000)
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open
    let fails = Atomic(false)
    let asked = Atomic(0)

    lookups.folders.open = { path, ask in
      asked.add(1, ordering: .relaxed)

      if fails.load(ordering: .relaxed) {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      return await open(path, ask)
    }

    let session = session(budget, lookups, pageTarget: 1_000)
    let unchecked = TableSession.StopReason.unchecked("The drive is not answering.")

    await stoppedByPressure(session, budget, file)

    let held = session.snapshot.rowCount

    fails.store(true, ordering: .relaxed)
    budget.setPressureLevel(.normal)

    await settle("the failure heard") { session.stopReason == unchecked }
    XCTAssertEqual(session.phase, .stoppedLowMemory)
    XCTAssertEqual(session.snapshot.rowCount, held)
    XCTAssertFalse(session.isWaitingForMemory)
    XCTAssertNotNil(session.uncheckedReason)

    // A return to normal asks nothing, and a Try Again that fails too offers another.
    let before = asked.load(ordering: .relaxed)
    budget.setPressureLevel(.warning)
    budget.setPressureLevel(.normal)
    session.tryAgain()
    XCTAssertNil(session.uncheckedReason, "a read is running")

    await settle("the second failure heard") { session.uncheckedReason != nil }
    XCTAssertEqual(asked.load(ordering: .relaxed), before + 1)
    XCTAssertEqual(session.snapshot.rowCount, held)

    fails.store(false, ordering: .relaxed)
    session.tryAgain()

    await settle("the whole file") { session.phase == .loaded }
    XCTAssertEqual(session.snapshot.rowCount, 3_000)
    XCTAssertNil(session.stopReason)
  }

  /// Catches a Try Again that low memory stops again and that then neither keeps the rows nor
  /// waits for memory to recover.
  func testATryAgainStoppedForMemoryKeepsTheRowsAndWaitsAgain() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(3_000, "a.csv", in: scratch)
    let budget = makeBudget(floor: 3_000)
    var lookups = SourceLookups.testing()
    let open = lookups.folders.open
    let fails = Atomic(false)

    lookups.folders.open = { path, ask in
      if fails.load(ordering: .relaxed) {
        return .failure(.unchecked(path: path, reason: "The drive is not answering."))
      }

      return await open(path, ask)
    }

    let session = session(budget, lookups, pageTarget: 1_000)

    await stoppedByPressure(session, budget, file)

    let held = session.snapshot.rowCount

    fails.store(true, ordering: .relaxed)
    budget.setPressureLevel(.normal)
    await settle("the failure heard") { session.uncheckedReason != nil }

    fails.store(false, ordering: .relaxed)
    budget.setPressureLevel(.warning)
    session.tryAgain()

    await settle("stopped again") { session.stopReason == .pressure }
    XCTAssertTrue(session.isWaitingForMemory)
    XCTAssertEqual(session.phase, .stoppedLowMemory)
    XCTAssertEqual(session.snapshot.rowCount, held)

    budget.setPressureLevel(.normal)

    await settle("the whole file") { session.phase == .loaded }
    XCTAssertEqual(session.snapshot.rowCount, 3_000)
  }

  /// Catches rows that a replaced read had sent and nobody took, which the read holds on to for as
  /// long as it is stuck.
  func testAReplacedReadThatIsStuckKeepsNothingItHadSent() async throws {
    let session = session(makeBudget())
    let sent = Mutex<[WeakPage]>([])
    var stuck: CheckedContinuation<Void, Never>?
    var isStuck = false

    session.loader = { _, emit in
      for _ in 0..<3 {
        var builder = RowPageBuilder()
        builder.append(row: Array("1".utf8), ends: [1])
        let page = builder.sealed()

        sent.withLock { $0.append(WeakPage(page: page)) }
        emit(
          .snapshot(
            TableSnapshot(columns: TableColumn.columns(header: ["n"], count: 1), pages: [page]),
            LoadProgress()))
      }

      // Closed before the session has taken any of it.
      session.close()

      await withCheckedContinuation { continuation in
        stuck = continuation
        isStuck = true
      }

      emit(.finished(.empty, .cancelled, LoadProgress()))
    }

    session.load(.embeddedJSON(name: "cell", bytes: Array("[1]".utf8)))
    await settle("the read stuck") { isStuck }

    await settle("its rows let go") {
      sent.withLock { $0.allSatisfy { $0.page == nil } }
    }
    XCTAssertEqual(sent.withLock { $0.count }, 3)

    stuck?.resume()
  }

  /// Catches an open that was refused and is read by its path all the same.
  func testARefusedSourceSaysWhyAndIsNotReadByItsPath() async throws {
    let scratch = try Scratch(self)
    let file = try numbered(5, "a.csv", in: scratch)
    let session = session(makeBudget())
    let why = SourceAccessError.permissionDenied(path: file.path)

    session.load(.opened(SourceFile(file, without: why), file))

    await settle("the refusal") { session.phase == .failed(TableLoadError(why)) }
  }
}
