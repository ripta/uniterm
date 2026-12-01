import XCTest

@testable import StatusKit

private final class ManualClock: StatusClock, @unchecked Sendable {
  var now: TimeInterval = 0
}

/// Holds the wakeups that a center asks for, so a test fires them by hand.
@MainActor
private final class ManualScheduler {
  var scheduled: [(delay: TimeInterval, action: @MainActor () -> Void, id: Int)] = []
  var cancelled: Set<Int> = []
  private var counter = 0

  func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void)
    -> @MainActor () ->
    Void
  {
    counter += 1
    let id = counter
    scheduled.append((delay, action, id))
    return { [weak self] in self?.cancelled.insert(id) }
  }

  func fireLast() {
    guard let last = scheduled.last, !cancelled.contains(last.id) else { return }

    last.action()
  }
}

@MainActor
final class StatusCenterTests: XCTestCase {
  /// Catches a record that the center keeps from its observers. The history panel redraws from
  /// the observers, so a record that skips them would show up only after the next post.
  func testARecordTellsObserversAndLeavesTheBarAlone() {
    let center = StatusCenter(clock: ManualClock(), scheduler: ManualScheduler().schedule)
    var calls = 0
    center.addObserver { calls += 1 }

    center.record(level: .warning, source: .uniterm, text: "kept")

    XCTAssertEqual(calls, 1)
    XCTAssertEqual(center.history.map(\.text), ["kept"])
    XCTAssertNil(center.display)
    XCTAssertFalse(center.hasUnseenError)
  }

