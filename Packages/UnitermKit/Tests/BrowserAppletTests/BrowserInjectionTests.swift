import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's injected scripts, and the one owner of a tab's user-script list, against a real
/// web view. Each test that runs a page waits on WebKit, since only it runs a user script at a
/// document's start or end in a chosen set of frames. The list's order is read from the web view's
/// own controller.
@MainActor
final class BrowserInjectionTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/inject":
      return Pages.page("Inject", "<iframe id=a src='/leaf'></iframe>")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private func make() async throws -> BrowserHarness {
    try await BrowserHarness.make(hosting: .window, handler: Self.pages)
  }

  private func inject(
    _ driver: ControllerDriver, _ source: String, on tab: String, at: String = "start",
    frames: String = "main", world: String = "page"
  ) throws -> String {
    let reply = try driver.fields(
      driver.send(
        "inject-script",
        [
          "source": .string(source), "at": .string(at), "frames": .string(frames),
          "world": .string(world),
        ], on: tab))

    guard case .string(let id)? = reply["injection"] else {
      XCTFail("no injection ID: \(reply)")
      return ""
    }

    return id
  }

  private func owned(_ tab: BrowserTab) -> [String] {
    [
      MediaCaptureScript.source, FullscreenErrorTracker.touchSource, UnsentInputScript.source,
      FullscreenErrorTracker.source, FrameReporter.source,
      ScriptWrapper.definition(named: tab.scripts.copierName),
    ]
  }

  /// Catches a list that drops uniterm's own scripts when an injection is removed, or one that puts a
  /// controller's script ahead of the frame reporter. The media-capture, fullscreen-touch,
  /// unsent-input, fullscreen error, and frame reporting scripts come first in that order, then the
  /// injections in the order added, and removal of every injection leaves the first five.
  func testRemovingInjectionsLeavesUnitermsOwnScriptsAndTheReporterRunsAheadOfEveryInjection()
    async throws
  {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try driver.open("/a")
    let first = try inject(driver, "window.one = 1", on: reference)
    let second = try inject(driver, "window.two = 2", on: reference, world: "isolated")

    XCTAssertEqual(
      tab.scripts.installedSources, owned(tab) + ["window.one = 1", "window.two = 2"])
    XCTAssertEqual(tab.scripts.injections.map(\.id), [first, second])

    _ = try driver.fields(
      driver.send("remove-injection", ["injection": .string(first)], on: reference))

    XCTAssertEqual(tab.scripts.installedSources, owned(tab) + ["window.two = 2"])

    tab.scripts.removeInjections()

    XCTAssertEqual(tab.scripts.installedSources, owned(tab))
  }

  /// Catches the owner's old fault, where the unsent-input tracker's removal wiped every script of
  /// the web view. Removing the tracker's scripts leaves media capture, the fullscreen error
  /// reporter, frame reporting, and the controller's injections in place.
  func testRemovingTheUnsentInputTrackersScriptsLeavesTheOthersInPlace() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try driver.open("/a")

    _ = try inject(driver, "window.kept = 1", on: reference)

    tab.unsent.remove()

    XCTAssertEqual(
      tab.scripts.installedSources,
      [
        MediaCaptureScript.source, FullscreenErrorTracker.touchSource,
        FullscreenErrorTracker.source, FrameReporter.source,
        ScriptWrapper.definition(named: tab.scripts.copierName), "window.kept = 1",
      ])
  }

  /// Catches an injection that runs at the wrong time or in the wrong frames. A start script
  /// in the main frame runs before the page's document is ready, and a script at the end in every
  /// frame runs in each frame, including a child's. Neither affects a load that began before it.
  func testAnInjectedScriptRunsAtTheChosenTimeInTheChosenFramesOnLaterLoads() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = try inject(driver, "window.atStart = document.readyState", on: reference)
    _ = try inject(
      driver, "window.atEnd = document.readyState", on: reference, at: "end", frames: "all")

    let before = await harness.run("typeof window.atStart")

    XCTAssertEqual(before as? String, "undefined", "an injection ran on a load that had begun")

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/inject").absoluteString)], on: reference)
    await harness.host.until("the page loads") { tab.pageTitle == "Inject" && !tab.isLoading }
    await harness.eventually("the child loads") {
      tab.frames.live.count == 2
    }

    let main = await harness.run("[window.atStart, window.atEnd]") as? [String]
    let child =
      await harness.run(
        "var w = document.getElementById('a').contentWindow; [typeof w.atStart, typeof w.atEnd]")
      as? [String]

    XCTAssertEqual(main?.first, "loading")
    XCTAssertNotEqual(main?.last, "loading")
    XCTAssertEqual(child, ["undefined", "string"])
  }

  /// Catches a removal that does not apply to the next load, an ID that names nothing, and a tab
  /// that holds injections without end. Each tab caps its injections, and the refusal says how to
  /// free one.
  func testInjectionReturnsAnIDRemoveNamesEachTabCapsAndRemovalAppliesToLaterLoads() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let id = try inject(driver, "window.injected = 1", on: reference)

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/b").absoluteString)], on: reference)
    await harness.host.until("the page loads") { tab.pageTitle == "B" && !tab.isLoading }

    let injected = await harness.run("typeof window.injected")

    XCTAssertEqual(injected as? String, "number")

    _ = try driver.fields(
      driver.send("remove-injection", ["injection": .string(id)], on: reference))

    XCTAssertEqual(
      driver.error(driver.send("remove-injection", ["injection": .string(id)], on: reference))?
        .code,
      .notFound)

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/a").absoluteString)], on: reference)
    await harness.host.until("the page loads again") { tab.pageTitle == "A" && !tab.isLoading }

    let removed = await harness.run("typeof window.injected")

    XCTAssertEqual(removed as? String, "undefined")

    for _ in 0..<TabUserScripts.injectionLimit { _ = try inject(driver, "1", on: reference) }

    let full = driver.error(
      driver.send(
        "inject-script",
        ["source": .string("1"), "at": .string("start"), "frames": .string("main")], on: reference))

    XCTAssertEqual(full?.code, .busy)
    XCTAssertTrue(full?.message.contains("remove-injection") == true, full?.message ?? "")
  }

  /// Catches an injection lost to a rebuilt web view during a live run, and one that survives it
  /// after the run ended. A content process loss rebuilds the view and reinstalls the injections
  /// while the run is live. After run end no rebuild reinstalls them.
  func testAWebViewRebuiltDuringALiveRunReinstallsInjectionsAndOneAfterRunEndDoesNot()
    async throws
  {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = try inject(driver, "window.back = 1", on: reference)

    tab.webViewWebContentProcessDidTerminate(tab.webView)

    XCTAssertEqual(tab.scripts.installedSources.last, "window.back = 1")

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.scripts.injections.isEmpty)

    tab.webViewWebContentProcessDidTerminate(tab.webView)

    XCTAssertEqual(tab.scripts.installedSources, owned(tab))
  }

  /// Catches a layout that saves a controller's script, or an undo or a reopen that runs one. The
  /// description holds none of its text, and a pane restored from it, or a reopened tab, holds no
  /// injection.
  func testARelaunchAndAnUndoRunNoInjectedScript() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    _ = try inject(driver, "window.secretMarker = 'INJECTED-TEXT'", on: reference)

    let description = harness.applet.describe()
    let text = String(decoding: try JSONEncoder().encode(description), as: UTF8.self)

    XCTAssertFalse(text.contains("INJECTED-TEXT"))

    let restored = try BrowserApplet(
      restoring: description, dataStore: .nonPersistent(), services: .testing())

    for tab in restored.tabs { XCTAssertTrue(tab.scripts.injections.isEmpty) }

    restored.close()

    let result = await harness.applet.closeTabs(ids: [harness.applet.tabs[1].id])

    XCTAssertEqual(result, .closed)

    guard
      case .reopened = harness.applet.reopenTab(
        stamp: try XCTUnwrap(harness.applet.closedTabStamps.first), startingIn: .none, select: true)
    else { return XCTFail("the tab did not reopen") }

    for tab in harness.applet.tabs { XCTAssertTrue(tab.scripts.injections.isEmpty) }
  }

  private func opened(_ driver: ControllerDriver, _ path: String, titled title: String) async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page titled \(title) loads") {
      tab.pageTitle == title && !tab.isLoading
    }

    return (reference, tab)
  }
}
