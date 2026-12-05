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

/// The command events through the host, as a raw peer reads them over the wire. The window layer
/// is the test, which records an invocation the way a palette row does. These prove what the host
/// keeps, who may read it, when a read answers, and every way a read ends. They cannot prove the
/// palette rows or the badge, which the window layer's own tests prove, and they time no wait with
/// a clock, since the host's timer is a stand-in the test fires.
@MainActor
final class ScriptCommandEventTests: XCTestCase {
  /// The timers the host asked for, which the test fires itself.
  private final class Timers {
    final class Timer {
      let seconds: Double
      let fire: @MainActor () -> Void
      var cancelled = false

      init(seconds: Double, fire: @escaping @MainActor () -> Void) {
        self.seconds = seconds
        self.fire = fire
      }
    }

    var made: [Timer] = []

    var live: [Timer] { made.filter { !$0.cancelled } }
  }

  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!
  private var peers: [FramedSocket] = []
  private let timers = Timers()

  private let next = DeclaredCommand(
    name: "next-slide", title: "Next Slide", keys: [try! ControllerKey(spelling: "right")])
  private let previous = DeclaredCommand(
    name: "previous-slide", title: "Previous Slide", keys: [try! ControllerKey(spelling: "left")])

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    windows = FakeWindowAPI()

