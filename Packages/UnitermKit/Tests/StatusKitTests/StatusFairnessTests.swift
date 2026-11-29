import XCTest

@testable import StatusKit

/// The fair backlog and the per-source budget, driven by a fake clock. Each expected value is
/// worked out by hand from the stated rules: a 1.5 s dwell, a 5 s idle timeout, a main bucket of 6
/// turns refilled every 10 s, and an error bucket of 1 turn refilled every 30 s.
final class StatusFairnessTests: XCTestCase {
  private func script(_ id: UInt64) -> StatusSource {
    .script(id: id, name: "Terminal session in Pane \(id)", pane: id)
  }

  private func texts(_ queue: StatusQueue, from source: StatusSource) -> [String] {
    queue.history.filter { $0.source == source }.map(\.text)
  }

  private func notices(_ queue: StatusQueue) -> [StatusMessage] {
    queue.history.filter { $0.source == .uniterm }
  }

  // MARK: Fair backlog

  /// Catches a backlog that lets the newest message of any source push every other source's
  /// waiting message off the bar. A, B, and C each wait, and each gets a turn in order.
  func testEverySourceGetsATurnInRotation() {
    var queue = StatusQueue()
    queue.post(level: .info, source: .uniterm, text: "start", at: 0)

    queue.post(level: .info, source: script(1), text: "a1", at: 0.1)
    queue.post(level: .info, source: script(1), text: "a2", at: 0.2)
    queue.post(level: .info, source: script(2), text: "b1", at: 0.3)
    queue.post(level: .error, source: script(3), text: "c1", at: 0.4)

    var shown: [String] = []

    for step in 1...3 {
      queue.advance(at: 1.5 * Double(step))
      shown.append(queue.current?.message.text ?? "")
    }

    XCTAssertEqual(shown, ["a2", "b1", "c1"])
  }

  /// Catches an error that folds into another source's error. Two sources each hold an error, and
  /// each shows its own, with only its own older error counted.
  func testAnErrorFoldsOnlyIntoTheSameSource() {
    var queue = StatusQueue()
    queue.post(level: .info, source: .uniterm, text: "start", at: 0)

    queue.post(level: .error, source: script(1), text: "e1", at: 0.1)
    queue.post(level: .error, source: script(2), text: "f1", at: 0.2)
    queue.post(level: .error, source: script(1), text: "e2", at: 0.3)

    queue.advance(at: 1.5)
    XCTAssertEqual(queue.current?.message.text, "e2")
    XCTAssertEqual(queue.current?.collapsedErrors, 1)

    queue.advance(at: 3)
    XCTAssertEqual(queue.current?.message.text, "f1")
    XCTAssertEqual(queue.current?.collapsedErrors, 0)
  }

  /// Catches a later lower-level post that replaces its source's waiting post. A waiting warning
  /// outlasts a later info from the same source, and a waiting error outlasts a later warning.
  func testALaterLowerLevelPostNeverReplacesAWaitingOne() {
    var queue = StatusQueue()
    queue.post(level: .info, source: .uniterm, text: "start", at: 0)

    queue.post(level: .warning, source: script(1), text: "w", at: 0.1)
    queue.post(level: .info, source: script(1), text: "i", at: 0.2)
    queue.post(level: .info, source: script(2), text: "j", at: 0.3)
    queue.post(level: .warning, source: script(2), text: "x", at: 0.4)

    queue.advance(at: 1.5)
    XCTAssertEqual(queue.current?.message.text, "w")

    queue.advance(at: 3)
    XCTAssertEqual(queue.current?.message.text, "x")
    XCTAssertEqual(queue.history.map(\.text), ["start", "w", "i", "j", "x"])
  }

  /// Catches a lone source that gets a turn for every post inside one dwell. Only its newest shows.
  func testALoneSourceShowsOnlyItsNewestOfAnyOneDwell() {
    var queue = StatusQueue()
    queue.post(level: .info, source: script(1), text: "a", at: 0)
    queue.post(level: .info, source: script(1), text: "b", at: 0.1)
    queue.post(level: .info, source: script(1), text: "c", at: 0.2)
    queue.post(level: .info, source: script(1), text: "d", at: 0.3)

    XCTAssertEqual(queue.pendingCount, 1)

    queue.advance(at: 1.5)
    XCTAssertEqual(queue.current?.message.text, "d")
    XCTAssertEqual(queue.history.map(\.text), ["a", "b", "c", "d"])
  }

