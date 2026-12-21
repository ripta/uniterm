import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import ProcessInspection
import StatusKit
import Synchronization
import WebKit
import XCTest

@testable import BrowserApplet

/// Fullscreen against real web views. No test here puts a page fullscreen: the windows are never
/// ordered on screen, so a page's document reads hidden and WebKit refuses an entry. What a real
/// entry does is for the UI tests, which run in the VM.
@MainActor
final class BrowserFullscreenTests: XCTestCase {
  private static let program = ProgramBudgetSource(
    key: "session:1:2:3", name: "Terminal session in Pane 1", window: 1, pane: 1)

  /// Keeps the function a page would call, before anything turns the preference off. A page that
  /// looks the property up afresh finds none on a build where WebKit hides the function with the
  /// preference, and never reaches WebKit, so these tests call the kept one.
  private static let keep = "window.__f = Element.prototype.requestFullscreen; 1"

  private static let ask = """
    window.__r = 'pending';
    try {
      window.__f.call(document.documentElement).then(
        function () { window.__r = 'entered'; },
        function (e) { window.__r = 'rejected:' + e.message; });
    } catch (e) { window.__r = 'threw:' + e.message; }
    1
    """

  private nonisolated static func handler(
    framePort: Int = 0, stall: FixtureServer.Hold = FixtureServer.Hold()
  ) -> FixtureServer.Handler {
    { request in
      switch request.path {
      case "/stalled":
        var response = Pages.page("Stalled")

        response.stall = stall

        return response

      case "/frame":
        return Pages.page(
          "Frame",
          """
          <script>
          var f = Element.prototype.requestFullscreen;
          addEventListener('click', function () { parent.postMessage('clicked', '*'); });
          window.addEventListener('message', function () {
            window.__r = 'pending';
            try {
              f.call(document.documentElement).then(
                function () { window.__r = 'entered'; },
                function (e) { window.__r = 'rejected:' + e.message; });
            } catch (e) { window.__r = 'threw:' + e.message; }
          });
          </script>
          """)

      case "/player":
        return Pages.page(
          "Player",
          """
          <style>body { margin: 0 } iframe { border: 0; width: 500px; height: 300px }</style>
          <iframe id=f src='http://127.0.0.1:\(framePort)/frame' allow='fullscreen'></iframe>
          <script>
          window.addEventListener('message', function (e) {
            if (e.data === 'clicked') { location.href = '/stalled'; }
          });
          </script>
          """)

      case "/second":
        return Pages.page("Second")

      case "/hop":
        return FixtureServer.Response.redirect(to: "/second")

      case "/disabled":
        return Pages.page(
          "Disabled",
          """
          <style>body { margin: 0 } button { width: 600px; height: 400px }</style>
          <button disabled>Takes no press</button>
          """)

      case "/acts":
        return Pages.page(
          "Acts",
          """
          <style>body { margin: 0; height: 400px }</style><input id=f style="width: 500px">
          <script>
          var acts = {
            load: function () { location.href = '/stalled'; },
            frame: function () {
              var frame = document.createElement('iframe');
              frame.src = '/second';
              document.body.appendChild(frame);
            },
            fragment: function () { location.hash = 'here'; },
            busy: function () {
              location.href = '/stalled';
              var end = Date.now() + 3000;
              while (Date.now() < end) {}
            },
          };
          var act = acts[location.search.slice(1)];
          var keys = 0;
          window.__held = null;
          function run() { window.__held = navigator.userActivation.isActive; act(); }
          addEventListener('click', run);
          addEventListener('keydown', function () { keys += 1; if (keys === 2) { run(); } });
          </script>
          """)

      case "/opener":
        return Pages.page("Opener", "<button id=go onclick=\"window.open('/popup')\">go</button>")

      case "/popup":
        return Pages.page("Popup")

      default:
        return Pages.page("Page")
      }
    }
  }

  /// `timer` replaces the real one, so nothing that waits for a page runs out on a slow machine.
  private func make(framePort: Int = 0, timer: ManualHangTimer? = nil) async throws
    -> BrowserHarness
  {
    let harness = try await BrowserHarness.make(
      services: .testing(hang: timer?.policy ?? .live), hosting: .window,
      handler: Self.handler(framePort: framePort))

    addTeardownBlock { @MainActor in harness.stop() }

    return harness
  }

  /// Counts the reports of failed requests the tab heard, so a test waits for the one it caused and
  /// not for a clock.
  private final class Reports {
    var count = 0
  }

  private func countReports(on tab: BrowserTab) -> Reports {
    let reports = Reports()
    let original = tab.fullscreenErrors.onReport

    tab.fullscreenErrors.onReport = { time in
      reports.count += 1
      original?(time)
    }

    return reports
  }

  private func exhaust(_ harness: BrowserHarness, at now: TimeInterval = 1_000) {
    let budgets = harness.host.recording.budgets

    budgets.clock = { now }

    for _ in 0..<6 { _ = budgets.take(.opening, for: Self.program.key) { true } }
  }

  /// Catches a tab built without the preference, which leaves WebKit's default of no fullscreen and
  /// a dead button for the user's own click. A tab from scratch and a pop-up both have it on.
  func testEveryWebViewHasElementFullscreenOn() async throws {
    let harness = try await make()

    await harness.load("/opener", expecting: "Opener")

    XCTAssertTrue(harness.tab.webView.configuration.preferences.isElementFullscreenEnabled)
    XCTAssertTrue(harness.tab.fullscreen.isEnabled)

    await harness.run("window.open('/popup')")
    await harness.host.until("the pop-up opens") { harness.applet.tabCount >= 2 }

    XCTAssertTrue(harness.tab.isPopup)
    XCTAssertTrue(harness.tab.webView.configuration.preferences.isElementFullscreenEnabled)
  }

