import AppKit
import AppletKit
import AppletTestSupport
import DocumentTestSupport
import FileWatching
import SourceAccess
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

/// Which of the viewer's bodies give a controller's keys, and where the keyboard goes as the bodies
/// change. The tests use real web views and a real document helper, and they poll where another
/// process answers. A real controller's keys, and a real window's key route, need the UI tests.
@MainActor
final class TextViewerKeyTests: XCTestCase {
  private var windows: [NSWindow] = []

  override func tearDown() async throws {
    for window in windows { window.close() }

    windows = []
  }

  /// A viewer in a window beside a field that stands for a neighbor pane, which a lost keyboard
  /// could fall to.
  private func pane(_ scratch: Scratch) -> (TextViewerApplet, NSTextField, NSWindow) {
    let applet = Harness.applet(
      startDirectory: scratch.url.path, settings: Harness.settings(), host: nil,
      watching: Harness.silentWatch)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
      backing: .buffered, defer: false)
    let neighbor = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))

    window.isReleasedWhenClosed = false
    window.contentView = applet.content
    applet.content.addSubview(neighbor)
    windows.append(window)

    return (applet, neighbor, window)
  }

  private func open(_ applet: TextViewerApplet, _ file: URL, _ scratch: Scratch) async throws {
    try applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let done = await Harness.settled(applet)

    XCTAssertTrue(done)
  }

  private func rendered(_ applet: TextViewerApplet) async -> Bool {
    await Harness.eventually { applet.content.markdownView?.isRendered == true }
  }

  /// The view that gives a controller's keys while it holds the keyboard, or nil when none does.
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

  // MARK: The opt-in

  /// Catches a body that adopts the opt-in when it must not. The Markdown page adopts it. The PDF
  /// view, the text view, the message, the find bar, and the contents sidebar do not, so no key from
  /// them ever reaches a controller. A PDF can hold form fields, and a text body may be edited by a
  /// later change.
  func testOnlyTheMarkdownPageAdoptsTheOptIn() async throws {
    let scratch = try Scratch(self)
    let (applet, _, _) = pane(scratch)
    let content = applet.content

    XCTAssertFalse(content is any ControllerKeyBody)
    XCTAssertFalse(content.pdfView is any ControllerKeyBody)
    XCTAssertFalse(content.textView is any ControllerKeyBody)
    XCTAssertFalse(content.scrollView is any ControllerKeyBody)
    XCTAssertFalse(content.findBar is any ControllerKeyBody)
    XCTAssertFalse(content.sidebar is any ControllerKeyBody)
    XCTAssertFalse(content.documentArea is any ControllerKeyBody)

    let markdown = try scratch.write("a.md", Data("# Page\n".utf8))

    try await open(applet, markdown, scratch)

    let page = try XCTUnwrap(content.markdownView)
    let body: any ControllerKeyBody = page

    XCTAssertTrue(body.controllerKeyContent === page.webView)

    content.show(.message("Opening\u{2026}", offersOpen: false, offersReload: false))

    XCTAssertNil(page.controllerKeyContent, "a message body delivers a key")

    content.show(.markdown)

    XCTAssertNotNil(page.controllerKeyContent)

    page.isStandby = true

    XCTAssertNil(page.controllerKeyContent, "a standby page delivers a key")

    applet.close()
  }

  /// Catches a PDF or a text body that hands a key to a controller. With the keyboard in either, no
  /// view on its path up adopts the opt-in, so the window's route finds no body to give its keys.
  func testAPDFAndATextBodyDeliverNoKey() async throws {
    let scratch = try Scratch(self)
    let pdf = try scratch.write("a.pdf", DocumentFixtures.pdf(pages: ["one"]))
    let rtf = try scratch.write("a.rtf", try DocumentFixtures.rtf(body: "alpha"))

    for (file, kind) in [(pdf, TextViewerBody.pdf), (rtf, TextViewerBody.text)] {
      let (applet, _, window) = pane(scratch)

      try await open(applet, file, scratch)
      XCTAssertEqual(applet.content.body, kind)

      applet.focus()

      XCTAssertTrue(
        (window.firstResponder as? NSView)?.isDescendant(of: applet.content) ?? false,
        "the document does not hold the keyboard")
      XCTAssertNil(holdingBody(window), "a \(kind) body gave a controller its keys")

      applet.close()
    }
  }

  // MARK: Where the keyboard goes

  /// Catches a program's Markdown that replaces a PDF in a focused pane and leaves the keyboard on a
  /// hidden view or a neighbor. The keyboard is in the page at once, with no click or move, so the
  /// bound key reaches the controller.
  func testMarkdownReplacingAPDFTakesTheKeyboardAtOnce() async throws {
    let scratch = try Scratch(self)
    let pdf = try scratch.write("a.pdf", DocumentFixtures.pdf(pages: ["one"]))
    let markdown = try scratch.write("b.md", Data("# Slide\n".utf8))
    let (applet, _, window) = pane(scratch)

    try await open(applet, pdf, scratch)
    applet.focus()
    XCTAssertTrue(
      (window.firstResponder as? NSView)?.isDescendant(of: applet.content.pdfView) == true)

    _ = await
      (try applet.replaceSource(
        withSent: markdown, startDirectory: markdown.deletingLastPathComponent().path)).result

    let page = try XCTUnwrap(applet.content.markdownView)

    XCTAssertFalse(page.isHidden)
    XCTAssertTrue(holdingBody(window) === page, "\(String(describing: window.firstResponder))")

    applet.close()
  }

  /// Catches a first Markdown body in a focused pane that does not take the keyboard. A pane that was
  /// told to focus while it showed nothing takes it once the page shows, and a focus the user moved
  /// stays where it went.
  func testAFirstMarkdownBodyTakesTheKeyboardUnlessTheUserMovedOn() async throws {
    let scratch = try Scratch(self)
    let markdown = try scratch.write("a.md", Data("# Slide\n".utf8))

    for movesOn in [false, true] {
      let (applet, neighbor, window) = pane(scratch)

      applet.focus()

      if movesOn { XCTAssertTrue(window.makeFirstResponder(neighbor)) }

      try applet.replaceSource(with: markdown, startDirectory: scratch.url.path)

      let shown = await rendered(applet)
      XCTAssertTrue(shown)

      if movesOn {
        XCTAssertNil(holdingBody(window), "the page took the keyboard from where the user moved it")
      } else {
        XCTAssertNotNil(holdingBody(window), "\(String(describing: window.firstResponder))")
      }

      applet.close()
    }
  }

  /// Catches a message body that lets the keyboard fall to a neighbor pane, or that keeps the
  /// controller's keys from returning. With the keyboard in the page, a message holds it in the pane
  /// and never moves it to the neighbor. The page takes it back when Markdown returns. A user who
  /// moved to the neighbor during the message is not pulled back.
  func testAMessageBetweenMarkdownBodiesParksTheKeyboardInThePane() async throws {
    let scratch = try Scratch(self)
    let markdown = try scratch.write("a.md", Data("# Slide\n".utf8))

    for movesOn in [false, true] {
      let (applet, neighbor, window) = pane(scratch)

      try await open(applet, markdown, scratch)

      let shown = await rendered(applet)
      XCTAssertTrue(shown)

      applet.focus()
      XCTAssertNotNil(holdingBody(window))

      applet.content.show(.message("Opening\u{2026}", offersOpen: false, offersReload: false))

      XCTAssertTrue(
        window.firstResponder === applet.content.documentArea,
        "the keyboard left the pane: \(String(describing: window.firstResponder))")
      XCTAssertNil(holdingBody(window), "a message body gave a controller its keys")

      if movesOn { XCTAssertTrue(window.makeFirstResponder(neighbor)) }

      applet.content.show(.markdown)

      if movesOn {
        XCTAssertNil(holdingBody(window), "the page pulled the keyboard back")
      } else {
        XCTAssertNotNil(holdingBody(window), "the keys did not return with the page")
      }

      applet.close()
    }
  }

  /// Catches a message body or its margin that takes a click's keyboard itself. The host holds the
  /// keyboard only while it parks it, so the view leaves a click to its pane, and the next Markdown
  /// page does not take the keyboard from where it was. In the window, the pane gets the click and
  /// asks the viewer for focus, which a window test proves. While parked, a key the host does not
  /// handle makes no beep.
  func testAClickOnAMessageNeverTakesTheKeyboardUnlessItIsParked() async throws {
    let scratch = try Scratch(self)
    let markdown = try scratch.write("a.md", Data("# Slide\n".utf8))
    let (applet, neighbor, window) = pane(scratch)
    let host = applet.content.documentArea

    try await open(applet, markdown, scratch)

    let shown = await rendered(applet)
    XCTAssertTrue(shown)

    XCTAssertTrue(window.makeFirstResponder(neighbor))
    applet.content.show(.message("Opening\u{2026}", offersOpen: false, offersReload: false))

    XCTAssertFalse(host.acceptsFirstResponder, "the host takes a click while it parks nothing")

    window.contentView?.layoutSubtreeIfNeeded()

    let spot = host.convert(NSPoint(x: 2, y: 2), to: nil)
    let click = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: spot, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))

    XCTAssertTrue(host.hitTest(host.superview?.convert(spot, from: nil) ?? spot) != nil)
    window.sendEvent(click)

    XCTAssertTrue(
      (window.firstResponder as? NSText)?.delegate === neighbor, "a click took the keyboard")

    applet.content.show(.markdown)

    XCTAssertTrue(
      (window.firstResponder as? NSText)?.delegate === neighbor, "the page took the keyboard back")

    applet.focus()
    applet.content.show(.message("Opening\u{2026}", offersOpen: false, offersReload: false))

    XCTAssertTrue(window.firstResponder === host)
    XCTAssertTrue(host.acceptsFirstResponder)

    applet.content.show(.markdown)

    XCTAssertNotNil(holdingBody(window))
    XCTAssertFalse(host.acceptsFirstResponder, "the host still takes the keyboard once it let go")

    applet.close()
  }

  /// Catches a Markdown member whose keys stay off after its page's process ended and it reloaded.
  /// The ended-process message holds the keyboard in the pane, and the page takes it back when the
  /// reload shows it.
  func testAReloadAfterTheProcessEndedKeepsTheKeysLive() async throws {
    let scratch = try Scratch(self)
    let markdown = try scratch.write("a.md", Data("# Slide\n".utf8))
    let (applet, _, window) = pane(scratch)

    try await open(applet, markdown, scratch)

    let shown = await rendered(applet)
    XCTAssertTrue(shown)

    applet.focus()

    let page = try XCTUnwrap(applet.content.markdownView)

    guard MarkdownRig.killContentProcess(of: page) else {
      throw XCTSkip("the web content process could not be ended here")
    }

    let ended = await Harness.eventually { Harness.message(applet)?.contains("stopped") == true }
    XCTAssertTrue(ended)
    XCTAssertTrue(window.firstResponder === applet.content.documentArea)

    applet.reload()

    let back = await rendered(applet)
    XCTAssertTrue(back)
    XCTAssertNotNil(holdingBody(window), "the keys did not return after the reload")

    applet.close()
  }

  /// Catches a Markdown page replaced by another that hides the web view, or loses the keyboard.
  /// The new page is shown and holds the keyboard the old one held.
  func testMarkdownReplacingMarkdownNeverHidesThePageOrLosesTheKeyboard() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("a.md", Data("# One\n".utf8))
    let second = try scratch.write("b.md", Data("# Two\n".utf8))
    let (applet, _, window) = pane(scratch)

    try await open(applet, first, scratch)

    let shown = await rendered(applet)
    XCTAssertTrue(shown)

    applet.focus()
    _ = await
      (try applet.replaceSource(
        withSent: second, startDirectory: second.deletingLastPathComponent().path)).result

    let page = try XCTUnwrap(applet.content.markdownView)

    XCTAssertFalse(page.isHidden)
    XCTAssertTrue(holdingBody(window) === page)

    applet.close()
  }
}
