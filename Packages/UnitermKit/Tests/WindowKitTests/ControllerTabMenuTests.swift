import AppKit
import AppletKit
import PaneModel
import ProcessInspection
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// Stands in for the scripting host's view of who acts where. A test names each live connection,
/// the pane it acts for, and the session root it runs in, so the window's menus and palette are
/// proven without a socket. Revoking a connection removes it, as the host does.
@MainActor
private final class MenuAuthority: ControllerAuthority {
  struct Place: Hashable {
    let window: UInt64
    let pane: NodeID
  }

  var acting: [Place: Set<UInt64>] = [:]
  var roots: [UInt64: ProcessIdentity] = [:]
  private(set) var revoked: Set<UInt64> = []

  /// The connections that stand for a REPL helper uniterm started, with what their process does.
  /// Every other connection reads as a program a shell started and nothing stopped.
  var spawned: [UInt64: SuspensionState] = [:]
  private(set) var suspendCalls: [UInt64] = []
  private(set) var resumeCalls: [UInt64] = []

  func controllerProcessState(_ id: UInt64) -> ControllerProcessState {
    spawned[id].map { .spawned($0) } ?? .other(stopped: false)
  }

  func suspendController(_ id: UInt64) {
    suspendCalls.append(id)
    spawned[id]?.stopSent()
    spawned[id]?.observe(stopped: true)
  }

  func resumeController(_ id: UInt64) {
    resumeCalls.append(id)
    spawned[id]?.continueSent()
    spawned[id]?.observe(stopped: false)
  }

  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> {
    (acting[Place(window: window, pane: pane)] ?? []).subtracting(revoked)
  }

  func controllers(actingIn window: UInt64) -> Set<UInt64> {
    acting.filter { $0.key.window == window }.values.reduce(into: Set<UInt64>()) {
      $0.formUnion($1)
    }.subtracting(revoked)
  }

  func controllerSessionRoot(_ id: UInt64) -> ProcessIdentity? {
    revoked.contains(id) ? nil : roots[id]
  }

  func revokeControllers(_ ids: Set<UInt64>) { revoked.formUnion(ids) }

  func controllerName(_ id: UInt64) -> String? { "script \(id)" }

  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? { nil }
}

/// The controllers a tab's menu and the palette name, against real windows with fake applets and a
/// fake host authority. These prove which controllers each menu names, what a go-to reaches across
/// windows, and what a gone target or a revoked controller does. A pop-up menu runs its own loop,
/// so no test opens one, and the menus are read as built.
@MainActor
final class ControllerTabMenuTests: XCTestCase {
  private let identities = [
    UInt64(1): ProcessIdentity(pid: 90_001, started: 1),
    UInt64(2): ProcessIdentity(pid: 90_002, started: 1),
  ]

  @MainActor
  private struct Rig {
    let fixture: ScriptingFixture
    let authority: MenuAuthority
    let window: MainWindowController
    let reference: ScriptPaneReference

    /// The pane the controllers run in.
    let home: NodeID

    /// The pane connection 1 owns a group around.
    let member: NodeID

    var homeApplet: FakeApplet {
      window.paneArea.applet(for: home) as! FakeApplet  // swiftlint:disable:this force_cast
    }

    var memberApplet: FakeApplet {
      window.paneArea.applet(for: member) as! FakeApplet  // swiftlint:disable:this force_cast
    }
  }

  private func makeRig() async throws -> Rig {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let authority = MenuAuthority()
    fixture.windows.controllerAuthority = authority

    let (window, reference) = try fixture.openWindow()
    let home = window.focusedPane
    let member = try await fixture.openOwned(beside: reference)

    let rig = Rig(
      fixture: fixture, authority: authority, window: window, reference: reference, home: home,
      member: member)

    rig.homeApplet.title = "Home"
    rig.memberApplet.title = "Member"

    run(connection: 1, in: home, of: window, authority: authority)

    return rig
  }

  /// Makes a connection run in a pane's selected tab, and act for the pane.
  private func run(
    connection: UInt64, in pane: NodeID, of window: MainWindowController,
    authority: MenuAuthority
  ) {
    let applet = window.paneArea.applet(for: pane) as? FakeApplet
    let identity = identities[connection]!

    authority.roots[connection] = identity
    authority.acting[.init(window: window.scriptWindowID, pane: pane), default: []].insert(
      connection)

    if let applet {
      window.applet(
        applet, in: pane, sessionStarted: applet.publishedTabs.selected, pid: identity.pid,
        started: identity.started, generation: 1)
    }

    window.refreshControlMarks()
  }

