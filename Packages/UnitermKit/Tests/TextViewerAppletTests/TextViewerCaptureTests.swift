import AppKit
import AppletKit
import AppletTestSupport
import BrowserApplet
import DocumentTestSupport
import PDFKit
import SourceAccess
import XCTest

@testable import TextViewerApplet

/// The text viewer's screenshot of a PDF, of RTF text, and of the panes that stand in for them.
/// Each check reads pixels, since a view that draws elsewhere would still return an image.
@MainActor
final class TextViewerCaptureTests: XCTestCase {
  private var windows: [NSWindow] = []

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

  private func openMarkdown(_ text: String, scratch: Scratch, window: Bool = true) async throws
    -> TextViewerApplet
  {
    let applet = Harness.applet(startDirectory: scratch.url.path)
    let file = try scratch.write("README.md", Data(text.utf8))

    if window {
      let host = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.titled],
        backing: .buffered, defer: false)

      host.contentView = applet.content
      windows.append(host)
    }

    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    try applet.replaceSource(with: file, startDirectory: scratch.url.path)
    addTeardownBlock { @MainActor in applet.close() }

    let rendered = await Harness.eventually { applet.content.markdownView?.isRendered == true }

    XCTAssertTrue(rendered)
    applet.view.layoutSubtreeIfNeeded()

    return applet
  }

  /// How many pixels differ from the top left one, which is the page's background. A blank capture
  /// has none, and a page of text has many.
  private func inked(_ pixels: CapturePixels) -> Int {
    let background = pixels.pixel(2, 2)
    var count = 0

    for y in stride(from: 0, to: pixels.height, by: 2) {
      for x in stride(from: 0, to: pixels.width, by: 2) where pixels.pixel(x, y) != background {
        count += 1
      }
    }

    return count
  }

  /// Catches Markdown saved as a blank page, which a view capture of the web view gives. The
  /// capture takes the browser's viewport snapshot of the page, so the heading and text are in it.
  /// The tab capture is the document area, and the pane capture is the whole view.
  func testAMarkdownCaptureShowsTheRenderedPage() async throws {
    let scratch = try Scratch(self)
    let applet = try await openMarkdown(
      "# A heading\n\nSome body text that the page draws.\n", scratch: scratch)

    XCTAssertEqual(applet.content.body, .markdown)

    let tab = try await captureAsync(applet, CaptureRequest(target: .tab, scale: 2)).get()
    let pane = try await captureAsync(applet, CaptureRequest(target: .pane, scale: 2)).get()

    XCTAssertEqual(tab.image.width, Int(applet.content.documentArea.bounds.width * 2))
    XCTAssertEqual(tab.image.height, Int(applet.content.documentArea.bounds.height * 2))
    XCTAssertEqual(pane.image.width, Int(applet.content.bounds.width * 2))
    XCTAssertGreaterThan(inked(CapturePixels(tab.image)), 200, "the page is blank")
    XCTAssertGreaterThan(inked(CapturePixels(pane.image)), 200, "the page is blank")
  }

  /// Catches a Markdown pane that has not rendered saved as a white page. It returns a named
  /// reason instead. A full page request is refused, since only the browser takes one.
  func testAMarkdownPaneThatHasNotRenderedIsRefusedAndTakesNoFullPage() throws {
    let applet = Harness.applet()
    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    applet.content.show(.markdown)

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.errorValue?.reason, .noContent)
    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .fullPage, scale: 2))?.errorValue?.reason,
      .unsupportedContent)
  }

  private func captureAsync(_ applet: TextViewerApplet, _ request: CaptureRequest) async
    -> CaptureResult
  {
    await withCheckedContinuation { continuation in
      applet.capture(request) { continuation.resume(returning: $0) }
    }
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

  /// Catches a program that captures the user's file with no scope that holds it. The viewer tells
  /// such a caller nothing from the file, so its pixels are withheld with a named reason too. A
  /// program whose scope holds the file gets the image, the user's own command is never refused,
  /// and content a program sent itself is the program's to see.
  func testAProgramWithoutReadAccessToTheFileIsRefusedByName() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened("a.txt", Data("Quarterly report\n".utf8), scratch: scratch)
    let grant = AppletCaller(grant: "connection 1")
    let held = try ReadScope(directories: [scratch.url.path])
    let elsewhere = try ReadScope(directories: [NSTemporaryDirectory() + "uniterm-elsewhere"])

    for (scope, readable) in [(held, true), (elsewhere, false), (nil as ReadScope?, false)] {
      let access = ReadAccess(
        scope: scope, resolvedDirectories: scope?.resolvedDirectories() ?? [:])
      let caller = CaptureCaller(identity: grant, access: access)

      for target in [CaptureTarget.tab, .pane] {
        let result = captureNow(applet, CaptureRequest(target: target, caller: caller, scale: 2))

        XCTAssertEqual(result?.errorValue?.reason, readable ? nil : .outsideReadScope)
      }
    }

    XCTAssertNil(captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.errorValue)
  }

  /// Catches a Markdown capture that asks the read scope only when it starts. The page draws in
  /// another process, so the pane's file can be replaced meanwhile. The program's scope holds the
  /// file the capture started on and not the one that replaced it, and the image is refused as the
  /// page lands. A real web view proves it across WebKit's completion.
  func testAFileReplacedWhileTheMarkdownPageDrawsIsRefusedByTheReadScope() async throws {
    let scratch = try Scratch(self)
    let applet = try await openMarkdown("# A heading\n\nSome body text.\n", scratch: scratch)
    let held = try ReadScope(directories: [scratch.url.path])
    let access = ReadAccess(scope: held, resolvedDirectories: held.resolvedDirectories())
    let program = CaptureCaller(identity: AppletCaller(grant: "connection 1"), access: access)
    let elsewhere = try Scratch(self)
    let replacement = try elsewhere.write("other.md", Data("# Other\n".utf8))

    let result: CaptureResult = await withCheckedContinuation { continuation in
      applet.capture(CaptureRequest(target: .tab, caller: program, scale: 2)) {
        continuation.resume(returning: $0)
      }

      try? applet.replaceSource(with: replacement, startDirectory: elsewhere.url.path)
    }

    XCTAssertEqual(result.errorValue?.reason, .outsideReadScope)
  }
}
