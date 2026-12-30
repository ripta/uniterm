import AppletKit
import BrowserModel
import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserApplet

/// The history record a tab keeps while a load turns into a download.
///
/// WebKit's record holds the address of a page on its way. For about a millisecond after the load
/// becomes a download, the record still holds that address. A tab stopped or closed in that moment
/// kept it, so bringing the tab back asked the server for the download again and showed no page.
///
/// The host hears of the download inside that moment, so each test reads the record there, with no
/// race. The expected record is the one read before the load started. The tests do not prove what
/// WebKit holds on another macOS, where the moment may end at another point.
@MainActor
final class BrowserDownloadRecordTests: XCTestCase {
  private nonisolated static func pages(hold: FixtureServer.Hold) -> FixtureServer.Handler {
    { request in
      switch request.path {
      case "/held":
        return FixtureServer.Response(
          status: 200,
          headers: [
            ("Content-Type", "application/octet-stream"),
            ("Content-Disposition", "attachment; filename=\"held.bin\""),
          ], body: Data("he".utf8), hold: hold, tail: Data("llo".utf8))

      case "/moved":
        return FixtureServer.Response.redirect(to: "/held", status: 302)

      case "/links":
        return Pages.page("Links", "<a id=l href=/held>held</a>")

      default:
        return Pages.page(String(request.path.dropFirst()).uppercased())
      }
    }
  }

  private func make(_ hold: FixtureServer.Hold) async throws -> BrowserHarness {
    try await BrowserHarness.make(hosting: .focusedWindow, handler: Self.pages(hold: hold))
  }

  /// Runs `inside` once, at the applet's first report that a download is running.
  private func whenTheDownloadStarts(
    _ harness: BrowserHarness, _ inside: @escaping @MainActor () -> Void
  ) {
    var ran = false

    harness.host.onChange = {
      guard !ran, !harness.applet.downloads.active.isEmpty else { return }

      ran = true
      inside()
    }
  }

  /// The record the tab would keep as the download starts, beside the record before the load.
  private func records(
    after last: (path: String, title: String), start: (BrowserHarness) async -> Void
  ) async throws -> (before: Data?, during: Data?, settled: Data?) {
    let hold = FixtureServer.Hold()
    let harness = try await make(hold)
    defer {
      hold.release()
      harness.stop()
    }

    await harness.load("/a", expecting: "A")
    await harness.load(last.path, expecting: last.title)

    let tab = harness.tab
    let before = tab.liveInteractionData
    var during: Data??

    whenTheDownloadStarts(harness) { during = .some(tab.liveInteractionData) }

    await start(harness)
    await harness.host.until("the download has a file and the load has ended") {
      harness.applet.downloads.active.first?.temporary != nil && !tab.isLoading
    }

    let read = try XCTUnwrap(during, "no download started")

    return (before, read, tab.liveInteractionData)
  }

  /// Catches a typed address that becomes a download and stays in the record a stop would keep.
  /// The record as the download starts is the record from before the load, as WebKit's own record
  /// is once the load has ended.
  func testATypedAddressThatBecomesADownloadIsNotInTheKeptRecord() async throws {
    let records = try await records(after: ("/b", "B")) { harness in
      harness.applet.submit(address: harness.server.url("/held").absoluteString)
    }

    XCTAssertNotNil(records.before)
    XCTAssertEqual(records.during, records.before)
    XCTAssertEqual(records.settled, records.before, "WebKit did not return to the earlier record")
  }

  /// Catches a record that keeps the address a redirect led to. The load is one load, so the record
  /// from before it still stands in.
  func testARedirectThatBecomesADownloadIsNotInTheKeptRecord() async throws {
    let records = try await records(after: ("/b", "B")) { harness in
      harness.applet.submit(address: harness.server.url("/moved").absoluteString)
    }

    XCTAssertNotNil(records.before)
    XCTAssertEqual(records.during, records.before)
    XCTAssertEqual(records.settled, records.before, "WebKit did not return to the earlier record")
  }

  /// Catches a link that becomes a download and stays in the record. No typed load reads the record
  /// first here, so the tab reads it as the link is followed.
  func testALinkThatBecomesADownloadIsNotInTheKeptRecord() async throws {
    let records = try await records(after: ("/links", "Links")) { harness in
      _ = await harness.run("document.getElementById('l').click()")
    }

    XCTAssertNotNil(records.before)
    XCTAssertEqual(records.during, records.before)
    XCTAssertEqual(records.settled, records.before, "WebKit did not return to the earlier record")
  }

  /// Catches a tab that stops as a download starts and comes back on the download. The stop here is
  /// the tab's own handling of a lost content process, called as the download starts. Reload brings
  /// the page back with its step back, and the server is asked for the download once.
  func testAStopAsADownloadStartsBringsBackThePageAndAsksForTheDownloadOnce() async throws {
    let hold = FixtureServer.Hold()
    let harness = try await make(hold)
    defer {
      hold.release()
      harness.stop()
    }

    await harness.load("/a", expecting: "A")
    await harness.load("/b", expecting: "B")

    let tab = harness.tab

    whenTheDownloadStarts(harness) { tab.webViewWebContentProcessDidTerminate(tab.webView) }

    harness.applet.submit(address: harness.server.url("/held").absoluteString)
    await harness.eventually("the tab stopped") { tab.isStopped }

    harness.applet.content.errorPage.reloadButton.performClick(nil)
    await harness.eventually("the page is back and has its title") {
      tab.currentURL?.path == "/b" && !tab.isLoading && !tab.isStopped
        && harness.applet.title == "B"
    }

    XCTAssertTrue(tab.canGoBack, "the history did not come back")
    XCTAssertEqual(harness.count("GET", "/held"), 1)
  }
}
