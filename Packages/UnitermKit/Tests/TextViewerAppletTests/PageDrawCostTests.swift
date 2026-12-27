import AppKit
import AppletKit
import AppletTestSupport
import DocumentTestSupport
import HelperHost
import XCTest

@testable import SourceAccess
@testable import TextViewerApplet
@testable import TextViewerModel

/// Measures what one PDF page costs to show from a large file. A page draw maps the file, starts a
/// helper, draws the page, and sends the pixels back, so a cache is worth building only if this
/// misses the budget.
///
/// The budget is 500 ms from the `show-markdown` call to the page's bitmap loading in the viewer.
/// It is stated here before any measurement, and the machine that runs `make page-draw-cost` is the
/// reference machine. The fixture is a 100-page PDF of at least 50 MB, made at test time, and the
/// pages measured are 1, 50, and 100. The test skips unless `UNITERM_PAGE_DRAW_COST` is set, since
/// the fixture takes seconds to make. It asserts that every page loads and prints the times. The
/// helper measured is the one SwiftPM builds beside the test bundle, which is optimized under
/// `make page-draw-cost`.
@MainActor
final class PageDrawCostTests: XCTestCase {
  static let budget = Duration.milliseconds(500)

  private func requireMeasuring() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["UNITERM_PAGE_DRAW_COST"] != nil,
      "set UNITERM_PAGE_DRAW_COST to measure")
  }

  private static func canonical(_ path: String) -> String {
    guard let pointer = realpath(path, nil) else { return path }

    defer { free(pointer) }

    return String(cString: pointer)
  }

  private func settledWidth(_ rig: RemoteRig) async -> Double {
    let body = """
      const image = document.querySelector('img');

      if (!image.complete) {
        await new Promise(function (resolve) {
          image.addEventListener('load', resolve, { once: true });
          image.addEventListener('error', resolve, { once: true });
        });
      }

      return image.naturalWidth;
      """

    let width = await rig.applet.content.markdownView?.run(body) as? NSNumber

    return width?.doubleValue ?? -1
  }

  func testTheTimeToShowAPageOfALargePDFIsMeasured() async throws {
    try requireMeasuring()

    let scratch = try Scratch(self)
    let folder = Self.canonical(scratch.url.path)
    let data = DocumentFixtures.largePDF(pages: 100)

    XCTAssertGreaterThanOrEqual(data.count, 50 << 20, "the fixture is smaller than 50 MB")

    try data.write(to: scratch.url.appendingPathComponent("big.pdf"))

    let helper = DocumentFixtures.packageHelper()
    let clock = ContinuousClock()
    var report = [
      "PAGE-DRAW-COST helper: \(helper.path)",
      "PAGE-DRAW-COST file: \(data.count >> 20) MiB, 100 pages",
      "PAGE-DRAW-COST budget: \(Self.budget)",
    ]

    for page in [1, 50, 100] {
      let rig = RemoteRig(
        applet: Harness.applet(
          settings: Harness.settings(location: HelperLocation(url: helper))),
        size: NSSize(width: 1280, height: 720))

      rig.inputFolder = AppletInputFolder(
        folder: folder, comparison: .exact, protected: ProtectedLocations(home: folder + "/home"),
        lookup: diskImageFolderLookup)

      let start = clock.now

      await rig.showSlide("![](big.pdf#page=\(page))", base: folder)

      let width = await settledWidth(rig)
      let elapsed = clock.now - start

      rig.applet.close()

      XCTAssertGreaterThan(width, 0, "page \(page) did not load")
      report.append("PAGE-DRAW-COST page \(page): \(elapsed)")
    }

    print(report.joined(separator: "\n"))
  }
}
