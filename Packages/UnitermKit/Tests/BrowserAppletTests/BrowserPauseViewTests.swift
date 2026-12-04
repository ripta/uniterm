import AppKit
import BrowserInspector
import Theme
import XCTest

@testable import BrowserApplet

/// The card over a paused page and the card for a debugger that could not confirm a resume. The
/// package cannot start a UI session, so these tests prove the card's modes, its buttons, and what
/// each press reports. The UI tests show how it looks.
@MainActor
final class BrowserPauseViewTests: XCTestCase {
  private func pause(function: String = "tick", url: String = "https://example.test/app.js")
    -> DebugPause
  {
    DebugPause(
      episode: 1, reason: "Breakpoint", breakpoint: 1,
      frames: [DebugFrame(index: 0, function: function, url: url, line: 2, column: 4)],
      framesCut: 0, oversized: false)
  }

  /// Catches a card that hides its buttons or omits the line that says a controller paused the page.
  func testAPausedCardOffersResumeAndStopAndNamesTheFrame() {
    let view = BrowserPauseView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    var presses: [String] = []

    view.onResume = { presses.append("resume") }
    view.onStop = { presses.append("stop") }
    view.onReload = { presses.append("reload") }

    XCTAssertTrue(view.isHidden)

    view.show(pause())

    XCTAssertFalse(view.isHidden)
    XCTAssertEqual(view.mode, .paused(pause()))
    XCTAssertFalse(view.resumeButton.isHidden)
    XCTAssertFalse(view.stopButton.isHidden)
    XCTAssertTrue(view.reloadButton.isHidden)
    XCTAssertEqual(view.controllerLabel.stringValue, BrowserPauseView.controllerNote)
    XCTAssertTrue(view.summaryLabel.stringValue.contains("tick"))
    XCTAssertTrue(view.summaryLabel.stringValue.contains("line 3"))

    view.resumeButton.performClick(nil)
    view.stopButton.performClick(nil)

    XCTAssertEqual(presses, ["resume", "stop"])
    XCTAssertEqual(view.resumeButton.accessibilityIdentifier(), "browser-paused-resume")
    XCTAssertEqual(view.stopButton.accessibilityIdentifier(), "browser-paused-stop")
    XCTAssertEqual(view.controllerLabel.accessibilityIdentifier(), "browser-paused-controller")
    XCTAssertEqual(view.accessibilityIdentifier(), "browser-paused")

    view.hide()

    XCTAssertTrue(view.isHidden)
    XCTAssertEqual(view.mode, .hidden)
  }

  /// Catches a stopped card that offers Resume, which resumes nothing, or none that offers Reload.
  func testAStoppedCardOffersOnlyAnExplicitReload() {
    let view = BrowserPauseView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    var presses: [String] = []

    view.onReload = { presses.append("reload") }
    view.showStopped()

    XCTAssertEqual(view.mode, .stopped)
    XCTAssertEqual(view.titleLabel.stringValue, BrowserPauseView.stoppedTitle)
    XCTAssertTrue(view.resumeButton.isHidden)
    XCTAssertTrue(view.stopButton.isHidden)
    XCTAssertFalse(view.reloadButton.isHidden)

    view.reloadButton.performClick(nil)

    XCTAssertEqual(presses, ["reload"])
  }

  /// A function name or an address a page chose is cut before the pane shows it.
  func testALongPageChosenNameIsCut() {
    let long = String(repeating: "a", count: 5000)
    let text = BrowserPauseView.summary(of: pause(function: long, url: long))

    XCTAssertLessThan(text.count, 1500)
  }
}
