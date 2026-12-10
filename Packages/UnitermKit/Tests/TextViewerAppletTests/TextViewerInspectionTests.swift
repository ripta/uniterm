import AppKit
import AppletKit
import DocumentTestSupport
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

/// What the text viewer publishes for the Pane Inspector, at pane level.
@MainActor
final class TextViewerInspectionTests: XCTestCase {
  private func fields(_ applet: TextViewerApplet) -> [String: AppletInspectionField.Value] {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections() {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a pane that publishes no file, or one that publishes a file it never opened. A pane
  /// that has opened a PDF names the stored path and the watched path. A pane that has opened
  /// nothing holds none, and reading it starts no load.
  func testItPublishesTheSourceFileAndItsPosition() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("a.pdf", DocumentFixtures.pdf(pages: ["one", "two"]))
    let applet = Harness.applet(startDirectory: scratch.url.path)

    let empty = fields(applet)

    XCTAssertEqual(empty["path"], AppletInspectionField.Value.none)
    XCTAssertEqual(empty["anchor-applied"], .flag(true))
    XCTAssertEqual(empty["file-gone"], .flag(false))

    try applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let done = await Harness.settled(applet)

    XCTAssertTrue(done)

    let shown = fields(applet)

    XCTAssertEqual(shown["path"], .text(file.path))
    XCTAssertEqual(shown["watched-path"], .text(file.path))
    XCTAssertEqual(shown["anchor-applied"], .flag(true))
    XCTAssertEqual(shown["load-origin"], .text("user"))
    XCTAssertEqual(applet.inspectionSections(), applet.inspectionSections())
    XCTAssertEqual(
      applet.inspectionSections(of: applet.publishedTabs.selected), applet.inspectionSections())
    XCTAssertEqual(applet.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
  }
}
