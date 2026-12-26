import AppKit
import AppletKit
import DirectoryTestSupport
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// What a script is told about a directory that could not be checked, apart from one that is not
/// there, and that nothing opens for either.
@MainActor
final class ScriptUncheckedDirectoryTests: XCTestCase {
  private func makeFixture() -> ScriptingFixture {
    let fixture = ScriptingFixture(look: { question in
      switch question.path {
      case "/synthetic/dead": .unchecked("Why.")
      case "/synthetic/gone": .notFolder
      default: .folder
      }
    })
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    fixture.make = {
      let applet = FakeApplet()
      applet.canOpenTab = true

      return applet
    }

    return fixture
  }

  private func assertError(
    _ kind: ScriptFailureKind, _ text: String, file: StaticString = #filePath, line: UInt = #line,
    _ body: () async throws -> Any
  ) async {
    do {
      _ = try await body()
      XCTFail("the call succeeded", file: file, line: line)
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, kind, error.text, file: file, line: line)
      XCTAssertEqual(error.text, text, file: file, line: line)
    } catch {
      XCTFail("the call threw \(error)", file: file, line: line)
    }
  }

  private let couldNot = "The directory /synthetic/dead could not be checked. Why."

  func testOpenPaneAndOpenTabTellTheTwoRefusalsApart() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    await assertError(.failed, couldNot) {
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/dead")
    }
    await assertError(.failed, couldNot) {
      try await fixture.openTab(pane: pane, directory: "/synthetic/dead")
    }
    await assertError(.badArgument, "the directory does not exist") {
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/gone")
    }
    await assertError(.badArgument, "the directory does not exist") {
      try await fixture.openTab(pane: pane, directory: "/synthetic/gone")
    }

    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertEqual(fixture.made[0].openedTabDirectories, [])
  }

  /// Catches an error that tells a program where the pane beside its new tab is, which the program
  /// never said.
  func testOpenTabWithNoDirectoryNamesNoFolderInItsError() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()

    fixture.made[0].newTabHintValue = DirectoryHint(reported: "/synthetic/dead")

    await assertError(.failed, "The new tab's folder could not be checked. Why.") {
      try await fixture.openTab(pane: pane, directory: nil)
    }

    XCTAssertEqual(fixture.made[0].openedTabDirectories, [])
  }

  /// Catches a program whose authority ended during the check and is told about the folder.
  func testARefusedCallerIsNotToldAboutTheFolder() async throws {
    let fixture = makeFixture()
    let (_, pane) = try fixture.openWindow()
    let refuse: @MainActor () throws -> Void = {
      throw ScriptCallError.refused("synthetic refusal")
    }

    await assertError(.refused, "synthetic refusal") {
      try await fixture.openPane(
        kind: "terminal", beside: pane, axis: nil, directory: "/synthetic/dead",
        stillAllowed: refuse)
    }
  }

  func testALayoutTellsTheTwoRefusalsApart() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow()
    let displays = [
      NSRect(x: 0, y: 0, width: 1440, height: 900), NSRect(x: 1440, y: 0, width: 1440, height: 900),
    ]

    fixture.windows.presenterDisplays = {
      PresenterDisplays(frames: displays, mirrored: false, separateSpaces: true)
    }

    for (folder, kind, text) in [
      ("/synthetic/dead", ScriptFailureKind.failed, couldNot),
      ("/synthetic/gone", .badArgument, "the directory /synthetic/gone does not exist"),
    ] {
      let layout =
        #"{"split":"row","children":[{"open":"terminal","directory":""#
        + folder + #""},{"open":"terminal"}]}"#

      await assertError(kind, text) {
        try await fixture.scripting.openWindow(
          layout: layout, caller: fixture.caller, powers: { [] }, stillAllowed: {})
      }
    }

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(controller.paneIDs.count, 1)
  }
}
