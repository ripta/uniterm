import AppKit
import XCTest

/// A page enters fullscreen in the real app, and leaves it. Each test proves a contract that needs
/// the real window server: WebKit's own fullscreen window, the user's Esc, the pane's keyboard after
/// the page returns, and the question a page that does not leave is asked.
///
/// The pages come from `BrowserFixtureServer`, and each reports what it saw to `/report`. What the
/// app holds is read through the debug hook's `describe-fullscreen`, which reads the app's own
/// windows and never waits on accessibility. A busy page loops for a bounded time, so a test that
/// fails leaves nothing spinning.
@MainActor
final class BrowserFullscreenUITests: UnitermUITestCase {
  private var server: BrowserFixtureServer!
  private var port = ""

  override func setUpWithError() throws {
    try super.setUpWithError()

    executionTimeAllowance = 300

    let server = BrowserFixtureServer(scratch: scratch)

    self.server = server
    addTeardownBlock { server.stop() }
  }

  /// Turns on WebKit's fullscreen log channel, in the app and its content processes. The kept log
  /// collects it, so an entry WebKit refuses or ends says why.
  private static let webKitFullscreenLogging = [
    "-WebCoreLogging", "Fullscreen=debug", "-WebKit2Logging", "Fullscreen=debug",
  ]

  /// The hook's folder, and a throwaway persistent store named by a fixed UUID. WebKit writes a
  /// page's log only for a session that allows it, and a store kept in memory never does, so the
  /// fullscreen channel above stays silent without this store.
  private var launchEnvironment: [String: String] {
    [
      "UNITERM_TEST_BROWSER_DIR": scratch + "-browser-hook",
      "UNITERM_BROWSER_STORE": "8E1F4C2A-6B3D-4A57-9C0E-2F7D5B1A3E64",
    ]
  }

  // MARK: Pages

  /// Starts a WebKit GPU process with a WebGL context. WebKit's fullscreen window controller refuses
  /// an entry, with no log, while no GPU process runs, and nothing else on these pages needs one.
  /// So every page carries this, and `launch` skips a test on a machine where none starts.
  private static let gpu = """
    <canvas id=gpu width=1 height=1 style="position:absolute;left:0;top:0;width:1px;height:1px"></canvas>
    <script>
    window.gpuContext = document.getElementById('gpu').getContext('webgl');
    if (window.gpuContext) { window.gpuContext.clear(window.gpuContext.COLOR_BUFFER_BIT); }
    </script>
    """

  private static let script = """
    <script>
    function log(message) { console.log('ui ' + message); fetch('/report?' + message); }
    function logNow(message) {
      console.log('ui ' + message);
      var request = new XMLHttpRequest();
      request.open('GET', '/report?' + message, false);
      request.send();
    }
    document.addEventListener('keydown', function (e) { log('key=' + e.key); });
    document.getElementById('enter').addEventListener('click', function () {
      document.documentElement.requestFullscreen().then(function () {}, function (e) {
        log('error=' + encodeURIComponent(e.message) + '&name=' + e.name + state());
      });
    });
    document.addEventListener('fullscreenerror', function () { log('fullscreenerror' + state()); });
    function state() {
      var activation = navigator.userActivation;
      return '&enabled=' + document.fullscreenEnabled + '&visibility=' + document.visibilityState
        + '&focus=' + document.hasFocus()
        + '&activation=' + (activation ? activation.isActive + '/' + activation.hasBeenActive : 'none');
    }
    """

  private static func page(title: String, after: String = "") -> String {
    """
    <!doctype html><title>\(title)</title>
    <body style="margin:0"><button id=enter style="display:block;width:100vw;height:100vh">Enter fullscreen</button>
    \(gpu)
    </body>
    \(script)
    document.addEventListener('fullscreenchange', function () {
      if (!document.fullscreenElement) { log('change=out'); return; }
      logNow('change=in');
      \(after)
    });
    log('loaded');
    </script>
    """
  }

  /// A page of buttons that tells the controller the user clicked, so a script waits for the user.
  private static let proceed = """
    <!doctype html><title>Proceed</title>
    <body style="margin:0"><button id=go style="display:block;width:100vw;height:100vh">Continue</button>
    \(gpu)
    <script>
    document.getElementById('go').addEventListener('click', function () {
      console.log('ui go'); fetch('/report?go');
    });
    </script></body>
    """

  private static let plain = page(title: "Fullscreen")

  /// Goes busy 300 ms after it enters, for a bounded time. The report that it is about to is a
  /// synchronous request, so it is sent before the loop starts.
  private static let busy = page(
    title: "Busy",
    after: """
      setTimeout(function () {
        var request = new XMLHttpRequest();
        request.open('GET', '/report?busy=start', false);
        request.send();
        var end = Date.now() + 40000;
        while (Date.now() < end) {}
      }, 300);
      """)

  /// Closes its own window at the moment its address names, which only a window a page opened may
  /// do: as it enters, while WebKit's window is still on its way in, once it is in, 8 s later, at
  /// two points of the way out, and as soon as it is out. With `busy` it keeps its process busy
  /// right after. Its report that it entered is not waited for, since waiting would move the close.
  private static let closer = """
    <!doctype html><title>Closer</title>
    <body style="margin:0"><button id=enter style="display:block;width:100vw;height:100vh">Enter fullscreen</button>
    \(gpu)</body>
    <script>
    var words = location.search.slice(1).split('-'), when = words[0];
    function log(message) { navigator.sendBeacon('/report?' + message); }
    function leave() {
      log('closing=' + location.search.slice(1));
      window.close();
      if (words[1] === 'busy') {
        setTimeout(function () { var end = Date.now() + 4000; while (Date.now() < end) {} }, 50);
      }
    }
    function exitThen(wait) {
      document.exitFullscreen();
      setTimeout(leave, wait);
    }
    document.getElementById('enter').addEventListener('click', function () {
      document.documentElement.requestFullscreen();
    });
    document.addEventListener('fullscreenchange', function () {
      if (!document.fullscreenElement) { if (when === 'left') { leave(); } return; }
      if (when === 'entering') { leave(); }
      if (when === 'entered') { setTimeout(leave, 2000); }
      if (when === 'later') { setTimeout(leave, 8000); }
      if (when === 'exiting') { setTimeout(function () { exitThen(150); }, 2000); }
      if (when === 'exitingLate') { setTimeout(function () { exitThen(400); }, 2000); }
      if (when === 'left') { setTimeout(function () { document.exitFullscreen(); }, 2000); }
    });
    log('loaded');
    </script>
    """

  /// Opens the page that closes itself in a new tab, from one link that fills the page.
  private static let closerOpener = """
    <!doctype html><title>Opening</title>
    <body style="margin:0"><a id=go target="_blank" style="display:block;width:100vw;height:100vh">Open</a>
    \(gpu)
    <script>document.getElementById('go').href = '/closer.html' + location.search;</script></body>
    """

  /// Runs a timer, so a debugger's pause has script to stop.
  private static let ticking = page(title: "Ticking", after: "setInterval(function () {}, 100);")

