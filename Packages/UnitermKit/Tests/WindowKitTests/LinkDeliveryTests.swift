import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// Stands in for the browser. It records the links the window gives it, and it can refuse them.
@MainActor
final class LinkFakeApplet: FakeApplet, URLTabOpening {
  private(set) var links: [URL] = []
  var accepts = true

  func openLink(_ url: URL) -> Bool {
    links.append(url)

    return accepts
  }
}

/// A link a pane sends to its window. The window walks to the nearest pane that opens it, gives it
/// the link, and moves focus there. Panes are fixture applets, so no web view or other app starts.
@MainActor
final class LinkDeliveryTests: XCTestCase {
  private var fixture: WalkFixture!

  override func setUpWithError() throws {
    fixture = try WalkFixture()
  }

  override func tearDown() async throws {
    fixture.cleanUp()
  }

  private let web = URL(string: "https://example.com/page")!

  private func click(
    _ link: URL, in controller: MainWindowController, from pane: NodeID,
    caller: LinkCaller = .user, lifetime: LinkLifetime = LinkLifetime()
  ) async throws -> LinkOpenOutcome {
    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane))
    let request = LinkRequest(url: link, caller: caller, lifetime: lifetime)

    return await controller.applet(applet, in: pane, openLink: request)
  }

  private func browser(
    _ controller: MainWindowController, _ pane: NodeID
  ) throws -> LinkFakeApplet {
    try XCTUnwrap(controller.paneArea.applet(for: pane) as? LinkFakeApplet)
  }

  /// Catches a link that lands in a farther browser, or in none, or leaves focus where it was. The
  /// nearer browser takes the link as a new tab, and the keyboard moves to its pane.
  func testALinkGoesToTheNearestBrowserAndFocusFollows() async throws {
    let controller = try fixture.window(first: "origin")
    let origin = controller.focusedPane
    let near = try fixture.add("browser", to: controller, from: origin)
    let far = try fixture.add("browser", to: controller, from: near)

    controller.paneArea.focus(origin)

    let outcome = try await click(web, in: controller, from: origin)

    XCTAssertEqual(outcome, .opened)
    XCTAssertEqual(try browser(controller, near).links, [web])
    XCTAssertEqual(try browser(controller, far).links, [])
    XCTAssertEqual(controller.focusedPane, near)
    XCTAssertTrue(fixture.box.asked.isEmpty)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
  }

  /// Catches a window that treats a local address as anything but a web link. A terminal shows a
  /// notice for one on remote output and still sends it, so the walk must open it like any other:
  /// in the nearest browser, with no question. Foundation finds no host in `http:127.1`, and the
  /// window still routes it by its scheme.
  func testALocalAddressGoesToTheNearestBrowserWithNoQuestion() async throws {
    let controller = try fixture.window(first: "origin")
    let origin = controller.focusedPane
    let near = try fixture.add("browser", to: controller, from: origin)
    let local = try XCTUnwrap(URL(string: "http://127.1/"))
    let schemeOnly = try XCTUnwrap(URL(string: "http:127.1"))

    controller.paneArea.focus(origin)

    let outcome = try await click(local, in: controller, from: origin)

    controller.paneArea.focus(origin)

    let second = try await click(schemeOnly, in: controller, from: origin)

    XCTAssertEqual([outcome, second], [.opened, .opened])
    XCTAssertEqual(try browser(controller, near).links, [local, schemeOnly])
    XCTAssertTrue(fixture.box.asked.isEmpty)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
  }

  /// Catches a link clicked inside a browser that leaves its pane. The origin is checked first, so
  /// the pane opens it as its own new tab even when another browser is as close.
  func testALinkFromABrowserStaysInThatBrowser() async throws {
    let controller = try fixture.window(first: "browser")
    let origin = controller.focusedPane
    let other = try fixture.add("browser", to: controller, from: origin)

    let outcome = try await click(web, in: controller, from: origin)

    XCTAssertEqual(outcome, .opened)
    XCTAssertEqual(try browser(controller, origin).links, [web])
    XCTAssertEqual(try browser(controller, other).links, [])
  }

  /// Catches a link with no browser that opens another app without asking, or one that does not
  /// ask again. The question names the app. A no opens nothing, and a yes hands the link over.
  func testALinkWithNoBrowserAsksAndOpensTheSystemBrowserOnlyOnYes() async throws {
    let controller = try fixture.window()
    let origin = controller.focusedPane

    fixture.box.answer = false

    let declined = try await click(web, in: controller, from: origin)

    XCTAssertEqual(declined, .cancelled)
    XCTAssertEqual(fixture.box.asked.count, 1)
    XCTAssertTrue(try XCTUnwrap(fixture.box.asked.first).title.contains("Fixture Browser"))
    XCTAssertTrue(fixture.handoff.opened.isEmpty)

    fixture.box.answer = true

    let accepted = try await click(web, in: controller, from: origin)

    XCTAssertEqual(accepted, .opened)
    XCTAssertEqual(fixture.handoff.opened, [web])
  }

  /// Catches a `mailto:` link that asks, or that goes to a browser pane because one is near. It opens
  /// the mail app with no question.
  func testAMailtoLinkOpensTheMailAppWithoutAskingEvenBesideABrowser() async throws {
    let controller = try fixture.window(first: "browser")
    let browserPane = controller.focusedPane
    let origin = try fixture.add("origin", to: controller, from: browserPane)
    let mail = try XCTUnwrap(URL(string: "mailto:a@example.com"))

    let outcome = try await click(mail, in: controller, from: origin)

    XCTAssertEqual(outcome, .opened)
    XCTAssertTrue(fixture.box.asked.isEmpty)
    XCTAssertEqual(fixture.handoff.opened, [mail])
    XCTAssertEqual(try browser(controller, browserPane).links, [])
  }

  /// Catches a non-web scheme from a browser pane that opens without a question. The window names
  /// the app and asks, as it does for any link no pane opens.
  func testAnAppSchemeFromABrowserAsksBeforeOpeningTheApp() async throws {
    let controller = try fixture.window(first: "browser")
    let origin = controller.focusedPane
    let ssh = try XCTUnwrap(URL(string: "ssh://host.example"))

    fixture.box.answer = false

    let outcome = try await click(ssh, in: controller, from: origin)

    XCTAssertEqual(outcome, .cancelled)
    XCTAssertEqual(fixture.box.asked.count, 1)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
    XCTAssertEqual(try browser(controller, origin).links, [])
  }

  /// Catches a link the chosen pane refuses that still moves focus or counts as opened. The window
  /// reports a refusal and leaves the keyboard alone.
  func testALinkThePaneRefusesIsRefusedAndFocusStays() async throws {
    let controller = try fixture.window(first: "browser")
    let browserPane = controller.focusedPane
    let origin = try fixture.add("origin", to: controller, from: browserPane)

    try browser(controller, browserPane).accepts = false
    controller.paneArea.focus(origin)

    let outcome = try await click(web, in: controller, from: origin)

    XCTAssertEqual(outcome, .refused)
    XCTAssertEqual(controller.focusedPane, origin)
  }

  /// Catches a window with no router that drops a click silently. It says so.
  func testAWindowWithNoRouterRefusesAndSaysSo() async throws {
    let controller = try fixture.window()

    fixture.windows.routedOpener = nil

    let outcome = try await click(web, in: controller, from: controller.focusedPane)

    XCTAssertEqual(outcome, .refused)
    XCTAssertTrue(fixture.box.asked.isEmpty)
  }

  /// Catches a program's open that ends in another app. A controller's navigate to `mailto:` or
  /// another app's scheme is refused, asks nothing, and hands nothing to the system.
  func testAProgramsLinkNeverHandsOffToAnotherApp() async throws {
    let controller = try fixture.window(first: "browser")
    let origin = controller.focusedPane

    for text in ["mailto:a@example.com", "ssh://host.example"] {
      let outcome = try await click(
        try XCTUnwrap(URL(string: text)), in: controller, from: origin, caller: .program)

      XCTAssertEqual(outcome, .refused, text)
    }

    XCTAssertTrue(fixture.box.asked.isEmpty)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
  }

  /// Catches a link that arrives with an origin already gone and still asks or opens.
  func testALinkWhoseOriginAlreadyEndedIsCancelledBeforeAnyQuestion() async throws {
    let controller = try fixture.window()
    let lifetime = LinkLifetime()

    lifetime.end()

    let outcome = try await click(
      web, in: controller, from: controller.focusedPane, lifetime: lifetime)

    XCTAssertEqual(outcome, .cancelled)
    XCTAssertTrue(fixture.box.asked.isEmpty)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
  }

  /// Catches a question that outlives its origin. The sheet is up, the origin ends, and the question
  /// ends as a cancel. Nothing opens.
  func testTheQuestionEndsWhenItsOriginEnds() async throws {
    let controller = try fixture.window()
    let pane = controller.focusedPane
    let lifetime = LinkLifetime()

    fixture.box.holds = true

    let clicking = Task { @MainActor in
      try await click(web, in: controller, from: pane, lifetime: lifetime)
    }

    await fixture.box.nextQuestion()

    lifetime.end()

    let outcome = try await clicking.value

    XCTAssertEqual(outcome, .cancelled)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
  }

  /// Catches a late yes that opens an app for an origin that is gone. Here the question ignores the
  /// end, as a sheet that could not be dismissed would, so the router's own recheck is what keeps
  /// the app closed.
  func testALateYesAfterTheOriginEndedOpensNothing() async throws {
    let controller = try fixture.window()
    let pane = controller.focusedPane
    let lifetime = LinkLifetime()

    fixture.box.holds = true
    fixture.box.ignoresLifetime = true

    let clicking = Task { @MainActor in
      try await click(web, in: controller, from: pane, lifetime: lifetime)
    }

    await fixture.box.nextQuestion()

    lifetime.end()
    fixture.box.answer(true)

    let outcome = try await clicking.value

    XCTAssertEqual(outcome, .cancelled)
    XCTAssertTrue(fixture.handoff.opened.isEmpty)
  }

  /// Catches a second question queued on one window that outlives its origin. The second waits for
  /// the first. Its origin ends while it waits, so it never shows. The first still opens on yes.
  func testAQueuedQuestionWhoseOriginEndedNeverShows() async throws {
    let controller = try fixture.window()
    let pane = controller.focusedPane
    let other = try XCTUnwrap(URL(string: "https://example.org/other"))
    let first = LinkLifetime()
    let second = LinkLifetime()

    fixture.box.holds = true

    let firstClick = Task { @MainActor in
      try await click(web, in: controller, from: pane, lifetime: first)
    }

    await fixture.box.nextQuestion()

    let secondClick = Task { @MainActor in
      try await click(other, in: controller, from: pane, lifetime: second)
    }

    await Task.yield()
    second.end()

    let secondOutcome = try await secondClick.value

    XCTAssertEqual(secondOutcome, .cancelled)
    XCTAssertEqual(fixture.box.asked.count, 1, "the second question showed")

    fixture.box.answer(true)

    let firstOutcome = try await firstClick.value

    XCTAssertEqual(firstOutcome, .opened)
    XCTAssertEqual(fixture.handoff.opened, [web])
    XCTAssertEqual(fixture.box.asked.count, 1)
  }

  /// Catches two live questions on one window that show at once. The second asks only after the
  /// first is answered.
  func testTwoQuestionsOnOneWindowAskOneAfterTheOther() async throws {
    let controller = try fixture.window()
    let pane = controller.focusedPane
    let other = try XCTUnwrap(URL(string: "https://example.org/other"))

    fixture.box.holds = true

    let firstClick = Task { @MainActor in
      try await click(web, in: controller, from: pane)
    }

    await fixture.box.nextQuestion()

    let secondClick = Task { @MainActor in
      try await click(other, in: controller, from: pane)
    }

    await Task.yield()
    await Task.yield()

    XCTAssertEqual(fixture.box.asked.count, 1)

    fixture.box.answer(true)

    await fixture.box.nextQuestion()

    XCTAssertEqual(fixture.box.asked.count, 2)

    fixture.box.answer(false)

    let outcomes = try await [firstClick.value, secondClick.value]

    XCTAssertEqual(outcomes, [.opened, .cancelled])
    XCTAssertEqual(fixture.handoff.opened, [web])
  }

  /// Posts the window's own copy of one refused link and returns what the window's bar holds
  /// afterward. A message that took a turn on the bar is on `display`. The restore notices never do.
  private func assertPosted(
    _ text: String, in controller: MainWindowController, since before: Int,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let center = controller.statusCenter
    let added = Array(center.history.dropFirst(before))

    XCTAssertEqual(added.map(\.text), [text], file: file, line: line)
    XCTAssertEqual(added.map(\.level), [.warning], file: file, line: line)
    XCTAssertEqual(added.map(\.source), [.uniterm], file: file, line: line)
    XCTAssertEqual(center.display?.message.text, text, file: file, line: line)
  }

  /// Catches a refused link that tells the user nothing. A scheme no app opens is refused from a
  /// pane click, and the window's bar takes one normal warning that names the scheme.
  func testALinkNoAppOpensPostsOneWarningOnTheBar() async throws {
    let controller = try fixture.window()
    let before = controller.statusCenter.history.count
    let target = try XCTUnwrap(URL(string: "ssh://host.example"))

    fixture.handoff.app = nil

    let outcome = try await click(target, in: controller, from: controller.focusedPane)

    XCTAssertEqual(outcome, .refused)
    assertPosted("No app opens ssh links.", in: controller, since: before)
  }

  /// Catches a hand-off that fails after the user said yes, in silence.
  func testAHandOffThatFailsPostsOneWarningOnTheBar() async throws {
    let controller = try fixture.window()
    let before = controller.statusCenter.history.count

    fixture.handoff.succeeds = false

    let outcome = try await click(web, in: controller, from: controller.focusedPane)

    XCTAssertEqual(outcome, .refused)
    assertPosted("Fixture Browser could not open the link.", in: controller, since: before)
  }

  /// Catches a file address that opens nothing and says nothing. The router answers with a new
  /// pane, which a link never takes, so the window says it did not open the address.
  func testAFileLinkThatWantsANewPanePostsOneWarningOnTheBar() async throws {
    let controller = try fixture.window()
    let before = controller.statusCenter.history.count
    let file = try fixture.textFile("a.txt")

    let outcome = try await click(file, in: controller, from: controller.focusedPane)

    XCTAssertEqual(outcome, .refused)
    assertPosted("uniterm did not open \(file.absoluteString).", in: controller, since: before)
  }

  /// Catches a chosen pane that cannot take the link, such as one that closed or changed applet
  /// since the walk, and refuses without a word.
  func testAPaneThatCannotTakeTheLinkPostsOneWarningOnTheBar() async throws {
    fixture.box.browserTakesNoLinks = true

    let controller = try fixture.window(first: "browser")
    let before = controller.statusCenter.history.count

    let outcome = try await click(web, in: controller, from: controller.focusedPane)

    XCTAssertEqual(outcome, .refused)
    assertPosted("No pane could take the link.", in: controller, since: before)
  }

  /// Catches a window with no router that refuses without saying why.
  func testAWindowWithNoRouterPostsOneWarningOnTheBar() async throws {
    let controller = try fixture.window()
    let before = controller.statusCenter.history.count

    fixture.windows.routedOpener = nil

    let outcome = try await click(web, in: controller, from: controller.focusedPane)

    XCTAssertEqual(outcome, .refused)
    assertPosted("uniterm cannot open links from this pane.", in: controller, since: before)
  }
}
