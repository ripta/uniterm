import Darwin
import FileWatchingTestSupport
import Foundation
import XCTest

@testable import FileWatching

/// What a watcher does about a name that cannot be watched or looked at, and a watch it loses. A
/// written looking answers, and a clock moves by hand, so no test waits in real time.
@MainActor
final class FileWatcherRecoveryTests: XCTestCase {
  private let looking = ScriptedFileLooking()
  private let scheduler = ManualScheduler()

  private var delivered: [FileSignature] = []
  private var givenUp: [String] = []
  private var hasKeyboard = false

  private let folder = "/d"
  private let path = "/d/a.txt"

  private func watcher(
    _ path: String? = nil, ask: FileAsk = FileAsk()
  ) -> FileWatcher {
    let watcher = FileWatcher(
      url: URL(fileURLWithPath: path ?? self.path, isDirectory: false), looking: looking,
      policy: .map, ask: ask, scheduler: scheduler
    ) { [unowned self] in delivered.append($0) }

    watcher.hasKeyboard = { [unowned self] in hasKeyboard }
    watcher.onGiveUp = { [unowned self] in givenUp.append($0) }
    addTeardownBlock { @MainActor in watcher.stop() }

    return watcher
  }

  /// A watcher that has walked to its file once.
  private func armed(_ path: String? = nil, ask: FileAsk = FileAsk()) async -> FileWatcher {
    let watcher = watcher(path, ask: ask)

    await watcher.whenArmed()
    await watcher.settle()

    return watcher
  }

  /// Waits until the looking holds an answer.
  private func held(_ action: () -> Void) async {
    let held = expectation(description: "an answer is held")
    held.assertForOverFulfill = false
    looking.onHold = { held.fulfill() }
    action()

    await fulfillment(of: [held], timeout: 5)
  }

  private func advance(_ seconds: Double, _ watcher: FileWatcher) async {
    scheduler.advance(by: seconds)
    await watcher.settle()
  }

  private func send(_ event: FileNameEvent, _ watcher: FileWatcher) async {
    looking.send(event, from: path)
    await watcher.settle()
  }

  private var changedFile: FileLookAnswer { .found(ScriptedFileLooking.file(path, size: 9)) }

  /// Catches a name looked at before it is watched, where a change between the two is lost.
  func testEachNameIsWatchedBeforeItIsLookedAt() async {
    _ = await armed()

    XCTAssertEqual(looking.calls.map(\.kind), [.watch, .look])
    XCTAssertEqual(delivered, [])
  }

  /// Catches a stop that waits for a drive that never answers, a watch left running after it, and a
  /// delivery after it.
  func testStopDoesNotWaitForAStuckWatch() async {
    looking.hold(path)

    var made: FileWatcher?
    await held { made = watcher() }

    made?.stop()

    XCTAssertEqual(looking.runningHandles, 0)

    await made?.whenArmed()
    looking.release(path)
    await made?.settle()

    XCTAssertEqual(delivered, [])
  }

  /// Catches a load that waits for a watch that cannot be set up, retries with no pause or no cap,
  /// and waits that never start over.
  func testAFolderThatIsNotThereIsTriedWithGrowingCappedWaits() async {
    looking.answerWatch(of: path, with: .refused(ENOENT))

    let watcher = await armed()
    var tries = 1

    XCTAssertEqual(looking.watched(path), tries)

    for wait in [0.5, 1, 2, 4, 5, 5] {
      await advance(wait - 0.25, watcher)
      XCTAssertEqual(looking.watched(path), tries, "tried before \(wait) seconds")

      await advance(0.25, watcher)
      tries += 1
      XCTAssertEqual(looking.watched(path), tries, "no try after \(wait) seconds")
    }

    looking.answerWatch(of: path, with: nil)
    await advance(5, watcher)

    XCTAssertEqual(delivered, [ScriptedFileLooking.file(path)])

    await advance(FileWatcher.steadyRun, watcher)
    looking.answerWatch(of: path, with: .refused(ENOENT))
    looking.send(.lost(.unwatched), from: path)
    await watcher.settle()

    let after = looking.watched(path)

    await advance(1, watcher)

    XCTAssertEqual(looking.watched(path), after + 1, "the waits did not start over")
  }

  /// Catches a watch that the system refuses and that is then asked for again and again, with
  /// nothing said.
  func testAWatchThatMayNotBeSetUpIsGivenUpAtOnce() async {
    for code in [EACCES, EPERM] {
      let file = "/refused/\(code)"
      looking.answerWatch(of: file, with: .refused(code))

      let watcher = await armed(file)

      await advance(3600, watcher)

      XCTAssertNotNil(watcher.givenUp, "\(code)")
      XCTAssertEqual(looking.watched(file), 1, "\(code)")
    }
  }

