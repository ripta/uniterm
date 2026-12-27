import Darwin
import Foundation
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest

@testable import TableData

final class CheckedTableTests: XCTestCase {
  /// Catches a table read that goes by the passed descriptor's position, which another holder of
  /// the same open file may have moved.
  @MainActor
  func testACheckedFileIsReadFromItsStartWhereverItsPositionIs() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-rows-\(UUID().uuidString).csv")
    try Data("n\nchecked\n".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let descriptor = Darwin.open(url.path, O_RDONLY)
    lseek(descriptor, 0, SEEK_END)

    let checked = CheckedFile(
      file: LookupFile(descriptor: descriptor, device: 1),
      identity: FileIdentity(device: 1, inode: 1))
    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())
    addTeardownBlock { @MainActor in session.close() }

    session.load(.opened(SourceFile(url, checked: checked), url))
    try await loaded(session, "the handed file")

    XCTAssertEqual(session.snapshot.rowCount, 1)
  }

  @MainActor
  private func loaded(_ session: TableSession, _ what: String) async throws {
    let deadline = ContinuousClock.now + .seconds(20)

    while session.phase != .loaded, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(session.phase, .loaded, what)
  }

  /// Catches a second look that runs inside a drive's place, where one that never answers keeps
  /// that place from every other table.
  @MainActor
  func testAStuckSecondLookHoldsNoPlaceOfItsDrive() async throws {
    let scratch = try Scratch(self)
    let budget = TableBudget(limit: 1 << 30, floor: 1 << 20)
    let reads = DriveReads()
    let sources = SourceResolver(lookups: .testing(), reads: reads)
    let stuck = TableSession(budget: budget, sources: sources)
    let healthy = TableSession(budget: budget, sources: sources)
    let url = try scratch.write("stuck.csv", "n\n1\n")

    stuck.load(
      .opened(
        SourceFile(url) { _ in
          try await Task.sleep(for: .seconds(3600))
          return nil
        }, url))
    addTeardownBlock { @MainActor in stuck.close() }

    healthy.load(.file(try scratch.write("healthy.csv", "n\n1\n")))

    try await loaded(healthy, "the healthy table loads")
    XCTAssertEqual(reads.held, 0)
    XCTAssertEqual(reads.waiting, 0)
  }

  /// Catches a sheet switch that forgets which file was read, or that it replaced another, so the
  /// table stops saying that what it shows is not what it was asked to open.
  @MainActor
  func testASheetSwitchKeepsWhatItSaysAboutAReplacedFile() async throws {
    let sheets = [
      SheetSpec("First", Workbook.row(1, #"<c r="A1"><v>1</v></c>"#)),
      SheetSpec("Second", Workbook.row(1, #"<c r="A1"><v>2</v></c>"#)),
    ]
    let scratch = try Scratch(self)
    let url = scratch.url.appendingPathComponent("book.xlsx")
    try Data(Workbook.bytes(sheets: sheets)).write(to: url)

    let session = TableSession(
      budget: TableBudget(limit: 1 << 30, floor: 1 << 20), sources: .testing())
    session.load(.file(url))
    try await loaded(session, "the first sheet")

    try Data(Workbook.bytes(sheets: sheets)).write(to: url, options: .atomic)
    session.selectSheet("Second")
    try await loaded(session, "the second sheet")

    XCTAssertEqual(session.replacement, .showingNew)

    session.selectSheet("First")
    try await loaded(session, "the first sheet again")

    XCTAssertEqual(session.replacement, .showingNew)
  }
}
