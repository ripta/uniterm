import AppletKit
import BrowserInspector
import StatusKit
import Synchronization
import WebKit
import XCTest

@testable import BrowserApplet

/// Stands in for the tab the charge and the switch read, so a test drives the web view's states by
/// hand and never puts a page fullscreen.
@MainActor
final class FakeFullscreenOwner: PageFullscreenOwner {
  static let program = ProgramBudgetSource(
    key: "session:1:2:3", name: "Terminal session in Pane 1", window: 1, pane: 1)

  var fullscreenProgram: ProgramInput?

  /// The wait a turn takes now, nil when one is there.
  var wait: TimeInterval?

  /// What the next charge throws, or nil to let it spend.
  var refusal: AppletCommandError?

  private(set) var enabledLog: [Bool] = []
  private(set) var charges = 0
  private(set) var notes: [ProgramBudgetSource?] = []
  private(set) var ended = 0

  func setFullscreenEnabled(_ enabled: Bool) { enabledLog.append(enabled) }

  func fullscreenWait(for source: ProgramBudgetSource?) -> TimeInterval? { wait }

  func chargeEntry(for source: ProgramBudgetSource?) throws(AppletCommandError) {
    if let refusal { throw refusal }

    charges += 1
  }

  func noteBudgetRefusal(for source: ProgramBudgetSource?) { notes.append(source) }

  func endRefusedEntry() { ended += 1 }

  /// What the page is seen to hold when a load asks: true for no activation. Nil leaves the question
  /// open until the test answers it.
  var activationGone: Bool? = true
  private(set) var openChecks: [@MainActor (Bool) -> Void] = []
  private(set) var checks = 0

  func useUpActivation(_ answer: @escaping @MainActor (Bool) -> Void) {
    checks += 1

    if let activationGone { answer(activationGone) } else { openChecks.append(answer) }
  }

  func mark(at date: Date, source: ProgramBudgetSource = FakeFullscreenOwner.program) {
    fullscreenProgram = ProgramInput(source: source, at: date)
  }
}

/// A wall clock a test moves by hand.
final class MovingDate: Sendable {
  private let value: Mutex<Date>

  init(_ start: Date) { value = Mutex(start) }

  var now: Date {
    get { value.withLock { $0 } }
    set { value.withLock { $0 = newValue } }
  }
}

/// What a program's fullscreen costs, and when the preference that bounds it switches. The clock and
/// the timers are the test's, so no test waits.
@MainActor
final class PageFullscreenTests: XCTestCase {
  private let timer = ManualHangTimer()
  private let owner = FakeFullscreenOwner()
  private let moving = MovingDate(Date(timeIntervalSince1970: 1_000_000))
  private var fullscreen: PageFullscreen!

  private var now: Date {
    get { moving.now }
    set { moving.now = newValue }
  }

  override func setUp() async throws {
    let moving = moving

    fullscreen = PageFullscreen(clock: { moving.now }, schedule: timer.policy.schedule)
    fullscreen.owner = owner
  }

  private func enter() {
    fullscreen.stateChanged(to: .enteringFullscreen)
    fullscreen.stateChanged(to: .inFullscreen)
  }

  private func leave() {
    fullscreen.stateChanged(to: .exitingFullscreen)
    fullscreen.stateChanged(to: .notInFullscreen)
  }

  /// Catches an entry that is free for a program, and one charged twice because the state reports
  /// entering and then in fullscreen. One entry spends one turn, and the next entry spends again,
  /// since one double click can enter twice.
  func testEveryEntryAnswersAProgramSpendsOneTurn() {
    owner.mark(at: now)

    enter()

    XCTAssertEqual(owner.charges, 1, "an entry spends one turn however many states it reports")

    leave()
    enter()

    XCTAssertEqual(owner.charges, 2, "a second entry spends a second turn")
    XCTAssertEqual(owner.ended, 0)
  }

  /// Catches the user's own entry charged to nobody, which would be a charge with no source, or a
  /// program's mark left over from before the user's click.
  func testTheUsersOwnEntrySpendsNothing() {
    enter()
    leave()

    XCTAssertEqual(owner.charges, 0)
  }

