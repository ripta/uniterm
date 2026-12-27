import AppletKit
import DirectoryTestSupport
import SourceTestSupport
import TableData
import XCTest

@testable import DataViewerApplet

/// What the data viewer publishes for the Pane Inspector, at pane level.
@MainActor
final class DataViewerInspectionTests: XCTestCase {
  private func fields(_ applet: DataViewerApplet) -> [String: AppletInspectionField.Value] {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections() {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a pane that publishes no file, sheet, sort, or filter. A restored pane, read before it
  /// starts, shows what its record holds, the sort as a record, and the origins that tell why a
  /// notice would post. The read starts no load.
  func testItPublishesTheFileTheSheetTheSortAndTheFilter() throws {
    let description = DataViewerDescription(
      path: "/synthetic/sales.csv", sheet: "Q3",
      sort: SortSpec(column: .named("amount"), ascending: false), filter: "east")

    let applet = try DataViewerApplet(
      restoring: description.appletDescription(), budget: makeBudget(),
      directories: DirectoryResolver.testing(), sources: .testing())

    let shown = fields(applet)

    XCTAssertEqual(shown["path"], .text("/synthetic/sales.csv"))
    XCTAssertEqual(shown["record-path"], .text("/synthetic/sales.csv"))
    XCTAssertEqual(shown["sheet"], .text("Q3"))
    XCTAssertEqual(shown["filter"], .text("east"))
    XCTAssertEqual(shown["load-origin"], .text("user"))
    XCTAssertEqual(shown["sort-origin"], .text("user"))

    guard case .json(.object(let sort))? = shown["sort"] else {
      return XCTFail("the sort is not a record: \(String(describing: shown["sort"]))")
    }

    XCTAssertEqual(sort["ascending"], .bool(false))

    XCTAssertEqual(applet.inspectionSections(), applet.inspectionSections())
    XCTAssertEqual(applet.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
  }

  /// Catches a pane with nothing open that invents a file.
  func testAnEmptyPaneHoldsNone() {
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: .testing())
    let shown = fields(applet)

    XCTAssertEqual(shown["path"], AppletInspectionField.Value.none)
    XCTAssertEqual(shown["sort"], AppletInspectionField.Value.none)
    XCTAssertEqual(shown["filter"], AppletInspectionField.Value.none)
  }

  /// Catches a refusal that sends a program to a command the data viewer does not have. The data
  /// viewer has no open, so the message names send.
  func testAProgramsTabOpenIsRefusedAndNamesSend() {
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: .testing())

    XCTAssertTrue(applet.programTabOpenRefusal.contains("no open command"))
    XCTAssertTrue(applet.programTabOpenRefusal.contains("Use send"))
  }
}
