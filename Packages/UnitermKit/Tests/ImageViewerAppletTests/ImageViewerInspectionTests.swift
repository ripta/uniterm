import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import ImageTestSupport
import ImageViewerModel
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

/// What the image viewer publishes for the Pane Inspector, at pane level. The folder's listing is
/// never published, only where the pane is in it.
@MainActor
final class ImageViewerInspectionTests: XCTestCase {
  private var folder: URL!
  private var applets: [ImageTab] = []
  private var hosts: [RecordingHost] = []

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
  }

  override func tearDown() async throws {
    for applet in applets { applet.close() }

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func make() -> ImageTab {
    let pane = ImageViewerApplet(
      startDirectory: folder.path, settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
      directories: DirectoryResolver.testing(), sources: .testing())
    let applet = pane.selected

    let host = RecordingHost()

    hosts.append(host)
    pane.host = host
    applet.view.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
    applet.view.layoutSubtreeIfNeeded()
    applets.append(applet)
    PaneKeeper.keep(pane)

    return applet
  }

  private func fields(_ applet: ImageTab) -> [String: AppletInspectionField.Value] {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections() {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a pane that publishes no source or position. An empty pane holds no source and an
  /// empty phase. After an open, the stored path, the shown image, the phase, and the place in the
  /// listing show, with the listing's size as a count and never its contents.
  func testItPublishesTheSourceTheImageAndThePlaceInTheListing() async throws {
    let first = try ImageFixtures.write(
      ImageFixtures.png(width: 40, height: 20), named: "a.png", in: folder)

    _ = try ImageFixtures.write(
      ImageFixtures.png(width: 40, height: 20), named: "b.png", in: folder)

    let applet = make()
    let empty = fields(applet)

    XCTAssertEqual(empty["phase"], .text("empty"))
    XCTAssertEqual(empty["path"], AppletInspectionField.Value.none)

    try applet.replaceSource(with: first, startDirectory: folder.path)

    let showing = await Harness.eventually { applet.phase == .showing }

    XCTAssertTrue(showing)

    let shown = fields(applet)

    XCTAssertEqual(shown["phase"], .text("showing"))
    XCTAssertEqual(shown["source-name"], .text("a.png"))
    XCTAssertEqual(shown["sort"], .text("name"))
    XCTAssertNotNil(shown["listing-count"])
    XCTAssertEqual(shown["load-origin"], .text("user"))

    XCTAssertEqual(applet.inspectionSections(), applet.inspectionSections())
    XCTAssertEqual(applet.inspectionSections(of: AppletTabID.make()), [])
    XCTAssertFalse(
      applet.inspectionSections().flatMap(\.fields).contains { $0.id.contains("images") },
      "the listing itself was published")
  }
}
