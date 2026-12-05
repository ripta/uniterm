import Darwin
import Foundation
import PaneModel
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// A connection whose pane moves to another window, through the real host and a real peer. The
/// window layer ends the controllers that act from the pane, then reports each session root ending
/// in the old window and starting in the new one under the same generation. The root that starts
/// again is the same process, so a binding that names only a root and a generation would hold
/// again in the new window. These cases prove that no order of those steps lets a connection that
/// acted in the old window act in the new one, and that a connection made afterwards binds there.
///
/// They stand in for the window layer with a fake that records the caller each call came from.
/// `PopOutHostWindowTests` proves that the real window layer takes the steps in the first order
/// against this host.
@MainActor
final class MovedPaneBindingTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!
  private var peers: [FramedSocket] = []

  private let pane = NodeID(rawValue: 1)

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
  }

  private func connect() async throws -> FramedSocket {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    try peer.send(ScriptHelperMessage.begin(name: "bash").frame())

    return peer
  }

  private func listWindows(_ peer: FramedSocket, id: UInt32) async throws -> ScriptResult {
    try peer.send(ScriptHelperMessage.request(id: id, call: .listWindows).frame())

    while true {
      if case .reply(let answered, let result) = try await ScriptFixtures.readMessage(peer),
        answered == id
      {
        return result
      }
    }
  }

  private func refusal(_ result: ScriptResult) -> String? {
    guard case .failure(.refused, let text) = result else { return nil }

    return text
  }

  /// The window layer's order: end the controllers that act from the pane, then end the root in the
  /// old window and start it in the new one.
  private func movePaneAsTheWindowLayerDoes(to destination: UInt64) {
    host.revokeControllers(host.controllers(actingFrom: 1, pane: pane))
    host.removeSessionRoot(TestSessionRoot.identity, window: 1, pane: pane)
    host.recordSessionRoot(
      TestSessionRoot.identity, sessionGeneration: 1, window: destination, pane: pane)
  }

  /// Catches a connection that outlives its pane's move. The connection acts from the pane in
  /// window 1. After the move its next call is refused as revoked, and it names no window. A
  /// connection made after the move acts from the pane in window 2, where the host knows only the
  /// pane's session root.
  func testAConnectionThatActedFromAMovedPaneIsRefusedAndANewOneBindsToTheNewWindow() async throws {
    let before = try await connect()

    _ = try await listWindows(before, id: 2)

    XCTAssertEqual(windows.callers.last?.window, 1)
    XCTAssertEqual(windows.callers.last?.pane, pane)

    movePaneAsTheWindowLayerDoes(to: 2)

    let refused = try await listWindows(before, id: 3)

    XCTAssertTrue(refusal(refused)?.contains("revoked") == true, "\(refused)")
    XCTAssertEqual(windows.callers.count, 1, "the refused call reached the window layer")

    let after = try await connect()
    let answered = try await listWindows(after, id: 2)

    guard case .ok = answered else { return XCTFail("a new connection was refused: \(answered)") }

    XCTAssertEqual(windows.callers.count, 2)
    XCTAssertEqual(windows.callers.last?.window, 2)
    XCTAssertEqual(windows.callers.last?.pane, pane)
  }

  /// Catches an order of the window layer's steps that lets the old connection back in. The root
  /// ends and starts again before any controller is revoked, which leaves the revoke with no
  /// connection to find in the old window. The old connection's next call is refused, and it never
  /// acts from the new window.
  func testNoOrderOfTheMoveLetsTheOldConnectionActInTheNewWindow() async throws {
    let before = try await connect()

    _ = try await listWindows(before, id: 2)

    XCTAssertEqual(windows.callers.count, 1)

    host.removeSessionRoot(TestSessionRoot.identity, window: 1, pane: pane)
    host.recordSessionRoot(TestSessionRoot.identity, sessionGeneration: 1, window: 2, pane: pane)
    host.revokeControllers(host.controllers(actingFrom: 1, pane: pane))

    let refused = try await listWindows(before, id: 3)

    guard case .failure = refused else {
      return XCTFail("the old connection acted after the move: \(refused)")
    }

    XCTAssertEqual(windows.callers.count, 1, "the old connection reached the window layer again")
  }
}
