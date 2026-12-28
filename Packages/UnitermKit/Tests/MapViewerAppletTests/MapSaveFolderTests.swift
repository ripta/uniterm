import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// Where the map's Save As panel starts. The folder is checked off the main thread, so a folder on a
/// dead mount cannot freeze the window, and a close or quit that waits on Save As can still be
/// answered.
@MainActor
final class MapSaveFolderTests: XCTestCase {
  private func makeApplet(
    gate: DirectoryGate, startDirectory: String = "/synthetic/dead"
  ) -> (MapViewerApplet, RecordingHost) {
    let host = RecordingHost()
    let applet = MapViewerApplet(
      startDirectory: startDirectory, directories: gate.resolver(home: "/synthetic/home"),
      sources: .testing())
    applet.host = host
    applet.addPin(at: GeoCoordinate(latitude: 1, longitude: 1))
    addTeardownBlock { @MainActor in applet.close() }
    return (applet, host)
  }

  /// Catches a Save As panel that waits on a folder without bound. The wait ends, the panel starts
  /// in home, and the message names the folder, cleaned.
  func testAFolderThatDoesNotAnswerStartsTheSavePanelInHome() async throws {
    let gate = DirectoryGate()
    let (applet, host) = makeApplet(gate: gate, startDirectory: "/synthetic/dead\u{1B}[31m")
    applet.panelWait = {}

    var folders: [String?] = []
    applet.chooseSaveLocation = { request, _ in
      folders.append(request.folder)
      return nil
    }

    let saved = await applet.saveAs()

    XCTAssertFalse(saved)
    XCTAssertEqual(folders, ["/synthetic/home"])

    let message = try XCTUnwrap(host.posts.last?.text)
    XCTAssertTrue(message.contains("/synthetic/dead"), message)
    XCTAssertFalse(message.contains("\u{1B}"))

    gate.openAll()

    XCTAssertEqual(folders.count, 1, "the late answer opened another panel")
    XCTAssertFalse(gate.checkedOnMainThread)
  }

  /// Catches a second Save As during the wait that starts a second panel. It returns false and
  /// starts nothing, and the first goes on once the folder answers.
  func testASecondSaveAsDuringTheWaitStartsNothing() async throws {
    let gate = DirectoryGate()
    let (applet, _) = makeApplet(gate: gate)

    var asked = 0
    applet.chooseSaveLocation = { _, _ in
      asked += 1
      return nil
    }

    let first = Task { @MainActor in await applet.saveAs() }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    let second = await applet.saveAs()

    XCTAssertFalse(second)
    XCTAssertEqual(asked, 0)
    XCTAssertEqual(gate.checkedPaths, ["/synthetic/dead"])

    gate.openAll()
    _ = await first.value

    XCTAssertEqual(asked, 1)
  }

  /// Catches a pane that closed during the check and still shows a panel.
  func testAPaneThatClosedDuringTheCheckShowsNoSavePanel() async throws {
    let gate = DirectoryGate()
    let (applet, _) = makeApplet(gate: gate)

    var asked = 0
    applet.chooseSaveLocation = { _, _ in
      asked += 1
      return nil
    }

    let call = Task { @MainActor in await applet.saveAs() }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    applet.close()
    gate.openAll()
    let saved = await call.value

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 0)
  }
}
