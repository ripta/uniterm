import AppKit
import AppletFixtures
import AppletKit
import ExecDriver
import ExecTestSupport
import PaneModel
import XCTest

@testable import WindowKit

/// A pane that keeps every grant its commands came under, and every grant the host said ended. It
/// takes the powered fixture's type and schema, so a driver may run in it and command it.
@MainActor
private final class GrantRecorder: Applet, AppletCommandHandling {
  let typeID = PoweredFixture.typeID
  let view = NSView()
  let title = "Grant recorder"
  let segments: [AppletSegment] = []
  let isRunningSomething = false
  weak var host: (any AppletHost)?
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Grant recorder"))
  let events = AppletEventOutlet()

  private(set) var callers: [AppletCaller?] = []
  private(set) var ended: [AppletCaller] = []
  private(set) var revoked: [AppletCaller] = []

  var commandSchema: AppletCommandSchema { PoweredFixture.schema }

  func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    callers.append(command.caller)
    return .immediate(.object([:]))
  }

  func grantDidEnd(_ caller: AppletCaller) {
    ended.append(caller)
  }

  func driverWasRevoked(_ caller: AppletCaller) {
    revoked.append(caller)
  }

  func start(origin: StartOrigin) {}
  func close() { events.close() }
  func focus() {}

  func describe() -> AppletDescription {
    AppletDescription(type: typeID, version: 1, payload: .object([:]))
  }
}

/// A driver run is a grant. An applet that keeps state for a program keys it by the grant, such as
/// a canvas that knows which run drew its scene, so a later run must never come under an earlier
/// run's grant. A real driver process runs in the pane.
///
/// These prove that each Run and each Restart commands the driver's own pane under a grant no
/// earlier run held, and that the pane hears the end of each run's grant. They cannot prove that
/// a script's rerun is a new connection; `ScriptListenerTests` proves that.
@MainActor
final class ExecRunGrantTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what)", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func hasEnded(_ controller: MainWindowController, _ pane: NodeID) -> Bool {
    if case .ended? = controller.execAttachments[pane]?.state { return true }
    return false
  }

  /// Catches a driver whose commands to its own pane carry one grant for every run of the pane, so
  /// a pane takes a Restart for the run that drew before it, and a run that ended for one still
  /// live. Each run commands its pane under its own grant, and the pane hears that grant end when
  /// the run ends.
  func testEachRunAndRestartCommandsItsOwnPaneUnderANewGrantThatEndsWithTheRun() async throws {
    let fixture = try makeFixture()
    let recorder = GrantRecorder()

    fixture.nextApplet = { recorder }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    XCTAssertTrue(controller.paneArea.applet(for: pane) === recorder)

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "script", type: PoweredFixture.typeID, [#"{"name":"free","arguments":{}}"#]),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the first run commands its pane") { recorder.callers.count == 1 }

    let first = try XCTUnwrap(recorder.callers.first ?? nil)

    controller.execAttachments[pane]?.channel?.close()

    await waitUntil("the first run ends") { self.hasEnded(controller, pane) }

    XCTAssertTrue(recorder.ended.contains(first), "the pane never heard the first run's grant end")

    await controller.runSettled(pane)

    XCTAssertTrue(authority.requests.isEmpty, "the pane grant asked again")

    await waitUntil("the restarted run commands its pane") { recorder.callers.count == 2 }

    let second = try XCTUnwrap(recorder.callers.last ?? nil)

    XCTAssertNotEqual(second, first, "the restarted run came under the first run's grant")
    XCTAssertFalse(recorder.ended.contains(second), "the live run's grant was reported ended")

    controller.execAttachments[pane]?.channel?.close()

    await waitUntil("the second run ends") { self.hasEnded(controller, pane) }

    XCTAssertTrue(
      recorder.ended.contains(second), "the pane never heard the second run's grant end")
  }

  /// Catches a new declaration in the same pane that starts its run count again and so reuses a
  /// grant an earlier declaration's run held. The grant is named after the run's owner, which the
  /// window issues once app-wide.
  func testARunOfANewDeclarationInTheSamePaneComesUnderANewGrant() async throws {
    let fixture = try makeFixture()
    let recorder = GrantRecorder()

    fixture.nextApplet = { recorder }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "script", type: PoweredFixture.typeID, [#"{"name":"free","arguments":{}}"#]),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the first run commands its pane") { recorder.callers.count == 1 }

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    await waitUntil("the new declaration's run commands its pane") { recorder.callers.count == 2 }

    XCTAssertNotEqual(recorder.callers[0], recorder.callers[1])

    let first = try XCTUnwrap(recorder.callers[0])

    XCTAssertTrue(
      recorder.ended.contains(first),
      "the run the new declaration stopped never reported its grant ended")
  }

  /// Catches a revoke that reports the run's own-pane grant ended while the run keeps the pane.
  /// That would end what every applet keeps for the run, such as a browser's injections and saves,
  /// though the driver goes on driving. The pane hears the revoke apart from a grant's end, and no
  /// grant end. The host sends the revoke on the run's owner, whatever pane the user revoked it
  /// from, so this own-pane revoke proves the case from another pane too.
  func testARevokeTellsTheOwnPaneOfTheRevokeAndEndsNoGrant() async throws {
    let fixture = try makeFixture()
    let recorder = GrantRecorder()

    fixture.nextApplet = { recorder }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "script", type: PoweredFixture.typeID, [#"{"name":"free","arguments":{}}"#]),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the run commands its pane") { recorder.callers.count == 1 }

    let grant = try XCTUnwrap(recorder.callers[0])

    controller.execAttachments[pane]?.capturePower = true
    controller.revokeController(pane)

    XCTAssertEqual(recorder.revoked, [grant], "the pane never heard of the revoke")
    XCTAssertFalse(recorder.ended.contains(grant), "the revoke ended the live run's own grant")
    XCTAssertEqual(
      controller.execAttachments[pane]?.ownGrant, grant, "the revoked run lost its own pane")
  }
}