  /// Catches a source that holds one waiting error and one waiting non-error, with their order
  /// left to chance. The error takes its turn first, whichever was posted first, and the source
  /// then waits behind the sources that were already queued.
  func testASourcesErrorTakesItsTurnBeforeItsNonErrorAndTheSourceThenRotatesBack() {
    var queue = StatusQueue()
    queue.post(level: .info, source: .uniterm, text: "start", at: 0)

    queue.post(level: .info, source: script(1), text: "a-info", at: 0.1)
    queue.post(level: .error, source: script(1), text: "a-error", at: 0.2)
    queue.post(level: .info, source: script(2), text: "b-info", at: 0.3)

    var shown: [String] = []

    for step in 1...3 {
      queue.advance(at: 1.5 * Double(step))
      shown.append(queue.current?.message.text ?? "")
    }

    XCTAssertEqual(shown, ["a-error", "b-info", "a-info"])
  }

  /// Catches a waiting area that drops uniterm's own reply to the user to make room. Forty
  /// sources wait with a bound of 32, and uniterm's line is still there.
  func testPastTheBoundOtherSourcesLoseTheirLinesBeforeUnitermDoes() {
    var queue = StatusQueue()
    queue.post(level: .info, source: script(1000), text: "shown", at: 0)
    queue.post(level: .warning, source: .uniterm, text: "The driver did not start", at: 0.1)

    for id in 1...40 {
      queue.post(level: .info, source: script(UInt64(id)), text: "line \(id)", at: 0.2)
    }

    XCTAssertLessThanOrEqual(queue.pendingCount, queue.policy.pendingLimit)

    var shown: Set<String> = []

    for step in 1...40 {
      queue.advance(at: 1.5 * Double(step))
      shown.insert(queue.current?.message.text ?? "")
    }

    XCTAssertTrue(shown.contains("The driver did not start"))
  }

  /// Catches an error that disappears at the bound. Sixty sources each hold an error. Waiting
  /// stays within its bound, every error stays unseen, and one line from uniterm counts the ones
  /// that left the queue, with no other source's label.
  func testErrorsPastTheBoundAreTalliedAndNeverDropped() {
    var queue = StatusQueue()
    queue.post(level: .info, source: .uniterm, text: "shown", at: 0)

    for id in 1...60 {
      queue.post(level: .error, source: script(UInt64(id)), text: "e\(id)", at: 0.1)
    }

    XCTAssertLessThanOrEqual(queue.pendingCount, queue.policy.pendingLimit)
    XCTAssertEqual(queue.unseenErrorCount, 60)

    var displays: [StatusDisplay] = []

    for step in 1...40 {
      queue.advance(at: 1.5 * Double(step))

      if let current = queue.current { displays.append(current) }
    }

    let tally = displays.filter { $0.message.source == .uniterm && $0.message.level == .error }

    XCTAssertEqual(tally.count, 1)
    XCTAssertTrue(tally[0].message.text.contains("29"), tally[0].message.text)

    let sourceLabels = displays.filter { $0.message.source == .uniterm }.map(\.message.text)

    XCTAssertFalse(sourceLabels.contains { $0.contains("Terminal session") })

    let shownErrors = Set(displays.filter { $0.message.source != .uniterm }.map(\.message.id)).count

    XCTAssertEqual(shownErrors + 29, 60, "an error was neither shown nor tallied")
  }

  // MARK: Budget

  /// The check that six lines 2 seconds apart are never limited.
  func testSixLinesTwoSecondsApartAreNeverLimited() {
    var queue = StatusQueue()

    for step in 0..<6 {
      let now = 2.0 * Double(step)
      queue.post(level: .info, source: script(1), text: "step \(step)", at: now)

      XCTAssertEqual(queue.current?.message.text, "step \(step)", "step \(step) waited")
    }

    XCTAssertTrue(notices(queue).isEmpty)
  }

  /// Catches a lone source that holds an idle bar for as long as it posts. It posts every 5 s,
  /// which holds the bar all the time while its turns last. Settled, it gets one turn in 10 s, and
  /// each turn stays 5 s, so the bar is held at most half the time. The count is taken over the
  /// ten minutes after the first ten.
  func testALoneSourcePostingEveryFiveSecondsHoldsTheBarAtMostHalfTheTime() {
    var queue = StatusQueue()
    var held = 0.0
    var sampled = 0.0
    var now = 0.0

    while now < 1200 {
      if now.truncatingRemainder(dividingBy: 5) == 0 {
        queue.post(level: .info, source: script(1), text: "tick \(Int(now))", at: now)
      }

      queue.advance(at: now)

      if now >= 600 {
        sampled += 1
        if queue.current != nil { held += 1 }
      }

      now += 0.5
    }

    XCTAssertLessThanOrEqual(held / sampled, 0.5)
    XCTAssertGreaterThan(held / sampled, 0.4, "the source was starved, not limited")
  }

