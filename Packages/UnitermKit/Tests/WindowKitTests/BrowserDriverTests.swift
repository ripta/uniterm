import AppKit
import AppletFixtures
import AppletKit
import ControllerPackage
import ExecDriver
import ExecTestSupport
import PaneModel
import ScriptHost
import StatusKit
import XCTest

@testable import WindowKit

/// An exec driver and the browser powers. The driver is a real process in a slides fixture's pane.
/// It lays out a pane of a fixture whose commands need browser navigation, and a layout that
/// seeds a browser page. The user answers each question through the calls the Pending Requests
/// panel makes.
///
/// These prove that a driver holds a browser power only through a question the user answered,
/// that Allow for This Run lasts for the run and no longer, and that the driver acts under its
/// own grant. They cannot prove the panel's rows on screen.
@MainActor
final class BrowserDriverTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func row(_ fixture: ExecPaneFixture, _ title: String) -> PermissionRequests.Row? {
    fixture.windows.permissionRequests.rows.first { $0.title == title }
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

  private func powered(_ pane: NodeID, commands: Int) -> [String] {
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-powered","control":"remote-controlled"}]}"#
    let go = #"{"leaf":1,"applet":"fixture-powered","schema":[0,0],"name":"go","arguments":{}}"#

    return [layout] + Array(repeating: go, count: commands)
  }

  private var navigation: String { ControllerPermission.browserNavigation.displayText }

