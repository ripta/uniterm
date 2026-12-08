import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// The host's strips in a narrow pane: the banner across the top and the exec strip at the foot.
/// Each must show its whole text, wrapped, and grow to hold it. A suspended driver's strip must
/// say that page code keeps running, so a cut line drops a sentence every suspension display owes
/// the user. The tests measure the text with its own font, apart from the label, so they catch a
/// label that is tall enough but still cuts its line. They cannot prove how the lines look.
@MainActor
final class PaneStripWrapTests: XCTestCase {
  private static let narrow = NSSize(width: 260, height: 600)

  private func narrowPane() throws -> (WindowFixture, PaneFrameView) {
    let fixture = try WindowFixture()
    let view = try XCTUnwrap(
      fixture.controller.paneArea.paneView(for: fixture.controller.focusedPane))

    view.setFrameSize(Self.narrow)

    return (fixture, view)
  }

  /// The height `label`'s text needs at the label's width, measured with its font, not its cell.
  private func neededHeight(_ label: NSTextField) -> CGFloat {
    let text = NSAttributedString(
      string: label.stringValue, attributes: [.font: label.font ?? .systemFont(ofSize: 12)])
    let inset: CGFloat = 4

    return ceil(
      text.boundingRect(
        with: NSSize(width: max(1, label.frame.width - inset), height: 10_000),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
      ).height)
  }

  private func assertShowsWhole(
    _ label: NSTextField, in strip: NSView, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(label.cell?.wraps ?? false, "the label cuts its line", file: file, line: line)
    XCTAssertGreaterThanOrEqual(
      label.frame.height, neededHeight(label), "\"\(label.stringValue)\" does not fit",
      file: file, line: line)
    XCTAssertTrue(
      strip.bounds.contains(label.frame), "the strip clips its label", file: file, line: line)
  }

  /// Catches a refused drop's banner that cuts its sentence and its kept line in a narrow pane.
  func testANarrowPanesBannerShowsItsWholeSentenceAndKeptLine() throws {
    let (fixture, view) = try narrowPane()
    defer { fixture.cleanUp() }

    view.loadFailure = LoadFailureNotice(
      refusing: "Drop one file at a time. The text viewer shows one file in a pane.",
      keptName: "first-note-with-a-longer-name.rtf")

    assertShowsWhole(view.loadFailureLabel, in: view.loadFailureStrip)
    assertShowsWhole(view.loadFailureKept, in: view.loadFailureStrip)

    for button in [view.loadFailureChoose, view.loadFailureDismiss] {
      XCTAssertTrue(view.loadFailureStrip.bounds.contains(button.frame), "the strip clips a button")

      for label in [view.loadFailureLabel, view.loadFailureKept] {
        XCTAssertFalse(
          button.frame.intersects(label.frame), "\(button.title) covers \"\(label.stringValue)\"")
      }
    }
    XCTAssertGreaterThanOrEqual(
      view.applet.view.frame.minY, view.loadFailureStrip.frame.maxY,
      "the taller banner covers the applet")
  }

  /// Catches a suspended driver's strip that cuts the sentence saying page code keeps running.
  func testANarrowPanesSuspendedDriverStripShowsItsWholeSentence() throws {
    let (fixture, view) = try narrowPane()
    defer { fixture.cleanUp() }

    view.execStatus = PaneExecStatus(
      text: SuspensionWording.suspended("Driver perl"), action: "Resume", isSuspended: true)

    assertShowsWhole(view.execLabel, in: view.execStrip)
    XCTAssertLessThanOrEqual(
      view.applet.view.frame.maxY, view.execStrip.frame.minY,
      "the taller strip covers the applet")
  }
}
