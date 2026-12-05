import XCTest

@testable import ScriptHost

/// The permission store alone, apart from any program or panel.
@MainActor
final class PermissionRequestsTests: XCTestCase {
  /// Catches a denial that lapses because the user denied other things after it. A denial holds
  /// until the user chooses Ask Again or its requester ends, however many follow it, so a denied
  /// program is never asked again on its own.
  func testADenialHoldsHoweverManyDenialsFollowIt() {
    let requests = PermissionRequests()
    let first = key(0)

    requests.recordDenial(first, subject: "synthetic 0", title: "Read the clipboard")

    for index in 1...100 {
      requests.recordDenial(key(index), subject: "synthetic \(index)", title: "Read the clipboard")
    }

    XCTAssertTrue(requests.isDenied(first))

    let outcome = requests.ask(
      first, subject: "synthetic 0", title: "Read the clipboard", detail: "synthetic",
      sessionTitle: "Allow for This Run"
    ) { _ in XCTFail("a denied request was answered") }

    XCTAssertEqual(outcome, .denied)
    XCTAssertTrue(requests.rows.isEmpty, "a denied request opened a row")
  }

  /// Catches a once-only row that a session answer can widen. The panel hides the session button,
  /// and the store answers a session answer as Allow once, so only the oldest waiting operation is
  /// released and the requester learns no session was granted.
  func testAOnceOnlyRowAnswersASessionAnswerAsAllowOnce() {
    let requests = PermissionRequests()
    var answers: [PermissionRequests.Answer] = []

    for index in 0..<2 {
      let outcome = requests.ask(
        key(1), subject: "synthetic", title: "Open a file", detail: "request \(index)",
        sessionTitle: "Allow for This Session", offering: .onceOnly
      ) { answers.append($0) }

      XCTAssertEqual(outcome, .waiting)
    }

    let row = requests.rows[0]

    XCTAssertTrue(row.onceOnly)

    requests.decide(row.id, .allowForSession)

    XCTAssertEqual(answers, [.allowOnce])
    XCTAssertEqual(requests.rows.first?.detail, "request 1")
  }

  /// Catches a flood of once-only open events that fills every row and leaves no room for another
  /// requester. Each event is its own requester, so the events bound together as one. Past the
  /// bound the new event is refused as busy, the waiting rows stay, and another requester still
  /// gets its question.
  func testAFloodOfOneEventRequestersLeavesRoomForAnotherRequester() {
    let requests = PermissionRequests()
    var outcomes: [PermissionRequests.Outcome] = []

    for index in 0..<(PermissionRequests.maxRows + 20) {
      outcomes.append(
        requests.ask(
          PermissionRequests.Key(requester: .launchEvent(UInt64(index)), power: "open files"),
          subject: "synthetic", title: "Open a file", detail: "event \(index)",
          sessionTitle: "Allow", offering: .onceOnly
        ) { _ in })
    }

    XCTAssertEqual(
      outcomes.filter { $0 == .waiting }.count, PermissionRequests.maxRowsPerRequester)
    XCTAssertEqual(outcomes.last, .busy)
    XCTAssertEqual(requests.rows.count, PermissionRequests.maxRowsPerRequester)
    XCTAssertEqual(requests.rows.first?.detail, "event 0", "a waiting row was dropped")

    let other = requests.ask(
      key(1), subject: "synthetic", title: "Read the clipboard", detail: "synthetic",
      sessionTitle: "Allow for This Run"
    ) { _ in }

    XCTAssertEqual(other, .waiting)
  }

  private func runKey(_ run: UInt64) -> PermissionRequests.Key {
    PermissionRequests.Key(
      requester: .driver(window: 1, pane: 2, run: run), power: "controller-commands")
  }

