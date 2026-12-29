import AppletFixtures
import AppletKit
import ControllerPackage
import ExecTestSupport
import Foundation
import PaneModel
import ScriptHost
import ScriptTestSupport
import ScriptWire
import SourceAccess
import XCTest

@testable import WindowKit

/// A driver's start waits on a lookup of its folder. These hold that lookup, change what the launch
/// rested on, and see that the driver does not start.
@MainActor
final class ExecLaunchWaitTests: XCTestCase {
  private var held: HeldFolders!
  private var fixture: ExecPaneFixture!
  private var folder = ""

  override func setUp() async throws {
    held = HeldFolders()
    fixture = try ExecPaneFixture()
    fixture.windows.folderResolver = held.resolving
    fixture.windows.linkResolver = fixture.windows.folderResolver

    let made = fixture.scratch.appendingPathComponent("work")

    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    folder = try XCTUnwrap(RealPath.of(made.path).value)

    addTeardownBlock { @MainActor [fixture, held, folder] in
      held?.answer(folder)
      fixture?.cleanUp()
    }
  }

  private var authority: ExecLaunchAuthority { fixture.windows.launchAuthority }

  private func waitUntil(
    _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(15)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what)", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  /// A window whose focused pane has a driver that starts in `directory`.
  private func declared(in directory: String) throws -> (MainWindowController, NodeID) {
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try controller.declareExecDriver(
      fixture.declaration("exit", ["0"], directory: directory), for: pane)

    return (controller, pane)
  }

  /// Waits for the start's lookup to be held, changes something, lets the lookup answer, and waits
  /// until the launch is over.
  private func duringTheStart(
    of pane: NodeID, in controller: MainWindowController, folder: String,
    _ change: () throws -> Void
  ) async throws {
    await waitUntil("the start looks its folder up") { self.held.waiting.contains(folder) }
    try change()
    held.answer(folder)
    await controller.settleRun(pane)
  }

  private func assertNeverStarted(
    _ controller: MainWindowController, _ pane: NodeID, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let attachment = controller.execAttachments[pane]

    XCTAssertEqual(attachment?.run, 0, "the driver started", file: file, line: line)
    XCTAssertNil(attachment?.channel, file: file, line: line)
  }