  /// Catches a pop-up and its opener that share one preferences object, so turning fullscreen off
  /// for one turns it off for the other. The pop-up still has `window.opener`.
  func testTurningFullscreenOffForATabNeverChangesItsPopUpOrItsOpener() async throws {
    let harness = try await make()

    await harness.load("/opener", expecting: "Opener")

    let opener = harness.tab

    await harness.run("window.open('/popup')")
    await harness.host.until("the pop-up opens") { harness.applet.tabCount >= 2 }

    let popup = harness.tab

    XCTAssertFalse(popup === opener)
    XCTAssertTrue(
      popup.webView.configuration.preferences !== opener.webView.configuration.preferences,
      "the pop-up holds its opener's preferences")

    popup.webView.configuration.preferences.isElementFullscreenEnabled = false

    XCTAssertTrue(opener.webView.configuration.preferences.isElementFullscreenEnabled)

    opener.webView.configuration.preferences.isElementFullscreenEnabled = false
    popup.webView.configuration.preferences.isElementFullscreenEnabled = true

    XCTAssertFalse(opener.webView.configuration.preferences.isElementFullscreenEnabled)

    await harness.host.until("the pop-up loads") { popup.currentURL?.path == "/popup" }

    let opened = try await popup.webView.evaluateJavaScript("window.opener ? 'opener' : 'none'")

    XCTAssertEqual(opened as? String, "opener", "the pop-up lost its opener")
  }

  /// Catches a pop-up that keeps developer extras on, as it would when an inspector watch of the
  /// opener left them on in the preferences the pop-up shares. A new preferences object starts off.
  func testAPopUpOpenedDuringAnInspectorWatchDoesNotKeepDeveloperExtrasOn() async throws {
    let harness = try await make()

    await harness.load("/opener", expecting: "Opener")

    let preferences = harness.tab.webView.configuration.preferences

    preferences.setValue(true, forKey: "developerExtrasEnabled")

    XCTAssertEqual(preferences.value(forKey: "developerExtrasEnabled") as? Bool, true)

    await harness.run("window.open('/popup')")
    await harness.host.until("the pop-up opens") { harness.applet.tabCount >= 2 }

    let popupExtras =
      harness.tab.webView.configuration.preferences.value(
        forKey: "developerExtrasEnabled") as? Bool

    XCTAssertEqual(popupExtras, false, "the pop-up kept developer extras on")
  }

  /// Catches a program's mark that leaves the preference on when the program has no turn, and a
  /// preference that stays off after the user's own input. The tab switches it through the host's
  /// budget, and the web view holds the answer.
  func testAProgramWithNoTurnTurnsThePreferenceOffAndTheUsersInputTurnsItOn() async throws {
    let harness = try await make()

    await harness.load("/page", expecting: "Page")
    exhaust(harness)

    let preferences = harness.tab.webView.configuration.preferences

    let other = ProgramBudgetSource(key: "session:9:9:9", name: "Other", window: 1, pane: 1)

    harness.tab.markProgramActivation(for: other)

    XCTAssertTrue(preferences.isElementFullscreenEnabled, "a program with turns was refused")

    harness.tab.markProgramActivation(for: Self.program)

    XCTAssertFalse(preferences.isElementFullscreenEnabled, "a program with no turn was allowed")
    XCTAssertFalse(harness.tab.fullscreen.isEnabled)

    harness.tab.noteUserInput()

    XCTAssertTrue(preferences.isElementFullscreenEnabled, "the user's input did not turn it on")
    XCTAssertTrue(harness.posts.isEmpty, "switching the preference posted a line")
    XCTAssertTrue(harness.host.recording.refusedSources.isEmpty)
  }

  /// Catches a failed request of a program with no turn that posts nothing, posts every time, or
  /// spends a turn. The first failed request of the stretch tells the user, the second does not,
  /// and a turn that came back meanwhile is still there afterwards.
  func testARefusedRequestPostsTheLimitLineOnceAndSpendsNothing() async throws {
    let harness = try await make()

    await harness.load("/page", expecting: "Page")
    await harness.run(Self.keep)

    let reports = countReports(on: harness.tab)

    exhaust(harness)
    harness.tab.markProgramActivation(for: Self.program)

    XCTAssertFalse(harness.tab.fullscreen.isEnabled)

    await harness.run(Self.ask)
    await harness.host.until("the limit line is posted") {
      harness.host.recording.refusedSources.count == 1
    }

    XCTAssertEqual(harness.host.recording.refusedSources, [Self.program])
    XCTAssertEqual(reports.count, 1)

    await harness.run(Self.ask)
    await harness.eventually("the second failed request is heard") { reports.count >= 2 }

    XCTAssertEqual(
      harness.host.recording.refusedSources.count, 1, "the limit line posted twice for a stretch")

    let budgets = harness.host.recording.budgets

    budgets.clock = { 1_011 }

    await harness.run(Self.ask)
    await harness.eventually("the third failed request is heard") { reports.count >= 3 }

    XCTAssertNil(
      budgets.secondsUntilTurn(.opening, for: Self.program.key),
      "the refilled turn was not there afterwards")
    XCTAssertTrue(
      budgets.canSpend(.opening, for: Self.program.key), "a refused request spent the turn")
    XCTAssertTrue(harness.posts.isEmpty)
  }

  /// Catches one failure reported twice. WebKit fires two events for it, and a report that is
  /// counted twice also makes a test that waits for the next one go on too soon.
  func testAFailedRequestReportsOnce() async throws {
    let harness = try await make()

    await harness.load("/page", expecting: "Page")
    await harness.run(
      "window.__last = 0; document.addEventListener('webkitfullscreenerror', function () { window.__last += 1 }); 1"
    )
    await harness.run(Self.keep)

    let reports = countReports(on: harness.tab)

    await harness.run(Self.ask)
    await harness.eventuallyAsync("the page saw the last event of the failure") {
      (try? await harness.tab.webView.evaluateJavaScript("window.__last") as? Int) ?? 0 >= 1
    }

    XCTAssertEqual(reports.count, 1)
  }