  /// Catches a driver's browser command that runs without the user's yes, one that asks again
  /// after Allow for This Run, and a grant that outlives the run. The command reaches the applet
  /// under the driver's own grant, so tabs it opened belong to that run.
  func testADriverHoldsABrowserPowerOnlyThroughAnAnswerAndOnlyForItsRun() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, powered(pane, commands: 2))

    try await waitOrFail("the question waits") { self.row(fixture, self.navigation) != nil }

    let member = try XCTUnwrap(controller.paneIDs.last)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: member) as? PoweredFixture)

    XCTAssertEqual(applet.performed, 0, "a command ran before the user answered")
    XCTAssertEqual(row(fixture, navigation)?.sessionTitle, "Allow for This Run")

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(row(fixture, navigation)?.id), .allowForSession)

    try await waitOrFail("both commands run") { applet.performed == 2 }

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    XCTAssertEqual(attachment.browserGrants, [.browserNavigation])
    XCTAssertEqual(
      applet.lastCaller, AppletCaller(grant: try XCTUnwrap(attachment.owner).description))
    XCTAssertNil(row(fixture, navigation), "the second command asked again")

    attachment.channel?.close()

    try await waitOrFail("the run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }
      return false
    }

    XCTAssertEqual(controller.execAttachments[pane]?.browserGrants, [])
  }

  private func grabs(_ pane: NodeID, leaf: Int, count: Int) -> [String] {
    let grab =
      #"{"leaf":\#(leaf),"applet":"fixture-powered","schema":[0,0],"name":"grab","arguments":{}}"#

    return Array(repeating: grab, count: count)
  }

  private var layoutWithPowered: String {
    #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-powered","control":"remote-controlled"}]}"#
  }

  /// Catches a driver that takes the keyboard from another pane without limit. The driver's commands
  /// to a pane it laid out spend its run's Keyboard budget. Seven grabs take six turns, the seventh
  /// is refused and runs nothing, and the user sees one line that names the driver.
  func testADriversSeventhKeyboardMoveOnAnotherPaneIsRefused() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try await startDriver(
      fixture, controller, pane, [layoutWithPowered] + grabs(pane, leaf: 1, count: 7))

    try await waitOrFail("the line names the driver") {
      controller.statusCenter.history.contains {
        $0.text.hasPrefix("Driver ") && $0.text.contains("is out of keyboard turns")
      }
    }

    let member = try XCTUnwrap(controller.paneIDs.last)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: member) as? PoweredFixture)

    XCTAssertEqual(applet.grabbed, 6)

    let lines = controller.statusCenter.history.map(\.text).filter {
      $0.hasPrefix("Driver ") && $0.contains("is out of keyboard turns")
    }

    XCTAssertEqual(lines.count, 1)
    XCTAssertTrue(lines[0].hasPrefix("Driver "), lines[0])

    try await waitOrFail("the driver reads the refusal") {
      controller.statusCenter.history.contains { $0.text == "got error rate-limited" }
    }

    XCTAssertTrue(
      controller.statusCenter.history.contains {
        $0.text == "error message: \(ProgramBudgetKind.keyboard.refusalText)"
      }, "the driver's error reads differently from the script's")
  }

  /// Catches a driver whose own pane is outside its budget. Commands to its own pane and to another
  /// pane spend one budget per kind, so three on each side take six turns and the seventh is
  /// refused. The budget ends with the run.
  func testADriversOwnPaneAndOtherPanesSpendOneKeyboardBudgetAndItEndsWithTheRun() async throws {
    let fixture = try makeFixture()

    fixture.nextApplet = { PoweredFixture() }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let own = try XCTUnwrap(controller.paneArea.applet(for: pane) as? PoweredFixture)

    controller.enableRemoteControl(pane)

    let commands = grabs(pane, leaf: 0, count: 4) + grabs(pane, leaf: 1, count: 3)
    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "layout", type: PoweredFixture.typeID, [layoutWithPowered] + commands),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    try await waitOrFail("the line names the driver") {
      controller.statusCenter.history.contains {
        $0.text.hasPrefix("Driver ") && $0.text.contains("is out of keyboard turns")
      }
    }

    let member = try XCTUnwrap(controller.paneIDs.last)
    let other = try XCTUnwrap(controller.paneArea.applet(for: member) as? PoweredFixture)

    XCTAssertEqual(own.grabbed + other.grabbed, 6)
    XCTAssertGreaterThan(own.grabbed, 0)
    XCTAssertGreaterThan(other.grabbed, 0)

    let key = MainWindowController.driverBudgetKey(
      of: try XCTUnwrap(controller.execAttachments[pane]?.owner))

    XCTAssertEqual(fixture.windows.programBudgets.sourceCount, 1)

    controller.execAttachments[pane]?.channel?.close()

    try await waitOrFail("the run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }
      return false
    }

    XCTAssertEqual(fixture.windows.programBudgets.sourceCount, 0, "\(key) outlived its run")
  }

  /// Catches a driver layout that spends nothing, or spends a turn for each pane, and a driver budget
  /// that outlives its run. A layout of one new pane spends one Opening turn under the run's key.
  /// Every kind the run held, full or not, goes when the run ends.
  func testADriversLayoutSpendsOneOpeningTurnUnderItsRunAndEveryKindEndsWithTheRun() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, [layoutWithPowered])

    try await waitOrFail("the layout publishes") { controller.paneIDs.count == 2 }

    let owner = try XCTUnwrap(controller.execAttachments[pane]?.owner)
    let key = MainWindowController.driverBudgetKey(of: owner)
    let budgets = fixture.windows.programBudgets

    for _ in 0..<4 { budgets.spend(.opening, for: key) }

    XCTAssertTrue(budgets.canSpend(.opening, for: key), "the layout spent more than one turn")

    budgets.spend(.opening, for: key)

    XCTAssertFalse(budgets.canSpend(.opening, for: key), "the layout spent no turn")

    budgets.spend(.keyboard, for: key)
    budgets.spend(.selection, for: key)
    budgets.spend(.questions, for: key)

    controller.execAttachments[pane]?.channel?.close()

    try await waitOrFail("the run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }
      return false
    }

    XCTAssertEqual(budgets.sourceCount, 0, "a driver's budget outlived its run")
  }

  /// Catches a denied browser power that lets the command through, and a driver granted a power
  /// it was refused.
  func testADeniedBrowserPowerRunsNothingAndGrantsNothing() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try await startDriver(fixture, controller, pane, powered(pane, commands: 1))

    try await waitOrFail("the question waits") { self.row(fixture, self.navigation) != nil }

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(row(fixture, navigation)?.id), .deny)

    let member = try XCTUnwrap(controller.paneIDs.last)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: member) as? PoweredFixture)

    try await waitOrFail("the denial is answered") { self.row(fixture, self.navigation) == nil }

    XCTAssertEqual(applet.performed, 0)
    XCTAssertEqual(controller.execAttachments[pane]?.browserGrants, [])
  }

  /// Catches a layout that seeds a browser page for a driver that was never asked, and a refusal
  /// that still publishes the pane.
  func testADriversLayoutThatSeedsAPageAsksAndPublishesNothingWhenDenied() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled","url":"https://example.com/"}]}"#

    try await startDriver(fixture, controller, pane, [layout])

    try await waitOrFail("the question waits") { self.row(fixture, self.navigation) != nil }

    XCTAssertEqual(controller.paneIDs.count, 1, "the pane was built before the answer")

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(row(fixture, navigation)?.id), .deny)

    try await waitOrFail("the denial is answered") { self.row(fixture, self.navigation) == nil }

    XCTAssertEqual(controller.paneIDs.count, 1, "a denied layout published a pane")
    XCTAssertEqual(controller.execAttachments[pane]?.browserGrants, [])
  }

  /// Catches a driver whose Allow for This Run does not let its seeded layout through.
  func testAllowingTheRunLetsTheSeededLayoutThrough() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled","url":"https://example.com/"}]}"#

    try await startDriver(fixture, controller, pane, [layout])

    try await waitOrFail("the question waits") { self.row(fixture, self.navigation) != nil }

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(row(fixture, navigation)?.id), .allowForSession)

    try await waitOrFail("the layout is published") { controller.paneIDs.count == 2 }

    XCTAssertEqual(controller.execAttachments[pane]?.browserGrants, [.browserNavigation])
  }
}
