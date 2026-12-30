import AppKit
import DirectoryTestSupport
import SourceTestSupport
import XCTest

@testable import DataViewerApplet
@testable import TableData

/// Which cell a double-click opens when the rows move between its two clicks.
///
/// A sort or a filter that lands between the clicks puts another row under the pointer. The value
/// that opens can be copied, and the popover names no row, so the table opens only the cell the
/// first click was on.
///
/// The tests call what the table calls for a press and for the double action. AppKit's own tracking
/// of a press did not run for a mouse event sent to a table in the test process, so they do not
/// prove that a real click reaches those calls. `DataViewerUITests` double-clicks a real cell.
@MainActor
final class DataViewerDoubleClickTests: XCTestCase {
  private var window: NSWindow!

  private let people = "name,age\nbob,2\nann,3\ncid,1\ndee,4\n"

  private func loaded() async throws -> DataViewerApplet {
    let file = try Scratch(self).write("a.csv", people)
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: .testing())

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    window.layoutIfNeeded()

    let hosted = window!
    addTeardownBlock { hosted.close() }

    try applet.replaceSource(with: file, startDirectory: file.deletingLastPathComponent().path)
    _ = await eventually { applet.session.phase == .loaded }

    applet.content.tableView.layoutSubtreeIfNeeded()

    return applet
  }

  /// What AppKit does with click number `count` on the cell at a place in the first column. The
  /// table hears of every press, and a second click also sends the double action.
  private func click(_ applet: DataViewerApplet, row: Int, count: Int) {
    applet.content.pressBegan(row: row, column: 0, clicks: count)

    if count == 2 { applet.content.openClicked(row: row, column: 0) }
  }

  private func firstName(_ applet: DataViewerApplet) -> String {
    applet.session.snapshot.text(row: applet.session.selection.row(at: 0), column: 0)
  }

  /// Catches a double-click that stops opening its cell at all. Both clicks are on `bob`, nothing
  /// moves, and `bob` opens.
  func testADoubleClickOpensTheCellBothClicksWereOn() async throws {
    let applet = try await loaded()

    click(applet, row: 0, count: 1)
    click(applet, row: 0, count: 2)

    XCTAssertEqual(applet.valuePopover?.textView.string, "bob")
  }

  /// Catches a sort between the two clicks that opens the row now under the pointer. The first
  /// click is on `bob`, the sort puts `ann` there, and the second click opens nothing.
  func testASortBetweenTheClicksOpensNothing() async throws {
    let applet = try await loaded()

    click(applet, row: 0, count: 1)

    applet.session.cycleSort(applet.session.snapshot.columns[0].identity)

    let sorted = await eventually { self.firstName(applet) == "ann" }

    XCTAssertTrue(sorted)

    click(applet, row: 0, count: 2)

    XCTAssertNil(applet.valuePopover)
  }

  /// Catches a filter between the two clicks that opens the row it moved up. The first click is on
  /// `bob`, the filter leaves `dee` alone at that place, and the second click opens nothing.
  func testAFilterBetweenTheClicksOpensNothing() async throws {
    let applet = try await loaded()

    click(applet, row: 0, count: 1)

    applet.session.setFilter("dee")

    let filtered = await eventually { applet.session.visibleCount == 1 }

    XCTAssertTrue(filtered)

    click(applet, row: 0, count: 2)

    XCTAssertNil(applet.valuePopover)
  }

  /// Catches a second click on another row that opens it. AppKit does not compare the two clicks of
  /// a double-click, so the table does.
  func testASecondClickOnAnotherRowOpensNothing() async throws {
    let applet = try await loaded()

    click(applet, row: 0, count: 1)
    click(applet, row: 1, count: 2)

    XCTAssertNil(applet.valuePopover)
  }

  /// Catches a row that a sort moved and the pointer followed being refused. The first click is on
  /// `bob` at the top, the sort moves `bob` to the second place, and a second click there opens
  /// `bob`.
  func testASecondClickOnTheSameRowAtItsNewPlaceOpensIt() async throws {
    let applet = try await loaded()

    click(applet, row: 0, count: 1)

    applet.session.cycleSort(applet.session.snapshot.columns[0].identity)

    let sorted = await eventually { self.firstName(applet) == "ann" }

    XCTAssertTrue(sorted)

    click(applet, row: 1, count: 2)

    XCTAssertEqual(applet.valuePopover?.textView.string, "bob")
  }
}