  /// Does what its address names as it handles an input, and asks for fullscreen 600 ms later,
  /// when a user's activation is still good. The page says when it asks and how that came out, so a
  /// test that sees no fullscreen knows the page did ask. `frame` adds a frame, and `load` starts a
  /// load that never finishes.
  ///
  /// The page acts at the second click of a double click and at the eighth key, since each press gives
  /// activation again. It lingers over the first press, so whatever uniterm sends right behind the
  /// input reaches the page before the later presses do.
  private static let later = """
    <!doctype html><title>Later</title>
    <body style="margin:0"><input id=f style="display:block;width:100vw;height:40vh">
    <button id=enter style="display:block;width:100vw;height:60vh">Enter fullscreen</button>
    \(gpu)</body>
    <script>
    function log(message) { fetch('/report?' + message, { keepalive: true }); }
    var what = location.search.slice(1), clicks = 0, keys = 0;
    function act() {
      log('acted=' + what);
      if (what === 'frame') {
        var frame = document.createElement('iframe');
        frame.src = '/proceed.html';
        document.body.appendChild(frame);
      } else {
        location.href = '/stall';
      }
      setTimeout(function () {
        document.documentElement.requestFullscreen().then(function () {}, function () {
          log('refused=' + what);
        });
      }, 600);
    }
    document.addEventListener('click', function () { if (++clicks === 2) { act(); } });
    document.addEventListener('keydown', function () { if (++keys === 8) { act(); } });
    function linger() { var end = Date.now() + 300; while (Date.now() < end) {} }
    document.addEventListener('mousedown', linger, { once: true });
    document.addEventListener('keydown', linger, { once: true });
    document.addEventListener('fullscreenchange', function () {
      log(document.fullscreenElement ? 'change=in' : 'change=out');
    });
    log('loaded=' + what);
    </script>
    """

  private static let asking = page(
    title: "Asking",
    after: "setTimeout(function () { log('confirm=' + confirm('Keep going?')); }, 1500);")

  private static let opener = """
    <!doctype html><title>Opener</title>
    <p><a href="/fullscreen.html" target="_blank">Open the fullscreen page</a></p>
    \(gpu)
    """

  /// Opens a pop-up that can fill the screen and shares this page's process. Once the server serves
  /// `/go.txt`, which the test writes when it is ready, it asks with `alert()` from the background.
  /// It says so before it asks and after its script goes on.
  private static let waiter = """
    <!doctype html><title>Waiter</title>
    <p><a href="/popup.html" target="_blank">Open the pop-up</a></p>
    \(gpu)
    <script>
    function poll() {
      fetch('/go.txt').then(function (answer) {
        if (!answer.ok) { setTimeout(poll, 200); return; }
        navigator.sendBeacon('/report?asking');
        alert('The synthetic opener asks.');
        navigator.sendBeacon('/report?answered');
      });
    }
    poll();
    </script>
    """

  // MARK: Helpers

  private func web(in window: XCUIElement) -> XCUIElement {
    window.webViews.firstMatch
  }

  private func browser(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["browser"]
  }

  private func launch(_ path: String) throws -> (app: XCUIApplication, window: XCUIElement) {
    let app = launchApp(environment: launchEnvironment, arguments: Self.webKitFullscreenLogging)
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)

