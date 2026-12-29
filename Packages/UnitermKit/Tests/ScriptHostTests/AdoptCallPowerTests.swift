import ControllerPackage
import Darwin
import Foundation
import PaneModel
import ProcessInspection
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// The adopt call at the call boundary. A raw peer sends it to a host whose window layer is a
/// recorder, so these prove who is refused, who is asked first, and which run counts as verified.
/// They cannot prove what the window does with a call that gets through, which the window layer's
/// own tests prove.
@MainActor
final class AdoptCallPowerTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!
  private var peers: [FramedSocket] = []

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    windows = FakeWindowAPI()

    let center = StatusCenter()

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: windows, reaper: .inert)
    host.start()

    recordTestProcessAsSessionRoot(host)
  }

  override func tearDown() async throws {
    for peer in peers { peer.shutdownAndClose() }

    host.stop()
    try? FileManager.default.removeItem(at: directory)

    // XCTest keeps each test case to the end of the run, and its sockets with it.
    peers = []
    host = nil
  }

  private func connect() async throws -> (peer: FramedSocket, connection: UInt64) {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    try peer.send(ScriptHelperMessage.begin(name: "bash").frame())
    _ = try await call(peer, 1, .postStatus(level: .info, text: "begin"))

    let connection = try XCTUnwrap(host.controllers(actingFrom: 1, pane: NodeID(rawValue: 1)).first)

    return (peer, connection)
  }

  private func admit(
    _ connection: UInt64, direct: Bool = false, scopes: Set<ControllerPermission>,
    standing: Set<ControllerPermission> = []
  ) throws {
    let found = try XCTUnwrap(host.listener.findConnection(connection))
    let token = try XCTUnwrap(found.peer.token)

    var run = ControllerRun(
      identity: ControllerIdentity(
        controllerID: "present.janet", version: "version", keyFingerprint: nil, artifact: .file),
      name: "Present", entryKind: .janet, entryPath: "main.janet", scopes: scopes,
      approval: .session, standing: standing, pid: getpid(), generation: token.pidVersion,
      connection: connection, sourceRoot: TestSessionRoot.identity, window: 1,
      pane: NodeID(rawValue: 1), snapshot: directory)

    run.isDirectClient = direct
    host.controllerRuns[connection] = run
  }

  private func call(_ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall) async throws
    -> ScriptResult
  {
    try peer.send(ScriptHelperMessage.request(id: id, call: call).frame())

    return try await reply(peer, id)
  }

  private func reply(_ peer: FramedSocket, _ id: UInt32) async throws -> ScriptResult {
    while true {
      if case .reply(let answered, let result) = try await ScriptFixtures.readMessage(peer),
        answered == id
      {
        return result
      }
    }
  }

  /// Catches an adopt call that reaches the window layer from a run that never declared
  /// pane-control. The refusal names the permission and the declaration, and nothing is looked up.
  func testAnUndeclaredPaneControlRunIsRefusedBeforeAnyLookup() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, scopes: [.clipboardRead])

    let result = try await call(peer, 2, .adoptGroup)

    guard case .failure(.refused, let text) = result else { return XCTFail("\(result)") }

    XCTAssertTrue(text.contains("did not declare pane-control"), text)
    XCTAssertTrue(windows.calls.isEmpty, "the refused call reached the window layer")
  }

  /// Catches an adopt call that skips the approval pane-control still needs. A run that declared it
  /// and holds it only once asks first, and the window layer sees nothing until the user answers.
  func testAPaneControlApprovalIsAnsweredBeforeTheAdoptionIsLookedUp() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, scopes: [.paneControl])
    windows.adoption = .record(["outcome": .string("none-waiting")])

    try peer.send(ScriptHelperMessage.request(id: 2, call: .adoptGroup).frame())

    for _ in 0..<500 where host.permissionRequests.rows.isEmpty { await Task.yield() }

    let row = try XCTUnwrap(host.permissionRequests.rows.first)

    XCTAssertTrue(windows.calls.isEmpty, "the window layer saw the call before the answer")

    host.permissionRequests.decide(row.id, .allowOnce)

    guard case .ok = try await reply(peer, 2) else { return XCTFail("the call did not run") }

    XCTAssertEqual(windows.calls, [.adoptGroup])
  }

  /// Catches a direct client that counts as a verified run. A program that talks to the socket
  /// directly has no verified selector, so the facts the window reads are nil for it.
  func testADirectClientHasNoVerifiedRun() async throws {
    let (_, connection) = try await connect()

    try admit(connection, scopes: [.paneControl])

    XCTAssertEqual(host.verifiedRun(of: connection)?.identity.controllerID, "present.janet")

    try admit(connection, direct: true, scopes: [.paneControl])

    XCTAssertNil(host.verifiedRun(of: connection))
  }
}
