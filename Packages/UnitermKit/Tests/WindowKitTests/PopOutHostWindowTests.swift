import AppKit
import AppletKit
import Darwin
import PaneModel
import ScriptHost
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptWire
@testable import WindowKit

/// A pane that pops out, through the real window layer and the real host. A raw peer, which is the
/// test process, runs in the pane's session and calls over the socket. The window layer reports the
/// session to the host as the app does, and the host is its controller authority.
///
/// These prove that the order the window layer takes its steps in, and the host's answers to each
/// of them, leave no connection acting from the pane that moved. They cannot prove the order of the
/// steps against every possible host, which `MovedPaneBindingTests` covers for the host alone.
@MainActor
final class PopOutHostWindowTests: XCTestCase {
  private var fixture: ScriptingFixture!
  private var host: ScriptHost!
  private var directory: URL!
  private var peers: [FramedSocket] = []

  override func setUp() async throws {
    fixture = ScriptingFixture()
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8))", isDirectory: true)

    let center = StatusCenter()

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: fixture.scripting)
    host.start()

    fixture.windows.controllerAuthority = host
    fixture.windows.wireSessionReporting(
      onStarted: { [weak host] window, pane, _, pid, started, generation in
        host?.recordSessionRoot(
          ProcessIdentity(pid: pid, started: started), sessionGeneration: generation,
          window: window, pane: pane)
      },
      onEnded: { [weak host] window, pane, _, pid, started in
        host?.removeSessionRoot(
          ProcessIdentity(pid: pid, started: started), window: window, pane: pane)
      },
      onWindowClosed: { [weak host] window in host?.windowClosed(window) },
      onPaneMoved: { [weak host] source, pane, destination in
        host?.paneMoved(from: source, pane: pane, to: destination)
      })
  }

  override func tearDown() async throws {
    for peer in peers { peer.shutdownAndClose() }

    host.stop()
    fixture.cleanUp()
    try? FileManager.default.removeItem(at: directory)

    fixture = nil
    host = nil
  }

  private func connect() async throws -> FramedSocket {
    let socket = try UnixSocket.connect(path: host.instanceAddress)
    var timeout = timeval(tv_sec: 10, tv_usec: 0)

    _ = setsockopt(
      socket.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
      socklen_t(MemoryLayout<timeval>.size))

    peers.append(socket)

    try socket.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    _ = try await read(socket)
    try socket.send(ScriptHelperMessage.begin(name: "bash").frame())

    return socket
  }

  private func read(_ socket: FramedSocket) async throws -> ScriptAppMessage {
    try await Task.detached {
      let frame = try socket.readFrame(limit: ScriptAppMessage.bodyLimit(type:))

      return try ScriptAppMessage.decode(type: frame.type, body: frame.body)
    }.value
  }

  private func listWindows(_ socket: FramedSocket, id: UInt32) async throws -> ScriptResult {
    try socket.send(ScriptHelperMessage.request(id: id, call: .listWindows).frame())

    while true {
      if case .reply(let answered, let result) = try await read(socket), answered == id {
        return result
      }
    }
  }

  /// Catches a pop out that leaves a connection acting from the pane that moved, and a host that
  /// cannot tell the new window's connection from the old one. A program runs in a pane's session
  /// and acts from it. After the pane pops out, its next call is refused as revoked, and nothing
  /// acts from the pane in either window. A connection made afterwards acts from the pane in its
  /// new window.
  func testAProgramInAPoppedOutPaneIsRefusedAndANewOneActsFromTheNewWindow() async throws {
    let (source, _) = try fixture.openWindow()
    let moved = FakeApplet()
    let pane = try source.paneArea.split(source.focusedPane, .row, adding: moved)
    let root = TestSessionRoot.identity

    try XCTUnwrap(moved.host).applet(
      moved, sessionStarted: AppletTabID.make(), pid: root.pid, started: root.started,
      generation: 1)

    let before = try await connect()
    let first = try await listWindows(before, id: 1)

    guard case .ok = first else { return XCTFail("the program was refused in its own pane") }

    let oldConnection = try XCTUnwrap(
      host.controllers(actingFrom: source.scriptWindowID, pane: pane).first)

    source.popOutPane(pane)

    let destination = try XCTUnwrap(fixture.windows.controllers.last)

    XCTAssertFalse(destination === source)
    XCTAssertEqual(host.controllers(actingFrom: source.scriptWindowID, pane: pane), [])
    XCTAssertEqual(host.controllers(actingFrom: destination.scriptWindowID, pane: pane), [])

    let refused = try await listWindows(before, id: 2)

    guard case .failure(.refused, let text) = refused else {
      return XCTFail("the old connection acted after the pop out: \(refused)")
    }

    XCTAssertTrue(text.contains("revoked"), text)

    let after = try await connect()
    let answered = try await listWindows(after, id: 1)

    guard case .ok = answered else { return XCTFail("a new connection was refused: \(answered)") }

    let fresh = try XCTUnwrap(
      host.controllers(actingFrom: destination.scriptWindowID, pane: pane).first)

    XCTAssertNotEqual(fresh, oldConnection)
    XCTAssertEqual(destination.control(of: pane).access, .disconnected)
    XCTAssertEqual(host.controllers(actingFrom: source.scriptWindowID, pane: pane), [])
  }
}
