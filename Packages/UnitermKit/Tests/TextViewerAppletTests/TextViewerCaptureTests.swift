import AppKit
import AppletKit
import AppletTestSupport
import DocumentTestSupport
import PDFKit
import XCTest

@testable import TextViewerApplet

/// The text viewer's screenshot of a PDF, of RTF text, and of the panes that stand in for them.
/// Each check reads pixels, since a view that draws elsewhere would still return an image.
@MainActor
final class TextViewerCaptureTests: XCTestCase {
  private func opened(_ name: String, _ data: Data, scratch: Scratch) async throws
    -> TextViewerApplet
  {
    let applet = Harness.applet(startDirectory: scratch.url.path)
    let file = try scratch.write(name, data)

    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    try applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let done = await Harness.settled(applet)
    XCTAssertTrue(done)

    applet.view.layoutSubtreeIfNeeded()
    addTeardownBlock { @MainActor in applet.close() }

    return applet
  }

  /// How many pixels are near white, and how many are dark. A page of text has both, and a blank
  /// capture of the viewer has neither.
  private func census(_ pixels: CapturePixels) -> (white: Int, dark: Int) {
    var white = 0
    var dark = 0

    for y in stride(from: 0, to: pixels.height, by: 2) {
      for x in stride(from: 0, to: pixels.width, by: 2) {
        let value = pixels.pixel(x, y)

        if value[0] > 245, value[1] > 245, value[2] > 245 { white += 1 }

        if value[0] < 90, value[1] < 90, value[2] < 90 { dark += 1 }
      }
    }

    return (white, dark)
  }

  /// Catches a PDF capture that saves the surround and no page. PDFKit draws its pages in its own
  /// way, and a view capture of it leaves the pages white. The capture names its route: the view
  /// hierarchy with each visible page drawn over it. The page is white and its text is dark.
  func testAPDFCaptureShowsThePageAndItsText() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened(
      "a.pdf", DocumentFixtures.pdf(pages: ["Quarterly report"]), scratch: scratch)

    let image = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let counts = census(CapturePixels(image.image))

    XCTAssertEqual(image.image.width, Int(applet.content.documentArea.bounds.width * 2))
    XCTAssertGreaterThan(counts.white, 2000, "the page is white")
    XCTAssertGreaterThan(counts.dark, 20, "the page's text is dark")

    let viewOnly = try ViewCapture.image(of: applet.content.pdfView, scale: 2).get()

    XCTAssertEqual(
      census(CapturePixels(viewOnly)).dark, 0,
      "cacheDisplay drew the page's text, so the page overlay is not needed")
  }

  /// Catches RTF text that does not reach the capture, which a text view inside a scroll view could
  /// lose.
  func testRTFTextShowsInTheCapture() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened(
      "a.rtf", try DocumentFixtures.rtf(body: "Alpha bravo charlie delta echo foxtrot."),
      scratch: scratch)

    XCTAssertEqual(applet.content.body, .text)

    let image = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()
    let counts = census(CapturePixels(image.image))

    XCTAssertGreaterThan(counts.white, 2000, "the document's page is white")
    XCTAssertGreaterThan(counts.dark, 20, "the text is dark")
  }

  /// Catches a tab capture that holds the pane's chrome. With the contents sidebar showing, the
  /// pane is wider than the tab's content.
  func testATabCaptureLeavesOutTheSidebarAndAPaneCaptureKeepsIt() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened(
      "a.rtf", try DocumentFixtures.rtf(body: "Body text.", heading: "Heading"), scratch: scratch)

    applet.content.setSidebar(visible: true)
    applet.view.layoutSubtreeIfNeeded()

    let tab = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let pane = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(pane.image.width, 960)
    XCTAssertLessThan(tab.image.width, pane.image.width)
    XCTAssertEqual(tab.image.width, Int(applet.content.documentArea.bounds.width * 2))
  }

  /// Catches Markdown, which renders in a web view, saving a blank success. It returns a named
  /// reason until the browser's snapshot route takes it.
  func testMarkdownIsRefusedWithANamedReason() throws {
    let applet = Harness.applet()
    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    applet.content.show(.markdown)

    let result = captureNow(applet, CaptureRequest(target: .tab, scale: 2))

    XCTAssertEqual(result?.errorValue?.reason, .unsupportedContent)
  }

  /// Catches a pane that shows a message and saves nothing. The empty viewer's message captures.
  func testAnEmptyPaneCapturesAndAHiddenPaneIsRefused() throws {
    let applet = Harness.applet()
    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)

    applet.view.layoutSubtreeIfNeeded()
    XCTAssertNotNil(try captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.get())

    let hidden = captureNow(applet, CaptureRequest(target: .tab, state: .hidden, scale: 2))

    XCTAssertEqual(hidden?.errorValue?.reason, .paneHidden)
  }
}
