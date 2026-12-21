import AppKit
import AppletKit
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// Made-up content process ids for the web views of a test, so a test decides which pages share a
/// process. A view the test named none for reads `others`, and nil reads as a macOS that reports
/// none. Nothing is ever signalled: no id has a path or an identity.
@MainActor
final class FakeProcesses {
  var ids: [ObjectIdentifier: pid_t] = [:]
  var others: pid_t? = 100

  func set(_ id: pid_t?, for view: WKWebView) {
    ids[ObjectIdentifier(view)] = id
  }

  func read(_ view: WKWebView) -> pid_t? {
    ids[ObjectIdentifier(view)] ?? others
  }

  var services: BrowserServices {
    var hang = HangPolicy()

    hang.process = WebContentProcess(
      pathOf: { _ in nil }, sample: { _ in nil }, identify: { _ in nil },
      readIdentifier: { [self] in read($0) })

    return .testing(hang: hang)
  }
}

/// A page whose content process serves a waiting dialog leaves the accessibility tree and never
/// takes the keyboard, and comes back when the dialog ends. The dialogs are the pane's own, held as a
/// page would raise them, and `FakeProcesses` decides which pages share a process, so a test can
/// build a case WebKit does not make on demand, such as a tab in another pane that shares one. One
/// test runs a real alert in a real opener and reads the real process ids.
///
/// These tests read the pane's answers to an assistive client directly. They cannot prove what
/// VoiceOver does with them, which is left to a person.
@MainActor
final class BrowserPageWaitTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/opener":
      return Pages.page("Opener", "<p>opener</p>")

    case "/popup":
      return Pages.page("Popup", "<p>popup</p>")

    case "/log":
      return Pages.page(
        "Log",
        """
        <style>body { margin: 0; height: 2000px }</style>
        <script>
        window.log = [];
        function note(e) {
          window.log.push([e.type, e.isTrusted, navigator.userActivation.isActive, e.clientX || 0]);
        }
        for (const t of ['mousedown', 'mouseup', 'click', 'wheel', 'keydown']) {
          addEventListener(t, note, { capture: true, passive: true });
        }
        </script>
        """)

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private func make(_ fake: FakeProcesses? = nil) async throws -> BrowserHarness {
    let harness = try await BrowserHarness.make(
      services: fake?.services ?? .testing(), hosting: .focusedWindow, handler: Self.pages)

    harness.window?.contentView?.layoutSubtreeIfNeeded()

    return harness
  }

  /// Loads the opener and opens a pop-up from it, which opens selected, with the keyboard in it.
  private func openerAndPopUp(_ harness: BrowserHarness) async throws -> (BrowserTab, BrowserTab) {
    await harness.load("/opener", expecting: "Opener")

    let opener = harness.tab

    await harness.run("window.open('/popup')")
    await harness.host.until("the pop-up loads") {
      harness.applet.tabCount == 2 && harness.applet.title == "Popup" && !harness.tab.isLoading
    }

    let popup = harness.tab
    let window = try XCTUnwrap(harness.window)

    window.contentView?.layoutSubtreeIfNeeded()
    window.makeFirstResponder(popup.webView)

    XCTAssertTrue(holds(popup.webView, in: window), "the keyboard is not in the pop-up")

    return (opener, popup)
  }

  /// Holds a dialog for `tab`, as a page's alert would be held. Nothing in the page waits on it.
  @discardableResult
  private func ask(in tab: BrowserTab, _ harness: BrowserHarness) -> PageDialog {
    let dialog = PageDialog(kind: .alert, message: "Synthetic", source: "127.0.0.1", tab: tab) {
      _ in
    }

    harness.applet.tab(tab, present: dialog)

    return dialog
  }

  private func holds(_ view: NSView, in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder as? NSView else { return false }

    return responder === view || responder.isDescendant(of: view)
  }

  private func reaches(_ children: [Any]?, _ view: NSView) -> Bool {
    (children ?? []).contains {
      ($0 as AnyObject) === view || (($0 as? NSView)?.isDescendant(of: view) ?? false)
    }
  }

  /// Every list of children an assistive client can ask the pane for.
  private func everyList(_ content: BrowserView) -> [(String, [Any]?)] {
    let count = content.accessibilityArrayAttributeCount(.children)

    return [
      ("children", content.accessibilityChildren()),
      ("navigation order", content.accessibilityChildrenInNavigationOrder().map { $0 as [Any] }),
      (
        "indexed children",
        content.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count)
      ),
    ]
  }

  /// The middle of `view`, in screen coordinates, as a hit test names a point.
  private func screenCenter(of view: NSView, in window: NSWindow) -> NSPoint {
    window.convertPoint(
      toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
  }

  /// Catches a page under its own dialog card that any list of children, or a hit test, still
  /// reaches. An assistive client that reached it would wait on a process that answers nothing.
  /// The card holds the keyboard, and a focus of the pane puts it there, not in the page.
  func testAPageUnderItsOwnCardIsOutOfEveryListAndTheHitTestFindsTheCard() async throws {
    let harness = try await make()
    defer { harness.stop() }

    await harness.load("/opener", expecting: "Opener")

    let content = harness.applet.content
    let page = harness.tab.webView
    let window = try XCTUnwrap(harness.window)

    window.contentView?.layoutSubtreeIfNeeded()

    for (name, list) in everyList(content) {
      XCTAssertTrue(reaches(list, page), "the \(name) never held the page")
    }

    ask(in: harness.tab, harness)

    for (name, list) in everyList(content) {
      XCTAssertFalse(reaches(list, page), "the \(name) reach the page under its card")
      XCTAssertTrue(reaches(list, content.dialogView), "the \(name) leave out the card")
      XCTAssertFalse(reaches(list, content.waitNote), "the \(name) hold the note under a card")
    }

    XCTAssertEqual(content.accessibilityIndex(ofChild: page), NSNotFound)

    let hit = try XCTUnwrap(content.accessibilityHitTest(screenCenter(of: page, in: window)))

    XCTAssertTrue(
      (hit as AnyObject) === content.dialogView
        || ((hit as? NSView)?.isDescendant(of: content.dialogView) ?? false),
      "a hit test over the page found \(hit)")
    XCTAssertTrue(holds(content.dialogView, in: window), "the card does not hold the keyboard")

    window.makeFirstResponder(content.addressField)
    harness.applet.focus()

    XCTAssertTrue(
      holds(content.dialogView, in: window), "a focus of the pane put the keyboard elsewhere")
    window.makeFirstResponder(page)

    XCTAssertFalse(holds(page, in: window), "the page under its card took the keyboard")
  }

  /// Catches a pop-up whose opener waits in a real alert in a background tab, with no card over the
  /// pop-up, that stays in reach or keeps the keyboard. The pop-up shares the opener's content
  /// process, read through WebKit itself. The note stands in, names the opener's tab, and holds the
  /// keyboard. After the opener's dialog is settled, with no call that shows a card and no
  /// reselection, the pop-up is back and has the keyboard again. A layout change names the note as
  /// it takes the page's place, and the page as it comes back, which is what moves VoiceOver's
  /// cursor. What VoiceOver does with it is left to a person.
  func testAPopUpWhoseOpenerWaitsInARealAlertLeavesUntilTheAnswer() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    let content = harness.applet.content
    let window = try XCTUnwrap(harness.window)
    var posted: [NSView] = []

    content.postLayoutChange = { posted.append($0) }

    let alert = Task { @MainActor in
      _ = try? await opener.webView.evaluateJavaScript("alert('x'); 1")
    }

    await harness.eventually("the opener's alert is held") {
      harness.applet.dialogs.first(for: opener) != nil
    }

    XCTAssertNotNil(opener.contentProcessID, "this macOS reports no content process")
    XCTAssertEqual(
      opener.contentProcessID, popup.contentProcessID, "the pop-up has its own process")
    XCTAssertTrue(PageWaits.tab(keeping: popup) === opener)
    XCTAssertEqual(content.standIn, .note)
    XCTAssertTrue(window.firstResponder === content.waitNote, "the keyboard stayed in the pop-up")
    XCTAssertTrue(posted.last === content.waitNote, "the layout change named \(posted)")
    XCTAssertEqual(
      content.waitNote.accessibilityValue() as? String,
      "This page waits on a dialog in the tab \u{201C}Opener\u{201D}. Select that tab to answer it."
    )

    for (name, list) in everyList(content) {
      XCTAssertFalse(reaches(list, popup.webView), "the \(name) reach the waiting pop-up")
      XCTAssertTrue(reaches(list, content.waitNote), "the \(name) leave out the note")
    }

    let hit = content.accessibilityHitTest(screenCenter(of: popup.webView, in: window))

    XCTAssertTrue(
      (hit as AnyObject?) === content.waitNote,
      "a hit test over the page found \(String(describing: hit))")

    let dialog = try XCTUnwrap(harness.applet.dialogs.first(for: opener))

    harness.applet.dialogs.settle(dialog, .accepted)

    _ = await alert.value

    XCTAssertTrue(harness.tab === popup, "the settle selected another tab")
    XCTAssertEqual(content.standIn, .page)
    XCTAssertTrue(reaches(content.accessibilityChildren(), popup.webView), "the pop-up stayed out")
    XCTAssertFalse(reaches(content.accessibilityChildren(), content.waitNote), "the note stayed")
    XCTAssertTrue(holds(popup.webView, in: window), "the keyboard did not go back to the pop-up")
    XCTAssertTrue(posted.last === popup.webView, "the layout change named \(posted)")
  }

  /// Catches a path that gives the keyboard to a page whose process serves another tab's waiting
  /// dialog: a focus of the pane, Escape in the address bar, a typed load, a selection, a tab a link
  /// opens, lost content, a pop-up's insertion, and a click on the page area. Each leaves the
  /// keyboard on the note.
  func testEveryPathThatGivesThePageTheKeyboardLeavesItOnTheNote() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    let content = harness.applet.content
    let window = try XCTUnwrap(harness.window)

    ask(in: opener, harness)

    XCTAssertTrue(window.firstResponder === content.waitNote, "the dialog left the pop-up the keys")

    window.makeFirstResponder(content.addressField)
    harness.applet.focus()

    XCTAssertTrue(window.firstResponder === content.waitNote, "a focus of the pane")

    content.focusAddress()

    let editor = try XCTUnwrap(content.addressField.currentEditor() as? NSTextView)

    _ = content.control(
      content.addressField, textView: editor,
      doCommandBy: #selector(NSResponder.cancelOperation(_:)))

    XCTAssertTrue(window.firstResponder === content.waitNote, "Escape in the address bar")

    harness.applet.submit(address: harness.server.url("/typed").absoluteString)

    XCTAssertTrue(window.firstResponder === content.waitNote, "a typed load")

    await harness.host.until("the typed load finishes") {
      harness.applet.title == "TYPED" && !harness.tab.isLoading
    }

    XCTAssertTrue(window.firstResponder === content.waitNote, "a finished load")

    let clicks = TrustedInput.clickEvents(
      at: popup.webView.convert(NSPoint(x: 20, y: 20), to: nil), count: 1,
      windowNumber: window.windowNumber)

    for event in clicks { window.sendEvent(event) }

    XCTAssertTrue(window.firstResponder === content.waitNote, "a click on the page area")
    XCTAssertFalse(popup.webView.acceptsFirstResponder)

    harness.applet.selectTab(at: 0)
    harness.applet.selectTab(at: 1)

    XCTAssertTrue(window.firstResponder === content.waitNote, "a selection")

    XCTAssertTrue(harness.applet.openLink(harness.server.url("/linked")))
    XCTAssertTrue(window.firstResponder === content.waitNote, "a tab a link opened")

    await harness.host.until("the linked tab loads") {
      harness.applet.title == "LINKED" && !harness.tab.isLoading
    }

    await harness.run("window.open('/inserted')")
    await harness.host.until("the inserted pop-up opens") { harness.applet.tabCount == 4 }

    XCTAssertTrue(window.firstResponder === content.waitNote, "a pop-up's insertion")

    let shown = harness.tab

    shown.webViewWebContentProcessDidTerminate(shown.webView)

    XCTAssertTrue(window.firstResponder === content.waitNote, "lost content")
    XCTAssertTrue(harness.tab === shown)

    // AppKit hands the keyboard to the window itself when a view refuses it, so a refusal shows as
    // a keyboard that is not in the page.
    window.makeFirstResponder(harness.tab.webView)

    XCTAssertFalse(holds(harness.tab.webView, in: window), "a direct focus call")
  }

  /// Catches lost content that drops a keyboard the note held. The page that comes back runs in
  /// another process, so it answers, and the keyboard goes to it, as it would have from the page.
  func testLostContentGivesTheKeyboardTheNoteHeldToTheNewPage() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    let content = harness.applet.content
    let window = try XCTUnwrap(harness.window)

    fake.set(100, for: opener.webView)
    fake.set(100, for: popup.webView)
    fake.others = 200

    ask(in: opener, harness)

    XCTAssertTrue(window.firstResponder === content.waitNote)

    popup.webViewWebContentProcessDidTerminate(popup.webView)

    XCTAssertEqual(content.standIn, .page, "the new page is still out of reach")
    XCTAssertTrue(holds(popup.webView, in: window), "the keyboard did not reach the new page")
  }

  /// What a page logged of the input it received, as rows of type, trusted, active, and x.
  private func log(_ tab: BrowserTab) async -> [[Any]] {
    let text = try? await tab.webView.evaluateJavaScript("JSON.stringify(window.log)") as? String

    return text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [[Any]] } ?? []
  }

  /// The rows of `kind` at about `x`, as type, trusted, and active.
  private func rows(_ log: [[Any]], _ kinds: Set<String>, near x: Double) -> [String] {
    log.compactMap { row in
      guard let type = row[0] as? String, kinds.contains(type),
        let at = row[3] as? Double, abs(at - x) < 5
      else { return nil }

      return "\(type) trusted=\(row[1]) active=\(row[2])"
    }
  }

  /// Catches a program's click or scroll on a page whose process waits on another tab's real alert
  /// that is refused, moves the keyboard, or reaches the page otherwise than the user's does. The
  /// UI test `testAPopUpWhoseOpenerWaitsInAnAlertAnswersQueriesAndGetsTheKeyboardBack` shows
  /// WebKit holds the user's click on such a page and delivers it with activation once the alert
  /// ends. Here the program's click and scroll go to WebKit the same way, the keyboard stays on the
  /// note, and the page's log after the answer holds the click with activation. A program's key
  /// press and typed text are refused, as the user's keys land on the note.
  ///
  /// WebKit holds the scroll the same way and delivers it after the answer. A wheel sent before the
  /// page's first frame is committed is dropped whether the page waits or not, so the test waits
  /// for that first.
  ///
  /// A click sent through this harness's window never reaches even a page that answers, since the
  /// window is never on screen, so the user's side is the UI test's to show.
  func testAProgramsClickAndScrollOnAWaitingPageArriveAfterTheAnswerAndItsKeysAreRefused()
    async throws
  {
    let harness = try await make()
    defer { harness.stop() }

    await harness.load("/opener", expecting: "Opener")

    let opener = harness.tab

    await harness.run("window.open('/log')")
    await harness.host.until("the pop-up loads") {
      harness.applet.tabCount == 2 && harness.applet.title == "Log" && !harness.tab.isLoading
    }

    let popup = harness.tab
    let content = harness.applet.content
    let window = try XCTUnwrap(harness.window)
    let driver = ControllerDriver(harness)

    window.contentView?.layoutSubtreeIfNeeded()
    window.makeFirstResponder(popup.webView)
    driver.powers = [.browserNavigation, .browserInput]
    harness.applet.tabOwners = [popup.id: driver.grant]

    let reference = popup.id.replyText

    // WebKit drops a wheel that reaches a page before its first frame is committed, waiting or not,
    // and the app has no signal for that. A hidden window runs no animation frames, but it still
    // runs rendering updates, which call an intersection observer. Two in a row leave the first frame
    // committed.
    let ready = try await popup.webView.callAsyncJavaScript(
      """
      const tick = () => new Promise(done => {
        const watcher = new IntersectionObserver(() => { watcher.disconnect(); done(true) })
        watcher.observe(document.body)
      })
      const bound = new Promise(done => setTimeout(() => done(false), 5000))
      return await Promise.race([tick().then(tick), bound])
      """, contentWorld: .page)

    XCTAssertEqual(ready as? Bool, true, "the pop-up ran two rendering updates")

    let alert = Task { @MainActor in
      _ = try? await opener.webView.evaluateJavaScript("alert('x'); 1")
    }

    await harness.eventually("the opener's alert is held") {
      harness.applet.dialogs.first(for: opener) != nil
    }

    XCTAssertTrue(window.firstResponder === content.waitNote)

    let click = driver.send("click", ["x": .number(200), "y": .number(30)], on: reference)
    let scroll = driver.send(
      "scroll", ["x": .number(200), "y": .number(30), "delta-y": .number(40)], on: reference)
    let key = driver.send("press-key", ["key": .string("a")], on: reference)
    let typed = driver.send("type-text", ["text": .string("b")], on: reference)

    if case .failure(let error)? = click { XCTFail("the click was refused: \(error.message)") }
    if case .failure(let error)? = scroll { XCTFail("the scroll was refused: \(error.message)") }

    for (name, result) in [("press-key", key), ("type-text", typed)] {
      guard case .failure(let error)? = result else {
        XCTFail("\(name) went through: \(String(describing: result))")
        continue
      }

      XCTAssertEqual(error.code, .failed)
      XCTAssertTrue(error.message.contains("\u{201C}Opener\u{201D}"), error.message)
    }

    XCTAssertTrue(window.firstResponder === content.waitNote, "the input moved the keyboard")

    harness.applet.dialogs.settle(
      try XCTUnwrap(harness.applet.dialogs.first(for: opener)), .accepted)
    _ = await alert.value

    // WebKit holds the click and the scroll and sends them once the process answers. Each read is
    // a round trip, so the page shows them within a few of them. The bound only ends the reads, and
    // the assertions below say what was missing.
    let deadline = ContinuousClock.now + .seconds(5)

    while ContinuousClock.now < deadline {
      let rows = await log(popup)

      if rows.contains(where: { $0[0] as? String == "click" }),
        rows.contains(where: { $0[0] as? String == "wheel" })
      {
        break
      }

      await Task.yield()
    }

    let rowsSeen = await log(popup)
    let pointer: Set<String> = ["mousedown", "mouseup", "click"]

    XCTAssertEqual(
      rows(rowsSeen, pointer, near: 200),
      ["mousedown trusted=1 active=1", "mouseup trusted=1 active=0", "click trusted=1 active=0"],
      "the program's click did not arrive as WebKit delivers a held click. The page saw \(rowsSeen)"
    )
    XCTAssertEqual(
      rows(rowsSeen, ["wheel"], near: 200).map { $0.hasPrefix("wheel trusted=1 ") }, [true],
      "the program's scroll did not arrive after the answer as one trusted wheel. The page saw "
        + "\(rowsSeen)")
    XCTAssertFalse(rowsSeen.contains { $0[0] as? String == "keydown" }, "a key reached the page")
  }

  /// Catches a refusal or a note that names a tab the asker may not read. A program hears the
  /// title of a waiting tab in its own pane, which it can list, and only that a tab in another pane
  /// waits, since that tab may be one the user opened. The user hears every title. A page under its
  /// own dialog says so, and a page nothing keeps waiting has no block. A title is never longer than
  /// a read's reply allows.
  func testAPageBlockNamesTheWaitingTabOnlyToWhoMayReadIt() async throws {
    let fake = FakeProcesses()
    let first = try await make(fake)
    let second = try await make(fake)
    defer {
      first.stop()
      second.stop()
    }

    await first.load("/opener", expecting: "Opener")

    let opener = first.tab

    first.applet.openTab()
    await first.load("/popup", expecting: "Popup")

    let shown = first.tab
    let program = AppletCaller(grant: "connection 1")

    XCTAssertNil(first.applet.pageBlock(of: shown, for: program))

    let own = ask(in: shown, first)

    XCTAssertEqual(first.applet.pageBlock(of: shown, for: program), .ownDialog)

    first.applet.dialogs.settle(own, .accepted)

    let same = ask(in: opener, first)

    XCTAssertEqual(first.applet.pageBlock(of: shown, for: program), .tab("Opener"))
    XCTAssertEqual(first.applet.pageBlock(of: shown, for: nil), .tab("Opener"))

    first.applet.dialogs.settle(same, .accepted)

    await second.load("/other-pane", expecting: "OTHER-PANE")
    ask(in: second.tab, second)

    XCTAssertEqual(first.applet.pageBlock(of: shown, for: program), .otherPane)

    guard case .tab(let title)? = first.applet.pageBlock(of: shown, for: nil) else {
      return XCTFail("the user does not hear the other pane's tab")
    }

    XCTAssertEqual(title, "OTHER-PANE")
    XCTAssertLessThanOrEqual(title.count, BrowserApplet.replyTitleLimit)
    XCTAssertEqual(
      first.applet.content.waitNote.accessibilityValue() as? String,
      "This page waits on a dialog in the tab \u{201C}OTHER-PANE\u{201D}. Select that tab to answer it."
    )
  }

  /// Catches a controller's key press to a page whose process serves a dialog in another pane that
  /// names that pane's tab, or that goes through. The refusal says the tab is in another pane.
  func testAControllersKeysToAPageWaitingOnAnotherPaneAreRefusedWithoutItsTitle() async throws {
    let fake = FakeProcesses()
    let first = try await make(fake)
    let second = try await make(fake)
    defer {
      first.stop()
      second.stop()
    }

    let driver = ControllerDriver(first)

    driver.powers = [.browserNavigation, .browserInput]

    let (reference, owned) = try driver.open("/popup")

    await first.host.until("the controller's tab loads") {
      owned.pageTitle == "Popup" && !owned.isLoading
    }

    await second.load("/secret", expecting: "SECRET")
    ask(in: second.tab, second)

    let result = driver.send("press-key", ["key": .string("a")], on: reference)

    guard case .failure(let error)? = result else {
      return XCTFail("the key went through: \(String(describing: result))")
    }

    XCTAssertEqual(error.code, .failed)
    XCTAssertTrue(error.message.contains("another pane"), error.message)
    XCTAssertFalse(error.message.contains("SECRET"), error.message)
  }

  /// Catches a note that takes the keyboard while the page is in reach or under its card, and a
  /// click on a gap in the toolbar that moves the keyboard.
  func testTheNoteTakesTheKeyboardOnlyWhileThePageIsOutWithNoCard() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    let content = harness.applet.content
    let window = try XCTUnwrap(harness.window)

    XCTAssertFalse(content.waitNote.acceptsFirstResponder)

    window.makeFirstResponder(content.waitNote)

    XCTAssertTrue(window.firstResponder !== content.waitNote, "the note took it in reach")

    window.makeFirstResponder(popup.webView)

    let gap = content.toolbar.convert(NSPoint(x: 2, y: content.toolbar.bounds.midY), to: nil)

    for event in TrustedInput.clickEvents(at: gap, count: 1, windowNumber: window.windowNumber) {
      window.sendEvent(event)
    }

    XCTAssertTrue(holds(popup.webView, in: window), "a click on the toolbar moved the keyboard")

    let dialog = ask(in: opener, harness)

    XCTAssertTrue(content.waitNote.acceptsFirstResponder, "the note refused with no card")

    harness.applet.dialogs.settle(dialog, .accepted)

    ask(in: popup, harness)

    XCTAssertEqual(content.standIn, .card)
    XCTAssertFalse(content.waitNote.acceptsFirstResponder, "the note took it under the card")
  }

  /// Catches a note that draws, a focus ring included, which would cover the page a sighted user
  /// still sees.
  func testTheNoteDrawsNothingWhileItHoldsTheKeyboard() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, _) = try await openerAndPopUp(harness)
    let note = harness.applet.content.waitNote

    ask(in: opener, harness)

    XCTAssertTrue(harness.window?.firstResponder === note)
    XCTAssertEqual(note.focusRingType, .none)
    XCTAssertEqual(note.focusRingMaskBounds, .zero)
    XCTAssertGreaterThan(note.bounds.width * note.bounds.height, 0, "the note has no area")

    let bitmap = try XCTUnwrap(note.bitmapImageRepForCachingDisplay(in: note.bounds))

    note.cacheDisplay(in: note.bounds, to: bitmap)

    for x in stride(from: 0, to: bitmap.pixelsWide, by: 7) {
      for y in stride(from: 0, to: bitmap.pixelsHigh, by: 7) {
        XCTAssertEqual(
          bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0, 0, "the note drew at \(x), \(y)")
      }
    }
  }

  /// Catches a page's own dialog whose keyboard or layout change ends on the note, since the
  /// dialog's start announces itself before the card shows. It also catches a keyboard that moves
  /// twice when the card is answered, and one that moves while the page still reads as waiting.
  func testAPagesOwnDialogEndsOnTheCardAndItsAnswerMovesTheKeyboardOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    await harness.load("/opener", expecting: "Opener")

    let content = harness.applet.content
    let page = harness.tab.webView
    let window = try XCTUnwrap(harness.window)
    var posted: [NSView] = []

    content.postLayoutChange = { posted.append($0) }

    ask(in: harness.tab, harness)

    XCTAssertTrue(posted.last === content.dialogView, "the layout change named \(posted)")
    XCTAssertFalse(posted.contains { $0 === content.waitNote }, "a layout change named the note")
    XCTAssertTrue(holds(content.dialogView, in: window))
    XCTAssertTrue(window.firstResponder !== content.waitNote)

    var moves: [Bool] = []
    let watch = window.observe(\.firstResponder) { _, _ in
      MainActor.assumeIsolated { moves.append(harness.applet.content.pageBlock == nil) }
    }

    defer { watch.invalidate() }

    content.dialogView.accept()

    XCTAssertEqual(moves, [true], "the keyboard moved \(moves.count) times")
    XCTAssertTrue(holds(page, in: window))
    XCTAssertTrue(posted.last === page, "the layout change named \(posted)")
  }

  /// Catches a tab in another pane whose page shares a process with a page that waits in its own
  /// dialog. That pane hears the dialog start, its page leaves, and the keyboard moves to its note.
  /// The other pane's close dismisses the dialog with no call that shows a card, and the page comes
  /// back with its keyboard. WebKit made no such pair on demand in a probe, so the shared process is
  /// made up, and the test pins the announcement, not a reproduced bug.
  func testATabInAnotherPaneThatSharesTheProcessLeavesAndComesBackWhenThatPaneCloses() async throws
  {
    let fake = FakeProcesses()
    let first = try await make(fake)
    let second = try await make(fake)
    defer {
      first.stop()
      second.stop()
    }

    await first.load("/opener", expecting: "Opener")
    await second.load("/popup", expecting: "Popup")

    let content = first.applet.content
    let window = try XCTUnwrap(first.window)

    XCTAssertTrue(holds(first.tab.webView, in: window))

    ask(in: second.tab, second)

    XCTAssertEqual(content.standIn, .note)
    XCTAssertTrue(window.firstResponder === content.waitNote)
    XCTAssertEqual(
      content.waitNote.accessibilityValue() as? String,
      "This page waits on a dialog in the tab \u{201C}Popup\u{201D}. Select that tab to answer it.")

    second.applet.close()

    XCTAssertEqual(content.standIn, .page)
    XCTAssertTrue(holds(first.tab.webView, in: window), "the keyboard did not come back")
  }

  /// Catches a page that a load moved to another process and that stays out of reach while its
  /// opener's dialog waits. The page answers again, and the note gives it back the keyboard.
  func testAPageThatALoadMovesToAnotherProcessComesBackWithItsKeyboard() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    let content = harness.applet.content
    let window = try XCTUnwrap(harness.window)

    ask(in: opener, harness)

    XCTAssertTrue(window.firstResponder === content.waitNote)

    fake.set(300, for: popup.webView)
    await harness.run("location.href = '/moved'")
    await harness.host.until("the moved page loads") {
      harness.applet.title == "MOVED" && !harness.tab.isLoading
    }

    XCTAssertEqual(content.standIn, .page)
    XCTAssertTrue(holds(popup.webView, in: window), "the keyboard did not come back")
  }

  /// Catches a rule that misses a page when the process id is unreadable. The opener chain stands
  /// in, both ways and over two hops, and a tab outside the chain stays in reach.
  func testWithNoProcessIdTheWholeOpenerChainLeavesAndOtherTabsStay() async throws {
    let fake = FakeProcesses()

    fake.others = nil

    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, middle) = try await openerAndPopUp(harness)

    await harness.run("window.open('/last')")
    await harness.host.until("the second pop-up loads") {
      harness.applet.tabCount == 3 && harness.applet.title == "LAST" && !harness.tab.isLoading
    }

    let last = harness.tab

    harness.applet.openTab()
    await harness.load("/other", expecting: "OTHER")

    let other = harness.tab
    let dialog = ask(in: opener, harness)

    XCTAssertTrue(PageWaits.tab(keeping: last) === opener, "two hops down")
    XCTAssertTrue(PageWaits.tab(keeping: middle) === opener, "one hop down")
    XCTAssertNil(PageWaits.tab(keeping: other), "a tab outside the chain")

    harness.applet.dialogs.settle(dialog, .accepted)
    ask(in: last, harness)

    XCTAssertTrue(PageWaits.tab(keeping: opener) === last, "two hops up")
    XCTAssertNil(PageWaits.tab(keeping: other))
  }

  // MARK: Capture, PDF, and find

  /// A capture of each target, in order, each answered before the call returns or nil. A capture
  /// that asks WebKit of a page whose process waits finishes only after the dialog ends.
  private func captureAtOnce(
    _ harness: BrowserHarness, _ targets: [CaptureTarget], as caller: AppletCaller? = nil
  ) -> [CaptureResult?] {
    let answered = Answered(count: targets.count)

    for (index, target) in targets.enumerated() {
      harness.applet.capture(
        CaptureRequest(target: target, caller: CaptureCaller(identity: caller), scale: 2)
      ) { answered.results[index] = $0 }
    }

    return answered.results
  }

  @MainActor
  private final class Answered {
    var results: [CaptureResult?]

    init(count: Int) {
      results = Array(repeating: nil, count: count)
    }
  }

  private func captured(_ harness: BrowserHarness, _ target: CaptureTarget) async -> CaptureResult {
    await withCheckedContinuation { continuation in
      harness.applet.capture(CaptureRequest(target: target, scale: 2)) {
        continuation.resume(returning: $0)
      }
    }
  }

  private func failure(_ result: CaptureResult?) -> CaptureFailure? {
    guard case .failure(let failure)? = result else { return nil }

    return failure
  }

  /// Catches a capture, a PDF, or a find of a pop-up whose opener waits in a real alert that asks
  /// WebKit and waits on the opener's process, which runs to the host's time bound. Each is refused
  /// before the call returns. A capture fails with `pageBlocked`, and a PDF and a find with
  /// `failed`, the code a page under its own dialog gets. Each refusal names the opener's tab and
  /// says to answer it there, not on the page itself. The pop-up captures and writes a PDF both
  /// before the alert and after its answer.
  func testACaptureAPdfAndAFindOfAPopUpWhoseOpenerWaitsAreRefusedAtOnceNamingTheOpener()
    async throws
  {
    let harness = try await make()
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    let driver = ControllerDriver(harness)

    driver.powers = [.browserNavigation, .paneCapture]
    harness.applet.tabOwners = [popup.id: driver.grant]

    let reference = popup.id.replyText

    try await assertPopUpOutputs(harness, driver, on: reference, "before the alert")

    let alert = Task { @MainActor in
      _ = try? await opener.webView.evaluateJavaScript("alert('x'); 1")
    }

    await harness.eventually("the opener's alert is held") {
      harness.applet.dialogs.first(for: opener) != nil
    }

    XCTAssertTrue(PageWaits.tab(keeping: popup) === opener, "the pop-up has its own process")

    let named = "the page waits on a dialog in the tab \u{201C}Opener\u{201D}. Answer it there."
    let targets: [CaptureTarget] = [.tab, .pane, .fullPage]
    let users = captureAtOnce(harness, targets)
    let program = captureAtOnce(harness, [.tab], as: driver.grant)[0]

    for (target, result) in zip(targets, users) {
      XCTAssertNotNil(result, "the \(target) capture waited on the opener's process")
      XCTAssertEqual(failure(result)?.reason, .pageBlocked, "\(target)")
      XCTAssertEqual(failure(result)?.message, named, "\(target)")
    }

    XCTAssertNotNil(program, "the program's capture waited on the opener's process")
    XCTAssertEqual(failure(program)?.reason, .pageBlocked)
    XCTAssertEqual(failure(program)?.message, named, "a tab of its own pane is named")

    for (name, arguments) in [("pdf", [String: JSONValue]()), ("find", ["text": .string("x")])] {
      let error = driver.error(driver.send(name, arguments, on: reference))

      XCTAssertEqual(error?.code, .failed, name)
      XCTAssertTrue(
        error?.message.contains("\u{201C}Opener\u{201D}") == true, error?.message ?? name)
      XCTAssertTrue(error?.message.contains("Answer it there") == true, error?.message ?? name)
      XCTAssertFalse(error?.message.contains("of its own") == true, error?.message ?? name)
    }

    XCTAssertEqual(harness.applet.results.count(on: popup.id), 0, "a refused call held a handle")

    let dialog = try XCTUnwrap(harness.applet.dialogs.first(for: opener))

    harness.applet.dialogs.settle(dialog, .accepted)
    _ = await alert.value

    try await assertPopUpOutputs(harness, driver, on: reference, "after the answer")
  }

  /// The pop-up's tab and pane captures come back as images, and its PDF reads back as one.
  private func assertPopUpOutputs(
    _ harness: BrowserHarness, _ driver: ControllerDriver, on reference: String, _ when: String
  ) async throws {
    for target in [CaptureTarget.tab, .pane] {
      let result = await captured(harness, target)

      XCTAssertNil(failure(result), "the \(target) capture failed \(when)")
    }

    let fields = try driver.fields(driver.send("pdf", on: reference))

    guard case .string(let handle)? = fields["handle"] else {
      return XCTFail("the PDF answered no handle \(when): \(fields)")
    }

    let outcome = try await driver.outcome(of: handle, on: reference)

    guard case .text(let text) = outcome else {
      return XCTFail("the PDF failed \(when): \(outcome)")
    }

    XCTAssertTrue(text.hasPrefix("%PDF-"), "the PDF \(when) is no PDF")

    _ = driver.send("discard-result", ["handle": .string(handle)], on: reference)
  }

  /// Catches a capture or a PDF refusal that tells a program the title of a tab in another pane,
  /// which may be one the user opened, and a refusal that still holds once the pages run in two
  /// processes. A program hears only that the waiting tab is in another pane. The user's own
  /// capture names it. When the other pane's page has a process of its own, the program's page
  /// captures and writes a PDF.
  func testACaptureAndAPdfOfAPageWaitingOnAnotherPaneNameItOnlyToTheUser() async throws {
    let fake = FakeProcesses()
    let first = try await make(fake)
    let second = try await make(fake)
    defer {
      first.stop()
      second.stop()
    }

    let driver = ControllerDriver(first)

    driver.powers = [.browserNavigation, .paneCapture]

    let (reference, owned) = try driver.open("/popup")

    await first.host.until("the controller's tab loads") {
      owned.pageTitle == "Popup" && !owned.isLoading
    }

    await second.load("/secret", expecting: "SECRET")
    ask(in: second.tab, second)

    let program = captureAtOnce(first, [.tab], as: driver.grant)[0]
    let user = captureAtOnce(first, [.tab])[0]

    XCTAssertEqual(failure(program)?.reason, .pageBlocked)
    XCTAssertEqual(
      failure(program)?.message,
      "the page waits on a dialog in a tab in another pane. Answer it there.")
    XCTAssertEqual(
      failure(user)?.message,
      "the page waits on a dialog in the tab \u{201C}SECRET\u{201D}. Answer it there.")
    XCTAssertEqual(
      failure(program)?.userMessage, failure(user)?.message,
      "the notice the user reads of the program's failure does not name the tab")

    let error = driver.error(driver.send("pdf", on: reference))

    XCTAssertEqual(error?.code, .failed)
    XCTAssertTrue(error?.message.contains("another pane") == true, error?.message ?? "")
    XCTAssertFalse(error?.message.contains("SECRET") == true, error?.message ?? "")

    fake.set(200, for: second.tab.webView)

    let separate = await captured(first, .tab)

    XCTAssertNil(failure(separate), "a page in its own process was refused")

    let fields = try driver.fields(driver.send("pdf", on: reference))

    guard case .string(let handle)? = fields["handle"] else {
      return XCTFail("the PDF answered no handle: \(fields)")
    }

    guard case .text(let text) = try await driver.outcome(of: handle, on: reference) else {
      return XCTFail("the PDF of a page in its own process failed")
    }

    XCTAssertTrue(text.hasPrefix("%PDF-"))
  }

  // MARK: A page in fullscreen

  private static let dismissedOpener =
    "uniterm dismissed the dialog in the tab \u{201C}Opener\u{201D}. A page in fullscreen shares that "
    + "tab's process and cannot answer while the dialog waits."

  /// A window that stands in for WebKit's fullscreen window. It is on screen, so the page reads as
  /// filling it, and it closes with the test.
  private func screenWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()

    addTeardownBlock { @MainActor in window.close() }

    return window
  }

  /// Makes `tab`'s page read as filling `window`, as WebKit's fullscreen window would hold it.
  private func fillTheScreen(with tab: BrowserTab, in window: NSWindow?) {
    tab.fullscreenStateOf = { _ in .inFullscreen }
    tab.fullscreenStateChanged()
    tab.fullscreenWindow = window

    addTeardownBlock { @MainActor in tab.fullscreenStateOf = { $0.fullscreenState } }
  }

  /// What a script returned once it went on.
  private final class Resumed {
    var value: String?
  }

  /// Lets every task the main actor holds run, so a dismissal put off by one turn has had its turn.
  private func settle() async {
    for _ in 0..<3 { await Task { @MainActor in }.value }
  }

  /// Catches a real alert in an opener whose pop-up fills the screen, which leaves the screen taken,
  /// the card out of reach, and every snapshot of the app waiting on the pop-up. On every macOS build
  /// probed, no exit could finish while the alert waited. The alert is dismissed, so the opener's
  /// script goes on with the answer a closed card gives. The pane's banner and the status bar name
  /// the tab, and the pop-up is not asked to leave. Whether VoiceOver reads the banner is left to a
  /// person.
  func testAnAlertThatStartsWhileAPopUpOfItsProcessFillsTheScreenIsDismissedAndNamed() async throws
  {
    let harness = try await make()
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)
    var asked = 0

    popup.cancelFullscreenWindow = { _ in asked += 1 }
    fillTheScreen(with: popup, in: screenWindow())

    let resumed = Resumed()

    Task { @MainActor in
      resumed.value =
        (try? await opener.webView.evaluateJavaScript("alert('x'); 'resumed'")) as? String
    }

    await harness.eventually("the opener's script goes on") { resumed.value != nil }

    XCTAssertEqual(resumed.value, "resumed")
    XCTAssertEqual(
      opener.contentProcessID, popup.contentProcessID, "the pop-up has its own process")
    XCTAssertNil(harness.applet.dialogs.first(for: opener))
    XCTAssertEqual(harness.host.recording.banners.last??.text, Self.dismissedOpener)
    XCTAssertTrue(
      harness.host.recording.posts.contains {
        $0.level == .warning && $0.text == Self.dismissedOpener
      },
      "the status bar keeps no record. \(harness.host.recording.posts)")
    XCTAssertEqual(asked, 0, "the pop-up was asked to leave, which waits on the process")
    XCTAssertTrue(popup.isUp)
  }

  /// Catches a dialog left waiting because the page that fills the screen is in another pane. The
  /// dialog's own pane dismisses it and shows the banner. The shared process is made up, since WebKit
  /// made no such pair on demand in a probe.
  func testADialogWhosePageFillsTheScreenFromAnotherPaneIsDismissedThere() async throws {
    let fake = FakeProcesses()
    let first = try await make(fake)
    let second = try await make(fake)
    defer {
      first.stop()
      second.stop()
    }

    await first.load("/opener", expecting: "Opener")
    await second.load("/popup", expecting: "Popup")

    fillTheScreen(with: second.tab, in: screenWindow())

    let dialog = ask(in: first.tab, first)

    await first.eventually("the dialog is dismissed") { dialog.isAnswered }

    XCTAssertNil(first.applet.dialogs.first(for: first.tab))
    XCTAssertEqual(first.host.recording.banners.last??.text, Self.dismissedOpener)
    XCTAssertTrue(second.host.recording.banners.isEmpty, "the banner went to the page's pane")
  }

  /// Catches a dialog dismissed when nothing holds the screen for it: the page's fullscreen window
  /// is gone, as after a tab switch on macOS 26, or the page that fills the screen runs in another
  /// process. The user can reach the card in both, so the dialog waits for them.
  func testADialogWaitsWhenNoPageOfItsProcessHoldsTheScreen() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)

    fillTheScreen(with: popup, in: nil)

    let first = ask(in: opener, harness)

    await settle()

    XCTAssertFalse(first.isAnswered, "a dialog nothing covers was dismissed")

    harness.applet.dialogs.settle(first, .accepted)
    fake.set(200, for: popup.webView)
    popup.fullscreenWindow = screenWindow()

    let second = ask(in: opener, harness)

    await settle()

    XCTAssertFalse(second.isAnswered, "a dialog of another process was dismissed")
    XCTAssertTrue(harness.host.recording.banners.isEmpty)
  }

  /// Catches a closed tab's page, still in WebKit's fullscreen window, that holds the screen for its
  /// opener's dialog. No tab holds the page, so it is known by its process. The dialog is dismissed,
  /// and the bound on the page never offers to end that process, which would end the opener's page.
  /// A page known by a process that started at another time is a later process that reused the id,
  /// and serves no dialog.
  func testAClosedPageInFullscreenHasTheDialogOfItsProcessDismissed() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    await harness.load("/opener", expecting: "Opener")

    let timer = ManualHangTimer()
    let process = WebContentProcess(
      pathOf: { _ in nil }, sample: { _ in nil },
      identify: { ContentProcessIdentity(pid: $0, startedMicroseconds: 1) },
      readIdentifier: { _ in nil })
    let closed = { (started: Int) in
      ClosedFullscreenSubject(
        title: "Popup", holdsUnsentInput: false,
        identity: ContentProcessIdentity(pid: 100, startedMicroseconds: started), spinSample: nil,
        process: process, screenWindow: self.screenWindow(), paneWindow: harness.window)
    }
    let subject = closed(1)
    let reused = closed(2)
    let bound = FullscreenBound(policy: timer.policy)

    FullscreenWatches.adopt(bound, for: subject, policy: timer.policy)
    addTeardownBlock { @MainActor in bound.pageLeft() }

    let dialog = ask(in: harness.tab, harness)

    XCTAssertTrue(subject.waitsOnAnotherTabsDialog)
    XCTAssertFalse(reused.waitsOnAnotherTabsDialog, "a reused process id was taken for the page's")

    await harness.eventually("the dialog is dismissed") { dialog.isAnswered }

    XCTAssertEqual(harness.host.recording.banners.last??.text, Self.dismissedOpener)
  }

  /// Catches an opener whose run ended while its dialog waited, and whose dialog a fullscreen page of
  /// its process meets, that is dismissed so its scripted page resumes on the answer, or rebuilt with
  /// a notice that hides what the rebuild did. The rebuild is the one the user's own answer gives. It
  /// ends the tab's process, and the fullscreen page that shares it, so the notice says both. The
  /// shared process is made up, and no process is signalled.
  func testAnOpenerDueARebuildIsRebuiltAndTheNoticeSaysThePageEnded() async throws {
    let fake = FakeProcesses()
    let harness = try await make(fake)
    defer { harness.stop() }

    let (opener, popup) = try await openerAndPopUp(harness)

    fillTheScreen(with: popup, in: screenWindow())
    harness.applet.rebuildWaiting.insert(opener.id)

    let dialog = ask(in: opener, harness)

    await harness.eventually("the opener is rebuilt") {
      !harness.applet.rebuildWaiting.contains(opener.id)
    }

    let rebuilt =
      "uniterm rebuilt the tab \u{201C}Opener\u{201D}, whose run had ended while its dialog waited. "
      + "A page in fullscreen shared that tab's process, and that page ended too."

    XCTAssertTrue(dialog.isAnswered)
    XCTAssertNil(harness.applet.dialogs.first(for: opener))
    XCTAssertEqual(harness.host.recording.banners.last??.text, rebuilt)
    XCTAssertTrue(
      harness.host.recording.posts.contains { $0.level == .warning && $0.text == rebuilt },
      "the status bar keeps no record. \(harness.host.recording.posts)")
  }
}
