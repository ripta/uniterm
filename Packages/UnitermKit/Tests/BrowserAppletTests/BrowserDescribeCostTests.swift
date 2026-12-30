import AppletKit
import BrowserModel
import BrowserTestSupport
import XCTest

@testable import BrowserApplet

/// What `describe()` costs while a page misbehaves. The window calls it on every change an applet
/// reports, and a page chooses how often its title changes.
@MainActor
final class BrowserDescribeCostTests: XCTestCase {
  private nonisolated static func handler() -> FixtureServer.Handler {
    { request in Pages.page(String(request.path.dropFirst()).uppercased()) }
  }

  /// Catches a description that reads WebKit's history record again for every title change. A page
  /// sets its title 40 times, and the test describes the pane at every change the applet reports.
  /// No read happens, since a title is not history.
  func testABurstOfTitleChangesReadsNoHistory() async throws {
    let harness = try await BrowserHarness.make(handler: Self.handler())
    defer { harness.stop() }

    await harness.load("/a", expecting: "A")
    await harness.load("/b", expecting: "B")

    let web = try XCTUnwrap(harness.tab.webView as? BrowserWebView)
    let applet = harness.applet

    _ = applet.describe()

    let before = web.interactionStateReads

    for index in 0..<40 {
      await harness.run("document.title = 't\(index)'")
      await harness.host.until("title \(index) shows") {
        _ = applet.describe()

        return applet.title == "t\(index)"
      }
    }

    XCTAssertEqual(web.interactionStateReads, before)
  }

  /// Catches a save that builds the undo part. The window's save asks for the saved description
  /// alone, so after a history change it reads no WebKit history and builds no undo part. A close
  /// still builds the part once, and a rebuilt pane gets each tab's history back from it.
  func testASaveBuildsNoUndoPartAndAReopenStillBringsBackTheHistory() async throws {
    let harness = try await BrowserHarness.make(handler: Self.handler())
    defer { harness.stop() }

    await harness.load("/a", expecting: "A")

    let web = try XCTUnwrap(harness.tab.webView as? BrowserWebView)
    let held: any Applet = harness.applet

    let reads = web.interactionStateReads

    _ = held.savedDescription()

    XCTAssertEqual(web.interactionStateReads, reads, "a save read WebKit's history")

    // The load reads the record it is about to change, so the count starts again after it.
    await harness.load("/b", expecting: "B")

    let afterLoad = web.interactionStateReads

    _ = held.savedDescription()

    XCTAssertEqual(harness.applet.undoPartBuilds, 0)
    XCTAssertEqual(web.interactionStateReads, afterLoad, "a save read WebKit's history")

    let closed = harness.applet.describe()

    XCTAssertEqual(harness.applet.undoPartBuilds, 1)
    XCTAssertGreaterThan(web.interactionStateReads, afterLoad)

    harness.applet.close()

    let rebuilt = try BrowserApplet(
      restoring: closed, dataStore: .nonPersistent(), services: .testing())
    let second = BrowserHarness(server: harness.server, applet: rebuilt, starting: false)
    defer { rebuilt.close() }

    rebuilt.start(origin: .restore)
    await second.host.until("the reopened pane has its history") {
      rebuilt.tab.pageTitle == "B" && rebuilt.canGoBack && !rebuilt.tab.isLoading
    }
  }

  /// Catches a load that reads the history more than once, such as at each redirect on its way.
  /// A load reads the record it is about to change, so a load that turns into a download can fall
  /// back on it. The redirect is a second navigation action of the same load, and reads nothing.
  func testALoadReadsTheHistoryOnce() async throws {
    let harness = try await BrowserHarness.make { request in
      request.path == "/moved"
        ? FixtureServer.Response.redirect(to: "/b", status: 302)
        : Pages.page(String(request.path.dropFirst()).uppercased())
    }
    defer { harness.stop() }

    await harness.load("/a", expecting: "A")

    let web = try XCTUnwrap(harness.tab.webView as? BrowserWebView)
    let reads = web.interactionStateReads

    await harness.load("/moved", expecting: "B")

    XCTAssertEqual(web.interactionStateReads, reads + 1)
  }

  /// Catches a cache that never refreshes. A new page is history, so the next description reads it
  /// and carries the new record.
  func testANewPageIsReadOnceAndThenCached() async throws {
    let harness = try await BrowserHarness.make(handler: Self.handler())
    defer { harness.stop() }

    await harness.load("/a", expecting: "A")

    let web = try XCTUnwrap(harness.tab.webView as? BrowserWebView)
    let first = harness.applet.describe()
    let afterFirst = web.interactionStateReads

    _ = harness.applet.describe()

    XCTAssertEqual(web.interactionStateReads, afterFirst)

    await harness.load("/b", expecting: "B")

    let second = harness.applet.describe()

    XCTAssertGreaterThan(web.interactionStateReads, afterFirst)
    XCTAssertNotEqual(first.undoState, second.undoState)
  }
}
