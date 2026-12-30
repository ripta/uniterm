import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

private struct NoUsableSize: LocalizedError {
  var errorDescription: String? { "This PNG image has no usable size." }
}

/// The banner a pane raises for a notice its applet hands the host. Each test hands the window a
/// notice for a fixture applet's pane, and reads what the window shows for the pane.
@MainActor
final class LoadFailureBannerTests: XCTestCase {
  private let bad = URL(fileURLWithPath: "/tmp/broken.png")

  private func rig() throws -> (WindowFixture, FakeApplet, NodeID) {
    let fixture = try WindowFixture()
    let applet = try XCTUnwrap(fixture.log.made.first)

    return (fixture, applet, fixture.controller.focusedPane)
  }

  private func raise(_ notice: LoadFailureNotice, in rig: (WindowFixture, FakeApplet, NodeID)) {
    rig.0.controller.applet(rig.1, in: rig.2, loadFailure: notice)
  }

  /// Catches a banner for a file the user did not ask for. A program's send warns on the status
  /// bar alone.
  func testAFailedProgramSendRaisesNoBanner() async throws {
    let (fixture, applet, pane) = try rig()
    defer { fixture.cleanUp() }

    applet.beginsAside = { _, _ in Task { throw NoUsableSize() } }

    let load = try applet.replaceSource(withSent: bad, startDirectory: "/tmp")
    _ = try? await load.value

    XCTAssertNil(fixture.controller.loadFailure(of: pane))
    XCTAssertTrue(
      try XCTUnwrap(fixture.controller.statusCenter.history.last).text.contains("broken.png"))
  }

  /// Catches a dismissed page dialog that the pane never tells the user of, a banner that names
  /// another tab, and one that VoiceOver is not asked to read as it appears. The announcement goes
  /// out on the app, which VoiceOver reaches from any Space, and not on the strip, whose window may
  /// sit on another Space while a page fills the screen. What VoiceOver does with it is left to a
  /// person.
  func testADismissedDialogRaisesANamedBannerThatIsAnnounced() throws {
    let rig = try rig()
    let (fixture, _, pane) = rig
    defer { fixture.cleanUp() }

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    var announced: [(Any, String)] = []

    view.postAnnouncement = { announced.append(($0, $1)) }

    raise(LoadFailureNotice(dismissingDialogIn: "Opener"), in: rig)

    let text =
      "uniterm dismissed the dialog in the tab \u{201C}Opener\u{201D}. A page in fullscreen shares that "
      + "tab's process and cannot answer while the dialog waits."

    XCTAssertFalse(view.loadFailureStrip.isHidden)
    XCTAssertEqual(view.loadFailureStrip.accessibilityLabel(), "Dialog dismissed")
    XCTAssertEqual(view.loadFailureStrip.accessibilityValue() as? String, text)
    XCTAssertEqual(view.loadFailureLabel.stringValue, text)
    XCTAssertEqual(announced.count, 1)
    XCTAssertTrue(
      (announced.first?.0 as AnyObject?) === NSApp, "the announcement went out on \(announced)")
    XCTAssertEqual(announced.first?.1, text)

    raise(LoadFailureNotice(rebuilding: "Opener"), in: rig)

    XCTAssertEqual(view.loadFailureStrip.accessibilityLabel(), "Tab rebuilt")
  }

  /// Catches a banner with no way off the pane, or a dismiss that stays up.
  func testDismissClearsTheBanner() throws {
    let rig = try rig()
    let (fixture, _, pane) = rig
    defer { fixture.cleanUp() }

    raise(LoadFailureNotice(dismissingDialogIn: "Opener"), in: rig)

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    XCTAssertFalse(view.loadFailureStrip.isHidden)
    XCTAssertEqual(view.loadFailureDismiss.accessibilityLabel(), "Dismiss")

    view.loadFailureDismiss.performClick(nil)

    XCTAssertNil(fixture.controller.loadFailure(of: pane))
    XCTAssertTrue(view.loadFailureStrip.isHidden)
  }

  /// Catches two banners on one pane, or a second notice that leaves the first one's text.
  func testASecondNoticeReplacesTheFirst() throws {
    let rig = try rig()
    let (fixture, _, pane) = rig
    defer { fixture.cleanUp() }

    raise(LoadFailureNotice(dismissingDialogIn: "Opener"), in: rig)
    raise(LoadFailureNotice(rebuilding: "Opener"), in: rig)

    let notice = try XCTUnwrap(fixture.controller.loadFailure(of: pane))
    XCTAssertEqual(notice.cause, .tabRebuilt(tabName: "Opener"))

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    let banners = view.subviews.filter { $0 === view.loadFailureStrip }
    XCTAssertEqual(banners.count, 1)
    XCTAssertEqual(view.loadFailureLabel.stringValue, notice.text)
  }

  /// Catches a banner that covers the applet. The applet's frame must start below the strip.
  func testTheBannerPushesTheContentDown() throws {
    let rig = try rig()
    let (fixture, applet, pane) = rig
    defer { fixture.cleanUp() }

    raise(LoadFailureNotice(dismissingDialogIn: "Opener"), in: rig)

    let view = try XCTUnwrap(fixture.controller.paneArea.paneView(for: pane))
    let withBanner = applet.view.frame

    XCTAssertGreaterThanOrEqual(withBanner.minY, view.loadFailureStrip.frame.maxY)

    view.loadFailureDismiss.performClick(nil)

    XCTAssertEqual(
      applet.view.frame.height - withBanner.height, PaneFrameView.loadFailureHeight,
      accuracy: 20, "the content gets the strip's height back")
  }
}
