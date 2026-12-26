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

/// The three screen powers at the call boundary: hiding panes, opening a window, and moving the
/// source window. A raw peer sends each call to a host whose window layer is a recorder, so these
/// prove who is refused, who is asked, and what the user reads. They cannot prove what a real
/// window does with a call that gets through, which the window layer's own tests prove.
@MainActor
final class ScreenPowerTests: XCTestCase {
  private struct Screen {
    let call: ScriptCall
    let power: ControllerPermission
    let kind: String
    let verb: String
    let display: String
  }

  private let screen = [
    Screen(
      call: .zoomPane(pane: .place("p:2")), power: .paneZoom, kind: "pane-zoom",
      verb: "hide other panes", display: "Hide your other panes in the windows it controls"),
    Screen(
      call: .unzoomPane(pane: .place("p:2")), power: .paneZoom, kind: "pane-zoom",
      verb: "hide other panes", display: "Hide your other panes in the windows it controls"),
    Screen(
      call: .openWindow(layout: #"{"open":"terminal"}"#), power: .windowOpen, kind: "window-open",
      verb: "open a window", display: "Open one window of its own, holding only panes it opens"),
    Screen(
      call: .placeWindow, power: .windowPlacement, kind: "window-placement",
      verb: "move the source window",
      display: "Move your window, which holds your own panes, to another display"),
  ]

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
  }

