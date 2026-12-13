import AppKit
import AppletFixtures
import XCTest

@testable import AppletKit

/// Shared dispatch, the one path every applet command takes, from a remote caller or an exec
/// driver alike. The queue is stepped by hand, so each test controls exactly when delivery runs.
///
/// These prove the order of the checks, delivery in order within a per-turn bound, the second
/// authority check at delivery, and that an applet with no commands refuses them all. They cannot
/// prove who the caller is. The window's and the driver's tests prove that.
@MainActor
final class ControlDispatcherTests: XCTestCase {
  private var pending: [@MainActor () -> Void] = []

  private func dispatcher(
    perTurn: Int = 32, queued: Int = 256, pendingLimit: Int = 64, perCaller: Int = 16
  ) -> ControlDispatcher {
    ControlDispatcher(
      maximumQueued: queued, deliveriesPerTurn: perTurn, maximumPending: pendingLimit,
      maximumPendingPerCaller: perCaller
    ) { [weak self] body in
      self?.pending.append(body)
    }
  }

  private func turn() {
    let bodies = pending
    pending = []
    for body in bodies { body() }
  }

  private func submission(
    _ name: String, _ arguments: JSONValue = .object([:]), type: String = SlidesFixture.typeID,
    version: AppletSchemaVersion = AppletSchemaVersion(0, 0)
  ) -> AppletCommandSubmission {
    AppletCommandSubmission(
      appletType: type, schemaVersion: version, name: name, arguments: arguments)
  }

  private func deck(_ titles: [String]) -> JSONValue {
    .object(["titles": .array(titles.map(JSONValue.string))])
  }

  /// Catches a check that runs out of order or not at all: each refused submission must be
  /// answered at once, with the right code, and leave the applet unchanged.
  func testEveryCheckRefusesBeforeAnyEffect() {
    let dispatch = dispatcher()
    let applet = SlidesFixture()
    var codes: [AppletCommandError.Code] = []

    let refused: [(AppletCommandSubmission, ControlDispatcher.Authority)] = [
      (submission("set-deck", deck(["a"])), { AppletCommandError(.refused, "no") }),
      (submission("set-deck", deck(["a"]), type: "fixture-chart"), { nil }),
      (submission("set-deck", deck(["a"]), version: AppletSchemaVersion(2, 0)), { nil }),
      (submission("set-deck", deck(["a"]), version: AppletSchemaVersion(1, 0)), { nil }),
      (submission("set-deck", deck(["a"]), version: AppletSchemaVersion(0, 1)), { nil }),
      (submission("launch-run"), { nil }),
      (submission("set-deck", .object(["titles": .string("a")])), { nil }),
      (submission("set-deck", .object(["titles": .array([]), "extra": .bool(true)])), { nil }),
      (submission("show-slide", .object(["index": .number(1.5)])), { nil }),
      (submission("show-slide", .array([])), { nil }),
    ]

    for (submitted, authority) in refused {
      dispatch.submit(submitted, to: applet, authority: authority) { result in
        if case .failure(let error) = result { codes.append(error.code) }
      }
    }

    XCTAssertEqual(
      codes,
      [
        .refused, .unsupportedApplet, .unsupportedVersion, .unsupportedVersion, .unsupportedVersion,
        .unknownCommand, .badArgument, .badArgument, .badArgument, .badArgument,
      ])
    XCTAssertEqual(dispatch.queuedCount, 0)
    XCTAssertTrue(pending.isEmpty)
    XCTAssertEqual(applet.titles, [])
  }

