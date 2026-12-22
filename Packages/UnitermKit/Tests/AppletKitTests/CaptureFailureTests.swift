import AppletKit
import XCTest

/// What a capture failure says for a page that cannot answer. Every caller shows these words as they
/// are: the user's screenshot line, a program's error, and a driver's message. Each names where the
/// dialog waits only as the block allows, and sends the reader to that tab, not to the page.
final class CaptureFailureTests: XCTestCase {
  /// Catches a blocked page whose words lose the waiting tab, send the reader to a dialog on the page
  /// itself, or name a tab of another pane. A page under its own dialog keeps its earlier words,
  /// which a plain page-blocked failure also gets. Every other reason carries no block.
  func testEachPageBlockSaysWhereTheDialogWaits() {
    XCTAssertEqual(
      CaptureFailure(pageBlocked: .tab("Opener")).message,
      "the page waits on a dialog in the tab \u{201C}Opener\u{201D}. Answer it there.")
    XCTAssertEqual(
      CaptureFailure(pageBlocked: .otherPane).message,
      "the page waits on a dialog in a tab in another pane. Answer it there.")
    XCTAssertEqual(
      CaptureFailure(pageBlocked: .ownDialog).message,
      "the page is waiting for an answer to its dialog.")
    XCTAssertEqual(CaptureFailure(.pageBlocked), CaptureFailure(pageBlocked: .ownDialog))

    let split = CaptureFailure(pageBlocked: .otherPane, user: .tab("Opener"))

    XCTAssertEqual(split.message, CaptureFailure(pageBlocked: .otherPane).message)
    XCTAssertEqual(split.userMessage, CaptureFailure(pageBlocked: .tab("Opener")).message)
    XCTAssertEqual(CaptureFailure(pageBlocked: .otherPane).userMessage, split.message)
    XCTAssertEqual(CaptureFailure(.renderFailed).userMessage, CaptureFailure(.renderFailed).message)

    for reason in CaptureReason.allCases where reason != .pageBlocked {
      XCTAssertNil(CaptureFailure(reason).block, "\(reason)")
    }
  }
}
