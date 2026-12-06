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

/// A program that runs in no uniterm tab, from its first message to the user's answer. Raw peers
/// from the test process play the program. No session root covers the test process unless a test
/// records one, so a peer starts unbound, which is an external program.
///
/// The test is the user: it answers each review through the calls the Pending Requests panel makes.
/// These prove the host's bookkeeping and what each call is told. The sheet's text is proved by
/// `ControllerReviewTextTests`, and the panel on screen by `PendingRequestsUITests`.
@MainActor
final class ExternalApprovalTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!
  private var settings: TestScriptSettings!
  private var peers: [FramedSocket] = []

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    settings = TestScriptSettings()

    let center = StatusCenter()

    windows = FakeWindowAPI()
    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: windows,
      settings: settings.store)
    host.start()
  }

  override func tearDown() async throws {
    for peer in peers { peer.shutdownAndClose() }

    peers = []
    host.stop()
    settings.remove()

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

  private static let pane = #"[{"kind":"pane-control"}]"#

  /// A call a program with no window may make: it opens its first pane in its own window. A listing
  /// is refused until the program has one, so it cannot stand in for an admitted call.
  private static let probe = ScriptCall.openPane(
    kind: "terminal", beside: .ownWindow, axis: nil, directory: nil, access: .remoteControlled)

  private static func declaration(name: String = "bot", permissions: String = pane) -> String {
    #"{"header":{"name":"\#(name)"},"permissions":\#(permissions)}"#
  }

  private func open() async throws -> FramedSocket {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    return peer
  }

  private func plain(name: String = "outside") async throws -> FramedSocket {
    let peer = try await open()

    try peer.send(ScriptHelperMessage.begin(name: name).frame())

    return peer
  }

  private func declared(
    name: String = "bot", permissions: String = pane
  ) async throws -> FramedSocket {
    let peer = try await open()

    try peer.send(
      ScriptHelperMessage.directDeclaration(Self.declaration(name: name, permissions: permissions))
        .frame())

    return peer
  }

  private func send(
    _ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall = ExternalApprovalTests.probe
  ) throws {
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

  private func call(
    _ peer: FramedSocket, _ id: UInt32, _ call: ScriptCall = ExternalApprovalTests.probe
  ) async throws -> ScriptResult {
    try send(peer, id, call)

    return try await reply(peer, id)
  }

  private func text(of result: ScriptResult) -> String? {
    guard case .failure(.refused, let text) = result else { return nil }

    return text
  }

  private func isAnswered(_ result: ScriptResult) -> Bool {
    if case .ok = result { return true }

    return false
  }

  private func waitForReviews(_ count: Int) async {
    expect(
      await waitUntil { self.host.controllerReviews.count == count },
      "\(host.controllerReviews.count) reviews wait, not \(count)")
  }

  private func waitForUndeclared(_ count: Int) async {
    expect(
      await waitUntil { self.host.undeclaredReviews.count == count },
      "\(host.undeclaredReviews.count) undeclared reviews wait, not \(count)")
  }

  // MARK: Strict mode

  /// Catches a program that runs in no tab and sends a plain begin being answered, or refused with
  /// text that never names the declaration message. Nothing waits for the user and nothing reaches
  /// the window layer.
  func testAPlainBeginOutsideAnyTabIsRefusedByNameInStrictMode() async throws {
    let peer = try await plain()
    let t100 = try await call(peer, 1, .listWindows)
    let refused = try XCTUnwrap(text(of: t100))

    XCTAssertTrue(refused.contains("strict mode"), refused)
    XCTAssertTrue(refused.contains("declaration message"), refused)
    XCTAssertTrue(refused.contains("Scripts and programs"), refused)
    XCTAssertEqual(windows.calls, [])
    XCTAssertFalse(host.hasPendingWork)
  }

  /// Catches a direct client in a tab being asked to declare. It keeps the admission it has had,
  /// and reaches its own pane.
  func testAPlainClientInATabIsAdmittedAsToday() async throws {
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let peer = try await plain()

    let t0 = try await call(peer, 1, .listWindows)
    XCTAssertTrue(isAnswered(t0))
    XCTAssertEqual(windows.callers.last?.pane, NodeID(rawValue: 1))
    XCTAssertFalse(host.hasPendingWork)
  }

  // MARK: Declaring

  /// Catches a declaration that is admitted without the user, or that skips what the sheet must
  /// show. The review is external, names the executable the kernel reports and the arguments as
  /// claims, offers no trust, and holds the program's first call until the user answers.
  func testADeclaredProgramWaitsOnTheSheetAndItsFirstCallWaitsForTheAnswer() async throws {
    let peer = try await declared()

    try send(peer, 1)
    await waitForReviews(1)

    let review = try XCTUnwrap(host.controllerReviews.first)
    let claim = try XCTUnwrap(review.claims[try XCTUnwrap(review.waiting.first).connection])

    XCTAssertTrue(review.external)
    XCTAssertTrue(review.isDirect)
    XCTAssertFalse(review.canRemember)
    XCTAssertEqual(review.name, "bot")
    XCTAssertEqual(review.requested, [.paneControl])
    XCTAssertEqual(claim.path, ProcessInspection.executablePath(of: getpid()))
    XCTAssertEqual(claim.origin, "Not traced to a uniterm tab")
    XCTAssertEqual(claim.arguments?.first.map { !$0.isEmpty }, true)
    XCTAssertEqual(windows.calls, [])

    await answer(review.id, .allowForSession)
    let t1 = try await reply(peer, 1)
    XCTAssertTrue(isAnswered(t1))

    let caller = try XCTUnwrap(windows.callers.last)

    XCTAssertEqual(caller.source, .external(window: nil))
    XCTAssertEqual(host.controllerName(caller.connection), "bot, external (PID \(getpid()))")
  }

  /// Catches a direct client that is offered Trust This Version or Trust This Identity, which would
  /// give any script of the same interpreter standing powers with no prompt. The host refuses the
  /// choice itself, and nothing is written to the policy file.
  func testADirectClientCanNeverBeTrusted() async throws {
    let peer = try await declared()

    try send(peer, 1)
    await waitForReviews(1)

    let review = try XCTUnwrap(host.controllerReviews.first)

    for choice in [ControllerReviewChoice.trustVersion, .trustVersionKeepingOlder, .trustIdentity] {
      let refusal = await host.decideReview(review.id, choice)

      XCTAssertTrue(try XCTUnwrap(refusal).contains("cannot be trusted"), "\(choice)")
    }

    XCTAssertEqual(host.controllerReviews.count, 1, "a refused choice answered the review")
  }

  /// Catches a Deny that refuses only the first call, that leaves the connection open, or that is
  /// asked about again. The call that waited is answered with the refusal, and the same program
  /// under the same name is refused at once, with no new review, until the user chooses Ask Again.
  func testADeniedDirectClientIsRefusedWithoutAReviewUntilAskedAgain() async throws {
    let first = try await declared()

    try send(first, 1)
    await waitForReviews(1)

    await answer(try XCTUnwrap(host.controllerReviews.first).id, .deny)
    let t2 = try await reply(first, 1)
    XCTAssertTrue(try XCTUnwrap(text(of: t2)).contains("denied"))

    let second = try await declared()

    try send(second, 1)

    let t3 = try await reply(second, 1)
    XCTAssertTrue(try XCTUnwrap(text(of: t3)).contains("denied"))
    XCTAssertEqual(host.controllerReviews.count, 0, "a denied program asked again")

    let denial = try XCTUnwrap(host.permissionRequests.denials.first)

    host.permissionRequests.askAgain(denial.id)

    let third = try await declared()

    try send(third, 1)
    await waitForReviews(1)
  }

  /// Catches two clients of one interpreter sharing a Deny, and two runs of one program missing
  /// each other's review. The declared name is part of the key, and the executable is the rest.
  func testTheDenialKeyIsTheExecutableAndTheDeclaredName() async throws {
    let first = try await declared(name: "alpha")

    try send(first, 1)
    await waitForReviews(1)

    await answer(try XCTUnwrap(host.controllerReviews.first).id, .deny)

    let other = try await declared(name: "beta")

    try send(other, 1)
    await waitForReviews(1)
  }

  /// Catches a coalesced row that shows a newer connection's process or arguments, or an Allow that
  /// admits every waiting connection. The row shows the oldest one, and Allow Once admits it alone.
  func testACoalescedRowAdmitsTheOldestConnectionOnly() async throws {
    let first = try await declared()

    try send(first, 1)
    await waitForReviews(1)

    let second = try await declared()

    try send(second, 1)
    expect(await waitUntil { self.host.controllerReviews.first?.waiting.count == 2 })

    let review = try XCTUnwrap(host.controllerReviews.first)
    let oldest = try XCTUnwrap(review.waiting.first).connection

    XCTAssertNotNil(review.claims[oldest])
    await answer(review.id, .allowForSession)
    let t4 = try await reply(first, 1)
    XCTAssertTrue(isAnswered(t4))
    XCTAssertEqual(host.controllerReviews.first?.waiting.count, 1)
    XCTAssertEqual(windows.callers.map(\.connection), [oldest], "the second program ran")
  }

  /// Catches a declaration that is read loosely: a body that is not a declaration, and one that
  /// names a Janet capability, which no direct client has. Each is refused by name.
  func testABadDeclarationIsRefusedByName() async throws {
    let broken = try await open()

    try broken.send(ScriptHelperMessage.directDeclaration("{}").frame())

    guard case .controllerRefused(let text) = try await ScriptFixtures.readMessage(broken) else {
      return XCTFail("the declaration was not refused")
    }

    XCTAssertTrue(text.contains("refused the declaration"), text)

    let capable = try await open()

    try capable.send(
      ScriptHelperMessage.directDeclaration(
        Self.declaration(permissions: #"[{"kind":"capability","name":"fs-read"}]"#)
      ).frame())

    guard
      case .controllerRefused(let capabilityText) = try await ScriptFixtures.readMessage(capable)
    else { return XCTFail("the capability was not refused") }

    XCTAssertTrue(capabilityText.contains("capabilit"), capabilityText)
    XCTAssertEqual(host.controllerReviews.count, 0)
  }

  /// Catches a direct client that declares an input file. Only a script file run with the
  /// command has a command that reads one, so the declaration is refused by name, no review is
  /// queued, and the mark never reaches a request.
  func testADirectClientCannotDeclareAnInputFile() async throws {
    let peer = try await open()

    try peer.send(
      ScriptHelperMessage.directDeclaration(
        Self.declaration(permissions: #"[{"kind":"input-file"}]"#)
      ).frame())

    guard case .controllerRefused(let text) = try await ScriptFixtures.readMessage(peer) else {
      return XCTFail("the input file was not refused")
    }

    XCTAssertTrue(text.contains("cannot take an input file"), text)
    XCTAssertEqual(host.controllerReviews.count, 0)
    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }

  /// Catches a direct client that declares the menu bar. The icon is a script file's alone for now,
  /// so the declaration is refused by name, with no review queued, and the error says that kind of
  /// program cannot use the menu bar yet.
  func testADirectClientCannotDeclareTheMenuBar() async throws {
    let peer = try await open()

    try peer.send(
      ScriptHelperMessage.directDeclaration(
        Self.declaration(permissions: #"[{"kind":"menu-bar"}]"#)
      ).frame())

    guard case .controllerRefused(let text) = try await ScriptFixtures.readMessage(peer) else {
      return XCTFail("the menu bar was not refused")
    }

    XCTAssertTrue(text.contains("cannot use the menu bar yet"), text)
    XCTAssertEqual(host.controllerReviews.count, 0)
    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }

  /// Catches a declaration of no permissions waiting on a sheet that has nothing to show. It asks
  /// for no power, so it is admitted as a controller that asks for none is. It still cannot open a
  /// pane, since pane control is a power.
  func testADeclarationOfNoPermissionsAsksNothingAndCanDoNothing() async throws {
    let peer = try await declared(permissions: "[]")

    let t5 = try await call(peer, 1, .listWindows)
    XCTAssertTrue(try XCTUnwrap(text(of: t5)).contains("did not declare"))
    XCTAssertEqual(host.controllerReviews.count, 0)

    let open = ScriptCall.openPane(
      kind: "terminal", beside: .ownWindow, axis: nil, directory: nil, access: .remoteControlled)

    let t6 = try await call(peer, 2, open)
    XCTAssertTrue(try XCTUnwrap(text(of: t6)).contains("did not declare"))
    XCTAssertEqual(windows.opened, 0)
  }

  /// Catches an approved external program that cannot open its first pane, or one whose window is
  /// never recorded. Allow for This Run gives it pane control, and its first open names its window.
  func testAnApprovedProgramOpensItsFirstPaneInItsOwnWindow() async throws {
    let peer = try await declared()

    try send(peer, 1)
    await waitForReviews(1)

    await answer(try XCTUnwrap(host.controllerReviews.first).id, .allowForSession)
    let t7 = try await reply(peer, 1)
    XCTAssertTrue(isAnswered(t7))

    let open = ScriptCall.openPane(
      kind: "terminal", beside: .ownWindow, axis: nil, directory: nil, access: .remoteControlled)

    let t8 = try await call(peer, 2, open)
    XCTAssertTrue(isAnswered(t8))
    XCTAssertEqual(host.externalWindow(of: try XCTUnwrap(windows.callers.last).connection), 7)
  }

  /// Catches a per-call denial that is kept under the connection alone, so a program that
  /// reconnects asks again. An external direct client's denial is kept under its executable and its
  /// declared name, as its startup Deny is.
  func testAPerCallDenialIsKeyedByTheProgramNotTheConnection() async throws {
    let peer = try await declared(permissions: #"[{"kind":"clipboard-read"}]"#)

    try send(peer, 1, .readClipboard)
    await waitForReviews(1)

    await answer(try XCTUnwrap(host.controllerReviews.first).id, .allowOnce)
    expect(await waitUntil { !self.host.permissionRequests.rows.isEmpty })

    let row = try XCTUnwrap(host.permissionRequests.rows.first)

    host.permissionRequests.decide(row.id, .deny)
    let t10 = try await reply(peer, 1)
    XCTAssertNotNil(text(of: t10))

    let connection = try XCTUnwrap(host.directClients.keys.first)
    let client = try XCTUnwrap(host.directClients[connection])
    let key = PermissionRequests.Key(
      requester: .directClient(code: client.code, name: "bot"), power: "clipboard-read")

    XCTAssertTrue(host.permissionRequests.isDenied(key))
  }

  /// Catches a direct client in a tab that declares being given more than a tab run gets. It is a
  /// tab source, so the review is not external, and its caller is the pane it runs in.
  func testADeclaringClientInATabIsReviewedAsATabSource() async throws {
    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let peer = try await declared()

    try send(peer, 1, .listWindows)
    await waitForReviews(1)

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertFalse(review.external)
    XCTAssertTrue(review.isDirect)
    await answer(review.id, .allowForSession)
    let t11 = try await reply(peer, 1)
    XCTAssertTrue(isAnswered(t11))
    XCTAssertEqual(windows.callers.last?.pane, NodeID(rawValue: 1))
  }

  /// Catches an external review shared with a tab run's of the same executable and permissions. A
  /// trust or an Allow on one must never admit the other, since the two sheets differ.
  func testAnExternalReviewIsNeverSharedWithATabRuns() async throws {
    let outside = try await declared()

    try send(outside, 1)
    await waitForReviews(1)

    TestSessionRoot.record(in: host, window: 7, pane: NodeID(rawValue: 1))

    let inside = try await declared()

    try send(inside, 1)
    await waitForReviews(2)

    XCTAssertEqual(Set(host.controllerReviews.map(\.external)), [true, false])
  }

  // MARK: Unsafe mode

  /// Catches an external program that declares nothing acting before the user answers, being
  /// refused instead of held, or running after a Reject. Allow runs the held call, and Reject
  /// answers it with the refusal.
  func testAnUndeclaredProgramHoldsItsCallsInUnsafeMode() async throws {
    settings.set(.unsafe)

    let allowed = try await plain(name: "scratch")

    try send(allowed, 1)
    await waitForUndeclared(1)

    let review = try XCTUnwrap(host.undeclaredReviews.first)

    XCTAssertEqual(review.program?.path, ProcessInspection.executablePath(of: getpid()))
    XCTAssertEqual(review.program?.origin, "Not traced to a uniterm tab")
    XCTAssertEqual(windows.calls, [])

    XCTAssertNil(host.decideUndeclaredReview(review.id, .askEachUse))
    let t12 = try await reply(allowed, 1)
    XCTAssertTrue(isAnswered(t12))
    XCTAssertEqual(windows.callers.last?.source, .external(window: nil))

    let rejected = try await plain(name: "scratch")

    try send(rejected, 1)
    await waitForUndeclared(1)

    XCTAssertNil(
      host.decideUndeclaredReview(try XCTUnwrap(host.undeclaredReviews.first).id, .reject))
    let t13 = try await reply(rejected, 1)
    XCTAssertTrue(try XCTUnwrap(text(of: t13)).contains("rejected"))
  }

  /// Catches a held call that is lost when the mode switches to strict, or when the user revokes
  /// the program, which would leave one of its connection's slots held for good.
  func testHeldCallsAreAnsweredWhenTheModeSwitchesOrTheUserRevokes() async throws {
    settings.set(.unsafe)

    let switched = try await plain()

    try send(switched, 1)
    await waitForUndeclared(1)
    settings.set(.strict)

    let t14 = try await reply(switched, 1)
    XCTAssertTrue(try XCTUnwrap(text(of: t14)).contains("strict mode"))

    settings.set(.unsafe)

    let revoked = try await plain()

    try send(revoked, 1)
    await waitForUndeclared(1)

    let connection = try XCTUnwrap(host.undeclaredReviews.first).connection

    host.revokeControllers([connection])

    let t15 = try await reply(revoked, 1)
    XCTAssertTrue(try XCTUnwrap(text(of: t15)).contains("revoked"))
  }

  // MARK: Losing the link

  /// Catches a plain client in a tab that loses its ancestry being answered as an external program
  /// that declared nothing. Strict mode refuses it by name, and the refusal says it lost its link.
  func testAPlainClientThatLosesItsLinkIsRefusedByNameInStrictMode() async throws {
    let relay = try SocketRelay(path: host.instanceAddress, nested: true)

    defer { relay.stop() }

    let rootPID = try await relay.root()

    _ = try await relay.connected()

    let root = ProcessIdentity(
      pid: rootPID, started: try XCTUnwrap(ProcessInspection.startTime(of: rootPID)))

    host.recordSessionRoot(root, sessionGeneration: 1, window: 7, pane: NodeID(rawValue: 3))

    try await relay.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    _ = try await relay.read()
    try await relay.send(ScriptHelperMessage.begin(name: "nested").frame())
    try await relay.send(ScriptHelperMessage.request(id: 1, call: .listWindows).frame())

    guard case .reply(1, .ok) = try await relay.read() else {
      return XCTFail("the bound call had no answer")
    }

    try await relay.unparent()
    try await relay.send(ScriptHelperMessage.request(id: 2, call: .listWindows).frame())

    guard case .reply(2, .failure(.refused, let refused)) = try await relay.read() else {
      return XCTFail("the call after the link broke was not refused")
    }

    XCTAssertTrue(refused.contains("lost its link"), refused)
    XCTAssertTrue(refused.contains("declaration message"), refused)
    XCTAssertFalse(host.hasPendingWork)
  }

  /// Catches a declared client in a tab whose approval outlives its link. The approval ends with
  /// the link, and the program asks again as an external program, on a review of its own.
  func testADeclaredClientThatLosesItsLinkAsksAgainAsExternal() async throws {
    let relay = try SocketRelay(path: host.instanceAddress, nested: true)

    defer { relay.stop() }

    let rootPID = try await relay.root()

    _ = try await relay.connected()

    let root = ProcessIdentity(
      pid: rootPID, started: try XCTUnwrap(ProcessInspection.startTime(of: rootPID)))

    host.recordSessionRoot(root, sessionGeneration: 1, window: 7, pane: NodeID(rawValue: 3))

    try await relay.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    _ = try await relay.read()
    try await relay.send(ScriptHelperMessage.directDeclaration(Self.declaration()).frame())
    try await relay.send(ScriptHelperMessage.request(id: 1, call: .listWindows).frame())
    await waitForReviews(1)

    XCTAssertFalse(try XCTUnwrap(host.controllerReviews.first).external)
    await answer(try XCTUnwrap(host.controllerReviews.first).id, .allowForSession)

    guard case .reply(1, .ok) = try await relay.read() else {
      return XCTFail("the approved call had no answer")
    }

    try await relay.unparent()
    try await relay.send(ScriptHelperMessage.request(id: 2, call: .listWindows).frame())

    guard case .reply(2, .failure(.refused, let waiting)) = try await relay.read() else {
      return XCTFail("the call after the link broke was not refused")
    }

    XCTAssertTrue(waiting.contains("waits for your approval"), waiting)
    await waitForReviews(1)

    let review = try XCTUnwrap(host.controllerReviews.first)
    let claim = try XCTUnwrap(review.claims[try XCTUnwrap(review.waiting.first).connection])

    XCTAssertTrue(review.external)
    XCTAssertTrue(claim.origin.contains("no longer attached"), claim.origin)
  }

  // MARK: Held calls

  /// Catches a held call that is lost when the peer starts another executable, which would leave
  /// one of its connection's slots held for good. The call is answered with the refusal.
  func testAHeldCallIsAnsweredWhenThePeerExecsWhileItWaits() async throws {
    let relay = try SocketRelay(path: host.instanceAddress)

    defer { relay.stop() }

    _ = try await relay.connected()
    try await relay.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    _ = try await relay.read()
    try await relay.send(ScriptHelperMessage.directDeclaration(Self.declaration()).frame())
    try await relay.send(ScriptHelperMessage.request(id: 1, call: .listWindows).frame())
    await waitForReviews(1)

    _ = try await relay.exec()

    guard case .reply(1, .failure(.refused, let said)) = try await relay.read() else {
      return XCTFail("the held call was never answered")
    }

    XCTAssertTrue(said.contains("another executable"), said)
  }

  /// Catches a held call left unanswered when the review that held it is dropped with no text, as a
  /// link break drops it. Every path that drops a review answers the calls it held.
  func testAHeldCallIsAnsweredWhenItsReviewIsDroppedByALinkBreak() async throws {
    let peer = try await declared()

    try send(peer, 1)
    await waitForReviews(1)

    let waiting = try XCTUnwrap(host.controllerReviews.first).waiting[0].connection
    let connection = try XCTUnwrap(host.listener.findConnection(waiting))

    host.linkBroken(connection)

    let answered = try await reply(peer, 1)

    XCTAssertNotNil(text(of: answered))
  }

  /// Catches the same for an undeclared program's review.
  func testAHeldCallIsAnsweredWhenAnUndeclaredReviewIsDropped() async throws {
    settings.set(.unsafe)

    let peer = try await plain()

    try send(peer, 1)
    await waitForUndeclared(1)

    let waiting = try XCTUnwrap(host.undeclaredReviews.first).connection
    let connection = try XCTUnwrap(host.listener.findConnection(waiting))

    host.dropUndeclared(connection.id)

    let answered = try await reply(peer, 1)

    XCTAssertNotNil(text(of: answered))
  }

  /// Catches a held list with no bound. Calls past the cap are refused as busy, by name, and the
  /// ones before it still wait for the user.
  func testTheHeldCallsAreBounded() async throws {
    let peer = try await declared()

    try send(peer, 1)
    await waitForReviews(1)

    let id = try XCTUnwrap(host.controllerReviews.first).waiting[0].connection
    let connection = try XCTUnwrap(host.listener.findConnection(id))

    for number in 2...UInt32(ScriptHost.maxHeldCalls + 1) {
      host.handle(.request(connection, id: number, call: .listWindows))
    }

    XCTAssertEqual(host.heldRequests[id]?.count, ScriptHost.maxHeldCalls)

    host.handle(.request(connection, id: 99, call: .listWindows))

    let over = try await reply(peer, 99)

    guard case .failure(.busy, let said) = over else {
      return XCTFail("not refused as busy: \(over)")
    }

    XCTAssertTrue(said.contains("Too many"), said)
    XCTAssertEqual(host.heldRequests[id]?.count, ScriptHost.maxHeldCalls)
  }
}