  /// Catches a limit that posts a notice per held post. A source posting once a second for ten
  /// minutes brings one notice, from uniterm, naming the source by its full label.
  func testOnePostEverySecondForTenMinutesBringsOneNotice() {
    var queue = StatusQueue()

    for second in 0..<600 {
      let now = Double(second)
      queue.post(level: .info, source: script(1), text: "tick \(second)", at: now)
      queue.advance(at: now)
    }

    let found = notices(queue)

    XCTAssertEqual(found.count, 1)
    XCTAssertEqual(found.first?.level, .info)
    XCTAssertTrue(found[0].text.contains("Terminal session in Pane 1"), found[0].text)
    XCTAssertEqual(queue.history.count, queue.policy.otherHistoryLimit)
  }

  /// Catches a held post that waits for another post to show. The source spends six turns by 7.5 s.
  /// Its seventh post, at 8 s, is held, and the notice takes the bar at 9 s. The held post takes
  /// its turn at 10.5 s, once the bucket allows and the notice has had its dwell. That turn spends
  /// the bucket, so the next one is at 20 s. The last word, posted at 16 s on a bar that went idle,
  /// shows at 20 s with nothing else posting.
  func testAHeldPostShowsOnAnIdleBarWhenTheBucketRefills() {
    var queue = StatusQueue()

    for step in 0..<6 {
      queue.post(level: .info, source: script(1), text: "step \(step)", at: 1.5 * Double(step))
    }

    queue.post(level: .info, source: script(1), text: "seventh", at: 8)
    XCTAssertEqual(queue.current?.message.text, "step 5")
    XCTAssertEqual(queue.nextWake(), 9)

    queue.advance(at: 9)
    XCTAssertEqual(queue.current?.message.source, .uniterm)

    queue.advance(at: 10.5)
    XCTAssertEqual(queue.current?.message.text, "seventh")

    queue.advance(at: 15.5)
    XCTAssertNil(queue.current)

    queue.post(level: .info, source: script(1), text: "Done", at: 16)
    XCTAssertNil(queue.current, "an over-budget post took a turn")
    XCTAssertEqual(queue.nextWake(), 20)

    queue.advance(at: 20)
    XCTAssertEqual(queue.current?.message.text, "Done")
    XCTAssertEqual(queue.history.last?.text, "Done")
  }

  /// Catches an error that spends the progress lines' turns, or the other way around. A "Failed"
  /// after a burst of progress lines gets its own turn.
  func testAnErrorTurnSpendsOnlyTheErrorBucket() {
    var queue = StatusQueue()

    for step in 0..<12 {
      queue.post(level: .info, source: script(1), text: "p\(step)", at: 2.0 * Double(step))
    }

    queue.post(level: .error, source: script(1), text: "Failed", at: 24)
    XCTAssertEqual(queue.current?.message.text, "Failed")
  }

  /// Catches an error that folds with no cap on turns. A second error inside the error bucket's
  /// refill is held, with its unseen mark raised at once, and a third folds into it. The notice
  /// takes the bar meanwhile, and the held error shows at 30 s with the older one counted.
  func testASecondErrorIsHeldUntilTheErrorBucketRefills() {
    var queue = StatusQueue()
    queue.post(level: .error, source: script(1), text: "E1", at: 0)
    queue.post(level: .error, source: script(1), text: "E2", at: 5)
    queue.post(level: .error, source: script(1), text: "E3", at: 6)

    XCTAssertEqual(queue.current?.message.source, .uniterm, "the notice waited for no turn")
    XCTAssertTrue(queue.hasUnseenError)
    XCTAssertEqual(queue.unseenErrorCount, 3)
    XCTAssertEqual(notices(queue).count, 1, "an error flood brings one notice, not one per error")

    queue.advance(at: 29.9)
    XCTAssertNil(queue.current, "the held error took a turn early")

    queue.advance(at: 30)
    XCTAssertEqual(queue.current?.message.text, "E3")
    XCTAssertEqual(queue.current?.collapsedErrors, 1)
  }