    let center = StatusCenter()

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: windows, reaper: .inert)

    let timers = timers

    host.commandTimer = { seconds, fire in
      let timer = Timers.Timer(seconds: seconds, fire: fire)

      timers.made.append(timer)

      return { timer.cancelled = true }
    }

    host.start()

    recordTestProcessAsSessionRoot(host)
  }

  override func tearDown() async throws {
    for peer in peers { peer.shutdownAndClose() }

    host.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: Helpers

  private func connect() async throws -> FramedSocket {
    let peer = try await ScriptFixtures.openPeer(host: host)

    peers.append(peer)

    try peer.send(ScriptHelperMessage.begin(name: "bash").frame())

    return peer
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

  private func record(_ result: ScriptResult) throws -> [String: ScriptValue] {
    guard case .ok(let payload) = result, case .record(let fields) = try ScriptValue.decode(payload)
    else { throw Unexpected(text: "the call did not return a record: \(result)") }

    return fields
  }

  private func failure(_ result: ScriptResult) -> (ScriptFailureKind, String)? {
    if case .failure(let kind, let text) = result { return (kind, text) }

    return nil
  }

  private func integer(_ value: ScriptValue?) -> UInt64? {
    if case .integer(let number)? = value { return number }

    return nil
  }

  private func names(_ fields: [String: ScriptValue]) -> [String] {
    guard case .array(let events)? = fields["events"] else { return [] }

    return events.compactMap {
      if case .record(let event) = $0, case .string(let name)? = event["name"] { return name }

      return nil
    }
  }

  private func onlyConnection() throws -> UInt64 {
    try XCTUnwrap(host.controllers(actingFrom: 1, pane: NodeID(rawValue: 1)).first)
  }

  /// Admits the peer as a declared run holding `permissions`, and registers what it declared, as
  /// the review's answer does.
  @discardableResult
  private func admit(
    _ peer: FramedSocket, scopes: Set<ControllerPermission>? = nil,
    standing: Set<ControllerPermission>? = nil
  ) async throws -> UInt64 {
    _ = try await call(peer, 1, .postStatus(level: .info, text: "begin"))

    let connection = try onlyConnection()
    let declared = ControllerPermission.controllerCommands(
      ControllerCommandSet(commands: [next, previous]))
    let held = scopes ?? [.paneControl, declared]
    let found = try XCTUnwrap(host.listener.findConnection(connection))
    let token = try XCTUnwrap(found.peer.token)

    host.controllerRuns[connection] = ControllerRun(
      identity: ControllerIdentity(
        controllerID: "presenter.janet", version: "version", keyFingerprint: nil, artifact: .file),
      name: "Presenter", entryKind: .janet, entryPath: "main.janet", scopes: held,
      approval: .session, standing: standing ?? held, pid: getpid(),
      generation: token.pidVersion, connection: connection, sourceRoot: TestSessionRoot.identity,
      window: 1, pane: NodeID(rawValue: 1), snapshot: directory)

    host.registerCommands(for: try XCTUnwrap(host.controllerRuns[connection]))

    return connection
  }

  private func invoke(_ connection: UInt64, _ name: String = "next-slide") -> Bool {
    host.recordCommandEvent(
      connection: connection, command: name, pane: "p:1", window: "w:1", input: .palette)
  }

  // MARK: Registering

  /// Catches a run with no command power that still gets commands. A run that declared only pane
  /// control registers nothing, lists nothing, records nothing, and its read is refused by name.
  func testARunWithoutThePowerRegistersNoCommandAndItsReadIsRefused() async throws {
    let peer = try await connect()
    let connection = try await admit(peer, scopes: [.paneControl], standing: [.paneControl])

    XCTAssertTrue(host.commandRuns.isEmpty)
    XCTAssertEqual(host.controllerCommands(of: connection), [])
    XCTAssertFalse(invoke(connection))

    let refused = try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(refused)?.0, .refused)
    XCTAssertTrue(failure(refused)?.1.contains("controller-commands") == true, "\(refused)")
  }

  /// Catches a run that declared commands and was never given them. The review's answer, not the
  /// declaration, gives the power, so a declared run whose standing lacks it registers nothing.
  func testADeclaredRunTheUserHasNotGivenThePowerRegistersNothing() async throws {
    let peer = try await connect()
    let declared = ControllerPermission.controllerCommands(
      ControllerCommandSet(commands: [next]))
    let connection = try await admit(
      peer, scopes: [.paneControl, declared], standing: [.paneControl])

    XCTAssertTrue(host.commandRuns.isEmpty)
    XCTAssertEqual(host.controllerCommands(of: connection), [])

    let refused = try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(refused)?.0, .refused)
  }

  /// Catches a program that is no controller run reading someone's events.
  func testAProgramThatIsNoRunCannotReadCommandEvents() async throws {
    let peer = try await connect()

    _ = try await call(peer, 1, .postStatus(level: .info, text: "begin"))

    let refused = try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(refused)?.0, .refused)
  }

  // MARK: Reading

  /// Catches an invocation that records nothing, or a read that returns more than it should. A
  /// read from now returns no events, the invocation then shows in the next read with its name, its
  /// pane, and its input, and the same read again returns it again, since a read only looks.
  func testAnInvocationIsRecordedAndEveryReadFromTheSameCursorSeesIt() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)

    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))

    XCTAssertEqual(names(head), [])
    XCTAssertEqual(head["dropped"], .integer(0))
    XCTAssertEqual(head["commands"], .array([.string("next-slide"), .string("previous-slide")]))

    let start = try XCTUnwrap(integer(head["cursor"]))

    XCTAssertTrue(invoke(connection))

    for id: UInt32 in [3, 4] {
      let read = try record(
        try await call(peer, id, .readCommandEvents(cursor: start, timeoutMilliseconds: 0)))

      XCTAssertEqual(names(read), ["next-slide"])
      XCTAssertEqual(integer(read["cursor"]), start + 1)

      guard case .array(let events)? = read["events"], case .record(let event) = events[0] else {
        return XCTFail("no event")
      }

      XCTAssertEqual(event["pane"], .string("p:1"))
      XCTAssertEqual(event["input"], .string("palette"))
    }
  }

  /// Catches a command nobody declared that records, and a name the palette cannot have made.
  func testACommandTheRunNeverDeclaredRecordsNothing() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)

    XCTAssertFalse(invoke(connection, "go-to-slide"))
    XCTAssertFalse(invoke(connection, "Next-Slide"))
    XCTAssertEqual(host.commandRuns[connection]?.recorded, 0)
  }

  /// Catches a read that holds its answer for an event, answers late, or leaves its timer behind.
  /// The read waits, the invocation answers it at once, and the timer it made is cancelled.
  func testAWaitingReadIsAnsweredByTheInvocationAndItsTimerIsCancelled() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    try send(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 5_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    XCTAssertEqual(timers.live.map(\.seconds), [5])
    XCTAssertTrue(windows.askedForms.isEmpty, "a read waits in the host, not in a window's table")

    XCTAssertTrue(invoke(connection, "previous-slide"))

    let read = try record(try await reply(peer, 3))

    XCTAssertEqual(names(read), ["previous-slide"])
    XCTAssertEqual(timers.live.count, 0)
    XCTAssertNil(host.commandReads[connection])
  }

  /// Catches a read that never times out. The timer fires, and the read answers with no events and
  /// the cursor it had.
  func testAWaitingReadTimesOutWithNoEventsAndItsCursor() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    try send(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 250))
    expect(await waitUntil { self.timers.live.count == 1 })

    timers.live[0].fire()

    let read = try record(try await reply(peer, 3))

    XCTAssertEqual(names(read), [])
    XCTAssertEqual(integer(read["cursor"]), start)
    XCTAssertNil(host.commandReads[connection])
  }

  /// Catches a cursor past the newest event, one from another run, and a forged one. Each is
  /// refused as a bad argument, and the host stays up.
  func testACursorPastTheNewestOrFromBeforeTheRunIsRefused() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    let past = try await call(
      peer, 3, .readCommandEvents(cursor: start + 1, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(past)?.0, .badArgument)
    XCTAssertTrue(failure(past)?.1.contains("past the newest") == true, "\(past)")

    let before = try await call(
      peer, 4, .readCommandEvents(cursor: 5, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(before)?.0, .badArgument)
    XCTAssertTrue(failure(before)?.1.contains("before this run") == true, "\(before)")

    let zero = try await call(peer, 5, .readCommandEvents(cursor: 0, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(zero)?.0, .badArgument, "a cursor of a run that never was")

    // A second run of the same host gets another epoch, so the first run's cursor names nothing.
    host.registerCommands(for: try XCTUnwrap(host.controllerRuns[connection]))

    let stale = try await call(
      peer, 6, .readCommandEvents(cursor: start, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(stale)?.0, .badArgument)
  }

  /// Catches a drop count that goes wrong when the buffer wraps. Past the 256 the buffer holds, the
  /// oldest are dropped, and a read from the start counts exactly them. A read replies with as many
  /// events as fit, so the cursor moves only past what it returned, and the rest wait.
  func testTheDroppedCountStaysRightAfterTheBufferWraps() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    for _ in 0..<300 { XCTAssertTrue(invoke(connection)) }

    XCTAssertEqual(host.commandRuns[connection]?.events.count, 256)

    let first = try record(
      try await call(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 0)))

    XCTAssertEqual(first["dropped"], .integer(44))
    XCTAssertEqual(names(first).count, RunCommands.eventsPerReply)
    XCTAssertEqual(integer(first["cursor"]), start + 44 + UInt64(RunCommands.eventsPerReply))

    let second = try record(
      try await call(
        peer, 4,
        .readCommandEvents(cursor: integer(first["cursor"]), timeoutMilliseconds: 0)))

    XCTAssertEqual(second["dropped"], .integer(0))
    XCTAssertEqual(names(second).count, RunCommands.eventsPerReply)

    var cursor = try XCTUnwrap(integer(second["cursor"]))
    var seen = 44 + 2 * RunCommands.eventsPerReply
    var id: UInt32 = 5

    while seen < 300 {
      let read = try record(
        try await call(peer, id, .readCommandEvents(cursor: cursor, timeoutMilliseconds: 0)))

      XCTAssertEqual(read["dropped"], .integer(0))

      seen += names(read).count
      cursor = try XCTUnwrap(integer(read["cursor"]))
      id += 1
    }

    XCTAssertEqual(seen, 300)
    XCTAssertEqual(cursor, start + 300)
  }

  /// Catches a stalled controller that holds up the user. A controller that never reads, with a
  /// buffer past its bound, still lists its commands and takes each invocation, with nothing waiting.
  func testAControllerThatNeverReadsNeverDelaysTheCommandsOrTheInvocations() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)

    for _ in 0..<1_000 {
      XCTAssertEqual(
        host.controllerCommands(of: connection).map(\.name),
        [
          "next-slide", "previous-slide",
        ])
      XCTAssertTrue(invoke(connection))
    }

    XCTAssertEqual(host.commandRuns[connection]?.events.count, RunCommands.bufferLimit)
    XCTAssertTrue(timers.made.isEmpty)
  }

  // MARK: Ending

  /// Catches a read that outlives its run. Ending authority removes the commands at once and fails
  /// the read as ended, with no events and no timer left.
  func testEndingAuthorityRemovesTheCommandsAndFailsTheWaitingRead() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    XCTAssertTrue(invoke(connection))

    try send(peer, 3, .readCommandEvents(cursor: start + 1, timeoutMilliseconds: 30_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    host.authorityEnded(connection)

    let ended = try await reply(peer, 3)

    XCTAssertEqual(failure(ended)?.0, .ended)
    XCTAssertEqual(host.controllerCommands(of: connection), [])
    XCTAssertFalse(invoke(connection))
    XCTAssertEqual(timers.live.count, 0)
    XCTAssertNil(host.commandRuns[connection])
  }

  /// Catches an interrupted read that keeps its in-flight slot. A script cut out of a read sends a
  /// cancel, which fails the waiting read as ended and answers at once. Done more times in a row
  /// than a connection has slots, the next call is still read and answered, and no timer is left.
  func testCancelledReadsGiveTheirSlotsBackSoTheConnectionCanGoOn() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))
    var id: UInt32 = 10

    for _ in 0..<(ScriptConnection.maxInFlight + 4) {
      let read = id
      let cancel = id + 1

      id += 2
      try send(peer, read, .readCommandEvents(cursor: start, timeoutMilliseconds: 30_000))
      expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })
      try send(peer, cancel, .cancelCommandEvents)

      let ended = try await reply(peer, read)
      let cancelled = try await reply(peer, cancel)

      XCTAssertEqual(failure(ended)?.0, .ended)
      XCTAssertEqual(cancelled, .ok(Data()))
      XCTAssertNil(host.commandReads[connection])
    }

    XCTAssertEqual(timers.live.count, 0)

    XCTAssertTrue(invoke(connection))

    let after = try record(
      try await call(peer, id, .readCommandEvents(cursor: start, timeoutMilliseconds: 0)))

    XCTAssertEqual(names(after), ["next-slide"])
  }

  /// Catches a revoked run that keeps its commands. The user's revoke runs the same path.
  func testRevokingTheRunEndsItsCommandsAndItsWaitingRead() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    try send(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 30_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    host.revokeControllers([connection])

    let ended = try await reply(peer, 3)

    XCTAssertEqual(failure(ended)?.0, .ended)
    XCTAssertEqual(host.controllerCommands(of: connection), [])
    XCTAssertFalse(invoke(connection))
  }

  /// Catches a closed window that leaves its run's commands. The window a run started in closing
  /// ends them, and fails the read at once, without waiting out its timeout.
  func testClosingTheSourceWindowEndsTheCommandsAndFailsTheWaitingRead() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    try send(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 30_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    host.windowClosed(1)

    let ended = try await reply(peer, 3)

    XCTAssertEqual(failure(ended)?.0, .ended)
    XCTAssertEqual(host.controllerCommands(of: connection), [])
  }

  /// Catches a pending read that waits out its timeout when its source session ends. The terminal
  /// session the run started in ending takes the run's authority, and the read fails as ended at
  /// once. The timer never fires.
  func testTheSourceSessionEndingFailsAPendingReadWithoutItsTimeout() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    try send(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 30_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    host.removeSessionRoot(TestSessionRoot.identity, window: 1, pane: NodeID(rawValue: 1))

    let ended = try await reply(peer, 3)

    XCTAssertEqual(failure(ended)?.0, .ended)
    XCTAssertEqual(timers.live.count, 0)
  }

  /// Catches a caller that lost the power and still gets events. The check runs again as a read
  /// completes: a read that arrives with events waiting, and a read that waits and times out, each
  /// fail as ended and return none.
  func testACallerThatLostThePowerGetsNoEventsFromAnyRead() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    XCTAssertTrue(invoke(connection))

    try send(peer, 3, .readCommandEvents(cursor: start + 1, timeoutMilliseconds: 5_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    host.controllerRuns[connection]?.standing = [.paneControl]
    timers.live[0].fire()

    let late = try await reply(peer, 3)

    XCTAssertEqual(failure(late)?.0, .ended)
    XCTAssertEqual(failure(late)?.1, ScriptHost.commandPowerEndedText)

    let waiting = try await call(
      peer, 4, .readCommandEvents(cursor: start, timeoutMilliseconds: 0))

    XCTAssertEqual(failure(waiting)?.0, .refused, "events were waiting, and none came back")
    XCTAssertNil(try? record(waiting))
  }

  /// Catches a stale invocation that records. Once the run ended, a row the palette still showed
  /// records nothing.
  func testAnInvocationAfterTheRunEndedRecordsNothing() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)

    host.revokeControllers([connection])

    XCTAssertFalse(invoke(connection))
    XCTAssertTrue(host.commandRuns.isEmpty)
  }

  // MARK: Keys

  /// Catches a key invocation that reads as something else, or a drop told on every press. The
  /// event's input is the key's canonical spelling. The first loss of each key in a run is told, a
  /// second loss of the same key is not, another key is, and a run that begins again, or one that
  /// ended, starts afresh or tells nothing.
  func testAKeyEventCarriesItsSpellingAndEachDropIsToldOncePerRun() async throws {
    let peer = try await connect()
    let connection = try await admit(peer)
    let right = try ControllerKey(spelling: "right")
    let left = try ControllerKey(spelling: "left")

    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    XCTAssertTrue(
      host.recordCommandEvent(
        connection: connection, command: "next-slide", pane: "p:1", window: "w:2",
        input: .key(try ControllerKey(spelling: "cmd-shift-right-bracket"))))

    let read = try record(
      try await call(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 0)))

    guard case .array(let events)? = read["events"], case .record(let event) = events[0] else {
      return XCTFail("no event")
    }

    XCTAssertEqual(event["input"], .string("cmd-shift-right-bracket"))
    XCTAssertEqual(event["window"], .string("w:2"))

    XCTAssertTrue(host.noteDroppedKey(connection: connection, key: right))
    XCTAssertFalse(host.noteDroppedKey(connection: connection, key: right))
    XCTAssertFalse(host.noteDroppedKey(connection: connection, key: right))
    XCTAssertTrue(host.noteDroppedKey(connection: connection, key: left))

    host.registerCommands(for: try XCTUnwrap(host.controllerRuns[connection]))

    XCTAssertTrue(
      host.noteDroppedKey(connection: connection, key: right), "a new run was not told afresh")

    host.revokeControllers([connection])

    XCTAssertFalse(host.noteDroppedKey(connection: connection, key: right))
  }

  // MARK: The menu bar's commands

  private let rerun = DeclaredCommand(name: "rerun", title: "Rerun")
  private let pick = DeclaredCommand(name: "pick-build", title: "Recent Builds")

  /// Admits a run that holds the menu bar's kind alone, with no pane control and no palette kind.
  private func admitMenuOnly(_ peer: FramedSocket) async throws -> UInt64 {
    try await admit(
      peer, scopes: [.menuBar([rerun, pick])], standing: [.menuBar([rerun, pick])])
  }

  private func firstEvent(_ read: [String: ScriptValue]) throws -> [String: ScriptValue] {
    guard case .array(let events)? = read["events"], case .record(let event) = events.last else {
      throw Unexpected(text: "the read held no event: \(read)")
    }

    return event
  }

  /// Catches a menu-only run that cannot read, or an event that invents a pane or a window. The run
  /// holds only the menu bar's kind. Its read works, its declared names count, an action's event
  /// has no value field, and a chosen entry's value comes back exactly as set, with no pane and no
  /// window on the wire.
  func testAMenuOnlyRunReadsItsEventsWithNoPaneNoWindowAndTheEntrysValue() async throws {
    let peer = try await connect()
    let connection = try await admitMenuOnly(peer)

    XCTAssertNil(
      host.commandReadRefusal(on: try XCTUnwrap(host.listener.findConnection(connection))))

    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    XCTAssertEqual(head["commands"], .array([.string("rerun"), .string("pick-build")]))

    XCTAssertTrue(host.recordMenuBarEvent(connection: connection, command: "rerun", value: nil))

    let action = try firstEvent(
      try record(
        try await call(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 0))))

    XCTAssertEqual(action["name"], .string("rerun"))
    XCTAssertEqual(action["input"], .string("menu-bar"))
    XCTAssertEqual(Set(action.keys), ["name", "input"], "pane, window, and value are absent")

    let spoken = "build #41 \u{2014} naïve \"quoted\""

    XCTAssertTrue(
      host.recordMenuBarEvent(connection: connection, command: "pick-build", value: spoken))

    let chosen = try firstEvent(
      try record(
        try await call(peer, 4, .readCommandEvents(cursor: start + 1, timeoutMilliseconds: 0))))

    XCTAssertEqual(chosen["value"], .string(spoken))
    XCTAssertEqual(Set(chosen.keys), ["name", "input", "value"])
  }

  /// Catches a drop-down command that reaches the palette or the keys, and a palette command that a
  /// menu choice can invoke. A run with both kinds lists only its palette commands, a menu-only
  /// name is no palette command, and a name in both kinds records from either place with its input.
  func testMenuCommandsNeverReachThePaletteAndEachPlaceRecordsOnlyItsOwn() async throws {
    let peer = try await connect()
    let shared = DeclaredCommand(name: "next-slide", title: "Next")
    let connection = try await admit(
      peer,
      scopes: [
        .paneControl, .controllerCommands(ControllerCommandSet(commands: [next])),
        .menuBar([shared, rerun]),
      ])

    XCTAssertEqual(host.controllerCommands(of: connection).map(\.title), ["Next Slide"])
    XCTAssertFalse(invoke(connection, "rerun"), "a menu-only name was invoked as a palette one")
    XCTAssertFalse(
      host.recordMenuBarEvent(connection: connection, command: "previous-slide", value: nil))

    XCTAssertTrue(invoke(connection, "next-slide"))
    XCTAssertTrue(
      host.recordMenuBarEvent(connection: connection, command: "next-slide", value: nil))

    let events = try XCTUnwrap(host.commandRuns[connection]?.events)

    XCTAssertEqual(events.map(\.input), ["palette", "menu-bar"])
    XCTAssertEqual(events.map(\.name), ["next-slide", "next-slide"])

    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))

    XCTAssertEqual(
      head["commands"], .array([.string("next-slide"), .string("rerun")]),
      "a name in both kinds is listed once")
  }

  /// Catches a click that records while the run is stopped, and a value past its bound that is
  /// cut or kept. The run's observed stop drops the choice, a continue brings the rows back, and a
  /// value of 257 bytes records nothing.
  func testAStoppedRunAndAnOverlongValueRecordNothing() async throws {
    let peer = try await connect()
    let connection = try await admitMenuOnly(peer)

    host.stoppedPeers.insert(connection)

    XCTAssertFalse(host.recordMenuBarEvent(connection: connection, command: "rerun", value: nil))

    host.stoppedPeers.remove(connection)

    XCTAssertFalse(
      host.recordMenuBarEvent(
        connection: connection, command: "pick-build",
        value: String(repeating: "v", count: ScriptHost.maxMenuBarValueBytes + 1)))
    XCTAssertTrue(
      host.recordMenuBarEvent(
        connection: connection, command: "pick-build",
        value: String(repeating: "v", count: ScriptHost.maxMenuBarValueBytes)))
    XCTAssertEqual(host.commandRuns[connection]?.recorded, 1)
  }

  /// Catches a pending read of a menu-only run that outlives the run. Revocation fails it as ended,
  /// and a choice after it records nothing.
  func testAPendingReadOfAMenuOnlyRunFailsAsEndedWhenTheRunIsRevoked() async throws {
    let peer = try await connect()
    let connection = try await admitMenuOnly(peer)
    let head = try record(
      try await call(peer, 2, .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))
    let start = try XCTUnwrap(integer(head["cursor"]))

    try send(peer, 3, .readCommandEvents(cursor: start, timeoutMilliseconds: 5_000))
    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 })

    host.revokeControllers([connection])

    let ended = try await reply(peer, 3)

    XCTAssertEqual(failure(ended)?.0, .ended)
    XCTAssertFalse(host.recordMenuBarEvent(connection: connection, command: "rerun", value: nil))
  }

  /// Catches the seam the menu bar joined by name. The real kind declares for the menu bar's place
  /// only, so it grants the read and the names and leaves the palette's list alone.
  func testTheMenuBarKindJoinsThePowerAndTheDeclaredNamesForItsOwnPlace() {
    let menu = ControllerPermission.menuBar([rerun])
    let declarers = CommandDeclarers.current

    XCTAssertTrue(declarers.holdsPower([menu]))
    XCTAssertTrue(
      declarers.holdsPower([.menuBar]), "a bare kind declares no commands, and holds the power")
    XCTAssertEqual(declarers.declaredCommands([menu], in: .menuBar), [rerun])
    XCTAssertEqual(declarers.declaredCommands([menu], in: .palette), [])
    XCTAssertTrue([menu].holdsGrant(.menuBar))
    XCTAssertFalse([ControllerPermission.paneControl].holdsGrant(.menuBar))
  }

  // MARK: The second declarer

  /// Catches the power check and the declared commands accepting only the one kind. A stand-in kind
  /// that declares commands too joins both, so a run holding only it can read, and its names count
  /// as declared. A second kind built later joins the same list.
  func testASecondCommandDeclaringKindJoinsThePowerAndTheDeclaredNames() throws {
    let declare: CommandDeclarers.Declaration = { permission in
      guard case .capability("stand-in-menu") = permission.kind else { return nil }

      return [DeclaredCommand(name: "refresh", title: "Refresh")]
    }
    let standIn = CommandDeclarers([declare])
    let both = CommandDeclarers.current.adding(declare)
    let commands = ControllerPermission.controllerCommands(
      ControllerCommandSet(commands: [next]))
    let menu = ControllerPermission.capability("stand-in-menu")

    XCTAssertTrue(CommandDeclarers.current.holdsPower([commands]))
    XCTAssertFalse(CommandDeclarers.current.holdsPower([menu, .paneControl]))
    XCTAssertTrue(standIn.holdsPower([menu]))
    XCTAssertFalse(standIn.holdsPower([commands]))
    XCTAssertTrue(both.holdsPower([menu]))
    XCTAssertTrue(both.holdsPower([commands]))
    XCTAssertFalse(both.holdsPower([.paneControl]))
    XCTAssertEqual(
      both.declaredCommands([commands, menu]).map(\.name).sorted(), ["next-slide", "refresh"])
    XCTAssertEqual(
      CommandDeclarers.current.declaredCommands([commands, menu]).map(\.name), ["next-slide"])
  }
}

private struct Unexpected: Error {
  let text: String
}
