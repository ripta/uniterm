import AppKit
import Darwin
import ProcessTestSupport
import XCTest

@testable import BrowserApplet

/// Fixtures for the tests of a pop-up that shares its opener's content process, and of a page that
/// fills the screen. A fixture that finds the case it builds missing fails and throws before the
/// test acts, so a test never passes with nothing to show.

/// Thrown after a fixture has failed the test, so the test stops there.
struct Unmet: Error {}

/// Loads `/opener`, titled "Opener", and opens `/popup`, titled "Popup", from it with
/// `window.open`. The pop-up opens selected, and is returned once it loads.
@MainActor
func openPopUp(in harness: BrowserHarness) async -> (opener: BrowserTab, popup: BrowserTab) {
  await harness.load("/opener", expecting: "Opener")

  let opener = harness.tab

  await harness.run("window.open('/popup')")
  await harness.host.until("the pop-up loads") {
    harness.applet.tabCount == 2 && harness.applet.title == "Popup" && !harness.tab.isLoading
  }

  return (opener, harness.tab)
}

/// Records the opener's content process, and checks that the pop-up runs in it. A WebKit that gives
/// the pop-up its own process fails the test here, and the recorded process is ended.
@MainActor
func sharedProcess(of opener: BrowserTab, and popup: BrowserTab) throws -> ProcessRecord {
  let content = try XCTUnwrap(WebContent.record(of: opener.webView), "no content process")

  guard WebContent.processID(of: popup.webView) == content.pid else {
    WebContent.end(content)
    XCTFail("the pop-up does not share its opener's process, so nothing here is tested")
    throw Unmet()
  }

  return content
}

/// Waits up to 15 seconds for the process to end.
@MainActor
func waitUntilGone(_ pid: pid_t, in harness: BrowserHarness, _ what: String) async {
  await harness.eventually(what, seconds: 15) { !WebContent.isRunning(pid) }
}

extension XCTestCase {
  /// Makes `tab`'s page read as filling `window`, as WebKit's fullscreen window would hold it. The
  /// tab reads its real state again at teardown.
  @MainActor
  func fillTheScreen(with tab: BrowserTab, in window: NSWindow?) {
    tab.fullscreenStateOf = { _ in .inFullscreen }
    tab.fullscreenStateChanged()
    tab.fullscreenWindow = window

    addTeardownBlock { @MainActor in tab.fullscreenStateOf = { $0.fullscreenState } }
  }
}