    port = try server.start(in: self, app: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5), "no launcher. \(focusReport(app))")

    app.typeKey("5", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(browser(in: window).appears(timeout: 10), "no browser pane")

    app.typeKey("l", modifierFlags: .command)
    app.typeText("http://127.0.0.1:\(port)\(path)\n")

    XCTAssertTrue(server.waitForRequest("GET \(path)"), "the page was never requested")

    try requireGPUProcess()

    return (app, window)
  }

  /// Skips the test when no WebKit GPU process runs 10 s after the page was requested. Every page
  /// starts one, so a machine that still has none cannot give a page the screen, and every entry the
  /// test makes would fail for that one reason.
  ///
  /// It throws from the test's own frame. A skip thrown inside an assertion is recorded as a failure.
  private func requireGPUProcess() throws {
    let prefix = "webkit-gpu-processes: "

    let running = pollUntil(timeout: 10) {
      describe().contains { line in
        line.hasPrefix(prefix) && (Int(line.dropFirst(prefix.count)) ?? 0) > 0
      }
    }

    guard !running else { return }

    throw XCTSkip(
      "WebKit runs no GPU process on this machine, even for a page with a WebGL context, and its "
        + "fullscreen window controller refuses every entry without one")
  }

  /// What the hook reports now, one line each.
  private func describe() -> [String] {
    let directory = scratch + "-browser-hook"

    try? FileManager.default.removeItem(atPath: directory + "/describe-fullscreen.done")
    FileManager.default.createFile(atPath: directory + "/describe-fullscreen", contents: Data())

    let text = waitForFile(directory + "/describe-fullscreen.done", timeout: 10) ?? ""

    return text.split(separator: "\n").map(String.init)
  }

  /// Waits until the page is in fullscreen and not entering. WebKit ignores an Esc pressed while the
  /// page is still entering, about 0.6 s, so a test that presses it sooner would be testing that.
  private func waitForEntry(timeout: TimeInterval = 15) -> Bool {
    pollUntil(timeout: timeout) {
      describe().contains { $0.hasPrefix("view: state=2 window=WebCoreFullScreenWindow") }
    }
  }

  private func holds(_ line: String) -> Bool {
    describe().contains(line)
  }

  private func waitFor(_ line: String, timeout: TimeInterval = 15) -> Bool {
    pollUntil(timeout: timeout) { holds(line) }
  }

  /// The one web view the pane holds, as the hook sees it, or nil when it is not in the main
  /// window. `idle` asks for a view whose page is out of fullscreen.
  private func paneView(idle: Bool = true) -> String? {
    describe().first {
      $0.hasPrefix(idle ? "view: state=0 window=MainWindow" : "view: state=")
        && $0.contains("window=MainWindow") && $0.contains("visible=true")
    }
  }

  /// Enters fullscreen with the user's click, and leaves it with Esc. Returns the page's frame
  /// before and after, which must be one.
  private func enterAndLeave(
    in app: XCUIApplication, window: XCUIElement, tag: String
  ) throws -> (before: String, after: String) {
    let button = web(in: window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15), "\(tag): the page shows no button")
    XCTAssertTrue(waitUntilHittable(button, timeout: 10), "\(tag): the button cannot take a click")

    let before = try XCTUnwrap(paneView(), "\(tag): the hook finds no page in the pane")

    button.click()

    XCTAssertTrue(
      server.waitForRequest("GET /report?change=in"),
      "\(tag): the click did not fill the screen. The server saw \(server.requests)")
    XCTAssertTrue(waitForEntry(), "\(tag): WebKit's window is not up. \(describe())")

    let entered = describe()

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(
      server.waitForRequest("GET /report?change=out"),
      "\(tag): Esc did not leave fullscreen. Entered with \(entered). Now \(describe()) \(server.requests)"
    )
    XCTAssertTrue(waitFor("webkit-window: false"), "\(tag): WebKit's window stayed up")

    let after = try XCTUnwrap(
      pollValue(timeout: 10) { paneView() }, "\(tag): the page is not back in its pane")

    app.typeText("q")

    XCTAssertTrue(
      server.waitForRequest("GET /report?key=q"),
      "\(tag): the page lost the keyboard. \(focusReport(app))")

    return (before, after)
  }

  private func pollValue<T>(timeout: TimeInterval, _ read: () -> T?) -> T? {
    var found: T?

    _ = pollUntil(timeout: timeout) {
      found = read()

      return found != nil
    }

    return found
  }

  // MARK: The user's own fullscreen

  /// Catches a page that never enters because the preference is off, a page that stays up after Esc,
  /// a web view that comes back in a different place, and one that comes back without the keyboard.
  /// The click is the user's own, so it spends no budget, and the page's own events prove the entry.
  func testTheUsersClickFillsTheScreenAndEscBringsThePageBackWithItsLayoutAndKeyboard() throws {
    try server.write(page: "fullscreen.html", Self.plain)

    let (app, window) = try launch("/fullscreen.html")
    let frames = try enterAndLeave(in: app, window: window, tag: "pane")

    XCTAssertEqual(frames.before, frames.after, "the page came back with another layout")
  }

  /// Catches a pop-up that cannot enter, as when it shares its opener's preferences or builds
  /// without them. The pop-up is the selected tab, and its own button fills the screen.
  func testAPopUpFillsTheScreenAndComesBack() throws {
    try server.write(page: "opener.html", Self.opener)
    try server.write(page: "fullscreen.html", Self.plain)

    let (app, window) = try launch("/opener.html")
    let link = web(in: window).links["Open the fullscreen page"]

    XCTAssertTrue(link.appears(timeout: 15), "the opener shows no link")

    link.click()

    XCTAssertTrue(server.waitForRequest("GET /fullscreen.html"), "the link opened no pop-up")

    let frames = try enterAndLeave(in: app, window: window, tag: "pop-up")

    XCTAssertEqual(frames.before, frames.after)
  }

  /// Catches a page that cannot leave when uniterm's own window is in native full screen, where
  /// WebKit puts its window over a Space of its own.
  func testTheWindowInNativeFullScreenStillGetsThePageBack() throws {
    try server.write(page: "fullscreen.html", Self.plain)

    let (app, window) = try launch("/fullscreen.html")

    XCTAssertTrue(holds("main-window-fullscreen: false"), "\(describe())")

    window.buttons[XCUIIdentifierFullScreenWindow].click()

    XCTAssertTrue(
      waitFor("main-window-fullscreen: true"),
      "uniterm's window never entered native full screen. \(describe())")

    let frames = try enterAndLeave(in: app, window: window, tag: "native full screen")

    XCTAssertTrue(
      holds("main-window-fullscreen: true"), "uniterm's window left its own full screen")

    XCTAssertEqual(frames.before, frames.after)
  }

  // MARK: The page on another Space

  /// Fills another Space with the page, and goes back to the pane's, as a swipe does.
  private func goBackToThePanesSpace(_ app: XCUIApplication, window: XCUIElement) {
    let button = web(in: window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15))
    XCTAssertTrue(waitUntilHittable(button, timeout: 10))

    button.click()

    XCTAssertTrue(waitForEntry(), "the page is not fullscreen. \(describe())")
    XCTAssertTrue(holds("webkit-window-on-active-space: true"), "\(describe())")

    app.typeKey(.leftArrow, modifierFlags: [.control, .function])

    XCTAssertTrue(
      waitFor("webkit-window-on-active-space: false"), "the Space did not change. \(describe())")
    XCTAssertTrue(holds("webkit-window: true"), "the page left with the Space. \(describe())")
  }

  /// Catches an Esc meant for uniterm's own window that asks whether to replace a healthy page. The
  /// page fills another Space, where it stays.
  func testAnEscBesideAPageThatFillsAnotherSpaceAsksNothing() throws {
    try server.write(page: "fullscreen.html", Self.plain)

    let (app, window) = try launch("/fullscreen.html")

    goBackToThePanesSpace(app, window: window)

    XCTAssertEqual(fullscreenDo("pane-key escape"), "done")
    XCTAssertFalse(
      pollUntil(timeout: 14) { holds("panel: true") }, "an Esc the page never had asked about it")
    XCTAssertTrue(waitForEntry(), "the Esc reached the page. \(describe())")
  }

  /// Catches a closed page that keeps its Space, or a watch that goes on for it, when the user closes
  /// the tab from the pane's Space.
  func testClosingAPageThatFillsAnotherSpaceLeavesNothing() throws {
    try server.write(page: "fullscreen.html", Self.plain)

    let (app, window) = try launch("/fullscreen.html")

    goBackToThePanesSpace(app, window: window)

    XCTAssertEqual(fullscreenDo("menu w"), "done")

    checkNothingIsLeft(app, "another Space")
  }

  // MARK: A page dialog

  /// Catches a page dialog that leaves an empty pane under its card, as WebKit pulls the web view
  /// out of its window when a dialog ends fullscreen. The page is in its pane under the card, and
  /// answering the card lets the page go on. It also catches a question whether to replace a healthy
  /// page while the user thinks, both when the pane takes the page back and after a tab switch.
  func testAPageDialogInFullscreenLeavesThePageInItsPaneUnderTheCard() throws {
    try server.write(page: "asking.html", Self.asking)

    let (app, window) = try launch("/asking.html")
    let button = web(in: window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15))
    XCTAssertTrue(waitUntilHittable(button, timeout: 10))

    button.click()

    XCTAssertTrue(server.waitForRequest("GET /report?change=in"), "the page never entered")

    XCTAssertTrue(waitFor("card: true"), "the card never showed. \(describe())")
    XCTAssertTrue(waitFor("webkit-window: false"), "WebKit's window stayed up under the card")
    XCTAssertNotNil(
      pollValue(timeout: 10) { paneView(idle: false) },
      "the page is not in its pane under the card. \(describe())")

    // The user may take as long as they like over the question. Nobody asked the page to leave, so no
    // wait may start. The bound is 10 s, and this looks past it.
    XCTAssertFalse(
      pollUntil(timeout: 14) { holds("panel: true") },
      "a page that waits for the user's answer was called stuck")

    // A tab switch takes the page out of the pane and asks it to leave, which it cannot do before the
    // user answers.
    XCTAssertEqual(fullscreenDo("menu t"), "done")
    XCTAssertTrue(waitFor("card: false"), "the new tab shows the other tab's card. \(describe())")
    XCTAssertFalse(
      pollUntil(timeout: 14) { holds("panel: true") },
      "a page that waits for the user's answer in another tab was called stuck")
    XCTAssertEqual(fullscreenDo("menu w"), "done")
    XCTAssertTrue(waitFor("card: true"), "the card did not come back. \(describe())")

    XCTAssertEqual(fullscreenDo("click browser-dialog-ok"), "done")
    XCTAssertTrue(
      server.waitForRequest("GET /report?confirm=true"), "the answer never reached the page")
    XCTAssertNotNil(
      pollValue(timeout: 10) { paneView() },
      "the page is not back in its pane, out of fullscreen, after the answer. \(describe())")
  }

  // MARK: A page whose process serves another tab's dialog

  /// Catches a pop-up in fullscreen whose opener asks with `alert()`. The pop-up shares the opener's
  /// process, so it stops answering, and every snapshot of the app waits on it. On every macOS build
  /// probed, the pop-up could not leave while the alert waited, so the alert is dismissed. The
  /// opener's script goes on, the pane's banner names the opener's tab, and the pop-up answers again
  /// and leaves on Esc. Whether VoiceOver reads the banner is left to a person.
  ///
  /// It also catches a dismissal that ends the opener's page, as Replace Page would, by the one
  /// request for that page.
  ///
  /// Between the alert and the dismissal the test asks the app only through the hook, which never
  /// asks accessibility. Before the fix the wait for the opener's script fails first, and the query
  /// for the banner then hangs.
  func testAPopUpInFullscreenWhoseOpenerAsksHasTheAlertDismissedAndNamed() throws {
    try server.write(page: "waiter.html", Self.waiter)
    try server.write(page: "popup.html", Self.page(title: "Popup"))

    let (app, window) = try launch("/waiter.html")
    let link = web(in: window).links["Open the pop-up"]

    XCTAssertTrue(link.appears(timeout: 15), "the opener shows no link")

    link.click()

    XCTAssertTrue(server.waitForRequest("GET /popup.html"), "the link opened no pop-up")

    let button = web(in: window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15), "the pop-up shows no button")
    XCTAssertTrue(waitUntilHittable(button, timeout: 10))

    button.click()

    XCTAssertTrue(server.waitForRequest("GET /report?change=in"), "the pop-up never entered")
    XCTAssertTrue(waitForEntry(), "the pop-up is not fullscreen. \(describe())")

    try server.write(page: "go.txt", "go\n")

    XCTAssertTrue(
      server.waitForRequest("POST /report?asking", timeout: 20),
      "the opener never asked. The server saw \(server.requests)")
    XCTAssertTrue(
      server.waitForRequest("POST /report?answered", timeout: 20),
      "the opener's alert still holds the process. \(describe())")
    XCTAssertTrue(holds("webkit-window: true"), "the pop-up left fullscreen. \(describe())")
    XCTAssertEqual(
      server.requests("GET /waiter.html").count, 1, "the opener's page was loaded again")

    let text =
      "uniterm dismissed the dialog in the tab \u{201C}Waiter\u{201D}. A page in fullscreen shares "
      + "that tab's process and cannot answer while the dialog waits."

    XCTAssertTrue(holds("banner: " + text), "the pane shows no banner. \(describe())")

    // A query of the page in WebKit's window. Before the fix it waits on the pop-up's process.
    XCTAssertTrue(
      web(in: app).buttons["Enter fullscreen"].appears(timeout: 10),
      "a query of the pop-up did not answer")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(
      server.waitForRequest("GET /report?change=out"),
      "the pop-up did not leave on Esc. \(describe())")
    XCTAssertNotNil(
      pollValue(timeout: 10) { paneView() }, "the pop-up is not back in its pane. \(describe())")

    let banner = window.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH 'pane-load-failure-' AND label == 'Dialog dismissed'")
    ).firstMatch

    XCTAssertTrue(banner.appears(timeout: 10), "the banner has no name. \(describe())")
    XCTAssertEqual(banner.value as? String, text)
  }

  // MARK: A page that does not leave

  /// Does one thing through the debug hook, and returns its answer. A busy page makes accessibility
  /// queries hang, and XCUITest asks one before every event it sends, so once a busy page fills the
  /// screen the test sends keys and presses the panel's buttons through the hook. Each goes through
  /// the app's own event path.
  private func fullscreenDo(_ command: String) -> String? {
    let directory = scratch + "-browser-hook"

    try? FileManager.default.removeItem(atPath: directory + "/fullscreen-do.done")
    try? command.write(toFile: directory + "/fullscreen-do", atomically: true, encoding: .utf8)

    return waitForFile(directory + "/fullscreen-do.done", timeout: 10)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Fills the screen with the busy page and returns once it is busy. The busy page makes
  /// XCUITest's own queries hang, so nothing after this one asks it anything.
  private func fillTheScreenWithABusyPage(_ app: XCUIApplication, window: XCUIElement) throws {
    let button = web(in: window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15))
    XCTAssertTrue(waitUntilHittable(button, timeout: 10))

    button.click()

    XCTAssertTrue(server.waitForRequest("GET /report?change=in"), "the page never entered")
    XCTAssertTrue(waitForEntry(), "the page is not fullscreen. \(describe())")
    XCTAssertTrue(
      server.waitForRequest("GET /report?busy=start"),
      "the page never went busy. \(server.requests)")
  }

  /// Catches a busy page that keeps the screen after the user's Esc, Keep Waiting that ends the page,
  /// an Esc after it that starts nothing, and Replace Page that leaves the screen taken. WebKit cannot
  /// leave while the page's process is busy, so the panel shows after the bound over the screen the
  /// page still holds, and it takes the keyboard there. Replace Page ends the page, frees the screen,
  /// and loads the page again in its tab.
  func testABusyPageAfterTheUsersEscShowsThePanelWhoseButtonsKeepWaitingAndReplaceThePage() throws {
    try server.write(page: "busy.html", Self.busy)

    let (app, window) = try launch("/busy.html")

    try fillTheScreenWithABusyPage(app, window: window)

    XCTAssertEqual(fullscreenDo("key escape"), "done")

    XCTAssertTrue(
      pollUntil(timeout: 40) { holds("panel: true") }, "the panel never showed. \(describe())")

    XCTAssertTrue(holds("panel-key: true"), "the panel did not take the keyboard. \(describe())")
    XCTAssertTrue(holds("webkit-window: true"), "WebKit's window was not up under the panel")

    XCTAssertEqual(fullscreenDo("panel-click keep"), "done")
    XCTAssertTrue(waitFor("panel: false"), "the panel stayed after Keep Waiting")
    XCTAssertEqual(server.requests("GET /busy.html").count, 1, "Keep Waiting loaded the page again")

    XCTAssertEqual(fullscreenDo("key escape"), "done")
    XCTAssertTrue(
      pollUntil(timeout: 40) { holds("panel: true") },
      "the next Esc started no new wait. \(describe())")

    XCTAssertEqual(fullscreenDo("panel-click replace"), "done")
    XCTAssertTrue(waitFor("panel: false"), "the panel stayed after Replace Page")
    XCTAssertTrue(waitFor("webkit-window: false"), "WebKit's window stayed up")

    XCTAssertTrue(
      server.waitForRequest("GET /busy.html", count: 2),
      "the page did not load again in its tab. \(server.requests)")
  }

  /// Catches a panel the keyboard cannot answer. Esc is Keep Waiting. The panel opens with Keep
  /// Waiting focused, so Tab moves to Replace Page and Space presses it.
  func testThePanelAnswersToKeys() throws {
    try server.write(page: "busy.html", Self.busy)

    let (app, window) = try launch("/busy.html")

    try fillTheScreenWithABusyPage(app, window: window)

    XCTAssertEqual(fullscreenDo("key escape"), "done")

    XCTAssertTrue(
      pollUntil(timeout: 40) { holds("panel: true") }, "no panel. \(describe())")

    XCTAssertEqual(fullscreenDo("panel-key escape"), "done")
    XCTAssertTrue(waitFor("panel: false"), "Esc did not answer Keep Waiting")

    XCTAssertEqual(fullscreenDo("key escape"), "done")
    XCTAssertTrue(
      pollUntil(timeout: 40) { holds("panel: true") }, "the next Esc asked nothing. \(describe())")

    XCTAssertEqual(fullscreenDo("panel-key tab"), "done")
    XCTAssertEqual(fullscreenDo("panel-key space"), "done")

    XCTAssertTrue(waitFor("panel: false"), "Tab, Space did not press Replace Page")
    XCTAssertTrue(
      server.waitForRequest("GET /busy.html", count: 2),
      "the keyboard's Replace Page did not replace the page. \(server.requests)")
  }

  // MARK: A controller drives the page

  private struct Controller {
    let app: XCUIApplication
    let window: XCUIElement
    let port: String
    let output: String
    let status: String
    let errors: String
  }

  private struct ControllerDidNotStart: Error, CustomStringConvertible {
    let description: String
  }

  /// What every controller script starts with: its powers, a browser pane beside the terminal, and
  /// the helpers. It exits with 3 when this build's browser has no console or debugger capability,
  /// and the test skips. Otherwise it says "capable" before the test's own body runs.
  private static func prelude(port: String) -> String {
    """
    (declare-permissions {:name "Synthetic Fullscreen Controller"}
      {:kind :pane-control}
      {:kind :browser-navigation}
      {:kind :browser-read}
      {:kind :browser-input}
      {:kind :browser-console}
      {:kind :browser-script}
      {:kind :browser-debug})

    (import uniterm)
    (import uniterm/browser)

    (defn say [text] (print text) (file/flush stdout))

    (def me (get (uniterm/list-windows) 0))
    (def layout
      (uniterm/request-layout
        (me :pane-id)
        {:split :row
         :children [{:pane-id (me :pane-id)}
                    {:open :browser :control :remote-controlled
                     :url "http://127.0.0.1:\(port)/proceed.html"}]}))
    (def [_ placed] (layout :panes))
    (def browser (placed :pane-id))
    (def caps (browser/capabilities browser))
    (unless (and (get caps :browser/console) (get caps :browser/debugger)) (os/exit 3))
    (say "capable")

    (defn open-tab [path]
      (get (uniterm/send-command browser :browser 0 :open {:url (string "http://127.0.0.1:\(port)" path)}) :tab-id))

    (defn select-tab [tab] (uniterm/send-command tab :browser 0 :select {}))

    (defn wait-text [reader text seconds]
      (def deadline (+ (os/clock) seconds))
      (var found false)
      (while (and (not found) (< (os/clock) deadline))
        (def [ok message] (protect (browser/wait-for reader "console-message" 2000)))
        (when (and ok message (string/find text (string (get message :text ""))))
          (set found true)))
      found)

    (defn exhaust []
      (var opened 0)
      (var more true)
      (while more
        (def [ok _] (protect (open-tab "/fullscreen2.html")))
        (if ok (++ opened) (set more false)))
      opened)

    """
  }

  private func startController(pages: [String: String], body: (String) -> String) throws
    -> Controller
  {
    let command = try bundledCommand()

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: launchEnvironment, arguments: Self.webKitFullscreenLogging)
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    for (name, text) in pages { try server.write(page: name, text) }

    let port = try server.start(in: self, app: app)
    let script = scratch + "-fullscreen.janet"
    let shell = scratch + "-fullscreen.sh"
    let errors = scratch + "-fullscreen.err"
    let status = scratch + "-fullscreen.status"

    try write(Self.prelude(port: port) + body(port), to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).out" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, errors, status, status + ".out"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let controller = Controller(
      app: app, window: window, port: port, output: status + ".out", status: status,
      errors: errors)

    try requireCapable(controller)

    return controller
  }

  /// Waits for the prelude's capability check, so a build without the capabilities skips at once
  /// with that reason, and a script that never got that far stops the test with its own error.
  ///
  /// A skip thrown later, from inside an assertion, is caught by the assertion and recorded as a
  /// failure that names neither the missing capability nor the script's error.
  private func requireCapable(_ controller: Controller) throws {
    guard !waitSaid("capable", in: controller) else { return }

    if ended(controller) == "exit=3\n" {
      throw XCTSkip(
        "this build's browser has no console or debugger capability. A private class or selector "
          + "they need is missing or changed on this macOS build")
    }

    throw ControllerDidNotStart(
      description: "the script never passed its capability check. \(ran(controller))")
  }

  /// What the script has printed so far.
  private func said(_ controller: Controller) -> String {
    (try? String(contentsOfFile: controller.output, encoding: .utf8)) ?? ""
  }

  /// The status line the shell wrote once the script ended, or nil while it runs.
  private func ended(_ controller: Controller) -> String? {
    try? String(contentsOfFile: controller.status, encoding: .utf8)
  }

  /// What the script printed, and once it has ended, its exit status and its error output. A
  /// failure message carries it, so a script that stopped early names its own cause.
  private func ran(_ controller: Controller) -> String {
    guard let status = ended(controller) else { return "It printed: \(said(controller))" }

    let errors = (try? String(contentsOfFile: controller.errors, encoding: .utf8)) ?? ""

    return "It printed: \(said(controller)) It ended with \(status) Its errors: \(errors)"
  }

  /// Waits until the script prints `marker`. It stops early once the script has ended, since the
  /// shell writes the status only after the script's output is complete.
  private func waitSaid(_ marker: String, in controller: Controller, timeout: TimeInterval = 90)
    -> Bool
  {
    _ = pollUntil(timeout: timeout) {
      said(controller).contains(marker) || ended(controller) != nil
    }

    return said(controller).contains(marker)
  }

  private func userClicks(_ controller: Controller) {
    let button = web(in: controller.window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15), "the page shows no button")
    XCTAssertTrue(waitUntilHittable(button, timeout: 10))

    button.click()
  }

  private func entries() -> Int { server.requests("GET /report?change=in").count }

  private let pagesForControl: [String: String] = [
    "fullscreen.html": BrowserFullscreenUITests.plain,
    "fullscreen2.html": BrowserFullscreenUITests.page(title: "Fullscreen two"),
    "proceed.html": BrowserFullscreenUITests.proceed,
  ]

  /// Catches a program's click that does not fill the screen, one that spends nothing, a program
  /// with no turn that still gets fullscreen, a user's click that does nothing after a refusal in
  /// the same document, and one that does nothing in a document loaded after it. The budget is the
  /// opening budget, six turns that refill one every ten seconds. The count of tabs the script can
  /// still open after the click shows the click spent one.
  func testAProgramsClickEntersAndSpendsATurnAndOneWithNoTurnShowsNothing() throws {
    let controller = try startController(pages: pagesForControl) { port in
      """
      (def t0 (os/clock))
      (def a (open-tab "/fullscreen.html"))
      (def reader (browser/events browser a))
      (browser/watch-console a)
      (os/sleep 3)
      (browser/click a 100 100)
      (unless (wait-text reader "change=in" 60) (os/exit 4))
      (say "program-entered")
      (unless (wait-text reader "change=out" 120) (os/exit 5))
      (say "left")
      (def opened (exhaust))
      (say (string "opens " opened " elapsed " (- (os/clock) t0)))
      (select-tab a)
      (os/sleep 1)
      (browser/click a 100 100)
      (say "clicked-without-turn")
      (os/sleep 25)
      (exhaust)
      (select-tab a)
      (os/sleep 1)
      (browser/click a 100 100)
      (uniterm/send-command a :browser 0 :navigate {:url "http://127.0.0.1:\(port)/fullscreen2.html"})
      (os/sleep 4)
      (say "navigated")
      # The run stays alive while the user's last click is checked.
      (os/sleep 25)
      """
    }

    XCTAssertTrue(
      waitSaid("program-entered", in: controller),
      "the program's click did not enter. \(ran(controller))")
    XCTAssertTrue(waitForEntry(), "the page is not fullscreen. \(describe())")
    XCTAssertEqual(entries(), 1)

    controller.app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(waitSaid("left", in: controller), "Esc did not end it. \(ran(controller))")
    XCTAssertTrue(waitSaid("elapsed", in: controller), "the script never counted its turns")

    let counted = said(controller).split(separator: "\n").first { $0.hasPrefix("opens ") }
    let fields = (counted ?? "").split(separator: " ")
    let opened = fields.count > 3 ? Int(fields[1]) : nil
    let elapsed = fields.count > 3 ? Double(fields[3]) : nil

    XCTAssertNotNil(opened, "the count was \(String(describing: counted))")

    if let opened, let elapsed {
      let refilled = Int(elapsed / 10)

      XCTAssertLessThanOrEqual(
        opened, 3 + refilled,
        "the program's entry spent no turn: it opened \(opened) tabs after \(elapsed) s")
    }

    XCTAssertTrue(waitSaid("clicked-without-turn", in: controller))
    XCTAssertFalse(
      pollUntil(timeout: 4) { holds("webkit-window: true") },
      "a program with no turn left got fullscreen")
    XCTAssertEqual(entries(), 1, "a program with no turn entered")

    userClicks(controller)

    XCTAssertTrue(
      pollUntil(timeout: 15) { entries() == 2 },
      "the user's click did nothing after a refusal, in the same document. \(describe())")
    XCTAssertTrue(waitForEntry())

    controller.app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(
      pollUntil(timeout: 15) { server.requests("GET /report?change=out").count == 2 },
      "Esc did not end the user's entry")
    XCTAssertTrue(waitSaid("navigated", in: controller))

    userClicks(controller)

    XCTAssertTrue(
      pollUntil(timeout: 15) { entries() == 3 },
      "the user's click did nothing in a document loaded after a refusal. \(describe())")
    XCTAssertTrue(waitForEntry())

    controller.app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(
      pollUntil(timeout: 15) { server.requests("GET /report?change=out").count == 3 },
      "Esc did not end the user's entry in the next document. \(describe())")
    XCTAssertTrue(waitFor("webkit-window: false"), "WebKit's window stayed up. \(describe())")
  }

  /// Catches a program with no turn whose page waits out the refusal. Its page handles the input,
  /// starts something that loads, and asks for fullscreen a little later. Nothing that loads may turn
  /// fullscreen on while the page still holds the program's activation, so every request fails. The
  /// page says that it asked and was refused, so a page that never asked does not pass. It is given
  /// every kind of input a program has that reaches it without the debugger.
  func testAProgramWithNoTurnShowsNothingWhenItsPageAsksLater() throws {
    var pages = pagesForControl

    pages["later.html"] = Self.later

    let controller = try startController(pages: pages) { _ in
      """
      (def tabs @{})
      (each what ["frame" "load" "typed" "script"]
        (put tabs what (open-tab (string "/later.html?" what))))
      (os/sleep 3)

      (defn spent []
        (exhaust)
        (while (not (get (protect (open-tab "/fullscreen2.html")) 0)) (os/sleep 0.2)))

      (defn turn [what act]
        (def tab (get tabs what))
        (select-tab tab)
        (os/sleep 1)
        (spent)
        (select-tab tab)
        (act tab)
        (os/sleep 4)
        (say (string "asked " what)))

      (turn "frame" (fn [tab] (browser/click tab 100 400 :count 2)))
      (turn "load" (fn [tab] (browser/click tab 100 400 :count 2)))
      (turn "typed" (fn [tab] (browser/type-text tab "abcdefgh")))
      (turn "script" (fn [tab] (browser/run-gesture-script tab "act(); return 1" :world :page)))
      (say "done")
      """
    }

    XCTAssertTrue(
      waitSaid("done", in: controller, timeout: 200),
      "the script stopped. \(ran(controller)) \(describe())")

    for what in ["frame", "load", "typed", "script"] {
      XCTAssertEqual(
        server.requests("GET /report?acted=\(what)").count, 1,
        "\(what): the page never handled the input. \(server.requests("GET /report"))")
      XCTAssertEqual(
        server.requests("GET /report?refused=\(what)").count, 1,
        "\(what): the page's request was not refused. \(server.requests("GET /report"))")
    }

    XCTAssertEqual(entries(), 0, "a program with no turn got fullscreen")
  }

  /// Catches a tab switch that leaves a fullscreen page up, and a tab that cannot enter again
  /// afterwards. A program selects another tab while the page is fullscreen, and the page leaves.
  /// Selecting the tab again and clicking enters once more.
  ///
  /// The page's report to the fixture server says it left, since the server hears it whether or not
  /// the tab is selected. The program waits 15 s before it selects the tab again, so the page must
  /// leave while its tab is not selected.
  func testASwitchAwayFromAFullscreenPageEndsItAndTheTabCanEnterAgain() throws {
    let controller = try startController(pages: pagesForControl) { _ in
      """
      (def a (open-tab "/fullscreen.html"))
      (def b (open-tab "/proceed.html"))
      (def reader (browser/events browser a))
      (browser/watch-console a)
      (select-tab a)
      (os/sleep 3)
      (browser/click a 100 100)
      (unless (wait-text reader "change=in" 60) (os/exit 4))
      (say "entered")
      (os/sleep 2)
      (select-tab b)
      (say "switched")
      (os/sleep 15)
      (select-tab a)
      (os/sleep 3)
      (browser/click a 100 100)
      (os/sleep 3)
      (say "again")
      (os/sleep 3)
      """
    }

    XCTAssertTrue(waitSaid("entered", in: controller), "no entry. \(ran(controller))")
    XCTAssertTrue(waitForEntry())
    XCTAssertTrue(waitSaid("switched", in: controller), "no switch. \(ran(controller))")
    XCTAssertTrue(
      pollUntil(timeout: 10) { server.requests("GET /report?change=out").count == 1 },
      "the switch left the page up. \(describe())")
    XCTAssertTrue(waitFor("webkit-window: false"), "WebKit's window stayed up. \(describe())")

    let after = describe()

    XCTAssertFalse(after.contains { $0.hasPrefix("view: state=2") }, "\(after)")
    XCTAssertTrue(
      after.contains("seen-view: state=0 window=none path=/fullscreen.html"),
      "the page left, and WebKit still holds it in fullscreen. \(after)")
    XCTAssertTrue(waitSaid("again", in: controller))
    XCTAssertTrue(
      pollUntil(timeout: 20) { entries() == 2 }, "the tab could not enter again. \(describe())")
    XCTAssertTrue(waitForEntry())
  }

  /// Catches a busy page that keeps the screen after a program selects another tab, and one that
  /// WebKit still holds in fullscreen with no question to the user. The tab can enter again after.
  ///
  /// The panel shows after the bound exactly when WebKit still holds the page in fullscreen, and
  /// Replace Page then ends the page. In the VM WebKit's window leaves at the switch on every build.
  /// macOS 26 holds the page in fullscreen until the busy page answers, so it asks. macOS 27 ends the
  /// fullscreen at the switch, so it has nothing to ask about. The test reads the page's state and
  /// holds each case to its rule.
  func testASwitchAwayFromABusyFullscreenPageFreesTheScreenAndTheTabEntersAgain() throws {
    var pages = pagesForControl

    pages["busy.html"] = Self.busy

    let controller = try startController(pages: pages) { _ in
      """
      (def a (open-tab "/busy.html"))
      (def b (open-tab "/proceed.html"))
      (def reader (browser/events browser a))
      (browser/watch-console a)
      (select-tab a)
      (os/sleep 3)
      (browser/click a 100 100)
      (unless (wait-text reader "change=in" 60) (os/exit 4))
      (say "entered")
      (os/sleep 1)
      (select-tab b)
      (say "switched")
      (os/sleep 40)
      (select-tab a)
      (os/sleep 8)
      (browser/click a 100 100)
      (say "clicked-again")
      (os/sleep 5)
      """
    }

    XCTAssertTrue(waitSaid("switched", in: controller), "no switch. \(ran(controller))")

    let asked = pollUntil(timeout: 15) { holds("panel: true") }
    let now = describe()
    let page = now.filter { $0.hasPrefix("seen-view: ") && $0.hasSuffix(" path=/busy.html") }

    XCTAssertEqual(page.count, 1, "the hook does not see the busy page. \(now)")

    let stillUp = page.contains { !$0.hasPrefix("seen-view: state=0 ") }

    XCTAssertEqual(
      asked, stillUp,
      asked
        ? "the panel asked about a page that left. \(now)"
        : "WebKit holds the busy page in fullscreen, and the panel never showed. \(now)")

    if asked {
      XCTAssertEqual(fullscreenDo("panel-click replace"), "done")
      XCTAssertTrue(waitFor("panel: false"))
      XCTAssertTrue(waitFor("webkit-window: false"))
    } else {
      XCTAssertTrue(holds("webkit-window: false"), "the busy page kept the screen. \(now)")
    }

    XCTAssertTrue(
      waitSaid("clicked-again", in: controller), "the script never went on. \(ran(controller))"
    )
    XCTAssertTrue(
      pollUntil(timeout: 30) { entries() >= 2 },
      "the replaced tab could not enter again. \(server.requests)")
  }

  // MARK: A page that goes away while it is fullscreen

  /// Waits until a closed page can do nothing more, and then checks the app. WebKit finishes an exit
  /// after the close, the app looks at the page's process once more when the bound runs out, and it
  /// may end the process then. A check made sooner passes over a crash in any of them.
  private func checkNothingIsLeft(_ app: XCUIApplication, _ name: String, processEnds: Bool = false)
  {
    XCTAssertTrue(
      waitFor("webkit-window: false"), "\(name): the screen did not come back. \(describe())")
    XCTAssertTrue(
      waitFor("closed-pages-watched: 0", timeout: 40),
      "\(name): the app still watches the page, or is gone. \(describe())")

    XCTAssertTrue(
      waitFor("closed-views: 0"), "\(name): something holds the closed web view. \(describe())")

    if processEnds {
      XCTAssertTrue(
        pollUntil(timeout: 20) {
          let now = describe()

          return !now.isEmpty && !now.contains("fullscreen-process: alive")
        }, "\(name): the page's process still runs. \(describe())")
    }

    let left = describe()

    XCTAssertFalse(left.isEmpty, "\(name): the app answers nothing")
    XCTAssertFalse(
      left.contains { $0.hasPrefix("view: ") && !$0.hasPrefix("view: state=0") },
      "\(name): a fullscreen page is left. \(left)")
    XCTAssertEqual(app.state, .runningForeground, "\(name): the app is gone")
  }

  /// Opens the page that closes itself in a tab, clicks its button, and checks the app after it
  /// closed itself. The pop-up shares its opener's process, so the process goes on.
  ///
  /// The next moment starts once nothing holds the closed web view, which is when WebKit has ended its
  /// exit. The app watches a closed page's process for longer, until the bound runs out. One wait after
  /// the last moment sees every watch end, so a crash there names the test and not the moment.
  ///
  /// With `hidden` the app is hidden before the page closes, when none of its windows is on screen,
  /// WebKit's included, and shown again once nothing more happens.
  private func checkClosing(_ moments: [String], hidden: Bool = false) throws {
    try server.write(page: "opening.html", Self.closerOpener)
    try server.write(page: "closer.html", Self.closer)

    let (app, window) = try launch("/opening.html?" + moments[0])

    for (index, moment) in moments.enumerated() {
      if index > 0 {
        app.typeKey("l", modifierFlags: .command)
        app.typeText(address("/opening.html?" + moment) + "\n")
        XCTAssertTrue(server.waitForRequest("GET /opening.html?" + moment))
      }

      let link = web(in: window).links["Open"]

      XCTAssertTrue(link.appears(timeout: 15), "\(moment): the opener shows no link")
      XCTAssertTrue(waitUntilHittable(link, timeout: 10))

      link.click()

      let button = web(in: window).buttons["Enter fullscreen"]

      XCTAssertTrue(button.appears(timeout: 15), "\(moment): the pop-up shows no button")
      XCTAssertTrue(waitUntilHittable(button, timeout: 10))

      button.click()

      if hidden {
        XCTAssertTrue(waitForEntry(), "\(moment): the page is not fullscreen. \(describe())")
        XCTAssertEqual(fullscreenDo("hide"), "done")
        XCTAssertTrue(waitFor("app-active: false"), "\(moment): the app did not hide")
      }

      XCTAssertTrue(
        server.waitForPost("/report?closing=" + moment),
        "\(moment): the page never closed itself. \(server.requests)")

      if hidden {
        XCTAssertTrue(waitFor("closed-pages-watched: 0", timeout: 40), "\(describe())")
        XCTAssertEqual(fullscreenDo("unhide"), "done")
        app.activate()

        // XCTest's own record of the app can trail the app, and reads as in the background until it
        // catches up.
        XCTAssertTrue(waitFor("app-active: true"), "\(moment): the app did not come back")
        XCTAssertTrue(
          waitForForeground(app), "\(moment): XCTest never saw the app in front. \(describe())")
      }

      // The page reports before it closes, so an app that watches nothing yet proves nothing. The hook
      // has seen the page's view, and lists it for as long as the view lives.
      XCTAssertTrue(
        pollUntil(timeout: 15) {
          let now = describe()

          return !now.isEmpty
            && !now.contains { $0.hasPrefix("seen-view: ") && $0.hasSuffix(" path=/closer.html") }
        }, "\(moment): something holds the closed web view. \(describe())")
      XCTAssertTrue(
        waitFor("webkit-window: false"), "\(moment): the screen did not come back. \(describe())")
    }

    checkNothingIsLeft(app, moments.joined(separator: ", "))
  }

  /// Catches a crash, or a window left up, when a page closes while WebKit's window is still on its
  /// way in. WebKit owes the page an answer then, and crashes when the view is gone first.
  func testAPageThatClosesAsItEntersGivesTheScreenBackAndCrashesNothing() throws {
    try checkClosing(["entering", "entering-busy"])
  }

  /// Catches the same when the page is in. WebKit's exit ends after the close, and reads the page and
  /// the web view then.
  func testAPageThatClosesInFullscreenGivesTheScreenBackAndCrashesNothing() throws {
    try checkClosing(["entered", "entered-busy"])
  }

  /// Catches the same when the page is already on its way out, and when it has only just left.
  func testAPageThatClosesAsItLeavesGivesTheScreenBackAndCrashesNothing() throws {
    try checkClosing(["exiting", "exiting-busy", "exitingLate", "left"])
  }

  /// Catches the same in a hidden app, where no window is on screen to say the page is up.
  func testAPageThatClosesInFullscreenWhileTheAppIsHiddenCrashesNothing() throws {
    try checkClosing(["later"], hidden: true)
  }

  private func address(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }

  /// Catches a tab the user closes over a busy fullscreen page that leaves the screen taken, the
  /// spinning process running, or the app crashed as the process ends. The tab has a process of its
  /// own, so the app ends it when the bound runs out.
  func testClosingTheTabOfABusyFullscreenPageEndsItsProcessAndCrashesNothing() throws {
    try server.write(page: "proceed.html", Self.proceed)
    try server.write(page: "busy.html", Self.busy)

    let (app, window) = try launch("/proceed.html")

    app.typeKey("t", modifierFlags: .command)
    app.typeKey("l", modifierFlags: .command)
    app.typeText(address("/busy.html") + "\n")
    XCTAssertTrue(server.waitForRequest("GET /busy.html"))

    try fillTheScreenWithABusyPage(app, window: window)

    XCTAssertEqual(fullscreenDo("menu w"), "done")

    checkNothingIsLeft(app, "tab", processEnds: true)
    XCTAssertNotNil(paneView(), "the other tab is not in the pane. \(describe())")
  }

  /// Catches the same for the pane, whose own views go with it while WebKit still leaves.
  func testClosingThePaneOfABusyFullscreenPageCrashesNothing() throws {
    try server.write(page: "busy.html", Self.busy)

    let (app, window) = try launch("/busy.html")

    try fillTheScreenWithABusyPage(app, window: window)

    XCTAssertEqual(fullscreenDo("menu w"), "done")

    checkNothingIsLeft(app, "pane", processEnds: true)
    XCTAssertFalse(
      describe().contains { $0.hasPrefix("view: ") }, "the pane is still there. \(describe())")
  }

  /// Catches the same for a whole window. A second window keeps the app running.
  func testClosingTheWindowOfABusyFullscreenPageCrashesNothing() throws {
    try server.write(page: "busy.html", Self.busy)

    let (app, window) = try launch("/busy.html")

    app.typeKey("n", modifierFlags: .command)

    let second = app.windows["main-window-2"]

    XCTAssertTrue(second.appears(timeout: 15), "no second window")

    app.typeKey("`", modifierFlags: .command)

    try fillTheScreenWithABusyPage(app, window: window)

    XCTAssertEqual(fullscreenDo("close-window"), "done")

    checkNothingIsLeft(app, "window", processEnds: true)
  }

  /// Catches a content process that stops in fullscreen and takes the app with it, or leaves the
  /// screen taken or the pane without its page. WebKit ends the fullscreen itself then, and the tab
  /// lets go of the web view in the same turn. The page loads again and enters once more.
  func testAContentProcessThatStopsInFullscreenGivesTheScreenBackAndCrashesNothing() throws {
    try server.write(page: "fullscreen.html", Self.plain)

    let (app, window) = try launch("/fullscreen.html")
    let button = web(in: window).buttons["Enter fullscreen"]

    XCTAssertTrue(button.appears(timeout: 15))
    XCTAssertTrue(waitUntilHittable(button, timeout: 10))

    button.click()

    XCTAssertTrue(waitForEntry(), "the page is not fullscreen. \(describe())")

    let killed = fullscreenDo("kill") ?? "nothing"

    XCTAssertTrue(killed.hasPrefix("killed "), killed)

    checkNothingIsLeft(app, "lost process", processEnds: true)

    app.typeKey("r", modifierFlags: .command)

    XCTAssertTrue(
      server.waitForRequest("GET /fullscreen.html", count: 2), "the page did not reload")

    _ = try enterAndLeave(in: app, window: window, tag: "after a lost process")
  }

  /// Catches a run's end that crashes the app over a fullscreen page the run ran a script in. The
  /// tab is built again with a new web view, and the page is back in its pane.
  func testARunThatEndsOverAScriptedFullscreenPageCrashesNothing() throws {
    let controller = try startController(pages: pagesForControl) { _ in
      """
      (def a (open-tab "/fullscreen.html"))
      (def reader (browser/events browser a))
      (browser/watch-console a)
      (os/sleep 3)
      (browser/await-result reader (browser/run-script a "return 1" :world :page) 20000)
      (browser/click a 100 100)
      (unless (wait-text reader "change=in" 60) (os/exit 4))
      (os/sleep 2)
      (say "ending")
      """
    }

    XCTAssertTrue(waitSaid("ending", in: controller), "no entry. \(ran(controller))")

    checkNothingIsLeft(controller.app, "run end")
    XCTAssertNotNil(
      pollValue(timeout: 15) { paneView() }, "the page is not back in its pane. \(describe())")
  }

  /// Catches a fullscreen page paused in a program's debugger that keeps the screen with nothing to
  /// say how to leave. The page cannot answer Esc while it is paused, so the panel asks.
  func testAFullscreenPagePausedInAProgramsDebuggerShowsThePanel() throws {
    var pages = pagesForControl

    pages["ticking.html"] = Self.ticking

    let controller = try startController(pages: pages) { _ in
      """
      (def a (open-tab "/ticking.html"))
      (def reader (browser/events browser a))
      (browser/watch-console a)
      (os/sleep 3)
      (browser/click a 100 100)
      (unless (wait-text reader "change=in" 60) (os/exit 4))
      (os/sleep 2)
      (browser/watch-debugger a)
      (os/sleep 2)
      (browser/pause a)
      (os/sleep 3)
      (say "paused")
      (os/sleep 80)
      """
    }

    XCTAssertTrue(waitSaid("paused", in: controller), "no pause. \(ran(controller))")
    XCTAssertEqual(fullscreenDo("key escape"), "done")
    XCTAssertTrue(
      pollUntil(timeout: 40) { holds("panel: true") },
      "the paused fullscreen page showed no panel. \(describe())")
  }
}
