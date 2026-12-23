import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

/// What the terminal publishes for the Pane Inspector, tab by tab.
@MainActor
final class TerminalInspectionTests: XCTestCase {
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  private func makeApplet() -> (TerminalApplet, FakeEngine) {
    let engine = FakeEngine()
    let applet = TerminalApplet(engine: engine, directories: .testing(home: NSHomeDirectory()))

    let host = RecordingHost()

    hosts.append(host)
    applet.host = host
    retained.append(applet)

    return (applet, engine)
  }

  private typealias Shown = [String: AppletInspectionField.Value]

  private func fields(_ applet: TerminalApplet, _ tab: AppletTabID) -> Shown {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections(of: tab) {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a tab that leaves out what the user came to see: the process, the directory the shell
  /// reported, the failed exit code, and the remote host. Each shows the raw value the tab holds.
  func testATabPublishesItsProcessDirectoryExitCodeAndRemoteHost() throws {
    let (applet, engine) = makeApplet()

    applet.start(origin: .user)

    let tab = applet.publishedTabs.selected
    let session = engine.sessions[0]

    var initial = fields(applet, tab)

    XCTAssertEqual(initial["pid"], AppletInspectionField.Value.none)
    XCTAssertEqual(
      initial["osc7"], AppletInspectionField.Value.none,
      "a launch directory showed as a shell report")
    XCTAssertNotEqual(initial["start-directory"], AppletInspectionField.Value.none)
    XCTAssertEqual(initial["exit-code"], AppletInspectionField.Value.none)
    XCTAssertEqual(initial["remote"], AppletInspectionField.Value.none)
    XCTAssertEqual(initial["waiting"], .flag(false))
    XCTAssertEqual(initial["exited"], .flag(false))

    session.onEvent?(
      .processStarted(TerminalProcessIdentity(pid: 4242, started: 9_000_001, sessionGeneration: 1)))
    session.onEvent?(.workingDirectoryChanged("/var/tmp"))
    session.finishCommand(exitCode: 3)
    applet.commandRefresh.flushNow()
    session.onEvent?(.remoteHostReported("server.example"))
    session.hasExited = true

    initial = fields(applet, tab)

    XCTAssertEqual(initial["pid"], .text("4242"))
    XCTAssertEqual(initial["started"], .text("9000001"))
    XCTAssertEqual(initial["osc7"], .text("/var/tmp"))
    XCTAssertEqual(initial["exit-code"], .text("3"))
    XCTAssertEqual(initial["remote"], .text("host: server.example"))
    XCTAssertEqual(initial["exited"], .flag(true))
    XCTAssertEqual(initial["owner"], AppletInspectionField.Value.none)

    session.finishCommand(exitCode: 0)
    applet.commandRefresh.flushNow()

    XCTAssertEqual(fields(applet, tab)["exit-code"], AppletInspectionField.Value.none)
  }

  /// Catches a client marker that never shows, and a grant that the panel cannot name.
  func testARemoteClientAndTheOwningGrantShow() async throws {
    let (applet, engine) = makeApplet()
    var found: [@Sendable (String) -> Void] = []

    applet.makeRemoteWatcher = { _, report in
      found.append(report)

      return NoWatcher()
    }

    applet.start(origin: .user)

    let tab = applet.publishedTabs.selected

    engine.sessions[0].onEvent?(
      .processStarted(TerminalProcessIdentity(pid: getpid(), started: 1, sessionGeneration: 1)))

    let report = try XCTUnwrap(found.first)

    report("ssh")
    await Task.yield()
    await Task.yield()

    applet.tabOwners[tab] = AppletCaller(grant: "grant-7")

    let shown = fields(applet, tab)

    XCTAssertEqual(shown["remote"], .text("client: ssh"))
    XCTAssertEqual(shown["owner"], .text("grant-7"))
  }

  /// Catches a pane-level section that is missing the mode.
  func testThePaneSectionNamesTheMode() throws {
    let (applet, _) = makeApplet()

    let section = try XCTUnwrap(applet.inspectionSections().first)

    XCTAssertEqual(section.fields.map(\.id), ["mode"])
    XCTAssertEqual(section.fields[0].value, .text("shell"))
  }

  /// Catches a lookup that traps or invents data for a tab it does not hold: an ID no applet
  /// issued, and the ID of a tab that closed.
  func testAnUnknownOrClosedTabAnswersNothing() async throws {
    let (applet, _) = makeApplet()

    applet.start(origin: .user)

    let second = try XCTUnwrap(applet.openResolvedTab())

    await applet.settleStarts()

    XCTAssertFalse(applet.inspectionSections(of: second).isEmpty)
    XCTAssertEqual(applet.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])

    _ = await applet.closeTabs(ids: [second])

    XCTAssertEqual(applet.inspectionSections(of: second), [])
  }

  /// Catches a read that does work: it starts no session, and a tab that waits for its directory
  /// still waits, with the directory check unanswered. Two reads of an unchanged tab are equal, so
  /// the poll redraws nothing.
  func testReadingStartsNothingAndIsStable() async throws {
    let gate = DirectoryGate()
    let engine = FakeEngine()
    let applet = TerminalApplet(
      engine: engine, start: .held("/synthetic/held"),
      directories: gate.resolver(home: "/synthetic/home"))

    let host = RecordingHost()

    hosts.append(host)
    applet.host = host
    retained.append(applet)

    let tab = applet.publishedTabs.selected
    let first = applet.inspectionSections(of: tab)
    let second = applet.inspectionSections(of: tab)

    XCTAssertEqual(first, second)
    XCTAssertEqual(fields(applet, tab)["waiting"], .flag(true))
    XCTAssertEqual(fields(applet, tab)["osc7"], AppletInspectionField.Value.none)
    XCTAssertTrue(engine.sessions.isEmpty, "a read started a session")
  }
}

private final class NoWatcher: RemoteClientWatching, Sendable {
  func stop() {}
}
