import PDFKit
import XCTest

@testable import TextViewerApplet

/// Catches a viewer that lets PDFKit analyze its pages. Each analysis can hold dispatch threads for
/// good, and 64 open documents then stop everything in the process that needs one.
///
/// The test reads the switch and does not open 64 documents. A failure that way would leave the test
/// process without threads, and every later test would hang. It also fails when a macOS release drops
/// the switch, since the viewer would then be back on PDFKit's default.
@MainActor
final class PDFPageAnalysisTests: XCTestCase {
  func testTheViewerTurnsPDFKitsPageAnalysisOff() throws {
    let view = TextViewerView().pdfView

    XCTAssertTrue(
      view.responds(to: NSSelectorFromString("setDocumentAnalysisEnabled:")),
      "PDFKit has no switch for its page analysis, so the viewer cannot turn it off")
    XCTAssertEqual(view.value(forKey: "documentAnalysisEnabled") as? Bool, false)
  }
}
