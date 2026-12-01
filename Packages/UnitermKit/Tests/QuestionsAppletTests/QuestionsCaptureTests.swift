import AppKit
import AppletKit
import AppletTestSupport
import QuestionForm
import XCTest

@testable import QuestionsApplet

/// The questions applet's screenshot of a form and of its pane. The form is plain AppKit, so the
/// capture draws the view tree, and it shows the answer typed so far.
@MainActor
final class QuestionsCaptureTests: XCTestCase {
  private let simple = try! FormSpecReader.decode(
    Data(
      """
      {"title": "Settings", "items": [
        {"id": "name", "text": "Name?", "type": "string", "required": true}]}
      """.utf8))

  private func find(_ identifier: String, in view: NSView) -> NSView? {
    if view.accessibilityIdentifier() == identifier { return view }

    for subview in view.subviews {
      if let found = find(identifier, in: subview) { return found }
    }

    return nil
  }

  private func twoQuestions() -> (QuestionsApplet, NSWindow) {
    let applet = QuestionsApplet(cap: 3)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { @MainActor in window.close() }

    _ = applet.open(simple, for: QuestionsRequester(key: "a", name: "Script a")) { _ in }
    _ = applet.open(simple, for: QuestionsRequester(key: "b", name: "Script b")) { _ in }
    applet.view.layoutSubtreeIfNeeded()

    return (applet, window)
  }

  /// Catches a tab capture that holds the tab bar, and a pane capture that leaves it out. With two
  /// questions open the bar shows above the selected form.
  func testATabIsTheFormAndAPaneAddsTheTabBar() throws {
    let (applet, _) = twoQuestions()

    let tab = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let pane = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(pane.image.height, 720)
    XCTAssertEqual(pane.image.width, 960)
    XCTAssertEqual(tab.image.width, 960)
    XCTAssertEqual(
      tab.image.height, 720 - Int(AppletTabBar.height * 2), "the tab bar is the applet's chrome")
  }

  /// Catches a capture that shows an empty form. The answer typed so far is in the image, so the
  /// capture after typing differs from the one before. A request for a hidden pane is refused.
  func testTheAnswerTypedSoFarShowsInTheCapture() throws {
    let (applet, _) = twoQuestions()
    let before = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()

    let field = try XCTUnwrap(find("question-name", in: applet.view) as? NSTextField)
    field.stringValue = "Marlowe"
    field.delegate?.controlTextDidChange?(
      Notification(name: NSControl.textDidChangeNotification, object: field))
    applet.view.layoutSubtreeIfNeeded()

    let after = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()

    XCTAssertGreaterThan(
      CapturePixels(before.image).differences(from: CapturePixels(after.image)), 50)

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, state: .hidden, scale: 2))?.errorValue?
        .reason, .paneHidden)
  }

  /// Catches an empty pane that saves nothing. With no question, its explanation captures.
  func testAnEmptyPaneCapturesItsExplanation() throws {
    let applet = QuestionsApplet(cap: 3)
    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    applet.view.layoutSubtreeIfNeeded()

    for target in [CaptureTarget.tab, .pane] {
      let image = try XCTUnwrap(captureNow(applet, CaptureRequest(target: target, scale: 2))).get()

      XCTAssertEqual(image.image.width, 960)
    }
  }

  /// Catches a program that reads the answers a user has typed into a form that another requester
  /// asked. The pane's tabs belong to the requesters that asked, and no program holds one, so a
  /// program's capture of the tab or the pane is refused with the scope's reason. The user's own
  /// capture is not.
  func testAProgramNeverCapturesAQuestionsPane() throws {
    let (applet, _) = twoQuestions()
    let program = CaptureCaller(identity: AppletCaller(grant: "connection 1"))

    for target in [CaptureTarget.tab, .pane] {
      let result = captureNow(applet, CaptureRequest(target: target, caller: program, scale: 2))

      XCTAssertEqual(result?.errorValue?.reason, .outsideTabScope, "\(target)")
      XCTAssertNil(captureNow(applet, CaptureRequest(target: target, scale: 2))?.errorValue)
    }
  }
}
