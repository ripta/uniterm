import AppKit
import AppletKit
import Foundation
import PaneModel
import QuestionsApplet
import ScriptHost
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// The questions budget and the submit credit through the real host, the real window set, and a
/// real helper process running the shipped `ask-all` fixture. The test answers each form by
/// pressing its button, as the user does. It proves the counts and cannot prove how the pane looks.
@MainActor
final class ProgramBudgetFormTests: XCTestCase {
  private var fixture: ScriptingFixture!
  private var host: ScriptHost!
  private var directory: URL!

  override func setUp() async throws {
    fixture = ScriptingFixture()
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8))", isDirectory: true)

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { StatusCenter().requestProducer(for: $0) }, windows: fixture.scripting)
    host.start()
  }

  override func tearDown() async throws {
    host.stop()
    fixture.cleanUp()
    try? FileManager.default.removeItem(at: directory)

    fixture = nil
    host = nil
  }

  private func find(_ identifier: String, in view: NSView) -> NSView? {
    if view.accessibilityIdentifier() == identifier { return view }

    for subview in view.subviews {
      if let found = find(identifier, in: subview) { return found }
    }

    return nil
  }

  private func settle(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1000 where !condition() {
      try? await Task.sleep(for: .milliseconds(10))
    }

    return condition()
  }

  /// Answers the open form as a user would, and says whether the answer was a submission. A form
  /// that cannot be submitted from here, such as a file chooser that needs a panel, is cancelled.
  private func answer(_ applet: QuestionsApplet, cancel: Bool) -> Bool {
    if cancel {
      button(applet, ["cancel"])?.performClick(nil)

      return false
    }

    if button(applet, ["yes", "ok", "go"]) == nil {
      if let choice = find("question-answer-choice-0", in: applet.view) as? NSButton {
        choice.performClick(nil)
      } else if let field = find("question-answer", in: applet.view) as? NSTextField {
        field.stringValue = "7"
        field.delegate?.controlTextDidChange?(
          Notification(name: NSControl.textDidChangeNotification, object: field))
      }
    }

    if let submit = button(applet, ["yes", "ok", "go"]) {
      submit.performClick(nil)

      return true
    }

    button(applet, ["cancel"])?.performClick(nil)

    return false
  }

  private func button(_ applet: QuestionsApplet, _ ids: [String]) -> NSButton? {
    for id in ids {
      if let found = find("form-button-\(id)", in: applet.view) as? NSButton, found.isEnabled {
        return found
      }
    }

    return nil
  }

  /// The shipped fixture, read from the sibling test target so no copy can drift.
  private var askAll: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("ScriptHostTests/Fixtures/ask-all.janet")
  }

  /// Catches a wizard that the questions budget refuses, and a credit that is not given. The
  /// fixture asks eight questions in a row, each after the user answered the one before. An ask
  /// spends a Questions turn unless the user's submission of the one before covers it. The test
  /// counts the turns that rule allows from what it answered, then proves the budget holds exactly
  /// that many fewer. No other kind spends.
  func testAWizardSpendsOnlyTheTurnsItsSubmissionsDoNotCover() async throws {
    let (controller, pane) = try fixture.openWindow()

    TestSessionRoot.record(
      in: host, window: controller.scriptWindowID, pane: NodeID(rawValue: pane.pane))

    var environment = ProcessInfo.processInfo.environment

    environment["UNITERM_SOCKET"] = nil

    let process = try HelperHandle.spawn(
      executable: PresentationTests.helper(),
      arguments: ["run", "--socket", host.instanceAddress, askAll.path],
      environment: environment,
      deadlines: [
        HelperDeadline(after: .seconds(60), signal: SIGTERM),
        HelperDeadline(after: .seconds(70), signal: SIGKILL),
      ])

    var spent = 0
    var covered = false

    for index in 0..<8 {
      var current: QuestionsApplet?

      let ready = await settle {
        guard let applet = controller.questionsApplet, !applet.requesterKeys.isEmpty,
          self.button(applet, ["yes", "ok", "go", "cancel", "no"]) != nil
        else { return false }

        current = applet

        return true
      }

      XCTAssertTrue(ready, "form \(index + 1) never opened")

      guard ready, let applet = current else { break }

      if !covered { spent += 1 }

      let wasOpen = { applet.hasOpenForm(forRequester: applet.requesterKeys[0]) }

      XCTAssertTrue(wasOpen())

      covered = answer(applet, cancel: index == 7)

      let moved = await settle { !wasOpen() }

      XCTAssertTrue(moved, "form \(index + 1) stayed open")
    }

    let run = try await process.finish()

    XCTAssertEqual(run.status, 0, run.standardError)
    XCTAssertLessThan(spent, 8, "the user's submissions covered no ask")

    let budgets = fixture.windows.programBudgets
    let key = ScriptHost.sessionKey(TestSessionRoot.identity, generation: 1)

    for kind in ProgramBudgetKind.allCases where kind != .questions {
      XCTAssertTrue(budgets.canSpend(kind, for: key), "\(kind)")
    }

    var left = 0

    while budgets.canSpend(.questions, for: key), left < 10 {
      budgets.spend(.questions, for: key)
      left += 1
    }

    XCTAssertEqual(left, 6 - spent, "the wizard spent a turn the credit should have covered")
  }
}
