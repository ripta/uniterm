import AppKit
import AppletTestSupport
import DocumentTestSupport
import FileWatching
import FileWatchingTestSupport
import SourceAccess
import XCTest

@testable import AppletKit
@testable import TextViewerApplet
@testable import TextViewerModel

/// The text viewer loads a file or a page of Markdown beside the document on screen, and swaps
/// only when the new content has loaded. Tests that wait on a real web view or a real document
/// helper poll, since nothing else says when another process has answered, and no cheaper layer
/// proves what the pane does around those processes.
@MainActor
final class TextAsideLoadTests: XCTestCase {
  private var windows: [NSWindow] = []

  private func place(_ applet: TextViewerApplet) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = applet.content
    windows.append(window)
  }

  override func tearDown() async throws {
    for window in windows { window.close() }

    windows = []
  }

  private func pane(
    _ scratch: Scratch, host: RecordingHost? = nil, limits: TextViewerLimits = .standard,
    watching: WatchPolicyChoice = .silent
  ) -> TextViewerApplet {
    let applet = Harness.applet(
      startDirectory: scratch.url.path, settings: Harness.settings(limits: limits), host: host,
      watching: watching == .silent ? Harness.silentWatch : Harness.fastWatch)

    place(applet)

    return applet
  }

  enum WatchPolicyChoice { case silent, fast }

  private func warnings(_ host: RecordingHost, mentioning name: String) -> [String] {
    host.sent.filter { $0.level == .warning && $0.text.contains(name) }.map(\.text)
  }

  private func showMarkdown(
    _ applet: TextViewerApplet, _ file: URL, in scratch: Scratch
  ) async throws -> MarkdownView {
    try applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let done = await Harness.eventually { applet.content.markdownView?.isRendered == true }

    XCTAssertTrue(done)

    return try XCTUnwrap(applet.content.markdownView)
  }

  private func pageText(_ view: MarkdownView?) async -> String {
    await view?.run("return document.body.innerText") as? String ?? ""
  }

  /// Waits for the standby page to start rendering a document, and reads what `inspect` finds in
  /// the same turn. A render takes tens of milliseconds in another process, so the page cannot
  /// finish between the poll that sees it and the checks inside it.
  private func standbyRendering(
    _ applet: TextViewerApplet, inspect: (MarkdownView) -> Void = { _ in }
  ) async throws -> MarkdownView {
    var found: MarkdownView?

    let seen = await Harness.eventually {
      guard let standby = applet.standby, standby.generation >= 1 else { return false }

      found = standby
      inspect(standby)

      return true
    }

    XCTAssertTrue(seen, "no page started rendering beside the shown one")

    return try XCTUnwrap(found)
  }

  /// Delivers the page's own failure message to the standby page, as the page's script sends it
  /// when a render throws.
  private func failRender(_ view: MarkdownView, _ reason: String = "injected failure") {
    view.receive(["kind": "failed", "reason": reason, "generation": view.generation])
  }

  /// Catches a closed pane that still starts an aside load, which sets aside state, refreshes the
  /// pane, and holds a document. The load throws a cancellation and starts nothing.
  func testAClosedPaneStartsNoAsideLoad() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("one.pdf", DocumentFixtures.pdf(pages: ["one"]))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)

    applet.close()

    let load = applet.beginAsideLoad(of: file, startDirectory: scratch.url.path)

    XCTAssertNil(applet.aside)

    do {
      try await load.value
      XCTFail("a closed pane's load committed")
    } catch is CancellationError {
    } catch {
      XCTFail("a closed pane's load failed instead of cancelling: \(error)")
    }

    XCTAssertTrue(host.sent.filter { $0.level == .warning }.isEmpty, "\(host.sent)")
  }

  // MARK: Failures keep the old document

  /// Catches a PDF a sent file replaces the shown PDF with when it cannot be read, and a second sent
  /// one, which replaced the pane at once before. The shown page, the description, and the first
  /// sent file stay, and the warning names the failed file once.
  func testAPDFThatFailsToLoadKeepsTheOldPDF() async throws {
    let scratch = try Scratch(self)
    let good = try scratch.write("one.pdf", DocumentFixtures.pdf(pages: ["one"]))
    let bad = try scratch.write("broken.pdf", Data("not a pdf".utf8))
    let sentBad = try scratch.write("sent-broken.pdf", Data("not a pdf".utf8))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)

    try applet.replaceSource(with: good, startDirectory: scratch.url.path)
    let opened = await Harness.settled(applet)
    XCTAssertTrue(opened)

    _ = await
      (try applet.replaceSource(withSent: bad, startDirectory: bad.deletingLastPathComponent().path))
      .result

    XCTAssertEqual(applet.content.body, .pdf)
    XCTAssertEqual(applet.record.path, good.path)
    XCTAssertEqual(warnings(host, mentioning: "broken.pdf").count, 1, "\(host.sent)")

    let load = try XCTUnwrap(
      try applet.replaceSource(withSent: sentBad, startDirectory: scratch.url.path))

    do {
      try await load.value
      XCTFail("a sent file that cannot load committed")
    } catch is CancellationError {
      XCTFail("a failed load reported a cancellation")
    } catch {}

    XCTAssertEqual(applet.content.body, .pdf)
    XCTAssertEqual(applet.content.pdfView.document?.pageCount, 1)
    XCTAssertEqual(applet.record.path, good.path)
    XCTAssertEqual(applet.title, "one.pdf")
    XCTAssertEqual(warnings(host, mentioning: "sent-broken.pdf").count, 1, "\(host.sent)")

    applet.close()
  }

  /// Catches an RTF or Word file that passes the open check, which only opens and sizes it, and
  /// then fails in the helper. The pane kept nothing of the old document before.
  func testRTFAndWordFilesTheHelperRejectsKeepTheOldDocument() async throws {
    let scratch = try Scratch(self)
    let good = try scratch.write("good.rtf", try DocumentFixtures.rtf(body: "kept text"))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)

    try applet.replaceSource(with: good, startDirectory: scratch.url.path)
    let opened = await Harness.settled(applet)
    XCTAssertTrue(opened)

    for (name, data) in [
      ("bad.rtf", Data("not rtf".utf8)), ("bad.docx", Data("not a zip archive".utf8)),
    ] {
      let bad = try scratch.write(name, data)

      _ = await
        (try applet.replaceSource(
          withSent: bad, startDirectory: bad.deletingLastPathComponent().path)).result

      XCTAssertEqual(applet.content.body, .text, name)
      XCTAssertTrue(applet.content.textView.string.contains("kept text"), name)
      XCTAssertEqual(applet.record.path, good.path, name)
      XCTAssertEqual(applet.title, "good.rtf", name)
      XCTAssertEqual(warnings(host, mentioning: name).count, 1, "\(name): \(host.sent)")

      let gone = await Harness.eventually { applet.activeHelperProcessID == nil }
      XCTAssertTrue(gone, "no helper stays after the failed load: \(name)")
    }

    applet.close()
  }

  /// Catches a Markdown render that fails after the file was read. The old page must stay in the
  /// pane and keep its place, the description must name the old file, and the warning must name
  /// the new one. The standby page goes with its process.
  func testAMarkdownRenderThatFailsKeepsTheOldPageAndWarns() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)
    let view = try await showMarkdown(applet, first, in: scratch)

    let drop = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)

    var opening: [String] = []
    var shownDuring: MarkdownView?
    var pathDuring: String?

    let standby = try await standbyRendering(applet) { _ in
      opening = applet.segments.compactMap(\.text)
      shownDuring = applet.content.markdownView
      pathDuring = applet.record.path
    }

    XCTAssertTrue(opening.contains("Opening second.md"), "\(opening)")
    XCTAssertTrue(shownDuring === view, "the old page left the pane before the new one rendered")
    XCTAssertEqual(pathDuring, first.path)
    XCTAssertFalse(standby.isHidden)
    XCTAssertFalse(standby.webView.isHiddenOrHasHiddenAncestor)
    XCTAssertNotNil(standby.window, "a hidden page would render at a throttled pace")

    failRender(standby)
    _ = await drop.result

    XCTAssertTrue(applet.content.markdownView === view)
    XCTAssertEqual(applet.record.path, first.path)
    XCTAssertEqual(applet.title, "first.md")
    XCTAssertNil(applet.standby)
    XCTAssertFalse(applet.segments.compactMap(\.text).contains("Opening second.md"))
    XCTAssertEqual(warnings(host, mentioning: "second.md").count, 1, "\(host.sent)")

    let text = await pageText(view)

    XCTAssertTrue(text.contains("First page"), text)

    applet.close()
  }

  /// Catches a standby page whose web content process ends, which would leave the load waiting
  /// for a render that never comes.
  func testTheStandbyPagesProcessEndingFailsTheLoad() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)
    let view = try await showMarkdown(applet, first, in: scratch)

    let drop = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)
    let standby = try await standbyRendering(applet)

    let killed = await Harness.eventually { MarkdownRig.killContentProcess(of: standby) }

    XCTAssertTrue(killed, "the standby page's web content process was not found to end")

    _ = await drop.result

    XCTAssertTrue(applet.content.markdownView === view)
    XCTAssertEqual(applet.record.path, first.path)
    XCTAssertNil(applet.standby)
    XCTAssertEqual(warnings(host, mentioning: "second.md").count, 1, "\(host.sent)")

    applet.close()
  }

  // MARK: Commits

  /// Catches a Markdown file that does not take over from the shown one when its page renders, an
  /// old page that stays in the pane, and an old web view that is not closed.
  func testMarkdownOverMarkdownTakesOverWhenTheNewPageRendersAndTheOldViewCloses() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let applet = pane(scratch)
    let old = try await showMarkdown(applet, first, in: scratch)

    _ = await
      (try applet.replaceSource(
        withSent: second, startDirectory: second.deletingLastPathComponent().path)).result

    let now = try XCTUnwrap(applet.content.markdownView)

    XCTAssertTrue(now !== old)
    XCTAssertNil(old.superview, "the old page stayed in the pane")
    XCTAssertNil(applet.standby)
    XCTAssertEqual(applet.record.path, second.path)
    XCTAssertEqual(applet.title, "second.md")
    XCTAssertEqual(applet.content.body, .markdown)
    XCTAssertFalse(applet.segments.compactMap(\.text).contains("Opening second.md"))
    XCTAssertEqual(applet.segments.first?.text, "1 lines")
    XCTAssertFalse(applet.contents.isEmpty, "the new page's headings are not in the contents list")

    let text = await pageText(now)

    XCTAssertTrue(text.contains("Second page"), text)
    XCTAssertFalse(text.contains("First page"), text)

    applet.close()
  }

  /// Catches a format that does not commit through its own path, and a Markdown view that stays
  /// after a PDF or a document replaces it. Each good file takes the pane in turn.
  func testEachFormatCommitsInPlaceOfTheOneBefore() async throws {
    let scratch = try Scratch(self)
    let pdf = try scratch.write("a.pdf", DocumentFixtures.pdf(pages: ["alpha", "beta"]))
    let rtf = try scratch.write("b.rtf", try DocumentFixtures.rtf(body: "rtf text"))
    let markdown = try scratch.write("c.md", Data("# Heading\n".utf8))
    let applet = pane(scratch)

    try applet.replaceSource(with: pdf, startDirectory: scratch.url.path)
    let opened = await Harness.settled(applet)
    XCTAssertTrue(opened)

    _ = await
      (try applet.replaceSource(withSent: rtf, startDirectory: rtf.deletingLastPathComponent().path))
      .result

    XCTAssertEqual(applet.content.body, .text)
    XCTAssertTrue(applet.content.textView.string.contains("rtf text"))
    XCTAssertNil(applet.content.pdfView.document)
    XCTAssertEqual(applet.title, "b.rtf")

    _ = await
      (try applet.replaceSource(
        withSent: markdown, startDirectory: markdown.deletingLastPathComponent().path)).result

    XCTAssertEqual(applet.content.body, .markdown)
    XCTAssertEqual(applet.title, "c.md")
    XCTAssertEqual(applet.textLength, nil)

    _ = await
      (try applet.replaceSource(withSent: pdf, startDirectory: pdf.deletingLastPathComponent().path))
      .result

    XCTAssertEqual(applet.content.body, .pdf)
    XCTAssertEqual(applet.content.pdfView.document?.pageCount, 2)
    XCTAssertNil(applet.content.markdownView, "a PDF pane keeps a web content process")
    XCTAssertNil(applet.standby)
    XCTAssertEqual(applet.title, "a.pdf")

    applet.close()
  }

  /// Catches a watch that stays on the old file after the commit, or that never starts on the new
  /// one. The new file is rewritten and the pane reloads it. The old file's rewrite changes
  /// nothing.
  func testTheWatchFollowsTheNewFileAfterTheCommit() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let applet = pane(scratch, watching: .fast)

    _ = try await showMarkdown(applet, first, in: scratch)
    _ = await
      (try applet.replaceSource(
        withSent: second, startDirectory: second.deletingLastPathComponent().path)).result

    try Data("# Second page rewritten\n".utf8).write(to: second)

    let reloaded = await Harness.eventually {
      applet.content.markdownView?.isRendered == true
        && applet.content.markdownView?.headings.first?.text == "Second page rewritten"
    }

    XCTAssertTrue(reloaded)
    XCTAssertEqual(applet.record.path, second.path)

    try Data("# First page rewritten\n".utf8).write(to: first)

    let wrong = await Harness.eventually(seconds: 1) {
      applet.record.path != second.path
        || applet.content.markdownView?.headings.first?.text == "First page rewritten"
    }

    XCTAssertFalse(wrong, "the old file's watch is still running")

    applet.close()
  }

  // MARK: During the load

  /// Catches a Reload that drops or commits the load beside the pane. The old file reloads in
  /// place, the load goes on, and its failure still keeps the old page.
  func testAReloadOfTheOldFileDuringAnAsideLoadNeitherDropsNorCommitsIt() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)
    let view = try await showMarkdown(applet, first, in: scratch)

    let drop = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)
    let standby = try await standbyRendering(applet)

    // CI once saw the old page never report itself rendered after the reload. What the shown page
    // reported from here on names where it stopped. The pane's own callbacks still run.
    var reports: [String] = []
    let shownBefore = view.generation
    let rendered = view.onRendered
    let failed = view.onFailed
    let terminated = view.onTerminated

    view.onRendered = { [weak view] in
      reports.append("rendered \(view?.generation ?? -1)")
      rendered?()
    }
    view.onFailed = { reason in
      reports.append("failed: \(reason)")
      failed?(reason)
    }
    view.onTerminated = {
      reports.append("content process ended")
      terminated?()
    }

    applet.reload()
    applet.fileChanged(FileSignature.of(path: first.path))

    XCTAssertNotNil(applet.aside, "a reload ended the load beside the pane")
    XCTAssertTrue(applet.standby === standby)
    XCTAssertEqual(applet.record.path, first.path, "a reload committed the other file")

    failRender(standby)
    _ = await drop.result

    XCTAssertEqual(applet.record.path, first.path)
    XCTAssertEqual(warnings(host, mentioning: "second.md").count, 1, "\(host.sent)")

    // The reload reads the file off the main actor, so the page still holds its first render for a
    // while. A newer generation, rendered, with no load left running, is the reload's own.
    let reloaded = await Harness.eventually {
      view.generation > shownBefore && view.isRendered && !applet.isLoading
    }

    XCTAssertTrue(
      reloaded,
      "the page at generation \(view.generation) reported \(reports), and the pane shows "
        + "\(applet.content.markdownView === view ? "it" : "another page")")

    let text = await pageText(applet.content.markdownView)

    XCTAssertTrue(text.contains("First page"), text)
    XCTAssertTrue(applet.content.markdownView === view)

    applet.close()
  }

  /// Catches a pane that closes with a load running, and leaves a web view, a watch, or a helper
  /// behind.
  func testClosingThePaneDuringAnAsideLoadReleasesWhatItHolds() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let applet = pane(scratch)

    _ = try await showMarkdown(applet, first, in: scratch)

    let drop = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)
    let standby = try await standbyRendering(applet)

    applet.close()
    _ = await drop.result

    XCTAssertNil(applet.standby)
    XCTAssertNil(applet.aside)
    XCTAssertNil(standby.superview)
  }

  // MARK: Markdown a program sent

  /// Catches a `show-markdown` whose render fails and loses the page, and a reply that hides the
  /// failure's code from the caller that sent the text because the caller may not read the file
  /// the pane keeps. The text is the caller's own, so its scope never decides.
  func testAFailedShowMarkdownKeepsTheOldPageAndFailsOnlyItsOwnHandle() async throws {
    let scratch = try Scratch(self)
    let kept = try scratch.write("kept.md", Data("# Kept page\n".utf8))
    let elsewhere = scratch.url.appendingPathComponent("elsewhere")

    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

    let host = RecordingHost()
    let rig = RemoteRig(applet: pane(scratch, host: host))

    let view = try await showMarkdown(rig.applet, kept, in: scratch)

    rig.access = ReadAccess(scope: try ReadScope(directories: [elsewhere.path]))

    let handle = try await rig.requireHandle(
      rig.send("show-markdown", .object(["text": .string("# Program page\n")])))

    XCTAssertEqual(rig.applet.remote.activeLoad(for: rig.applet.selected.id), handle)

    let standby = try await standbyRendering(rig.applet)

    failRender(standby)

    let waited = await rig.waited(handle)

    XCTAssertEqual(waited, ["state": .string("failed"), "code": .string("render-failed")])

    rig.access = ReadAccess(scope: try ReadScope(directories: ["/"]))

    let waitedByAnother = await rig.waited(handle)

    XCTAssertEqual(waitedByAnother, waited, "a reader with another scope learned more or less")
    XCTAssertTrue(rig.applet.content.markdownView === view)
    XCTAssertEqual(rig.applet.record.path, kept.path)
    XCTAssertFalse(rig.applet.record.inlineContent)
    XCTAssertNil(rig.applet.standby)

    let text = await pageText(view)

    XCTAssertTrue(text.contains("Kept page"), text)
    XCTAssertEqual(warnings(host, mentioning: "could not be shown").count, 1, "\(host.sent)")

    rig.applet.close()
  }

  /// Catches a run of `show-markdown` calls that starts a web view for each, and a preview that
  /// stops updating. A second call supersedes the first at once and reuses its page.
  func testARunOfShowMarkdownCallsReusesOneStandbyAndTheLastOneShows() async throws {
    let rig = RemoteRig(applet: pane(try Scratch(self)))
    let first = try await rig.requireHandle(
      rig.send("show-markdown", .object(["text": .string("# One\n")])))

    let standby = try await standbyRendering(rig.applet)

    let second = try await rig.requireHandle(
      rig.send("show-markdown", .object(["text": .string("# Two\n")])))

    XCTAssertTrue(rig.applet.standby === standby, "the second call made another page")

    let superseded = await rig.state(first)

    XCTAssertEqual(superseded, "superseded")

    let loaded = await rig.state(second)

    XCTAssertEqual(loaded, "loaded")
    XCTAssertTrue(rig.applet.content.markdownView === standby)

    let text = await rig.pageText()

    XCTAssertTrue(text.contains("Two"), text)
    XCTAssertFalse(text.contains("One"), text)

    rig.applet.close()
  }

  /// Catches a file the pane's Reload would lose. Inline content that a failed open left on screen
  /// keeps its text, so Reload shows it again.
  func testAFailedSendOverInlineContentKeepsTheTextForReload() async throws {
    let scratch = try Scratch(self)
    let bad = try scratch.write("bad.rtf", Data("not rtf".utf8))
    let host = RecordingHost()
    let rig = RemoteRig(applet: pane(scratch, host: host))

    await rig.show("# Kept notes\n")

    _ = await
      (try rig.applet.replaceSource(
        withSent: bad, startDirectory: bad.deletingLastPathComponent().path)).result

    XCTAssertTrue(rig.applet.record.inlineContent)
    XCTAssertNil(rig.applet.record.path)
    XCTAssertEqual(warnings(host, mentioning: "bad.rtf").count, 1, "\(host.sent)")

    rig.applet.reload()

    let again = await Harness.eventually { rig.applet.content.markdownView?.isRendered == true }

    XCTAssertTrue(again)

    let text = await rig.pageText()

    XCTAssertTrue(text.contains("Kept notes"), text)

    rig.applet.close()
  }

  /// Catches a failed send that ends a program's pending reload as superseded while the
  /// file it reloads stays on screen. The reload runs to its own end.
  func testAFailedSendNeverSupersedesAPendingReload() async throws {
    let scratch = try Scratch(self)
    let kept = try scratch.write("kept.md", Data("# Kept page\n".utf8))
    let bad = try scratch.write("bad.rtf", Data("not rtf".utf8))
    let rig = RemoteRig(applet: pane(scratch))

    _ = try await showMarkdown(rig.applet, kept, in: scratch)

    let reload = try await rig.requireHandle(rig.send("reload"))

    _ = await
      (try rig.applet.replaceSource(
        withSent: bad, startDirectory: bad.deletingLastPathComponent().path)).result

    let state = await rig.state(reload)

    XCTAssertEqual(state, "loaded")
    XCTAssertEqual(rig.applet.record.path, kept.path)

    rig.applet.close()
  }

  // MARK: Keyboard, visibility, and bounds

  /// Catches a Markdown page that replaces another and leaves the keyboard on the window. The old
  /// web view held it and closes at the commit, so the new page must take it. A user who had
  /// moved on to another control keeps it there.
  func testTheNewPageTakesTheKeyboardFromTheOldOneOnlyWhenTheOldOneHeldIt() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))

    for userMovedOn in [false, true] {
      let applet = pane(scratch)
      let old = try await showMarkdown(applet, first, in: scratch)
      let window = try XCTUnwrap(applet.content.window)
      let other = NSTextField()

      window.contentView?.addSubview(other)

      if userMovedOn {
        XCTAssertTrue(window.makeFirstResponder(other))
      } else {
        applet.focus()
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: old) ?? false)
      }

      _ = await
        (try applet.replaceSource(
          withSent: second, startDirectory: second.deletingLastPathComponent().path)).result

      let now = try XCTUnwrap(applet.content.markdownView)
      let holder = window.firstResponder as? NSView

      if userMovedOn {
        XCTAssertTrue(
          (window.firstResponder as? NSText)?.delegate === other, "the commit took the keyboard")
      } else {
        XCTAssertTrue(
          holder?.isDescendant(of: now) ?? false,
          "the keyboard stayed on the closed page: \(String(describing: window.firstResponder))")
      }

      other.removeFromSuperview()
      applet.close()
    }
  }

  /// Catches an invisible standby page that Tab can reach. It is in the window and not hidden, so
  /// only its own refusal keeps it out of the key-view loop and away from the keyboard.
  func testTheStandbyPageNeverBecomesFirstResponderOrAKeyView() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let applet = pane(scratch)

    _ = try await showMarkdown(applet, first, in: scratch)

    let window = try XCTUnwrap(applet.content.window)
    let drop = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)

    var accepts = true
    var keyView = true
    var tookDirectly = true
    var holder = ""
    var tookByTab = false
    var reachedByTab = false

    let standby = try await standbyRendering(applet) { standby in
      accepts = standby.webView.acceptsFirstResponder
      keyView = standby.webView.canBecomeKeyView
      _ = window.makeFirstResponder(standby.webView)
      tookDirectly = (window.firstResponder as? NSView)?.isDescendant(of: standby) ?? false
      holder =
        "\(String(describing: window.firstResponder)) standby=\(standby.webView) isStandby=\(standby.webView.isStandby) accepts=\(standby.webView.acceptsFirstResponder)"

      var view: NSView? = window.contentView

      for _ in 0..<40 {
        view = view?.nextValidKeyView

        if view?.isDescendant(of: standby) ?? false { reachedByTab = true }
      }

      for _ in 0..<6 {
        window.selectKeyView(following: (window.firstResponder as? NSView) ?? window.contentView!)

        if (window.firstResponder as? NSView)?.isDescendant(of: standby) ?? false {
          tookByTab = true
        }
      }
    }

    failRender(standby)
    _ = await drop.result

    XCTAssertFalse(accepts)
    XCTAssertFalse(keyView)
    XCTAssertFalse(tookDirectly, "the standby page took the keyboard: \(holder)")
    XCTAssertFalse(tookByTab, "Tab moved the keyboard onto the standby page")
    XCTAssertFalse(reachedByTab, "Tab can land on the standby page")

    applet.close()
  }

  /// Catches a standby page that WebKit treats as hidden. WebKit's page visibility is the window's
  /// occlusion and the view's own hidden state. The hierarchy half is checked here, and it fails
  /// for a standby with `isHidden` set. The page's script then reports the other half. A window
  /// that is not on screen, as in a session with the display off, makes every page report hidden,
  /// so the script check compares the standby with a page the pane shows, and skips when that one
  /// reports hidden too.
  func testTheStandbyPageIsVisibleToWebKitAsAShownPageIs() async throws {
    let scratch = try Scratch(self)
    let applet = pane(scratch)

    guard case .success(let assets) = MarkdownAssets.shared,
      let standby = await MarkdownView.make(assets: assets, limits: .standard),
      let shown = await MarkdownView.make(assets: assets, limits: .standard)
    else { throw XCTSkip("the Markdown assets or the rule list are missing") }

    let window = try XCTUnwrap(applet.content.window)
    let document = MarkdownDocument(text: Data("# Page\n".utf8), folder: nil)

    window.orderFront(nil)
    applet.content.install(markdown: shown)
    applet.content.show(.markdown)
    applet.content.installStandby(standby)

    XCTAssertNotNil(standby.window)
    XCTAssertFalse(standby.webView.isHiddenOrHasHiddenAncestor)
    XCTAssertEqual(
      standby.webView.isHiddenOrHasHiddenAncestor, shown.webView.isHiddenOrHasHiddenAncestor)

    shown.show(document: document, anchor: nil)
    standby.show(document: document, anchor: nil)

    let rendered = await Harness.eventually { shown.isRendered && standby.isRendered }
    XCTAssertTrue(rendered)

    let probe = "return [document.visibilityState, document.hidden]"
    let pageShown = await shown.run(probe) as? [Any]
    let pageStandby = await standby.run(probe) as? [Any]

    try XCTSkipUnless(
      pageShown?.first as? String == "visible",
      "the window is not on screen here, so no page reports visible")

    XCTAssertEqual(pageStandby?.first as? String, "visible")
    XCTAssertEqual((pageStandby?.last as? NSNumber)?.boolValue, false)

    applet.content.removeStandby(standby)
    applet.close()
  }

  /// Catches a page that never reports. Its script can hang, so "Opening <file>" and the busy
  /// answer would stay up until the user chose another file. The bound ends the load with a
  /// reason, and the old page stays.
  func testAPageThatNeverReportsEndsTheLoadAtTheBound() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)
    let view = try await showMarkdown(applet, first, in: scratch)

    applet.asideRenderBound = .milliseconds(300)

    let drop = try applet.replaceSource(
      withSent: second, startDirectory: second.deletingLastPathComponent().path)

    _ = try await standbyRendering(applet) { standby in
      standby.onRendered = nil
      standby.onFailed = nil
      standby.onTerminated = nil
    }

    let ended = await Harness.eventually(seconds: 5) { applet.aside == nil }

    XCTAssertTrue(ended, "a page that never reports kept the load up")

    _ = await drop.result

    XCTAssertTrue(applet.content.markdownView === view)
    XCTAssertEqual(applet.record.path, first.path)
    XCTAssertNil(applet.standby)
    XCTAssertFalse(applet.loadInFlight)
    XCTAssertFalse(applet.segments.compactMap(\.text).contains("Opening second.md"))

    let said = warnings(host, mentioning: "second.md")

    XCTAssertEqual(said.count, 1, "\(host.sent)")
    XCTAssertTrue(said.first?.contains("longer") ?? false, "\(said)")

    applet.close()
  }

  /// Catches a held `show-markdown` handle that a page which never reports leaves pending.
  func testAShowMarkdownThatNeverRendersFailsItsHandleAtTheBound() async throws {
    let rig = RemoteRig(applet: pane(try Scratch(self)))

    rig.applet.asideRenderBound = .milliseconds(300)

    let handle = try await rig.requireHandle(
      rig.send("show-markdown", .object(["text": .string("# Program page\n")])))

    _ = try await standbyRendering(rig.applet) { standby in
      standby.onRendered = nil
      standby.onFailed = nil
      standby.onTerminated = nil
    }

    let ended = await Harness.eventually(seconds: 5) {
      rig.applet.remote.table.entry(handle)?.isSettled == true
    }

    XCTAssertTrue(ended, "the held handle stayed pending")

    let waited = await rig.waited(handle)

    XCTAssertEqual(waited, ["state": .string("failed"), "code": .string("render-failed")])
    XCTAssertFalse(rig.applet.loadInFlight)

    rig.applet.close()
  }

  // MARK: Held handles and superseded loads

  /// Catches a held `show-markdown` handle that a reload command or a change of the old file ends.
  /// Neither load is the handle's, so it settles only when its own page does.
  func testAHeldHandleSurvivesAReloadAndAFileChangeOfTheOldFile() async throws {
    let scratch = try Scratch(self)
    let kept = try scratch.write("kept.md", Data("# Kept page\n".utf8))
    let rig = RemoteRig(applet: pane(scratch))

    _ = try await showMarkdown(rig.applet, kept, in: scratch)

    let handle = try await rig.requireHandle(
      rig.send("show-markdown", .object(["text": .string("# Program page\n")])))

    var settledDuring: Bool?

    _ = try await standbyRendering(rig.applet) { _ in
      _ = rig.send("reload")
      rig.applet.fileChanged(FileSignature.of(path: kept.path))
      settledDuring = rig.applet.remote.table.entry(handle)?.isSettled
    }

    XCTAssertEqual(settledDuring, false, "a reload or a file change settled the held handle")

    let state = await rig.state(handle)

    XCTAssertEqual(state, "loaded")

    rig.applet.close()
  }

  /// Catches a standby page left behind, or a second warning, when a Markdown load that is using
  /// the standby is superseded by a file of another format that then fails.
  func testASupersededMarkdownLoadThenAFailureOfAnotherFormatClosesTheStandbyAndWarnsOnce()
    async throws
  {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.md", Data("# First page\n".utf8))
    let second = try scratch.write("second.md", Data("# Second page\n".utf8))

    for (name, bytes) in [("bad.rtf", Data("not rtf".utf8)), ("bad.pdf", Data("not a pdf".utf8))] {
      let bad = try scratch.write(name, bytes)
      let host = RecordingHost()
      let applet = pane(scratch, host: host)
      let view = try await showMarkdown(applet, first, in: scratch)

      let early = try applet.replaceSource(
        withSent: second, startDirectory: second.deletingLastPathComponent().path)
      let standby = try await standbyRendering(applet)

      XCTAssertNotNil(standby.superview)

      let late = try applet.replaceSource(
        withSent: bad, startDirectory: bad.deletingLastPathComponent().path)

      _ = await early.result
      _ = await late.result

      XCTAssertNil(applet.standby, name)
      XCTAssertNil(standby.superview, name)
      XCTAssertTrue(applet.content.markdownView === view, name)
      XCTAssertEqual(applet.record.path, first.path, name)
      XCTAssertEqual(warnings(host, mentioning: name).count, 1, "\(name): \(host.sent)")
      XCTAssertTrue(warnings(host, mentioning: "second.md").isEmpty, "\(name): \(host.sent)")

      applet.close()
    }
  }

  // MARK: Sent files

  /// Catches a sent Markdown file whose render fails and replaces the page anyway. The kept
  /// page, the description, the warning, and the first sent file all stay.
  func testASentMarkdownFileThatFailsKeepsTheOldPageAndTheFirstFileStays() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("sent-one.md", Data("# Sent one\n".utf8))
    let second = try scratch.write("sent-two.md", Data("# Sent two\n".utf8))
    let host = RecordingHost()
    let applet = pane(scratch, host: host)

    let good = try XCTUnwrap(
      try applet.replaceSource(withSent: first, startDirectory: scratch.url.path))

    try await good.value

    let view = try XCTUnwrap(applet.content.markdownView)

    XCTAssertEqual(applet.record.path, first.path)

    let failed = try XCTUnwrap(
      try applet.replaceSource(withSent: second, startDirectory: scratch.url.path))

    let standby = try await standbyRendering(applet)

    failRender(standby)

    do {
      try await failed.value
      XCTFail("a render that failed committed")
    } catch is CancellationError {
      XCTFail("a failed load reported a cancellation")
    } catch {}

    XCTAssertTrue(applet.content.markdownView === view)
    XCTAssertEqual(applet.record.path, first.path)
    XCTAssertEqual(warnings(host, mentioning: "sent-two.md").count, 1, "\(host.sent)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))

    let text = await pageText(view)

    XCTAssertTrue(text.contains("Sent one"), text)

    applet.close()
  }

  /// Catches a sent file that changes how the kept page finds its images before it has loaded.
  /// A sent file has no folder. The kept user file's relative image must still load after a
  /// failed send and a reload.
  func testAFailedSendNeverChangesHowTheKeptPageResolvesItsImages() async throws {
    let scratch = try Scratch(self)
    let kept = try scratch.write("kept.md", Data("![pic](pic.png)\n".utf8))

    try scratch.write("pic.png", Pixels.png(width: 7))

    let tooBig = try scratch.write("sent-big.md", Data(String(repeating: "x", count: 600).utf8))
    var limits = TextViewerLimits.standard
    limits.maxMarkdownBytes = 300

    let applet = pane(scratch, limits: limits)
    let view = try await showMarkdown(applet, kept, in: scratch)

    let load = try XCTUnwrap(
      try applet.replaceSource(withSent: tooBig, startDirectory: scratch.url.path))

    _ = try? await load.value

    XCTAssertTrue(applet.content.markdownView === view)

    applet.reload()

    let again = await Harness.eventually { applet.content.markdownView?.isRendered == true }
    XCTAssertTrue(again)

    let width = await Harness.eventuallyValue {
      let size = await applet.content.markdownView?.run(
        "const i = document.querySelector('img'); return i && i.complete ? i.naturalWidth : 0")

      return (size as? NSNumber).flatMap { $0.intValue > 0 ? $0.intValue : nil }
    }

    XCTAssertEqual(width, 7, "the kept page lost its folder")

    applet.close()
  }
}

extension Harness {
  /// Polls an async probe until it returns a value or `seconds` pass.
  static func eventuallyValue<T>(
    seconds: Double = 20, _ probe: @MainActor () async -> T?
  ) async -> T? {
    let deadline = ContinuousClock.now + .seconds(seconds)

    while ContinuousClock.now < deadline {
      if let value = await probe() { return value }

      try? await Task.sleep(for: .milliseconds(50))
    }

    return await probe()
  }
}