  /// Catches a held error that blocks the source's within-budget lines. The error waits for the
  /// error bucket, and an info from the same source shows in its own turn.
  func testAHeldErrorLeavesTheNonErrorTurnsAlone() {
    var queue = StatusQueue()
    queue.post(level: .error, source: script(1), text: "E1", at: 0)
    queue.post(level: .error, source: script(1), text: "E2", at: 2)
    queue.advance(at: 2)
    queue.post(level: .info, source: script(1), text: "info", at: 4)

    XCTAssertEqual(queue.current?.message.text, "info")

    queue.advance(at: 30)
    XCTAssertEqual(queue.current?.message.text, "E2")
  }

  /// Catches the budget leaking into the host's own lines. uniterm posts as fast as it likes and
  /// every line takes its turn.
  func testTheUnitermSourceIsNeverBudgeted() {
    var queue = StatusQueue()

    for step in 0..<20 {
      queue.post(level: .info, source: .uniterm, text: "u\(step)", at: 2.0 * Double(step))
      XCTAssertEqual(queue.current?.message.text, "u\(step)")
    }

    XCTAssertEqual(queue.history.count, 20)
  }

  /// Catches a held post that keeps the line on the bar. The seventh post is held, the notice takes
  /// the bar, and the seventh turn comes at 10.5 s. The eighth post waits for 20 s, and the seventh
  /// line still clears at its idle timeout, 15.5 s.
  func testAHeldPostNeverKeepsTheShownLinePastItsIdleTimeout() {
    var queue = StatusQueue()

    for step in 0..<6 {
      queue.post(level: .info, source: script(1), text: "p\(step)", at: 1.5 * Double(step))
    }

    queue.post(level: .info, source: script(1), text: "p6", at: 8)
    queue.advance(at: 9)
    queue.advance(at: 10.5)
    queue.post(level: .info, source: script(1), text: "p7", at: 11)

    XCTAssertEqual(queue.current?.message.text, "p6")

    queue.advance(at: 15.4)
    XCTAssertEqual(queue.current?.message.text, "p6")

    queue.advance(at: 15.5)
    XCTAssertNil(queue.current)
  }

  // MARK: Limited stretches

  /// Drives a source over its budget with 24 posts half a second apart. The bar takes a turn every
  /// 1.5 s at most, so the sixth turn is at 7.5 s, and the source holds its seventh from 8 s.
  @discardableResult
  private func limitScript(_ queue: inout StatusQueue, _ source: StatusSource) -> Set<String> {
    var shown: Set<String> = []

    for step in 0..<24 {
      queue.post(level: .info, source: source, text: "tick \(step)", at: 0.5 * Double(step))

      if let text = queue.current?.message.text { shown.insert(text) }
    }

    return shown
  }

  /// Catches a held-back count that is never recorded when the source goes quiet. 24 posts, then
  /// silence: the stretch ends when the buckets are whole, and the count lands with no other post.
  func testTheHeldBackCountIsRecordedWhenTheStretchEnds() {
    var queue = StatusQueue()
    limitScript(&queue, script(1))

    let wake = queue.nextWake()
    XCTAssertNotNil(wake)

    var recorded: StatusMessage?

    for _ in 0..<20 {
      guard let next = queue.nextWake() else { break }

      queue.advance(at: next)
      recorded = queue.history.first { $0.text.contains("held back") }

      if recorded != nil { break }
    }

    XCTAssertNotNil(recorded, "the stretch never ended")
    XCTAssertEqual(recorded?.source, script(1))
    XCTAssertEqual(recorded?.level, .info)
    XCTAssertEqual(queue.budgetedSourceCount, 0, "a whole bucket left state behind")
  }

  /// Catches a count that includes posts that did get a turn, or posts from before the stretch. The
  /// source holds its seventh turn from 8 s, where tick 16 is posted. Ticks 16 to 22 are each
  /// replaced by the next before they take a turn, and tick 23 shows at the refill, so 7 never got
  /// a turn. The 16 posts before the stretch that a newer post replaced are not in the count.
  func testTheHeldBackCountExcludesPostsThatGotATurn() {
    var queue = StatusQueue()
    var shown = limitScript(&queue, script(1))

    while let next = queue.nextWake() {
      queue.advance(at: next)

      if let text = queue.current?.message.text { shown.insert(text) }
    }

    let count = queue.history.first { $0.text.contains("held back") }
      .flatMap { Int($0.text.split(separator: " ").first ?? "") }

    XCTAssertEqual(count, 7)
    XCTAssertTrue(shown.contains("tick 23"))
    XCTAssertFalse(shown.contains("tick 22"))
  }

