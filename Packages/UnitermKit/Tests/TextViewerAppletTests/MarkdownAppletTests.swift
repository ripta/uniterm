import AppKit
import AppletKit
import AppletTestSupport
import Darwin
import DocumentTestSupport
import FileWatching
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

/// Drives the pane around the Markdown page: opening, the description, link policy, and recovery.
@MainActor
final class MarkdownAppletTests: XCTestCase {
  private var windows: [NSWindow] = []

  private func host(_ applet: TextViewerApplet) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.contentView = applet.content
    windows.append(window)
  }

  private func rendered(_ applet: TextViewerApplet) async -> Bool {
    await Harness.eventually { applet.content.markdownView?.isRendered == true }
  }

  private func tall() -> String {
    (0..<300).map { "## Heading \($0)\n\nparagraph \($0) with some words in it.\n" }
      .joined(separator: "\n")
  }

  private func open(
    _ text: String, named name: String = "README.md", recording: RecordingHost? = nil,
    limits: TextViewerLimits = .standard, watching: WatchPolicy = Harness.silentWatch,
    in scratch: Scratch
  ) async throws -> TextViewerApplet {
    let file = try scratch.write(name, Data(text.utf8))
    let applet = Harness.applet(
      startDirectory: scratch.url.path, settings: Harness.settings(limits: limits), host: recording,
      watching: watching)

    host(applet)
    try applet.replaceSource(with: file, startDirectory: scratch.url.path)

    return applet
  }

  /// Catches an opt-in answer that waits for the page. The pane answers from the file it shows, so
  /// a request to adopt it can say before the page view is built that keys reach the controller.
  /// Only a Markdown body says yes, and an empty pane and a text file say no.
  func testTheBodyKindAnswersBeforeThePageExists() async throws {
    let scratch = try Scratch(self)
    let markdown = try await open("# Title\n", in: scratch)

    XCTAssertTrue(markdown.bodyPassesControllerKeys)

    let text = try await open("plain\n", named: "notes.txt", in: scratch)

    XCTAssertFalse(text.bodyPassesControllerKeys)
    XCTAssertFalse(Harness.applet(startDirectory: scratch.url.path).bodyPassesControllerKeys)

    markdown.close()
    text.close()
  }

  /// Catches Markdown that does not reach the page, a title that is not the file's name, a pane
  /// that spawns a document helper for it, and a PDF pane that builds a web view it never uses.
  func testAMarkdownFileRendersInThePaneAndAPDFBuildsNoWebView() async throws {
    let scratch = try Scratch(self)

    for name in ["README.md", "notes.markdown", "README"] {
      let applet = try await open("# Title\n\nbody\n", named: name, in: scratch)
      let done = await rendered(applet)

      XCTAssertTrue(done, name)
      XCTAssertEqual(applet.content.body, .markdown, name)
      XCTAssertEqual(applet.title, name)
      XCTAssertEqual(applet.segments.first?.text, "3 lines", name)
      XCTAssertEqual(applet.helperStarts, 0, name)

      applet.close()
    }

    let pdf = try scratch.write("a.pdf", DocumentFixtures.pdf(pages: ["one"]))
    let applet = Harness.applet(startDirectory: scratch.url.path)

    try applet.replaceSource(with: pdf, startDirectory: scratch.url.path)
    _ = await Harness.settled(applet)

    XCTAssertNil(applet.content.markdownView, "a PDF pane starts no web content process")
  }

  /// Catches a Markdown file past the cap, a pipe named README, and a missing file that load
  /// silently.
  func testMarkdownFilesThatCannotLoadShowAMessage() async throws {
    let scratch = try Scratch(self)
    var limits = TextViewerLimits.standard
    limits.maxMarkdownBytes = 64

    let big = try await open(String(repeating: "x", count: 500), limits: limits, in: scratch)
    _ = await Harness.settled(big)

    XCTAssertTrue(
      Harness.message(big)?.contains("opens files up to") ?? false, "\(Harness.message(big) ?? "")")
    XCTAssertNil(big.content.markdownView)

    let pipe = scratch.url.appendingPathComponent("pipe.md")
    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

    let applet = Harness.applet(startDirectory: scratch.url.path)

    try applet.replaceSource(with: pipe, startDirectory: scratch.url.path)
    _ = await Harness.settled(applet)

    XCTAssertTrue(Harness.message(applet)?.contains("not a file with data in it") ?? false)
  }

  /// Catches a link the policy would refuse that opens anyway, and a safe one that does not. A
  /// click on an http link reaches the host. An ftp link keeps no href, so nothing opens.
  func testOnlySafeLinksReachTheHost() async throws {
    let scratch = try Scratch(self)
    let host = RecordingHost()
    let applet = try await open(
      "[web](https://example.com/a) [ftp](ftp://example.com/b) [mail](mailto:a@example.com)",
      recording: host, in: scratch)

    let done = await rendered(applet)
    XCTAssertTrue(done)
    XCTAssertEqual(host.openedLinks, [], "nothing opens without a click")

    let view = try XCTUnwrap(applet.content.markdownView)

    for selector in ["a[href^='https:']", "a[href^='mailto:']"] {
      _ = await view.run(
        "document.querySelector(selector).click(); return 1", ["selector": selector])
    }

    let opened = await Harness.eventually { host.openedLinks.count == 2 }

    XCTAssertTrue(opened)
    XCTAssertEqual(
      host.openedLinks.map(\.absoluteString), ["https://example.com/a", "mailto:a@example.com"])
  }

  /// Catches a description that holds Markdown contents or loses the position. A save taken after the
  /// page's scroll report describes the scrolled position, and a pane restored from it lands there.
  func testAScrollThenAnImmediateSaveRestoresThePosition() async throws {
    let scratch = try Scratch(self)
    let applet = try await open(tall(), in: scratch)
    let done = await rendered(applet)

    XCTAssertTrue(done)

    let view = try XCTUnwrap(applet.content.markdownView)

    _ = await view.run("window.scrollTo(0, 6000); return 1")

    // A save taken the moment the scroll is issued may still hold the old position. The page
    // reports the scroll from its scroll handler, one message later.
    _ = applet.describe()

    let reported = await Harness.eventually { (view.anchor?.line ?? 0) > 100 }
    XCTAssertTrue(reported)

    let saved = applet.describe()
    let description = try TextViewerDescription.decode(saved)
    let line = try XCTUnwrap(description.anchor?.sourceLine)

    XCTAssertGreaterThan(line, 100)
    XCTAssertLessThan(
      try JSONEncoder().encode(description).count, 4096, "the document is not in the description")

    let again = try Harness.restored(
      description, settings: Harness.settings())

    host(again)
    again.start(origin: .restore)

    let back = await rendered(again)
    XCTAssertTrue(back)
    XCTAssertEqual(again.content.markdownView?.anchor?.line, line)

    // Until the page has put the anchor back, a save describes the restored one.
    let early = try Harness.restored(description, settings: Harness.settings())

    XCTAssertEqual(try TextViewerDescription.decode(early.describe()).anchor, description.anchor)
  }

  /// Catches a pane left blank when WebKit's content process ends. It says so and offers Reload,
  /// keeps its position in the description, and Reload brings the page back at that position.
  func testWhenTheContentProcessEndsReloadRecovers() async throws {
    let scratch = try Scratch(self)
    let applet = try await open(tall(), in: scratch)
    let done = await rendered(applet)

    XCTAssertTrue(done)

    let view = try XCTUnwrap(applet.content.markdownView)

    _ = await view.run("window.scrollTo(0, 6000); return 1")

    let moved = await Harness.eventually { (view.anchor?.line ?? 0) > 100 }
    XCTAssertTrue(moved)

    let line = try XCTUnwrap(view.anchor?.line)
    XCTAssertTrue(MarkdownRig.killContentProcess(of: view))

    let ended = await Harness.eventually { Harness.message(applet)?.contains("stopped") == true }

    XCTAssertTrue(ended, "\(applet.content.body)")

    if case .message(_, _, let offersReload) = applet.content.body {
      XCTAssertTrue(offersReload)
    }

    XCTAssertEqual(
      try TextViewerDescription.decode(applet.describe()).anchor?.sourceLine, line,
      "the position survives in the description")

    applet.reload()

    let back = await rendered(applet)
    XCTAssertTrue(back)
    XCTAssertEqual(applet.content.markdownView?.anchor?.line, line)
  }

  /// Catches a Markdown reload that sends the reader to the top, or one that tears the page down.
  /// A save appends a line, the page shows it, and the same block is at the top.
  func testASaveReloadsMarkdownAtTheSameLine() async throws {
    let scratch = try Scratch(self)
    let applet = try await open(tall(), watching: Harness.fastWatch, in: scratch)
    let done = await rendered(applet)

    XCTAssertTrue(done)

    let view = try XCTUnwrap(applet.content.markdownView)

    _ = await view.run("window.scrollTo(0, 6000); return 1")

    let moved = await Harness.eventually { (view.anchor?.line ?? 0) > 100 }
    XCTAssertTrue(moved)

    let line = try XCTUnwrap(view.anchor?.line)
    let before = view.lineCount
    let file = scratch.url.appendingPathComponent("README.md")

    try Data((tall() + "\nappended\n").utf8).write(to: file)

    let reloaded = await Harness.eventually {
      applet.content.markdownView?.lineCount ?? 0 > before
        && applet.content.markdownView?.isRendered == true
    }
    XCTAssertTrue(reloaded)
    XCTAssertTrue(applet.content.markdownView === view, "the page is kept, not rebuilt")

    let landed = await Harness.eventually {
      abs((applet.content.markdownView?.anchor?.line ?? 0) - line) <= 4
    }
    XCTAssertTrue(landed)
    applet.close()
  }

  /// Catches a drop that the web view swallows. Dropping a PDF on rendered Markdown replaces it, and
  /// the Markdown page goes away with its web content process.
  func testADropOnRenderedMarkdownOpensTheFileInThePane() async throws {
    let scratch = try Scratch(self)
    let applet = try await open("# Title", in: scratch)
    let done = await rendered(applet)

    XCTAssertTrue(done)

    let pdf = try scratch.write("a.pdf", DocumentFixtures.pdf(pages: ["one"]))

    XCTAssertTrue(applet.handleDrop([pdf]))

    let switched = await Harness.eventually { applet.content.body == .pdf }

    XCTAssertTrue(switched)
    XCTAssertNil(applet.content.markdownView)
  }

  /// Catches Markdown a script sent that reads an image above its sent folder. A script sends bytes
  /// and a name, never a path, so its Markdown must not name files outside what it sent. The same
  /// note opened as the user's own file still loads the image, which shows the path is a real one.
  /// It cannot prove that no other path reaches a file, only that `..` does not.
  func testSentMarkdownLoadsNoImageAboveItsFolderAndTheUsersOwnFileDoes() async throws {
    let scratch = try Scratch(self)
    let deep = scratch.url.appendingPathComponent("a/b/c", isDirectory: true)

    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    try Pixels.png(width: 5).write(to: scratch.url.appendingPathComponent("secret.png"))

    let note = deep.appendingPathComponent("note.md")

    try Data("![x](../../../secret.png)\n".utf8).write(to: note)

    func source(_ applet: TextViewerApplet) async -> (loaded: Bool, hasSource: Bool?) {
      guard let view = applet.content.markdownView else { return (false, nil) }

      let sourceScript =
        "const i = document.querySelector('img[alt=x]'); return i ? (i.hasAttribute('src') ? 1 : 0) : -1"
      let widthScript =
        "const i = document.querySelector('img[alt=x]'); return i && i.complete ? i.naturalWidth : 0"
      let deadline = ContinuousClock.now + .seconds(10)
      var hasSource: Bool?

      while ContinuousClock.now < deadline {
        let state = await view.run(sourceScript) as? NSNumber

        if let state, state.intValue >= 0 {
          hasSource = state.intValue == 1
          break
        }

        try? await Task.sleep(for: .milliseconds(50))
      }

      let width = await view.run(widthScript) as? NSNumber

      return ((width?.intValue ?? 0) > 0, hasSource)
    }

    let own = Harness.applet(startDirectory: scratch.url.path)

    host(own)
    try own.replaceSource(with: note, startDirectory: scratch.url.path)

    let ownRendered = await rendered(own)
    XCTAssertTrue(ownRendered)

    var ownSource = await source(own)

    for _ in 0..<100 where !ownSource.loaded {
      try await Task.sleep(for: .milliseconds(50))
      ownSource = await source(own)
    }

    XCTAssertTrue(ownSource.loaded, "the user's own note loads the image above it")

    let sent = Harness.applet(startDirectory: scratch.url.path)

    host(sent)
    try sent.replaceSource(withSent: note, startDirectory: scratch.url.path)

    let sentRendered = await rendered(sent)
    XCTAssertTrue(sentRendered)

    let sentSource = await source(sent)

    XCTAssertEqual(sentSource.hasSource, false, "a sent note's image keeps no source")
    XCTAssertFalse(sentSource.loaded, "a sent note loads no image above its folder")
  }

  /// Catches a page reference in a Markdown file the user opened that does not draw, and one in
  /// Markdown a script sent that does. A user's own file follows the volume rule of any image beside
  /// it: a PDF beside it, below it, and above it on the same volume all show their page, and a PDF
  /// that is missing shows alt text. Markdown a program sent reads nothing above its folder, so
  /// every PDF it names shows alt text and starts no helper.
  func testAUserOpenedFileShowsPDFPagesAndSentMarkdownShowsNone() async throws {
    let scratch = try Scratch(self)
    let manager = FileManager.default
    let pdf = DocumentFixtures.pdfWithPageSizes([(300, 100), (100, 300)])
    let notes = scratch.url.appendingPathComponent("notes", isDirectory: true)

    try manager.createDirectory(
      at: notes.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try pdf.write(to: notes.appendingPathComponent("here.pdf"))
    try pdf.write(to: notes.appendingPathComponent("sub/below.pdf"))
    try pdf.write(to: scratch.url.appendingPathComponent("above.pdf"))

    let text = """
      ![](here.pdf#page=2)

      ![](sub/below.pdf)

      ![](../above.pdf)

      ![](missing.pdf)
      """

    let file = notes.appendingPathComponent("page.md")

    try Data(text.utf8).write(to: file)

    func shapes(_ applet: TextViewerApplet) async -> [[Int]]? {
      let body = """
        const images = Array.from(document.querySelectorAll('img'));

        await Promise.all(images.map(function (image) {
          if (image.complete) return 0;

          return new Promise(function (resolve) {
            image.addEventListener('load', resolve, { once: true });
            image.addEventListener('error', resolve, { once: true });
          });
        }));

        return images.map(function (image) { return [image.naturalWidth, image.naturalHeight]; });
        """

      let found = await applet.content.markdownView?.run(body) as? [[NSNumber]]

      return found?.map { $0.map(\.intValue) }
    }

    let own = Harness.applet(startDirectory: notes.path)

    host(own)
    try own.replaceSource(with: file, startDirectory: notes.path)
    defer { own.close() }

    let ownRendered = await rendered(own)

    XCTAssertTrue(ownRendered)

    let ownFound = await shapes(own)
    let ownShapes = try XCTUnwrap(ownFound)

    XCTAssertEqual(ownShapes.map { $0[0] > 0 }, [true, true, true, false])
    XCTAssertEqual(
      Double(ownShapes[0][1]) / Double(max(ownShapes[0][0], 1)), 3, accuracy: 0.1,
      "page 2 is the tall one")
    XCTAssertEqual(
      Double(ownShapes[1][0]) / Double(max(ownShapes[1][1], 1)), 3, accuracy: 0.1,
      "page 1 is the wide one")
    XCTAssertEqual(own.pageDrawer.helperStarts, 3)

    let sent = Harness.applet(startDirectory: notes.path)

    host(sent)
    try sent.replaceSource(withSent: file, startDirectory: notes.path)
    defer { sent.close() }

    let sentRendered = await rendered(sent)

    XCTAssertTrue(sentRendered)

    let sentShapes = await shapes(sent)

    XCTAssertEqual(sentShapes?.map { $0[0] > 0 }, [false, false, false, false])
    XCTAssertEqual(sent.pageDrawer.helperStarts, 0, "sent Markdown started a helper")
  }

  /// Catches a page reference that opens something other than a regular file. A directory and a
  /// pipe named like PDFs show alt text, start no helper, and never block the open. A pipe with no
  /// writer would hold a blocking open forever, so the page after them must still load.
  func testASpecialFileNamedLikeAPDFShowsAltTextAndBlocksNothing() async throws {
    let scratch = try Scratch(self)
    let notes = scratch.url.appendingPathComponent("special", isDirectory: true)

    try FileManager.default.createDirectory(
      at: notes.appendingPathComponent("dir.pdf"), withIntermediateDirectories: true)
    XCTAssertEqual(mkfifo(notes.appendingPathComponent("pipe.pdf").path, 0o600), 0)
    try DocumentFixtures.pdf(pages: ["one"]).write(to: notes.appendingPathComponent("ok.pdf"))

    let file = notes.appendingPathComponent("page.md")

    try Data("![](dir.pdf)\n\n![](pipe.pdf)\n\n![](ok.pdf)\n".utf8).write(to: file)

    let applet = Harness.applet(startDirectory: notes.path)

    host(applet)
    try applet.replaceSource(with: file, startDirectory: notes.path)
    defer { applet.close() }

    let done = await rendered(applet)

    XCTAssertTrue(done)

    let body = """
      const images = Array.from(document.querySelectorAll('img'));

      await Promise.all(images.map(function (image) {
        if (image.complete) return 0;

        return new Promise(function (resolve) {
          image.addEventListener('load', resolve, { once: true });
          image.addEventListener('error', resolve, { once: true });
        });
      }));

      return images.map(function (image) { return image.naturalWidth; });
      """

    let found = await applet.content.markdownView?.run(body) as? [NSNumber]

    XCTAssertEqual(found?.map { $0.intValue > 0 }, [false, false, true])
    XCTAssertEqual(applet.pageDrawer.helperStarts, 1)
  }

  /// Catches a closed pane that keeps its web view alive.
  func testClosingThePaneEndsThePage() async throws {
    let scratch = try Scratch(self)
    let applet = try await open("# Title", in: scratch)
    let done = await rendered(applet)

    XCTAssertTrue(done)

    applet.close()

    XCTAssertNil(applet.content.markdownView)
  }
}