  /// Catches a run-only row that an Allow once answer can release. The panel hides the button, and
  /// the store ignores an answer that was never offered, so a stray one leaves the question
  /// waiting and nothing is allowed.
  func testARunOnlyRowIgnoresAllowOnceAndTheRunAnswerReleasesIt() {
    let requests = PermissionRequests()
    var answers: [PermissionRequests.Answer] = []

    let outcome = requests.ask(
      runKey(1), subject: "synthetic", title: "Declare commands", detail: "rerun",
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { answers.append($0) }

    XCTAssertEqual(outcome, .waiting)

    let row = requests.rows[0]

    XCTAssertEqual(row.offered, .runOnly)
    XCTAssertFalse(row.onceOnly)

    requests.decide(row.id, .allowOnce)

    XCTAssertEqual(answers, [])
    XCTAssertEqual(requests.rows.count, 1)

    requests.decide(row.id, .allowForSession)

    XCTAssertEqual(answers, [.allowForSession])
    XCTAssertTrue(requests.rows.isEmpty)
  }

  /// Catches a denial of a run-only row that Ask Again can lift. The denial holds until the run
  /// ends, so a retry never reaches the user's question twice in one run. A denial of any other row
  /// still offers the retry. The next run is another requester and asks.
  func testADeniedRunOnlyRowStaysDeniedForTheRunAndAnotherRowCanAskAgain() {
    let requests = PermissionRequests()

    _ = requests.ask(
      runKey(1), subject: "synthetic", title: "Declare commands", detail: "rerun",
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { _ in }

    requests.decide(requests.rows[0].id, .deny)

    let denial = requests.denials[0]

    XCTAssertFalse(denial.canAskAgain)

    requests.askAgain(denial.id)

    XCTAssertTrue(requests.isDenied(runKey(1)), "Ask Again lifted a denial that holds for the run")

    let outcome = requests.ask(
      runKey(1), subject: "synthetic", title: "Declare commands", detail: "rerun",
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { _ in XCTFail("a denied declaration was asked again") }

    XCTAssertEqual(outcome, .denied)
    XCTAssertEqual(
      requests.ask(
        runKey(2), subject: "synthetic", title: "Declare commands", detail: "rerun",
        sessionTitle: "Allow for This Run", offering: .runOnly
      ) { _ in }, .waiting)

    _ = requests.ask(
      key(1), subject: "synthetic", title: "Read the clipboard", detail: "synthetic",
      sessionTitle: "Allow for This Run"
    ) { _ in }

    requests.decide(requests.rows.first { $0.key == key(1) }!.id, .deny)

    let other = requests.denials.first { $0.key == key(1) }!

    XCTAssertTrue(other.canAskAgain)

    requests.askAgain(other.id)

    XCTAssertFalse(requests.isDenied(key(1)))

    requests.end(.driver(window: 1, pane: 2, run: 1))

    XCTAssertFalse(requests.isDenied(runKey(1)))
  }

  /// Catches a waiting declaration that its run's end answers as a decision, or that leaves a
  /// denial behind for the next run to find. The requester's end answers it as withdrawn and
  /// records nothing. The window's tests prove the row leaves the panel. They never see the answer
  /// the holder of the declaration gets, so this is the owner of that rule.
  func testTheEndOfARunWithdrawsItsWaitingDeclaration() {
    let requests = PermissionRequests()
    var answers: [PermissionRequests.Answer] = []

    _ = requests.ask(
      runKey(1), subject: "synthetic", title: "Declare commands", detail: "rerun",
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { answers.append($0) }

    requests.end(.driver(window: 1, pane: 2, run: 1))

    XCTAssertEqual(answers, [.withdrawn])
    XCTAssertTrue(requests.rows.isEmpty)
    XCTAssertTrue(requests.denials.isEmpty)
  }

  /// Catches two run-only powers of one run that share a denial. A driver the user denied the
  /// commands cannot be refused its read request for it, and the reverse, since each question is
  /// its own. Each is asked once, and each denial holds until the run ends.
  func testARunsReadAndCommandPowersAreDeniedApart() {
    let requests = PermissionRequests()
    let read = PermissionRequests.Key(
      requester: .driver(window: 1, pane: 2, run: 1), power: "path-read")

    _ = requests.ask(
      runKey(1), subject: "synthetic", title: "Declare commands", detail: "rerun",
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { _ in }

    requests.decide(requests.rows[0].id, .deny)

    XCTAssertTrue(requests.isDenied(runKey(1)))
    XCTAssertFalse(requests.isDenied(read))
    XCTAssertEqual(
      requests.ask(
        read, subject: "synthetic", title: "Read files and folders", detail: "/a",
        sessionTitle: "Allow for This Run", offering: .runOnly
      ) { _ in }, .waiting)

    requests.decide(requests.rows[0].id, .deny)

    XCTAssertTrue(requests.isDenied(read))
    XCTAssertFalse(requests.denials.contains { $0.canAskAgain })
  }

  private func key(_ index: Int) -> PermissionRequests.Key {
    PermissionRequests.Key(requester: .connection(UInt64(index)), power: "clipboard-read")
  }
}
