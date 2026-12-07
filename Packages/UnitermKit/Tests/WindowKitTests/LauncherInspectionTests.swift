import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// What the launcher publishes for the Pane Inspector. The typed filter and command are not saved,
/// so the panel is the only place they show.
@MainActor
final class LauncherInspectionTests: XCTestCase {
  private func fields(_ applet: LauncherApplet) -> [String: AppletInspectionField.Value] {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections() {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a launcher that hides what was typed, which entry is selected, and where it opens.
  /// The filter, the selected kind, the command, the refusal, and the directory each show, and two
  /// reads of an unchanged launcher are equal.
  func testItPublishesTheFilterTheSelectionTheCommandAndWhereItOpens() {
    let launcher = LauncherApplet(directory: "/synthetic/here")
    let initial = fields(launcher)

    XCTAssertEqual(initial["filter"], .text(""))
    XCTAssertEqual(initial["selected"], .text("terminal"))
    XCTAssertEqual(initial["opens-in"], .text("/synthetic/here"))
    XCTAssertEqual(initial["refusal"], AppletInspectionField.Value.none)

    launcher.launcher.setFilter("run")
    launcher.launcher.open()

    let refused = fields(launcher)

    XCTAssertEqual(refused["filter"], .text("run"))
    XCTAssertEqual(refused["selected"], .text("program"))

    guard case .text(let reason)? = refused["refusal"] else {
      return XCTFail("opening a program with no command left no refusal")
    }

    XCTAssertFalse(reason.isEmpty)

    launcher.launcher.setCommand("tail -f log")

    let typed = fields(launcher)

    XCTAssertEqual(typed["command"], .text("tail -f log"))
    XCTAssertEqual(typed["refusal"], AppletInspectionField.Value.none)
    XCTAssertEqual(launcher.inspectionSections(), launcher.inspectionSections())
    XCTAssertEqual(launcher.inspectionSections(of: launcher.publishedTabs.selected), [])
    XCTAssertEqual(launcher.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
  }

  /// Catches a launcher with no directory that invents one.
  func testALauncherWithoutADirectoryHoldsNone() {
    XCTAssertEqual(
      fields(LauncherApplet(directory: nil))["opens-in"], AppletInspectionField.Value.none)
  }
}
