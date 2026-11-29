import XCTest

/// The tab marker slot in the launched app: the authority marker on a tab a controller can act on,
/// the pane-level marker beside the control badge, and the tab bar that scrolls when its tabs do
/// not fit. Package tests prove which tabs are marked and where each view lies. These prove what
/// only the real window server shows: the elements a user and VoiceOver reach, the click and wheel
/// paths, and a capture of each look.
///
/// A controller must stay connected for its marker to show, so each script holds its connection
/// open, in the foreground of a terminal pane's shell. The app's end ends it. Nothing publishes
/// the run-end marker yet, so its captures use the marked fixture, which only a debug build with
/// `UNITERM_TEST_APPLETS` knows.
@MainActor
final class MarkerUITests: UnitermUITestCase {
  private func element(_ identifier: String, in container: XCUIElement) -> XCUIElement {
    container.descendants(matching: .any)[identifier]
  }

  /// Answers every request with a page titled by its path, and appends each path to a log.
  private static let server = #"""
    use strict;
    use warnings;
    use IO::Socket::INET;

    $SIG{PIPE} = 'IGNORE';

    my ($portfile, $log) = @ARGV;
    my $listener = IO::Socket::INET->new(
      Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1
    ) or die "no listener: $!";

    open my $out, '>', "$portfile.tmp" or die;
    print $out $listener->sockport;
    close $out;
    rename "$portfile.tmp", $portfile;

