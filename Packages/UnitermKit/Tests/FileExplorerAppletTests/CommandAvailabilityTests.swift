import AppletKit
import XCTest

@testable import FileExplorerApplet

/// Which of the explorer's commands a pane offers.
@MainActor
final class CommandAvailabilityTests: XCTestCase {
  private func command(_ name: String) throws -> AppletCommand {
    try XCTUnwrap(FileExplorerApplet.commandSet.commands.first { $0.name == name })
  }

  /// Catches Back offered with no history, Enclosing Folder offered at the root, and a command
  /// that runs on nothing.
  func testBackNeedsHistoryAndEnclosingFolderNeedsOne() async throws {
    let folders = FakeFolders(["/": [], "/s": [], "/synthetic/home": []])
    let pane = ExplorerPane("/", lister: folders.lister)
    defer { pane.window.close() }
    await pane.open()

    let back = try command("back")
    let enclosing = try command("enclosing-folder")

    XCTAssertFalse(back.isAvailable(pane.applet))
    XCTAssertFalse(enclosing.isAvailable(pane.applet))

    try command("go-home").run(pane.applet)
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/home")
    XCTAssertTrue(back.isAvailable(pane.applet))
    XCTAssertTrue(enclosing.isAvailable(pane.applet))

    enclosing.run(pane.applet)
    await pane.applet.settle()
    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic")

    back.run(pane.applet)
    await pane.applet.settle()
    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/home")
  }
}