  /// Catches a retired name that runs, falls through to the generic unknown reply, or reads its
  /// arguments first. It is refused by name with the replacement's text, after the version check,
  /// before the arguments, and never queued.
  func testARetiredNameIsRefusedByNameAfterTheVersionCheckAndBeforeAnyArgument() {
    let dispatch = dispatcher()
    let applet = CostlyFixture()
    var results: [Result<JSONValue, AppletCommandError>] = []

    for submitted in [
      submission("old", .object(["tag": .string("a")]), type: CostlyFixture.typeID),
      submission("old", .array([]), type: CostlyFixture.typeID),
      submission(
        "old", .object(["junk": .bool(true)]), type: CostlyFixture.typeID,
        version: AppletSchemaVersion(1, 0)),
      submission("gone", type: CostlyFixture.typeID),
    ] {
      dispatch.submit(submitted, to: applet, authority: { nil }, reply: { results.append($0) })
    }

    guard case .failure(let first) = results[0], case .failure(let second) = results[1],
      case .failure(let version) = results[2], case .failure(let unknown) = results[3]
    else { return XCTFail("a command ran: \(results)") }

    for error in [first, second] {
      XCTAssertEqual(error.code, .unknownCommand)
      XCTAssertEqual(error.reason, "retired")
      XCTAssertTrue(error.message.contains("retired the command \"old\""), error.message)
      XCTAssertTrue(error.message.contains("heavy, which does the work"), error.message)
    }

    XCTAssertEqual(version.code, .unsupportedVersion)
    XCTAssertEqual(unknown.code, .unknownCommand)
    XCTAssertNil(unknown.reason)
    XCTAssertEqual(dispatch.queuedCount, 0)
    XCTAssertTrue(applet.arrived.isEmpty)
  }

  /// Catches a schema that lists a name as both live and retired, which would make the retired
  /// refusal shadow a working command.
  func testASchemaCannotRetireALiveName() {
    let retired = CostlyFixture.schema.retired.map(\.name)
    let live = CostlyFixture.schema.commands.map(\.name)

    XCTAssertTrue(Set(retired).isDisjoint(with: live))
    XCTAssertEqual(CostlyFixture.schema.retiredCommand(named: "old")?.name, "old")
    XCTAssertNil(CostlyFixture.schema.retiredCommand(named: "heavy"))
  }

  /// Catches a flood of costly commands that reaches the applet in one main-thread turn. Each turn
  /// delivers one, the commands behind it wait in order, a light command ahead of it is not held,
  /// a drain is rescheduled so the run loop turns between the heavy ones, and every command is
  /// answered exactly once.
  func testAtMostOneCostlyCommandIsDeliveredPerTurnInOrderWithEveryReply() {
    let dispatch = dispatcher()
    let applet = CostlyFixture()
    var answers: [String: Int] = [:]
    var scheduled = 0

    for (name, tag) in [
      ("light", "l1"), ("heavy", "h1"), ("heavy", "h2"), ("light", "l2"), ("heavy", "h3"),
      ("light", "l3"),
    ] {
      dispatch.submit(
        submission(name, .object(["tag": .string(tag)]), type: CostlyFixture.typeID), to: applet,
        authority: { nil },
        reply: { result in
          if case .success = result { answers[tag, default: 0] += 1 }
        })
    }

    var arrivals: [[String]] = []

    while !pending.isEmpty {
      scheduled += 1
      turn()
      arrivals.append(applet.arrived)
    }

    XCTAssertEqual(
      applet.arrived, ["light:l1", "heavy:h1", "heavy:h2", "light:l2", "heavy:h3", "light:l3"])
    XCTAssertEqual(
      arrivals.map(\.count), [2, 4, 6],
      "a turn delivers up to and including one costly command, and stops before the next")
    XCTAssertEqual(scheduled, 3)
    XCTAssertEqual(answers, ["l1": 1, "h1": 1, "h2": 1, "l2": 1, "h3": 1, "l3": 1])
    XCTAssertEqual(dispatch.queuedCount, 0)
  }

