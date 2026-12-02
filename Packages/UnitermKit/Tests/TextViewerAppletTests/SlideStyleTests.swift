import AppKit
import AppletKit
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

/// Thrown after a test has failed because the page reported no fit. No environment case skips.
private struct NoFit: Error {}

/// What the page measured after a fit.
private struct Fit {
  var on: Bool
  var size: Double
  var ideal: Double
  var floor: Double
  var overflow: Bool
  var width: Double
  var height: Double
}

extension RemoteRig {
  /// Sends `text` with the slide style and waits until the page has rendered it.
  @discardableResult
  func showSlide(
    _ text: String, base: String? = nil, file: StaticString = #filePath, line: UInt = #line
  ) async -> Int? {
    var arguments: [String: JSONValue] = ["text": .string(text), "style": .string("slide")]

    if let base { arguments["base-folder"] = .string(base) }

    guard
      let handle = await handle(send("show-markdown", .object(arguments)), file: file, line: line)
    else { return nil }

    let state = await state(handle, file: file, line: line)

    XCTAssertEqual(state, "loaded", file: file, line: line)

    return handle
  }

  fileprivate func page(_ body: String) async -> Any? {
    await applet.content.markdownView?.run(body)
  }

  fileprivate func fit() async -> Fit? {
    guard
      let fields = await page("return window.umViewer.slideFit()") as? [String: Any],
      let size = (fields["size"] as? NSNumber)?.doubleValue,
      let ideal = (fields["ideal"] as? NSNumber)?.doubleValue,
      let floor = (fields["floor"] as? NSNumber)?.doubleValue
    else { return nil }

    return Fit(
      on: fields["on"] as? Bool ?? false, size: size, ideal: ideal, floor: floor,
      overflow: fields["overflow"] as? Bool ?? false,
      width: (fields["width"] as? NSNumber)?.doubleValue ?? 0,
      height: (fields["height"] as? NSNumber)?.doubleValue ?? 0)
  }

  fileprivate func needFit() async throws -> Fit {
    guard let found = await fit() else {
      XCTFail("the page reported no fit, so the slide script did not run or no longer exposes it")
      throw NoFit()
    }

    return found
  }

  fileprivate func hasClass(_ name: String) async -> Bool {
    await page("return document.documentElement.classList.contains('\(name)')") as? Bool ?? false
  }

  fileprivate func rendered() async -> String {
    await page("return document.getElementById('um-root').innerHTML") as? String ?? ""
  }

  fileprivate func visibleText() async -> String {
    await page(
      #"return document.getElementById('um-root').textContent.replace(/\s+/g, ' ').trim()"#)
      as? String ?? ""
  }

  fileprivate func number(_ body: String) async -> Double {
    (await page(body) as? NSNumber)?.doubleValue ?? -1
  }

  fileprivate func fitsPane() async -> Bool {
    await page(
      """
      const root = document.documentElement;
      return root.scrollHeight <= root.clientHeight + 1 && root.scrollWidth <= root.clientWidth + 1;
      """) as? Bool ?? false
  }

  /// Counts the page's resize events from now on, in the viewer's world, for a failure report.
  fileprivate func countResizes() async {
    _ = await page(
      """
      globalThis.umTestResizes = 0;
      window.addEventListener('resize', function () { globalThis.umTestResizes += 1; });
      """)
  }

  /// What the page and the pane measure now, for a failure message. It tells a page that never
  /// learned the new size from one that learned it with no resize event, and from one that had
  /// both and never fit.
  fileprivate func refitReport() async -> String {
    let measured =
      await page(
        """
        const root = document.documentElement;
        return [globalThis.umTestResizes ?? -1, window.innerWidth, window.innerHeight,
                root.clientWidth, root.clientHeight];
        """) as? [Any] ?? []
    let values = measured.map { ($0 as? NSNumber)?.doubleValue ?? -1 }
    let pane = applet.content.markdownView?.bounds.size ?? .zero
    let fitWidth = await fit()?.width ?? -1

    guard values.count == 5 else {
      return "The page did not answer. The pane is \(pane.width)x\(pane.height)."
    }

    return "The page saw \(Int(values[0])) resize events. Its window is \(values[1])x\(values[2]) "
      + "and its root is \(values[3])x\(values[4]). The pane is \(pane.width)x\(pane.height). "
      + "The last fit was at width \(fitWidth)."
  }

  /// The width and height the page's scroll bars take from the root. The slide root keeps its
  /// scroll bars, so a Mac that shows legacy scroll bars, as CI's runners do, fits the slide 17
  /// points short of the pane each way. A Mac with overlay scroll bars fits it at the pane's size.
  /// The gutter does not depend on the pane's size, so a page that never learned a new size still
  /// fails a check against it.
  fileprivate func scrollGutter() async -> (width: Double, height: Double) {
    let measured =
      await page(
        """
        const root = document.documentElement;
        return [window.innerWidth - root.clientWidth, window.innerHeight - root.clientHeight];
        """) as? [Any] ?? []
    let values = measured.map { ($0 as? NSNumber)?.doubleValue ?? 0 }

    guard values.count == 2 else { return (0, 0) }

    return (values[0], values[1])
  }

  func resize(to size: NSSize) {
    window.setContentSize(size)
    window.contentView?.layoutSubtreeIfNeeded()
  }
}

/// The slide style, reached the way a controller reaches it: through `show-markdown` and the
/// pane's real page. Each test names the regression it catches.
@MainActor
final class SlideStyleTests: XCTestCase {
  private let projector = NSSize(width: 1280, height: 720)

