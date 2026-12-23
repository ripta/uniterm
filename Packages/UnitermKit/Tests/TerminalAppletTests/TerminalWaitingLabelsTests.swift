import AppletKit
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

/// The words and identifiers the terminal gives the waiting view it shares with other applets.
@MainActor
final class TerminalWaitingLabelsTests: XCTestCase {
  /// Catches the terminal's button title or identifiers changing with the shared view. A user reads
  /// the title, and `DirectoryWaitUITests` finds the view by the identifiers.
  func testTheTerminalKeepsItsButtonTitleAndIdentifiers() {
    let applet = TerminalApplet(engine: FakeEngine(), directories: .testing())
    let view = applet.waitingView

    XCTAssertEqual(view.startButton.title, "Start in Home Folder")
    XCTAssertEqual(view.startButton.accessibilityIdentifier(), "terminal-waiting-home-button")
    XCTAssertEqual(view.accessibilityIdentifier(), "terminal-waiting-view")
    XCTAssertEqual(TerminalApplet.waitingLabels.folderIdentifier, "terminal-waiting-folder")
    XCTAssertEqual(TerminalApplet.waitingLabels.heading, "Waiting for this folder")
  }
}
