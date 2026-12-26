import AppletKit
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// The question of a program's open, once the user has moved on since the program asked.
@MainActor
final class ScriptOpenQuestionTests: XCTestCase {
  private func makeRig() throws -> (FileOpenRig, MainWindowController, URL) {
    let fixture = ScriptingFixture()
    let rig = try FileOpenRig(on: fixture, in: self)

    rig.powers = [.paneControl, .browserNavigation]
    rig.declared = rig.powers
    rig.tabFile.question = OpenQuestion(
      title: "Open these tabs?", detail: "asks.", confirmTitle: "Open")

    addTeardownBlock { @MainActor in
      fixture.cleanUp()
      rig.cleanUp()
    }

    let (controller, _) = try fixture.openWindow()

    return (rig, controller, try rig.file("tabs.pdf", "%PDF-1.4\n"))
  }

  private func waitForOffer(_ controller: MainWindowController) async throws {
    for _ in 0..<500 where controller.openWaits.ready.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(controller.openWaits.ready.map(\.file.lastPathComponent), ["tabs.pdf"])
  }

  private func assertCancelled(
    _ open: Task<ScriptValue, any Error>, file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      _ = try await open.value
      XCTFail("the open answered", file: file, line: line)
    } catch {
      XCTAssertEqual(
        (error as? ScriptCallError)?.text, "The open was cancelled.", file: file, line: line)
    }
  }

  /// Catches a program's question that comes up over a user who moved on while it was on its way.
  func testTheQuestionWaitsInTheBannerForAUserWhoMovedOn() async throws {
    let (rig, controller, file) = try makeRig()
    rig.record.secondsSinceKey = -1

    let open = Task { try await rig.open(file) }

    try await waitForOffer(controller)
    XCTAssertEqual(rig.record.questions.count, 0)
    XCTAssertEqual(rig.record.made.count, 0)

    controller.openWaits.chooseFirst()
    _ = try await open.value

    XCTAssertEqual(rig.record.questions.count, 1)
    XCTAssertEqual(rig.record.made.map(\.typeID), ["tabfile"])
  }

  /// Catches a held question whose program is never answered, or whose banner row stays once the
  /// program is gone.
  func testAHeldQuestionEndsWithItsDismissalAndWithItsProgram() async throws {
    let (rig, controller, file) = try makeRig()
    rig.record.secondsSinceKey = -1

    let dismissed = Task { try await rig.open(file) }

    try await waitForOffer(controller)
    controller.openWaits.dismissReady()
    await assertCancelled(dismissed)

    let withdrawn = Task { try await rig.open(file) }

    try await waitForOffer(controller)
    withdrawn.cancel()
    await assertCancelled(withdrawn)

    XCTAssertTrue(controller.openWaits.isEmpty)
    XCTAssertEqual(rig.record.questions.count, 0)
    XCTAssertEqual(rig.record.made.count, 0)
  }
}