  private let titled = """
    # Quarterly review

    - Revenue grew
    - Costs held flat
    - Hiring resumes
    - Two launches ship
    - One migration ends
    """

  private func longSlide(_ lines: Int) -> String {
    (0..<lines).map { "- point \($0) of a very long slide" }.joined(separator: "\n")
  }

  // MARK: Sizing

  /// Catches a slide that keeps the 15px document column. A heading and a bullet list must take a
  /// projector-sized pane's width and height, and the type must be far above the document's.
  func testAHeadingAndAListFillAProjectorSizedPane() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(titled)

    let fit = try await rig.needFit()
    let heading = await rig.number(
      "return document.querySelector('h1').getBoundingClientRect().width")
    let blockHeight = await rig.number(
      "return document.getElementById('um-root').getBoundingClientRect().height")
    let bodyFont = await rig.number("return parseFloat(getComputedStyle(document.body).fontSize)")
    let pane = await rig.number("return document.documentElement.clientHeight")

    XCTAssertTrue(fit.on)
    XCTAssertGreaterThan(fit.size, 40)
    XCTAssertEqual(bodyFont, fit.size, accuracy: 0.5)
    XCTAssertGreaterThan(heading, 860, "the column cap held")
    XCTAssertGreaterThan(blockHeight, pane * 0.4, "the slide leaves the pane mostly empty")
    XCTAssertFalse(fit.overflow)

    let paddingLeft = await rig.number(
      "return parseFloat(getComputedStyle(document.body).paddingLeft)")

    XCTAssertEqual(paddingLeft / fit.size, 0.9, accuracy: 0.05, "padding stays in em")
  }

  /// Catches type sized from one axis only. A narrow tall pane and a short wide pane each get the
  /// smaller of the two fractions, so each is smaller than the wide tall one.
  func testTypeFollowsTheSmallerOfTheWidthAndTheHeight() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(titled)
    await rig.countResizes()

    let wideTall = try await rig.needFit().size

    rig.resize(to: NSSize(width: 480, height: 720))

    let gutter = await rig.scrollGutter()
    let narrow = try await settledFit(rig) { abs($0.width - (480 - gutter.width)) < 2 }

    rig.resize(to: NSSize(width: 1280, height: 300))

    let short = try await settledFit(rig) { abs($0.height - (300 - gutter.height)) < 2 }

