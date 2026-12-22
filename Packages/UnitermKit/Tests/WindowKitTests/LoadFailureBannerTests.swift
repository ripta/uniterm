import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

private struct NoUsableSize: LocalizedError {
  var errorDescription: String? { "This PNG image has no usable size." }
}

/// The banner a pane raises when a file the user chose does not load. Each test drives a fixture
/// applet through the same swap a viewer uses, and reads what the window shows for the pane.
@MainActor
final class LoadFailureBannerTests: XCTestCase {
  private let bad = URL(fileURLWithPath: "/tmp/broken.png")
  private let good = URL(fileURLWithPath: "/tmp/other.png")

  private func rig() throws -> (WindowFixture, FakeApplet, NodeID) {
    let fixture = try WindowFixture()
    let applet = try XCTUnwrap(fixture.log.made.first)
    applet.shownName = "good.png"

    return (fixture, applet, fixture.controller.focusedPane)
  }

  private func fail(_ applet: FakeApplet) {
    applet.beginsAside = { _, _ in Task { throw NoUsableSize() } }
  }

  /// Catches a failed chosen load that reaches only the status bar. The pane must carry the failed
  /// file, the reason the status line gives, and the file it kept.
  func testAFailedChosenLoadRaisesTheBannerWithTheKeptFile() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value

    let notice = try XCTUnwrap(fixture.controller.loadFailure(of: pane))
    XCTAssertEqual(
      notice.cause,
      .failed(fileName: "broken.png", reason: "This PNG image has no usable size."))
    XCTAssertEqual(notice.keptName, "good.png")
    XCTAssertEqual(
      notice.text,
      "\u{201C}broken.png\u{201D} could not be opened: This PNG image has no usable size.")
    XCTAssertEqual(notice.keptLine, "Still showing good.png.")

