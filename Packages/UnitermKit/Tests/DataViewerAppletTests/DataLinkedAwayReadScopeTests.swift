import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import SourceTestSupport
import XCTest

@testable import DataViewerApplet

/// A data tab follows its path, so a program that may write in its read scope can have the tab read
/// a file outside it, by leaving a link at the path. These drive the real reads and capture. The
/// data viewer answers no commands, so a program hears of a table through a capture and through
/// whether the pane's text is told.
@MainActor
final class DataLinkedAwayReadScopeTests: XCTestCase {
  private struct Rig {
    let applet: DataViewerApplet
    let access: ReadAccess
    let scratch: Scratch

    var scope: URL { scratch.url.appendingPathComponent("scope", isDirectory: true) }
    var outside: URL { scratch.url.appendingPathComponent("outside", isDirectory: true) }
  }

  private func rig() throws -> Rig {
    let scratch = try Scratch(self)

    for folder in ["scope", "outside"] {
      try FileManager.default.createDirectory(
        at: scratch.url.appendingPathComponent(folder), withIntermediateDirectories: false)
    }

    let applet = DataViewerApplet(
      startDirectory: scratch.url.path, budget: makeBudget(),
      directories: DirectoryResolver.testing(), sources: .testing())

    applet.view.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
    addTeardownBlock { @MainActor in applet.close() }

    return Rig(
      applet: applet,
      access: try programReadAccess([scratch.url.appendingPathComponent("scope").path]),
      scratch: scratch)
  }

  private func refusal(of rig: Rig) -> CaptureReason? {
    rig.applet.view.layoutSubtreeIfNeeded()

    let program = CaptureCaller(
      identity: AppletCaller(grant: "connection 1"), access: rig.access)

    return captureNow(rig.applet, CaptureRequest(target: .tab, caller: program, scale: 1))?
      .errorValue?.reason
  }

  private func shown(_ rig: Rig) -> Bool {
    rig.applet.mayShow(rig.access, tab: rig.applet.publishedTabs.selected)
  }

  private func link(_ path: URL, to destination: String) throws {
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createSymbolicLink(
      atPath: path.path, withDestinationPath: destination)
  }

  /// Catches a program shown a workbook outside its scope that a change of sheet read through a
  /// link at the tab's path.
  func testASheetReadThroughALinkOutOfTheScopeIsNotShownToAProgram() async throws {
    let rig = try rig()
    let file = rig.scope.appendingPathComponent("book.xlsx")

    try makeWorkbook([("First", [["a"], ["1"]]), ("Second", [["a"], ["2"]])]).write(to: file)
    try makeWorkbook([("First", [["a"]]), ("Second", [["a"], ["secret"], ["secret"]])])
      .write(to: rig.outside.appendingPathComponent("secret.xlsx"))

    try rig.applet.replaceSource(with: file, startDirectory: rig.scope.path)

    let opened = await eventually { rig.applet.session.phase == .loaded }

    XCTAssertTrue(opened)
    XCTAssertNil(refusal(of: rig))
    XCTAssertTrue(shown(rig))

    try link(file, to: "../outside/secret.xlsx")
    rig.applet.session.selectSheet("Second")

    let read = await eventually {
      rig.applet.session.phase == .loaded && rig.applet.session.snapshot.rowCount == 2
    }

    XCTAssertTrue(read, "the sheet was read through the link")
    XCTAssertEqual(refusal(of: rig), .outsideReadScope)
    XCTAssertFalse(shown(rig))
  }

  /// Catches a program shown a table that loaded beside the tab's own through a link, both once it
  /// has taken the tab's place and after another read of a clean file has replaced it.
  func testAFileLoadedAsideThroughALinkOutOfTheScopeIsNotShownToAProgram() async throws {
    let rig = try rig()
    let first = rig.scope.appendingPathComponent("first.csv")
    let second = rig.scope.appendingPathComponent("second.csv")

    try Data("a\n1\n".utf8).write(to: first)
    try Data("a\n1\n".utf8).write(to: second)
    try Data("a\nsecret\nsecret\n".utf8)
      .write(to: rig.outside.appendingPathComponent("secret.csv"))

    try rig.applet.replaceSource(with: first, startDirectory: rig.scope.path)

    let opened = await eventually { rig.applet.session.phase == .loaded }

    XCTAssertTrue(opened)

    try link(second, to: "../outside/secret.csv")
    try await rig.applet.beginAsideLoad(of: second, startDirectory: rig.scope.path).value

    XCTAssertEqual(rig.applet.session.snapshot.rowCount, 2, "the link was read")
    XCTAssertEqual(refusal(of: rig), .outsideReadScope)
    XCTAssertFalse(shown(rig))

    try await rig.applet.beginAsideLoad(of: first, startDirectory: rig.scope.path).value

    XCTAssertNil(refusal(of: rig), "nothing of the outside file is left in the tab")
    XCTAssertTrue(shown(rig))

    // The path that was read through the link is told again once a load of it replaces the table.
    try FileManager.default.removeItem(at: second)
    try Data("a\n1\n".utf8).write(to: second)
    try await rig.applet.beginAsideLoad(of: second, startDirectory: rig.scope.path).value

    XCTAssertNil(refusal(of: rig))
    XCTAssertTrue(shown(rig))
  }
}