  /// Moves the folder away and puts a link to another one in its place.
  private func replaceWithALink() throws {
    let other = folder + "-other"

    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    try FileManager.default.moveItem(atPath: folder, toPath: folder + "-moved")
    try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: other)
  }

  /// Catches a driver that starts after the user revoked the pane's grant during the wait.
  func testAGrantRevokedDuringTheStartStartsNothing() async throws {
    let (controller, pane) = try declared(in: folder)

    await controller.runSettled(pane)
    held.hold(folder)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    try await duringTheStart(of: pane, in: controller, folder: folder) {
      authority.revokeGrant(try XCTUnwrap(authority.grants.first?.id))
    }

    assertNeverStarted(controller, pane)
  }

  /// Catches a driver that starts in a folder other than the one that was allowed, because the
  /// folder was replaced by a link during the wait.
  func testAFolderReplacedDuringTheStartStartsNothing() async throws {
    for decision in [ExecLaunchAuthority.Decision.allowOnce, .allowInPane] {
      let (controller, pane) = try declared(in: folder)

      await controller.runSettled(pane)
      held.hold(folder)
      authority.decide(try XCTUnwrap(authority.requests.first?.id), decision)

      try await duringTheStart(of: pane, in: controller, folder: folder) {
        try replaceWithALink()
      }

      assertNeverStarted(controller, pane)

      try FileManager.default.removeItem(atPath: folder)
      try FileManager.default.moveItem(atPath: folder + "-moved", toPath: folder)
    }
  }

  /// Catches the same for a package, whose prompt named where the folder led.
  func testAPackagesFolderReplacedDuringTheStartStartsNothing() async throws {
    let runs = fixture.scratch.appendingPathComponent("runs")

    try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
    fixture.windows.driverRunsRoot = runs

    let package = try fixture.makePackage(extra: [#""role": "driver""#])
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try controller.declareExecDriver(
      try ExecDeclaration(
        package: package.path,
        arguments: ExecTestDriver.arguments("exit", type: SlidesFixture.typeID, ["0"]),
        directory: folder, environmentKeys: []), for: pane)
    await controller.runSettled(pane)
    await waitUntil("the launch reaches the panel") { !self.authority.requests.isEmpty }

    let request = try XCTUnwrap(authority.requests.first)

    XCTAssertEqual(request.launch.directory, folder)
    held.hold(folder)
    authority.decide(request.id, .allowOnce)

    try await duringTheStart(of: pane, in: controller, folder: folder) {
      try replaceWithALink()
    }

    assertNeverStarted(controller, pane)
  }

  /// Catches a grant that covers a launch by the path as written, so that a link pointed elsewhere
  /// takes the grant with it.
  func testAGrantCoversTheFolderItWasGivenForAndNotWhereALinkLeadsNow() async throws {
    let link = folder + "-link"
    let other = folder + "-other"

    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder)

    let (controller, pane) = try declared(in: link)

    await controller.runSettled(pane)

    let request = try XCTUnwrap(authority.requests.first)

    XCTAssertEqual(request.launch.directory, folder, "the prompt names another folder")

    authority.decide(request.id, .allowInPane)
    await waitUntil("the driver ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }

      return false
    }
    await controller.runSettled(pane)

    XCTAssertTrue(authority.requests.isEmpty, "the same folder was asked about again")
    await waitUntil("the driver ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }

      return false
    }

    try FileManager.default.removeItem(atPath: link)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: other)
    await controller.runSettled(pane)

    XCTAssertEqual(authority.requests.map(\.launch.directory), [other], "the grant moved")
  }

  /// A pane that connection 1 owns, with a driver that starts in the home folder and has not run.
  private func owned(covers: Bool, in directory: String? = nil) async throws -> (
    MainWindowController, NodeID, StandInAuthority, String
  ) {
    let authority = StandInAuthority()

    authority.covers = covers
    fixture.windows.controllerAuthority = authority

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    var exec: [String: Any] = [
      "argv": ExecTestDriver.arguments("exit", type: SlidesFixture.typeID, ["0"])
    ]

    exec["directory"] = directory

    let written = String(
      decoding: try JSONSerialization.data(withJSONObject: exec), as: UTF8.self)

    controller.enableRemoteControl(pane)

    let reply = try await fixture.scripting.requestLayout(
      anchor: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)),
      layout:
        #"{"split":"row","children":[{"pane-id":"\#(fixture.windows.paneIdentity(pane, in: controller.scriptWindowID))"},"#
        + #"{"open":"fixture-slides","control":"remote-controlled","exec":\#(written)}]}"#,
      caller: fixture.caller(controller, pane), stillAllowed: {})

    guard case .record(let fields) = reply, case .array(let panes)? = fields["panes"],
      case .record(let created)? = panes.last,
      let member = fixture.windows.pane(of: created["pane-id"])
    else {
      XCTFail("no new pane in \(reply)")

      throw ScriptCallError.failed("no new pane")
    }

    return (controller, member, authority, try XCTUnwrap(controller.execEnvironment?.home))
  }

  /// Catches a driver that starts after the controller's approval that covered it was taken back,
  /// by the approval alone or with the whole run.
  func testAControllerApprovalEndedDuringTheStartStartsNothing() async throws {
    for endsTheRun in [false, true] {
      let (controller, pane, host, home) = try await owned(covers: true)

      held.hold(home, after: 1)
      controller.runExecDriver(pane)

      try await duringTheStart(of: pane, in: controller, folder: home) {
        if endsTheRun {
          controller.controllerEnded(1)
        } else {
          host.covers = false
        }
      }

      assertNeverStarted(controller, pane)
      XCTAssertTrue(authority.requests.isEmpty)
    }
  }

  /// A pane that connection 1 owns, whose driver starts in the launch folder, covered by an
  /// approval that also holds a second folder on a slow drive. Its first lookup passes, and the one
  /// at the start waits.
  private func ownedWithASlowSecondFolder() async throws -> (
    MainWindowController, NodeID, StandInAuthority, String
  ) {
    let (controller, pane, host, _) = try await owned(covers: true, in: folder)
    let other = folder + "-slow"

    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    host.otherFolder = (other, held.resolving)

    return (controller, pane, host, other)
  }

  /// Catches a driver that starts in a folder replaced by a link while another approved folder was
  /// still being looked up.
  func testAFolderReplacedWhileAnotherApprovedFolderIsLookedUpStartsNothing() async throws {
    let (controller, pane, host, other) = try await ownedWithASlowSecondFolder()

    // The window keeps no strong reference to it.
    defer { withExtendedLifetime(host) {} }

    held.hold(other, after: 1)
    controller.runExecDriver(pane)

    try await duringTheStart(of: pane, in: controller, folder: other) {
      try replaceWithALink()
    }

    assertNeverStarted(controller, pane)
  }

  private func hostLaunch(_ directory: String) throws -> ControllerPermission {
    ControllerPermission(
      .hostLaunch(
        try HostLaunchScope(
          executable: "/usr/bin/true", directory: directory, environmentKeys: [])))
  }

  /// Catches a driver that starts after the approval was taken back, or lost a launch it held,
  /// while the launch folder was looked up for the last time.
  func testAnApprovalRevokedOrNarrowedDuringTheLastLookupStartsNothing() async throws {
    for narrows in [false, true] {
      let (controller, pane, host, other) = try await ownedWithASlowSecondFolder()
      let kept = try hostLaunch(folder)

      defer { withExtendedLifetime(host) {} }

      host.approval = [kept, try hostLaunch(other)]
      held.hold(folder, after: 1)
      controller.runExecDriver(pane)

      try await duringTheStart(of: pane, in: controller, folder: folder) {
        if narrows {
          host.approval = [kept]
        } else {
          host.covers = false
        }
      }

      assertNeverStarted(controller, pane)
      XCTAssertTrue(authority.requests.isEmpty)
    }
  }

  /// Catches a launch that starts on an approval judged while its folder led somewhere else.
  func testAFolderThatLedElsewhereWhenItWasJudgedIsNotCovered() async throws {
    let (controller, pane, host, _) = try await ownedWithASlowSecondFolder()

    defer { withExtendedLifetime(host) {} }

    host.judgedFolder = folder + "-elsewhere"
    controller.runExecDriver(pane)
    await waitUntil("the launch reaches the panel") { !self.authority.requests.isEmpty }

    assertNeverStarted(controller, pane)
  }

  /// Catches a launch that goes on to a prompt after the controller that staged it ended, and a
  /// lookup that keeps waiting for it.
  func testARunEndedDuringTheFirstLookupAsksNothing() async throws {
    let (controller, pane, _, home) = try await owned(covers: false)

    held.hold(home)
    controller.runExecDriver(pane)
    await waitUntil("the launch looks its folder up") { self.held.waiting.contains(home) }

    controller.controllerEnded(1)

    await waitUntil("the lookup is withdrawn") { self.held.withdrawn.contains(home) }
    held.answer(home)
    await controller.settleRun(pane)

    XCTAssertTrue(authority.requests.isEmpty)
    assertNeverStarted(controller, pane)
  }
}
