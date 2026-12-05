import ControllerPackage
import ControllerTrust
import Darwin
import Foundation
import PaneModel
import ProcessInspection
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// The source a program acts from, and what the host does with an external one. A raw peer from the
/// test process plays the program. The test process is no session root's descendant until a test
/// records it as one, so a peer starts unbound, which is an external program.
///
/// These prove the host's bookkeeping and what each call is told. The window layer's own tests
/// prove what the calls do to windows, and `ExternalApprovalTests` prove the sheet's answers.
@MainActor
final class ExternalSourceTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!
  private var peers: [FramedSocket] = []
  private let center = StatusCenter()

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()

    windows = FakeWindowAPI()
    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { [center] in center.requestProducer(for: $0) }, windows: windows)
    host.start()
  }

  override func tearDown() async throws {
    for peer in peers { peer.shutdownAndClose() }

    peers = []
    host.stop()

    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: Helpers

  /// The user's answer to a review. The panel reports a failure, so the tests expect none.
  private func answer(
    _ id: UInt64, _ choice: ControllerReviewChoice, file: StaticString = #filePath,
    line: UInt = #line
  ) async {
    let failure = await host.decideReview(id, choice)

    XCTAssertNil(failure, file: file, line: line)
  }

  private func connect(name: String = "outside") async throws -> FramedSocket {
    let peer = try ScriptFixtures.connectPeer(path: host.instanceAddress)

    peers.append(peer)

    try peer.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    _ = try await Self.read(peer)
    try peer.send(ScriptHelperMessage.begin(name: name).frame())

    return peer
  }

  private static func read(_ peer: FramedSocket) async throws -> ScriptAppMessage {
    try await Task.detached {
      let frame = try peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))

      return try ScriptAppMessage.decode(type: frame.type, body: frame.body)
    }.value
  }

  private func call(_ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall) async throws
    -> ScriptResult
  {
    try peer.send(ScriptHelperMessage.request(id: id, call: call).frame())

    let message = try await Self.read(peer)

    guard case .reply(id, let result) = message else {
      XCTFail("expected the reply to call \(id), got \(message)")

      return .failure(.failed, "no reply")
    }

    return result
  }

  private func refusal(_ result: ScriptResult) -> String? {
    guard case .failure(.refused, let text) = result else { return nil }

    return text
  }

  private func isAnswered(_ result: ScriptResult) -> Bool {
    if case .ok = result { return true }

    return false
  }

  /// Admits the connection as a run that began with no tab, the way a controller run the user
  /// approved lands in the table.
  private func admit(_ connection: UInt64, sourceRoot: ProcessIdentity? = nil) throws {
    let found = try XCTUnwrap(host.listener.findConnection(connection))
    let token = try XCTUnwrap(found.peer.token)

    host.controllerRuns[connection] = ControllerRun(
      identity: ControllerIdentity(
        controllerID: "dev.example.outside", version: "version", keyFingerprint: nil),
      name: "Outside", entryKind: .janet, entryPath: "main.janet", scopes: [.paneControl],
      approval: .session, standing: [.paneControl], pid: getpid(),
      generation: token.pidVersion, connection: connection, sourceRoot: sourceRoot, window: nil,
      pane: nil, snapshot: directory)
  }

  /// A program that declared pane control, and that the user allowed for its run.
  private func externalPeer() async throws -> (peer: FramedSocket, connection: UInt64) {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    try peer.send(
      ScriptHelperMessage.directDeclaration(
        #"{"header":{"name":"Outside"},"permissions":[{"kind":"pane-control"}]}"#
      ).frame())

    expect(await waitUntil { self.host.controllerReviews.count == 1 })

    let review = try XCTUnwrap(host.controllerReviews.first)

    await answer(review.id, .allowForSession)

    return (peer, try XCTUnwrap(review.waiting.first).connection)
  }

  private static let openOwn = ScriptCall.openPane(
    kind: "terminal", beside: .ownWindow, axis: nil, directory: nil, access: .remoteControlled)

  // MARK: Waiting

  /// Catches an unapproved program that acts. It waits on the sheet, and no call of its reaches
  /// the window layer.
  func testAnExternalProgramMakesNoEffectBeforeItIsApproved() async throws {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    try peer.send(
      ScriptHelperMessage.directDeclaration(
        #"{"permissions":[{"kind":"pane-control"}]}"#
      ).frame())
    try peer.send(ScriptHelperMessage.request(id: 1, call: Self.openOwn).frame())

    expect(await waitUntil { self.host.controllerReviews.count == 1 })
    XCTAssertEqual(windows.calls, [])
  }

  // MARK: The source of a call

  /// Catches an approved program with no tab that is named as a tab source, which would give it a
  /// pane it never had. The window layer is told it is external, with no window yet.
  func testAnApprovedProgramWithNoTabActsAsAnExternalSource() async throws {
    let (peer, connection) = try await externalPeer()

    let reply1 = try await call(peer, 2, Self.openOwn)
    XCTAssertTrue(isAnswered(reply1))
    XCTAssertEqual(
      windows.callers.last, ScriptCaller(connection: connection, source: .external(window: nil)))
    XCTAssertEqual(host.controllers(actingIn: 7), [])
    XCTAssertEqual(host.controllerName(connection), "Outside, external (PID \(getpid()))")
    XCTAssertEqual(host.controllerOriginLine(connection), "Not traced to a uniterm tab")
  }

  /// Catches a status post that opens a window of its own for a program that has none. A call
  /// that needs a window is refused until the program opens a pane.
  func testACallThatNeedsAWindowIsRefusedBeforeTheFirstPane() async throws {
    let (peer, _) = try await externalPeer()

    let reply2 = try await call(peer, 2, .postStatus(level: .info, text: "x"))
    let text = try XCTUnwrap(refusal(reply2))

    XCTAssertTrue(text.contains("Open a pane first"), text)
  }

  /// Catches a window that is never recorded, which would leave later opens with nowhere to land,
  /// and a window that is recorded twice. The first open names the window, and later calls act in it.
  func testTheFirstOpenRecordsTheWindowAndLaterCallsActInIt() async throws {
    let (peer, connection) = try await externalPeer()

    let reply3 = try await call(peer, 2, Self.openOwn)
    XCTAssertTrue(isAnswered(reply3))
    XCTAssertEqual(host.externalWindow(of: connection), 7)

    let reply4 = try await call(peer, 3, .listWindows)
    XCTAssertTrue(isAnswered(reply4))
    XCTAssertEqual(
      windows.callers.last, ScriptCaller(connection: connection, source: .external(window: 7)))
  }

  /// Catches an approved external program whose status posts take a terminal session's source, or
  /// share one with a second program. It keeps a source of its own and the label its form requester
  /// shows, with no pane. The label is the same on each post.
  func testAnExternalProgramPostsAsItsOwnSourceWithItsOwnLabel() async throws {
    let (peer, connection) = try await externalPeer()

    let opened = try await call(peer, 2, Self.openOwn)
    XCTAssertTrue(isAnswered(opened))

    for index in 3...4 {
      let reply = try await call(peer, UInt32(index), .postStatus(level: .info, text: "m\(index)"))
      XCTAssertTrue(isAnswered(reply))
    }

    XCTAssertEqual(center.history.count, 2)

    let first = center.history[0].source
    let second = center.history[1].source

    XCTAssertEqual(first.key, second.key)
    XCTAssertEqual(first.label, second.label)
    XCTAssertEqual(first.label, "Outside (direct client)")
    XCTAssertNil(first.owningPaneID)

    let session = center.scriptSource(
      key: ScriptHost.sessionKey(TestSessionRoot.identity, generation: 1),
      name: "Terminal session in Pane 1", pane: 1)

    XCTAssertNotEqual(first.key, session.source.key)
    XCTAssertEqual(host.externalWindow(of: connection), 7)
    XCTAssertEqual(
      host.unboundStatusIdentities[connection]?.name, first.label,
      "the label was not kept, so each post would read the executable's path again")
  }

  /// Catches a window that closes and leaves its program acting, or one that is replaced. The
  /// source ends with the window, and the layer is told to release the groups.
  func testClosingTheWindowEndsTheSourceForTheRun() async throws {
    let (peer, connection) = try await externalPeer()

    let reply5 = try await call(peer, 2, Self.openOwn)
    XCTAssertTrue(isAnswered(reply5))

    var ended: [UInt64] = []

    host.onControllerEnded = { ended.append($0) }
    host.windowClosed(7)

    XCTAssertTrue(ended.contains(connection))
    XCTAssertNil(host.controllerRun(connection: connection))

    let reply6 = try await call(peer, 3, .listWindows)
    let text = try XCTUnwrap(refusal(reply6))

    XCTAssertTrue(text.contains("closed"), text)
    XCTAssertEqual(windows.opened, 1, "no replacement window opened for the run")
  }

  /// Catches a window of another program that ends this one.
  func testAnotherWindowClosingLeavesTheSourceAlone() async throws {
    let (peer, _) = try await externalPeer()

    let reply7 = try await call(peer, 2, Self.openOwn)
    XCTAssertTrue(isAnswered(reply7))
    host.windowClosed(8)
    let reply8 = try await call(peer, 3, .listWindows)
    XCTAssertTrue(isAnswered(reply8))
  }

  // MARK: The budget's source

  /// Catches a loop of runs that refills a budget. A controller run outside a terminal spends the
  /// budget of its controller, so two runs of one controller share a key, and a run's restart never
  /// refills it. Another controller has its own. An effect that needs no grant, such as the pane the run opens,
  /// spends the same budget.
  func testRunsOfOneControllerOutsideATerminalSpendOneBudget() async throws {
    let command = ScriptCall.sendCommand(
      pane: .place("t:1"), appletType: "fixture-slides",
      schemaVersion: ScriptSchemaVersion(major: 0), command: "status", arguments: "{}")

    var keys: [String] = []

    for _ in 0..<2 {
      let (peer, connection) = try await externalPeer()

      try admit(connection)

      let opened = try await call(peer, 2, Self.openOwn)
      let sent = try await call(peer, 3, command)

      XCTAssertTrue(isAnswered(opened))
      XCTAssertTrue(isAnswered(sent))

      let source = try XCTUnwrap(windows.budgets.last)

      keys.append(source.key)
    }

    XCTAssertEqual(keys[0], keys[1])
    XCTAssertEqual(keys[0], "controller:package:dev.example.outside")
    XCTAssertEqual(
      Set(windows.budgets.map(\.key)), ["controller:package:dev.example.outside"],
      "the pane the run opened spent from another budget than its commands")
  }

  /// Catches a key that merges two controllers, or splits one. A signed package or file is keyed by
  /// its ID. An unsigned file has no ID, so its hash stands for it.
  func testTheBudgetKeyIsTheControllerIDOrTheFileHash() {
    func key(_ id: String, _ version: String, _ print: String?, _ artifact: ControllerArtifact)
      -> String
    {
      ScriptHost.budgetKey(
        of: ControllerIdentity(
          controllerID: id, version: version, keyFingerprint: print, artifact: artifact))
    }

    XCTAssertEqual(key("a.b", "v1", nil, .package), "controller:package:a.b")
    XCTAssertEqual(key("a.b", "v2", "fp", .package), "controller:package:a.b")
    XCTAssertEqual(key("a.b", "v2", "fp", .file), "controller:file:a.b")
    XCTAssertEqual(key("a.b", "v2", "fp", .driver), "controller:driver:a.b")
    XCTAssertEqual(key("run.janet", "hash1", nil, .file), "controller-file:hash1")
    XCTAssertNotEqual(
      key("run.janet", "hash1", nil, .file), key("run.janet", "hash2", nil, .file))
  }

  // MARK: The own-window form

  /// Catches the own-window form reaching a call that takes a pane, or a program that acts for a
  /// pane. Both are refused by name before anything asks the user.
  func testTheOwnWindowFormIsRefusedByNameWhereItDoesNotBelong() async throws {
    let (peer, _) = try await externalPeer()

    for (id, call) in [
      ScriptCall.openTab(pane: .ownWindow, directory: nil),
      .send(pane: .ownWindow, name: "a.txt", content: Data()),
      .sendCommand(
        pane: .ownWindow, appletType: "browser",
        schemaVersion: ScriptSchemaVersion(major: 1, minor: 0),
        command: "x", arguments: "{}"),
      .requestLayout(pane: .ownWindow, layout: "{}"),
    ].enumerated() {
      let reply9 = try await self.call(peer, UInt32(10 + id), call)
      let text = try XCTUnwrap(refusal(reply9))

      XCTAssertTrue(text.contains("own-window"), text)
    }

    XCTAssertEqual(windows.calls, [])
  }

  /// Catches a program that acts for a pane taking the own-window form. It has a pane, so it names
  /// one.
  func testATabSourceIsRefusedTheOwnWindowForm() async throws {
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let peer = try await connect()
    let reply10 = try await call(peer, 1, Self.openOwn)
    let text = try XCTUnwrap(refusal(reply10))

    XCTAssertTrue(text.contains("own-window"), text)
    XCTAssertEqual(windows.calls, [])
  }

  // MARK: The tab source

  /// Catches a tab source that loses the session root it was traced to, which the window layer
  /// reads to find its tab.
  func testATabSourceCarriesItsSessionRoot() async throws {
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let peer = try await connect()

    let reply11 = try await call(peer, 1, .listWindows)
    XCTAssertTrue(isAnswered(reply11))
    XCTAssertEqual(windows.callers.last?.sessionRoot, TestSessionRoot.identity)
    XCTAssertEqual(windows.callers.last?.pane, NodeID(rawValue: 1))
  }

  // MARK: Losing the link

  /// Catches a program whose session closed that keeps what it was approved for in the tab. The
  /// approval ends, its groups go, and it waits as an external program does. Its origin stays the
  /// tab it started in, and says it is no longer attached.
  func testALostLinkEndsTheRunApprovalAndKeepsTheOrigin() async throws {
    windows.tabFacts = ScriptTabFacts(title: "build")
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let peer = try await connect()

    let reply12 = try await call(peer, 1, .listWindows)
    XCTAssertTrue(isAnswered(reply12))

    let connection = try XCTUnwrap(host.controllers(actingFrom: 7, pane: NodeID(rawValue: 1)).first)

    try admit(connection, sourceRoot: TestSessionRoot.identity)

    XCTAssertEqual(host.programOrigin(of: connection).line, "Started in tab \u{2018}build\u{2019}")

    var ended: [UInt64] = []

    host.onControllerEnded = { ended.append($0) }
    TestSessionRoot.remove(from: host, window: 7, pane: NodeID(rawValue: 1))

    XCTAssertTrue(ended.contains(connection))

    let reply13 = try await call(peer, 2, .listWindows)
    let text = try XCTUnwrap(refusal(reply13))

    XCTAssertTrue(text.contains("lost its link"), text)
    XCTAssertNil(host.controllerRun(connection: connection), "the earlier approval admits nothing")
    XCTAssertEqual(
      host.programOrigin(of: connection).line,
      "Started in tab \u{2018}build\u{2019}, no longer attached")
  }

  // MARK: Origin

  /// Catches an origin that decides something. A program that started in a tab and lost its link is
  /// refused on that tab: the call it makes carries no pane and no root, whatever its origin says.
  func testAnOriginNeverGrantsTheCallerItsPlace() async throws {
    windows.tabFacts = ScriptTabFacts(title: "build")
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let peer = try await connect()

    _ = try await call(peer, 1, .listWindows)

    let connection = try XCTUnwrap(host.controllers(actingFrom: 7, pane: NodeID(rawValue: 1)).first)

    TestSessionRoot.remove(from: host, window: 7, pane: NodeID(rawValue: 1))
    _ = try await call(peer, 2, .listWindows)
    try admit(connection)

    let reply14 = try await call(peer, 3, Self.openOwn)
    XCTAssertTrue(isAnswered(reply14))

    let caller = try XCTUnwrap(windows.callers.last)

    XCTAssertEqual(caller.source, .external(window: nil))
    XCTAssertNil(caller.pane)
    XCTAssertNil(caller.sessionRoot)
  }

  /// Catches a tab title that reaches the user unbounded or unquoted. A program can set it.
  func testAnOriginLineQuotesAndBoundsATabTitle() {
    let long = String(repeating: "x", count: 500)
    let line = ProgramOrigin(place: .tab(title: long), attachment: .attached).line

    XCTAssertTrue(line.hasPrefix("Started in tab \u{2018}"), line)
    XCTAssertLessThan(line.utf8.count, 100)
    XCTAssertEqual(ProgramOrigin.outside.line, "Not traced to a uniterm tab")
    XCTAssertEqual(
      ProgramOrigin(place: .tab(title: nil), attachment: .detached).line,
      "Started in a tab, no longer attached")
  }

  /// Catches a program started in a tab that an external program opened gaining a tab source. Its
  /// trust is never the trust of a tab the user opened, so it stays unbound, and it is external.
  func testATabAnExternalProgramOpenedMakesItsProgramsExternal() async throws {
    let (_, owner) = try await externalPeer()

    windows.tabFacts = ScriptTabFacts(title: "made", owner: owner)
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let child = try await connect(name: "child")
    let reply15 = try await call(child, 1, .listWindows)
    let text = try XCTUnwrap(refusal(reply15))

    XCTAssertTrue(text.contains("declaration message"), text)

    let id = try XCTUnwrap(host.origins.keys.first { $0 != owner })

    XCTAssertEqual(
      host.programOrigin(of: id).line,
      "Started in tab \u{2018}made\u{2019}, which an external program opened")
    XCTAssertEqual(host.controllers(actingFrom: 7, pane: NodeID(rawValue: 1)), [])
  }
}
