import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import PaneModel
import XCTest

@testable import BrowserApplet
@testable import WindowKit

/// The browser's screenshot commands in a window: which panes offer the full page pair, and a
/// WebKit snapshot that never completes meeting the host's time bound. The clipboard is a private
/// pasteboard, and the clock is injected.
@MainActor
final class BrowserScreenshotTests: XCTestCase {
  private var fixture: WindowFixture!
  private var service: ScreenshotService!
  private var pasteboard: NSPasteboard!
  private let wake = WakeScheduler()
  private var controller: MainWindowController { fixture.controller }

  override func setUp() async throws {
    pasteboard = NSPasteboard.withUniqueName()
    service = ScreenshotService(pasteboard: pasteboard, savePicker: { _, _ in nil })
    service.schedule = wake.schedule

    let registry = CommandRegistry(screenshots: service)
    registry.register(FakeApplet.commandSet)

    fixture = try WindowFixture(commands: registry)
  }

  override func tearDown() async throws {
    pasteboard.releaseGlobally()
    fixture.cleanUp()
  }

  private func addBrowser() throws -> (BrowserApplet, NodeID) {
    let applet = BrowserApplet(
      dataStore: .nonPersistent(),
      services: BrowserServices(
        searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
        reveal: Reveal(), opener: Opener()))

    let pane = try controller.paneArea.split(controller.focusedPane, .row, adding: applet)

    controller.paneArea.focus(pane, keyboard: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    addTeardownBlock { @MainActor in applet.close() }

    return (applet, pane)
  }

  private func load(_ applet: BrowserApplet) async throws -> FixtureServer {
    let server = try await FixtureServer.start { _ in
      FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/html")],
        body: Data("<title>Loaded</title><body style='background:#f00'>".utf8))
    }

    addTeardownBlock { server.stop() }
    applet.submit(address: server.url("/").absoluteString)

    let loaded = await waitUntil { applet.title == "Loaded" && !applet.tab.isLoading }

    XCTAssertTrue(loaded)

    return server
  }

  private var fullPageIDs: [CommandID] { [.copyFullPageScreenshot, .saveFullPageScreenshot] }

  /// Catches a full page command offered for an applet that is not a page, or a browser pane
  /// that lacks it. The fixed titles are what App Shortcuts binds. Both sit in the File menu with
  /// no default key. The first pane's applet adopts nothing, and a capturing fixture adopts the
  /// capability but takes no full page.
  func testOnlyABrowserPaneOffersTheFullPageCommands() throws {
    let menu = MenuHarness(controller)

    for id in fullPageIDs {
      XCTAssertFalse(controller.commands.isAvailable(id, in: controller.commandContext()))
      XCTAssertFalse(menu.validate(id))
    }

    let capturing = CapturingApplet()
    let other = try controller.paneArea.split(controller.focusedPane, .row, adding: capturing)

    controller.paneArea.focus(other, keyboard: false)

    for id in fullPageIDs {
      XCTAssertFalse(controller.commands.isAvailable(id, in: controller.commandContext()), "\(id)")
    }

    XCTAssertTrue(
      controller.commands.isAvailable(.copyScreenshot, in: controller.commandContext()))

    _ = try addBrowser()

    for id in fullPageIDs + [.copyScreenshot, .saveScreenshot, .copyPaneScreenshot] {
      XCTAssertTrue(controller.commands.isAvailable(id, in: controller.commandContext()), "\(id)")
      XCTAssertTrue(menu.validate(id), "\(id)")
    }

    let expected: [(CommandID, String)] = [
      (.copyFullPageScreenshot, "Copy Full Page Screenshot"),
      (.saveFullPageScreenshot, "Save Full Page Screenshot As\u{2026}"),
    ]

    for (id, title) in expected {
      let item = try XCTUnwrap(menu.item(id))

      XCTAssertEqual(item.title, title)
      XCTAssertEqual(item.menu?.title, "File")
      XCTAssertEqual(item.keyEquivalent, "")
    }
  }

  /// Catches a WebKit snapshot that never completes and holds the pane. The host's time bound ends
  /// the capture with a notice that names the pane, and the pending state clears. A later capture
  /// of the pane then puts the page's image on the clipboard, and the first snapshot finishing
  /// late reaches nothing.
  func testASnapshotThatNeverCompletesEndsAtTheTimeBoundAndALaterCaptureWorks() async throws {
    let (applet, pane) = try addBrowser()
    _ = try await load(applet)
    let frame = try XCTUnwrap(fixture.paneArea.paneView(for: pane))
    let live = applet.webCapture
    var late: [WebPageCapture.ImageDone] = []

    applet.webCapture.snapshot = { _, done in late.append(done) }

    controller.dispatch(.copyScreenshot)

    XCTAssertTrue(frame.capturePending)
    XCTAssertEqual(late.count, 1)
    XCTAssertEqual(wake.pending.count, 1)

    wake.fire()

    XCTAssertFalse(frame.capturePending)
    XCTAssertTrue(
      fixture.center.history.map(\.text).contains { $0.contains("did not finish in time") })
    XCTAssertNil(pasteboard.data(forType: .png))

    late.first?(nil)

    XCTAssertNil(pasteboard.data(forType: .png), "a late completion reached the clipboard")

    applet.webCapture = live
    controller.dispatch(.copyScreenshot)

    let copied = await waitUntil { self.pasteboard.data(forType: .png) != nil }

    XCTAssertTrue(copied, "\(fixture.center.history.map(\.text))")
  }

  /// Catches a clamped full page that reports plain success. The image is cut by a tiny limit, and
  /// the notice is a warning that says the page was too large to capture whole.
  ///
  /// The page is twice the limit at one pixel per point, so it is cut on a non-Retina runner too.
  func testAClampedFullPageCopyWarnsThatItWasCut() async throws {
    let (applet, _) = try addBrowser()
    _ = try await load(applet)

    applet.webCapture.maximumPixels = 40_000
    applet.webCapture.contentSize = { _, done in done(CGSize(width: 100, height: 800)) }

    controller.dispatch(.copyFullPageScreenshot)

    let copied = await waitUntil { self.pasteboard.data(forType: .png) != nil }

    XCTAssertTrue(copied, "\(fixture.center.history.map(\.text))")

    let last = try XCTUnwrap(fixture.center.history.last)

    XCTAssertEqual(last.level, .warning)
    XCTAssertTrue(last.text.contains("too large to capture whole"), last.text)
  }
}

@MainActor
private final class Reveal: FileRevealing {
  func reveal(_ url: URL) {}
}

@MainActor
private final class Opener: URLOpening {
  func applicationName(toOpen url: URL) -> String? { nil }
  func open(_ url: URL) -> Bool { false }
}
