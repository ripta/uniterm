import ControllerPackage
import Darwin
import Foundation
import PaneModel
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// The menu bar calls at the call boundary: who is refused, what a refusal says, and what ends an
/// icon. A raw peer sends each call to a host whose menu bar is a recorder, so these prove the
/// host's rules and not what a real status item draws, which the UI tests capture.
@MainActor
final class MenuBarCallTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var presenter = RecordingMenuBar()
  private var timer = ManualTimer()
  private var peers: [FramedSocket] = []
  private var hidden: [String] = []

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    presenter = RecordingMenuBar()
    timer = ManualTimer()
    hidden = []

    let center = StatusCenter()

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: FakeWindowAPI(),
      reaper: .inert)
    host.installMenuBar(presenter: presenter, timer: { [unowned self] in timer.schedule($0, $1) })
    host.onMenuBarIconHidden = { [unowned self] in hidden.append($0) }
    host.start()

    recordTestProcessAsSessionRoot(host)
  }

  override func tearDown() async throws {
    for peer in peers { peer.shutdownAndClose() }

    host.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: Helpers

  private func connect() async throws -> (peer: FramedSocket, connection: UInt64) {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    try peer.send(ScriptHelperMessage.begin(name: "bash").frame())
    _ = try await call(peer, 1, .postStatus(level: .info, text: "begin"))

    let connection = try XCTUnwrap(host.controllers(actingFrom: 1, pane: NodeID(rawValue: 1)).first)

    return (peer, connection)
  }

  private func admit(
    _ connection: UInt64, artifact: ControllerArtifact = .file, direct: Bool = false,
    scopes: Set<ControllerPermission> = [.menuBar],
    standing: Set<ControllerPermission> = [.menuBar],
    windowless: Bool = false
  ) throws {
    let found = try XCTUnwrap(host.listener.findConnection(connection))
    let token = try XCTUnwrap(found.peer.token)

    var run = ControllerRun(
      identity: ControllerIdentity(
        controllerID: "watcher.janet", version: "version", keyFingerprint: nil, artifact: artifact),
      name: "Watcher", entryKind: .janet, entryPath: "main.janet", scopes: scopes,
      approval: .session, standing: standing, pid: getpid(), generation: token.pidVersion,
      connection: connection, sourceRoot: windowless ? nil : TestSessionRoot.identity,
      window: windowless ? nil : 1, pane: windowless ? nil : NodeID(rawValue: 1),
      snapshot: directory)

    run.isDirectClient = direct

    if windowless { found.unbind() }

    host.controllerRuns[connection] = run
  }

  private func call(_ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall) async throws
    -> ScriptResult
  {
    try peer.send(ScriptHelperMessage.request(id: id, call: call).frame())

    while true {
      if case .reply(let answered, let result) = try await ScriptFixtures.readMessage(peer),
        answered == id
      {
        return result
      }
    }
  }

  private func refusal(_ result: ScriptResult) -> String? {
    if case .failure(.refused, let text) = result { return text }

    return nil
  }

  private func isOK(_ result: ScriptResult) -> Bool {
    if case .ok = result { return true }

    return false
  }

  private func assertOK(
    _ peer: FramedSocket, _ id: UInt32, _ request: ScriptCall, line: UInt = #line
  ) async throws {
    let result = try await call(peer, id, request)

    XCTAssertTrue(isOK(result), "\(result)", line: line)
  }

  private func refused(_ peer: FramedSocket, _ id: UInt32, _ request: ScriptCall) async throws
    -> String?
  {
    refusal(try await call(peer, id, request))
  }

  private let hammer = ScriptCall.setMenuBarIcon(symbol: "hammer", tint: nil)

  // MARK: Refusals

  /// Catches a caller with no declared run that gets an icon, and an error that does not say what
  /// to declare. Nothing reaches the menu bar.
  func testACallerWithNoDeclaredRunIsRefusedAndTheErrorSaysToDeclareMenuBar() async throws {
    let (peer, _) = try await connect()
    let result = try await call(peer, 10, hammer)

    XCTAssertEqual(
      refusal(result),
      "Only an approved script file that declares :menu-bar can use the menu bar. Declare "
        + "{:kind :menu-bar} in its (declare-permissions ...) form.")
    XCTAssertTrue(presenter.events.isEmpty)
  }

  /// Catches a declared run that holds other powers and gets an icon. Pane control gives no leave
  /// to use the menu bar, and the error names the missing kind.
  func testARunThatDeclaredOtherPowersIsRefusedAndTheErrorNamesTheKind() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, scopes: [.paneControl], standing: [.paneControl])

    let result = try await call(peer, 10, hammer)

    XCTAssertEqual(
      refusal(result),
      "This script did not declare menu-bar in its (declare-permissions ...) form, so it cannot "
        + "show a menu bar icon.")
    XCTAssertTrue(presenter.events.isEmpty)
  }

  /// Catches a direct client or a controller package that reaches the menu bar with a scope that
  /// names it. Neither is a script file, and the error says that kind of program cannot use the
  /// menu bar yet.
  func testADirectClientAndAPackageCannotUseTheMenuBarYet() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, direct: true)

    let program = try await refused(peer, 10, hammer)

    XCTAssertEqual(
      program,
      "This program cannot use the menu bar yet. Only a script file can.")

    try admit(connection, artifact: .package)

    let controller = try await refused(peer, 11, hammer)

    XCTAssertEqual(
      controller,
      "This controller cannot use the menu bar yet. Only a script file can.")
    XCTAssertTrue(presenter.events.isEmpty)
  }

  /// Catches a declared file that needs pane control for its icon. It holds only the menu bar, and
  /// its call goes through, naming the controller in text uniterm draws.
  func testAFileThatHoldsOnlyMenuBarShowsAnIconNamedByItsKindAndId() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    let result = try await call(peer, 10, .setMenuBarIcon(symbol: "hammer", tint: "red"))

    XCTAssertTrue(isOK(result), "\(result)")

    guard case .show(let icon, let state, let label)? = presenter.events.first else {
      return XCTFail("nothing was shown: \(presenter.events)")
    }

    XCTAssertEqual(icon, connection)
    XCTAssertEqual(state, MenuBarIconState(symbol: "hammer", tint: .red))
    XCTAssertTrue(
      label.hasPrefix("bash, declared file watcher.janet (PID \(getpid()))"), label)
  }

  /// Catches a run with no window that gets no icon, and a header that names its unverified claim
  /// alone. The label reads as pane chrome names a windowless declared run.
  func testARunWithNoWindowShowsItsIconAndIsNamedAsExternal() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, windowless: true)

    let result = try await call(peer, 10, hammer)

    XCTAssertTrue(isOK(result), "\(result)")

    guard case .show(_, _, let label)? = presenter.events.first else {
      return XCTFail("nothing was shown: \(presenter.events)")
    }

    XCTAssertEqual(
      label, "Watcher, external declared file watcher.janet (PID \(getpid()))")
  }

  /// Catches a tint that is not one of the named colors reaching the menu bar, and an icon changed
  /// by a refused call. The error names the tint and lists the ones that exist.
  func testATintThatIsNotNamedIsRefusedAndTheIconStaysAsItWas() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    try await assertOK(peer, 10, hammer)

    let result = try await call(peer, 11, .setMenuBarIcon(symbol: "hammer", tint: "magenta"))

    guard case .failure(.badArgument, let text) = result else {
      return XCTFail("a bad tint was not refused: \(result)")
    }

    XCTAssertTrue(text.contains(":magenta"), text)
    XCTAssertTrue(text.contains(":red, :orange, :yellow, :green, :blue, :purple"), text)
    XCTAssertEqual(presenter.shows.count, 1)
    XCTAssertEqual(host.menuBar?.appliedState(of: connection)?.tint, nil)
  }

  /// Catches a symbol the macOS lacks that is accepted, and an error that does not name it.
  func testASymbolTheSystemLacksIsRefusedByName() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    let result = try await call(peer, 10, .setMenuBarIcon(symbol: "not.a.symbol", tint: nil))

    guard case .failure(.badArgument, let text) = result else {
      return XCTFail("a missing symbol was not refused: \(result)")
    }

    XCTAssertTrue(text.contains("not.a.symbol"), text)
    XCTAssertTrue(presenter.events.isEmpty)
  }

  /// Catches a declared run that shows an icon before the user's answer stands. It asks, as any
  /// declared power does, and the icon waits.
  func testADeclaredRunThatDoesNotYetHoldTheKindAsksBeforeAnyIcon() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, standing: [])

    try peer.send(ScriptHelperMessage.request(id: 10, call: hammer).frame())

    expect(await waitUntil { !self.host.permissionRequests.rows.isEmpty }, "the call did not ask")

    XCTAssertEqual(
      host.permissionRequests.rows.first?.title,
      "Show an icon and a drop-down in the menu bar, over every app")
    XCTAssertTrue(presenter.events.isEmpty)
  }

  /// Catches a removal that errors when no icon is up, and one that reports the wrong outcome.
  func testRemovingAnIconReportsWhetherOneWasUp() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    guard case .ok(let none) = try await call(peer, 10, .removeMenuBarIcon) else {
      return XCTFail("a removal with no icon failed")
    }

    XCTAssertEqual(try ScriptValue.decode(none), .record(["outcome": .string("none")]))

    try await assertOK(peer, 11, hammer)

    guard case .ok(let removed) = try await call(peer, 12, .removeMenuBarIcon) else {
      return XCTFail("a removal failed")
    }

    XCTAssertEqual(try ScriptValue.decode(removed), .record(["outcome": .string("removed")]))
    XCTAssertEqual(presenter.events.last, .remove(connection))
  }

  // MARK: Lifetime

  /// Catches an icon that outlasts a revocation, and a change that arrives after it that does
  /// anything. The change is refused and the menu bar sees nothing.
  func testRevokingTheRunRemovesTheIconAndALaterChangeDoesNothing() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    try await assertOK(peer, 10, hammer)

    host.revokeControllers([connection])

    XCTAssertEqual(presenter.events.last, .remove(connection))
    XCTAssertFalse(host.menuBar?.hasIcon(connection) == true)

    let events = presenter.events.count
    let result = try await call(peer, 11, .setMenuBarIcon(symbol: "bolt", tint: nil))

    XCTAssertNotNil(refusal(result))
    XCTAssertEqual(presenter.events.count, events, "a change after revocation reached the bar")
  }

  /// Catches an icon that stays when the run's connection closes, which is how a run ends.
  func testClosingTheConnectionRemovesTheIcon() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    try await assertOK(peer, 10, hammer)

    peer.shutdownAndClose()
    peers.removeAll()

    expect(
      await waitUntil { self.presenter.events.last == .remove(connection) },
      "the icon stayed after the connection closed")
  }

  /// Catches an icon that survives its tab run's broken link, and a later call that puts one back
  /// with no new approval. The icon goes at once. The run is external from there, and its calls are
  /// refused until the user approves it again. A put-up after that approval shows an icon, so the
  /// run shows none until it puts one up again.
  func testABrokenLinkRemovesTheIconAndTheRunShowsNoneUntilItPutsOneUpAgain() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    try await assertOK(peer, 10, hammer)
    XCTAssertEqual(host.menuBar?.hasIcon(connection), true)

    let found = try XCTUnwrap(host.listener.findConnection(connection))

    host.linkBroken(found)

    XCTAssertEqual(presenter.events.last, .remove(connection))
    XCTAssertEqual(host.menuBar?.hasIcon(connection), false)

    let events = presenter.events.count
    let refused = try await call(peer, 11, .setMenuBarIcon(symbol: "bolt", tint: nil))

    XCTAssertNotNil(refusal(refused), "an unapproved run put an icon up: \(refused)")
    XCTAssertEqual(presenter.events.count, events)

    try admit(connection, windowless: true)

    try await assertOK(peer, 12, .setMenuBarIcon(symbol: "bolt", tint: nil))

    XCTAssertEqual(host.menuBar?.appliedState(of: connection)?.symbol, "bolt")
    XCTAssertEqual(presenter.events.count, events + 1)
  }

  /// Catches an icon of a run whose window closes. A run with a window ends with it, whichever
  /// way the host learns of the close.
  func testClosingTheSourceWindowRemovesTheIcon() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    try await assertOK(peer, 10, hammer)

    host.windowClosed(1)

    XCTAssertEqual(presenter.events.last, .remove(connection))
    XCTAssertEqual(host.menuBar?.hasIcon(connection), false)

    let after = try await call(peer, 11, .setMenuBarIcon(symbol: "bolt", tint: nil))

    XCTAssertNotNil(refusal(after), "a change after the window closed went through")
    XCTAssertEqual(presenter.events.last, .remove(connection))
  }

  /// Catches a held state that applies after the run ended. The timer is left with nothing to do.
  func testAHeldStateIsDroppedWhenTheRunEnds() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    let symbols = ["bolt", "star", "bolt", "star", "bolt", "star", "bolt"]

    for (index, symbol) in symbols.enumerated() {
      try await assertOK(peer, UInt32(10 + index), .setMenuBarIcon(symbol: symbol, tint: nil))
    }

    XCTAssertNotNil(host.menuBar?.heldState(of: connection))

    host.revokeControllers([connection])

    XCTAssertNil(host.menuBar?.heldState(of: connection))
    XCTAssertNil(timer.pending)
  }

  // MARK: Hidden icons

  /// Catches a hide report that names no controller, or one that never reaches the status line.
  func testAHiddenIconIsReportedByTheControllersName() async throws {
    let (peer, connection) = try await connect()

    try admit(connection)

    try await assertOK(peer, 10, hammer)

    presenter.onHidden?(connection)

    XCTAssertEqual(hidden, ["bash, declared file watcher.janet (PID \(getpid()))"])
  }
}