    XCTAssertLessThan(narrow.size, wideTall)
    XCTAssertLessThan(short.size, wideTall)
    XCTAssertLessThanOrEqual(narrow.size, narrow.ideal)
    XCTAssertLessThanOrEqual(short.size, short.ideal)
  }

  /// Catches a floor that takes type under the document style on a small pane.
  func testASmallPaneNeverTakesTypeBelowTheDocumentSize() async throws {
    let rig = RemoteRig(size: NSSize(width: 220, height: 140))
    defer { rig.applet.close() }

    await rig.showSlide(longSlide(60))

    let fit = try await rig.needFit()

    XCTAssertGreaterThanOrEqual(fit.floor, 15)
    XCTAssertGreaterThanOrEqual(fit.size, 15)
    XCTAssertTrue(fit.overflow)
  }

  // MARK: Overflow

  /// Catches a slide that is clipped or scrolls when shrinking would fit it.
  func testASlideTooLongForThePaneShrinksUntilItFits() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(longSlide(14))

    let fit = try await rig.needFit()
    let fits = await rig.fitsPane()
    let cue = await rig.hasClass("um-slide-more")

    XCTAssertLessThan(fit.size, fit.ideal)
    XCTAssertGreaterThanOrEqual(fit.size, fit.floor)
    XCTAssertFalse(fit.overflow)
    XCTAssertTrue(fits)
    XCTAssertFalse(cue)
  }

  /// Catches a fit that reads only the page's height. A code line wider than the pane scrolls
  /// inside its block, so the root never shows it, and the fit must count it.
  func testACodeLineWiderThanThePaneCountsAsOverflow() async throws {
    let rig = RemoteRig(size: NSSize(width: 900, height: 600))
    defer { rig.applet.close() }

    let line = String(repeating: "abcdefghij", count: 7)

    await rig.showSlide("# Code\n\n```\n\(line)\n```\n")

    let fit = try await rig.needFit()
    let blockFits = await rig.page(
      "const pre = document.querySelector('pre'); return pre.scrollWidth <= pre.clientWidth + 1")

    XCTAssertLessThan(fit.size, fit.ideal)
    XCTAssertEqual(blockFits as? Bool, true)
    XCTAssertFalse(fit.overflow)
  }

  /// Catches a table that spills sideways unseen. A wide table shrinks the slide like a code line.
  func testATableWiderThanThePaneCountsAsOverflow() async throws {
    let rig = RemoteRig(size: NSSize(width: 700, height: 600))
    defer { rig.applet.close() }

    let cells = (0..<8).map { "column \($0) heading" }
    let head = "| " + cells.joined(separator: " | ") + " |"
    let rule = "|" + String(repeating: "---|", count: 8)

    await rig.showSlide("\(head)\n\(rule)\n\(head)\n")

    let fit = try await rig.needFit()
    let tableFits = await rig.page(
      "const t = document.querySelector('table'); return t.scrollWidth <= t.clientWidth + 1")

    XCTAssertLessThan(fit.size, fit.ideal)
    XCTAssertEqual(tableFits as? Bool, true)
  }

  /// Catches a slide that stays clipped at the floor with no sign of more, and one that cannot be
  /// scrolled by a pointer. The cue shows while content continues and goes at the end.
  func testASlideTooLongAtTheFloorShowsACueAndScrolls() async throws {
    let rig = RemoteRig(size: NSSize(width: 800, height: 500))
    defer { rig.applet.close() }

    await rig.showSlide(longSlide(300))

    let fit = try await rig.needFit()

    XCTAssertTrue(fit.overflow)
    XCTAssertEqual(fit.size, fit.floor, accuracy: 0.01)

    let cue = await rig.hasClass("um-slide-more")
    let overflowing = await rig.hasClass("um-slide-overflow")
    let always = await rig.page("return getComputedStyle(document.documentElement).overflowY")

    XCTAssertTrue(cue)
    XCTAssertTrue(overflowing)
    XCTAssertEqual(always as? String, "scroll")

    _ = await rig.page("window.scrollTo(0, 120)")

    let offset = await rig.number("return window.scrollY")

    XCTAssertEqual(offset, 120, accuracy: 1)

    _ = await rig.page("window.scrollTo(0, 1e7)")

    let ended = await eventuallyAsync { await !rig.hasClass("um-slide-more") }

    XCTAssertTrue(ended, "the cue stayed at the end of the slide")
  }

  // MARK: Refit

  /// Catches a slide that keeps its size when the split moves. A smaller pane must refit.
  func testResizingThePaneRefitsTheSlide() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(titled)
    await rig.countResizes()

    let before = try await rig.needFit()

    rig.resize(to: NSSize(width: 640, height: 360))

    let gutter = await rig.scrollGutter()
    let after = try await settledFit(rig) { abs($0.width - (640 - gutter.width)) < 2 }
    let fits = await rig.fitsPane()

    XCTAssertLessThan(after.size, before.size)
    XCTAssertTrue(fits)
  }

  /// Catches a refit that loops or stalls while the split drags. Forty sizes in a row end with
  /// one settled fit for the last size, and the page still answers.
  func testADragOfManySizesSettlesOnTheLastOne() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(longSlide(10))
    await rig.countResizes()

    for step in 0..<40 {
      rig.resize(to: NSSize(width: 1280 - CGFloat(step) * 12, height: 720 - CGFloat(step) * 4))
    }

    let finalWidth = 1280 - 39 * 12.0 - (await rig.scrollGutter()).width

    let settled = await eventuallyAsync {
      guard let fit = await rig.fit() else { return false }

      return abs(fit.width - finalWidth) < 2 && fit.size >= fit.floor
    }

    if !settled { XCTFail("no fit ran at the last size. \(await rig.refitReport())") }

    let fits = await rig.fitsPane()
    let fit = try await rig.needFit()

    XCTAssertTrue(fits || fit.overflow)
  }

  /// Catches a fit measured for one slide that lands on the next. A long slide at its floor is
  /// followed by a short one, which must take the ideal size and show no cue.
  func testAFitForOneSlideNeverLandsOnTheNext() async throws {
    let rig = RemoteRig(size: NSSize(width: 800, height: 500))
    defer { rig.applet.close() }

    await rig.showSlide(longSlide(300))

    let first = try await rig.needFit()

    XCTAssertTrue(first.overflow)

    await rig.showSlide("# Short\n")

    let second = try await rig.needFit()
    let cue = await rig.hasClass("um-slide-more")

    XCTAssertFalse(second.overflow)
    XCTAssertEqual(second.size, second.ideal, accuracy: 0.01)
    XCTAssertFalse(cue)
  }

  // MARK: Document style

  /// Catches a slide's style outliving it. A `show-markdown` with no style argument returns to the
  /// document style.
  func testShowingWithoutTheStyleReturnsToTheDocumentStyle() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(titled)

    let slideHeading = await rig.number(
      "return parseFloat(getComputedStyle(document.body).fontSize)")

    XCTAssertGreaterThan(slideHeading, 30)

    await rig.show("# Plain\n")

    let styled = await rig.hasClass("um-slide")
    let font = await rig.number("return parseFloat(getComputedStyle(document.body).fontSize)")

    XCTAssertFalse(styled)
    XCTAssertEqual(font, 15, accuracy: 0.1)
    XCTAssertFalse(rig.applet.showsSlide)
  }

  /// Catches a user's open that is laid out as a slide because the pane showed one.
  func testAUserOpenInASlidePaneShowsTheDocumentStyle() async throws {
    let rig = RemoteRig(applet: Harness.applet(startDirectory: "/tmp"), size: projector)
    defer { rig.applet.close() }

    let scratch = try Scratch(self)
    let file = try scratch.write("notes.md", Data("# From a file\n".utf8))

    await rig.showSlide(titled)

    let before = rig.applet.content.markdownView?.generation ?? 0

    try rig.applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let shown = await Harness.eventually {
      (rig.applet.content.markdownView?.generation ?? 0) > before
        && rig.applet.content.markdownView?.isRendered == true
    }

    XCTAssertTrue(shown)

    let styled = await rig.hasClass("um-slide")
    let font = await rig.number("return parseFloat(getComputedStyle(document.body).fontSize)")

    XCTAssertFalse(styled)
    XCTAssertEqual(font, 15, accuracy: 0.1)
    XCTAssertFalse(rig.applet.showsSlide)
  }

  // MARK: Speaker notes

  private let notesComment = "<!--um-notes-->"

  /// Catches a speaker note that changes the slide around it. The presenter swaps a slide's notes
  /// for a placeholder comment on a line of its own. A block comment between two lines of a
  /// paragraph, or two list items, would split them into two paragraphs or two lists. The slide
  /// must render as it does with the placeholder taken out.
  func testANotesPlaceholderBetweenLinesLeavesTheSlideAsItIsWithoutIt() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    let cases = [
      ("paragraph lines", "First line\n\(notesComment)\nSecond line", "First line\nSecond line"),
      ("list items", "- one\n\(notesComment)\n- two", "- one\n- two"),
      ("a slide's end", "# Three\n\n\(notesComment)", "# Three"),
    ]

    for (name, noted, plain) in cases {
      await rig.showSlide(plain)

      let expected = await rig.rendered()

      await rig.showSlide(noted)

      let actual = await rig.rendered()

      XCTAssertFalse(expected.isEmpty, name)
      XCTAssertEqual(actual, expected, "a note between \(name) changed the slide")
    }
  }

  /// Catches a viewer that drops a deck's own empty comment. An author writes one between two
  /// lists to keep them apart, and the slide must keep them apart. Only the placeholder leaves.
  func testADecksOwnEmptyCommentStillSplitsTwoLists() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide("- one\n<!---->\n- two")

    let lists = await rig.number("return document.querySelectorAll('ul').length")

    XCTAssertEqual(lists, 2, "the viewer took an author's empty comment for a note")
  }

  /// Catches a placeholder that is dropped where it is not a note. Inside a fence or an indented
  /// code block it is the slide's own code, and inline in a paragraph it never splits one. Only a
  /// block comment on a line of its own is a note.
  func testAPlaceholderInsideCodeStaysAndAnInlineOneSplitsNothing() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    for (name, slide) in [
      ("a fence", "```text\n\(notesComment)\n```"),
      ("indented code", "Lead\n\n    \(notesComment)"),
    ] {
      await rig.showSlide(slide)

      let code = await rig.page("return document.querySelector('pre').textContent") as? String

      XCTAssertEqual(code?.trimmingCharacters(in: .newlines), notesComment, name)
    }

    await rig.showSlide("Some \(notesComment) text")

    let paragraphs = await rig.number("return document.querySelectorAll('p').length")

    XCTAssertEqual(paragraphs, 1)
  }

  /// Catches a note that shows. A tagged comment renders nothing in the deck opened as a document,
  /// and the placeholder renders nothing in the slide. An inline comment tagged `notes:` inside a
  /// paragraph shows no text either.
  func testANotesCommentShowsNothingInTheDocumentOrTheSlide() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.show("# One\n\n<!-- notes: say hello -->\n\nBody\n")

    let document = await rig.visibleText()

    XCTAssertEqual(document, "One Body")

    await rig.showSlide("# One\n\n\(notesComment)\n\nBody\n")

    let slide = await rig.visibleText()

    XCTAssertEqual(slide, "One Body")

    await rig.showSlide("Some <!-- notes: say hello --> more")

    let inline = await rig.visibleText()

    XCTAssertEqual(inline, "Some more")
  }

  // MARK: Refusals

  /// Catches a style value that is accepted. Anything but the named style is refused before any
  /// effect, so the pane keeps what it showed and no handle is made.
  func testAnyOtherStyleValueIsRefusedBeforeAnyEffect() async throws {
    let rig = RemoteRig()
    defer { rig.applet.close() }

    await rig.show("# Kept ZEBRA\n")

    let handles = rig.applet.remote.table.entries.count

    for style: JSONValue in [
      .string("poster"), .string("Slide"), .string(""), .number(1), .bool(true), .null,
      .object([:]),
    ] {
      let box = rig.send(
        "show-markdown", .object(["text": .string("# Lost\n"), "style": style]))
      let error = await rig.failure(box)

      XCTAssertEqual(error?.code, .badArgument, "\(style)")
    }

    let text = await rig.pageText()

    XCTAssertTrue(text.contains("Kept ZEBRA"))
    XCTAssertEqual(rig.applet.remote.table.entries.count, handles)
    XCTAssertFalse(rig.applet.showsSlide)
  }

  /// Catches a schema that bumps, or a style that is required. The viewer stays at 0.0, and an
  /// older viewer's schema, which has no style field, refuses the argument by its name.
  func testTheSchemaStaysAtZeroAndAnOlderViewerRefusesTheStyleByName() throws {
    let schema = TextViewerApplet.remoteSchema

    XCTAssertEqual(schema.version, AppletSchemaVersion(0, 0))

    let command = try XCTUnwrap(schema.commands.first { $0.name == "show-markdown" })

    XCTAssertNotNil(command.arguments.fields["style"])
    XCTAssertEqual(command.arguments.fields["style"]?.isRequired, false)

    let older = AppletObjectSchema(["text": .init(.string(maxBytes: 100))])

    XCTAssertThrowsError(
      try older.validate(["text": .string("# a"), "style": .string("slide")], at: "arguments")
    ) { error in
      let failure = error as? AppletCommandError

      XCTAssertEqual(failure?.code, .badArgument)
      XCTAssertTrue(
        failure?.message.contains("\"style\"") == true, "\(String(describing: failure))")
    }
  }

  /// Catches a scroll or a find that reaches a slide. Both are refused before any effect, and
  /// the same commands work again once a document replaces the slide.
  func testScrollAndFindAreRefusedOnASlideAndWorkOnADocument() async throws {
    let rig = RemoteRig()
    defer { rig.applet.close() }

    await rig.showSlide("# Slide needle\n\nsome words\n")

    let handles = rig.applet.remote.table.entries.count
    let anchor: JSONValue = .object(["kind": .string("line"), "line": .number(1)])

    let scroll = rig.send("scroll", .object(["anchor": anchor]))
    let find = rig.send("find", .object(["query": .string("needle")]))

    let scrollError = await rig.failure(scroll)
    let findError = await rig.failure(find)

    XCTAssertEqual(scrollError?.code, .refused)
    XCTAssertEqual(findError?.code, .refused)
    XCTAssertEqual(rig.applet.remote.table.entries.count, handles)

    await rig.show("# Document needle\n\nsome words\n")

    let allowed = rig.send("find", .object(["query": .string("needle")]))

    _ = try await rig.requireHandle(allowed)
  }

  /// Catches a reply about slide content that names where the page landed. The load's wait carries
  /// a state and nothing else, so no anchor reaches the controller.
  func testNoReplyAboutASlideCarriesAnAnchor() async throws {
    let rig = RemoteRig()
    defer { rig.applet.close() }

    let first = await rig.showSlide("# One\n\ntext\n")
    let handle = try XCTUnwrap(first)
    let sent = rig.send(
      "show-markdown", .object(["text": .string("# Two\n"), "style": .string("slide")]))
    let second = try await rig.requireHandle(sent)

    for id in [handle, second] {
      let fields = await rig.waited(id)

      XCTAssertNotNil(fields)
      XCTAssertNil(fields?["anchor"])
      XCTAssertNil(fields?["count"])
    }
  }

  // MARK: Keys

  /// Catches a slide page that the window's key route cannot find. The route walks up from the
  /// first responder to a view that opts in and returns the view that holds the keyboard. With a
  /// slide on the page and the keyboard in its web view, that walk must end at the page. The route
  /// itself, and the delivery of a recorded event, are `ControllerKeyRouteTests`' in WindowKit,
  /// which needs a fake applet. A real controller's keys need the UI tests.
  func testASlidePageStillGivesTheRouteItsKeys() async throws {
    let rig = RemoteRig()
    defer { rig.applet.close() }

    await rig.showSlide(titled)

    let page = try XCTUnwrap(rig.applet.content.markdownView)
    let styled = await rig.hasClass("um-slide")

    XCTAssertTrue(styled)
    XCTAssertTrue(rig.window.makeFirstResponder(page.webView))
    XCTAssertTrue(holdingBody(rig.window) === page)

    page.isStandby = true

    XCTAssertNil(holdingBody(rig.window), "a standby slide gave its keys")
  }

  /// The view the window's route would give a controller's keys to, or nil when none does.
  private func holdingBody(_ window: NSWindow) -> NSView? {
    guard let responder = window.firstResponder as? NSView else { return nil }

    var view: NSView? = responder

    while let current = view {
      if let body = current as? any ControllerKeyBody, let content = body.controllerKeyContent,
        responder === content || responder.isDescendant(of: content)
      {
        return current
      }

      view = current.superview
    }

    return nil
  }

  // MARK: Storage

  /// Catches the style leaking into a layout file, and a document gaining a new field. The style
  /// rides with the text in the undo-only part. The layout holds neither.
  func testTheStyleRidesWithTheTextInTheUndoPartAndNeverInTheLayout() async throws {
    let rig = RemoteRig(applet: Harness.applet(startDirectory: "/tmp"))
    defer { rig.applet.close() }

    await rig.show("# Plain ZEBRA\n")

    let plainUndo = try JSONEncoder().encode(try undoValue(rig.applet.describe()))

    XCTAssertFalse(String(decoding: plainUndo, as: UTF8.self).contains("slide"))

    await rig.showSlide("# Slide ZEBRA\n")

    let described = rig.applet.describe()
    let layout = String(
      decoding: try JSONEncoder().encode(described.withoutUndoState), as: UTF8.self)
    let undo = String(
      decoding: try JSONEncoder().encode(try undoValue(described)), as: UTF8.self)

    XCTAssertFalse(layout.contains("slide"))
    XCTAssertFalse(layout.contains("ZEBRA"))
    XCTAssertTrue(undo.contains("slide"))
    XCTAssertEqual(described.version, 2)
    XCTAssertTrue(rig.applet.showsSlide)
  }

  /// Catches an undo reopen that returns the slide in the document style.
  func testASlideReopenedByUndoShowsTheSlideStyle() async throws {
    let rig = RemoteRig(applet: Harness.applet(startDirectory: "/tmp"), size: projector)

    await rig.showSlide(titled)

    let described = rig.applet.describe()

    rig.applet.close()

    let reopened = try Harness.restoredDescription(described)
    let again = RemoteRig(applet: reopened, size: projector)

    defer { reopened.close() }

    XCTAssertTrue(reopened.showsSlide)

    reopened.start(origin: .user)

    let rendered = await Harness.eventually { reopened.content.markdownView?.isRendered == true }
    let styled = await again.hasClass("um-slide")
    let fit = await again.fit()

    XCTAssertTrue(rendered)
    XCTAssertTrue(styled)
    XCTAssertGreaterThan(fit?.size ?? 0, 30)
  }

  /// Catches a Reload, after WebKit's content process ends, that brings the slide back as a
  /// document.
  func testReloadAfterTheContentProcessEndsKeepsTheSlideStyle() async throws {
    let rig = RemoteRig(size: projector)
    defer { rig.applet.close() }

    await rig.showSlide(titled)

    let view = try XCTUnwrap(rig.applet.content.markdownView)

    view.onTerminated?()

    XCTAssertTrue(rig.applet.showsSlide)

    let before = view.generation

    rig.applet.reload()

    let rendered = await Harness.eventually {
      guard let current = rig.applet.content.markdownView else { return false }

      return current.generation > before && current.isRendered
    }

    let styled = await rig.hasClass("um-slide")
    let fit = await rig.fit()

    XCTAssertTrue(rendered)
    XCTAssertTrue(styled)
    XCTAssertGreaterThan(fit?.size ?? 0, 30)
  }

  // MARK: Helpers

  private func undoValue(_ description: AppletDescription) throws -> JSONValue {
    try XCTUnwrap(description.undoState?.value(as: JSONValue.self))
  }

  /// Polls an async condition, since the page answers from another process.
  private func eventuallyAsync(
    seconds: Double = 10, _ condition: @MainActor () async -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)

    while ContinuousClock.now < deadline {
      if await condition() { return true }

      try? await Task.sleep(for: .milliseconds(20))
    }

    return await condition()
  }

  private func settledFit(
    _ rig: RemoteRig, until condition: @escaping @MainActor (Fit) -> Bool
  ) async throws -> Fit {
    var found: Fit?

    let reached = await eventuallyAsync {
      guard let fit = await rig.fit(), condition(fit) else { return false }

      found = fit

      return true
    }

    if !reached { XCTFail("the page never refit. \(await rig.refitReport())") }

    if let found { return found }

    return try await rig.needFit()
  }
}
