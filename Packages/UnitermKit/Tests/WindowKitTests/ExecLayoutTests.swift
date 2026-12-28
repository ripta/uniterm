import AppKit
import AppletFixtures
import AppletKit
import DirectoryTestSupport
import ExecDriver
import ExecTestSupport
import LayoutKit
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// An exec driver's layout requests and its commands to the panes it lays out, with a real driver
/// process in a slides fixture's pane and real notes and chart fixtures in the panes it opens.
///
/// These prove what a driver may do beyond its own pane: lay out its subtree once the user has
/// enabled the pane, command the members it owns, and nothing once its run ends. A layout's own
/// declared driver runs only after the user chooses Run. They cannot prove the panes on screen.
@MainActor
final class ExecLayoutTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    detail: () -> String = { "" }, _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what). \(detail())", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func history(_ controller: MainWindowController) -> [String] {
    controller.statusCenter.history.map(\.text)
  }

  /// What chrome and the palette call the driver in the pane: its program, its owner number, and
  /// its PID. The test builds the text from the run's own numbers, so it fails if the window words
  /// it another way.
  private func driverName(_ controller: MainWindowController, _ pane: NodeID) -> String {
    guard let attachment = controller.execAttachments[pane], let owner = attachment.owner,
      let pid = attachment.channel?.pid
    else { return "no driver runs in this pane" }

    return "perl (driver \(owner.id), PID \(pid))"
  }

  /// The driver's pane beside a column of notes and chart fixtures, both remote-controlled. The
  /// commands go to the notes and the chart once the layout is published.
  private func presentation(_ pane: NodeID) -> [String] {
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},{"split":"column","children":["#
      + #"{"open":"fixture-notes","control":"remote-controlled"},"#
      + #"{"open":"fixture-chart","control":"remote-controlled"}]}]}"#

    return [
      layout,
      #"{"leaf":1,"applet":"fixture-notes","schema":[0,0],"name":"set-notes","arguments":{"text":"Hi"}}"#,
      #"{"leaf":2,"applet":"fixture-chart","schema":[0,0],"name":"set-series","arguments":{"values":[3,1]}}"#,
    ]
  }

  /// Catches a driver that cannot find its own pane or the tabs of it, which leaves it no way to
  /// name a tab it did not open. The pane is disconnected, so the driver owns no group and may not
  /// act beyond itself. It still finds its own pane, as it still commands it, and every tab of that
  /// pane, whoever opened it. The results hold the identities the hello carried and no number.
  func testADisconnectedDriverFindsItsOwnPaneAndItsTabs() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let panes = #"{"type":"find","subject":"panes"}"#
    let tabs = #"{"type":"find","subject":"tabs"}"#

    try controller.declareExecDriver(fixture.declaration("script", [panes, tabs]), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    let identity = fixture.windows.paneIdentity(pane, in: controller.scriptWindowID)

    await waitUntil("the driver hears both answers") {
      history(controller).filter { $0.hasPrefix("found: ") }.count == 2
    }

    let found = history(controller).filter { $0.hasPrefix("found: ") }

    XCTAssertTrue(found[0].contains(#""pane-id":"\#(identity)""#), found[0])
    XCTAssertTrue(found[0].contains(#""control":"disconnected""#), found[0])
    XCTAssertFalse(found[0].contains(#""tab-id""#), "a pane result names no tab: \(found[0])")
    XCTAssertTrue(found[1].contains(#""pane-id":"\#(identity)""#), found[1])
    XCTAssertTrue(found[1].contains(#""tab-id":"t:"#), found[1])
    XCTAssertTrue(found[1].contains(#""owner":"user""#), found[1])
  }

  private func startDriver(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID,
    _ rest: [String]
  ) async throws {
    try controller.declareExecDriver(fixture.declaration("layout", rest), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)
  }

  /// Catches a driver whose layout is never published, that wraps the wrong panes, or whose
  /// commands to the panes it opened never land. Its group is its run's, and when the run ends
  /// the group stays with no owner.
  func testADriverLaysOutItsSubtreeAndCommandsTheMembersItOwns() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, presentation(pane))

    await waitUntil("the layout is published") { controller.paneIDs.count == 3 }

    let members = Array(controller.paneIDs.dropFirst())
    let notes = try XCTUnwrap(controller.paneArea.applet(for: members[0]) as? NotesFixture)
    let chart = try XCTUnwrap(controller.paneArea.applet(for: members[1]) as? ChartFixture)

    await waitUntil("the driver commands its members") {
      notes.text == "Hi" && chart.values == [3, 1]
    }

    let group = try XCTUnwrap(controller.paneArea.tree.groups.first)
    let owner = try XCTUnwrap(controller.execAttachments[pane]?.owner)

    XCTAssertEqual(owner.kind, .driver)
    XCTAssertEqual(group.owner, owner)
    XCTAssertEqual(group.source, pane)
    XCTAssertEqual(group.members, Set(members))
    XCTAssertEqual(
      controller.paneArea.paneView(for: members[0])?.controlMark?.owner,
      driverName(controller, pane))

    controller.execAttachments[pane]?.channel?.close()

    XCTAssertNil(controller.paneArea.tree.groups.first?.owner, "the ended run kept its group")
    XCTAssertEqual(controller.paneIDs.count, 3)
  }

  /// Catches a driver that lays out from a pane the user has not enabled. The driver's own pane is
  /// disconnected, so the layout is refused, and the tree is as it was.
  func testADriverInADisconnectedPaneCannotLayOut() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try await startDriver(fixture, controller, pane, presentation(pane))

    await waitUntil("the driver hears the refusal") {
      history(controller).contains { $0.contains("layout refused") && $0.contains("disconnected") }
    }

    XCTAssertEqual(controller.paneIDs, [pane])
    XCTAssertTrue(controller.paneArea.tree.groups.isEmpty)
  }

  /// Catches a disconnected anchor whose malformed layout is answered as a bad argument. The
  /// refusal to enable remote control comes before the layout is parsed.
  func testAMalformedLayoutFromADisconnectedPaneIsRefusedForTheDisconnect() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try controller.declareExecDriver(
      fixture.declaration("script", [#"{"type":"layout","layout":{"bogus":1}}"#]), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the driver hears the refusal") {
      history(controller).contains {
        $0.contains("error message:") && $0.contains("disconnected")
          && $0.contains("Enable Remote Control")
      }
    }
  }

  /// Catches a layout frame that names no pane of the driver's own. It is refused by name and
  /// builds nothing, and the text says to place the pane by the identity the hello carried.
  func testALayoutThatNamesNoPaneOfTheDriversOwnIsRefusedByName() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let layout = #"{"type":"layout","layout":{"open":"fixture-notes"}}"#

    controller.enableRemoteControl(pane)
    try controller.declareExecDriver(fixture.declaration("script", [layout]), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the driver hears the refusal") {
      history(controller).contains {
        $0.contains("error message:") && $0.contains("names no pane of the driver's own")
      }
    }

    XCTAssertEqual(controller.paneIDs, [pane])
  }

  /// Catches a disconnected driver that owns no group and is answered as if the pane were missing.
  /// It still hears that the user must enable remote control.
  func testADisconnectedDriverWithNoGroupIsToldToEnableRemoteControl() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let other = try XCTUnwrap(controller.openPane(.dataViewer, axis: .row))
    let otherIdentity = fixture.windows.paneIdentity(other, in: controller.scriptWindowID)
    let command =
      #"{"type":"command","pane-id":"\#(otherIdentity)","applet":"fixture-notes","schema":[0,0],"#
      + #""name":"clear"}"#

    try controller.declareExecDriver(fixture.declaration("script", [command]), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the driver hears the refusal") {
      history(controller).contains {
        $0.contains("error message:") && $0.contains("disconnected")
          && $0.contains("Enable Remote Control")
      }
    }
  }

  /// Catches a driver that loses the members it owns when the user disconnects its own pane. The
  /// group stays the run's, so a later command from the driver still reaches a remote-controlled
  /// member.
  func testADisconnectedDriverStillCommandsTheMembersItOwns() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let later =
      #"{"leaf":1,"later":true,"applet":"fixture-notes","schema":[0,0],"name":"set-notes","#
      + #""arguments":{"text":"after"}}"#

    let (pane, members) = try await presented(fixture, controller, later: [later])
    let notes = try XCTUnwrap(controller.paneArea.applet(for: members[0]) as? NotesFixture)
    let slides = try XCTUnwrap(fixture.slides(controller, pane))

    await waitUntil("the driver commands its members") { notes.text == "Hi" }

    controller.disconnect(pane)

    slides.button.performClick(nil)

    await waitUntil(
      "the disconnected driver commands its member",
      detail: { history(controller).joined(separator: "\n") },
      { notes.text == "after" })
  }

  /// Catches a revoke that leaves a driver its group, or a driver command that reaches a pane
  /// after its group was taken. Revoke All Controllers on a member takes the group from the driver.
  /// The user then presses the driver's Next, and the driver's clear for the member is refused for
  /// the revoke. The driver keeps its own pane. This driver never declared commands, so the revoke
  /// sends it no `commands` frame.
  func testRevokeTakesTheGroupAndTheDriverKeepsOnlyItsPane() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let clear = #"{"leaf":1,"later":true,"applet":"fixture-notes","schema":[0,0],"name":"clear"}"#

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, presentation(pane) + [clear])

    await waitUntil("the layout is published") { controller.paneIDs.count == 3 }

    let member = controller.paneIDs[1]
    let notes = try XCTUnwrap(controller.paneArea.applet(for: member) as? NotesFixture)
    let slides = try XCTUnwrap(fixture.slides(controller, pane))

    await waitUntil("the driver commands its members") { notes.text == "Hi" }

    XCTAssertTrue(controller.canRevokeController(member))

    controller.revokeController(member)

    XCTAssertNil(controller.owner(of: member))
    XCTAssertEqual(controller.execAttachments[pane]?.channel?.isConnected, true)

    slides.button.performClick(nil)

    await waitUntil("the driver hears its clear refused") { revocations(controller) == 1 }

    XCTAssertEqual(notes.text, "Hi", "a revoked driver cleared the notes")
    XCTAssertFalse(
      history(controller).contains {
        $0.hasPrefix("got commands") || $0.hasPrefix("got invocation")
      },
      "a driver that declared nothing was sent a command frame")
  }

  /// Catches an authority marker that misstates a driver's reach. A member of the driver's group
  /// is one the driver's commands reach, so its owner set holds the driver's grant. The driver's
  /// own pane is never marked for it, since the driver commands that pane through its attached
  /// channel. Revoking the driver on a member takes the group, and the member's set empties.
  func testADriversMembersCarryItsGrantAndItsOwnPaneNever() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    let (pane, members) = try await presented(fixture, controller)
    let owner = try XCTUnwrap(controller.execAttachments[pane]?.owner)
    let grant = AppletCaller(grant: owner.description)

    await waitUntil("the driver commands its members") {
      controller.paneAuthority(for: members[0]).owners == [grant]
    }

    XCTAssertEqual(controller.paneAuthority(for: members[1]).owners, [grant])
    XCTAssertEqual(controller.paneAuthority(for: pane).owners, [])

    controller.revokeController(members[0])

    XCTAssertEqual(controller.paneAuthority(for: members[0]).owners, [])
  }

  private func driverChips(_ controller: MainWindowController, _ pane: NodeID) -> [[String]] {
    (controller.paneArea.paneView(for: pane)?.paneMarkers ?? [])
      .filter { $0.kind == .chip }.map(\.controllers)
  }

  /// Catches a driver whose chip is missing, or stays after the driver's standing ends. The chip
  /// sits at the driver's pane level and names the driver as the badge does, beside the badge. It
  /// goes when the user revokes the driver. A revoked driver owns no group, so it shows none, and
  /// the members carry no chip of their own.
  func testADriversChipShowsAtItsPaneWhileItOwnsAGroupAndGoesOnRevoke() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, members) = try await presented(fixture, controller)

    await waitUntil("the driver's chip shows") {
      driverChips(controller, pane) == [[driverName(controller, pane)]]
    }

    XCTAssertEqual(controller.paneArea.paneView(for: pane)?.controlMark?.controllers.count, 1)
    XCTAssertEqual(driverChips(controller, members[0]), [])
    XCTAssertEqual(controller.paneAuthority(for: pane).controlling, [:])
    XCTAssertEqual(controller.paneAuthority(for: pane).drivers, [driverName(controller, pane)])
    XCTAssertEqual(controller.paneAuthority(for: members[0]).drivers, [])

    controller.revokeController(members[0])

    XCTAssertEqual(driverChips(controller, pane), [], "the revoked driver kept its chip")
  }

  /// Catches a pane-level marker list that disagrees with the badge. A driver's chip is on no
  /// published tab, so the snapshot builds it at pane level, the same list the pane draws. It is
  /// gone once the driver is revoked.
  func testTheSnapshotHoldsTheDriversChipThatNoTabCarries() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, members) = try await presented(fixture, controller)

    await waitUntil("the driver's chip shows") {
      driverChips(controller, pane) == [[driverName(controller, pane)]]
    }

    let snapshot = try XCTUnwrap(controller.snapshot(of: pane, reading: .all))

    XCTAssertEqual(snapshot.paneMarkers, controller.paneArea.paneView(for: pane)?.paneMarkers)
    XCTAssertEqual(snapshot.paneMarkers.map(\.kind), [.chip])
    XCTAssertEqual(snapshot.paneMarkers.first?.controllers, [driverName(controller, pane)])
    XCTAssertTrue(snapshot.tabs.all.allSatisfy { $0.markers[.chip] == nil })

    controller.revokeController(members[0])

    let after = try XCTUnwrap(controller.snapshot(of: pane, reading: .all))

    XCTAssertEqual(after.paneMarkers, [])
  }

  /// Catches a one-controller revoke that misses a driver, or ends more than the driver's grant.
  /// A member of the driver's group lists the driver with its owner number and its reach. Revoking
  /// it takes the group and marks the run revoked. The driver keeps the channel to its own pane,
  /// and a second revoke of the same driver changes nothing and posts a notice.
  func testRevokingOneDriverEndsItsGrantAndKeepsItsOwnPane() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, members) = try await presented(fixture, controller)
    let owner = try XCTUnwrap(controller.execAttachments[pane]?.owner)

    let listed = controller.revocations(for: members[0])

    XCTAssertEqual(listed.map(\.owner), [owner])
    XCTAssertEqual(listed.map(\.name), [driverName(controller, pane)])
    let type = try XCTUnwrap(
      ExecPaneFixture.declarations.first { $0.typeID == SlidesFixture.typeID }?.displayName)

    XCTAssertEqual(
      listed[0].reach, "\(type) driver in this window. Its grant ends in every window.")

    let own = controller.revocations(for: pane)

    XCTAssertTrue(own.first?.reach.contains("keeps driving this pane") == true, "\(own)")

    controller.revokeController(owner: owner, of: members[0])

    XCTAssertEqual(controller.execAttachments[pane]?.revoked, true)
    XCTAssertEqual(controller.execAttachments[pane]?.channel?.isConnected, true)
    XCTAssertNil(controller.owner(of: members[0]))
    XCTAssertEqual(controller.revocations(for: members[0]), [])

    let before = history(controller).count

    controller.revokeController(owner: owner, of: members[0])

    XCTAssertEqual(history(controller).count, before + 1)
    XCTAssertTrue(history(controller).last?.contains("already ended") == true)
  }

  /// Catches two drivers of one program that read alike. Both run "perl" in one window, so a
  /// name that is only the program cannot tell them apart. Each reads with its own owner number,
  /// in the badge's item and the palette's entry, and revoking one leaves the other's run alone.
  func testTwoDriversOfOneProgramReadDifferentlyAndRevokeApart() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let first = controller.focusedPane
    let second = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row))

    for pane in [first, second] {
      controller.enableRemoteControl(pane)

      let layout =
        #"{"split":"row","children":[{"pane-id":"@own"},"#
        + #"{"open":"fixture-notes","control":"remote-controlled"}]}"#

      try await startDriver(fixture, controller, pane, [layout])

      await waitUntil("the layout for pane \(pane.rawValue) is published") {
        controller.paneArea.tree.groups.count == (pane == first ? 1 : 2)
      }
    }

    let owners = try [first, second].map { try XCTUnwrap(controller.execAttachments[$0]?.owner) }
    let names = owners.map { controller.controllerName($0) }

    XCTAssertEqual(names.count, Set(names).count, "two drivers read alike: \(names)")
    XCTAssertEqual(names, [first, second].map { driverName(controller, $0) })

    let palette = controller.contentController.commandPalette

    for (pane, owner) in zip([first, second], owners) {
      controller.paneArea.focus(pane)
      controller.showCommandPalette()

      let titles = palette.entries.compactMap { entry -> String? in
        guard case .revoke(_, let found) = entry.id, found == owner else { return nil }
        return entry.title
      }

      controller.hideCommandPalette(restoringFocus: false)

      XCTAssertEqual(titles, ["Revoke \(controller.controllerName(owner))"])
    }

    controller.revokeController(owner: owners[0], of: first)

    XCTAssertEqual(controller.execAttachments[first]?.revoked, true)
    XCTAssertEqual(controller.execAttachments[second]?.revoked, false)
  }

  /// Lays out a text viewer beside the driver's pane, remote-controlled. A text viewer takes sent
  /// content, so it carries the authority marker of the driver that owns it.
  private func viewerBeside(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController
  ) async throws -> (pane: NodeID, member: NodeID) {
    let pane = controller.focusedPane
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"text-viewer","control":"remote-controlled"}]}"#

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, [layout])

    await waitUntil("the layout is published") { controller.paneIDs.count == 2 }

    let member = try XCTUnwrap(controller.paneIDs.last)

    await waitUntil("the viewer carries the driver's marker") {
      controller.paneArea.applet(for: member)?.publishedTabs.first.markers[.authority] != nil
    }

    return (pane, member)
  }

  /// Catches a driver whose menus mix it up with another window's driver of the same owner number.
  /// The window set now issues owner numbers from one counter, so the real path never repeats one.
  /// The two windows here count alone, which keeps the menus' own rule proved on its own: they key
  /// a driver by its window too. Each of two windows runs a driver, and both are owner 1. Each
  /// driver's pane lists only its own window's viewer, under one header, and its viewer's go-to
  /// reaches its own driver's pane.
  func testTwoWindowsDriversWithOneOwnerNumberNeverMixTheirMenus() async throws {
    let fixture = try makeFixture()
    let first = try fixture.openWindow()
    let second = try fixture.openWindow()

    first.issueDriverOwner = nil
    second.issueDriverOwner = nil

    let one = try await viewerBeside(fixture, first)
    let two = try await viewerBeside(fixture, second)

    let owner = try XCTUnwrap(first.execAttachments[one.pane]?.owner)

    XCTAssertEqual(second.execAttachments[two.pane]?.owner, owner, "the drivers share a number")

    for (window, ids) in [(first, one), (second, two)] {
      let tab = try XCTUnwrap(window.paneArea.applet(for: ids.pane)?.publishedTabs.first.id)
      let menu = try XCTUnwrap(window.tabMenu(for: ids.pane, tab: tab))
      let name = window.controllerMenuName(owner).title
      let submenu = try XCTUnwrap(
        menu.items.first { $0.title == "Go to Tabs \(name) Controls" }?.submenu)

      XCTAssertEqual(submenu.items.map(\.title).first, "This Window")
      XCTAssertEqual(submenu.items.filter { $0.isSectionHeader }.count, 1)
      XCTAssertEqual(submenu.items.count, 2, "another window's driver leaked in")

      let choice = try XCTUnwrap(submenu.items.last?.representedObject as? TabMenuChoice)

      guard case .goTo(let link) = choice.action else { return XCTFail("not a go-to") }

      XCTAssertEqual(link.target.window, window.scriptWindowID)
      XCTAssertEqual(link.target.pane, ids.member)
    }

    let viewerTab = try XCTUnwrap(first.paneArea.applet(for: one.member)?.publishedTabs.first.id)
    let viewerMenu = try XCTUnwrap(first.tabMenu(for: one.member, tab: viewerTab))
    let name = first.controllerMenuName(owner).title
    let goTo = try XCTUnwrap(viewerMenu.items.first { $0.title == "Go to \(name)\u{2019}s Tab" })

    first.paneArea.focus(one.member)
    first.runTabMenuAction(goTo)

    XCTAssertEqual(first.focusedPane, one.pane)
    XCTAssertNotNil(viewerMenu.items.first { $0.title == "Revoke \(name)" })
  }

  /// Catches a driver's chip in a pane with a tab bar that opens nothing. The driver's pane has two
  /// tabs, so no bar-less tab stands for it. The pane-level cluster opens the menu of the selected
  /// tab, which carries the driver's go-to and revoke items. The other tab's menu does not, and
  /// selecting that tab moves the items with it.
  func testADriversChipInAPaneWithATabBarOpensTheSelectedTabsMenu() async throws {
    let fixture = try makeFixture()

    fixture.nextApplet = {
      let applet = SlidesFixture()
      applet.addTab(title: "Second")
      return applet
    }

    let controller = try fixture.openWindow()
    let (pane, member) = try await viewerBeside(fixture, controller)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? SlidesFixture)
    let owner = try XCTUnwrap(controller.execAttachments[pane]?.owner)
    let name = controller.controllerMenuName(owner).title

    XCTAssertNil(applet.publishedTabs.paneLevelTab, "the pane shows no bar")

    let view = try XCTUnwrap(controller.paneArea.paneView(for: pane))
    let opened = try XCTUnwrap(view.tabMenu?(), "the cluster opened no menu")

    XCTAssertTrue(opened.items.contains { $0.title == "Revoke \(name)" })

    let goTo = try XCTUnwrap(opened.items.first { $0.title == "Go to Tabs \(name) Controls" })

    XCTAssertEqual(goTo.submenu?.items.filter { !$0.isSectionHeader }.count, 1)
    XCTAssertEqual(controller.chipOwners(of: applet.publishedTabs.all[0].id, in: pane), [owner])
    XCTAssertEqual(controller.chipOwners(of: applet.publishedTabs.all[1].id, in: pane), [])

    applet.selectTab(at: 1)

    XCTAssertEqual(controller.chipOwners(of: applet.publishedTabs.all[1].id, in: pane), [owner])
    XCTAssertEqual(controller.chipOwners(of: applet.publishedTabs.all[0].id, in: pane), [])
    XCTAssertTrue(try XCTUnwrap(view.tabMenu?()).items.contains { $0.title == "Revoke \(name)" })

    let tabMenu = try XCTUnwrap(controller.tabMenu(for: pane, tab: applet.publishedTabs.all[1].id))
    let revoke = try XCTUnwrap(tabMenu.items.first { $0.title == "Revoke \(name)" })

    controller.runTabMenuAction(revoke)

    XCTAssertEqual(controller.execAttachments[pane]?.revoked, true)
    XCTAssertNotNil(controller.paneArea.applet(for: member))
  }

  /// Catches a chip that outlives its driver's group. Closing every member leaves the driver
  /// owning no group, so its chip goes on the turn the last member closes.
  func testADriversChipGoesWhenItsGroupDissolves() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, members) = try await presented(fixture, controller)

    await waitUntil("the driver's chip shows") {
      driverChips(controller, pane) == [[driverName(controller, pane)]]
    }

    controller.closePane(members[0], appletEnded: false)

    XCTAssertEqual(
      driverChips(controller, pane), [[driverName(controller, pane)]], "one member still holds it")

    controller.closePane(members[1], appletEnded: false)

    XCTAssertTrue(controller.paneArea.tree.groups.isEmpty, "the last member left a group behind")
    XCTAssertEqual(driverChips(controller, pane), [], "the dissolved group kept the chip")
  }

  /// Runs one owner-set state against a real driver command. The driver's presentation is laid
  /// out, `change` moves the first member into the state, and the driver's next command, a notes
  /// update to that member, runs. The marker's owner set and the command must agree: a command the
  /// pane takes lands and the set holds the driver, and a refused one leaves the notes alone and
  /// the set empty.
  private func assertMarkerAgreesWithTheCommand(
    state: String, refusal: String?, file: StaticString = #filePath, line: UInt = #line,
    _ change: (MainWindowController, NodeID, GroupOwner) -> Void
  ) async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let later =
      #"{"leaf":1,"later":true,"applet":"fixture-notes","schema":[0,0],"name":"set-notes","#
      + #""arguments":{"text":"after"}}"#

    let (pane, members) = try await presented(fixture, controller, later: [later])
    let notes = try XCTUnwrap(controller.paneArea.applet(for: members[0]) as? NotesFixture)
    let slides = try XCTUnwrap(fixture.slides(controller, pane))
    let owner = try XCTUnwrap(controller.execAttachments[pane]?.owner)
    let grant = AppletCaller(grant: owner.description)

    await waitUntil("the driver commands its members", file: file, line: line) {
      notes.text == "Hi"
    }

    change(controller, members[0], owner)

    let marked = controller.paneAuthority(for: members[0]).owners == [grant]

    XCTAssertEqual(marked, refusal == nil, "the marker for \(state)", file: file, line: line)

    guard let refusal else {
      slides.button.performClick(nil)

      return await waitUntil("the driver's command lands for \(state)", file: file, line: line) {
        notes.text == "after"
      }
    }

    guard state != "an ended run" else {
      XCTAssertEqual(controller.driverStanding(of: owner), .ended, file: file, line: line)

      return
    }

    slides.button.performClick(nil)

    await waitUntil("the command is refused for \(state)", file: file, line: line) {
      history(controller).contains { $0.contains("error message:") && $0.contains(refusal) }
    }

    XCTAssertEqual(
      notes.text, "Hi", "a refused command landed for \(state)", file: file, line: line)
  }

  /// Catches a marker that disagrees with the command path for a driver. For a live run, a
  /// disconnected member, a revoked run, a run that ended, and a member the run no longer owns,
  /// the owner set and a real driver command must reach the same answer, since both ask the same
  /// shared steps.
  func testTheDriversMarkerAndItsCommandsAgreeInEveryState() async throws {
    try await assertMarkerAgreesWithTheCommand(state: "a live run", refusal: nil) { _, _, _ in }

    try await assertMarkerAgreesWithTheCommand(
      state: "a disconnected member", refusal: "The pane is disconnected"
    ) { controller, member, _ in controller.disconnect(member) }

    try await assertMarkerAgreesWithTheCommand(
      state: "a revoked run", refusal: "You revoked"
    ) { controller, member, _ in controller.revokeController(member) }

    try await assertMarkerAgreesWithTheCommand(
      state: "an ended run", refusal: "the driver no longer drives"
    ) { controller, member, _ in
      controller.execAttachments.values.first?.channel?.close()
    }

    try await assertMarkerAgreesWithTheCommand(
      state: "a member the run no longer owns", refusal: "No place with that identity"
    ) { controller, _, owner in controller.ownerEnded(owner) }
  }

  /// Catches a driver's waiting command that never answers, or that outlives its run. The wait
  /// stays pending while the driver's other commands run, and the user's Next sends the command
  /// that ends it. A second wait is failed when the run ends, and the notes are told to drop it.
  func testADriversWaitAnswersLaterAndFailsWhenItsRunEnds() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let wait =
      #"{"leaf":1,"applet":"fixture-notes","schema":[0,0],"name":"wait-for-notes","#
      + #""arguments":{"contains":"later"}}"#
    let never =
      #"{"leaf":1,"applet":"fixture-notes","schema":[0,0],"name":"wait-for-notes","#
      + #""arguments":{"contains":"never"}}"#
    let advance =
      #"{"leaf":1,"later":true,"applet":"fixture-notes","schema":[0,0],"name":"set-notes","#
      + #""arguments":{"text":"later"}}"#

    let (pane, members) = try await presented(fixture, controller, later: [wait, never, advance])
    let notes = try XCTUnwrap(controller.paneArea.applet(for: members[0]) as? NotesFixture)
    let slides = try XCTUnwrap(fixture.slides(controller, pane))

    await waitUntil("both waits are pending") { controller.dispatcher.pendingCount == 2 }

    XCTAssertEqual(notes.waitingCount, 2)

    slides.button.performClick(nil)

    await waitUntil("the first wait is answered") { controller.dispatcher.pendingCount == 1 }

    XCTAssertEqual(notes.text, "later")
    XCTAssertEqual(notes.waitingCount, 1)

    controller.execAttachments[pane]?.channel?.close()

    XCTAssertEqual(controller.dispatcher.pendingCount, 0, "the ended run kept a pending reply")
    XCTAssertEqual(notes.cancelledWaits, 1)
    XCTAssertEqual(notes.waitingCount, 0)
  }

  /// Lays out the presentation from a driver, and returns the driver's pane and its two members.
  private func presented(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, later: [String] = []
  ) async throws -> (pane: NodeID, members: [NodeID]) {
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, presentation(pane) + later)

    await waitUntil("the layout is published") { controller.paneIDs.count == 3 }

    return (pane, Array(controller.paneIDs.dropFirst()))
  }

  /// A layout the driver holds for the user's Next. Each `leafN` pane is the pane at leaf N of the
  /// first layout's reply.
  private func later(_ layout: String) -> String {
    #"{"type":"layout","later":true,"layout":\#(layout)}"#
  }

  private func revocations(_ controller: MainWindowController) -> Int {
    history(controller).filter { $0.contains("error message: You revoked") }.count
  }

  /// Catches a revoke a driver can outlive. A second layout waits in its directory check when the
  /// user revokes the driver, and a third comes after the revoke. Both are refused for the revoke,
  /// and neither builds a group, though the driver's run and its own pane carry on.
  func testARevokeHoldsForTheRestOfTheDriversRun() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let gate = DirectoryGate()
    let relayout = later(
      #"{"split":"row","children":[{"pane-id":"leaf0"},{"pane-id":"leaf1"},{"pane-id":"leaf2"},"#
        + #"{"open":"fixture-notes","directory":"/synthetic"}]}"#)
    let fresh = later(#"{"split":"row","children":[{"pane-id":"leaf0"},{"open":"fixture-chart"}]}"#)

    let (pane, members) = try await presented(fixture, controller, later: [relayout, fresh])
    let slides = try XCTUnwrap(fixture.slides(controller, pane))

    controller.directories = gate.resolver()
    slides.button.performClick(nil)

    let waiting = await gate.waitForCheck()

    XCTAssertTrue(waiting, "the second layout never reached its directory check")

    controller.revokeController(members[0])
    gate.open()

    await waitUntil("the waiting layout is refused") { revocations(controller) == 1 }

    XCTAssertEqual(controller.paneIDs.count, 3, "a layout published after the revoke")

    slides.button.performClick(nil)

    await waitUntil("the fresh layout is refused") { revocations(controller) == 2 }

    XCTAssertEqual(controller.paneIDs.count, 3, "a layout published after the revoke")
    XCTAssertTrue(controller.paneArea.tree.groups.allSatisfy { $0.owner == nil })
    XCTAssertEqual(controller.execAttachments[pane]?.channel?.isConnected, true)
  }

  /// Holds a driver's layout in its directory check, runs `end`, then lets the check finish. The
  /// window has a spare pane beside the driver's, so closing the driver's pane leaves the window
  /// open. Nothing may publish: no new pane and no group.
  private func assertNothingPublishes(
    when what: String, file: StaticString = #filePath, line: UInt = #line,
    _ end: (MainWindowController, NodeID) -> Void
  ) async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let spare = try XCTUnwrap(controller.openPane(.dataViewer, axis: .column, from: pane))
    let gate = DirectoryGate()
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-notes","directory":"/synthetic"}]}"#

    controller.directories = gate.resolver()
    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, [layout])

    let waiting = await gate.waitForCheck()

    XCTAssertTrue(waiting, "the layout never reached its directory check", file: file, line: line)

    end(controller, pane)
    gate.open()

    await waitUntil("the layout settles", file: file, line: line) {
      controller.layoutsInPreparation.isEmpty
    }

    let left = controller.contains(pane: pane) ? [pane, spare] : [spare]

    XCTAssertEqual(
      controller.paneIDs, left, "a layout published after \(what)", file: file, line: line)
    XCTAssertTrue(controller.paneArea.tree.groups.isEmpty, what, file: file, line: line)
  }

  /// Catches a driver run that ends while its layout waits in its directory check, and whose
  /// layout publishes anyway with an owner that no longer runs.
  func testADriverRunEndingDuringPreparationPublishesNothing() async throws {
    try await assertNothingPublishes(when: "the run ended") { controller, pane in
      controller.execAttachments[pane]?.channel?.close()
    }
  }

  /// Catches a layout that publishes after the driver's own pane closed during its directory
  /// check, anchored at a pane that is gone, for a run nothing names any more.
  func testADriversPaneClosingDuringPreparationPublishesNothing() async throws {
    try await assertNothingPublishes(when: "the driver's pane closed") { controller, pane in
      controller.closePane(pane, appletEnded: false)
    }
  }

  /// Catches a driver that floods layouts, each building its applets. While one waits in its
  /// directory check, the next is refused as busy, and only the first publishes.
  func testADriverHasOneLayoutInPreparationAtATime() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let gate = DirectoryGate()
    let layout =
      #"{"type":"layout","layout":{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-notes","directory":"/synthetic"}]}}"#

    controller.directories = gate.resolver()
    controller.enableRemoteControl(pane)
    try controller.declareExecDriver(fixture.declaration("script", [layout, layout]), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil(
      "the second layout is refused as busy", detail: { "History: \(history(controller))" },
      { history(controller).contains("got error busy") })

    gate.open()

    await waitUntil("the first layout publishes") { controller.paneIDs.count == 2 }

    XCTAssertEqual(controller.paneArea.tree.groups.count, 1)
  }

  private let namedFolderLayout =
    #"{"type":"layout","layout":{"split":"row","children":[{"pane-id":"@own"},"#
    + #"{"open":"fixture-notes","directory":"/synthetic"}]}}"#

  private func layingOut(_ looks: HeldLooks) async throws -> (
    ExecPaneFixture, MainWindowController, NodeID
  ) {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.directories = looks.resolver()
    controller.enableRemoteControl(pane)
    try controller.declareExecDriver(
      fixture.declaration("script", [namedFolderLayout]), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)
    await looks.waitForAsked(1)

    return (fixture, controller, pane)
  }

  /// Catches a layout whose lookup goes on, on a drive that stopped answering, once the run that
  /// asked for it is over.
  func testADriverRunEndingWithdrawsItsLayoutsLookup() async throws {
    let looks = HeldLooks()
    let (_, controller, pane) = try await layingOut(looks)

    controller.execAttachments[pane]?.channel?.close()

    await looks.waitForWithdrawn(1)
    XCTAssertEqual(looks.withdrawn, ["/synthetic"])
  }

  /// Catches a driver told that a folder is not there when it could not be checked.
  func testADriversLayoutOverAFolderThatCouldNotBeCheckedFails() async throws {
    let looks = HeldLooks()
    let (_, controller, _) = try await layingOut(looks)

    looks.answer("/synthetic", .unchecked("Why."))

    await waitUntil(
      "the layout is refused", detail: { "History: \(history(controller))" },
      { history(controller).contains("got error failed") })

    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// Catches a driver's pane that closes and leaves the driver's groups owned by a run nothing
  /// names any more.
  func testClosingTheDriversPaneReleasesItsGroups() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, members) = try await presented(fixture, controller)

    controller.closePane(pane, appletEnded: false)

    XCTAssertFalse(controller.contains(pane: pane))
    XCTAssertEqual(controller.paneIDs, members)
    XCTAssertTrue(controller.paneArea.tree.groups.allSatisfy { $0.owner == nil })
    XCTAssertFalse(controller.paneArea.tree.groups.isEmpty)
  }

  /// Catches a layout's driver declaration that runs on its own. The new pane shows Run, and no
  /// launch waits for approval until the user chooses Run.
  func testADriverALayoutDeclaresRunsOnlyWhenTheUserChoosesRun() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let caller = fixture.caller(controller, pane)
    let argv = ExecTestDriver.arguments("exit", type: NotesFixture.typeID)
      .map { "\"\($0)\"" }.joined(separator: ",")

    controller.enableRemoteControl(pane)

    let reply = try await fixture.scripting.requestLayout(
      anchor: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)),
      layout:
        #"{"split":"row","children":[{"pane-id":"\#(fixture.windows.paneIdentity(pane, in: controller.scriptWindowID))"},"#
        + #"{"open":"fixture-notes","exec":{"argv":[\#(argv)]}}]}"#,
      caller: caller, stillAllowed: {})

    guard case .record(let fields) = reply, case .array(let panes)? = fields["panes"],
      case .record(let created)? = panes.last,
      let id = fixture.windows.pane(of: created["pane-id"])
    else { return XCTFail("no new pane in \(reply)") }

    let member = id

    XCTAssertEqual(controller.execStatus(of: member)?.action, "Run")
    XCTAssertNil(controller.execAttachments[member]?.channel)
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)

    await controller.runSettled(member)

    XCTAssertEqual(fixture.windows.launchAuthority.requests.count, 1)
    XCTAssertNil(controller.execAttachments[member]?.channel, "the driver ran before approval")
  }

  /// Catches a layout that keeps a driver's read scope, and a restored pane that reads on a scope
  /// nobody gave it. The grant lives on the run. The saved text names no directory the driver
  /// asked for, and a restored pane's Run starts a new run that asks the launch again and then asks
  /// for the scope again, with nothing granted.
  func testASavedLayoutHoldsNoReadScopeAndARestoredPanesRunAsksAgain() async throws {
    let fixture = try makeFixture()

    fixture.nextApplet = { PathsFixture() }

    let first = try fixture.openWindow()
    let pane = first.focusedPane
    let marker = fixture.scratch.appendingPathComponent("granted-only-marker").path
    let ask = #"request:{"type":"request-read","directories":["\#(marker)"]}"#

    try first.declareExecDriver(
      try ExecDeclaration(
        arguments: ExecTestDriver.arguments("declare", type: PathsFixture.typeID, [ask]),
        directory: nil, environmentKeys: []),
      for: pane)

    func layoutText(_ controller: MainWindowController) throws -> String {
      String(
        decoding: try LayoutCodec.encode(
          SavedLayout(windows: [try XCTUnwrap(controller.savedWindow())])),
        as: UTF8.self)
    }

    let before = try layoutText(first)

    await first.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    let permissions = fixture.windows.permissionRequests

    await waitUntil("the request reaches the panel") { !permissions.rows.isEmpty }

    permissions.decide(try XCTUnwrap(permissions.rows.first?.id), .allowForSession)

    await waitUntil("the grant stands") { first.execAttachments[pane]?.readGrant != nil }

    let text = try layoutText(first)

    XCTAssertEqual(text, before, "the grant changed what the layout saves")
    XCTAssertTrue(text.contains("request-read"), "the declaration's own argv is saved")

    let restored = fixture.windows.open(
      restoring: RestoredWindow(saved: try LayoutCodec.decode(Data(text.utf8)).windows[0]))
    fixture.prepare(restored)

    let restoredPane = restored.focusedPane

    XCTAssertEqual(restored.execAttachments[restoredPane]?.readState, DriverReadState.none)
    XCTAssertNil(restored.execAttachments[restoredPane]?.readGrant)
    XCTAssertTrue(authority.requests.isEmpty)

    await restored.runSettled(restoredPane)

    await waitUntil("the restored run asks for approval") { authority.requests.count == 1 }

    XCTAssertNil(restored.execAttachments[restoredPane]?.readGrant)

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the restored run asks for the scope again") { !permissions.rows.isEmpty }

    XCTAssertEqual(restored.execAttachments[restoredPane]?.readState, .pending)
    XCTAssertNil(restored.execAttachments[restoredPane]?.readGrant)
  }
}
