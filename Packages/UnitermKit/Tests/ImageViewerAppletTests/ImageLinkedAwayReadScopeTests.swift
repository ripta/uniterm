import AppletKit
import AppletTestSupport
import Foundation
import ImageTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

/// An image tab follows its path, so a program that may write in its read scope can have the tab
/// list a folder outside it, by leaving a link at the path. The tab's title is then a name from
/// that folder, so the tab may no longer be told to the program.
@MainActor
final class ImageLinkedAwayReadScopeTests: XCTestCase {
  func testAFolderListedThroughALinkOutOfTheScopeIsNotToldToAProgram() async throws {
    let made = try ImageFixtures.makeFolder()
    let real = try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) })
    let root = URL(fileURLWithPath: real, isDirectory: true)
    let pictures = root.appendingPathComponent("scope/pictures", isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    let panes = PaneFactory(folder: root)

    addTeardownBlock { @MainActor in
      panes.closeAll()
      try? FileManager.default.removeItem(at: made.deletingLastPathComponent())
    }

    for folder in [pictures, outside] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: pictures)
    try ImageFixtures.write(ImageFixtures.png(), named: "secret.png", in: outside)

    let pane = panes.makePane()
    let (tab, _) = panes.prepare(pane)

    try tab.replaceSource(with: pictures, startDirectory: root.path)

    let shown = await Harness.eventually { tab.title == "a.png" && tab.phase == .showing }

    XCTAssertTrue(shown)

    let access = try programReadAccess([root.appendingPathComponent("scope").path])

    XCTAssertTrue(pane.mayShow(access, tab: tab.id))

    try FileManager.default.moveItem(at: pictures, to: root.appendingPathComponent("away"))
    try FileManager.default.createSymbolicLink(
      atPath: pictures.path, withDestinationPath: "../outside")
    tab.reloadFolder()

    let followed = await Harness.eventually {
      tab.title == "secret.png" && tab.phase == .showing && tab.scanTask == nil
    }

    XCTAssertTrue(followed, "\(tab.title) \(tab.phase)")
    XCTAssertFalse(pane.mayShow(access, tab: tab.id))
  }

  /// Catches a program given the pixels of an image whose real path the system did not name, which
  /// no scope can be shown to hold. No file can be made to have none, so the path is taken away.
  func testAnImageWithNoRealPathIsNotCapturedForAProgram() async throws {
    let made = try ImageFixtures.makeFolder()
    let real = try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) })
    let folder = URL(fileURLWithPath: real, isDirectory: true)
    let panes = PaneFactory(folder: folder)

    addTeardownBlock { @MainActor in
      panes.closeAll()
      try? FileManager.default.removeItem(at: made.deletingLastPathComponent())
    }

    let file = try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: folder)
    let pane = panes.makePane()
    let (tab, _) = panes.prepare(pane)

    try tab.replaceSource(with: file, startDirectory: folder.path)

    let shown = await Harness.eventually { tab.shot != nil && tab.phase == .showing }

    XCTAssertTrue(shown)

    let program = CaptureCaller(
      identity: AppletCaller(grant: "connection 1"), access: try programReadAccess([folder.path]))

    func refusal(of caller: CaptureCaller) -> CaptureReason? {
      captureNow(pane, CaptureRequest(target: .tab, caller: caller, scale: 1))?.errorValue?.reason
    }

    XCTAssertNil(refusal(of: program))

    tab.shot?.realPath = nil

    XCTAssertEqual(refusal(of: program), .outsideReadScope)
    XCTAssertNil(captureNow(pane, CaptureRequest(target: .tab, scale: 1))?.errorValue)
  }
}