  /// Catches a file called removed because it could not be looked at.
  func testAnUncheckedLookReportsNoRemoval() async {
    let watcher = await armed()

    looking.answerLook(of: path, with: .unchecked)
    await send(.changed, watcher)

    XCTAssertEqual(delivered, [])

    let seen = await watcher.signature()

    XCTAssertEqual(seen, ScriptedFileLooking.file(path))

    looking.answerLook(of: path, with: .missing)
    await advance(1, watcher)

    XCTAssertEqual(delivered, [.missing])
  }

  /// Catches a first look that could not be checked and is taken for no file, so the file that is
  /// there later is never delivered.
  func testAFileFirstSeenAfterAnUncheckedLookIsDelivered() async {
    looking.answerLook(of: path, with: .unchecked)

    let watcher = await armed()
    let first = await watcher.signature()

    XCTAssertNil(first)

    looking.answerLook(of: path, with: nil)
    await advance(1, watcher)

    XCTAssertEqual(delivered, [ScriptedFileLooking.file(path)])
  }

  /// Catches a crash that leaves the file unwatched, and a change made while no watch ran that goes
  /// unnoticed. A change of mode alone counts as one.
  func testAfterACrashTheWatchReturnsAtOnceAndReportsAChange() async {
    let watcher = await armed()

    looking.answerLook(of: path, with: .found(ScriptedFileLooking.file(path, mode: 0o100000)))
    await send(.lost(.crashed), watcher)

    XCTAssertEqual(looking.watched(path), 2)
    XCTAssertEqual(delivered, [ScriptedFileLooking.file(path, mode: 0o100000)])

    await send(.lost(.crashed), watcher)

    XCTAssertEqual(delivered.count, 1, "a watch that came back to the same file delivered it")
  }

  /// Catches a watch set up again at once after uniterm ended its helper, which could stick the
  /// next one, and a change made meanwhile that goes unnoticed.
  func testAfterAnEndTheWatchWaitsForTheKeyboard() async {
    let watcher = await armed()

    looking.answerLook(of: path, with: changedFile)
    await send(.lost(.ended), watcher)
    await advance(3600, watcher)

    XCTAssertEqual(looking.watched(path), 1)
    XCTAssertEqual(delivered, [])

    watcher.keyboardArrived()
    await watcher.settle()

    XCTAssertEqual(looking.watched(path), 2)
    XCTAssertEqual(looking.renewals, 1)
    XCTAssertEqual(delivered, [ScriptedFileLooking.file(path, size: 9)])
  }

  /// Catches a drive that sticks each time and has helpers ended and started in a loop.
  func testAPaneWithTheKeyboardRecoversByItselfOnceInAMinute() async {
    hasKeyboard = true

    let watcher = await armed()

    await send(.lost(.ended), watcher)

    XCTAssertEqual(looking.watched(path), 2)

    await send(.lost(.ended), watcher)
    await advance(RecoveryPace.interval - 1, watcher)

    XCTAssertEqual(looking.watched(path), 2)

    await advance(1, watcher)

    XCTAssertEqual(looking.watched(path), 3)
  }

  /// Catches a recovery that nobody asked for and that goes on after the user left the pane.
  func testLeavingThePaneWithdrawsARecovery() async {
    hasKeyboard = true

    let watcher = await armed()

    looking.hold(path)
    await held { looking.send(.lost(.ended), from: path) }

    hasKeyboard = false
    watcher.keyboardLeft()
    looking.release(path)
    await watcher.settle()
    await advance(3600, watcher)

    XCTAssertEqual(looking.watched(path), 2)

    watcher.keyboardArrived()
    await watcher.settle()

    XCTAssertEqual(looking.watched(path), 3)
  }

  /// Catches a watch that keeps crashing helpers and is set up again, and one that is given up
  /// without a word or leaves its caller waiting.
  func testAGivenUpWatchSaysSoAndAsksNoMore() async {
    let watcher = await armed()

    await send(.lost(.givenUp("It stopped.")), watcher)
    watcher.keyboardArrived()
    watcher.asked(atOnce: true)
    await advance(3600, watcher)

    XCTAssertEqual(givenUp, ["It stopped."])
    XCTAssertEqual(watcher.givenUp, "It stopped.")
    XCTAssertEqual(looking.watched(path), 1)
    XCTAssertEqual(looking.runningHandles, 0)
  }

  /// Catches a walk that goes on asking after a lookup that would crash the next helper too.
  func testALookThatIsGivenUpEndsTheWatch() async {
    looking.answerLook(of: path, with: .givenUp("It crashed."))

    let watcher = await armed()

    await advance(3600, watcher)

    XCTAssertEqual(givenUp, ["It crashed."])
    XCTAssertEqual(looking.watched(path), 1)
  }