  /// Catches a player in a frame of another origin that the tab never hears of. The report comes
  /// from any frame, and the refusal counts the same.
  func testARefusalFromAFrameOfAnotherOriginPostsTheLimitLine() async throws {
    let framed = try await FixtureServer.start(handler: Self.handler())

    addTeardownBlock { framed.stop() }

    let harness = try await make(framePort: Int(framed.port))

    await harness.load("/player", expecting: "Player")
    await harness.eventually("the frame loads") {
      framed.requests.contains { $0.path == "/frame" }
    }

    let reports = countReports(on: harness.tab)

    exhaust(harness)
    harness.tab.markProgramActivation(for: Self.program)

    await harness.run("document.getElementById('f').contentWindow.postMessage('go', '*'); 1")
    await harness.eventually("the frame's refusal is heard") { reports.count >= 1 }

    XCTAssertEqual(harness.host.recording.refusedSources, [Self.program])
  }

  /// Catches a failed request that is not the budget's reported as if it were. With the preference
  /// on, a request still fails here because the page is not on screen. It fires the same event, and
  /// the tab never calls it the budget's.
  func testAFailedRequestThatIsNotTheBudgetsPostsNothing() async throws {
    let harness = try await make()

    await harness.load("/page", expecting: "Page")
    await harness.run(Self.keep)

    let reports = countReports(on: harness.tab)

    await harness.run(Self.ask)
    await harness.eventually("the failed request is heard") { reports.count >= 1 }

    XCTAssertTrue(harness.host.recording.refusedSources.isEmpty)

    exhaust(harness)
    harness.tab.markProgramActivation(for: Self.program)
    harness.tab.noteUserInput()

    await harness.run(Self.ask)
    await harness.eventually("the second failed request is heard") { reports.count >= 2 }

    XCTAssertTrue(
      harness.host.recording.refusedSources.isEmpty,
      "a request after the user's input was called the program's")
    XCTAssertTrue(harness.posts.isEmpty)
  }

