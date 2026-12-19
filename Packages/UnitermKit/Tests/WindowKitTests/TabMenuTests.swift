import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// The tab menu the window builds from its published tabs, and the palette commands that act on the
/// selected tab. Fake applets stand in for the real ones, so these prove what the host asks of an
/// applet and what it tells the user. Each applet's own close, question, and selection are proven
/// in its own tests. A pop-up menu runs its own loop, so no test opens one.
@MainActor
final class TabMenuTests: XCTestCase {
  private var fixture: WindowFixture!
  private var controller: MainWindowController { fixture.controller }

  override func setUp() async throws {
    fixture = try WindowFixture()
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    fixture = nil
  }

  private func applet(_ pane: NodeID? = nil) throws -> FakeApplet {
    try XCTUnwrap(controller.paneArea.applet(for: pane ?? controller.focusedPane) as? FakeApplet)
  }

  private func menu(_ index: Int, of applet: FakeApplet, in pane: NodeID? = nil) throws -> NSMenu {
    try XCTUnwrap(
      controller.tabMenu(for: pane ?? controller.focusedPane, tab: applet.tabID(index)))
  }

  private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
    try XCTUnwrap(menu.items.first { $0.title == title }, "no item \(title)")
  }

  private func choose(_ item: NSMenuItem) {
    controller.runTabMenuAction(item)
  }

  /// Catches a menu whose items miss a tab's place. An unmarked tab in the middle offers the three
  /// closes and nothing else, and the last tab has nothing to its right.
  func testAnUnmarkedTabOffersTheThreeCloses() throws {
    let applet = try applet()
    applet.tabCount = 3

    let middle = try menu(1, of: applet)

    XCTAssertEqual(
      middle.items.map(\.title), ["Close Tab", "Close Other Tabs", "Close Tabs to the Right"])
    XCTAssertTrue(middle.items.allSatisfy(\.isEnabled))

    let last = try menu(2, of: applet)

    XCTAssertFalse(try item("Close Tabs to the Right", in: last).isEnabled)
    XCTAssertTrue(try item("Close Other Tabs", in: last).isEnabled)
  }

  /// Catches Close Other Tabs and Close Tabs to the Right that stay live where they cannot close
  /// anything. A one-tab pane's menu shows both disabled.
  func testAOneTabPaneMenuDisablesTheBulkCloses() throws {
    let applet = try applet()
    let menu = try menu(0, of: applet)

    XCTAssertTrue(try item("Close Tab", in: menu).isEnabled)
    XCTAssertFalse(try item("Close Other Tabs", in: menu).isEnabled)
    XCTAssertFalse(try item("Close Tabs to the Right", in: menu).isEnabled)
  }

  /// Catches a menu that holds a marker's action with no heading, or one that offers an action the
  /// marker does not. The run-end marker's tab gets a section headed by the marker's meaning, and
  /// a tab without the marker gets none.
  func testARunEndMarkerAddsASectionHeadedByItsMeaning() throws {
    let applet = try applet()
    applet.extraMarkers = [AppletMarker(kind: .runEnded, actions: [.rebuildTab])]

    let marked = try menu(0, of: applet)

    XCTAssertEqual(marked.items.first?.title, AppletMarkerKind.runEnded.meaning)
    XCTAssertTrue(marked.items.first?.isSectionHeader == true)
    XCTAssertEqual(marked.items[1].title, "Rebuild Tab")
    XCTAssertEqual(marked.items[2].isSeparatorItem, true)

    applet.extraMarkers = [AppletMarker(kind: .runEnded)]

    XCTAssertFalse(try menu(0, of: applet).items.contains { $0.title == "Rebuild Tab" })
  }

  /// Catches Close Other Tabs that closes the menu's tab, or one that asks for the selected tab's
  /// set. The menu opens on a background tab, and the set is every other tab by ID.
  func testCloseOtherTabsNamesEveryTabButTheMenusOwn() throws {
    let applet = try applet()
    applet.tabCount = 4
    applet.selectedTabIndex = 3

    let ids = (0..<4).map(applet.tabID)

    choose(try item("Close Other Tabs", in: try menu(1, of: applet)))

    XCTAssertEqual(applet.closeTabsRequests, [[ids[0], ids[2], ids[3]]])
    XCTAssertEqual(applet.tabIDs, [ids[1]])
  }

  /// Catches Close Tabs to the Right that reaches a tab on its left, or the menu's own.
  func testCloseTabsToTheRightNamesOnlyTheTabsAfterTheMenusOwn() throws {
    let applet = try applet()
    applet.tabCount = 4

    let ids = (0..<4).map(applet.tabID)

    choose(try item("Close Tabs to the Right", in: try menu(1, of: applet)))

    XCTAssertEqual(applet.closeTabsRequests, [[ids[2], ids[3]]])
    XCTAssertEqual(applet.tabIDs, [ids[0], ids[1]])
  }

  /// Catches a set read when the menu opened. A tab that opens while the menu is up is a tab the
  /// user's Close Other Tabs means, so the set is read when the item is chosen.
  func testTheSetIsReadWhenTheItemIsChosen() throws {
    let applet = try applet()
    applet.tabCount = 2

    let built = try menu(0, of: applet)

    applet.tabCount = 3

    let ids = (0..<3).map(applet.tabID)

    choose(try item("Close Other Tabs", in: built))

    XCTAssertEqual(applet.closeTabsRequests, [[ids[1], ids[2]]])
  }

  /// Catches Close Tab in a one-tab pane that does less than Close Tab or Pane. The applet has no
  /// tab to close, so the pane closes.
  func testCloseTabInAOneTabPaneClosesThePane() throws {
    controller.openPane(.terminalShell, axis: .row)

    let pane = controller.focusedPane
    let applet = try applet(pane)

    choose(try item("Close Tab", in: try menu(0, of: applet, in: pane)))

    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// Catches a close the applet refused that still closes the pane, and a bulk close that closes
  /// the pane when the applet reports nothing to close.
  func testOnlyCloseTabMayCloseThePane() throws {
    controller.openPane(.terminalShell, axis: .row)

    let pane = controller.focusedPane
    let applet = try applet(pane)
    applet.tabCount = 2

    applet.tabCloseOverride = .nothingToClose
    choose(try item("Close Other Tabs", in: try menu(0, of: applet, in: pane)))
    XCTAssertEqual(controller.paneIDs.count, 2, "a bulk close took the pane")

    applet.tabCloseOverride = .declined
    choose(try item("Close Tab", in: try menu(0, of: applet, in: pane)))
    XCTAssertEqual(controller.paneIDs.count, 2, "a declined close took the pane")

    applet.tabCloseOverride = .questionPending
    choose(try item("Close Tab", in: try menu(0, of: applet, in: pane)))
    XCTAssertEqual(controller.paneIDs.count, 2, "a pending question took the pane")
  }

  /// Catches an action on a tab that closed while the menu was open. Nothing changes, the applet
  /// is never called, and a notice names the tab.
  func testAnItemWhoseTabClosedChangesNothingAndSaysSo() throws {
    let applet = try applet()
    applet.tabCount = 3
    applet.tabTitles = ["a", "b", "c"]

    let built = try menu(1, of: applet)

    applet.removeTab(at: 1)

    choose(try item("Close Other Tabs", in: built))

    XCTAssertEqual(applet.closeTabsRequests, [])
    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(fixture.messageText?.hasSuffix("\u{201C}b\u{201D} has closed."), true)
  }

  /// Catches menu items that act while a sheet holds the window. Pane actions wait for the answer,
  /// so every item shows disabled, the marker action included, and they come back with the sheet.
  func testEveryItemIsDisabledWhileASheetHoldsTheWindow() throws {
    let applet = try applet()
    applet.tabCount = 3
    applet.extraMarkers = []

    let window = try XCTUnwrap(controller.window)
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled],
      backing: .buffered, defer: true)

    window.beginSheet(sheet)
    defer { window.endSheet(sheet) }

    XCTAssertTrue(try menu(1, of: applet).items.allSatisfy { !$0.isEnabled })

    window.endSheet(sheet)

    XCTAssertTrue(try menu(1, of: applet).items.allSatisfy(\.isEnabled))
  }

  /// Catches a menu built for a tab that is gone, which would offer actions on nothing.
  func testAGoneTabHasNoMenu() throws {
    let applet = try applet()

    XCTAssertNil(controller.tabMenu(for: controller.focusedPane, tab: .make()))
    XCTAssertNotNil(try menu(0, of: applet))
  }

  /// Catches a menu that opens on one tab and acts on another. Choosing Rebuild Tab names the menu's
  /// tab to the applet, and an applet that says the tab no longer offers it gets a notice.
  func testRebuildTabNamesTheMenusTabAndAnUnavailableOneSaysSo() throws {
    let applet = try applet()
    applet.extraMarkers = [AppletMarker(kind: .runEnded, actions: [.rebuildTab])]

    let built = try menu(0, of: applet)

    choose(try item("Rebuild Tab", in: built))

    XCTAssertEqual(applet.performedMarkerActions, [.rebuildTab])
    XCTAssertEqual(applet.performedMarkerTabs, [applet.tabID(0)])
    XCTAssertEqual(
      fixture.messageText?.hasSuffix("\u{201C}Fake\u{201D} cannot do Rebuild Tab now."), true)

    applet.performsMarkerActions = true
    fixture.center.dismissCurrent()
    choose(try item("Rebuild Tab", in: built))

    XCTAssertEqual(applet.performedMarkerActions.count, 2)
  }

  /// Catches a menu that reads an applet's title raw. A title with a line break or an override is
  /// neutralized for the notice, as the palette neutralizes it.
  func testTheNoticeNeutralizesAHostileTitle() throws {
    let applet = try applet()
    applet.tabCount = 2
    applet.tabTitles = ["one", "two\nINJECTED\u{202E}"]

    let built = try menu(1, of: applet)

    applet.removeTab(at: 1)
    choose(try item("Close Tab", in: built))

    XCTAssertEqual(
      fixture.messageText?.hasSuffix("\u{201C}two INJECTED\u{201D} has closed."), true)
  }

  // MARK: Palette commands

  /// Catches palette commands that act on a tab other than the selected one, or that stay live with
  /// nothing to close. They run on the target pane's selected tab.
  func testThePaletteClosesRelativeToTheSelectedTab() throws {
    let applet = try applet()
    applet.tabCount = 4
    applet.selectedTabIndex = 1

    let ids = (0..<4).map(applet.tabID)
    let context = CommandContext(controller: controller, pane: controller.focusedPane)

    XCTAssertTrue(controller.commands.isAvailable(.closeTabsToTheRight, in: context))
    XCTAssertTrue(controller.commands.run(.closeTabsToTheRight, in: context))
    XCTAssertEqual(applet.closeTabsRequests, [[ids[2], ids[3]]])

    XCTAssertFalse(controller.commands.isAvailable(.closeTabsToTheRight, in: context))
    XCTAssertTrue(controller.commands.run(.closeOtherTabs, in: context))
    XCTAssertEqual(applet.closeTabsRequests.last, [ids[0]])

    XCTAssertFalse(controller.commands.isAvailable(.closeOtherTabs, in: context))
  }

  /// Catches a Rebuild Tab command that shows for every tab. It is available only while the
  /// selected tab's marker offers it, and it runs through the same call as the menu's item.
  func testRebuildTabIsAvailableOnlyWhenTheSelectedTabOffersIt() throws {
    let applet = try applet()
    let context = CommandContext(controller: controller, pane: controller.focusedPane)

    XCTAssertFalse(controller.commands.isAvailable(.rebuildTab, in: context))

    applet.extraMarkers = [AppletMarker(kind: .runEnded, actions: [.rebuildTab])]
    applet.performsMarkerActions = true

    XCTAssertTrue(controller.commands.isAvailable(.rebuildTab, in: context))
    XCTAssertTrue(controller.commands.run(.rebuildTab, in: context))
    XCTAssertEqual(applet.performedMarkerTabs, [applet.tabID(0)])

    applet.extraMarkers = [AppletMarker(kind: .runEnded)]

    XCTAssertFalse(controller.commands.isAvailable(.rebuildTab, in: context))
  }

  /// Catches the new commands taking a menu item or a key, which would give a mouse path and a key
  /// no one chose. They are palette commands only.
  func testTheTabCommandsAreListedInThePaletteWithNoKeyOrMenuItem() throws {
    for id in [CommandID.closeOtherTabs, .closeTabsToTheRight, .rebuildTab] {
      let command = try XCTUnwrap(controller.commands.command(id))

      XCTAssertTrue(command.listedInPalette)
      XCTAssertNil(command.key)
      XCTAssertNil(command.menu)
    }
  }
}
