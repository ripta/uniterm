import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A link the window sends to the browser, and a Cmd-click inside it. Pages are local, and no test
/// reaches the network.
@MainActor
final class BrowserLinkTests: XCTestCase {
  private nonisolated static let handler: FixtureServer.Handler = { request in
    switch request.path {
    case "/linked":
      return Pages.page("Linked")

    case "/second":
      return Pages.page("Second")

    default:
      return Pages.page("Home")
    }
  }

  private func make(dataStore: WKWebsiteDataStore = .nonPersistent()) async throws
    -> BrowserHarness
  {
    try await BrowserHarness.make(
      dataStore: dataStore, hosting: .window, handler: Self.handler)
  }

  /// Catches a link that replaces the selected tab, lands at the end, or stays in the background. The
  /// new tab goes right after the selected one, takes the selection, and loads the address.
  func testALinkOpensASelectedTabRightAfterTheSelectedOne() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.openTab()
    harness.applet.openTab()
    harness.applet.selectTab(at: 0)

    let first = harness.tab

    XCTAssertTrue(harness.applet.openLink(harness.server.url("/linked")))
    XCTAssertEqual(harness.applet.tabCount, 4)
    XCTAssertEqual(harness.applet.selectedTabIndex, 1)
    XCTAssertTrue(harness.applet.tabs[0] === first)

    await harness.host.until("the linked page shows") {
      harness.applet.title == "Linked" && !harness.tab.isLoading
    }