  /// Catches an entry that is charged to the wrong kind, charged twice, or not through the host's
  /// gate. The tab asks for one Opening turn, and a program with none left is refused by the gate
  /// with the limit line.
  func testTheChargeSpendsOneOpeningTurnThroughTheHost() async throws {
    let harness = try await make()
    let budgets = harness.host.recording.budgets

    budgets.clock = { 1_000 }

    await harness.load("/page", expecting: "Page")

    for _ in 0..<6 { try harness.tab.chargeEntry(for: Self.program) }

    XCTAssertFalse(budgets.canSpend(.opening, for: Self.program.key))
    XCTAssertTrue(budgets.canSpend(.keyboard, for: Self.program.key), "another kind was spent")

    XCTAssertThrowsError(try harness.tab.chargeEntry(for: Self.program)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .rateLimited)
    }
    XCTAssertThrowsError(try harness.tab.chargeEntry(for: nil)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .failed)
    }

    XCTAssertEqual(harness.host.recording.refusedSources, [Self.program])
  }

  /// Catches a pane that takes the view it already shows off screen and puts it back. A tab closed
  /// in the background reaches this for the selected tab's view, which may be fullscreen then. A
  /// different view still takes the old one off.
  func testThePaneKeepsTheViewItAlreadyShows() {
    final class Spy: NSView {
      var removals = 0

      override func removeFromSuperview() {
        removals += 1
        super.removeFromSuperview()
      }
    }

    let pane = BrowserView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let first = Spy()
    let second = Spy()

    pane.show(page: first)
    pane.show(page: first)
    pane.show(page: first)

    XCTAssertEqual(first.removals, 0, "the view the pane already shows was taken off screen")
    XCTAssertTrue(first.isDescendant(of: pane))

    pane.show(page: second)

    XCTAssertEqual(first.removals, 1)
    XCTAssertNil(first.superview)
    XCTAssertTrue(second.isDescendant(of: pane))
  }

  /// Catches a pane left empty under a dialog's card. WebKit takes the web view out of its window when
  /// a page dialog ends a fullscreen, and leaves it with no superview. The selected tab's view comes
  /// back to the pane at once. The view of a tab that is not selected stays where it is.
  func testAViewWebKitTookOutOfItsWindowComesBackToTheSelectedTabsPane() async throws {
    let harness = try await make()

    await harness.load("/page", expecting: "Page")

    let first = harness.tab.webView

    first.removeFromSuperview()

    await harness.eventually("the selected tab's view comes back") {
      first.isDescendant(of: harness.applet.content)
    }

    harness.applet.openTab()

    let second = harness.tab.webView

    XCTAssertFalse(second === first)
    XCTAssertTrue(second.isDescendant(of: harness.applet.content))
    XCTAssertNil(first.superview, "the view of a tab that is not selected is in the pane")

    first.removeFromSuperview()
    second.removeFromSuperview()

    await harness.eventually("the selected tab's view comes back again") {
      second.isDescendant(of: harness.applet.content)
    }

    XCTAssertNil(first.superview, "the view of a tab that is not selected came back")
  }

  /// Catches an end that claims success without a process, or reports a process the system would
  /// not let uniterm end as ended. The tab maps what the guarded call said, and a page replaced
  /// after an end loads again in the same tab.
  func testTheTabReportsHowItsProcessEndedAndReplacesThePage() async throws {
    for (signalled, expected) in [
      (ProcessInspection.SignalResult.byToken, ProcessEnd.ended),
      (.gone, .alreadyGone), (.unreached, .notEnded),
    ] {
      var hang = HangPolicy()

      hang.process = WebContentProcess(
        pathOf: { _ in contentPath }, identify: { madeUp($0) }, signal: { _, _ in signalled })

      let harness = try await BrowserHarness.make(
        services: .testing(hang: hang), hosting: .window, handler: Self.handler())

      await harness.load("/page", expecting: "Page")

      XCTAssertEqual(harness.tab.endProcess(), expected, "\(signalled)")

      if expected != .notEnded {
        let old = harness.tab.webView
        let loads = harness.count("GET", "/page")

        harness.tab.replacePage()

        XCTAssertTrue(harness.tab.webView !== old, "the page was not replaced")

        await harness.eventually("the page loads again") { harness.count("GET", "/page") > loads }
      }

      harness.stop()
    }
  }

  private final class EndedLog: Sendable {
    private let pids = Mutex<[pid_t]>([])

    var all: [pid_t] { pids.withLock { $0 } }

    func add(_ pid: pid_t) { pids.withLock { $0.append(pid) } }
  }

  private final class SampleCount: Sendable {
    private let count = Mutex(0)

    func next() -> Int {
      count.withLock { value in
        value += 1
        return value
      }
    }
  }

  /// Hang policy with a timer the test fires and a process that records what it is told to end.
  private func recordingPolicy(timer: ManualHangTimer, ended: EndedLog) -> HangPolicy {
    let samples = SampleCount()
    var policy = timer.policy

    policy.process = WebContentProcess(
      pathOf: { _ in contentPath },
      sample: { _ in
        let n = samples.next()

        return ProcessSample(
          started: 1, processorNanoseconds: UInt64(n - 1) * 10_000_000_000,
          takenNanoseconds: UInt64(n - 1) * 10_000_000_000 + 1)
      },
      identify: { madeUp($0) },
      signal: { identity, _ in
        ended.add(identity.pid)

        return .byToken
      })

    return policy
  }

  /// Catches a closed fullscreen tab whose spinning process is never ended. WebKit's window can
  /// leave while the page spins, so the wait ends at once and only the old closed-tab watch is
  /// left to end the process. It runs for a fullscreen page too.
  func testClosingAFullscreenTabStillEndsAProcessThatSpins() async throws {
    let timer = ManualHangTimer()
    let ended = EndedLog()
    let harness = try await BrowserHarness.make(
      services: .testing(hang: recordingPolicy(timer: timer, ended: ended)), hosting: .window,
      handler: Self.handler())

    await harness.load("/page", expecting: "Page")

    let tab = harness.tab
    let pid = try XCTUnwrap(BrowserContentProcess.identifier(of: tab.webView))

    tab.fullscreenStateOf = { _ in .inFullscreen }
    tab.close()
    tab.fullscreenStateOf = { _ in .notInFullscreen }
    timer.fire()

    XCTAssertEqual(ended.all, [pid], "the spinning process was left running")

    tab.fullscreenStateOf = { $0.fullscreenState }
    harness.stop()
  }

  /// Catches a tab that is not shown and reaches fullscreen, as when a click is followed at once
  /// by a tab switch and the view moves between windows. Nothing then asked the page to leave.
  func testATabThatIsNotShownStartsTheWaitWhenItReachesFullscreen() async throws {
    let timer = ManualHangTimer()
    let harness = try await BrowserHarness.make(
      services: .testing(hang: timer.policy), hosting: .window, handler: Self.handler())

    addTeardownBlock { @MainActor in harness.stop() }

    await harness.load("/page", expecting: "Page")

    let hidden = harness.tab

    harness.applet.openTab()

    XCTAssertFalse(harness.tab === hidden)

    hidden.fullscreenStateOf = { _ in .inFullscreen }
    hidden.fullscreenStateChanged()

    XCTAssertEqual(hidden.fullscreenBound.phase, .waiting)

    hidden.fullscreenStateOf = { $0.fullscreenState }
  }

  /// A tab whose page reads as fullscreen, with the bound's panel and keys in the test's hands.
  private func makeFullscreen(timer: ManualHangTimer, app: FakeFullscreenEnvironment) async throws
    -> BrowserHarness
  {
    var policy = timer.policy

    policy.environment = app.environment

    let harness = try await BrowserHarness.make(
      services: .testing(hang: policy), hosting: .window, handler: Self.handler())

    await harness.load("/page", expecting: "Page")

    let tab = harness.tab

    tab.fullscreenStateOf = { _ in .inFullscreen }
    tab.fullscreenStateChanged()

    addTeardownBlock { @MainActor in
      tab.fullscreenStateOf = { $0.fullscreenState }
      harness.stop()
    }

    return harness
  }

  /// Catches an Esc meant for something else in the pane's window, such as a terminal pane, taken as
  /// a request to leave while WebKit's window is not over the pane's. An Esc in WebKit's own window
  /// always counts. After Keep Waiting one in the pane's window does too, since the user was told that
  /// Esc asks the page again.
  func testAnEscInThePanesWindowIsThePagesOnlyOverACoveredScreenOrAfterKeepWaiting() async throws {
    let timer = ManualHangTimer()
    let app = FakeFullscreenEnvironment()
    let harness = try await makeFullscreen(timer: timer, app: app)
    let tab = harness.tab
    let webkit = NSWindow()
    let pane = try XCTUnwrap(harness.applet.content.window)

    tab.fullscreenWindow = webkit
    tab.fullscreenBound.userEscape(in: pane)

    XCTAssertEqual(tab.fullscreenBound.phase, .idle, "an Esc the page never had started the wait")

    tab.fullscreenBound.userEscape(in: webkit)

    XCTAssertEqual(tab.fullscreenBound.phase, .waiting)

    timer.fire()
    try XCTUnwrap(app.shown.first).press(.keepWaiting)
    tab.fullscreenBound.userEscape(in: pane)

    XCTAssertEqual(tab.fullscreenBound.phase, .waiting, "the Esc after Keep Waiting was not heard")
  }

  /// Catches a question about a healthy page that waits for the user's answer to its own dialog, as
  /// after a tab switch under the card. WebKit's window is gone then. Once the dialog is answered, a
  /// page that still has not left is asked about.
  func testAPageThatWaitsInItsOwnDialogIsNotAskedAboutUntilTheDialogIsAnswered() async throws {
    let timer = ManualHangTimer()
    let app = FakeFullscreenEnvironment()
    let harness = try await makeFullscreen(timer: timer, app: app)
    let tab = harness.tab
    let dialog = PageDialog(kind: .confirm, message: "Keep going?", source: "", tab: tab) { _ in }

    XCTAssertTrue(harness.applet.tab(tab, present: dialog))

    tab.fullscreenBound.requestToLeave()
    timer.fire()
    timer.fire()

    XCTAssertTrue(app.panels.isEmpty, "a page that waits for the user was called stuck")

    harness.applet.dialogs.settle(dialog, .accepted)
    timer.fire()

    XCTAssertEqual(app.shown.count, 1, "nothing asks about a page that stays after its answer")
  }

  /// Catches the tab half of a late refusal: the gate refuses the entry, so the tab asks WebKit's
  /// window to leave, as the user's Esc does, and starts the wait at once.
  func testALateRefusalAsksWebKitsWindowToLeaveAndStartsTheWait() async throws {
    let timer = ManualHangTimer()
    let harness = try await BrowserHarness.make(
      services: .testing(hang: timer.policy), hosting: .window, handler: Self.handler())

    addTeardownBlock { @MainActor in harness.stop() }

    await harness.load("/page", expecting: "Page")
    exhaust(harness)

    let tab = harness.tab
    let webkit = NSWindow()
    let asked = Reports()

    webkit.contentView = NSView()
    webkit.contentView?.addSubview(tab.webView)

    tab.cancelFullscreenWindow = { window in
      if window === webkit { asked.count += 1 }
    }
    tab.fullscreenStateOf = { _ in .enteringFullscreen }
    tab.markProgramActivation(for: Self.program)
    tab.fullscreenStateChanged()

    XCTAssertEqual(asked.count, 1, "WebKit's window was not asked to leave")
    XCTAssertEqual(tab.fullscreenBound.phase, .waiting)

    tab.fullscreenStateOf = { $0.fullscreenState }
  }

  // MARK: A page whose process serves another tab's dialog

  /// The answers a dialog got, in order.
  private final class Answers {
    var all: [PageDialog.Answer] = []
  }

  /// Opens a pop-up from the opener, which shares the opener's content process, and holds a dialog
  /// for the opener as its page would raise one. Then the pop-up reads as fullscreen, and the user's
  /// Esc asks it to leave. The bound's panel is in the test's hands.
  ///
  /// The dialog is held before the pop-up reads as fullscreen, so only the bound acts on it here.
  private func popUpOverAWaitingOpener(
    timer: ManualHangTimer, app: FakeFullscreenEnvironment, webkit: NSWindow?
  ) async throws -> (
    harness: BrowserHarness, opener: BrowserTab, popup: BrowserTab, answers: Answers
  ) {
    var policy = timer.policy

    policy.environment = app.environment

    let harness = try await BrowserHarness.make(
      services: .testing(hang: policy), hosting: .window, handler: Self.handler())

    await harness.load("/opener", expecting: "Opener")

    let opener = harness.tab

    await harness.run("window.open('/popup')")
    await harness.host.until("the pop-up loads") {
      harness.applet.tabCount == 2 && harness.applet.title == "Popup" && !harness.tab.isLoading
    }

    let popup = harness.tab
    let answers = Answers()
    let dialog = PageDialog(kind: .confirm, message: "Keep going?", source: "", tab: opener) {
      answers.all.append($0)
    }

    XCTAssertTrue(harness.applet.tab(opener, present: dialog))
    XCTAssertTrue(
      PageWaits.tab(keeping: popup) === opener, "the pop-up does not wait on the opener")

    popup.fullscreenStateOf = { _ in .inFullscreen }
    popup.fullscreenStateChanged()
    popup.fullscreenWindow = webkit

    addTeardownBlock { @MainActor in
      popup.fullscreenStateOf = { $0.fullscreenState }
      webkit?.close()
      harness.stop()
    }

    popup.fullscreenBound.requestToLeave()

    return (harness, opener, popup, answers)
  }

  /// Catches the panel offered for a pop-up whose opener waits in a dialog, after WebKit's window
  /// left, as a tab switch to the opener does on macOS 26. The pop-up cannot leave while its process
  /// serves the opener's dialog, and Replace Page would end the opener's page with its question. The
  /// wait starts over instead, and the dialog waits for the user. Once the dialog is answered, a page
  /// that still has not left is asked about.
  func testAPopUpWhoseOpenerWaitsIsNotAskedAboutWhileWebKitsWindowIsGone() async throws {
    let timer = ManualHangTimer()
    let app = FakeFullscreenEnvironment()
    let (harness, opener, popup, answers) = try await popUpOverAWaitingOpener(
      timer: timer, app: app, webkit: nil)

    XCTAssertEqual(popup.place, .gone)

    timer.fire()
    timer.fire()

    XCTAssertTrue(
      app.panels.isEmpty, "the bound offered to end the process the opener's dialog waits in")
    XCTAssertEqual(popup.fullscreenBound.phase, .waiting)
    XCTAssertTrue(answers.all.isEmpty, "the opener's dialog was answered for the user")

    let dialog = try XCTUnwrap(harness.applet.dialogs.first(for: opener))

    harness.applet.dialogs.settle(dialog, .accepted)
    timer.fire()

    XCTAssertEqual(app.shown.count, 1, "nothing asks about a page that stays after the answer")
  }

  /// Catches the panel offered for a pop-up whose opener waits in a dialog while WebKit's window is
  /// up. Neither Esc nor the cancel sent when the dialog starts ends the fullscreen while the process
  /// waits on the opener's dialog, and Replace Page would end the opener's page.
  /// When the wait runs out, the opener's dialog is dismissed, the pane says so and names the tab,
  /// and the wait starts over for the exit that the answer frees.
  func testAPopUpWhoseOpenerWaitsHasTheOpenersDialogDismissedWhileWebKitsWindowIsUp() async throws {
    let timer = ManualHangTimer()
    let app = FakeFullscreenEnvironment()
    let webkit = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
      backing: .buffered, defer: false)

    webkit.isReleasedWhenClosed = false
    webkit.orderFrontRegardless()

    let (harness, opener, popup, answers) = try await popUpOverAWaitingOpener(
      timer: timer, app: app, webkit: webkit)

    XCTAssertNotEqual(popup.place, .gone)

    timer.fire()

    XCTAssertTrue(
      app.panels.isEmpty, "the bound offered to end the process the opener's dialog waits in")
    XCTAssertEqual(answers.all, [.dismissed], "the opener's dialog still holds the process")
    XCTAssertNil(harness.applet.dialogs.first(for: opener))
    XCTAssertEqual(popup.fullscreenBound.phase, .waiting)
    XCTAssertEqual(
      harness.host.recording.banners.last??.text,
      "uniterm dismissed the dialog in the tab \u{201C}Opener\u{201D}. A page in fullscreen shares that "
        + "tab's process and cannot answer while the dialog waits.")
  }

  private static let looksUp = "typeof document.documentElement.requestFullscreen"

  /// Catches a page that loses its fullscreen function for good because nothing of the page touched
  /// `Element` before the preference went off, which is a page with no script of its own. The
  /// function stays through the stretch and after it, and a document loaded during the stretch
  /// gets it too, since the preference is on while the load runs and off again after.
  func testAPageWithNoScriptKeepsItsFullscreenFunctionAndSoDoesTheNextDocument() async throws {
    let harness = try await make(timer: ManualHangTimer())

    await harness.load("/page", expecting: "Page")
    exhaust(harness)

    harness.tab.markProgramActivation(for: Self.program)

    XCTAssertFalse(harness.tab.fullscreen.isEnabled)
    let whileOff = await harness.run(Self.looksUp)

    XCTAssertEqual(whileOff as? String, "function", "lost while off")

    harness.tab.noteUserInput()

    let afterwards = await harness.run(Self.looksUp)

    XCTAssertEqual(afterwards as? String, "function", "lost after the stretch")

    harness.tab.markProgramActivation(for: Self.program)
    await harness.load("/second", expecting: "Second")

    let next = await harness.run(Self.looksUp)

    XCTAssertEqual(
      next as? String, "function", "a document loaded during the stretch has no fullscreen function"
    )
    XCTAssertFalse(harness.tab.fullscreen.isEnabled)

    await harness.eventually("the load gives the preference back") { !self.isOn(harness.tab) }
  }

  // MARK: A program's activation and a load

  private static let gate = PrivateCapabilityGate(
    report: PrivateCapabilityReport(available: [.userGestureScript]))

  /// Reads from the page without giving it activation, which WebKit's public call does while it runs
  /// and takes away after.
  private func quietly(_ source: String, on tab: BrowserTab) async -> Any? {
    let view = tab.webView

    return await withCheckedContinuation { (done: CheckedContinuation<UncheckedAnswer, Never>) in
      do {
        try DirectWebKit.evaluate(
          source, in: .page, activation: .none, on: view, gate: Self.gate
        ) { done.resume(returning: UncheckedAnswer(value: (try? $0.get()) ?? nil)) }
      } catch {
        done.resume(returning: UncheckedAnswer(value: nil))
      }
    }.value
  }

  private struct UncheckedAnswer: @unchecked Sendable {
    let value: Any?
  }

  private func isOn(_ tab: BrowserTab) -> Bool {
    tab.webView.configuration.preferences.isElementFullscreenEnabled
  }

  /// Opens `path` with the program out of turns, and gives the page a click of the program's, through
  /// the events the click command builds.
  private func clickWithNoTurn(
    _ harness: BrowserHarness, _ path: String, expecting title: String
  ) async throws -> BrowserTab {
    await harness.load(path, expecting: title)
    exhaust(harness)

    let tab = harness.tab
    let view = try XCTUnwrap(tab.webView as? BrowserWebView)

    tab.deliver(
      TrustedInput.clickEvents(
        at: view.convert(NSPoint(x: 200, y: 200), to: nil), count: 1,
        windowNumber: try XCTUnwrap(view.window).windowNumber),
      to: view, for: Self.program)

    XCTAssertFalse(isOn(tab), "the click of a program with no turn left fullscreen on")

    return tab
  }

  /// Catches a load that turns fullscreen on while the old page still holds the click's activation.
  /// The click handler starts a load that a server holds back, so the old page goes on running. It
  /// had activation when it handled the click, and it has none once fullscreen is on.
  func testALoadTurnsFullscreenOnOnlyOnceTheClicksActivationIsGone() async throws {
    let harness = try await make(timer: ManualHangTimer())
    let tab = try await clickWithNoTurn(harness, "/acts?load", expecting: "Acts")

    await harness.eventually("the load turns fullscreen on") { self.isOn(tab) }

    let held = await quietly("window.__held", on: tab)
    let holds = await quietly("navigator.userActivation.isActive", on: tab)

    XCTAssertEqual(held as? Bool, true, "the click gave the page no activation to check for")
    XCTAssertEqual(holds as? Bool, false, "the old page holds activation with fullscreen on")
    XCTAssertEqual(tab.activations.outstanding, 0)
    XCTAssertTrue(harness.host.recording.refusedSources.isEmpty, "the check posted a limit line")
  }

  /// Catches the same hole through typed text, whose second key gives activation after anything
  /// that was done at the first.
  func testTypedTextLeavesNoActivationForALoadEither() async throws {
    let harness = try await make(timer: ManualHangTimer())

    await harness.load("/acts?load", expecting: "Acts")
    await harness.run("document.getElementById('f').focus(); 1")
    exhaust(harness)

    let tab = harness.tab
    let view = try XCTUnwrap(tab.webView as? BrowserWebView)
    let window = try XCTUnwrap(view.window)

    XCTAssertTrue(window.makeFirstResponder(view))

    let events = try TrustedInput.strokes(typing: "ab").flatMap {
      TrustedInput.events(for: $0, windowNumber: window.windowNumber)
    }

    tab.deliver(events, to: view, for: Self.program)

    await harness.eventually("the load turns fullscreen on") { self.isOn(tab) }

    let held = await quietly("window.__held", on: tab)
    let holds = await quietly("navigator.userActivation.isActive", on: tab)

    XCTAssertEqual(held as? Bool, true)
    XCTAssertEqual(holds as? Bool, false)
  }

  /// Catches the same hole through a gesture script, whose activation outlives the script.
  func testAGestureScriptLeavesNoActivationForALoadEither() async throws {
    let harness = try await make(timer: ManualHangTimer())

    await harness.load("/acts?load", expecting: "Acts")
    exhaust(harness)

    let tab = harness.tab

    try tab.runGestureScript(
      expression: "run()", world: .page, gate: Self.gate, for: Self.program, completion: { _ in })

    XCTAssertEqual(tab.activations.outstanding, 1, "the script's activation was not counted")

    await harness.eventually("the load turns fullscreen on") { self.isOn(tab) }

    let held = await quietly("window.__held", on: tab)
    let holds = await quietly("navigator.userActivation.isActive", on: tab)

    XCTAssertEqual(held as? Bool, true)
    XCTAssertEqual(holds as? Bool, false)
  }

  /// Presses the mouse on a control that is disabled, which gives the page no event to report. What is
  /// on its way then stays on its way, so a test sees whether something else is taken for its answer.
  private func pressWhereNothingAnswers(_ tab: BrowserTab) throws {
    let view = try XCTUnwrap(tab.webView as? BrowserWebView)

    tab.deliver(
      TrustedInput.clickEvents(
        at: view.convert(NSPoint(x: 200, y: 200), to: nil), count: 1,
        windowNumber: try XCTUnwrap(view.window).windowNumber),
      to: view, for: Self.program)
  }

  /// Catches a gesture script's late answer taken for the answer to a newer click. The user's input
  /// came between them, and the click is still on its way.
  func testAnOldScriptsAnswerSaysNothingOfANewerClick() async throws {
    let harness = try await make(timer: ManualHangTimer())

    await harness.load("/disabled", expecting: "Disabled")

    let tab = harness.tab
    var answered = false

    try tab.runGestureScript(
      expression: "1", world: .page, gate: Self.gate, for: Self.program,
      completion: { _ in answered = true })

    tab.noteUserInput()
    try pressWhereNothingAnswers(tab)

    XCTAssertFalse(answered, "the script answered too soon to be late")

    await harness.eventually("the old script answers") { answered }

    XCTAssertEqual(tab.activations.outstanding, 1, "the old answer was taken for the click's")
  }

  /// Catches the page's late report of an old key taken for the report of a newer click.
  func testAnOldKeysReportSaysNothingOfANewerClick() async throws {
    let harness = try await make(timer: ManualHangTimer())

    await harness.load("/disabled", expecting: "Disabled")

    let tab = harness.tab
    let view = try XCTUnwrap(tab.webView as? BrowserWebView)
    let heard = Reports()
    let original = tab.fullscreenErrors.onActivation

    tab.fullscreenErrors.onActivation = {
      heard.count += 1
      original?()
    }

    let number = try XCTUnwrap(view.window).windowNumber
    let events = try TrustedInput.strokes(typing: "a").flatMap {
      TrustedInput.events(for: $0, windowNumber: number)
    }

    tab.deliver(events, to: view, for: Self.program)
    tab.noteUserInput()
    try pressWhereNothingAnswers(tab)

    await harness.eventually("the page reports the old key") { heard.count == 1 }

    XCTAssertEqual(tab.activations.outstanding, 1, "the old report was taken for the click's")
  }

  /// Catches a redirect that takes the preference from its own load. A server that sends the load
  /// elsewhere asks again for the same load, and the end of that load gives the preference back. No
  /// timer runs here, so only the load's end can.
  func testALoadTheServerRedirectsGivesThePreferenceBackWhenItEnds() async throws {
    let harness = try await make(timer: ManualHangTimer())

    await harness.load("/page", expecting: "Page")
    exhaust(harness)

    let tab = harness.tab

    tab.markProgramActivation(for: Self.program)
    await harness.run("location.href = '/hop'; 1")
    await harness.eventually("the redirected page shows") { tab.pageTitle == "Second" }

    let next = await harness.run(Self.looksUp)

    XCTAssertEqual(next as? String, "function", "the redirected page has no fullscreen function")

    await harness.eventually("the load gives the preference back") { !self.isOn(tab) }
  }

  /// Catches a key counted twice. WebKit hands a key the page left unhandled to the web view again, as
  /// the same event, and the page reports it once.
  func testAKeyWebKitHandsBackIsCountedOnce() async throws {
    let harness = try await make()

    await harness.load("/page", expecting: "Page")

    let view = try XCTUnwrap(harness.tab.webView as? BrowserWebView)
    let events = try TrustedInput.strokes(typing: "a").flatMap {
      TrustedInput.events(for: $0, windowNumber: try XCTUnwrap(view.window).windowNumber)
    }
    let press = try XCTUnwrap(events.first)

    view.keyDown(with: press)

    XCTAssertEqual(harness.tab.activations.outstanding, 1)

    await harness.eventually("the page reports the key") {
      harness.tab.activations.outstanding == 0
    }

    view.keyDown(with: press)

    XCTAssertEqual(harness.tab.activations.outstanding, 0, "the key was counted again")
  }

  /// Catches activation left behind by a click in a frame of another origin.
  func testAClickInAFrameOfAnotherOriginLeavesNoActivationForALoadEither() async throws {
    let framed = try await FixtureServer.start(handler: Self.handler())

    addTeardownBlock { framed.stop() }

    let harness = try await make(
      framePort: Int(framed.port), timer: ManualHangTimer())
    let tab = try await clickWithNoTurn(harness, "/player", expecting: "Player")

    await harness.eventually("the load turns fullscreen on") { self.isOn(tab) }

    let holds = await quietly("navigator.userActivation.isActive", on: tab)

    XCTAssertEqual(holds as? Bool, false)
  }

  /// Catches fullscreen turned on for the whole page by something that does not replace it. A frame
  /// the click handler adds loads, and a step within the document moves, and the page that handled
  /// the click stays, with its activation.
  func testAFrameAndAStepInTheDocumentLeaveFullscreenOff() async throws {
    for act in ["frame", "fragment"] {
      let harness = try await make()
      let frames = harness.count("GET", "/second")
      let tab = try await clickWithNoTurn(harness, "/acts?\(act)", expecting: "Acts")

      await harness.eventually("\(act): the page acted") {
        act == "frame"
          ? harness.count("GET", "/second") > frames : tab.webView.url?.fragment == "here"
      }

      let held = await quietly("window.__held", on: tab)

      XCTAssertEqual(held as? Bool, true, act)
      XCTAssertFalse(isOn(tab), "\(act) turned fullscreen on")
      XCTAssertFalse(tab.fullscreen.heldOnForLoad, act)
    }
  }

  /// Catches a load of a busy page that turns fullscreen on though nobody could ask the page. The
  /// load goes on once the limit passes, with fullscreen off.
  func testALoadFromABusyPageRunsWithFullscreenOff() async throws {
    let timer = ManualHangTimer()
    let harness = try await BrowserHarness.make(
      services: .testing(hang: timer.policy), hosting: .window, handler: Self.handler())

    addTeardownBlock { @MainActor in harness.stop() }

    let tab = try await clickWithNoTurn(harness, "/acts?busy", expecting: "Acts")
    let before = timer.scheduled

    await harness.eventually("the load asks the page") { timer.scheduled > before }

    XCTAssertEqual(harness.count("GET", "/stalled"), 0, "the load did not wait for the answer")

    timer.fire()

    await harness.eventually("the load goes on") { harness.count("GET", "/stalled") == 1 }

    XCTAssertFalse(isOn(tab))
    XCTAssertFalse(tab.fullscreen.heldOnForLoad)
  }

  // MARK: The page's slot

  /// Catches a constraint on the page that WebKit would save. WebKit saves what the web view's
  /// superview holds as a page enters fullscreen, and activates it when the exit finishes, which can
  /// be after the web view is freed. The slot holds none, and the page still fills the pane below the
  /// toolbar through a resize, and in a pane too short for the toolbar.
  func testThePageFillsASlotThatHoldsNoConstraintWebKitWouldSave() throws {
    let pane = BrowserView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let window = NSWindow(
      contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
    let web = WKWebView(frame: .zero)

    window.contentView = pane
    pane.show(page: web)

    let slot = try XCTUnwrap(web.superview)

    for size in [
      NSSize(width: 600, height: 400), NSSize(width: 900, height: 700),
      NSSize(width: 300, height: 200), NSSize(width: 300, height: 10),
      NSSize(width: 600, height: 400),
    ] {
      window.setContentSize(size)
      pane.layoutSubtreeIfNeeded()

      let frame = web.convert(web.bounds, to: pane)
      let toolbar = pane.toolbar.frame
      let below = pane.isFlipped ? pane.bounds.maxY - toolbar.maxY : toolbar.minY

      XCTAssertEqual(frame.width, pane.bounds.width, accuracy: 0.5, "\(size)")
      XCTAssertEqual(frame.height, max(0, below), accuracy: 0.5, "\(size)")

      let saved = slot.constraints.filter {
        !String(describing: type(of: $0)).contains("AutoresizingMask")
      }

      XCTAssertEqual(saved, [], "WebKit would save these")
    }
  }

  /// Catches an exit that finishes late and puts an old page back under the one the pane shows now.
  /// WebKit puts the page back beside its placeholder, so the placeholder's place leaves the pane
  /// with the page it stood for.
  func testAnOldPagePutBackLateNeverReachesThePane() throws {
    let pane = BrowserView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let old = NSView()
    let placeholder = NSView()

    pane.show(page: old)

    old.superview?.addSubview(placeholder)
    old.removeFromSuperview()

    pane.show(page: NSView())

    placeholder.superview?.addSubview(old)

    XCTAssertFalse(old.isDescendant(of: pane))
    XCTAssertFalse(placeholder.isDescendant(of: pane))
  }

  /// Catches a closed page's web view that uniterm keeps while WebKit leaves fullscreen, one taken out
  /// of WebKit's window before the exit has ended, and one left there after. WebKit takes its
  /// placeholder out of the slot as the exit ends. Nothing but WebKit's window keeps the view until
  /// then, so once that lets go the view is gone.
  func testAClosedPagesViewStaysInWebKitsWindowUntilItsPlaceholderGoes() async throws {
    let pane = BrowserView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let webkit = NSWindow()
    let content = NSView()
    let placeholder = NSView()

    webkit.contentView = content

    weak var closed: BrowserWebView?

    autoreleasepool {
      let web = BrowserWebView(frame: .zero, configuration: WKWebViewConfiguration())

      closed = web

      pane.show(page: web)
      web.superview?.addSubview(placeholder)
      content.addSubview(web)
      web.letGo()
      pane.show(page: NSView())
    }

    XCTAssertFalse(placeholder.isDescendant(of: pane), "the slot stayed in the pane")
    XCTAssertTrue(closed?.superview === content, "the view left WebKit's window too soon")

    autoreleasepool { placeholder.removeFromSuperview() }

    await BrowserHarness.eventually("nothing keeps the closed view") {
      autoreleasepool { closed == nil }
    }

    XCTAssertTrue(content.subviews.isEmpty, "WebKit's window still holds the view")
  }
}