  /// Catches a tab nobody sees that asks ahead of one somebody does, one that stays behind once it
  /// is selected, and an answer of the replaced ask that is taken for the new one's.
  func testABackgroundWatchAsksAheadOnceItIsLookedAt() async {
    looking.hold(path)

    var made: FileWatcher?
    await held { made = watcher(ask: FileAsk(isBackground: true)) }

    XCTAssertEqual(looking.calls.map(\.ask.isBackground), [true])

    var isArmed = false
    let waiting = Task { [made] in
      await made?.whenArmed()
      isArmed = true
    }

    await held { made?.hurry() }

    XCTAssertEqual(looking.calls.map(\.ask.isBackground), [true, false])

    // The replaced pass hears that it was cancelled on a later turn of the main actor.
    for _ in 0..<3 {
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
    }

    XCTAssertFalse(isArmed)

    looking.release(path)
    await waiting.value
  }

  /// Catches a user's Reload that waits for a helper to be started again, and a later try that
  /// still skips the wait.
  func testOnlyWhatTheUserAskedForSkipsTheRestartWait() async {
    looking.answerWatch(of: path, with: .unchecked)

    let watcher = await armed()

    watcher.asked(atOnce: true)
    await watcher.settle()
    await advance(5, watcher)

    XCTAssertEqual(looking.calls.map(\.ask.skipsRestartWait), [false, true, false])
  }

  /// Catches a link on the way or at the name that is not watched, so its change goes unnoticed.
  func testEveryLinkOnTheWayIsWatched() async {
    looking.answerWatch(of: "/a/b", with: .link(at: "/a", target: "x"))
    looking.answerLook(of: "/a", with: .link(target: "x"))
    looking.answerLook(of: "/x/b", with: .link(target: "../y/c"))

    _ = await armed("/a/b")

    XCTAssertEqual(
      looking.calls.filter { $0.kind == .watch }.map(\.path), ["/a/b", "/a", "/x/b", "/y/c"])
  }

  /// Catches a program's reload that starts the count of crashes and the pace over, so a loop of
  /// reloads keeps a watch that crashes its helper from being told apart or given up.
  func testAProgramsAskRenewsNeitherTheCrashCountNorThePace() async {
    hasKeyboard = true

    let watcher = await armed()

    await send(.lost(.ended), watcher)
    await send(.lost(.ended), watcher)

    XCTAssertEqual(looking.watched(path), 2)

    watcher.asked(atOnce: false)
    await watcher.settle()

    XCTAssertEqual(looking.watched(path), 3)
    XCTAssertEqual(looking.renewals, 0)

    await send(.lost(.ended), watcher)

    XCTAssertEqual(looking.watched(path), 3)

    watcher.asked(atOnce: true)
    await watcher.settle()

    XCTAssertGreaterThan(looking.renewals, 0)
  }

  /// Catches a skip of the restart wait that outlives the pass the user asked for, so that a later
  /// recovery that nobody asked for skips it too.
  func testAnAbandonedPassForgetsThatTheRestartWaitWasSkipped() async {
    looking.hold(path)

    var made: FileWatcher?
    await held { made = watcher(ask: FileAsk(skipsRestartWait: true)) }

    guard let watcher = made else { return XCTFail("no watcher") }

    looking.send(.lost(.ended), from: path)
    await watcher.whenArmed()
    looking.release(path)

    hasKeyboard = true
    watcher.keyboardArrived()
    await watcher.settle()

    XCTAssertEqual(looking.calls.last?.ask.skipsRestartWait, false)
  }

  /// Catches a file replaced by a link that loops, of which nothing is said.
  func testAFileReplacedByALoopOfLinksIsReportedGone() async {
    let watcher = await armed()

    looking.answerLook(of: path, with: .link(target: path))
    await send(.changed, watcher)

    XCTAssertEqual(delivered, [.missing])
  }

  /// Catches a loop of links followed for ever.
  func testALoopOfLinksEnds() async {
    looking.answerLook(of: "/l", with: .link(target: "/l"))

    _ = await armed("/l")

    XCTAssertEqual(looking.calls.filter { $0.kind == .look }.count, FileWatcher.links + 1)
    XCTAssertEqual(delivered, [])
  }

  /// Catches a marked file in a linked folder whose link is never watched, so no later change
  /// reaches the watcher.
  func testAChangeToAMarkedFileInALinkedFolderIsDelivered() async {
    let marked = "/a/\u{301}b"
    let real = "/x/\u{301}b"

    looking.answerWatch(of: marked, with: .link(at: "/a", target: "x"))
    looking.answerLook(of: "/a", with: .link(target: "x"))

    let watcher = await armed(marked)

    XCTAssertEqual(
      looking.calls.filter { $0.kind == .watch }.map(\.path), [marked, "/a", real])

    looking.answerLook(of: real, with: .found(ScriptedFileLooking.file(real, size: 9)))
    looking.send(.changed, from: real)
    await watcher.settle()

    XCTAssertEqual(delivered, [ScriptedFileLooking.file(real, size: 9)])
  }
}
