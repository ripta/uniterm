import AppKit
import AppletKit
import AppletTestSupport
import DocumentTestSupport
import XCTest

@testable import SourceAccess
@testable import TextViewerApplet
@testable import TextViewerModel

/// What the page says about one image once it has finished loading or failing.
private struct Shown: Equatable {
  var source: String?
  var width: Double
  var height: Double
}

/// A PDF page reference through `show-markdown`, as a controller reaches it: dispatch hands the
/// viewer a grant on the run's input folder, and the page asks the viewer's scheme for each page.
/// Each test names the regression it catches. They run the real helper that SwiftPM builds, so a
/// page is drawn by the process that draws it in the app.
@MainActor
final class PDFPageReferenceTests: XCTestCase {
  private let projector = NSSize(width: 1280, height: 720)

  private struct Disk {
    let base: String

    var grant: String { base + "/grant" }
    var deck: String { grant + "/deck" }
    var outside: String { base + "/outside" }
    var home: String { base + "/home" }

    func input(opener: ImageFolderOpener? = nil) -> AppletInputFolder {
      AppletInputFolder(
        folder: grant, comparison: .exact, protected: ProtectedLocations(home: home),
        lookup: diskImageFolderLookup, opener: opener)
    }
  }

  private func canonical(_ path: String) -> String {
    guard let pointer = realpath(path, nil) else { return path }

    defer { free(pointer) }

    return String(cString: pointer)
  }

  private func disk() throws -> Disk {
    let scratch = try Scratch(self)
    let disk = Disk(base: canonical(scratch.url.path))
    let manager = FileManager.default

    for name in ["grant/deck", "outside", "home"] {
      try manager.createDirectory(atPath: disk.base + "/" + name, withIntermediateDirectories: true)
    }

    let talk = DocumentFixtures.pdf(pages: ["one", "two", "three"])

    func put(_ data: Data, _ path: String) throws {
      try data.write(to: URL(fileURLWithPath: path))
    }

    try put(talk, disk.deck + "/talk.pdf")
    try put(talk, disk.deck + "/Upper.PDF")
    try put(talk, disk.deck + "/my deck (1) #2 %x.pdf")
    try put(talk, disk.grant + "/top.pdf")
    try put(talk, disk.outside + "/out.pdf")
    try put(Data("not a pdf at all".utf8), disk.deck + "/bad.pdf")
    try put(DocumentFixtures.lockedPDF(), disk.deck + "/locked.pdf")
    try put(DocumentFixtures.fault("slow:20000"), disk.deck + "/slow.pdf")
    try put(DocumentFixtures.fault("spin"), disk.deck + "/spin.pdf")
    try put(Pixels.png(width: 5), disk.deck + "/a.png")

    try manager.createSymbolicLink(
      atPath: disk.deck + "/escape.pdf", withDestinationPath: disk.outside + "/out.pdf")

    return disk
  }

  private func rig(
    _ disk: Disk, limits: TextViewerLimits = .standard, input: AppletInputFolder? = nil
  ) -> RemoteRig {
    let rig = RemoteRig(
      applet: Harness.applet(settings: Harness.settings(limits: limits)), size: projector)

    rig.inputFolder = input ?? disk.input()

    return rig
  }

  /// Waits for every image to finish loading or failing, then reads what each one shows.
  private func settled(_ rig: RemoteRig) async -> [Shown] {
    let body = """
      const images = Array.from(document.querySelectorAll('img'));

      await Promise.all(images.map(function (image) {
        if (image.complete) return 0;

        return new Promise(function (resolve) {
          image.addEventListener('load', resolve, { once: true });
          image.addEventListener('error', resolve, { once: true });
        });
      }));

      await new Promise(function (resolve) { setTimeout(resolve, 0); });

      return images.map(function (image) {
        return { source: image.getAttribute('src'), width: image.naturalWidth,
                 height: image.naturalHeight };
      });
      """

    guard let rows = await rig.applet.content.markdownView?.run(body) as? [[String: Any]] else {
      XCTFail("the page gave no images")

      return []
    }

    return rows.map {
      Shown(
        source: $0["source"] as? String, width: ($0["width"] as? NSNumber)?.doubleValue ?? -1,
        height: ($0["height"] as? NSNumber)?.doubleValue ?? -1)
    }
  }