  /// Catches a stretch that outlives its pane. Closing the pane records the count at once and
  /// forgets the source's budget.
  func testClosingThePaneEndsTheStretchAndRecordsTheCount() {
    var queue = StatusQueue()
    let pane = StatusSource.pane(id: 4, name: "zsh")

    limitScript(&queue, pane)
    XCTAssertEqual(queue.budgetedSourceCount, 1)

    queue.removePending(fromPane: 4, at: 12)

    XCTAssertEqual(queue.budgetedSourceCount, 0)
    XCTAssertTrue(queue.history.contains { $0.source == pane && $0.text.contains("held back") })
  }

  /// Catches a held entry that outlives its source. Ending the source drops its held lines from the
  /// queue and keeps them in the history, and a within-budget line of another source stays.
  func testEndingASourceDropsItsHeldEntries() {
    var queue = StatusQueue()
    limitScript(&queue, script(1))
    queue.post(level: .info, source: script(2), text: "other", at: 12)

    let before = queue.pendingCount
    XCTAssertTrue(queue.endSource(script(1).key, at: 12))

    XCTAssertLessThan(queue.pendingCount, before)
    XCTAssertTrue(queue.history.contains { $0.text == "tick 23" })
    XCTAssertTrue(
      queue.history.contains { $0.source == script(1) && $0.text.contains("held back") })

    var shown: Set<String> = []

    for step in 0..<40 {
      queue.advance(at: 12 + 1.5 * Double(step))
      shown.insert(queue.current?.message.text ?? "")
    }

    XCTAssertTrue(shown.contains("other"))
    XCTAssertFalse(shown.contains("tick 23"), "a held line of the ended source still showed")
  }

  /// Catches a post that was meant for the history alone spending a turn. A record takes no turn,
  /// so a thousand of them leave the budget whole.
  func testRecordsAndAttentionPostsSpendNoBudget() {
    var queue = StatusQueue()

    for index in 0..<1000 {
      queue.record(
        level: .warning, source: script(1), text: "r\(index)", raisesSignal: true, at: 0)
    }

    XCTAssertEqual(queue.budgetedSourceCount, 0)

    queue.post(level: .info, source: script(1), text: "now", at: 0)
    XCTAssertEqual(queue.current?.message.text, "now")
    XCTAssertEqual(queue.history.filter { $0.source == .uniterm }.count, 0)
  }

  /// Catches a turn that is spent when a post arrives. Twenty posts inside one dwell fold to one
  /// shown line, so they spend one turn and the source is not limited.
  func testABurstTheBacklogFoldsSpendsOneTurn() {
    var queue = StatusQueue()
    queue.post(level: .info, source: .uniterm, text: "start", at: 0)

    for index in 0..<20 {
      queue.post(level: .info, source: script(1), text: "b\(index)", at: 0.01 * Double(index))
    }

    queue.advance(at: 1.5)

    XCTAssertEqual(queue.current?.message.text, "b19")
    XCTAssertEqual(queue.history.filter { $0.source == .uniterm }.count, 1)

    for second in 1...5 {
      queue.post(level: .info, source: script(1), text: "c\(second)", at: 1.5 + 2 * Double(second))
      XCTAssertEqual(queue.current?.message.text, "c\(second)")
    }
  }

  /// Catches a host line that spends a budget or is limited by a notice. A source in a limited
  /// stretch does not stop the host's own lines, and they never name another source's label.
  func testTheHostsLinesAreNeverHeldWhileASourceIsLimited() {
    var queue = StatusQueue()
    limitScript(&queue, script(1))
    queue.post(level: .warning, source: .uniterm, text: "The driver did not start", at: 12)

    var shown: Set<String> = [queue.current?.message.text ?? ""]

    while let next = queue.nextWake(), next < 60 {
      queue.advance(at: next)
      shown.insert(queue.current?.message.text ?? "")
    }

    XCTAssertTrue(shown.contains("The driver did not start"))
  }