  /// Catches an entry the gate refuses that stays up. The late refusal ends it, once, and the
  /// following states do not end it again or charge again.
  func testAnEntryTheGateRefusesIsEndedOnce() {
    owner.mark(at: now)
    owner.refusal = AppletCommandError(.rateLimited, "out of turns")

    enter()

    XCTAssertEqual(owner.ended, 1)
    XCTAssertEqual(owner.charges, 0)
  }

  /// Catches an entry paid with the last turn that is ended anyway, or one that flips the preference
  /// while the page is up. The preference goes off only once the page is out, and the entry that paid
  /// stays until the page or the user ends it.
  func testAnEntryPaidWithTheLastTurnStaysAndThePreferenceWaitsForTheExit() {
    owner.mark(at: now)

    fullscreen.inputChanged()
    enter()

    owner.wait = 10

    fullscreen.inputChanged()

    XCTAssertEqual(owner.ended, 0)
    XCTAssertEqual(owner.enabledLog, [], "the preference changed while the page was fullscreen")

    leave()

    XCTAssertEqual(owner.enabledLog, [false], "the preference stayed on for a program with no turn")
  }

  /// Catches a program with no turn that can still enter, a preference that never comes back for
  /// the user, and one that switches on every input. It goes off at the program's mark and on at
  /// the user's next input, and each switch happens once.
  func testNoTurnSwitchesThePreferenceOffAndTheUsersInputSwitchesItOn() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()
    fullscreen.inputChanged()

    XCTAssertEqual(owner.enabledLog, [false])
    XCTAssertFalse(fullscreen.isEnabled)

    owner.fullscreenProgram = nil
    fullscreen.inputChanged()
    fullscreen.inputChanged()

