import AppKit
import AppletKit
import AppletTestSupport
import BrowserApplet
import DocumentTestSupport
import SourceAccess
import XCTest

@testable import TextViewerApplet

/// A document may show images from above its folder, and through links. A program that may read
/// the document is still given no pixels of an image outside its scope. These drive the real page
/// and its real image reads. The page's snapshot is faked, since only the refusal is at stake.
@MainActor
final class MarkdownImageReadScopeTests: XCTestCase {
  private var windows: [NSWindow] = []

  private struct Rig {
    let applet: TextViewerApplet
    let scratch: Scratch
    let program: CaptureCaller

    var scope: URL { scratch.url.appendingPathComponent("scope", isDirectory: true) }
    var outside: URL { scratch.url.appendingPathComponent("outside", isDirectory: true) }

    @MainActor
    func refusal() -> CaptureReason? {
      captureNow(applet, CaptureRequest(target: .pane, caller: program, scale: 1))?.errorValue?
        .reason
    }

    /// What the user's own capture of the pane is refused with, or nil.
    @MainActor
    func usersRefusal() -> CaptureReason? {
      captureNow(applet, CaptureRequest(target: .pane, scale: 1))?.errorValue?.reason
    }
  }

  private static func fakedSnapshot(
    _ snapshot: @escaping @MainActor (@escaping WebPageCapture.ImageDone) -> Void
  ) -> WebPageCapture {
    WebPageCapture(
      snapshot: { _, done in snapshot(done) }, contentSize: { _, done in done(nil) },
      pdf: { _, _, done in done(nil) })
  }

  private func rig() throws -> Rig {
    let scratch = try Scratch(self)

    for folder in ["scope", "outside"] {
      try FileManager.default.createDirectory(
        at: scratch.url.appendingPathComponent(folder), withIntermediateDirectories: false)
    }

    try Pixels.png(width: 3).write(to: scratch.url.appendingPathComponent("scope/inside.png"))
    try Pixels.png(width: 5).write(to: scratch.url.appendingPathComponent("outside/secret.png"))
    try DocumentFixtures.pdf().write(to: scratch.url.appendingPathComponent("outside/secret.pdf"))

    let applet = Harness.applet(startDirectory: scratch.url.path)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.contentView = applet.content
    windows.append(window)
    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    addTeardownBlock { @MainActor in applet.close() }

    applet.webCapture = Self.fakedSnapshot { $0(DocumentFixtures.redPixels(width: 8, height: 8)) }

    let access = try programReadAccess([scratch.url.appendingPathComponent("scope").path])

    return Rig(
      applet: applet, scratch: scratch,
      program: CaptureCaller(identity: AppletCaller(grant: "connection 1"), access: access))
  }

  /// The widths of the page's images once each has loaded or failed. A failed one is 0 wide.
  private func imageWidths(_ rig: Rig, count: Int) async -> [Int] {
    var widths: [Int] = []

    _ = await Harness.eventually { rig.applet.content.markdownView?.isRendered == true }

    for _ in 0..<500 {
      let found = await rig.applet.content.markdownView?.run(
        "const i = Array.from(document.images); return i.every(x => x.complete) "
          + "? i.map(x => x.naturalWidth) : null")

      if let found = found as? [NSNumber], found.count == count {
        widths = found.map(\.intValue)
        break
      }

      try? await Task.sleep(for: .milliseconds(20))
    }

    return widths
  }

  /// Waits for the page to render what `show` loads, past any page it showed before.
  private func rendering(_ rig: Rig, _ show: () throws -> Void) async throws {
    let before = rig.applet.content.markdownView?.generation ?? 0

    try show()

    let done = await Harness.eventually {
      guard let view = rig.applet.content.markdownView else { return false }

      return view.generation > before && view.isRendered
    }

    XCTAssertTrue(done)
  }