  /// Catches a held post that waits for another post to show. The center must schedule a wake for the
  /// budget's refill, since nothing else is due, and the held line shows when it fires.
  func testAHeldPostIsScheduledForTheNextRefill() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)

    let producer = center.scriptSource(
      key: "session:1", name: "Terminal session in Pane 1", pane: 1)

    for step in 0..<6 {
      clock.now = 1.5 * Double(step)
      producer.post(level: .info, text: "step \(step)")
    }

    clock.now = 8
    producer.post(level: .info, text: "held")
    XCTAssertEqual(center.display?.message.text, "step 5")

    clock.now = 9
    scheduler.fireLast()
    XCTAssertEqual(center.display?.message.source, .uniterm)

    clock.now = 10.5
    scheduler.fireLast()
    XCTAssertEqual(center.display?.message.text, "held")
  }

  /// Catches a session that ends and leaves its source usable. After it ends the old producer posts
  /// nothing, since nothing can post as that session again.
  func testEndingAScriptSourceRetiresItsProducer() {
    let center = StatusCenter(clock: ManualClock(), scheduler: ManualScheduler().schedule)
    let producer = center.scriptSource(
      key: "session:1", name: "Terminal session in Pane 1", pane: 1)

    center.endScriptSource(key: "session:1")
    producer.post(level: .info, text: "late")

    XCTAssertTrue(center.history.isEmpty)
    XCTAssertEqual(center.scriptSourceCount, 0)
  }

  /// Catches an applet that retires and leaves its held line waiting, or its limited stretch
  /// unrecorded. The applet posts 24 lines half a second apart, which holds its last one. Retiring
  /// it ends the source, so the held line never shows and the held-back count lands in the history
  /// at once.
  func testRetiringALimitedAppletDropsItsHeldLineAndRecordsTheCount() throws {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)
    let producer = try XCTUnwrap(center.issueProducer(kind: .applet, name: "Loop"))

    for step in 0..<24 {
      clock.now = 0.5 * Double(step)
      producer.post(level: .info, text: "tick \(step)")
    }

    clock.now = 12
    XCTAssertFalse(center.history.contains { $0.text.contains("held back") })

    producer.retire()

    XCTAssertTrue(
      center.history.contains { $0.source == producer.source && $0.text.contains("held back") },
      "the stretch was not recorded when the applet retired")

    var shown: Set<String> = []

    for step in 1...40 {
      clock.now = 12 + 1.5 * Double(step)
      scheduler.fireLast()
      shown.insert(center.display?.message.text ?? "")
    }

    XCTAssertFalse(shown.contains("tick 23"), "a held line of a retired applet showed")
  }

  /// Catches a center that never wakes the model, so an info message stays on the bar forever.
  func testWakeClearsInfoAtTheIdleTimeout() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)

    center.post(level: .info, source: .uniterm, text: "hello")

    XCTAssertEqual(center.display?.message.text, "hello")
    XCTAssertEqual(scheduler.scheduled.last?.delay, 5)

    clock.now = 5
    scheduler.fireLast()

    XCTAssertNil(center.display)
  }

  /// Catches a stale wakeup. Posting again cancels the earlier wakeup and asks for a new one.
  func testPostReplacesThePendingWakeup() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)

    center.post(level: .info, source: .uniterm, text: "a")
    center.post(level: .info, source: .uniterm, text: "b")

    XCTAssertEqual(scheduler.cancelled.count, 1)
    XCTAssertEqual(scheduler.scheduled.last?.delay, 1.5)

    clock.now = 1.5
    scheduler.fireLast()

    XCTAssertEqual(center.display?.message.text, "b")
  }

  /// Catches a pane close that edits the queue and leaves the old wakeup in place.
  ///
  /// The wakeup is at 1.5 while b waits. With b gone it moves to a's idle timeout at 5.
  func testPaneClosedReschedulesTheWakeupAndNotifies() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)
    var count = 0
    center.addObserver { count += 1 }

    center.post(level: .info, source: .uniterm, text: "a")
    center.post(level: .info, source: .pane(id: 3, name: "zsh"), text: "b")
    XCTAssertEqual(scheduler.scheduled.last?.delay, 1.5)
    XCTAssertEqual(count, 2)

    center.paneClosed(id: 3)

    XCTAssertEqual(count, 3)
    XCTAssertEqual(scheduler.scheduled.last?.delay, 5)
    XCTAssertEqual(center.history.map(\.text), ["a", "b"])

    center.paneClosed(id: 3)
    XCTAssertEqual(count, 3, "a close with nothing queued is not a change")
  }

  /// Catches a pane close that adds the held-back row and tells no observer. The held line of the
  /// limited source already showed, so nothing leaves the queue, yet the history gained a row that
  /// an open history must show.
  func testClosingThePaneOfALimitedSourceNotifiesWhenOnlyTheCountIsRecorded() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)
    let producer = center.scriptSource(key: "session:1", name: "s", pane: 4)

    for step in 0..<24 {
      clock.now = 0.5 * Double(step)
      producer.post(level: .info, text: "tick \(step)")
    }

    for step in 1...40 where center.display?.message.text != "tick 23" {
      clock.now = 12 + 1.5 * Double(step)
      scheduler.fireLast()
    }

    XCTAssertEqual(center.display?.message.text, "tick 23", "the held line never showed")
    XCTAssertFalse(center.history.contains { $0.text.contains("held back") })
    XCTAssertEqual(center.queue.pendingCount, 0)

    var calls = 0
    center.addObserver { calls += 1 }

    center.paneClosed(id: 4)

    XCTAssertTrue(center.history.contains { $0.text.contains("held back") })
    XCTAssertEqual(calls, 1, "an open history was not told about the new row")
  }

  func testObserversHearEveryChange() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)
    var count = 0
    center.addObserver { count += 1 }

    center.post(level: .error, source: .uniterm, text: "E")
    XCTAssertTrue(center.hasUnseenError)
    center.acknowledge(ids: center.history.map(\.id))
    center.dismissCurrent()

    XCTAssertEqual(count, 3)
    XCTAssertFalse(center.hasUnseenError)
    XCTAssertNil(center.display)
  }

  /// Catches a missed warning that leaves no trace, and an error that times out.
  ///
  /// The warning clears at 5 s and the lesser signal stays. The error is still on the bar at 100 s.
  /// Acknowledging the error's record clears its signal and leaves the warning's.
  func testAClearedWarningLeavesALesserSignalAndAnErrorNeverTimesOut() {
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(clock: clock, scheduler: scheduler.schedule)

    center.post(level: .warning, text: "cut")
    XCTAssertTrue(center.hasUnseenWarning)
    XCTAssertFalse(center.hasUnseenError)

    clock.now = 5
    scheduler.fireLast()
    XCTAssertNil(center.display)
    XCTAssertTrue(center.hasUnseenWarning)

    clock.now = 6
    center.post(level: .error, text: "lost")
    clock.now = 100
    scheduler.fireLast()
    XCTAssertEqual(center.display?.message.text, "lost")
    XCTAssertTrue(center.hasUnseenError)

    center.acknowledge(ids: [center.history[1].id])
    XCTAssertFalse(center.hasUnseenError)
    XCTAssertTrue(center.hasUnseenWarning)
  }

  /// Catches a delivery that mishandles one of its three ways. Each way is checked at the center,
  /// where hosts call it.
  func testDeliveryHasThreeWays() throws {
    let center = StatusCenter(clock: ManualClock(), scheduler: ManualScheduler().schedule)
    let pane = StatusSource.pane(id: 4, name: "csv")

    center.deliver(.historyOnly, level: .warning, source: pane, text: "a")
    XCTAssertNil(center.display)
    XCTAssertFalse(center.hasUnseenWarning)

    center.deliver(.attention, level: .warning, source: pane, text: "b")
    XCTAssertNil(center.display)
    XCTAssertTrue(center.hasUnseenWarning)

    center.deliver(.message, level: .info, source: pane, text: "c")
    XCTAssertEqual(center.display?.message.text, "c")
    XCTAssertEqual(center.history.count, 3)
  }

  /// Catches a delivery that lets a producer present under an identity the center never issued.
  func testDeliveryRefusesAnUnissuedProducer() {
    let center = StatusCenter(clock: ManualClock(), scheduler: ManualScheduler().schedule)

    XCTAssertNil(
      center.deliver(.message, level: .info, source: .applet(id: 9, name: "x"), text: "forged"))
    XCTAssertTrue(center.history.isEmpty)
  }

  private func makeCenter(_ policy: StatusPolicy = .standard) -> StatusCenter {
    StatusCenter(policy: policy, clock: ManualClock(), scheduler: ManualScheduler().schedule)
  }

  /// Catches two connections of one terminal session that read as two sources, and two sessions
  /// that read as one. A label that changes between posts must not change the identity.
  func testOneKeyIsOneSourceWhateverTheLabel() {
    let center = makeCenter()
    let first = center.scriptSource(
      key: "session:1:2:3", name: "a, Terminal session in Pane 2", pane: 2)
    let second = center.scriptSource(
      key: "session:1:2:3", name: "b, Terminal session in Pane 2", pane: 2)
    let other = center.scriptSource(
      key: "session:1:2:4", name: "a, Terminal session in Pane 2", pane: 2)

    XCTAssertEqual(first.source.key, second.source.key)
    XCTAssertNotEqual(first.source.key, other.source.key)
  }

  /// Catches script sources that use the producer limit, so applets and a new session could be
  /// locked out by sessions that already ended.
  func testScriptSourcesNeverUseProducerSlots() {
    var policy = StatusPolicy()
    policy.producerLimit = 1

    let center = makeCenter(policy)

    for index in 0..<10 {
      center.scriptSource(key: "session:\(index)", name: "s", pane: 1).post(
        level: .info, text: "m\(index)")
    }

    XCTAssertEqual(center.history.count, 10)
    XCTAssertNotNil(center.issueProducer(kind: .applet, name: "still free"))
  }

  /// Catches a source table that grows with every session ever seen. The least recently used
  /// source is forgotten, and posts as a new source if it returns.
  func testScriptSourceMemoryIsBounded() {
    var policy = StatusPolicy()
    policy.scriptSourceLimit = 3

    let center = makeCenter(policy)
    let oldest = center.scriptSource(key: "k0", name: "s", pane: nil).source.key

    for index in 1..<10 { _ = center.scriptSource(key: "k\(index)", name: "s", pane: nil) }

    XCTAssertEqual(center.scriptSourceCount, 3)
    XCTAssertNotEqual(center.scriptSource(key: "k0", name: "s", pane: nil).source.key, oldest)
  }

  /// Catches a source the center forgets for room that keeps its queue state. Its held line would
  /// keep taking turns, and its stretch would never be recorded, since a later end of the session
  /// finds no source to end. Forgetting it ends it: the held line leaves the bar's queue and the
  /// count lands in the history.
  func testForgettingALimitedSourceEndsItsQueueState() {
    var policy = StatusPolicy()
    policy.scriptSourceLimit = 2

    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let center = StatusCenter(policy: policy, clock: clock, scheduler: scheduler.schedule)
    let noisy = center.scriptSource(key: "noisy", name: "s", pane: nil)

    for step in 0..<24 {
      clock.now = 0.5 * Double(step)
      noisy.post(level: .info, text: "tick \(step)")
    }

    clock.now = 12
    XCTAssertGreaterThan(center.queue.pendingCount, 0, "the source holds nothing")

    _ = center.scriptSource(key: "b", name: "s", pane: nil)
    _ = center.scriptSource(key: "c", name: "s", pane: nil)

    center.endScriptSource(key: "noisy")

    XCTAssertEqual(center.queue.pendingCount, 0, "a forgotten source's held line still waits")
    XCTAssertTrue(
      center.history.contains { $0.source == noisy.source && $0.text.contains("held back") },
      "the forgotten source's stretch was never recorded")
    XCTAssertEqual(center.queue.budgetedSourceCount, 0)
  }

  /// Catches a forgotten source that keeps posting through an old producer.
  func testAForgottenSourceCannotPostThroughAnOldProducer() {
    var policy = StatusPolicy()
    policy.scriptSourceLimit = 1

    let center = makeCenter(policy)
    let old = center.scriptSource(key: "k0", name: "s", pane: nil)

    _ = center.scriptSource(key: "k1", name: "s", pane: nil)
    old.post(level: .info, text: "late")

    XCTAssertTrue(center.history.isEmpty)
  }

  /// Catches a pane close that leaves its sessions' waiting lines on the bar, or ends another
  /// pane's. The lines stay in the history, and the source is forgotten with its pane.
  func testClosingAPaneDropsTheWaitingLinesOfItsScriptSources() {
    let center = makeCenter()
    let mine = center.scriptSource(key: "session:a", name: "s", pane: 2)
    let theirs = center.scriptSource(key: "session:b", name: "s", pane: 3)

    theirs.post(level: .info, text: "shown")
    mine.post(level: .info, text: "waiting")
    theirs.post(level: .info, text: "other waiting")

    XCTAssertEqual(center.queue.pendingCount, 2)

    center.paneClosed(id: 2)

    XCTAssertEqual(center.queue.pendingCount, 1)
    XCTAssertEqual(center.history.count, 3)
    XCTAssertEqual(center.scriptSourceCount, 1)

    mine.post(level: .info, text: "after close")
    XCTAssertEqual(center.history.count, 3, "a forgotten source posted")
  }

  /// Catches script rows that join a pane's own history rows, so the filter menu lists a script
  /// as a pane and Focus Pane acts on a row that names no pane of its own.
  func testScriptRowsDoNotJoinAPanesHistory() {
    let center = makeCenter()

    center.scriptSource(key: "session:a", name: "s", pane: 2).post(level: .info, text: "x")

    XCTAssertTrue(center.queue.historyPanes().isEmpty)
    XCTAssertTrue(center.queue.history(forPane: 2).isEmpty)
  }

  /// Catches a pane title that reads as the host. Case, padding, invisible characters, and a
  /// separator after the name all read as it. A longer word does not.
  func testReadsAsHost() {
    for name in [
      "uniterm", "Uniterm: Pane 2", "  UNITERM ", "uni\u{200B}term", "uniterm-sh", "uniterm 2",
    ] {
      XCTAssertTrue(StatusSource.readsAsHost(name), name)
    }

    for name in ["unitermctl", "uniterms", "my uniterm", "", "term"] {
      XCTAssertFalse(StatusSource.readsAsHost(name), name)
    }
  }

  /// Catches a title that renders as `uniterm` through characters that draw nothing. Hangul fillers
  /// are letters that draw blank, and a combining grapheme joiner or a variation selector draws
  /// nothing inside the word. Width variants fold to the same word. A filler after the name
  /// separates it from the next word, as a space does.
  func testReadsAsHostThroughBlankAndInvisibleCharacters() {
    for name in [
      "\u{3164}uniterm", "\u{115F}uniterm: x", "\u{FFA0}\u{1160}uniterm", "uni\u{34F}term",
      "uni\u{FE0F}term", "u\u{0301}niterm",
      "\u{FF55}\u{FF4E}\u{FF49}\u{FF54}\u{FF45}\u{FF52}\u{FF4D}: x",
      "uniterm\u{3164}x",
    ] {
      XCTAssertTrue(StatusSource.readsAsHost(name), name.unicodeScalars.map(\.value).description)
    }
  }
}