  /// Catches a repeat that coalesces into a waiting line and is lost from the count. After the
  /// source's 24 posts, tick 23 is held. Three more posts of the same text coalesce into it. Each
  /// would be its own post that never got a turn, so the count is 7 plus 3.
  func testRepeatsOfAHeldPostCountAsHeldBack() {
    var queue = StatusQueue()
    limitScript(&queue, script(1))

    for _ in 0..<3 {
      queue.post(level: .info, source: script(1), text: "tick 23", at: 12)
    }

    while let next = queue.nextWake() {
      queue.advance(at: next)
    }

    let count = queue.history.first { $0.text.contains("held back") }
      .flatMap { Int($0.text.split(separator: " ").first ?? "") }

    XCTAssertEqual(count, 10)
  }

  /// Catches a repeat of the line on the bar that counts as held back. It showed, since the bar
  /// already holds it, so the count stays at 7.
  func testARepeatOfTheLineOnTheBarIsNotHeldBack() {
    var queue = StatusQueue()
    limitScript(&queue, script(1))

    var now = 12.0

    while queue.current?.message.text != "tick 23", let next = queue.nextWake() {
      now = next
      queue.advance(at: next)
    }

    XCTAssertEqual(queue.current?.message.text, "tick 23")
    queue.post(level: .info, source: script(1), text: "tick 23", at: now + 0.1)

    while let next = queue.nextWake() { queue.advance(at: next) }

    let count = queue.history.first { $0.text.contains("held back") }
      .flatMap { Int($0.text.split(separator: " ").first ?? "") }

    XCTAssertEqual(count, 7)
  }

  /// Catches a held error that the waiting bound moves into the tally, and that its source's
  /// stretch then forgets. The source reads "nothing held back" though the error never got a turn.
  func testAHeldErrorThatJoinsTheTallyCountsAsHeldBack() {
    var policy = StatusPolicy()
    policy.pendingLimit = 4

    var queue = StatusQueue(policy: policy)
    queue.post(level: .error, source: script(1), text: "E1", at: 0)
    queue.post(level: .error, source: script(1), text: "E2", at: 2)

    for id in 10..<20 {
      queue.post(level: .error, source: script(UInt64(id)), text: "other \(id)", at: 2.5)
    }

    while let next = queue.nextWake(), next < 200 {
      queue.advance(at: next)
    }

    queue.advance(at: 300)

    let row = queue.history.first { $0.source == script(1) && $0.text.contains("held back") }

    XCTAssertEqual(row?.text.split(separator: " ").first, "1", row?.text ?? "no row")
  }

  /// The tally on the bar behaves like any error. Dismissing it shows the next line, and the
  /// unseen marks belong to the records it counts, so acknowledging them clears the signal.
  func testTheTallyOnTheBarDismissesAndLeavesTheUnseenMarksToTheirRecords() {
    var policy = StatusPolicy()
    policy.pendingLimit = 4

    var queue = StatusQueue(policy: policy)
    queue.post(level: .info, source: .uniterm, text: "start", at: 0)

    for id in 1...10 {
      queue.post(level: .error, source: script(UInt64(id)), text: "e\(id)", at: 0.1)
    }

    var now = 1.5

    while queue.current?.message.source != .uniterm || queue.current?.message.level != .error {
      queue.advance(at: now)
      now += 1.5
      XCTAssertLessThan(now, 60, "the tally never showed")
    }

    XCTAssertEqual(queue.unseenErrorCount, 10)
    XCTAssertTrue(queue.dismissCurrent(at: now))
    XCTAssertEqual(queue.unseenErrorCount, 10)

    queue.acknowledge(ids: queue.unseenIDs)

    XCTAssertFalse(queue.hasUnseenError)
  }

  /// Pins that a pane's reply to the user's own click is budgeted like the pane's other posts, and
  /// still arrives in its turn while the budget has them. A fresh pane's warning takes the next turn
  /// after the flooding pane's, one dwell later, and never waits for the flood to end.
  func testAFreshPanesWarningTakesTheNextTurnBehindAnotherPanesFlood() {
    var queue = StatusQueue()
    let flooder = StatusSource.pane(id: 1, name: "zsh")

    for index in 0..<100 {
      queue.post(level: .info, source: flooder, text: "n\(index)", at: 0.01 * Double(index))
    }

    queue.post(
      level: .warning, source: .pane(id: 2, name: "zsh"), text: "Not opened: a relative path",
      at: 1.6)

    XCTAssertEqual(queue.current?.message.text, "n99")

    queue.advance(at: 3.1)
    XCTAssertEqual(queue.current?.message.text, "Not opened: a relative path")
  }
}