  /// Catches a stopped drain that loses its place. A costly command that waits keeps its slot and
  /// the queue's order, and the commands that were behind it have not been delivered.
  func testACostlyCommandThatWaitsKeepsItsPlaceAtTheHeadOfTheQueue() {
    let dispatch = dispatcher()
    let applet = CostlyFixture()

    for tag in ["h1", "h2", "h3"] {
      dispatch.submit(
        submission("heavy", .object(["tag": .string(tag)]), type: CostlyFixture.typeID),
        to: applet, authority: { nil }, reply: { _ in })
    }

    turn()

    XCTAssertEqual(applet.arrived, ["heavy:h1"])
    XCTAssertEqual(dispatch.queuedCount, 2)
    XCTAssertEqual(pending.count, 1, "the drain is scheduled again")
  }

  /// Catches a grant revoked between validation and delivery that still takes effect.
  func testAuthorityRevokedAfterValidationLeavesNoEffect() {
    let dispatch = dispatcher()
    let applet = SlidesFixture()
    let allowed = Flag()
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission("set-deck", deck(["a"])), to: applet,
      authority: { allowed.on ? nil : AppletCommandError(.refused, "revoked") },
      reply: { result = $0 })

    XCTAssertNil(result)
    allowed.on = false
    turn()

    XCTAssertEqual(result, .failure(AppletCommandError(.refused, "revoked")))
    XCTAssertEqual(applet.titles, [])
  }

  /// Catches commands delivered out of order, or a flood delivered in one main-thread turn.
  func testDeliveryIsInOrderAndBoundedPerTurn() {
    let dispatch = dispatcher(perTurn: 2)
    let applet = SlidesFixture()
    var replies: [Int] = []

    dispatch.submit(
      submission("set-deck", deck(["a", "b", "c", "d", "e"])), to: applet, authority: { nil },
      reply: { _ in })

    for index in [3, 1, 4, 0] {
      dispatch.submit(
        submission("show-slide", .object(["index": .number(Double(index))])), to: applet,
        authority: { nil },
        reply: { result in
          if case .success(.object(let fields)) = result, case .number(let shown)? = fields["index"]
          {
            replies.append(Int(shown))
          }
        })
    }

    turn()
    XCTAssertEqual(replies, [3])
    turn()
    XCTAssertEqual(replies, [3, 1, 4])
    turn()
    XCTAssertEqual(replies, [3, 1, 4, 0])
    XCTAssertEqual(applet.index, 0)
  }

  /// Catches a queue that grows without bound, or a refusal past the bound that drops a command
  /// with no answer.
  func testAFullQueueRefusesWithBusyAndAnswersEveryCommand() {
    let dispatch = dispatcher(queued: 3)
    let applet = SlidesFixture()
    var answers: [AppletCommandError.Code?] = []

    for _ in 0..<5 {
      dispatch.submit(
        submission("status"), to: applet, authority: { nil },
        reply: { result in
          switch result {
          case .success: answers.append(nil)
          case .failure(let error): answers.append(error.code)
          }
        })
    }

    XCTAssertEqual(answers, [.busy, .busy])
    turn()
    XCTAssertEqual(answers, [.busy, .busy, nil, nil, nil])
  }

  /// Catches an applet error that is reported as success, or an applet error that changes state.
  func testAnAppletErrorChangesNothing() {
    let dispatch = dispatcher()
    let applet = SlidesFixture()
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(submission("set-deck", deck(["only"])), to: applet) {
      nil
    } reply: { _ in
    }
    dispatch.submit(submission("show-slide", .object(["index": .number(5)])), to: applet) {
      nil
    } reply: {
      result = $0
    }
    turn()

    guard case .failure(let error)? = result else {
      return XCTFail("\(String(describing: result))")
    }

    XCTAssertEqual(error.code, .badArgument)
    XCTAssertEqual(applet.index, 0)
  }

  /// Catches an applet without the hook, such as a terminal or a REPL, taking a command.
  func testAnAppletWithNoCommandsRefusesEveryCommand() {
    let dispatch = dispatcher()
    let applet = PlaceholderApplet(
      keeping: AppletDescription(type: "x", version: 1, payload: .null), reason: "synthetic")
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(submission("status", type: "placeholder"), to: applet) {
      nil
    } reply: {
      result = $0
    }

    XCTAssertEqual(
      result, .failure(AppletCommandError(.refused, "this pane's applet takes no commands")))
  }

  // MARK: Schema versions

  /// Catches a version check that stays an exact match, or one that lets a newer minor or another
  /// major run. This tests the rule for a declared-stable schema. The applet claims 1.2, so 1.0 through 1.2 run and 1.3, 2.0, and 0.9 are refused
  /// before any effect, with a message that names both versions.
  func testADeclaredStableAppletTakesItsMajorAndAnyMinorUpToItsOwn() {
    let dispatch = dispatcher()
    let applet = NotesFixture()
    var outcomes: [String] = []

    applet.schemaVersion = AppletSchemaVersion(1, 2)

    for (major, minor) in [(1, 0), (1, 2), (1, 3), (2, 0), (0, 9)] {
      dispatch.submit(
        submission(
          "set-notes", .object(["text": .string("v\(major).\(minor)")]), type: NotesFixture.typeID,
          version: AppletSchemaVersion(major, minor)),
        to: applet, authority: { nil },
        reply: { result in
          switch result {
          case .success: outcomes.append("ran")
          case .failure(let error): outcomes.append("\(error.code.rawValue): \(error.message)")
          }
        })
    }

    XCTAssertEqual(dispatch.queuedCount, 2, "only the accepted versions were queued")
    XCTAssertEqual(outcomes.count, 3, "the refusals were answered at once")
    XCTAssertTrue(outcomes.allSatisfy { $0.hasPrefix("unsupported-version") })
    XCTAssertTrue(outcomes[0].contains("1.3") && outcomes[0].contains("minor up to 2"), outcomes[0])
    XCTAssertTrue(outcomes[1].contains("2.0") && outcomes[1].contains("version 1"), outcomes[1])
    XCTAssertEqual(applet.text, "", "a refused version had an effect")

    turn()

    XCTAssertEqual(outcomes.suffix(2), ["ran", "ran"])
    XCTAssertEqual(applet.text, "v1.2")
  }

  // MARK: Pending replies

  private struct Waiting {
    let dispatch: ControlDispatcher
    let applet: NotesFixture
    let allowed: Flag
    let results: Results
  }

  @MainActor
  private final class Results {
    var all: [String: Result<JSONValue, AppletCommandError>] = [:]
  }

  private func wait(
    _ tag: String, for text: String, on setup: Waiting, allowed: Flag? = nil
  ) {
    let gate = allowed ?? setup.allowed

    setup.dispatch.submit(
      submission("wait-for-notes", .object(["contains": .string(text)]), type: NotesFixture.typeID),
      to: setup.applet,
      authority: { gate.on ? nil : AppletCommandError(.refused, "revoked") },
      reply: { setup.results.all[tag] = $0 })
  }

  private func waiting(pendingLimit: Int = 64) -> Waiting {
    Waiting(
      dispatch: dispatcher(pendingLimit: pendingLimit), applet: NotesFixture(), allowed: Flag(),
      results: Results())
  }

  private func set(_ text: String, on setup: Waiting) {
    setup.dispatch.submit(
      submission("set-notes", .object(["text": .string(text)]), type: NotesFixture.typeID),
      to: setup.applet, authority: { nil }, reply: { _ in })
    turn()
  }

  /// Catches a pending reply that answers early, never answers, or answers before an unrelated
  /// command that arrived later. The wait sits pending while an immediate command is answered, and
  /// the wait's answer comes later, when the notes hold its text.
  func testAPendingReplyAnswersLaterAndOutOfOrder() {
    let setup = waiting()

    wait("wait", for: "deadline", on: setup)
    turn()

    XCTAssertNil(setup.results.all["wait"])
    XCTAssertEqual(setup.dispatch.pendingCount, 1)

    set("not yet", on: setup)

    XCTAssertNil(setup.results.all["wait"], "the wait answered before its text came")

    set("the deadline moved", on: setup)

    XCTAssertEqual(setup.results.all["wait"], .success(.object(["length": .number(18)])))
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
    XCTAssertEqual(setup.applet.waitingCount, 0)
  }

  /// Catches a wait whose condition already holds being held pending, and a pending reply the
  /// applet settles inside `perform`, before the dispatcher joins it.
  func testAWaitThatIsAlreadyTrueAnswersAtOnce() {
    let setup = waiting()

    set("the deadline", on: setup)
    wait("wait", for: "deadline", on: setup)
    turn()

    XCTAssertEqual(setup.results.all["wait"], .success(.object(["length": .number(12)])))
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
  }

  /// Catches a pending reply that skips the second authority check. The grant is revoked while
  /// the applet still holds the reply, then the applet completes it. Nothing reaches the caller.
  func testACompletedPendingReplyChecksAuthorityAgain() {
    let setup = waiting()

    wait("wait", for: "deadline", on: setup)
    turn()

    setup.allowed.on = false
    set("deadline", on: setup)

    XCTAssertEqual(
      setup.results.all["wait"], .failure(AppletCommandError(.refused, "revoked")))
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
  }

  /// Catches a revocation that leaves the caller waiting until the applet happens to answer. A
  /// revalidation fails the pending reply at once and tells the applet to drop it.
  func testRevalidationFailsAPendingReplyWhoseAuthorityEnded() {
    let setup = waiting()
    let other = Flag()

    wait("revoked", for: "never", on: setup)
    wait("kept", for: "never", on: setup, allowed: other)
    turn()

    setup.dispatch.revalidatePending()

    XCTAssertNil(setup.results.all["revoked"])
    XCTAssertNil(setup.results.all["kept"])

    setup.allowed.on = false
    setup.dispatch.revalidatePending()

    XCTAssertEqual(
      setup.results.all["revoked"], .failure(AppletCommandError(.refused, "revoked")))
    XCTAssertNil(setup.results.all["kept"], "a caller that kept its authority was failed")
    XCTAssertEqual(setup.applet.cancelledWaits, 1)
    XCTAssertEqual(setup.applet.waitingCount, 1)
    XCTAssertEqual(setup.dispatch.pendingCount, 1)

    set("never", on: setup)

    XCTAssertEqual(setup.results.all["kept"], .success(.object(["length": .number(5)])))
  }

  /// A wait submitted under the read grant that `token` names.
  private func grantedWait(
    _ tag: String, for text: String, on setup: Waiting, token: GrantToken
  ) {
    setup.dispatch.submit(
      submission("wait-for-notes", .object(["contains": .string(text)]), type: NotesFixture.typeID),
      to: setup.applet, authority: { nil },
      reads: CommandReads(access: { .none }, grant: { token.value }),
      reply: { setup.results.all[tag] = $0 })
  }

  /// Catches a pending reply that outlives the read grant it was built under. A grant that ends
  /// fails the reply at the next revalidation, and tells the applet to drop it. A wait under a
  /// grant that still stands is left alone.
  func testEndingTheReadGrantFailsAPendingReplyBuiltUnderIt() {
    let setup = waiting()
    let token = GrantToken(1)

    grantedWait("wait", for: "never", on: setup, token: token)
    turn()
    setup.dispatch.revalidatePending()

    XCTAssertNil(setup.results.all["wait"], "a standing grant failed the wait")

    token.value = nil
    setup.dispatch.revalidatePending()

    XCTAssertEqual(setup.results.all["wait"], .failure(ControlDispatcher.grantEnded))
    XCTAssertEqual(setup.applet.cancelledWaits, 1)
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
  }

  /// Catches an answer that reaches the caller after its grant ended, when no revalidation ran. The
  /// applet completes the wait, and the caller hears the grant ended in place of the result. A
  /// later grant is not the grant the wait was built under.
  func testACompletedPendingReplyFailsWhenItsReadGrantEnded() {
    let setup = waiting()
    let token = GrantToken(1)

    grantedWait("wait", for: "deadline", on: setup, token: token)
    turn()

    token.value = 2
    set("the deadline", on: setup)

    XCTAssertEqual(setup.results.all["wait"], .failure(ControlDispatcher.grantEnded))
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
  }

  /// Catches a reply whose command needs no read grant that is failed when the grant ends. Its
  /// schema says the reply carries nothing the grant gave it, so it stands after revalidation and
  /// answers the caller once the applet completes it. The same wait from an applet whose schema
  /// says nothing still fails with the grant.
  func testAReplyWhoseCommandNeedsNoReadGrantOutlivesTheGrant() {
    let unbound = waiting()
    let plain = waiting()
    let token = GrantToken(1)

    unbound.applet.waitNeedsNoReadGrant = true

    grantedWait("wait", for: "deadline", on: unbound, token: token)
    grantedWait("wait", for: "deadline", on: plain, token: token)
    turn()

    token.value = nil
    unbound.dispatch.revalidatePending()
    plain.dispatch.revalidatePending()

    XCTAssertNil(unbound.results.all["wait"], "the grant's end failed a wait that needs no grant")
    XCTAssertEqual(unbound.applet.cancelledWaits, 0)
    XCTAssertEqual(unbound.dispatch.pendingCount, 1)
    XCTAssertEqual(plain.results.all["wait"], .failure(ControlDispatcher.grantEnded))

    token.value = 2
    set("the deadline", on: unbound)

    XCTAssertEqual(unbound.results.all["wait"], .success(.object(["length": .number(12)])))
    XCTAssertEqual(unbound.dispatch.pendingCount, 0)
  }

  /// Catches a wait that held no grant being failed by one that came later, and a command sent
  /// before the grant and delivered after it. The first survives and answers. The second is built
  /// with the grant at delivery, so it fails when that grant ends.
  func testAWaitThatStartedWithNoGrantSurvivesAndOneDeliveredUnderAGrantFailsWithIt() {
    let setup = waiting()
    let token = GrantToken(nil)

    grantedWait("early", for: "never", on: setup, token: token)
    turn()

    token.value = 1
    setup.dispatch.revalidatePending()

    XCTAssertNil(setup.results.all["early"], "a wait with no grant was failed by a new grant")

    let late = GrantToken(nil)

    grantedWait("delivered-under", for: "never", on: setup, token: late)
    late.value = 7
    turn()
    late.value = nil
    setup.dispatch.revalidatePending()

    XCTAssertEqual(setup.results.all["delivered-under"], .failure(ControlDispatcher.grantEnded))
    XCTAssertNil(setup.results.all["early"])

    set("never", on: setup)

    XCTAssertEqual(setup.results.all["early"], .success(.object(["length": .number(5)])))
  }

  /// Sends `seen` to `applet`, under the read grant `grant` names, and delivers it.
  private func seen(
    by applet: PathsFixture, on dispatch: ControlDispatcher,
    grant: @escaping @MainActor () -> UInt64?
  ) {
    dispatch.submit(
      submission("seen", type: PathsFixture.typeID), to: applet, authority: { nil },
      reads: CommandReads(access: { .none }, grant: grant), reply: { _ in })
    turn()
  }

  /// Catches a read grant watch handed to a caller whose access cannot end, a handler that runs
  /// before the end, twice, or after it was added late, a handler that revalidates from inside
  /// itself, and watches kept after they ended or once nothing holds them.
  func testAReadGrantWatchComesOnlyWithAGrantEndsOnceAndIsPruned() throws {
    let dispatch = dispatcher()
    let applet = PathsFixture()

    seen(by: applet, on: dispatch, grant: { nil })

    XCTAssertNil(applet.lastReadGrant, "a caller with no grant got a watch")
    XCTAssertEqual(dispatch.keptWatchCount, 0)

    let token = GrantToken(1)

    seen(by: applet, on: dispatch, grant: { token.value })

    let watch = try XCTUnwrap(applet.lastReadGrant)
    var ran = 0

    XCTAssertTrue(watch.isLive)

    watch.onEnd {
      ran += 1
      dispatch.revalidatePending()
    }

    dispatch.revalidatePending()

    XCTAssertEqual(ran, 0, "a grant that stands ran the handler")

    token.value = nil
    dispatch.revalidatePending()

    XCTAssertEqual(ran, 1)
    XCTAssertFalse(watch.isLive)

    var late = false

    watch.onEnd { late = true }
    dispatch.revalidatePending()

    XCTAssertFalse(late, "a handler added after the end ran")
    XCTAssertEqual(ran, 1, "the handler ran twice")
    XCTAssertEqual(dispatch.keptWatchCount, 0, "an ended watch was kept")

    let other = GrantToken(2)

    seen(by: applet, on: dispatch, grant: { other.value })

    XCTAssertEqual(dispatch.keptWatchCount, 1)

    applet.forgetReadGrant()
    dispatch.revalidatePending()

    XCTAssertEqual(dispatch.keptWatchCount, 0, "a watch nothing holds was kept")
  }

  /// Catches an applet that is gone with callers still waiting on it, which would leave them
  /// waiting for a reply that can never come. The window's pane close and window close are proved
  /// in the WindowKit tests.
  func testAReleasedAppletFailsItsPendingRepliesOnRevalidation() {
    let setup = waiting()
    var applet: NotesFixture? = NotesFixture()
    let results = Results()

    wait("wait", for: "never", on: setup)
    setup.dispatch.submit(
      submission(
        "wait-for-notes", .object(["contains": .string("never")]), type: NotesFixture.typeID),
      to: applet!, authority: { nil }, reply: { results.all["gone"] = $0 })
    turn()

    applet = nil
    setup.dispatch.revalidatePending()

    XCTAssertEqual(
      results.all["gone"], .failure(AppletCommandError(.notFound, "the pane closed")))
    XCTAssertNil(setup.results.all["wait"])

    setup.dispatch.failAllPending(AppletCommandError(.notFound, "the window closed"))

    XCTAssertEqual(
      setup.results.all["wait"], .failure(AppletCommandError(.notFound, "the window closed")))
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
  }

  /// Catches the contract held only by a comment. A command not marked as waiting that answers
  /// pending is an applet bug. The caller gets a `failed` error, the applet is told to drop the
  /// reply, and nothing stays pending. A marked command still waits.
  func testACommandNotMarkedAsWaitingCannotPend() {
    let setup = waiting()
    var violations: [String] = []

    setup.dispatch.reportContractViolation = { violations.append($0) }
    setup.applet.declaresWaits = false

    wait("wait", for: "never", on: setup)
    turn()

    XCTAssertEqual(setup.results.all["wait"]?.failureCode, .failed)
    XCTAssertEqual(setup.dispatch.pendingCount, 0)
    XCTAssertEqual(setup.applet.cancelledWaits, 1)
    XCTAssertEqual(setup.applet.waitingCount, 0)
    XCTAssertEqual(violations.count, 1)
    XCTAssertTrue(violations[0].contains("wait-for-notes"), violations[0])

    setup.applet.declaresWaits = true
    wait("marked", for: "never", on: setup)
    turn()

    XCTAssertNil(setup.results.all["marked"])
    XCTAssertEqual(setup.dispatch.pendingCount, 1)
    XCTAssertEqual(violations.count, 1)
  }

  /// Catches a window that holds an unbounded number of pending replies. A wait past the cap is
  /// answered busy, the applet is told to drop it, and the others still complete.
  func testThePendingCapRefusesTheExtraWaitAsBusy() {
    let setup = waiting(pendingLimit: 2)

    for tag in ["a", "b", "c"] { wait(tag, for: "go", on: setup) }

    turn()

    XCTAssertEqual(setup.dispatch.pendingCount, 2)
    XCTAssertEqual(setup.results.all["c"]?.failureCode, .busy)
    XCTAssertEqual(setup.applet.waitingCount, 2)
    XCTAssertEqual(setup.applet.cancelledWaits, 1)

    set("go", on: setup)

    XCTAssertEqual(setup.results.all["a"], .success(.object(["length": .number(2)])))
    XCTAssertEqual(setup.results.all["b"], .success(.object(["length": .number(2)])))
  }

  /// Catches one caller filling the window's pending room and starving another. A caller past its
  /// own cap is answered busy with the applet told to drop the wait, and a second caller's wait
  /// still holds, below the window's cap.
  func testOneCallerPastItsCapCannotStarveAnother() {
    let setup = Waiting(
      dispatch: dispatcher(pendingLimit: 6, perCaller: 2), applet: NotesFixture(), allowed: Flag(),
      results: Results())
    let first = AppletCaller(grant: "connection 1")
    let second = AppletCaller(grant: "connection 2")

    for (tag, caller) in [("a1", first), ("a2", first), ("a3", first), ("b1", second)] {
      setup.dispatch.submit(
        submission(
          "wait-for-notes", .object(["contains": .string("go")]), type: NotesFixture.typeID),
        to: setup.applet, authority: { nil },
        caller: { CommandCaller(identity: caller) }, reply: { setup.results.all[tag] = $0 })
    }

    turn()

    XCTAssertEqual(setup.results.all["a3"]?.failureCode, .busy)
    XCTAssertNil(setup.results.all["b1"], "the second caller's wait was refused")
    XCTAssertEqual(setup.dispatch.pendingCount, 3)
    XCTAssertEqual(setup.applet.cancelledWaits, 1)
  }

  /// Catches a dispatcher that is released with callers still waiting, which would leave a
  /// continuation that never resumes.
  func testReleasingTheDispatcherAnswersEveryWaitingCaller() {
    var dispatch: ControlDispatcher? = dispatcher()
    let applet = NotesFixture()
    var answers: [AppletCommandError.Code?] = []

    for (name, text) in [("wait-for-notes", "never"), ("set-notes", "x")] {
      dispatch?.submit(
        submission(
          name, .object([name == "set-notes" ? "text" : "contains": .string(text)]),
          type: NotesFixture.typeID),
        to: applet, authority: { nil }, reply: { answers.append($0.failureCode) })

      if name == "wait-for-notes" { pending.removeFirst()() }
    }

    XCTAssertEqual(dispatch?.pendingCount, 1)
    XCTAssertEqual(dispatch?.queuedCount, 1)

    dispatch = nil
    pending = []

    XCTAssertEqual(answers, [.notFound, .notFound])
  }

  /// Catches an outlet that keeps events while no driver is attached, which would grow a queue.
  func testEventsWithNoSinkGoNowhere() {
    let applet = SlidesFixture()
    let sink = RecordingSink()

    for _ in 0..<10_000 { applet.button.performClick(nil) }

    XCTAssertFalse(applet.events.isConnected)
    XCTAssertTrue(applet.events.connect(sink))

    applet.button.performClick(nil)

    XCTAssertEqual(sink.events.count, 1, "events from before the sink were kept")

    applet.close()

    XCTAssertTrue(sink.closed)
    XCTAssertFalse(applet.events.connect(sink), "a closed outlet took a sink")
  }
}

@MainActor
private final class RecordingSink: AppletEventSink {
  var events: [String] = []
  var closed = false

  func deliver(event name: String, data: JSONValue) { events.append(name) }
  func outletClosed() { closed = true }
}

@MainActor
private final class Flag {
  var on = true
}

@MainActor
private final class GrantToken {
  var value: UInt64?

  init(_ value: UInt64?) { self.value = value }
}

extension Result where Failure == AppletCommandError {
  fileprivate var failureCode: AppletCommandError.Code? {
    if case .failure(let error) = self { return error.code }

    return nil
  }
}