    let warning = try XCTUnwrap(fixture.controller.statusCenter.history.last)
    XCTAssertEqual(warning.text, notice.text, "the status line stays as the record")
  }

  /// Catches a banner that claims a kept file the pane never had.
  func testAnEmptyPaneShowsNoKeptLine() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    applet.shownName = nil
    fail(applet)
    await applet.replaceSource(withDropped: bad).value

    let notice = try XCTUnwrap(fixture.controller.loadFailure(of: pane))
    XCTAssertNil(notice.keptLine)
  }

  /// Catches a banner for a file the user did not ask for. A program's send warns on the status
  /// bar alone.
  func testAFailedProgramSendRaisesNoBanner() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)

    let load = try applet.replaceSource(withSent: bad, startDirectory: "/tmp")
    _ = try? await load.value

    XCTAssertNil(fixture.controller.loadFailure(of: pane))
    XCTAssertTrue(
      try XCTUnwrap(fixture.controller.statusCenter.history.last).text.contains("broken.png"))
  }

  /// Catches a banner that outlives the failure it reports, for a user's load and a program's.
  func testALaterSuccessClearsTheBanner() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value
    XCTAssertNotNil(fixture.controller.loadFailure(of: pane))

    applet.beginsAside = nil
    await applet.replaceSource(withDropped: good).value
    XCTAssertNil(fixture.controller.loadFailure(of: pane), "a user's success clears it")

    fail(applet)
    await applet.replaceSource(withDropped: bad).value
    XCTAssertNotNil(fixture.controller.loadFailure(of: pane))

    applet.beginsAside = nil
    let load = try applet.replaceSource(withSent: good, startDirectory: "/tmp")
    try await load.value
    XCTAssertNil(fixture.controller.loadFailure(of: pane), "a program's success clears it")
  }

  /// Catches a refused drop that reaches only the status bar, which a tester missed. The banner
  /// carries the refusal's own sentence and the kept file, and the next file that loads clears it.
  /// It cannot prove a viewer raises it, which each viewer's drop test does.
  func testARefusedDropRaisesTheBannerInItsOwnWords() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    applet.raiseRefusedDropBanner("Drop one file at a time. The map shows one file in a pane.")

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    XCTAssertFalse(view.loadFailureStrip.isHidden)
    XCTAssertEqual(
      view.loadFailureLabel.stringValue,
      "Drop one file at a time. The map shows one file in a pane.")
    XCTAssertEqual(view.loadFailureKept.stringValue, "Still showing good.png.")
    XCTAssertEqual(view.loadFailureStrip.accessibilityLabel(), "Drop refused")

    await applet.replaceSource(withDropped: good).value

    XCTAssertNil(fixture.controller.loadFailure(of: pane))
    XCTAssertTrue(view.loadFailureStrip.isHidden)
  }

  /// Catches a dismissed page dialog that the pane never tells the user of, a banner that names
  /// another tab or reads as a file that did not open, a Choose Another that offers a file for a
  /// dialog, and one that VoiceOver is not asked to read as it appears. The announcement goes out on
  /// the app, which VoiceOver reaches from any Space, and not on the strip, whose window may sit on
  /// another Space while a page fills the screen. What VoiceOver does with it is left to a person.
  func testADismissedDialogRaisesANamedBannerThatIsAnnounced() throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    var announced: [(Any, String)] = []

    view.postAnnouncement = { announced.append(($0, $1)) }

    fixture.controller.applet(
      applet, in: pane, loadFailure: LoadFailureNotice(dismissingDialogIn: "Opener"))

    let text =
      "uniterm dismissed the dialog in the tab \u{201C}Opener\u{201D}. A page in fullscreen shares that "
      + "tab's process and cannot answer while the dialog waits."

    XCTAssertFalse(view.loadFailureStrip.isHidden)
    XCTAssertEqual(view.loadFailureStrip.accessibilityLabel(), "Dialog dismissed")
    XCTAssertEqual(view.loadFailureStrip.accessibilityValue() as? String, text)
    XCTAssertEqual(view.loadFailureLabel.stringValue, text)
    XCTAssertTrue(view.loadFailureKept.isHidden)
    XCTAssertTrue(view.loadFailureChoose.isHidden, "a dismissed dialog offers another file")
    XCTAssertEqual(announced.count, 1)
    XCTAssertTrue(
      (announced.first?.0 as AnyObject?) === NSApp, "the announcement went out on \(announced)")
    XCTAssertEqual(announced.first?.1, text)

    applet.raiseRefusedDropBanner("Drop one file at a time.")

    XCTAssertFalse(view.loadFailureChoose.isHidden, "a refused drop lost Choose Another")

    fixture.controller.applet(
      applet, in: pane, loadFailure: LoadFailureNotice(rebuilding: "Opener"))

    XCTAssertEqual(view.loadFailureStrip.accessibilityLabel(), "Tab rebuilt")
    XCTAssertTrue(view.loadFailureChoose.isHidden, "a rebuilt tab offers another file")
  }

  /// Catches a banner with no way off the pane, or a dismiss that stays up.
  func testDismissClearsTheBanner() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    XCTAssertFalse(view.loadFailureStrip.isHidden)
    XCTAssertEqual(view.loadFailureDismiss.accessibilityLabel(), "Dismiss")

    view.loadFailureDismiss.performClick(nil)

    XCTAssertNil(fixture.controller.loadFailure(of: pane))
    XCTAssertTrue(view.loadFailureStrip.isHidden)
  }

  /// Catches a Choose Another that opens no chooser, or one for another pane.
  func testChooseAnotherOpensThePanesOwnChooser() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    view.loadFailureChoose.performClick(nil)

    for _ in 0..<50 where applet.pickerRequests.isEmpty { await Task.yield() }

    XCTAssertEqual(applet.pickerRequests.count, 1)
  }

  /// Catches two banners on one pane, or a second failure that leaves the first one's text.
  func testASecondFailureReplacesTheFirst() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value
    await applet.replaceSource(withDropped: URL(fileURLWithPath: "/tmp/worse.png")).value

    let notice = try XCTUnwrap(fixture.controller.loadFailure(of: pane))
    XCTAssertEqual(
      notice.cause,
      .failed(fileName: "worse.png", reason: "This PNG image has no usable size."))

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    let banners = view.subviews.filter { $0 === view.loadFailureStrip }
    XCTAssertEqual(banners.count, 1)
  }

  /// Catches a banner that covers the applet. The applet's frame must start below the strip.
  func testTheBannerPushesTheContentDown() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    let withBanner = applet.view.frame

    XCTAssertGreaterThanOrEqual(withBanner.minY, view.loadFailureStrip.frame.maxY)

    view.loadFailureDismiss.performClick(nil)

    XCTAssertEqual(
      applet.view.frame.height - withBanner.height, PaneFrameView.loadFailureHeight,
      accuracy: 20, "the content gets the strip's height back")
  }

  /// Catches the two lines drawn in the wrong order. The failure line reads above the kept line, in
  /// the strip's own coordinates, whichever way the strip's y axis runs.
  func testTheFailureLineSitsAboveTheKeptLine() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    fail(applet)
    await applet.replaceSource(withDropped: bad).value

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    let strip = view.loadFailureStrip
    let failureTop =
      strip.isFlipped ? -view.loadFailureLabel.frame.minY : view.loadFailureLabel.frame.maxY
    let keptTop =
      strip.isFlipped ? -view.loadFailureKept.frame.minY : view.loadFailureKept.frame.maxY

    XCTAssertGreaterThan(failureTop, keptTop)
  }
}