  private func isAltText(_ shown: Shown) -> Bool {
    shown.width == 0
  }

  private func waitForDraw(_ rig: RemoteRig) async -> pid_t? {
    _ = await Harness.eventually { !rig.applet.pageDrawer.activeProcessIDs.isEmpty }

    return rig.applet.pageDrawer.activeProcessIDs.first
  }

  /// A cancelled draw's helper is killed first. The drawer forgets it only once the draw resumes on
  /// the main actor, which a busy machine can delay past the process's end.
  private func waitUntilForgotten(_ pid: pid_t, in rig: RemoteRig) async -> Bool {
    await Harness.eventually { !rig.applet.pageDrawer.activeProcessIDs.contains(pid) }
  }

  // MARK: Showing

  /// Catches a page reference that does not draw. Page 2 of a letter-size PDF loads as a bitmap that
  /// WebKit decodes, in the page's shape, and the helper drew it.
  func testAPageReferenceShowsThatPage() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![page](talk.pdf#page=2)", base: disk.deck)

    let images = await settled(rig)
    let shown = try XCTUnwrap(images.first)

    XCTAssertGreaterThan(shown.width, 0, "WebKit did not decode the page's bitmap")
    XCTAssertEqual(shown.width / shown.height, 612.0 / 792.0, accuracy: 0.02)
    XCTAssertTrue(shown.source?.contains("&page=2&") == true, "\(String(describing: shown.source))")
    XCTAssertEqual(rig.applet.pageDrawer.helperStarts, 1)
  }

  /// Catches a page that is never asked for at the pane's backing size. The slide pane is 1280 by
  /// 720 points, so the box asked for is that times the display scale, and the page fills its
  /// height.
  func testThePageIsDrawnAtThePanesBackingSize() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![page](talk.pdf)", base: disk.deck)

    let shownFound = await settled(rig).first
    let shown = try XCTUnwrap(shownFound)
    let scale = Double(rig.window.backingScaleFactor)

