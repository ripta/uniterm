import AppKit
import AppletKit
import BrowserTestSupport
import ProcessTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A run's end against a content process that a page waiting in a dialog still uses. A pop-up
/// opened with `window.open` shares its opener's process here, read through WebKit itself. Each
/// test checks that before it acts, so a WebKit that gives the pop-up its own process fails the test
/// instead of letting it pass with nothing to show. A signal reaches only a process the test
/// recorded, and the log names each one the product sent.
///
/// A run's pop-up exists only while its opener is scripted. So an opener the run end spares holds
/// typed input, which is the one product path that spares a scripted tab with no dialog.
@MainActor
final class BrowserRunEndProcessTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/source":
      return Pages.page("Source", "<input id=a value=draft>")

    case "/input":
      return Pages.page("Input", "<input id=a value=draft>")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private struct Unmet: Error {}

  private func make(hang: HangPolicy) async throws -> BrowserHarness {
    try await BrowserHarness.make(
      services: .testing(hang: hang), hosting: .focusedWindow, handler: Self.pages)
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

  private func script(_ driver: ControllerDriver, _ source: String, on tab: String) async throws {
    let handle = try driver.run(source, on: tab, world: "page")
    let outcome = try await driver.outcome(of: handle, on: tab)

    guard case .text = outcome else {
      XCTFail("the script failed: \(outcome)")
      throw Unmet()
    }
  }

  private func select(_ tab: BrowserTab, in harness: BrowserHarness) throws {
    let index = try XCTUnwrap(harness.applet.tabs.firstIndex { $0 === tab })

    harness.applet.selectTab(at: index)
  }

  /// Types into the page's field, as the user would, so the tab holds input it has not sent.
  private func type(into tab: BrowserTab, in harness: BrowserHarness) async throws {
    try select(tab, in: harness)
    try XCTUnwrap(harness.window).makeFirstResponder(tab.webView)

    _ = try? await tab.webView.evaluateJavaScript(
      "var e = document.getElementById('a'); e.focus(); e.select(); 1")
    (tab.webView as? any NSTextInputClient)?.insertText(
      "typed", replacementRange: NSRange(location: NSNotFound, length: 0))

    await harness.host.until("the tab holds unsent input") { tab.hasUnsentInput }
  }

  /// Opens a pop-up from the run's page through a script with a gesture, as a run does, and
  /// returns it once it loads. The page keeps it as `window.popup`.
  private func popUp(
    _ path: String, titled title: String, from reference: String, of opener: BrowserTab,
    _ driver: ControllerDriver
  ) async throws -> BrowserTab {
    let harness = driver.harness

    try select(opener, in: harness)

    let fields = try driver.fields(
      driver.send(
        "run-gesture-script",
        [
          "source": .string("window.popup = window.open('\(path)'); return 1"),
          "world": .string("page"),
        ],
        on: reference, holding: driver.powers.union([.browserInput])))

    guard case .string(let handle)? = fields["handle"] else {
      XCTFail("no handle")
      throw Unmet()
    }

    _ = try await driver.outcome(of: handle, on: reference)

    await harness.host.until("the pop-up opens and loads") {
      harness.applet.tabs.contains {
        $0.opener === opener && $0.pageTitle == title && !$0.isLoading
      }
    }

    let popup = try XCTUnwrap(harness.applet.tabs.first { $0.opener === opener })

    XCTAssertNotNil(harness.applet.popupOwners[popup.id], "the run does not own the pop-up")

    return popup
  }

  /// Records the opener's content process, and checks that the pop-up runs in it.
  private func sharedProcess(of opener: BrowserTab, and popup: BrowserTab) throws -> ProcessRecord {
    let content = try XCTUnwrap(WebContent.record(of: opener.webView), "no content process")

    guard WebContent.processID(of: popup.webView) == content.pid else {
      WebContent.end(content)
      XCTFail("the pop-up does not share its opener's process, so nothing here is tested")
      throw Unmet()
    }

    return content
  }

  /// Raises a dialog in the page from outside any run, and returns once the pane holds it.
  private func raise(
    _ source: String, in tab: BrowserTab, _ harness: BrowserHarness
  ) async -> Task<Void, Never> {
    let page = Task { @MainActor in
      _ = try? await tab.webView.evaluateJavaScript(source)
    }

    await harness.eventually("the page's dialog is held") {
      harness.applet.dialogs.first(for: tab) != nil
    }

    return page
  }

  /// Selects the tab and answers its dialog through the card, as the user does.
  private func answer(_ tab: BrowserTab, in harness: BrowserHarness) throws {
    try select(tab, in: harness)

    let card = harness.applet.content.dialogView

    XCTAssertTrue(card.shown?.tab === tab, "the card shows another tab's dialog")

    card.accept()
  }

  private func waitUntilGone(_ pid: pid_t, in harness: BrowserHarness, _ what: String) async {
    await harness.eventually(what, seconds: 15) { !WebContent.isRunning(pid) }
  }

  /// Fails for a tab that still carries the run's end, by the marker, by either list, or by what
  /// the pane reports.
  private func assertNotMarked(
    _ tab: BrowserTab, _ name: String, in harness: BrowserHarness, line: UInt = #line
  ) {
    let applet = harness.applet

    XCTAssertFalse(applet.sparedTabs.contains(tab.id), "the \(name) stays spared", line: line)
    XCTAssertFalse(
      applet.rebuildWaiting.contains(tab.id), "the \(name) waits to be rebuilt", line: line)
    XCTAssertFalse(applet.showsRunEnded(tab), "the \(name) shows the run ended", line: line)
    XCTAssertNil(
      applet.publishedTabs.all.first { $0.id == tab.id }?.markers[.runEnded],
      "the \(name) carries the run-ended marker", line: line)
  }

  /// A run that opened a pop-up from a page that holds typed input, so the run end spares the
  /// opener and rebuilds the selected pop-up. The pop-up shares the opener's process.
  private struct SparedOpener {
    let driver: ControllerDriver
    let reference: String
    let opener: BrowserTab
    let popup: BrowserTab
    let content: ProcessRecord
  }

  private func sparedOpener(_ harness: BrowserHarness) async throws -> SparedOpener {
    let driver = ControllerDriver(harness)
    let (reference, opener) = try await opened(driver, "/source", titled: "Source")

    try await type(into: opener, in: harness)

    let popup = try await popUp("/popup", titled: "POPUP", from: reference, of: opener, driver)

    XCTAssertTrue(harness.tab === popup, "the pop-up did not open selected")

    let content = try sharedProcess(of: opener, and: popup)

    return SparedOpener(
      driver: driver, reference: reference, opener: opener, popup: popup, content: content)
  }

  // MARK: A tab with no dialog of its own

  /// Catches a run end that kills the process under a pop-up's opener while the opener waits in a
  /// real alert. The run end spares the opener and rebuilds the pop-up. No signal goes out, and the
  /// opener keeps its view, its dialog, and its typed input. After the user answers, the opener's
  /// page resumes on the answer, which is the opener's own, and the rebuilt pop-up loads.
  func testARunEndRebuildsAPopUpAndSparesTheProcessItsWaitingOpenerUses() async throws {
    let timer = ManualHangTimer()
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(timer, log: log))
    defer { harness.stop() }

    let run = try await sparedOpener(harness)
    let (opener, popup, pid) = (run.opener, run.popup, run.content.pid)

    defer { WebContent.end(run.content) }

    let page = await raise("alert('x'); document.title = 'After'; 1", in: opener, harness)
    let openerView = opener.watchedView
    let old = popup.watchedView

    harness.applet.grantDidEnd(run.driver.grant)

    XCTAssertFalse(popup.watchedView === old, "the pop-up kept its page")
    XCTAssertTrue(log.pids.isEmpty, "the run end signalled \(log.pids)")
    XCTAssertTrue(WebContent.isRunning(pid), "the shared process ended")
    XCTAssertTrue(opener.watchedView === openerView, "the opener lost its view")
    XCTAssertEqual(opener.generation, 0)
    XCTAssertNotNil(harness.applet.dialogs.first(for: opener), "the opener's dialog went")
    XCTAssertTrue(harness.applet.sparedTabs.contains(opener.id))

    try answer(opener, in: harness)
    _ = await page.value

    await harness.eventually("the opener's page resumes") { opener.pageTitle == "After" }
    await harness.eventually("the rebuilt pop-up loads") {
      popup.pageTitle == "POPUP" && !popup.isLoading
    }

    XCTAssertTrue(opener.watchedView === openerView, "the opener lost its view")
    XCTAssertEqual(opener.generation, 0)
    XCTAssertTrue(opener.hasUnsentInput, "the opener's typed input went")
    XCTAssertTrue(log.pids.isEmpty, "a signal went out after the answer: \(log.pids)")
    XCTAssertTrue(WebContent.isRunning(pid), "the shared process ended")
  }

  /// Catches a rebuild that leaves a tab's process running when nothing else uses it, as it would
  /// if the tab's own view counted as another user. The one scripted tab is rebuilt at run end,
  /// and its process is signalled once and ends.
  func testARunEndStillEndsTheProcessOfATabNoOtherViewUses() async throws {
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(ManualHangTimer(), log: log))
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "return 1", on: reference)

    let content = try XCTUnwrap(WebContent.record(of: tab.webView))

    defer { WebContent.end(content) }

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertEqual(log.pids, [content.pid])
    XCTAssertEqual(log.results, [.byToken], "the content process gave no audit token")

    await waitUntilGone(content.pid, in: harness, "the rebuilt tab's process ends")
  }

  /// Catches a run end that spares a process only one of its rebuilt tabs used, or signals it
  /// twice. The opener and its pop-up are both scripted and hold no dialog. The opener's rebuild
  /// leaves the process to the pop-up, and the pop-up's rebuild, the last, ends it.
  func testRebuildingBothTabsOfASharedProcessEndsItOnce() async throws {
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(ManualHangTimer(), log: log))
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, opener) = try await opened(driver, "/a", titled: "A")
    let popup = try await popUp("/popup", titled: "POPUP", from: reference, of: opener, driver)
    let content = try sharedProcess(of: opener, and: popup)

    defer { WebContent.end(content) }

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertEqual(log.pids, [content.pid])
    XCTAssertEqual(log.results, [.byToken], "the content process gave no audit token")

    await waitUntilGone(content.pid, in: harness, "the shared process ends")
  }

  // MARK: A tab with a dialog of its own

  /// Catches a rebuild after a dialog that leaves the page's process running when nothing else
  /// uses it. The tab waits to be rebuilt with no signal, and the user's answer ends its process,
  /// so the page never resumes and its next request never reaches the server.
  func testATabAloneOnItsProcessEndsItWhenItsOwnDialogIsAnswered() async throws {
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(ManualHangTimer(), log: log))
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let content = try XCTUnwrap(WebContent.record(of: tab.webView))

    defer { WebContent.end(content) }

    let start = try driver.events(on: reference, after: 0).cursor

    _ = try driver.run(
      "alert('hold'); await fetch('/after-alert'); return 1", on: reference, world: "page")
    _ = try await driver.waitFor("dialog-opened", on: reference, after: start)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(log.pids.isEmpty, "the run end signalled \(log.pids)")
    XCTAssertTrue(harness.applet.rebuildWaiting.contains(tab.id))

    try answer(tab, in: harness)

    XCTAssertEqual(log.pids, [content.pid])

    await waitUntilGone(content.pid, in: harness, "the tab's process ends")

    for _ in 0..<200 { await Task.yield() }

    XCTAssertEqual(harness.count("GET", "/after-alert"), 0, "the page resumed")
    assertNotMarked(tab, "tab", in: harness)
  }

  /// Catches a run end that kills the process under an opener that waits in its own dialog,
  /// because the pop-up it shares the process with was rebuilt. Both are scripted. The pop-up is
  /// rebuilt and leaves the process to the opener. The user's answer then ends it, so the opener's
  /// page never resumes. Afterwards neither tab carries the run's end.
  func testAnOpenerWaitingInItsOwnDialogKeepsTheProcessUntilItsAnswerEndsIt() async throws {
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(ManualHangTimer(), log: log))
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, opener) = try await opened(driver, "/a", titled: "A")
    let popup = try await popUp("/popup", titled: "POPUP", from: reference, of: opener, driver)
    let content = try sharedProcess(of: opener, and: popup)
    let pid = content.pid

    defer { WebContent.end(content) }

    let start = try driver.events(on: reference, after: 0).cursor

    _ = try driver.run(
      "alert('hold'); await fetch('/after-alert'); return 1", on: reference, world: "page")
    _ = try await driver.waitFor("dialog-opened", on: reference, after: start)

    let old = popup.watchedView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertFalse(popup.watchedView === old, "the pop-up kept its page")
    XCTAssertTrue(harness.applet.rebuildWaiting.contains(opener.id))
    XCTAssertTrue(log.pids.isEmpty, "the run end signalled \(log.pids)")
    XCTAssertTrue(WebContent.isRunning(pid), "the shared process ended")

    try answer(opener, in: harness)

    XCTAssertEqual(log.pids, [pid])

    await waitUntilGone(pid, in: harness, "the shared process ends")
    await harness.eventually("the pop-up is off the ended process") {
      popup.contentProcessID != pid
    }

    for _ in 0..<200 { await Task.yield() }

    XCTAssertEqual(harness.count("GET", "/after-alert"), 0, "the opener's page resumed")
    assertNotMarked(opener, "opener", in: harness)
    assertNotMarked(popup, "pop-up", in: harness)
  }

  /// Catches a spared tab that stays marked after its process ends under it. The pop-up holds
  /// typed input, so the run end spares it. The opener waits in its own dialog, and the user's
  /// answer ends the process they share. The pop-up recovers as from any lost process, and the
  /// run's mark goes with the page it was on.
  func testASparedPopUpLosesItsMarkWhenItsOpenersAnswerEndsTheirProcess() async throws {
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(ManualHangTimer(), log: log))
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, opener) = try await opened(driver, "/a", titled: "A")
    let popup = try await popUp("/input", titled: "Input", from: reference, of: opener, driver)
    let content = try sharedProcess(of: opener, and: popup)
    let pid = content.pid

    defer { WebContent.end(content) }

    try await type(into: popup, in: harness)

    let start = try driver.events(on: reference, after: 0).cursor

    _ = try driver.run(
      "alert('hold'); await fetch('/after-alert'); return 1", on: reference, world: "page")
    _ = try await driver.waitFor("dialog-opened", on: reference, after: start)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(harness.applet.sparedTabs.contains(popup.id))
    XCTAssertTrue(harness.applet.rebuildWaiting.contains(opener.id))
    XCTAssertTrue(log.pids.isEmpty, "the run end signalled \(log.pids)")

    try answer(opener, in: harness)

    XCTAssertEqual(log.pids, [pid])

    await waitUntilGone(pid, in: harness, "the shared process ends")
    await harness.eventually("the pop-up lost its content") { popup.generation == 1 }

    XCTAssertEqual(harness.count("GET", "/after-alert"), 0, "the opener's page resumed")
    assertNotMarked(opener, "opener", in: harness)
    assertNotMarked(popup, "pop-up", in: harness)
  }

  // MARK: The rebuilt pop-up and the hang bound

  /// Catches a bound that replaces a rebuilt pop-up while its opener waits in a real alert, which
  /// would kill the process under the opener if the new view joined it. The rebuild arms no bound
  /// of its own, so the user reloads the new view, and that bound runs out at once. The pop-up keeps
  /// its new view with no signal. Once the alert is answered the pop-up loads.
  func testABoundOnARebuiltPopUpWhoseOpenerWaitsReplacesNothing() async throws {
    let timer = ManualHangTimer()
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(timer, log: log))
    defer { harness.stop() }

    let run = try await sparedOpener(harness)
    let (opener, popup, pid) = (run.opener, run.popup, run.content.pid)

    defer { WebContent.end(run.content) }

    let page = await raise("alert('x'); 1", in: opener, harness)

    harness.applet.grantDidEnd(run.driver.grant)

    let rebuilt = popup.generation
    let view: WKWebView = try XCTUnwrap(popup.watchedView, "the rebuilt pop-up has no view")

    harness.applet.reload()

    XCTAssertFalse(timer.armed.isEmpty, "the user's reload armed no bound")

    timer.fire()

    XCTAssertTrue(popup.watchedView === view, "the bound replaced the rebuilt pop-up")
    XCTAssertEqual(popup.generation, rebuilt)
    XCTAssertTrue(log.pids.isEmpty, "the bound signalled \(log.pids)")
    XCTAssertTrue(WebContent.isRunning(pid), "the shared process ended")

    try answer(opener, in: harness)
    _ = await page.value

    await harness.eventually("the rebuilt pop-up loads") {
      popup.pageTitle == "POPUP" && !popup.isLoading
    }

    XCTAssertTrue(popup.watchedView === view)
    XCTAssertTrue(log.pids.isEmpty)
  }

  /// Catches a bound that reads a rebuilt pop-up as hung while its new view has no process id, as
  /// before WebKit launches one or on a macOS that reports none. The made-up ids leave the new view
  /// with none, so only the opener chain links it to the opener's dialog. The same holds once the
  /// view reads the opener's id.
  func testABoundOnARebuiltPopUpWithNoProcessIdYetReplacesNothing() async throws {
    let timer = ManualHangTimer()
    let fake = FakeProcesses()
    var hang = timer.policy

    hang.process = WebContentProcess(
      pathOf: { _ in nil }, sample: { _ in nil }, identify: { _ in nil },
      readIdentifier: { [fake] in fake.read($0) })

    let harness = try await make(hang: hang)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, opener) = try await opened(driver, "/a", titled: "A")
    let popup = try await popUp("/popup", titled: "POPUP", from: reference, of: opener, driver)

    fake.others = nil
    fake.set(100, for: opener.webView)
    fake.set(100, for: popup.webView)

    harness.applet.tab(
      opener,
      present: PageDialog(kind: .alert, message: "Synthetic", source: "127.0.0.1", tab: opener) {
        _ in
      })

    harness.applet.grantDidEnd(driver.grant)

    let rebuilt = popup.generation
    let view: WKWebView = try XCTUnwrap(popup.watchedView, "the rebuilt pop-up has no view")

    XCTAssertNil(popup.contentProcessID, "the new view reads an id")

    harness.applet.reload()

    XCTAssertFalse(timer.armed.isEmpty, "the user's reload armed no bound")

    timer.fire()

    XCTAssertTrue(popup.watchedView === view, "the bound replaced the pop-up with no id")
    XCTAssertEqual(popup.generation, rebuilt)

    fake.set(100, for: view)
    harness.applet.reload()

    XCTAssertFalse(timer.armed.isEmpty, "the reload armed no bound")

    timer.fire()

    XCTAssertTrue(popup.watchedView === view, "the bound replaced the pop-up on the shared id")
    XCTAssertEqual(popup.generation, rebuilt)
  }

  // MARK: The dropped pop-up's code

  /// Pins what the decision rests on: dropping a rebuilt pop-up's view ends its document without
  /// a kill, so the run's code in it never runs again. The run sets a timer in the pop-up that
  /// marks the opener's title. The opener then waits in an alert, which holds the shared process,
  /// and sets a control timer of the same delay first. The run ends, the old view goes, and the
  /// timers fall due while the process waits. After the answer, the control timer runs, so due
  /// timers ran in that process, and the mark never appears.
  func testATimerTheRunSetInADroppedPopUpNeverRunsAfterTheAnswer() async throws {
    let log = SignalLog()
    let harness = try await make(hang: gatedPolicy(ManualHangTimer(), log: log))
    defer { harness.stop() }

    let run = try await sparedOpener(harness)
    let (opener, popup, pid) = (run.opener, run.popup, run.content.pid)

    defer { WebContent.end(run.content) }

    try await script(
      run.driver,
      "window.popup.eval(\"setTimeout(function () { opener.document.title = 'Marked' }, 300)\"); "
        + "return 1", on: run.reference)

    let page = await raise(
      "window.controlRan = 0; setTimeout(function () { window.controlRan = 1 }, 300); "
        + "alert('x'); 1", in: opener, harness)
    let due = Date().addingTimeInterval(0.4)

    weak var old = popup.watchedView

    harness.applet.grantDidEnd(run.driver.grant)

    XCTAssertTrue(log.pids.isEmpty, "the run end signalled \(log.pids)")

    await harness.eventually("the dropped view is released") { old == nil }
    await harness.eventually("both timers fall due") { Date() >= due }

    XCTAssertTrue(WebContent.isRunning(pid), "the shared process ended")

    try answer(opener, in: harness)
    _ = await page.value

    await harness.eventuallyAsync("the opener's control timer runs") {
      (try? await opener.webView.evaluateJavaScript("window.controlRan")) as? Int == 1
    }

    let title = try await opener.webView.evaluateJavaScript("document.title") as? String

    XCTAssertEqual(title, "Source", "the dropped pop-up's timer ran")
    XCTAssertEqual(opener.pageTitle, "Source")
    XCTAssertTrue(log.pids.isEmpty)
  }
}