    XCTAssertEqual(owner.enabledLog, [false, true])
    XCTAssertTrue(fullscreen.isEnabled)
  }

  /// Catches a preference that needs the program's next input to come back. When a turn is back, the
  /// refill timer switches it on, and the switch reads the host again, so a turn that went elsewhere
  /// meanwhile keeps it off.
  func testARefilledTurnSwitchesThePreferenceBackOn() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    XCTAssertEqual(timer.armed.count, 1, "no timer waits for the refill")

    owner.wait = 4
    timer.fire()

    XCTAssertEqual(owner.enabledLog, [false], "a turn that is not back switched the preference on")
    XCTAssertEqual(
      timer.armed.count, 1, "the timer was not set again for the turn that is not back")

    owner.wait = nil
    timer.fire()

    XCTAssertEqual(owner.enabledLog, [false, true])
    XCTAssertTrue(timer.armed.isEmpty)
  }

  /// Catches a report that is not the budget's counted as its refusal. Only a report inside the
  /// stretch, and within the life of the program's activation, counts, and each counts the same way
  /// whichever frame sent it. A report before the stretch, after the user's input ended it, or from
  /// a page that asked long after the program's input is some other refusal.
  func testOnlyAReportInsideTheStretchAndTheActivationCounts() {
    XCTAssertFalse(fullscreen.refusalReported(at: now), "no stretch yet")

    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    XCTAssertTrue(owner.notes.isEmpty, "switching the preference posted something")

    XCTAssertFalse(fullscreen.refusalReported(at: now.addingTimeInterval(-3)), "before the stretch")
    XCTAssertFalse(fullscreen.refusalReported(at: now.addingTimeInterval(8)), "past the activation")
    XCTAssertTrue(fullscreen.refusalReported(at: now.addingTimeInterval(1)))
    XCTAssertEqual(owner.notes.count, 1)

    now = now.addingTimeInterval(2)
    owner.fullscreenProgram = nil
    fullscreen.inputChanged()

    XCTAssertFalse(
      fullscreen.refusalReported(at: now.addingTimeInterval(3)), "after the user's input")
    XCTAssertFalse(
      fullscreen.refusalReported(at: now.addingTimeInterval(0.1)), "just after the user's input")
    XCTAssertTrue(
      fullscreen.refusalReported(at: now.addingTimeInterval(-1)),
      "a report that arrives after the user's click is judged by when it happened")
  }

  /// Catches a refusal that is dropped, or that spends, because a turn came back meanwhile. A
  /// refusal made while the preference was off is noted when its report arrives after the refill,
  /// and the charge is never called for it.
  func testARefusalReportedAfterTheTurnRefilledIsStillNotedAndSpendsNothing() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    owner.wait = nil
    now = now.addingTimeInterval(2)
    timer.fire()

    XCTAssertEqual(owner.enabledLog, [false, true])
    XCTAssertTrue(fullscreen.refusalReported(at: now.addingTimeInterval(-1.5)))
    XCTAssertEqual(owner.notes.count, 1)
    XCTAssertEqual(owner.charges, 0, "a refusal spent a turn")
  }

  /// Catches a stretch that survives its web view. A new web view starts on, with no state of the
  /// old one's entry, so its first entry charges again and the old stretch ends.
  func testANewWebViewStartsOnAndChargesItsOwnEntries() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()
    fullscreen.reset()

    XCTAssertTrue(fullscreen.isEnabled)
    XCTAssertTrue(timer.armed.isEmpty)
    XCTAssertNotNil(fullscreen.lastStretch?.until)

    owner.wait = nil
    enter()

    XCTAssertEqual(owner.charges, 1)
  }

  /// Catches a stretch that keeps the first mark's time and program. A program out of turns that
  /// clicks again 8 s later, and whose page then asks, is judged by the second click, since the
  /// first one's activation is long gone.
  func testAMarkWhileTheStretchRunsMovesItsTimeToTheNewestInput() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    now = now.addingTimeInterval(8)
    owner.mark(at: now)
    fullscreen.inputChanged()

    XCTAssertTrue(fullscreen.refusalReported(at: now.addingTimeInterval(1)))
    XCTAssertEqual(owner.notes.count, 1)
  }

  /// Catches a refusal that names the first program of a stretch after another program marked the
  /// tab. The limit line names the program whose input the page answered.
  func testAnotherProgramsMarkWhileTheStretchRunsNamesThatProgram() {
    let other = ProgramBudgetSource(key: "session:9:9:9", name: "Other", window: 1, pane: 1)

    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    now = now.addingTimeInterval(1)
    owner.mark(at: now, source: other)
    fullscreen.inputChanged()

    XCTAssertTrue(fullscreen.refusalReported(at: now.addingTimeInterval(1)))
    XCTAssertEqual(owner.notes.map { $0?.key }, [other.key])
  }

  /// Catches a re-entry that is free because the state went from exiting straight to entering, so
  /// the per-entry charge was never reset. A page that starts to leave has finished that entry.
  func testAnEntryRightAfterTheExitStartsPaysAgain() {
    owner.mark(at: now)

    enter()

    fullscreen.stateChanged(to: .exitingFullscreen)
    fullscreen.stateChanged(to: .enteringFullscreen)
    fullscreen.stateChanged(to: .inFullscreen)

    XCTAssertEqual(owner.charges, 2, "a direct re-entry was free")
  }

  /// Catches the user's own failed request blamed on the program whose input came right after it.
  func testAReportFromJustBeforeTheProgramsInputIsNotItsRefusal() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    XCTAssertFalse(fullscreen.refusalReported(at: now.addingTimeInterval(-0.1)))
    XCTAssertTrue(owner.notes.isEmpty)
  }

  /// Catches slack that reaches past the user's input when the turn came back first. The stretch
  /// ended at the refill, and the user clicked a moment later, so the failure answers the user.
  func testAReportAfterTheUsersInputRightAfterARefillIsNotTheProgramsRefusal() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()

    owner.wait = nil
    now = now.addingTimeInterval(2)
    timer.fire()

    now = now.addingTimeInterval(0.1)
    owner.fullscreenProgram = nil
    fullscreen.inputChanged()

    XCTAssertFalse(fullscreen.refusalReported(at: now.addingTimeInterval(0.1)))
    XCTAssertTrue(
      fullscreen.refusalReported(at: now.addingTimeInterval(-0.05)),
      "the program's refusal, reported at the next rendering, was dropped")
  }

  /// Catches a request of the next document called the program's refusal. The program's activation
  /// went with the old document, so the new one fails for a reason of its own.
  func testAReportFromTheNextDocumentIsNotTheProgramsRefusal() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()
    fullscreen.documentChanged()

    XCTAssertFalse(fullscreen.refusalReported(at: now.addingTimeInterval(1)))

    owner.mark(at: now)
    fullscreen.inputChanged()

    XCTAssertTrue(
      fullscreen.refusalReported(at: now.addingTimeInterval(1)), "new input was not counted")
  }

  // MARK: A load's hold

  private let first = NSObject()
  private let second = NSObject()

  private func spend() {
    owner.wait = 10
    owner.mark(at: now)
    fullscreen.inputChanged()
  }

  /// Starts a load and says whether it was allowed to go on.
  @discardableResult
  private func startLoad(_ load: NSObject? = nil) -> Bool {
    var proceeded = 0

    fullscreen.loadStarting { proceeded += 1 }

    if let load { fullscreen.loadNamed(load) }

    XCTAssertLessThanOrEqual(proceeded, 1, "the load was told to start twice")

    return proceeded == 1
  }

  /// Catches a load that starts while the preference is off and so builds a document with no
  /// fullscreen function. The preference is on for the load and goes back after it.
  func testALoadHoldsThePreferenceOnAndGivesItBack() {
    spend()

    XCTAssertEqual(owner.enabledLog, [false])
    XCTAssertTrue(startLoad(first))
    XCTAssertEqual(owner.enabledLog, [false, true])
    XCTAssertFalse(fullscreen.isEnabled, "the budget's answer changed")

    fullscreen.loadEnded(first)

    XCTAssertEqual(owner.enabledLog, [false, true, false])
  }

  /// Catches a load that turns the preference on while the old page still holds the program's
  /// activation, or before anyone knows. The load waits for the answer, and goes on either way.
  func testALoadTurnsThePreferenceOnOnlyOnceTheActivationIsSeenToBeGone() {
    spend()

    owner.activationGone = false

    XCTAssertTrue(startLoad(first), "the load never started")
    XCTAssertEqual(owner.enabledLog, [false], "the page still held activation")

    owner.activationGone = nil

    var proceeded = false

    fullscreen.loadStarting { proceeded = true }

    XCTAssertFalse(proceeded, "the load did not wait for the answer")
    XCTAssertEqual(owner.enabledLog, [false])

    owner.openChecks.last?(true)

    XCTAssertTrue(proceeded)
    XCTAssertEqual(owner.enabledLog, [false, true])
  }

  /// Catches an answer that is out of date. Input that arrives while the check runs gives the old
  /// page activation again, so the answer counts for nothing.
  func testInputDuringTheCheckKeepsThePreferenceOff() {
    spend()

    owner.activationGone = nil

    var proceeded = false

    fullscreen.loadStarting { proceeded = true }
    spend()
    owner.openChecks.last?(true)

    XCTAssertTrue(proceeded)
    XCTAssertEqual(owner.enabledLog, [false])
  }

  /// Catches a load that keeps the preference on past a new input. The program's next input, and
  /// the user's, end the hold at once.
  func testNewInputEndsALoadsHoldAtOnce() {
    spend()
    startLoad(first)
    fullscreen.inputChanged()

    XCTAssertEqual(owner.enabledLog, [false, true, false])

    fullscreen.loadEnded(first)

    XCTAssertEqual(owner.enabledLog, [false, true, false], "the end of the load switched it again")
  }

  /// Catches a load that turns the preference on while the budget has a turn, or one that changes
  /// it while the page is fullscreen.
  func testALoadChangesNothingWhenThePreferenceIsOnOrThePageIsFullscreen() {
    XCTAssertTrue(startLoad(first))
    fullscreen.loadEnded(first)

    XCTAssertEqual(owner.enabledLog, [])
    XCTAssertEqual(owner.checks, 0, "a load asked the page though fullscreen was on")

    spend()
    enter()

    XCTAssertTrue(startLoad(first))
    XCTAssertEqual(owner.enabledLog, [false], "a load changed it in fullscreen")
  }

  /// Catches a load that never ends and holds the preference on for good.
  func testALoadThatNeverEndsGivesThePreferenceBackAtTheLimit() {
    spend()
    startLoad(first)

    timer.fire()

    XCTAssertEqual(owner.enabledLog, [false, true, false])
    XCTAssertFalse(fullscreen.heldOnForLoad)
  }

  /// Catches the end of another load taking the preference from the one that holds it: an earlier
  /// page that finishes late, and a first load that a second one replaced.
  func testOnlyTheLoadThatHoldsThePreferenceGivesItBack() {
    spend()

    fullscreen.loadStarting {}
    fullscreen.loadEnded(second)

    XCTAssertEqual(owner.enabledLog, [false, true], "an earlier load's end took it")

    fullscreen.loadNamed(first)
    startLoad()
    fullscreen.loadEnded(first)
    fullscreen.loadNamed(second)

    XCTAssertEqual(owner.enabledLog, [false, true], "the replaced load's end took it")

    fullscreen.loadEnded(second)

    XCTAssertEqual(owner.enabledLog, [false, true, false])
  }

  /// Catches a redirect that leaves the hold to its limit. WebKit asks about the load again and names
  /// no new one, and the end of the same load gives the preference back.
  func testARedirectedLoadStillGivesThePreferenceBackWhenItEnds() {
    spend()
    startLoad(first)
    startLoad()
    fullscreen.loadRedirected(first)

    XCTAssertEqual(owner.enabledLog, [false, true])

    fullscreen.loadEnded(first)

    XCTAssertEqual(owner.enabledLog, [false, true, false])
  }

  /// Catches a preference left on when the hold ends while the page is fullscreen. Nothing switches
  /// it then, so the page leaving has to, though the budget's answer never changed.
  func testAHoldThatEndsInFullscreenIsAppliedWhenThePageLeaves() {
    spend()
    startLoad(first)
    enter()
    fullscreen.loadEnded(first)

    XCTAssertEqual(owner.enabledLog, [false, true], "it switched while the page was fullscreen")

    leave()

    XCTAssertEqual(owner.enabledLog, [false, true, false], "the preference stayed on")
  }
}