  /// Catches a window whose folder lookups go on once the program that asked for it has lost its
  /// authority. A fixture script cannot stand in, since it holds no power to open a window.
  func testAWindowThatWaitsIsWithdrawnWithItsAuthority() async throws {
    windows.holdsCalls = true

    let held = expectation(description: "the call waits")
    let withdrawn = expectation(description: "the call is withdrawn")
    windows.onHeld = { held.fulfill() }
    windows.onWithdrawn = { withdrawn.fulfill() }

    let (peer, connection) = try await connect()

    try admit(
      connection, artifact: .file, scopes: [.windowOpen],
      standing: [.windowOpen])
    try send(peer, 2, .openWindow(layout: #"{"open":"terminal"}"#))

    await fulfillment(of: [held], timeout: 10)

    host.revokeControllers(host.controllers(actingIn: 1))

    await fulfillment(of: [withdrawn], timeout: 10)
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

  /// Admits the connection as a run that declared `scopes` and holds `standing`.
  private func admit(
    _ connection: UInt64, artifact: ControllerArtifact, direct: Bool = false,
    scopes: Set<ControllerPermission>, standing: Set<ControllerPermission> = []
  ) throws {
    let found = try XCTUnwrap(host.listener.findConnection(connection))
    let token = try XCTUnwrap(found.peer.token)

    var run = ControllerRun(
      identity: ControllerIdentity(
        controllerID: "screen.janet", version: "version", keyFingerprint: nil, artifact: artifact),
      name: "Screen", entryKind: .janet, entryPath: "main.janet", scopes: scopes,
      approval: .session, standing: standing, pid: getpid(), generation: token.pidVersion,
      connection: connection, sourceRoot: TestSessionRoot.identity, window: 1,
      pane: NodeID(rawValue: 1), snapshot: directory)

    run.isDirectClient = direct
    host.controllerRuns[connection] = run
  }

  private func send(_ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall) throws {
    try peer.send(ScriptHelperMessage.request(id: id, call: call).frame())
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

  private func call(_ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall) async throws
    -> ScriptResult
  {
    try send(peer, id, call)

    return try await reply(peer, id)
  }

  private func refusal(_ result: ScriptResult) -> String? {
    if case .failure(.refused, let text) = result { return text }

    return nil
  }

  /// The calls that reached the window layer, oldest first.
  private var reached: [ScriptCall] { windows.calls }

  // MARK: Refusals

  /// Catches a screen call that an ordinary script, or a program that only talks to the socket,
  /// can make. These powers belong to an approved script file alone, so neither is asked about, and
  /// neither reaches the window layer. The refusal names the power.
  func testAScriptThatIsNoApprovedFileIsRefusedAllThreePowersWithoutAsking() async throws {
    let (peer, connection) = try await connect()
    var id: UInt32 = 10

    for entry in screen {
      let result = try await call(peer, id, entry.call)

      id += 1

      XCTAssertEqual(
        refusal(result), "Only an approved script file can use \(entry.kind).",
        "\(entry.kind) from a plain script")
    }

    try admit(
      connection, artifact: .file, direct: true,
      scopes: [.paneZoom, .windowOpen, .windowPlacement],
      standing: [.paneZoom, .windowOpen, .windowPlacement])

    for entry in screen {
      let result = try await call(peer, id, entry.call)

      id += 1

      XCTAssertEqual(
        refusal(result),
        "This program did not declare \(entry.kind) in its declaration, so it cannot "
          + "\(entry.verb).",
        "\(entry.kind) from a direct client")
    }

    XCTAssertTrue(host.permissionRequests.rows.isEmpty, "a refused call asked the user")
    XCTAssertTrue(reached.isEmpty, "a refused call reached the window layer: \(reached)")
  }

  /// Catches a controller package that holds a screen power its descriptor cannot declare. Even a
  /// run whose scopes and standing name the power is refused when its artifact is a package. The
  /// refusal names the descriptor, so the author knows the power is not theirs to ask for.
  func testAPackageRunIsRefusedAllThreePowersEvenWhenItsScopeNamesThem() async throws {
    let (peer, connection) = try await connect()

    try admit(
      connection, artifact: .package,
      scopes: [.paneControl, .paneZoom, .windowOpen, .windowPlacement],
      standing: [.paneControl, .paneZoom, .windowOpen, .windowPlacement])

    var id: UInt32 = 10

    for entry in screen {
      let result = try await call(peer, id, entry.call)

      id += 1

      XCTAssertEqual(
        refusal(result),
        "This controller did not declare \(entry.kind) in its controller.json, so it cannot "
          + "\(entry.verb).",
        "\(entry.kind) from a package")
    }

    XCTAssertTrue(host.permissionRequests.rows.isEmpty, "a refused call asked the user")
    XCTAssertTrue(reached.isEmpty, "a refused call reached the window layer: \(reached)")
  }

  /// Catches a script file that uses a screen power it did not declare. Declaring one of the three
  /// gives no leave to use another, and the refusal names the file's declaration form.
  func testAFileMayUseOnlyTheScreenPowersItDeclared() async throws {
    let (peer, connection) = try await connect()

    try admit(
      connection, artifact: .file, scopes: [.paneControl, .paneZoom],
      standing: [.paneControl, .paneZoom])

    let zoomed = try await call(peer, 10, screen[0].call)
    let opened = try await call(peer, 11, screen[2].call)
    let placed = try await call(peer, 12, screen[3].call)

    guard case .ok = zoomed else { return XCTFail("a declared power was refused: \(zoomed)") }

    XCTAssertEqual(
      refusal(opened),
      "This script did not declare window-open in its (declare-permissions ...) form, so it "
        + "cannot open a window.")
    XCTAssertEqual(
      refusal(placed),
      "This script did not declare window-placement in its (declare-permissions ...) form, so it "
        + "cannot move the source window.")
    XCTAssertEqual(reached, [screen[0].call])
    XCTAssertTrue(host.permissionRequests.rows.isEmpty)
  }

  // MARK: Asking

  /// Catches a declared zoom that runs without the user, or that asks in words the user cannot
  /// read. See `exerciseAsking` for each answer it walks through.
  func testAZoomAsksInTheReviewsWordsAndEachAnswerDoesWhatItSays() async throws {
    try await exerciseAsking(screen[0])
  }

  /// Catches a declared window opening that runs without the user, or that asks in words the user
  /// cannot read.
  func testAnOpenWindowAsksInTheReviewsWordsAndEachAnswerDoesWhatItSays() async throws {
    try await exerciseAsking(screen[2])
  }

  /// Catches a declared placement that runs without the user, or that asks in words the user
  /// cannot read.
  func testAPlacementAsksInTheReviewsWordsAndEachAnswerDoesWhatItSays() async throws {
    try await exerciseAsking(screen[3])
  }

  /// Catches a standing zoom power that covers only one of the two zoom calls. Zoom and unzoom
  /// share one power, so a file that was allowed to zoom for the run may also unzoom without
  /// being asked again.
  func testOneZoomPowerCoversBothZoomCalls() async throws {
    let (peer, connection) = try await connect()

    try admit(connection, artifact: .file, scopes: [.paneZoom], standing: [.paneZoom])

    for (id, entry) in [screen[0], screen[1]].enumerated() {
      guard case .ok = try await call(peer, UInt32(10 + id), entry.call) else {
        return XCTFail("\(entry.call) was not allowed")
      }
    }

    XCTAssertEqual(reached, [screen[0].call, screen[1].call])
    XCTAssertTrue(host.permissionRequests.rows.isEmpty, "a standing power asked")
  }

  /// Walks a file that declared a power and holds none of it through every answer. The question
  /// names the power in the words a review uses, and the call waits. Allow once runs that call
  /// alone and asks again. Allow for This Run keeps the power, so the next call goes straight
  /// through. Deny refuses the call and leaves the window layer untouched.
  private func exerciseAsking(_ entry: Screen) async throws {
    let (peer, connection) = try await connect()
    let power = entry.power
    var id: UInt32 = 10

    try admit(connection, artifact: .file, scopes: [power], standing: [])

    func ask() async throws -> PermissionRequests.Row {
      try send(peer, id, entry.call)
      expect(
        await waitUntil { !self.host.permissionRequests.rows.isEmpty }, "\(entry.kind) did not ask")

      return try XCTUnwrap(host.permissionRequests.rows.first)
    }

    let first = try await ask()

    XCTAssertEqual(first.title, entry.display)
    XCTAssertTrue(first.detail.contains("asks to \(entry.display.lowercased())."), first.detail)
    XCTAssertTrue(first.detail.contains("Allow for This Run"), first.detail)
    XCTAssertTrue(reached.isEmpty, "\(entry.kind) ran before the user answered")

    host.permissionRequests.decide(first.id, .allowOnce)

    guard case .ok = try await reply(peer, id) else { return XCTFail("allow once did not run") }

    XCTAssertEqual(reached, [entry.call])
    XCTAssertEqual(host.controllerRuns[connection]?.standing, [], "allow once stood")

    id += 1

    let second = try await ask()

    host.permissionRequests.decide(second.id, .deny)

    let denied = try await reply(peer, id)

    XCTAssertEqual(refusal(denied), "You denied this request.")
    XCTAssertEqual(reached, [entry.call], "a denied call reached the window layer")

    host.permissionRequests.askAgain(try XCTUnwrap(host.permissionRequests.denials.first).id)
    id += 1

    let third = try await ask()

    host.permissionRequests.decide(third.id, .allowForSession)

    guard case .ok = try await reply(peer, id) else { return XCTFail("allow for run did not run") }

    XCTAssertEqual(host.controllerRuns[connection]?.standing, [power])
    XCTAssertEqual(reached, [entry.call, entry.call])

    id += 1

    guard case .ok = try await call(peer, id, entry.call) else {
      return XCTFail("a standing power asked again")
    }

    XCTAssertTrue(host.permissionRequests.rows.isEmpty, "a standing power asked again")
    XCTAssertEqual(reached.count, 3)
  }
}