    while (my $client = $listener->accept) {
      my $line = <$client>;
      while (my $header = <$client>) { last if $header =~ /^\r?\n$/; }
      if (defined $line && $line =~ m{^\S+\s+(\S+)}) {
        my $path = $1;
        open my $fh, '>>', $log or die;
        print $fh "$path\n";
        close $fh;
        my $title = ucfirst(substr($path, 1));
        my $body = "<title>$title</title><body>$title</body>";
        print $client "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\n"
          . "Content-Length: " . length($body) . "\r\nConnection: close\r\n\r\n$body";
      }
      close $client;
    }
    """#

  /// Starts a controller script in the focused terminal and leaves it connected. The script runs
  /// in the foreground of the pane's shell, so it descends from the pane's session root and the
  /// host binds it to the pane. A shell that exits, or a script put in the background of one that
  /// exits, hands the script to launchd, and the host then refuses it as outside every pane. The
  /// terminal stays busy while the script holds its connection, so a test drives the app by the
  /// window afterwards. `before` runs in the shell first, and may write the script.
  private func startController(
    janet: String, named name: String, before: String = "", in app: XCUIApplication
  ) throws {
    let command = try bundledCommand()
    let script = scratch + "-\(name).janet"
    let shell = scratch + "-\(name).sh"
    let requests = scratch + "-\(name).requests"

    try write(janet, to: script)
    try write(
      """
      \(before.replacingOccurrences(of: "__REQUESTS__", with: requests))
      printf '\\033[H\\033[2J\\033[3J'
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > /dev/null
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, requests] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")
  }

  /// The pane the controller opened beside the terminal, found on screen.
  private func openedPane(in window: XCUIElement) throws -> String {
    let panes = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND identifier != 'pane-1'"))

    XCTAssertTrue(panes.firstMatch.waitForExistence(timeout: 40), "the controller opened no pane")

    return String(try XCTUnwrap(panes.firstMatch.identifier).dropFirst("pane-".count))
  }

  /// Catches a marker on the wrong tab, a marker the user cannot reach, and a user tab that picks
  /// one up. A controller seeds a browser pane and opens a second tab, so both tabs carry the
  /// authority marker as an image with its meaning as the label. The user then opens a third tab
  /// with the new-tab button. That one has no marker. The capture shows the marked and unmarked
  /// tabs side by side.
  func testABrowserTabTheControllerOpenedIsMarkedAndTheUsersTabIsNot() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let server = scratch + "-markers.server.pl"
    let portFile = scratch + "-markers.port"
    let template = scratch + "-markers.template"

    try write(Self.server, to: server)
    try write(
      """
      (declare-permissions {:name "Synthetic Marker Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled
                       :url "http://127.0.0.1:__PORT__/seeded"}]}))

      (def [_ placed] (layout :panes))
      (def browser (placed :pane-id))
      (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:__PORT__/second"})

      (print browser)
      (flush)
      (os/sleep 180)
      """, to: template)

    addTeardownBlock {
      for path in [server, portFile, template] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    try startController(
      janet: "",
      named: "markers",
      before: """
        /usr/bin/perl "\(server)" "\(portFile)" "__REQUESTS__" &
        waited=0
        while [ ! -s "\(portFile)" ] && [ $waited -lt 100 ]; do
          waited=$((waited + 1))
          sleep 0.1
        done
        sed "s/__PORT__/$(cat "\(portFile)")/g" "\(template)" > "\(scratch)-markers.janet"
        """, in: app)

    let pane = try openedPane(in: window)
    let group = window.groups["pane-\(pane)"]

    XCTAssertTrue(group.waitForExistence(timeout: 15), "the browser pane never opened")

    let first = element("tab-0-marker-authority", in: group)
    let second = element("tab-1-marker-authority", in: group)

    XCTAssertTrue(first.appears(timeout: 20), "the seeded tab shows no authority marker")
    XCTAssertTrue(second.appears(timeout: 20), "the tab the controller opened shows no marker")
    XCTAssertEqual(first.label, "Controller can act on this tab")
    XCTAssertEqual(element("tab-1", in: group).value as? String, "selected")

    element("new-tab", in: group).click()

    XCTAssertTrue(element("tab-2", in: group).appears(timeout: 10), "the user's tab never opened")
    XCTAssertFalse(
      element("tab-2-marker-authority", in: group).exists, "a tab the user opened was marked")
    XCTAssertTrue(first.exists, "opening a tab cleared the controller's marker")

    keepElementScreenshot(group, named: "Browser pane with two marked tabs and one unmarked tab")
  }

  /// Catches a one-tab pane that shows its marker nowhere, or one that covers the badge. A
  /// controller opens a text viewer. The viewer has no tab bar, so its marker sits just leading of
  /// the pane's control badge, at the same height, and the capture shows the two together.
  func testASingleTabViewerShowsItsMarkerBesideTheBadge() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    try startController(
      janet: """
        (declare-permissions {:name "Synthetic Marker Controller"}
          {:kind :pane-control})

        (import uniterm)

        (def me (get (uniterm/list-windows) 0))
        (def layout
          (uniterm/request-layout
            (me :pane-id)
            {:split :row
             :children [{:pane-id (me :pane-id)}
                        {:open :text-viewer :control :remote-controlled :weight 2}]}))

        (def [_ viewer] (layout :panes))

        (print (viewer :pane-id))
        (flush)
        (os/sleep 180)
        """, named: "viewer-marker", in: app)

    let pane = try openedPane(in: window)
    let group = window.groups["pane-\(pane)"]

    XCTAssertTrue(group.waitForExistence(timeout: 15), "the viewer pane never opened")
    XCTAssertFalse(element("tab-0", in: group).exists, "a single tab showed a tab bar")

    let marker = element("pane-marker-authority-\(pane)", in: group)
    let badge = window.buttons["pane-control-\(pane)"]

    XCTAssertTrue(marker.appears(timeout: 20), "the viewer's one tab shows no marker")
    XCTAssertTrue(badge.appears(timeout: 10), "the viewer has no control badge")
    XCTAssertEqual(marker.label, "Controller can act on this tab")
    XCTAssertLessThanOrEqual(marker.frame.maxX, badge.frame.minX)
    XCTAssertEqual(marker.frame.midY, badge.frame.midY, accuracy: 2)

    keepElementScreenshot(group, named: "Text viewer with its marker beside the control badge")
  }

  /// Catches a chip on the wrong tab, on both tabs, or one the user cannot reach. The user opens a
  /// second terminal tab and starts a controller in it, with the pane remote-controlled. Only the
  /// second tab shows the chip, as an image whose label and value name the controller. The first
  /// tab shows none, and the pane shows no marker beside its badge while the bar shows. The capture
  /// shows the two tabs side by side.
  func testAControllerStartedInTheSecondTerminalTabMarksThatTabOnly() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    app.typeKey("t", modifierFlags: .command)

    let terminal = window.textViews["terminal"]

    XCTAssertTrue(element("tab-1", in: window).appears(timeout: 15), "the second tab never opened")
    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("% ") }, "the new tab never showed a prompt")

    try startController(
      janet: """
        (declare-permissions {:name "Synthetic Chip Controller"}
          {:kind :pane-control})

        (import uniterm)

        (def me (get (uniterm/list-windows) 0))

        (print (me :pane-id))
        (flush)
        (os/sleep 180)
        """, named: "chip", in: app)

    let pane = "1"
    let group = window.groups["pane-\(pane)"]
    let chip = element("tab-1-marker-chip", in: group)

    XCTAssertTrue(
      chip.appears(timeout: 40), "the controller's tab shows no chip")
    XCTAssertEqual(chip.label, "Controller acts for this tab")
    XCTAssertTrue(
      (chip.value as? String ?? "").contains("PID"), "the chip names no controller")
    XCTAssertFalse(element("tab-0-marker-chip", in: group).exists, "the other tab showed a chip")
    XCTAssertFalse(
      element("pane-marker-chip-\(pane)", in: group).exists,
      "a pane with a bar drew a pane-level chip")

    keepElementScreenshot(group, named: "Two-tab terminal with the chip on the second tab")
  }

  /// Catches tabs that lie out of reach, a wheel or a key that leaves the selected tab hidden, and
  /// a bar that gives no sign of more tabs. A browser pane restored with 14 tabs cannot show them
  /// all. The last tab is out of reach at first. A sideways swipe and a wheel with Shift each move
  /// the tabs, and selecting the last tab by key brings it fully into view, clear of the new-tab
  /// button. A swipe that moves the selected last tab out of view, then its own key again, brings it
  /// back. The captures show the edge cue at each end.
  func testAnOverflowedTabBarScrollsByTrackpadAndShiftAndKeepsTheSelectedTabInView() throws {
    let titles = (0..<14).map { #"{"url":"about:blank","title":"Tab \#($0)"}"# }
      .joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"browser","version":1,
      "payload":{"tabs":[\(titles)],"selected":0}}}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)

    func tab(_ index: Int) -> XCUIElement { element("tab-\(index)", in: window) }

    let newTab = element("new-tab", in: window)

    XCTAssertTrue(tab(0).appears(timeout: 15), "the first tab never showed")
    XCTAssertFalse(
      tab(13).exists && tab(13).isHittable, "the last tab was within reach with no scrolling")

    keepElementScreenshot(
      window, named: "Overflowed tab bar at its start, with the fade on the right")

    let start = tab(0).frame.minX

    func moved(by deltaX: CGFloat) -> Bool {
      sendWheel(deltaX: deltaX, deltaY: 0, at: tab(0), in: window)

      return pollUntil(timeout: 3) { abs(tab(0).frame.minX - start) > 40 }
    }

    XCTAssertTrue(
      moved(by: -400) || moved(by: 400), "a sideways swipe over the tabs moved nothing")

    keepElementScreenshot(window, named: "Overflowed tab bar scrolled by a sideways swipe")

    app.typeKey("2", modifierFlags: .command)

    XCTAssertTrue(waitFor(tab(1), timeout: 10) { $0 == "selected" })
    XCTAssertTrue(waitUntilHittable(tab(1)), "the selected second tab stayed out of view")

    app.typeKey("1", modifierFlags: .command)

    XCTAssertTrue(waitFor(tab(0), timeout: 10) { $0 == "selected" })
    XCTAssertTrue(
      pollUntil(timeout: 5) { abs(tab(0).frame.minX - start) < 2 },
      "selecting the first tab did not bring it back into view")

    let before = tab(0).frame.minX

    XCUIElement.perform(withKeyModifiers: .shift) {
      sendWheel(deltaY: -300, at: tab(0), in: window)
    }

    XCTAssertTrue(
      pollUntil(timeout: 3) { abs(tab(0).frame.minX - before) > 40 },
      "a wheel with Shift held moved nothing")

    app.typeKey("9", modifierFlags: .command)

    XCTAssertTrue(waitFor(tab(13), timeout: 10) { $0 == "selected" })
    XCTAssertTrue(waitUntilHittable(tab(13)), "the selected last tab stayed out of view")
    XCTAssertLessThanOrEqual(
      tab(13).frame.maxX, newTab.frame.minX + 1, "the selected tab runs under the new-tab button")
    XCTAssertGreaterThanOrEqual(tab(13).frame.minX, window.frame.minX)

    func scrolledAway(by deltaX: CGFloat) -> Bool {
      sendWheel(deltaX: deltaX, deltaY: 0, at: tab(13), in: window)

      return pollUntil(timeout: 3) { !tab(13).isHittable }
    }

    XCTAssertTrue(
      scrolledAway(by: 600) || scrolledAway(by: -600),
      "a sideways swipe did not move the selected last tab out of view")

    app.typeKey("9", modifierFlags: .command)

    XCTAssertTrue(
      waitUntilHittable(tab(13)), "selecting the already selected tab left it out of view")
    XCTAssertLessThanOrEqual(
      tab(13).frame.maxX, newTab.frame.minX + 1, "the reselected tab runs under the new-tab button")

    keepElementScreenshot(
      window, named: "Overflowed tab bar with the last tab selected, fade on the left")
  }

  /// Plants a window whose one pane is the marked fixture, with `tabs` tabs, and opens it.
  private func openMarkedFixture(tabs: Int) throws -> (app: XCUIApplication, pane: XCUIElement) {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"fixture-marked","version":1,
      "payload":{"tabs":\(tabs)}}}}]}
      """)

    let app = launchApp(environment: ["UNITERM_TEST_APPLETS": "1"])
    let pane = mainWindow(in: app).groups["pane-1"]

    XCTAssertTrue(pane.waitForExistence(timeout: 15), "the marked fixture never opened")

    return (app, pane)
  }

  /// Catches a run-end marker that shows nowhere, or one that draws without its slash. The marked
  /// fixture publishes one tab that carries the kind, so with no control badge showing the marker
  /// takes the badge's corner. The capture shows the slashed gears there.
  func testARunEndMarkerTakesTheBadgesCornerWhenNoBadgeShows() throws {
    let (app, pane) = try openMarkedFixture(tabs: 1)
    let marker = element("pane-marker-runEnded-1", in: pane)

    XCTAssertTrue(marker.appears(timeout: 10), "the run-end marker never showed")
    XCTAssertEqual(marker.label, "Finished run may still run in this tab")
    XCTAssertFalse(
      mainWindow(in: app).buttons["pane-control-1"].exists, "a badge showed beside the marker")
    XCTAssertGreaterThan(marker.frame.midX, pane.frame.midX, "the marker is not in the corner")
    XCTAssertLessThan(marker.frame.midY, pane.frame.minY + 40)

    keepElementScreenshot(pane, named: "Run-end marker in the badge's corner, slashed gears")
  }

  /// Catches a run-end marker that a tab bar does not draw. The marked fixture holds two tabs, and
  /// the second carries the kind. Its marker is an image beside the title, and the tab stays
  /// unselected. The capture shows the slashed gears in the bar.
  func testARunEndMarkerShowsInATabBar() throws {
    let (_, pane) = try openMarkedFixture(tabs: 2)
    let marker = element("tab-1-marker-runEnded", in: pane)

    XCTAssertTrue(marker.appears(timeout: 10), "the run-end marker never showed in the bar")
    XCTAssertEqual(marker.label, "Finished run may still run in this tab")
    XCTAssertFalse(element("tab-0-marker-runEnded", in: pane).exists)
    XCTAssertEqual(element("tab-1", in: pane).value as? String, "unselected")

    keepElementScreenshot(pane, named: "Run-end marker in a tab bar, slashed gears")
  }

  /// Catches a tab menu that a marked tab lacks, or one that offers Rebuild Tab with no heading. A
  /// right-click on the marked tab in the bar opens the menu with the marker's meaning as a heading
  /// and Rebuild Tab under it. Choosing it runs the action, which the fixture shows by dropping the
  /// marker.
  func testARightClickOnAMarkedTabOffersRebuildTabUnderTheMarkersMeaning() throws {
    let (app, pane) = try openMarkedFixture(tabs: 2)
    let marker = element("tab-1-marker-runEnded", in: pane)

    XCTAssertTrue(marker.appears(timeout: 10))

    element("tab-1", in: pane).rightClick()

    let rebuild = app.menuItems["Rebuild Tab"]

    XCTAssertTrue(rebuild.appears(timeout: 5), "the marked tab's menu never opened")
    XCTAssertTrue(
      app.menuItems["A finished run's code may still run in this tab"].exists,
      "the section has no heading")
    XCTAssertTrue(app.menuItems["Close Other Tabs"].isEnabled)

    keepElementScreenshot(pane, named: "A marked tab's menu with the marker's heading")

    rebuild.click()

    XCTAssertTrue(marker.disappears(timeout: 10), "Rebuild Tab left the marker")
  }

  /// Catches a left-click on a marker that opens a menu. It opens none, and the menu a right-click
  /// opens on the marker belongs to the tab.
  func testALeftClickOnAMarkerOpensNothingAndARightClickOpensTheTabsMenu() throws {
    let (app, pane) = try openMarkedFixture(tabs: 2)
    let marker = element("tab-1-marker-runEnded", in: pane)

    XCTAssertTrue(marker.appears(timeout: 10))

    marker.click()

    XCTAssertFalse(app.menuItems["Rebuild Tab"].waitForExistence(timeout: 1), "a click opened it")

    marker.rightClick()

    XCTAssertTrue(app.menuItems["Rebuild Tab"].appears(timeout: 5))

    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches a one-tab pane with no way to its tab's menu. A right-click on the pane-level marker
  /// opens the menu, with Close Other Tabs and Close Tabs to the Right disabled, and a left-click
  /// on it opens nothing.
  func testARightClickOnAPaneLevelMarkerOpensTheOneTabsMenu() throws {
    let (app, pane) = try openMarkedFixture(tabs: 1)
    let marker = element("pane-marker-runEnded-1", in: pane)

    XCTAssertTrue(marker.appears(timeout: 10))

    marker.click()

    XCTAssertFalse(app.menuItems["Rebuild Tab"].waitForExistence(timeout: 1), "a click opened it")

    marker.rightClick()

    XCTAssertTrue(app.menuItems["Rebuild Tab"].appears(timeout: 5))
    XCTAssertTrue(app.menuItems["Close Tab"].isEnabled)
    XCTAssertFalse(app.menuItems["Close Other Tabs"].isEnabled)
    XCTAssertFalse(app.menuItems["Close Tabs to the Right"].isEnabled)

    app.typeKey(.escape, modifierFlags: [])
  }

  /// Catches a go-to that cannot be reached from either end of a controller's relationship. A
  /// controller runs in the first terminal and seeds a browser pane with two tabs. The user selects
  /// the first browser tab, then right-clicks the chip on the terminal's pane. Its submenu lists
  /// the browser's tabs, and choosing the second selects it and focuses the browser. The user then
  /// right-clicks the first browser tab and chooses the go-to to the controller's tab, which
  /// focuses the terminal again. A live controller must stay connected, as in the other tests here.
  func testGoToRunsFromTheControllersTabToItsBrowserTabsAndBack() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let server = scratch + "-goto.server.pl"
    let portFile = scratch + "-goto.port"
    let template = scratch + "-goto.template"

    try write(Self.server, to: server)
    try write(
      """
      (declare-permissions {:name "Synthetic Goto Controller"}
        {:kind :pane-control}
        {:kind :browser-navigation}
        {:kind :browser-read})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled
                       :url "http://127.0.0.1:__PORT__/seeded"}]}))

      (def [_ placed] (layout :panes))
      (def browser (placed :pane-id))
      (uniterm/send-command browser :browser 0 :open {:url "http://127.0.0.1:__PORT__/second"})

      (print browser)
      (flush)
      (os/sleep 180)
      """, to: template)

    addTeardownBlock {
      for path in [server, portFile, template] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    try startController(
      janet: "",
      named: "goto",
      before: """
        /usr/bin/perl "\(server)" "\(portFile)" "__REQUESTS__" &
        waited=0
        while [ ! -s "\(portFile)" ] && [ $waited -lt 100 ]; do
          waited=$((waited + 1))
          sleep 0.1
        done
        sed "s/__PORT__/$(cat "\(portFile)")/g" "\(template)" > "\(scratch)-goto.janet"
        """, in: app)

    let pane = try openedPane(in: window)
    let browser = window.groups["pane-\(pane)"]
    let terminal = window.groups["pane-1"]

    XCTAssertTrue(
      element("tab-1-marker-authority", in: browser).appears(timeout: 40),
      "the controller's browser tabs were never marked")

    element("tab-0", in: browser).click()

    XCTAssertEqual(element("tab-0", in: browser).value as? String, "selected")

    let chip = element("pane-marker-chip-1", in: terminal)

    XCTAssertTrue(chip.appears(timeout: 20), "the controller's terminal shows no chip")

    chip.rightClick()

    let controlled = app.menuItems.matching(
      NSPredicate(format: "title BEGINSWITH 'Go to Tabs Synthetic Goto Controller'")
    ).firstMatch

    XCTAssertTrue(controlled.appears(timeout: 5), "the chip's menu has no go-to for its tabs")

    controlled.hover()

    let second = app.menuItems["Second"]

    XCTAssertTrue(second.appears(timeout: 5), "the submenu does not list the browser's tabs")

    second.click()

    XCTAssertEqual(element("tab-1", in: browser).value as? String, "selected")
    XCTAssertEqual(browser.value as? String, "focused", "the go-to left the browser unfocused")

    element("tab-0", in: browser).rightClick()

    let controlling = app.menuItems.matching(
      NSPredicate(format: "title BEGINSWITH 'Go to Synthetic Goto Controller'")
    ).firstMatch

    XCTAssertTrue(controlling.appears(timeout: 5), "the browser tab's menu has no go-to")

    controlling.click()

    XCTAssertEqual(terminal.value as? String, "focused", "the go-to did not reach the terminal")
  }
}