/// What is on its way to a page.
@MainActor
final class ActivationLedgerTests: XCTestCase {
  private let ledger = ActivationLedger()

  /// Catches a check that runs while activation is still on its way, and one that never runs.
  func testWorkWaitsUntilEverythingSentIsHandled() {
    var ran = 0

    ledger.whenSettled { ran += 1 }

    XCTAssertEqual(ran, 1, "nothing was on its way")

    let call = ActivationCall(in: ledger)

    ledger.inputBegan()
    call.began()
    ledger.whenSettled { ran += 1 }
    ledger.inputHandled()

    XCTAssertEqual(ran, 1, "the call was still on its way")

    call.answered()
    call.answered()
    ledger.inputHandled()

    XCTAssertEqual(ran, 2)
    XCTAssertEqual(ledger.outstanding, 0)

    ledger.inputBegan()

    XCTAssertEqual(ledger.outstanding, 1, "a report with nothing on its way was counted ahead")
  }

  /// Catches an old answer taken for a new one after the user's input. The old call's counts for
  /// nothing, and the page's first report is for the old input.
  func testWhatWasSentBeforeTheUsersInputAnswersNothingSentAfterIt() {
    let old = ActivationCall(in: ledger)
    let new = ActivationCall(in: ledger)

    ledger.inputBegan()
    old.began()
    ledger.reset()

    XCTAssertEqual(ledger.outstanding, 0)

    ledger.inputBegan()
    new.began()
    old.answered()
    ledger.inputHandled()

    XCTAssertEqual(ledger.outstanding, 2)

    ledger.inputHandled()
    new.answered()

    XCTAssertEqual(ledger.outstanding, 0)
  }

  /// Catches a new web view that waits for reports of the old one's inputs.
  func testANewWebViewStartsWithNothingOnItsWay() {
    ledger.inputBegan()
    ledger.forget()
    ledger.inputBegan()
    ledger.inputHandled()

    XCTAssertEqual(ledger.outstanding, 0)
  }

  /// Catches a failed call that counts as on its way for good, and one taken as answered though the
  /// page may still run it.
  func testAFailureIsAnAnswerOnlyWhenThePageWillNotRunTheCall() {
    let failures: [(any Error, Bool)] = [
      (RawError.protocolError("no such context"), true), (RawError.tooLarge(size: 1), true),
      (RawError.refused("run-budget"), true), (DebugError.staleFrame, true),
      (DebugError.notPaused, true), (RawError.timedOut, false), (RawError.ended, false),
      (DebugError.ended, false), (DebugError.timedOut, false),
      (DebugError.refused("the inspector refused the call"), true),
      (CancellationError(), false),
    ]

    for (error, isAnswer) in failures {
      let ledger = ActivationLedger()
      let call = ActivationCall(in: ledger)

      call.began()
      call.failed(error)

      XCTAssertEqual(ledger.outstanding, isAnswer ? 0 : 1, "\(error)")
    }
  }
}