    XCTAssertEqual(harness.applet.publishedTabs.selected, harness.tab.id)
  }

  /// Catches a link tab that does not share the browser's one website data store, which would log the
  /// user out of a site the link leads to.
  func testALinkTabUsesTheBrowsersSharedWebsiteDataStore() async throws {
    let store = WKWebsiteDataStore.nonPersistent()
    let harness = try await make(dataStore: store)
    defer { harness.stop() }

    XCTAssertTrue(harness.applet.openLink(harness.server.url("/linked")))
    XCTAssertTrue(harness.tab.webView.configuration.websiteDataStore === store)
  }

  /// Catches a scheme the browser refuses that opens as a link tab anyway. The refusal posts and no
  /// tab opens.
  func testALinkTheBrowserRefusesOpensNoTabAndSaysWhy() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.host.recording.forgetSent()

    for address in ["file:///etc/hosts", "javascript:alert(1)", "ftp://example.com/x"] {
      XCTAssertFalse(harness.applet.openLink(try XCTUnwrap(URL(string: address))), address)
    }

    XCTAssertEqual(harness.applet.tabCount, 1)
    XCTAssertEqual(harness.posts.count, 3)
    XCTAssertTrue(harness.posts.allSatisfy { $0.level == .warning })
  }

  /// Catches a link sent to a pane that closed. It opens no tab.
  func testALinkToAClosedPaneOpensNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.close()

    harness.host.recording.forgetSent()

    XCTAssertFalse(harness.applet.openLink(harness.server.url("/linked")))
    XCTAssertEqual(harness.applet.tabCount, 1)
    XCTAssertEqual(harness.posts.count, 1, "a refused link said nothing")
  }

  /// Catches a Cmd-click that WebKit delivers as a navigation, which would load in place. A real
  /// mouse-up and the command modifier open a tab right after this one, select it, and leave the
  /// page where it was.
  func testACommandClickDeliveredAsANavigationOpensATabInThePane() async throws {
    let harness = try await make()
    defer { harness.stop() }

    await harness.load("/second", expecting: "Second")

    let source = harness.tab
    let target = harness.server.url("/linked")

    harness.tab.noteMouseUp()

    let policy = decide(target, modifiers: .command, in: harness)

    XCTAssertEqual(policy, .cancel)
    XCTAssertEqual(harness.applet.tabCount, 2)
    XCTAssertEqual(harness.applet.selectedTabIndex, 1)
    XCTAssertEqual(source.webView.url, harness.server.url("/second"))

    await harness.host.until("the linked page shows") { harness.applet.title == "Linked" }
  }

  /// Catches a script's click that carries the command modifier. Only a real mouse-up makes a click
  /// the user's, so the navigation goes on as any page's own and no tab opens.
  func testACommandNavigationWithNoMouseUpOpensNoTab() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let policy = decide(harness.server.url("/linked"), modifiers: .command, in: harness)

    XCTAssertEqual(policy, .allow)
    XCTAssertEqual(harness.applet.tabCount, 1)
  }

  /// Catches a plain click, or one with another modifier, that opens a tab. Only the command
  /// modifier does. The navigation stays in the tab.
  func testAClickWithoutTheCommandModifierNavigatesTheTab() async throws {
    let harness = try await make()
    defer { harness.stop() }

    for modifiers: NSEvent.ModifierFlags in [[], .shift, .option, .control] {
      harness.tab.noteMouseUp()

      XCTAssertEqual(
        decide(harness.server.url("/linked"), modifiers: modifiers, in: harness), .allow)
    }

    XCTAssertEqual(harness.applet.tabCount, 1)
  }

  /// Catches a Cmd-click on a link that is not a web address, which the tab would open as a tab. A
  /// `mailto:` link still takes the hand-off path, which asks the window.
  func testACommandClickOnAnAppLinkStillHandsOffToTheWindow() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.tab.noteMouseUp()

    let policy = decide(
      try XCTUnwrap(URL(string: "mailto:a@example.com")), modifiers: .command, in: harness)

    XCTAssertEqual(policy, .cancel)
    XCTAssertEqual(harness.applet.tabCount, 1)

    await harness.host.until("the window is asked") {
      harness.host.recording.openedLinks == [URL(string: "mailto:a@example.com")!]
    }
  }

  /// Catches a Cmd-click whose link sits in a subframe, which the page chose, and one WebKit sends
  /// as a new window instead of a navigation. The first opens no tab. The second leaves the tab to
  /// the window path, so this gate opens none either, and the navigation goes on.
  func testACommandClickInASubframeOrAsANewWindowOpensNoTabHere() async throws {
    let harness = try await make()
    defer { harness.stop() }

    for frames in [Frames.subframeSource, .noTarget] {
      harness.tab.noteMouseUp()

      XCTAssertEqual(
        decide(
          harness.server.url("/linked"), modifiers: .command, frames: frames, in: harness),
        .allow, "\(frames)")
    }

    XCTAssertEqual(harness.applet.tabCount, 1)
  }

  /// Catches a Cmd-click on a `file:` link that opens a tab, or goes without a word. The browser
  /// refuses it as it refuses a plain click, posts why, and opens no tab.
  func testACommandClickOnAFileLinkIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.host.recording.forgetSent()
    harness.tab.noteMouseUp()

    let policy = decide(
      try XCTUnwrap(URL(string: "file:///etc/hosts")), modifiers: .command, in: harness)

    XCTAssertEqual(policy, .cancel)
    XCTAssertEqual(harness.applet.tabCount, 1)
    XCTAssertEqual(harness.posts.count, 1)
  }

  /// Catches a Cmd-click in a background tab that opens a tab beside the wrong one, or says
  /// nothing. The pane opens none and names the tab in a warning.
  func testACommandClickFromABackgroundTabSaysItOpenedNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let background = harness.tab

    harness.applet.openTab()
    harness.host.recording.forgetSent()
    harness.applet.tab(background, openInNewTab: harness.server.url("/linked"))

    XCTAssertEqual(harness.applet.tabCount, 2)
    XCTAssertEqual(harness.posts.count, 1)
    XCTAssertTrue(harness.posts.first?.text.contains("Only the page you are looking at") ?? false)
  }

  /// Stands in for the navigation WebKit hands the delegate. WebKit builds its own and gives a test
  /// no way to make one with a modifier, so this answers the properties the delegate reads. The test
  /// casts it to the WebKit type, which is safe only because the delegate reads those and nothing
  /// else.
  private final class FakeFrame: NSObject {
    @objc let isMainFrame: Bool

    init(isMainFrame: Bool) {
      self.isMainFrame = isMainFrame
    }
  }

  private enum Frames {
    case mainFrame
    case subframeSource
    case noTarget
  }

  private final class FakeNavigationAction: NSObject {
    @objc let request: NSURLRequest
    @objc let navigationType = WKNavigationType.linkActivated.rawValue
    @objc let sourceFrame: FakeFrame
    @objc let targetFrame: FakeFrame?
    @objc let modifierFlags: UInt
    @objc let shouldPerformDownload = false

    init(_ url: URL, modifiers: NSEvent.ModifierFlags, frames: Frames) {
      request = NSURLRequest(url: url)
      modifierFlags = modifiers.rawValue
      sourceFrame = FakeFrame(isMainFrame: frames != .subframeSource)
      targetFrame = frames == .noTarget ? nil : FakeFrame(isMainFrame: true)
    }
  }

  private func decide(
    _ url: URL, modifiers: NSEvent.ModifierFlags, frames: Frames = .mainFrame,
    in harness: BrowserHarness
  ) -> WKNavigationActionPolicy? {
    let action = unsafeBitCast(
      FakeNavigationAction(url, modifiers: modifiers, frames: frames),
      to: WKNavigationAction.self)

    let answer = PolicyBox()

    harness.tab.webView(harness.tab.webView, decidePolicyFor: action) { answer.policy = $0 }

    return answer.policy
  }

  private final class PolicyBox: @unchecked Sendable {
    var policy: WKNavigationActionPolicy?
  }
}