  private func titles(_ menu: NSMenu) -> [String] {
    menu.items.filter { !$0.isSeparatorItem }.map(\.title)
  }

  private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
    try XCTUnwrap(menu.items.first { $0.title == title }, "no item \(title) in \(titles(menu))")
  }

  private func menu(
    _ window: MainWindowController, pane: NodeID, tab: Int = 0
  ) throws -> NSMenu {
    let applet = try XCTUnwrap(window.paneArea.applet(for: pane) as? FakeApplet)

    return try XCTUnwrap(window.tabMenu(for: pane, tab: applet.tabID(tab)))
  }

  private func notice(_ window: MainWindowController) -> String? {
    window.statusCenter.history.last?.text
  }

  /// Catches an authority section that names a controller the tab is not marked for, or one with
  /// no way to its controller. A tab a connection can act on names it under the marker's meaning,
  /// with a go-to to the tab it runs in and a revoke that states its reach. Choosing the go-to
  /// focuses that tab's pane.
  func testATabAControllerCanActOnOffersItsControllersTabAndRevoke() async throws {
    let rig = try await makeRig()
    let menu = try menu(rig.window, pane: rig.member)

    XCTAssertEqual(
      titles(menu),
      [
        AppletMarkerKind.authority.meaning, "Go to script 1\u{2019}s Tab", "Revoke script 1",
        "Close Tab", "Close Other Tabs", "Close Tabs to the Right",
      ])
    XCTAssertEqual(
      try item("Revoke script 1", in: menu).subtitle, "Its grant ends in every window.")
    XCTAssertEqual(
      try item("Go to script 1\u{2019}s Tab", in: menu).subtitle, "This Window \u{00B7} Fake")

    rig.window.paneArea.focus(rig.member)
    rig.window.runTabMenuAction(try item("Go to script 1\u{2019}s Tab", in: menu))

    XCTAssertEqual(rig.window.focusedPane, rig.home)
  }

  /// Catches a chip section that offers the tab it is opened on, or one that cannot reach the tabs
  /// the controller acts on. The controller's own tab lists the member and never itself, under the
  /// window's header, and choosing the member focuses it.
  func testTheTabAControllerRunsInListsTheTabsItCanActOnAndLeavesOutItsOwn() async throws {
    let rig = try await makeRig()
    let menu = try menu(rig.window, pane: rig.home)

    XCTAssertEqual(
      titles(menu),
      [
        AppletMarkerKind.authority.meaning, "Revoke script 1", AppletMarkerKind.chip.meaning,
        "Go to Tabs script 1 Controls", "Close Tab", "Close Other Tabs",
        "Close Tabs to the Right",
      ])

    let submenu = try XCTUnwrap(try item("Go to Tabs script 1 Controls", in: menu).submenu)

    XCTAssertEqual(titles(submenu), ["This Window", "Member"])
    XCTAssertTrue(submenu.items[0].isSectionHeader)
    XCTAssertEqual(submenu.items[1].subtitle, "Fake")

    rig.window.paneArea.focus(rig.home)
    rig.window.runTabMenuAction(submenu.items[1])

    XCTAssertEqual(rig.window.focusedPane, rig.member)
  }

  // MARK: Suspend beside Revoke

  /// Catches a Suspend item that sits apart from the controller's Revoke, is missing from a menu,
  /// or is offered for a program uniterm did not start. A REPL helper uniterm started gets Suspend
  /// right after its own Revoke in the tab menu and in the badge's menu, and a row after its
  /// revoke row in the palette. Once it is stopped, each says Resume, and a program a shell
  /// started gets neither.
  func testASpawnedControllersSuspendItemSitsBesideItsRevokeInEveryMenu() async throws {
    let rig = try await makeRig()

    XCTAssertEqual(
      titles(try menu(rig.window, pane: rig.member)).filter { $0.contains("script 1") },
      ["Go to script 1\u{2019}s Tab", "Revoke script 1"], "a shell's program got a Suspend item")

    rig.authority.spawned[1] = SuspensionState()
    rig.window.refreshControlMarks()

    XCTAssertEqual(
      titles(try menu(rig.window, pane: rig.member)),
      [
        AppletMarkerKind.authority.meaning, "Go to script 1\u{2019}s Tab", "Revoke script 1",
        "Suspend script 1", "Close Tab", "Close Other Tabs", "Close Tabs to the Right",
      ])
    XCTAssertEqual(
      titles(try menu(rig.window, pane: rig.home)),
      [
        AppletMarkerKind.authority.meaning, "Revoke script 1", "Suspend script 1",
        AppletMarkerKind.chip.meaning, "Go to Tabs script 1 Controls", "Close Tab",
        "Close Other Tabs", "Close Tabs to the Right",
      ])

    let view = try XCTUnwrap(rig.window.paneArea.paneView(for: rig.member))

    view.controlMark = rig.window.controlMark(for: rig.member)

    let badge = titles(view.controlMenu()).filter {
      $0 == "Revoke All Controllers" || $0.hasSuffix("script 1") && !$0.hasPrefix("Owner:")
    }

    XCTAssertEqual(badge, ["Revoke All Controllers", "Revoke script 1", "Suspend script 1"])

    rig.window.paneArea.focus(rig.member)
    rig.window.showCommandPalette()

    let entries = rig.window.contentController.commandPalette.entries.map(\.title)

    rig.window.hideCommandPalette(restoringFocus: false)

    let at = try XCTUnwrap(entries.firstIndex(of: "Revoke script 1"))

    XCTAssertEqual(entries[at + 1], "Suspend script 1")

    rig.window.runTabMenuAction(
      try item("Suspend script 1", in: try menu(rig.window, pane: rig.member)))

    XCTAssertEqual(rig.authority.suspendCalls, [1])
    XCTAssertEqual(
      titles(try menu(rig.window, pane: rig.member)).filter { $0.hasSuffix("script 1") },
      ["Revoke script 1", "Resume script 1"])

    view.controlMark = rig.window.controlMark(for: rig.member)

    XCTAssertEqual(
      titles(view.controlMenu()).filter { $0.hasSuffix("script 1") && !$0.hasPrefix("Owner:") },
      ["Revoke script 1", "Resume script 1"])

    rig.window.runTabMenuAction(
      try item("Resume script 1", in: try menu(rig.window, pane: rig.member)))

    XCTAssertEqual(rig.authority.resumeCalls, [1])
  }

  /// Catches a marker that changes when a controller stops. The grant stands while the process is
  /// stopped, so the authority marker on the member's tab, the chip on the controller's own tab, and
  /// the pane's marker strip read the same stopped as running, and the same again once it runs.
  func testAStoppedControllersMarkersDoNotChange() async throws {
    let rig = try await makeRig()

    rig.authority.spawned[1] = SuspensionState()
    rig.window.refreshControlMarks()

    func markers() -> (Set<AppletCaller>, [AppletMarkerKind], [AppletMarkerKind]) {
      (
        rig.memberApplet.authority.owners,
        rig.window.paneArea.paneView(for: rig.member)?.paneMarkers.map(\.kind) ?? [],
        rig.window.paneArea.paneView(for: rig.home)?.paneMarkers.map(\.kind) ?? []
      )
    }

    let running = markers()
    let runningTabs = rig.memberApplet.publishedTabs.first.markers[.authority]?.owners
    let runningChip = rig.homeApplet.publishedTabs.first.markers[.chip]?.owners

    XCTAssertFalse(running.0.isEmpty, "the fixture never marked the member")
    XCTAssertNotNil(runningChip)

    rig.authority.suspendController(1)
    rig.window.refreshControlMarks()

    XCTAssertTrue(rig.authority.spawned[1]?.isSuspended == true)

    let stopped = markers()

    XCTAssertEqual(stopped.0, running.0)
    XCTAssertEqual(stopped.1, running.1)
    XCTAssertEqual(stopped.2, running.2)
    XCTAssertEqual(rig.memberApplet.publishedTabs.first.markers[.authority]?.owners, runningTabs)
    XCTAssertEqual(rig.homeApplet.publishedTabs.first.markers[.chip]?.owners, runningChip)

    rig.authority.resumeController(1)
    rig.window.refreshControlMarks()

    XCTAssertEqual(markers().0, running.0)
  }

  /// Catches a stale Suspend that acts on a controller that changed since the menu was built. An item
  /// built while the helper ran, chosen after it was stopped, signals nothing and says so.
  func testAStaleSuspendItemSignalsNothing() async throws {
    let rig = try await makeRig()

    rig.authority.spawned[1] = SuspensionState()
    rig.window.refreshControlMarks()

    let stale = try item("Suspend script 1", in: try menu(rig.window, pane: rig.member))

    rig.authority.suspendController(1)
    rig.window.runTabMenuAction(stale)

    XCTAssertEqual(rig.authority.suspendCalls, [1], "the stale item signalled again")
    XCTAssertTrue(
      notice(rig.window)?.contains("Nothing was changed") == true,
      "\(String(describing: notice(rig.window)))")
  }

  /// Catches a tab with no marker that names a controller, and a menu that names one the user
  /// revoked. The home pane's tab has a chip only while the connection acts for it. Once the
  /// connection is revoked, neither tab's menu names it, on the same turn.
  func testARevokedControllerIsNamedByNoMenu() async throws {
    let rig = try await makeRig()

    rig.window.runTabMenuAction(
      try item("Revoke script 1", in: try menu(rig.window, pane: rig.member)))

    XCTAssertEqual(rig.authority.revoked, [1])
    XCTAssertEqual(
      titles(try menu(rig.window, pane: rig.member)),
      ["Close Tab", "Close Other Tabs", "Close Tabs to the Right"])
    XCTAssertEqual(
      titles(try menu(rig.window, pane: rig.home)),
      ["Close Tab", "Close Other Tabs", "Close Tabs to the Right"])
  }

  /// Catches a chip item that disagrees with the chip's own tooltip. Both come from one host
  /// computation, so the controllers the chip names are the ones the menu offers, in the same
  /// order, on the turn a second controller binds.
  func testTheChipItemsMatchTheControllersTheChipNames() async throws {
    let rig = try await makeRig()

    run(connection: 2, in: rig.home, of: rig.window, authority: rig.authority)

    let chip = try XCTUnwrap(rig.homeApplet.publishedTabs.first.markers[.chip])
    let menu = try menu(rig.window, pane: rig.home)

    XCTAssertEqual(chip.controllers, ["script 1", "script 2"])
    XCTAssertEqual(
      titles(menu).filter { $0.hasPrefix("Revoke ") },
      chip.controllers.map { "Revoke \($0)" })
  }

  /// Catches a tab that names every owner of its pane. A pane with two granted owners, each tab
  /// belonging to one, names only the owner of that tab. Each owner's controlled tabs list only
  /// its own tab, and a tab with no owner names none.
  func testEachTabOfAPaneWithTwoGrantedOwnersNamesOnlyItsOwner() async throws {
    let rig = try await makeRig()
    let applet = rig.memberApplet

    applet.tabCount = 3

    applet.tabOwners = [
      applet.tabID(0): AppletCaller(grant: GroupOwner(connection: 1).description),
      applet.tabID(1): AppletCaller(grant: GroupOwner(connection: 2).description),
    ]

    run(connection: 2, in: rig.home, of: rig.window, authority: rig.authority)
    rig.authority.acting[.init(window: rig.window.scriptWindowID, pane: rig.member)] = [2]
    rig.window.refreshControlMarks()

    let first = try menu(rig.window, pane: rig.member, tab: 0)
    let second = try menu(rig.window, pane: rig.member, tab: 1)
    let user = try menu(rig.window, pane: rig.member, tab: 2)

    XCTAssertTrue(titles(first).contains("Revoke script 1"))
    XCTAssertFalse(titles(first).contains("Revoke script 2"))
    XCTAssertTrue(titles(second).contains("Revoke script 2"))
    XCTAssertFalse(titles(second).contains("Revoke script 1"))
    XCTAssertFalse(titles(user).contains { $0.hasPrefix("Revoke ") })

    let home = try menu(rig.window, pane: rig.home)
    let one = try XCTUnwrap(try item("Go to Tabs script 1 Controls", in: home).submenu)
    let two = try XCTUnwrap(try item("Go to Tabs script 2 Controls", in: home).submenu)

    XCTAssertEqual(one.items.filter { !$0.isSectionHeader }.count, 1)
    XCTAssertEqual(two.items.filter { !$0.isSectionHeader }.count, 1)

    rig.window.runTabMenuAction(two.items[1])

    XCTAssertEqual(applet.publishedTabs.selected, applet.tabID(1))
    XCTAssertEqual(rig.window.focusedPane, rig.member)
  }

  /// Catches a go-to across windows that picks the wrong window, mixes the windows' headers, or
  /// goes nowhere. A connection owns a pane in each of two windows. The controller's tab lists both
  /// under "This Window" and "Window 2", and choosing the other window's tab focuses its pane.
  func testGoToControlledTabsReachesAnotherWindow() async throws {
    let rig = try await makeRig()
    let (other, otherReference) = try rig.fixture.openWindow()
    let caller = ScriptCaller(
      connection: 1, window: other.scriptWindowID, pane: other.focusedPane)

    other.enableRemoteControl(other.focusedPane)

    let remote = try await rig.fixture.openOwned(beside: otherReference, as: caller)

    (other.paneArea.applet(for: remote) as? FakeApplet)?.title = "Remote"

    let menu = try menu(rig.window, pane: rig.home)
    let submenu = try XCTUnwrap(try item("Go to Tabs script 1 Controls", in: menu).submenu)

    XCTAssertEqual(titles(submenu), ["This Window", "Member", "Window 2", "Remote"])

    rig.window.runTabMenuAction(submenu.items[3])

    XCTAssertEqual(other.focusedPane, remote)
  }

  /// Catches a go-to whose target closed that still raises its window, or says nothing. The remote
  /// tab closes while the menu is open. Choosing it changes no focus and posts a notice in the
  /// menu's window.
  func testAGoToWhoseTargetClosedChangesNothingAndPostsANotice() async throws {
    let rig = try await makeRig()
    let (other, otherReference) = try rig.fixture.openWindow()
    let before = other.focusedPane
    let caller = ScriptCaller(connection: 1, window: other.scriptWindowID, pane: before)

    other.enableRemoteControl(before)

    let remote = try await rig.fixture.openOwned(beside: otherReference, as: caller)

    (other.paneArea.applet(for: remote) as? FakeApplet)?.title = "Remote"

    let submenu = try XCTUnwrap(
      try item("Go to Tabs script 1 Controls", in: try menu(rig.window, pane: rig.home)).submenu)

    other.paneArea.focus(before)
    other.closePane(remote, appletEnded: false)
    rig.window.runTabMenuAction(submenu.items[3])

    XCTAssertEqual(other.focusedPane, before)
    XCTAssertEqual(notice(rig.window), "\u{201C}Remote\u{201D} has closed.")
  }

  /// Catches a go-to that raises a window before it has a tab to show, and one that never raises.
  /// The controller owns a second tab of a pane in another window. Choosing it raises that window
  /// once, after the tab is selected. A target that closed raises nothing.
  func testAGoToRaisesTheOtherWindowOnlyAfterSelectingTheTab() async throws {
    let rig = try await makeRig()
    let (other, otherReference) = try rig.fixture.openWindow()
    let before = other.focusedPane
    let caller = ScriptCaller(connection: 1, window: other.scriptWindowID, pane: before)

    other.enableRemoteControl(before)

    let remote = try await rig.fixture.openOwned(beside: otherReference, as: caller)
    let applet = try XCTUnwrap(other.paneArea.applet(for: remote) as? FakeApplet)

    applet.tabCount = 2
    applet.tabOwners = [
      applet.tabID(1): AppletCaller(grant: GroupOwner(connection: 1).description)
    ]
    other.refreshControlMarks()

    var raised: [(window: MainWindowController, selected: AppletTabID)] = []

    rig.window.raiseWindow = { window in raised.append((window, applet.publishedTabs.selected)) }

    let submenu = try XCTUnwrap(
      try item("Go to Tabs script 1 Controls", in: try menu(rig.window, pane: rig.home)).submenu)
    let choice = submenu.items.last

    XCTAssertEqual(submenu.items.last?.title, "Fake 2")

    other.closePane(remote, appletEnded: false)
    rig.window.runTabMenuAction(try XCTUnwrap(choice))

    XCTAssertEqual(raised.count, 0, "a gone target raised a window")

    let live = try await rig.fixture.openOwned(beside: otherReference, as: caller)
    let liveApplet = try XCTUnwrap(other.paneArea.applet(for: live) as? FakeApplet)

    liveApplet.tabCount = 2
    liveApplet.tabOwners = [
      liveApplet.tabID(1): AppletCaller(grant: GroupOwner(connection: 1).description)
    ]
    other.refreshControlMarks()

    rig.window.raiseWindow = { window in
      raised.append((window, liveApplet.publishedTabs.selected))
    }

    let again = try XCTUnwrap(
      try item("Go to Tabs script 1 Controls", in: try menu(rig.window, pane: rig.home)).submenu)

    rig.window.runTabMenuAction(try XCTUnwrap(again.items.last))

    XCTAssertEqual(raised.count, 1)
    XCTAssertTrue(raised.first?.window === other)
    XCTAssertEqual(raised.first?.selected, liveApplet.tabID(1), "the window rose before the select")
    XCTAssertEqual(other.focusedPane, live)
  }

  /// Catches a go-to to a controller that ended after the menu was built. The connection is
  /// revoked, so its go-to changes nothing and says so.
  func testAGoToForAControllerThatEndedChangesNothing() async throws {
    let rig = try await makeRig()
    let item = try item("Go to script 1\u{2019}s Tab", in: try menu(rig.window, pane: rig.member))

    rig.window.paneArea.focus(rig.member)
    rig.window.revokeController(owner: GroupOwner(connection: 1), of: rig.member)
    rig.window.runTabMenuAction(item)

    XCTAssertEqual(rig.window.focusedPane, rig.member)
    XCTAssertTrue(
      notice(rig.window)?.contains("no longer acts") == true,
      "\(String(describing: notice(rig.window)))")
  }

  /// Catches a controlling go-to for a controller that runs in the tab itself. Its own tab is not
  /// a place to go, so a controller that acts on the tab it runs in offers no go-to there.
  func testAControllerActingOnItsOwnTabOffersNoGoToThere() async throws {
    let rig = try await makeRig()

    run(connection: 1, in: rig.member, of: rig.window, authority: rig.authority)

    let menu = try menu(rig.window, pane: rig.member)

    XCTAssertTrue(titles(menu).contains("Revoke script 1"))
    XCTAssertFalse(titles(menu).contains("Go to script 1\u{2019}s Tab"))
  }

  // MARK: Palette

  private func goToEntries(_ window: MainWindowController) -> [PaletteEntry] {
    window.contentController.commandPalette.entries.filter {
      if case .goTo = $0.id { return true }
      return false
    }
  }

  /// Catches a palette without the go-to entries, or ones that do not name their controller. The
  /// controller's tab lists an entry for each tab it can act on, in this window too, and the
  /// member's tab lists one for the controller's own tab. Each title names the controller and each
  /// detail names the window and the applet type. Typing the controller's name finds all of them.
  func testThePaletteListsEveryGoToAndTypingAControllersNameFindsThem() async throws {
    let rig = try await makeRig()
    let palette = rig.window.contentController.commandPalette

    rig.window.paneArea.focus(rig.home)
    rig.window.showCommandPalette()

    XCTAssertEqual(goToEntries(rig.window).map(\.title), ["Go to Member for script 1"])
    XCTAssertEqual(goToEntries(rig.window).map(\.detail), ["This Window \u{00B7} Fake"])

    palette.field.stringValue = "script 1"
    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))

    XCTAssertEqual(
      palette.entries.map(\.title).filter { $0.contains("script 1") }.sorted(),
      ["Go to Member for script 1", "Revoke script 1"])

    rig.window.hideCommandPalette(restoringFocus: false)
    rig.window.paneArea.focus(rig.member)
    rig.window.showCommandPalette()

    XCTAssertEqual(goToEntries(rig.window).map(\.title), ["Go to script 1\u{2019}s Tab"])

    let entry = try XCTUnwrap(goToEntries(rig.window).first)

    palette.onChoose?(entry)

    XCTAssertEqual(rig.window.focusedPane, rig.home)
    XCTAssertFalse(rig.window.isPaletteVisible)
  }

  /// Catches a palette go-to whose controller ended while the palette was up. Choosing it changes
  /// no focus and says so.
  func testAPaletteGoToForAControllerThatEndedChangesNothing() async throws {
    let rig = try await makeRig()

    rig.window.paneArea.focus(rig.home)
    rig.window.showCommandPalette()

    let entry = try XCTUnwrap(goToEntries(rig.window).first)

    rig.window.revokeController(owner: GroupOwner(connection: 1), of: rig.home)
    rig.window.contentController.commandPalette.onChoose?(entry)

    XCTAssertEqual(rig.window.focusedPane, rig.home)
    XCTAssertTrue(notice(rig.window)?.contains("no longer acts") == true)
  }
}
