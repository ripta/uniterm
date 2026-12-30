import AppletKit
import TableData
import XCTest

@testable import DataViewerApplet

/// The saved payload. ADR-06 makes the applet own its version and refuse what it cannot read.
final class DataViewerDescriptionTests: XCTestCase {
  private let full = DataViewerDescription(
    startDirectory: "/data", path: "/data/a.csv", bookmark: Data([1, 2, 3]), sheet: "Q1",
    sort: SortSpec(column: .named("amount", occurrence: 1), ascending: false), filter: "x")

  /// Catches a payload that loses a field on the way to the layout file, or that stores rows. The
  /// round trip keeps every field, including the sheet from the first version.
  func testEveryFieldSurvivesARoundTripThroughTheLayoutJSON() throws {
    let description = try full.appletDescription()

    XCTAssertEqual(description.type, "data-viewer")
    XCTAssertEqual(description.version, 1)

    let data = try JSONEncoder().encode(description)
    let decoded = try JSONDecoder().decode(AppletDescription.self, from: data)

    XCTAssertEqual(try DataViewerDescription.decode(decoded), full)
  }

  /// Catches a payload with a hand-written shape drifting from the one in the layout files users
  /// already have. The keys are the stored contract.
  func testThePayloadKeysAreTheStoredContract() throws {
    let payload = try full.appletDescription().payload

    guard case .object(let fields) = payload else { return XCTFail("not an object") }

    XCTAssertEqual(
      Set(fields.keys), ["startDirectory", "path", "bookmark", "sheet", "sort", "filter"])

    guard case .object(let sort)? = fields["sort"], case .object(let column)? = sort["column"]
    else { return XCTFail("sort has no column") }

    XCTAssertEqual(sort["ascending"], .bool(false))
    XCTAssertEqual(column["segments"], .array([.string("amount")]))
    XCTAssertEqual(column["occurrence"], .number(1))
  }

  /// Catches an empty pane that forgets where it started.
  func testAnEmptyDescriptionStillHoldsTheStartDirectory() throws {
    let empty = try DataViewerDescription(startDirectory: "/work").appletDescription()

    XCTAssertEqual(try DataViewerDescription.decode(empty).startDirectory, "/work")
  }

  /// Catches a newer payload that is read as if it were this version, which would drop its fields
  /// on the next save, and a description of another type.
  func testANewerVersionAndAnotherTypeAreRefused() throws {
    let newer = AppletDescription(type: "data-viewer", version: 3, payload: .object([:]))

    XCTAssertThrowsError(try DataViewerPane(newer)) {
      XCTAssertEqual($0 as? AppletRestoreError, .newerVersion(found: 3, supported: 2))
    }

    let other = AppletDescription(type: "terminal", version: 1, payload: .object([:]))

    XCTAssertThrowsError(try DataViewerPane(other)) {
      XCTAssertEqual(
        $0 as? AppletRestoreError, .wrongType(expected: "data-viewer", found: "terminal"))
    }

    XCTAssertThrowsError(try DataViewerDescription.decode(other))
  }

  /// Catches a several-tab payload that the single-record decoder reads as a blank record, which
  /// would drop every tab on the next save.
  func testTheSingleRecordDecoderRefusesAPayloadOfSeveralTabs() throws {
    let several = AppletDescription(
      type: "data-viewer", version: 2,
      payload: .object(["tabs": .array([]), "selected": .number(0)]))

    XCTAssertThrowsError(try DataViewerDescription.decode(several)) {
      guard case .corrupt? = $0 as? AppletRestoreError else { return XCTFail("expected corrupt") }
    }
  }

  private func tree(_ path: String) throws -> JSONValue {
    try JSONValue(encoding: DataViewerDescription(startDirectory: "/data", path: path))
  }

  /// Catches a decoder that reads a version 1 payload as a list, or a version 2 payload as one
  /// record. Version 1 is the record itself and gives one tab. Version 2 is the tab list and the
  /// selection. The versions each form is written at are proved in `DataViewerTabsTests`.
  func testTheDecoderReadsOneTabFromVersionOneAndTheListFromVersionTwo() throws {
    let one = AppletDescription(type: "data-viewer", version: 1, payload: try tree("/data/a.csv"))
    let pane = try DataViewerPane(one)

    XCTAssertEqual(pane.tabs.count, 1)
    XCTAssertEqual(pane.tabs[0].record.path, "/data/a.csv")

    let several = AppletDescription(
      type: "data-viewer", version: 2,
      payload: .object([
        "tabs": .array([try tree("/data/a.csv"), try tree("/data/b.csv")]), "selected": .number(1),
      ]))
    let restored = try DataViewerPane(several)

    XCTAssertEqual(restored.tabs.map(\.record.path), ["/data/a.csv", "/data/b.csv"])
    XCTAssertEqual(restored.selected, 1)
  }

  /// Catches one unreadable entry that is skipped, which loses a file the user opened. The whole
  /// payload is refused, and so is an empty list or a selection past the end.
  func testOneUnreadableTabRefusesTheWholePayload() throws {
    let good = try tree("/data/a.csv")
    let bad = JSONValue.object(["path": .string("rel.csv")])

    for payload in [
      JSONValue.object(["tabs": .array([good, bad]), "selected": .number(0)]),
      .object(["tabs": .array([]), "selected": .number(0)]),
      .object(["tabs": .array([good]), "selected": .number(1)]),
      .object(["tabs": .array([good, good]), "selected": .number(-1)]),
      .object(["tabs": .array([good, good]), "selected": .string("0")]),
      .object(["selected": .number(0)]),
    ] {
      let description = AppletDescription(type: "data-viewer", version: 2, payload: payload)

      XCTAssertThrowsError(try DataViewerPane(description), "\(payload)") {
        guard case .corrupt? = $0 as? AppletRestoreError else {
          return XCTFail("expected corrupt for \(payload)")
        }
      }
    }
  }

  /// Catches a damaged payload that restores. A wrong shape and a relative path are both corrupt.
  func testADamagedPayloadIsCorrupt() {
    for payload in [
      JSONValue.string("x"), .object(["path": .number(3)]), .object(["path": .string("rel.csv")]),
      .object(["startDirectory": .string("rel")]),
    ] {
      let description = AppletDescription(type: "data-viewer", version: 1, payload: payload)

      XCTAssertThrowsError(try DataViewerDescription.decode(description)) {
        guard case .corrupt? = $0 as? AppletRestoreError else {
          return XCTFail("expected corrupt for \(payload)")
        }
      }
    }
  }

  /// Catches a test of the first character, which reads a name in `/` that starts with a combining
  /// mark as a relative path and refuses the pane.
  func testAMarkedNameInTheRootIsAnAbsolutePath() throws {
    for field in ["path", "startDirectory"] {
      var fields: [String: JSONValue] = [
        "startDirectory": .string("/data"), "style": .string("standard"),
      ]

      fields[field] = .string("/\u{301}x")

      let entry = JSONValue.object(fields)

      XCTAssertNoThrow(try DataViewerDescription.decode(entry: entry), field)
    }
  }
}