  private func open(_ rig: Rig, _ name: String, _ text: String) async throws {
    let file = rig.scope.appendingPathComponent(name)

    try Data(text.utf8).write(to: file)
    try await rendering(rig) {
      try rig.applet.replaceSource(with: file, startDirectory: rig.scope.path)
    }
  }

  /// Catches a program given the pixels of an image above the document's folder that its scope
  /// does not hold, and a user whose own view or capture loses it.
  func testAnImageNamedAboveTheScopeKeepsItsPixelsFromAProgram() async throws {
    let rig = try rig()

    try await open(rig, "doc.md", "plain words\n\n![](../outside/secret.png)\n")

    let widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [5], "the user still sees it")
    XCTAssertEqual(rig.refusal(), .outsideReadScope)
    XCTAssertNil(rig.usersRefusal())
    XCTAssertTrue(
      rig.applet.mayShow(
        try XCTUnwrap(rig.program.access), tab: rig.applet.publishedTabs.selected),
      "the document's text and title stay readable")
  }

  /// Catches the same through a link inside the scope.
  func testAnImageReadThroughALinkOutOfTheScopeKeepsItsPixelsFromAProgram() async throws {
    let rig = try rig()

    try FileManager.default.createSymbolicLink(
      atPath: rig.scope.appendingPathComponent("linked.png").path,
      withDestinationPath: "../outside/secret.png")
    try await open(rig, "doc.md", "![](linked.png)\n")

    let widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [5])
    XCTAssertEqual(rig.refusal(), .outsideReadScope)
  }

  /// Catches an image named by an absolute path being read after all, with nothing to refuse it.
  func testAnImageNamedByAnAbsolutePathIsNotRead() async throws {
    let rig = try rig()

    try await open(rig, "doc.md", "![](\(rig.outside.path)/secret.png)\n")

    let widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [0])
    XCTAssertNil(rig.refusal())
  }

  /// Catches a PDF page drawn from outside the scope and given to a program.
  func testAPDFPageFromOutsideTheScopeKeepsItsPixelsFromAProgram() async throws {
    let rig = try rig()

    try await open(rig, "doc.md", "![](../outside/secret.pdf)\n")

    let widths = await imageWidths(rig, count: 1)

    XCTAssertGreaterThan(widths.first ?? 0, 0, "the user still sees the page")
    XCTAssertEqual(rig.refusal(), .outsideReadScope)
  }

  /// Catches a refusal for a document whose images the scope holds, one that ends when the file
  /// that showed an outside image drops it, and one that follows the tab to another file.
  func testOnlyTheDocumentThatShowedAnOutsideImageIsRefused() async throws {
    let rig = try rig()

    try await open(rig, "clean.md", "![](inside.png)\n")

    var widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [3])
    XCTAssertNil(rig.refusal())

    try await open(rig, "doc.md", "![](../outside/secret.png)\n")
    widths = await imageWidths(rig, count: 1)
    XCTAssertEqual(widths, [5])

    try Data("no image now\n".utf8).write(to: rig.scope.appendingPathComponent("doc.md"))
    try await rendering(rig) { rig.applet.reload() }
    widths = await imageWidths(rig, count: 0)

    XCTAssertEqual(rig.refusal(), .outsideReadScope, "the path stays refused")

    try await open(rig, "other.md", "![](inside.png)\n")
    widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [3])
    XCTAssertNil(rig.refusal())
  }

  /// Catches a capture allowed before an image is read and taken after it.
  func testAnImageReadWhileThePageIsDrawnRefusesTheCapture() async throws {
    let rig = try rig()

    try await open(rig, "doc.md", "![](inside.png)\n")
    _ = await imageWidths(rig, count: 1)

    var finish: WebPageCapture.ImageDone?

    rig.applet.webCapture = Self.fakedSnapshot { finish = $0 }

    var result: CaptureResult?

    rig.applet.capture(CaptureRequest(target: .tab, caller: rig.program, scale: 1)) { result = $0 }

    XCTAssertNil(result, "the capture was allowed, and waits for the page")

    try Data("![](../outside/secret.png)\n".utf8)
      .write(to: rig.scope.appendingPathComponent("doc.md"))
    try await rendering(rig) { rig.applet.reload() }

    let widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [5])

    finish?(DocumentFixtures.redPixels(width: 8, height: 8))

    XCTAssertEqual(result?.errorValue?.reason, .outsideReadScope)
  }

  /// Catches a file that takes the document's place while the page is drawn hiding what was read
  /// for the document in the picture: an image from outside the scope, or the document's own file.
  func testADocumentReplacedWhileItsPageIsDrawnIsStillJudged() async throws {
    let rig = try rig()

    for (name, outsideImage) in [("image.md", true), ("text.md", false)] {
      try await open(rig, name, "![](inside.png)\n")
      _ = await imageWidths(rig, count: 1)

      let drawn = rig.scope.appendingPathComponent(name)
      let other = rig.scope.appendingPathComponent("other-" + name)

      try Data("words\n".utf8).write(to: other)

      var finish: WebPageCapture.ImageDone?
      var result: CaptureResult?

      rig.applet.webCapture = Self.fakedSnapshot { finish = $0 }
      rig.applet.capture(CaptureRequest(target: .tab, caller: rig.program, scale: 1)) {
        result = $0
      }

      XCTAssertNil(result, "the capture was allowed, and waits for the page")

      if outsideImage {
        rig.applet.selected.documentImages(at: [drawn.path]).note(-1)
      } else {
        rig.applet.selected.readTrail.note(descriptor: -1, for: [drawn.path])
      }

      try rig.applet.replaceSource(with: other, startDirectory: rig.scope.path)

      let replaced = await Harness.eventually {
        rig.applet.selected.record.path == other.path
          && rig.applet.content.markdownView?.isRendered == true
      }

      XCTAssertTrue(replaced)

      finish?(DocumentFixtures.redPixels(width: 8, height: 8))

      XCTAssertEqual(result?.errorValue?.reason, .outsideReadScope, name)
    }
  }

  /// Catches an image the system names no path for being given to a program. No file can be made
  /// to have none, so a closed descriptor stands for one.
  func testAnImageTheSystemNamesNoPathForKeepsItsPixelsFromAProgram() async throws {
    let rig = try rig()

    try await open(rig, "doc.md", "words\n")

    XCTAssertNil(rig.refusal())

    rig.applet.selected.documentImages(at: [rig.scope.appendingPathComponent("doc.md").path]).note(
      -1)

    XCTAssertEqual(rig.refusal(), .outsideReadScope)
  }

  /// Catches an image resolved against a folder that was swapped for a link after the document was
  /// read. The folder is looked up again by name for each image, so a later request goes through
  /// the link, and the file it opens is what a program is judged by.
  func testAFolderSwappedForALinkAfterTheReadTellsAProgramNoImage() async throws {
    let rig = try rig()
    let folder = rig.scope.appendingPathComponent("talk", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Pixels.png(width: 3).write(to: folder.appendingPathComponent("secret.png"))
    try await open(rig, "talk/doc.md", "words\n")
    _ = await imageWidths(rig, count: 0)

    XCTAssertNil(rig.refusal())

    try FileManager.default.moveItem(at: folder, to: rig.scope.appendingPathComponent("moved"))
    try FileManager.default.createSymbolicLink(
      atPath: folder.path, withDestinationPath: "../outside")

    _ = await rig.applet.content.markdownView?.run(
      "const i = document.createElement('img'); "
        + "i.src = 'uniterm-markdown://app/image?p=secret.png'; "
        + "document.body.appendChild(i); return true")

    let widths = await imageWidths(rig, count: 1)

    XCTAssertEqual(widths, [5], "the image came through the link")
    XCTAssertEqual(rig.refusal(), .outsideReadScope)
  }
}