    XCTAssertEqual(shown.height, 720 * scale, accuracy: 4 * scale)
  }

  /// Catches a page requested at a standby view's size. A second slide renders in the standby page
  /// before it takes the pane, and its page reference must still ask for the pane's size, and not a
  /// 1 by 1 box from a page that had no size yet. The drawn page fills the pane's height.
  func testAPageRenderedInTheStandbyViewIsDrawnAtThePanesSize() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("# First", base: disk.deck)
    await rig.showSlide("![](talk.pdf#page=2)", base: disk.deck)

    let found = await settled(rig).first
    let shown = try XCTUnwrap(found)
    let scale = Double(rig.window.backingScaleFactor)

    XCTAssertGreaterThan(shown.height, 100, "the page was drawn at a standby size")
    XCTAssertEqual(shown.height, 720 * scale, accuracy: 4 * scale)
  }

  /// Catches a PDF named with no fragment that shows nothing, and an image of another type that
  /// reads a fragment it should ignore. No fragment is page 1, and a PNG keeps its own bytes.
  func testNoFragmentIsPageOneAndAPNGIgnoresTheFragment() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](talk.pdf)\n\n![](a.png#page=3)", base: disk.deck)

    let images = await settled(rig)

    XCTAssertEqual(images.count, 2)
    XCTAssertTrue(images[0].source?.contains("&page=1&") == true)
    XCTAssertGreaterThan(images[0].width, 5)
    XCTAssertEqual(images[1].width, 5)
    XCTAssertFalse(images[1].source?.contains("page=") == true)
  }

  /// Catches a name ending in `.PDF`, in any case, that the page takes for a PNG-style image. The
  /// command treats it as a PDF, so the viewer does too. A name with spaces, parentheses, `#`, and
  /// `%` loads once the deck escapes it.
  func testAnyCaseAndAnEscapedFileNameLoad() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide(
      "![](Upper.PDF#page=1)\n\n![](my%20deck%20(1)%20%232%20%25x.pdf#page=3)", base: disk.deck)

    let images = await settled(rig)

    XCTAssertEqual(images.count, 2)
    XCTAssertGreaterThan(images[0].width, 0)
    XCTAssertGreaterThan(images[1].width, 0)
  }

  /// Catches an open parameter in the wrong place. The `page` key counts wherever it sits, and
  /// other keys are ignored.
  func testThePageKeyCountsWhereverItSits() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide(
      "![](talk.pdf#zoom=50&page=3)\n\n![](talk.pdf#page=3&zoom=50)\n\n![](talk.pdf#nameddest=x)",
      base: disk.deck)

    let images = await settled(rig)

    XCTAssertEqual(images.count, 3)
    XCTAssertTrue(images[0].source?.contains("&page=3&") == true)
    XCTAssertTrue(images[1].source?.contains("&page=3&") == true)
    XCTAssertTrue(images[2].source?.contains("&page=1&") == true)
    XCTAssertTrue(images.allSatisfy { $0.width > 0 })
  }

  // MARK: Alt text

  /// Catches a reference that has a page to show and shows alt text, or one with none that shows a
  /// page. A page that is zero, not a number, signed, or out of range, a PDF that does not parse,
  /// a locked PDF, a missing file, and a PDF that leaves the deck's grant all look like a missing
  /// image, as an image that cannot load does.
  func testEveryReferenceThatCannotShowAPageShowsAltText() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    let names = [
      "talk.pdf#page=0", "talk.pdf#page=abc", "talk.pdf#page=-1", "talk.pdf#page=",
      "talk.pdf#page=9",
      "bad.pdf", "locked.pdf", "missing.pdf", "escape.pdf", "../../outside/out.pdf",
    ]

    await rig.showSlide(
      names.map { "![pic](\($0))" }.joined(separator: "\n\n") + "\n\n![pic](talk.pdf#page=1)",
      base: disk.deck)

    let images = await settled(rig)

    XCTAssertEqual(images.count, names.count + 1)

    for (name, shown) in zip(names, images) {
      XCTAssertTrue(isAltText(shown), "\(name) drew a page")
      XCTAssertNil(shown.source, name)
    }

    XCTAssertGreaterThan(images.last?.width ?? 0, 0, "the good page did not load")
  }

  /// Catches a PDF re-exported mid-rehearsal with fewer pages that serves a stale page, or another
  /// file's page, past its end. Page 3 draws from the three-page file. After the file is replaced
  /// by a one-page file, page 3 shows alt text and page 1 shows the new file's page, which has the
  /// new file's shape.
  func testAFileSwappedBetweenTwoDrawsServesNothingPastItsEnd() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](talk.pdf#page=3)", base: disk.deck)

    let first = await settled(rig)
    let before = try XCTUnwrap(first.first)

    XCTAssertGreaterThan(before.width, 0, "the first draw did not load")

    try DocumentFixtures.pdfWithPageSizes([(width: 300, height: 150)])
      .write(to: URL(fileURLWithPath: disk.deck + "/talk.pdf"))

    await rig.showSlide("![](talk.pdf#page=3)\n\n![](talk.pdf#page=1)", base: disk.deck)

    let after = await settled(rig)

    XCTAssertEqual(after.count, 2)
    XCTAssertTrue(isAltText(after[0]), "a page past the new end drew something")
    XCTAssertNil(after[0].source)
    XCTAssertGreaterThan(after[1].width, 0)
    XCTAssertEqual(after[1].width / after[1].height, 2.0, accuracy: 0.05)
  }

  /// Catches the grant's reach for a page. A PDF one level above the base folder but inside the
  /// grant loads, and one outside the grant does not, as for any slide image.
  func testAPDFAboveTheBaseFolderLoadsOnlyInsideTheGrant() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](../top.pdf)\n\n![](../../outside/out.pdf)", base: disk.deck)

    let images = await settled(rig)

    XCTAssertGreaterThan(images[0].width, 0)
    XCTAssertTrue(isAltText(images[1]))
  }

  /// Catches a PDF in inline Markdown that has a folder to read from. Markdown a program sent with
  /// no base folder names no PDF, and the page never asks the host for one.
  func testInlineMarkdownWithNoFolderNamesNoPDF() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    let handle = try await rig.requireHandle(
      rig.send(
        "show-markdown", .object(["text": .string("![](/talk.pdf)\n\n![](talk.pdf#page=1)")])))

    _ = await rig.waited(handle)

    let images = await settled(rig)

    XCTAssertEqual(images.map(\.source), [nil, nil])
    XCTAssertEqual(rig.applet.pageDrawer.helperStarts, 0)
  }

  /// Catches a `notes:` comment beside a page reference that shows on the slide.
  func testANotesCommentBesideAPageDoesNotShow() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide(
      "# Title\n\n![](talk.pdf#page=1)\n\n<!-- notes: SECRETWORDS -->\n\n<!--um-notes-->",
      base: disk.deck)

    _ = await settled(rig)

    let text = await rig.pageText()

    XCTAssertTrue(text.contains("Title"))
    XCTAssertFalse(text.contains("SECRETWORDS"))
    XCTAssertFalse(text.contains("um-notes"))
  }

  // MARK: Helpers end with their slide

  /// Catches a load reply that waits on a page. The helper holds the page for twenty seconds, and
  /// the slide still loads. A new slide then ends that helper, and the draw is not answered with a
  /// 404 that would strip the source for good.
  func testTheLoadNeverWaitsOnAPageAndANewSlideEndsItsHelper() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    let handle = await rig.showSlide("![](slow.pdf#page=1)", base: disk.deck)

    XCTAssertNotNil(handle, "the load reply waited for the page")

    let pidFound = await waitForDraw(rig)
    let pid = try XCTUnwrap(pidFound)

    await rig.showSlide("# Next", base: disk.deck)

    let ended = await Harness.eventually { !Harness.isAlive(pid) }

    XCTAssertTrue(ended, "a step left the old slide's helper running")

    let forgotten = await waitUntilForgotten(pid, in: rig)

    XCTAssertTrue(forgotten, "the drawer still counts the ended helper")
    XCTAssertEqual(rig.applet.pageDrawer.activeProcessIDs, [])
  }

  /// Catches a reload that leaves the old page's helper running. Nothing cancels the draws by hand.
  /// The reload alone must end the first helper, and the page asks for its image again.
  func testAReloadEndsTheOldPagesHelper() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](slow.pdf#page=1)", base: disk.deck)

    let firstFound = await waitForDraw(rig)
    let first = try XCTUnwrap(firstFound)

    try await reload(rig)

    let ended = await Harness.eventually { !Harness.isAlive(first) }

    XCTAssertTrue(ended, "a reload left the old helper running")

    let forgotten = await waitUntilForgotten(first, in: rig)

    XCTAssertTrue(forgotten, "the drawer still counts the ended helper")
    XCTAssertLessThanOrEqual(rig.applet.pageDrawer.activeProcessIDs.count, 1)
  }

  /// Catches a closing pane that leaves a helper running for a page nobody shows.
  func testAClosingPaneEndsItsHelper() async throws {
    let disk = try disk()
    let rig = rig(disk)

    await rig.showSlide("![](slow.pdf#page=1)", base: disk.deck)

    let pidFound = await waitForDraw(rig)
    let pid = try XCTUnwrap(pidFound)

    rig.applet.close()

    let closed = await Harness.eventually { !Harness.isAlive(pid) }

    XCTAssertTrue(closed, "closing the pane left the helper running")
  }

  /// Catches draws that stay counted after they are cancelled by hand.
  func testCancellingTheDrawsEndsTheHelperAndClearsTheCount() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](slow.pdf#page=1)", base: disk.deck)

    let pidFound = await waitForDraw(rig)
    let pid = try XCTUnwrap(pidFound)
    let view = try XCTUnwrap(rig.applet.content.markdownView)

    view.scheme.cancelDraws()

    let cancelled = await Harness.eventually { !Harness.isAlive(pid) }

    XCTAssertTrue(cancelled)
    XCTAssertEqual(view.scheme.pendingDraws, 0)
  }

  private func reload(_ rig: RemoteRig) async throws {
    let view = try XCTUnwrap(rig.applet.content.markdownView)
    let before = view.generation

    rig.applet.reload()

    let rendered = await Harness.eventually {
      guard let current = rig.applet.content.markdownView else { return false }

      return current.generation > before && current.isRendered
    }

    XCTAssertTrue(rendered, "the reload never rendered")
  }

  /// Catches a web content process that ends and leaves its page's helper running.
  func testAWebContentProcessThatEndsEndsItsHelper() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](slow.pdf#page=1)", base: disk.deck)

    let pidFound = await waitForDraw(rig)
    let pid = try XCTUnwrap(pidFound)
    let view = try XCTUnwrap(rig.applet.content.markdownView)

    view.webViewWebContentProcessDidTerminate(view.webView)

    let ended = await Harness.eventually { !Harness.isAlive(pid) }

    XCTAssertTrue(ended)
  }

  /// Catches a draw that is answered with a 404 when it was only cancelled. The page strips the
  /// source of a failed slide image for good, so a cancelled draw gets no answer, and the image
  /// keeps its source.
  func testACancelledDrawIsNotAnswered() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](slow.pdf#page=1)", base: disk.deck)

    let pidFound = await waitForDraw(rig)
    let pid = try XCTUnwrap(pidFound)
    let view = try XCTUnwrap(rig.applet.content.markdownView)

    view.scheme.cancelDraws()

    _ = await Harness.eventually { !Harness.isAlive(pid) }

    for _ in 0..<50 { await Task.yield() }

    let kept = await view.run("return document.querySelector('img').hasAttribute('src')")

    XCTAssertEqual(kept as? Bool, true, "a cancelled draw was answered, so the page dropped it")
  }

  /// Catches rapid stepping that runs more helpers than the stated limit. Five pages are asked for
  /// at once, held in the helper, and no more than two run. The next slide then shares the limit
  /// with the page it replaces, and never has four.
  func testRapidSteppingKeepsAtMostTwoHelpersAcrossBothPages() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    let five = (1...5).map { "![](slow.pdf#page=\($0))" }.joined(separator: "\n\n")

    await rig.showSlide(five, base: disk.deck)

    let drawer = rig.applet.pageDrawer

    let saturated = await Harness.eventually { drawer.limiter.running == 2 }

    XCTAssertTrue(saturated)
    XCTAssertEqual(drawer.limiter.limit, 2)

    await rig.showSlide(five, base: disk.deck)

    let again = await Harness.eventually {
      drawer.limiter.running == 2 && drawer.limiter.waiting > 0
    }

    XCTAssertTrue(again)
    XCTAssertLessThanOrEqual(drawer.limiter.peak, 2, "more than two helpers ran at once")
    XCTAssertLessThanOrEqual(drawer.activeProcessIDs.count, 2)
  }

  /// Catches a page draw that is left running past the time bound. A helper that spins on a page
  /// ends at the bound, and the image is alt text, with the pane running.
  func testAHelperThatSpinsOnAPageEndsAtTheTimeBound() async throws {
    let disk = try disk()
    var limits = TextViewerLimits.standard
    limits.decodeTimeBound = .milliseconds(400)

    let rig = rig(disk, limits: limits)
    defer { rig.applet.close() }

    await rig.showSlide("![](spin.pdf#page=1)\n\n![](talk.pdf)", base: disk.deck)

    let images = await settled(rig)

    XCTAssertTrue(isAltText(images[0]))
    XCTAssertGreaterThan(images[1].width, 0)
  }

  // MARK: The grant ends

  /// Catches a page read after Revoke. After the run's grant ends, a reload reads no page and
  /// starts no helper, and the slide keeps its style.
  func testAfterRevokeTheNextStepReadsNoPage() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](talk.pdf#page=1)", base: disk.deck)

    let first = await settled(rig)

    XCTAssertGreaterThan(first[0].width, 0)
    XCTAssertEqual(rig.applet.pageDrawer.helperStarts, 1)

    rig.live = false

    try await reload(rig)

    let ended = await settled(rig)

    XCTAssertTrue(isAltText(ended[0]))
    XCTAssertEqual(rig.applet.pageDrawer.helperStarts, 1, "a helper started after Revoke")
    XCTAssertTrue(rig.applet.showsSlide)
  }

  /// Catches a page drawn from a file that was opened before the grant ended. The open is held and
  /// then returns a real PDF, the run's authority ends before it does, and no helper starts.
  func testAnOpenInFlightWhenTheGrantEndsStartsNoHelper() async throws {
    let disk = try disk()
    let gate = Gate()
    let path = disk.deck + "/talk.pdf"
    let opener: ImageFolderOpener = { _ in
      await gate.wait()

      let descriptor = open(path, O_RDONLY)

      return descriptor >= 0 ? GrantedFile(descriptor: descriptor, size: 100) : nil
    }

    let rig = rig(disk, input: disk.input(opener: opener))
    defer { rig.applet.close() }

    await rig.showSlide("![](talk.pdf#page=1)", base: disk.deck)

    let held = await Harness.eventually { gate.waiting == 1 }

    XCTAssertTrue(held)

    rig.live = false
    gate.open()

    let images = await settled(rig)

    XCTAssertTrue(isAltText(images[0]), "a page showed from a file opened after Revoke")
    XCTAssertEqual(rig.applet.pageDrawer.helperStarts, 0)
  }

  /// Catches a draw that finishes after the grant ended and still shows its page. The helper holds
  /// a real page for a moment, the run's authority ends while it draws, and the draw runs to its
  /// end and is dropped.
  func testADrawInFlightWhenTheGrantEndsShowsNothing() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    try DocumentFixtures.slowPDF(milliseconds: 700).write(
      to: URL(fileURLWithPath: disk.deck + "/held.pdf"))

    await rig.showSlide("![](held.pdf)", base: disk.deck)

    let pid = await waitForDraw(rig)

    XCTAssertNotNil(pid, "no helper started")

    rig.live = false

    let images = await settled(rig)

    XCTAssertTrue(isAltText(images[0]), "a page showed after Revoke")
    XCTAssertEqual(rig.applet.pageDrawer.helperStarts, 1)
  }

  /// Catches a draw of the same file that works with a live grant, so the test above fails only for
  /// the grant. The held page shows when nothing ends the run.
  func testTheHeldPageShowsWhenTheGrantHolds() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    try DocumentFixtures.slowPDF(milliseconds: 300).write(
      to: URL(fileURLWithPath: disk.deck + "/held.pdf"))

    await rig.showSlide("![](held.pdf)", base: disk.deck)

    let images = await settled(rig)

    XCTAssertGreaterThan(images[0].width, 0)
  }

  // MARK: A display change

  /// Catches a page that stays at the size it first drew at. A move to a display of another scale,
  /// stood in for through the page's seam, draws the page again at the new size, and the old pixels
  /// stay until the new ones load.
  func testADisplayChangeDrawsThePageAgainAtTheNewSize() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](talk.pdf#page=1)", base: disk.deck)

    let beforeFound = await settled(rig).first
    let before = try XCTUnwrap(beforeFound)
    let view = try XCTUnwrap(rig.applet.content.markdownView)

    _ = await view.run(
      "window.umViewer.display.scale = function () { return 3; }; window.umViewer.displayChanged();"
    )

    let changed = await waitFor(rig) { $0.source != before.source && $0.width > before.width }

    XCTAssertTrue(changed, "the page was not drawn again at the new scale")
  }

  /// Catches a resize that never redraws. Resizing the pane, with the display unchanged, asks for
  /// the page again at the new size once the resize settles.
  func testAResizeDrawsThePageAgain() async throws {
    let disk = try disk()
    let rig = rig(disk)
    defer { rig.applet.close() }

    await rig.showSlide("![](talk.pdf#page=1)", base: disk.deck)

    let beforeFound = await settled(rig).first
    let before = try XCTUnwrap(beforeFound)

    rig.window.setContentSize(NSSize(width: 1280, height: 400))
    rig.window.contentView?.layoutSubtreeIfNeeded()

    let changed = await waitFor(rig) { $0.source != before.source && $0.width > 0 }

    XCTAssertTrue(changed, "a resize did not draw the page again")
  }

  // MARK: The limiter

  /// Catches a limiter that runs more than its limit, serves the line out of order, or keeps a
  /// cancelled waiter in it. With a limit of 2, five asks leave two running and three waiting. A
  /// waiter that is cancelled leaves the line and takes no turn, and the rest are served in order.
  func testTheLimiterServesInOrderAndACancelledWaiterLeavesTheLine() async {
    let limiter = PageDrawLimiter(limit: 2)
    var order: [Int] = []

    let one = await limiter.acquire()
    let two = await limiter.acquire()

    XCTAssertTrue(one && two)

    let tasks = (3...5).map { number in
      Task { @MainActor in
        let turn = await limiter.acquire()

        if turn { order.append(number) }

        return turn
      }
    }

    let queued = await Harness.eventually { limiter.waiting == 3 }

    XCTAssertTrue(queued)
    XCTAssertEqual(limiter.running, 2)

    tasks[1].cancel()

    let left = await Harness.eventually { limiter.waiting == 2 }

    XCTAssertTrue(left, "a cancelled waiter stayed in the line")

    let cancelled = await tasks[1].value

    XCTAssertFalse(cancelled)

    limiter.release()

    let first = await tasks[0].value

    XCTAssertTrue(first)

    limiter.release()

    let last = await tasks[2].value

    XCTAssertTrue(last)
    XCTAssertEqual(order, [3, 5])
    XCTAssertEqual(limiter.peak, 2)
    XCTAssertEqual(limiter.running, 2)
  }

  private func waitFor(_ rig: RemoteRig, _ condition: @escaping (Shown) -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)

    while ContinuousClock.now < deadline {
      let body = """
        const image = document.querySelector('img');

        return { source: image.getAttribute('src'), width: image.naturalWidth,
                 height: image.naturalHeight };
        """

      if let row = await rig.applet.content.markdownView?.run(body) as? [String: Any] {
        let shown = Shown(
          source: row["source"] as? String, width: (row["width"] as? NSNumber)?.doubleValue ?? 0,
          height: (row["height"] as? NSNumber)?.doubleValue ?? 0)

        if condition(shown) { return true }
      }

      try? await Task.sleep(for: .milliseconds(25))
    }

    return false
  }
}

/// Holds a caller until a test opens it.
private final class Gate: @unchecked Sendable {
  private let lock = NSLock()
  private var held: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false

  var waiting: Int { lock.withLock { held.count } }

  func wait() async {
    await withCheckedContinuation { continuation in
      let passes = lock.withLock { () -> Bool in
        if isOpen { return true }

        held.append(continuation)

        return false
      }

      if passes { continuation.resume() }
    }
  }

  func open() {
    let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      isOpen = true

      defer { held = [] }

      return held
    }

    for continuation in waiting { continuation.resume() }
  }
}
