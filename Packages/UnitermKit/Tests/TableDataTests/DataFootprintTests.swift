import BrowserTestSupport
import Darwin
import Foundation
import XCTest

@testable import TableData

/// Measures what a loaded file costs the process, against the bytes its lease was charged.
///
/// The budget counts what its pages report. The process holds more than that for the same rows, and
/// the ratio sets the share of physical memory that the budget's ceiling counts. The test runs only
/// when `UNITERM_DATA_FOOTPRINT` is set, so an ordinary package run skips it. `make data-footprint`
/// builds it optimized and runs it.
///
/// It prints, for each size in `UNITERM_DATA_FOOTPRINT_MIB`, the file's size, the rows read, the bytes
/// the lease was charged, the process footprint that the load added, and their ratio. It asserts
/// the row count and the end of the load, and nothing about the numbers.
final class DataFootprintTests: XCTestCase {
  private static let gate = "UNITERM_DATA_FOOTPRINT"

  private func sizes() -> [Int] {
    let text = ProcessInfo.processInfo.environment["UNITERM_DATA_FOOTPRINT_MIB"] ?? "8,32,128,512"

    return text.split(separator: ",").compactMap { Int($0) }
  }

  /// Writes a CSV of about `megabytes` MiB and returns its row count. Rows mix an id, a name, a
  /// decimal, a date, and a note, so the cells vary in width.
  private func writeFile(_ url: URL, megabytes: Int) throws -> Int {
    FileManager.default.createFile(atPath: url.path, contents: nil)

    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }

    try handle.write(contentsOf: Data("id,name,amount,day,note\n".utf8))

    let target = megabytes << 20
    var written = 0
    var row = 0

    while written < target {
      var chunk = ""

      for _ in 0..<20_000 {
        chunk += "\(row),user-\(row % 9973) name,\(row * 37 % 100_003).25,"
        chunk += "2026-01-\(row % 28 + 1),some free text note \(row % 101)\n"
        row += 1
      }

      let data = Data(chunk.utf8)

      try handle.write(contentsOf: data)
      written += data.count
    }

    return row
  }

  func testTheProcessFootprintOfALoadedFile() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[Self.gate] != nil, "set \(Self.gate) to measure")

    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-footprint-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let physical = ProcessInfo.processInfo.physicalMemory
    let pid = getpid()

    let build = "swift test -Xswiftc -O"

    print(
      "data_footprint machine physical_bytes=\(physical) os=\"\(ProcessInfo.processInfo.operatingSystemVersionString)\" build=\(build) cores=\(ProcessInfo.processInfo.activeProcessorCount)"
    )

    for megabytes in sizes() {
      let file = folder.appendingPathComponent("\(megabytes).csv")
      let rows = try writeFile(file, megabytes: megabytes)

      let budget = TableBudget(limit: 1 << 40, floor: 0, ceiling: nil)
      let lease = budget.makeLease()
      let log = EventLog()
      let before = try XCTUnwrap(Footprint.read(of: pid)).current

      TableLoader.loadBlocking(.file(file), lease: lease) { log.add($0) }

      let after = try XCTUnwrap(Footprint.read(of: pid)).current

      guard case .finished(let snapshot, let end, _)? = log.events.last else {
        return XCTFail("no end")
      }

      XCTAssertEqual(end, .completed)
      XCTAssertEqual(snapshot.rowCount, rows)

      let charged = budget.used
      let added = after > before ? Int(after - before) : 0
      let ratio = charged > 0 ? Double(added) / Double(charged) : 0

      print(
        String(
          format:
            "data_footprint file_mib=%d rows=%d charged_bytes=%d footprint_added_bytes=%d ratio=%.3f",
          megabytes, rows, charged, added, ratio))

      withExtendedLifetime(snapshot) {}
    }
  }
}
