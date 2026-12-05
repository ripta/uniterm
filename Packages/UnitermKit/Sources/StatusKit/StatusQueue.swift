import Foundation

/// The pure model behind the status bar message area.
///
/// Every method takes the current time, so a test drives it with a fake clock. The queue never
/// reads a clock itself.
public struct StatusQueue: Sendable {
  /// One waiting message. A source holds at most one of each kind, an error and a non-error,
  /// except the host, which holds every line it posts.
  private struct Pending: Sendable {
    var message: StatusMessage

    /// Older errors from the same source folded into this one, oldest first.
    var folded: [StatusMessage] = []

    /// Folded errors that left `folded` to stay within its bounds. They are only counted.
    var foldedLost = 0

    /// True for the one line that counts the errors that left the waiting area. The count is the
    /// number of errors, and the line carries no other source's label.
    var isTally = false
    var tallied = 0

    var collapsed: Int { folded.count + foldedLost }
    var isError: Bool { message.level == .error }
    var key: StatusSourceKey { message.source.key }
  }

  /// A source's budget of bar turns, and the limited stretch it may be in.
  private struct Budget: Sendable {
    var source: StatusSource
    var main: TurnBucket
    var error: TurnBucket

    /// Set from the source's first post that had to wait. It counts the posts that never got a turn.
    var stretch: Int?

    var whenWhole: TimeInterval { max(main.fullAt, error.fullAt) }
  }

  /// The two retention pools. An info or warning flood can never reach the error pool.
  private enum Pool: Hashable, Sendable {
    case errors
    case others

    init(_ level: StatusLevel) {
      self = level == .error ? .errors : .others
    }
  }

  public let policy: StatusPolicy

  public private(set) var current: StatusDisplay?

  /// Every retained record, oldest first.
  public private(set) var history: [StatusMessage] = []

  /// What retention has dropped, with the unseen counts the dropped records held.
  public private(set) var loss = RetentionLoss()

  private var unseenErrors: Set<UInt64> = []
  private var unseenWarnings: Set<UInt64> = []
  private var poolCounts: [Pool: Int] = [:]
  private var poolBytes: [Pool: Int] = [:]
  private var sourceIndex: [Pool: [StatusSourceKey: Int]] = [:]
  private var pending: [Pending] = []
  private var budgets: [StatusSourceKey: Budget] = [:]
  private var latest: TimeInterval = 0
  private var shownAt: TimeInterval = 0
  private var nextID: UInt64 = 1

  public init(policy: StatusPolicy = .standard) {
    self.policy = policy
  }

  public var pendingCount: Int { pending.count }

  /// The sources whose budget the queue is tracking. A source whose buckets are whole is not.
  var budgetedSourceCount: Int { budgets.count }

  /// The folded errors held whole across the waiting messages. Tests read it.
  var foldedStoredCount: Int { pending.reduce(0) { $0 + $1.folded.count } }

  /// The sources the retention index tracks, summed over both pools.
  var indexedSourceCount: Int { sourceIndex.values.reduce(0) { $0 + $1.count } }

  /// The bytes the retained history costs.
  var historyBytes: Int { poolBytes.values.reduce(0, +) }

  /// True while an error that has not been acknowledged is retained, or was lost to retention.
  public var hasUnseenError: Bool { !unseenErrors.isEmpty || loss.unseenErrors > 0 }

  /// True while a warning that has not been acknowledged is retained, or was lost to retention.
  public var hasUnseenWarning: Bool { !unseenWarnings.isEmpty || loss.unseenWarnings > 0 }

  public var unseenErrorCount: Int { unseenErrors.count + loss.unseenErrors }
  public var unseenWarningCount: Int { unseenWarnings.count + loss.unseenWarnings }

  /// The IDs of the retained records that have not been acknowledged.
  public var unseenIDs: Set<UInt64> { unseenErrors.union(unseenWarnings) }

  /// Posts a message. Its presentation coalesces into one already on the bar or waiting when the
  /// source, level, and text all match. The history gets the record either way, and a repeat never
  /// restarts the dwell of the one on the bar.
  ///
  /// The message then waits for a turn. A source keeps one waiting error, with its later errors
  /// folded in, and one waiting non-error, which only a post of the same level or higher replaces.
  /// A post over its source's budget waits for the budget to refill, and the first one of a limited
  /// stretch also posts a notice from the host. The host's own lines are never budgeted.
  @discardableResult
  public mutating func post(
    level: StatusLevel, source: StatusSource, text: String, at now: TimeInterval
  ) -> StatusMessage {
    advance(at: now)

    let source = source.boundingLabel(to: policy.maximumLabelBytes)
    let text = StatusText.bounded(text, maximumBytes: policy.maximumTextBytes)
    let presented = presentation(level: level, key: source.key, text: text)
    let message = admit(level: level, source: source, text: text, at: now, raisesSignal: true)

    guard presented == nil else {
      if presented == .waiting { turnedAway(source.key, count: 1) }

      return message
    }

    enqueue(message, at: now)
    boundPending(at: now)
    advance(at: now)
    return message
  }

  /// Admits a message to the history only. It takes no turn on the bar. It raises no unseen signal
  /// unless `raisesSignal` says so. An applet records quietly when its own pane already says the
  /// same thing, or when it cannot be seen. It raises the signal for a warning that restore
  /// recorded while the pane is on screen.
  @discardableResult
  public mutating func record(
    level: StatusLevel, source: StatusSource, text: String, raisesSignal: Bool = false,
    at now: TimeInterval
  ) -> StatusMessage {
    admit(
      level: level, source: source.boundingLabel(to: policy.maximumLabelBytes),
      text: StatusText.bounded(text, maximumBytes: policy.maximumTextBytes), at: now,
      raisesSignal: raisesSignal)
  }

  /// Applies whatever the passage of time allows. Returns true when the displayed message changed.
  @discardableResult
  public mutating func advance(at now: TimeInterval) -> Bool {
    latest = max(latest, now)
    settleBudgets(at: now)

    guard let shown = current else {
      return show(at: now)
    }

    let elapsed = now - shownAt

    if hasReady(at: now) {
      guard elapsed >= policy.minimumDwell else { return false }

      return show(at: now)
    }

    if shown.message.level != .error, elapsed >= policy.idleTimeout {
      current = nil
      return true
    }

    return false
  }

  /// Clears an error that is on the bar. Returns true when something was cleared.
  @discardableResult
  public mutating func dismissCurrent(at now: TimeInterval) -> Bool {
    guard let shown = current, shown.message.level == .error else { return false }

    current = nil
    advance(at: now)
    return true
  }

  /// Drops the queued messages that a closed pane posted, and those of the sources traced to it.
  /// They stay in the history. A message of that pane that is already on the bar stays until its
  /// normal turn ends, since the user may not have read it yet. The pane's sources end, so a
  /// limited stretch of one is recorded. Returns true when something left the queue or the history
  /// gained a row, since either changes what an observer shows.
  @discardableResult
  public mutating func removePending(fromPane id: UInt64, at now: TimeInterval) -> Bool {
    latest = max(latest, now)

    let before = pending.count

    for entry in pending where entry.message.source.owningPaneID == id {
      turnedAway(entry.key, count: 1 + entry.collapsed)
    }

    pending.removeAll { $0.message.source.owningPaneID == id }

    var recorded = false

    for (key, budget) in budgets where budget.source.owningPaneID == id {
      if endBudget(key, at: now) { recorded = true }
    }

    return pending.count != before || recorded
  }

  /// Ends a source that will post no more, such as a session whose shell was replaced or an applet
  /// that retired. Its held entries leave the queue and stay in the history, a limited stretch is
  /// recorded, and its budget is forgotten. A waiting line that is within budget stays for its
  /// turn. Returns true when something left the queue or the history gained a row.
  @discardableResult
  public mutating func endSource(_ key: StatusSourceKey, at now: TimeInterval) -> Bool {
    latest = max(latest, now)

    let before = pending.count

    for entry in pending where entry.key == key && !isReady(entry, at: now) {
      turnedAway(key, count: 1 + entry.collapsed)
    }

    let kept = pending.filter { $0.key != key || isReady($0, at: now) }
    pending = kept

    let recorded = endBudget(key, at: now)

    return pending.count != before || recorded
  }

  /// Acknowledges the records the user was shown. Returns true when an unseen record cleared.
  /// Records outside `ids` stay unseen, and so does the loss summary.
  @discardableResult
  public mutating func acknowledge(ids: some Sequence<UInt64>) -> Bool {
    var changed = false

    for id in ids {
      if unseenErrors.remove(id) != nil { changed = true }
      if unseenWarnings.remove(id) != nil { changed = true }
    }

    return changed
  }

  /// Acknowledges what retention dropped. Only the loss summary's own control calls it.
  @discardableResult
  public mutating func acknowledgeLoss() -> Bool {
    guard loss.unseenErrors > 0 || loss.unseenWarnings > 0 else { return false }

    loss.unseenErrors = 0
    loss.unseenWarnings = 0
    return true
  }

  /// The retained records of one pane, oldest first.
  public func history(forPane id: UInt64) -> [StatusMessage] {
    history.filter { $0.source.paneID == id }
  }

  /// The panes that have retained rows, in pane order. A pane's name is its newest row's.
  public func historyPanes() -> [HistoryPane] {
    var names: [UInt64: String] = [:]

    for message in history {
      if let id = message.source.paneID {
        names[id] = message.source.label
      }
    }

    return names.keys.sorted().map { HistoryPane(id: $0, name: names[$0] ?? "") }
  }

  /// The time at which `advance` next has something to do, or nil when nothing is scheduled. That
  /// is the end of the dwell when a message is ready, the idle timeout of the shown message, the
  /// next refill that lets a held post take its turn, and the end of a limited stretch.
  public func nextWake() -> TimeInterval? {
    var wakes: [TimeInterval] = []

    if let shown = current {
      let dwellEnd = shownAt + policy.minimumDwell

      if pending.contains(where: { isReady($0, at: latest) }) {
        wakes.append(dwellEnd)
      } else if shown.message.level != .error {
        wakes.append(shownAt + policy.idleTimeout)
      }

      for entry in pending {
        if let eligible = eligibleAt(entry) { wakes.append(max(eligible, dwellEnd)) }
      }
    } else {
      for entry in pending {
        if let eligible = eligibleAt(entry) { wakes.append(eligible) }
      }
    }

    for budget in budgets.values where budget.stretch != nil {
      wakes.append(budget.whenWhole)
    }

    return wakes.min()
  }

  /// Where a post's presentation already is. A repeat of the line on the bar showed. A repeat of a
  /// waiting line shares that line's turn, so the post itself never gets one.
  private enum Presented {
    case onBar
    case waiting
  }

  private func presentation(level: StatusLevel, key: StatusSourceKey, text: String) -> Presented? {
    func matches(_ message: StatusMessage) -> Bool {
      message.level == level && message.source.key == key && message.text == text
    }

    if let shown = current, matches(shown.message) { return .onBar }

    let waiting = pending.contains { matches($0.message) || $0.folded.contains(where: matches) }

    return waiting ? .waiting : nil
  }

  private mutating func admit(
    level: StatusLevel, source: StatusSource, text: String, at now: TimeInterval,
    raisesSignal: Bool
  ) -> StatusMessage {
    let message = StatusMessage(
      id: nextID, level: level, source: source, text: text, postedAt: now)
    nextID += 1

    history.append(message)

    let pool = Pool(level)
    poolCounts[pool, default: 0] += 1
    poolBytes[pool, default: 0] += message.storageBytes
    sourceIndex[pool, default: [:]][source.key, default: 0] += 1

    if raisesSignal { markUnseen(id: message.id, level: level) }

    trim()
    return message
  }

  private mutating func markUnseen(id: UInt64, level: StatusLevel) {
    let retained = history.contains { $0.id == id }

    switch level {
    case .error:
      if retained { unseenErrors.insert(id) } else { loss.unseenErrors += 1 }

    case .warning:
      if retained { unseenWarnings.insert(id) } else { loss.unseenWarnings += 1 }

    case .info:
      break
    }
  }

  /// Holds each pool to its count and byte limits. A full pool drops the oldest record of its most
  /// represented source, so a chatty source gives up its own rows first. Of equal sources, the one
  /// with the oldest row goes first. What was dropped moves into the loss summary, unseen counts
  /// included.
  private mutating func trim() {
    for pool in [Pool.errors, .others] {
      let (countLimit, byteLimit) =
        pool == .errors
        ? (policy.errorHistoryLimit, policy.errorHistoryBytes)
        : (policy.otherHistoryLimit, policy.otherHistoryBytes)

      while poolCounts[pool, default: 0] > countLimit || poolBytes[pool, default: 0] > byteLimit {
        guard evictOldest(from: pool) else { break }
      }
    }
  }

  private mutating func evictOldest(from pool: Pool) -> Bool {
    let counts = sourceIndex[pool] ?? [:]

    guard let most = counts.values.max(),
      let index = history.firstIndex(where: {
        Pool($0.level) == pool && counts[$0.source.key] == most
      })
    else { return false }

    let dropped = history.remove(at: index)

    poolCounts[pool, default: 0] -= 1
    poolBytes[pool, default: 0] -= dropped.storageBytes

    let key = dropped.source.key
    let left = (sourceIndex[pool]?[key] ?? 1) - 1
    sourceIndex[pool]?[key] = left > 0 ? left : nil

    if unseenErrors.remove(dropped.id) != nil { loss.unseenErrors += 1 }
    if unseenWarnings.remove(dropped.id) != nil { loss.unseenWarnings += 1 }

    if pool == .errors { loss.errors += 1 } else { loss.others += 1 }
    return true
  }

  // MARK: Turns

  private static let tolerance: TimeInterval = 1e-9

  private func bucket(_ key: StatusSourceKey, error: Bool) -> TurnBucket {
    guard let budget = budgets[key] else {
      return error
        ? TurnBucket(turns: policy.errorBudgetTurns, refill: policy.errorBudgetRefill)
        : TurnBucket(turns: policy.budgetTurns, refill: policy.budgetRefill)
    }

    return error ? budget.error : budget.main
  }

  /// True when the entry may take a turn now. The host's lines and the tally are never budgeted.
  private func isReady(_ entry: Pending, at now: TimeInterval) -> Bool {
    guard entry.key != .uniterm else { return true }

    return now >= bucket(entry.key, error: entry.isError).eligibleAt - Self.tolerance
  }

  /// When a held entry may take its turn, or nil when it is not budgeted.
  private func eligibleAt(_ entry: Pending) -> TimeInterval? {
    guard entry.key != .uniterm else { return nil }

    let eligible = bucket(entry.key, error: entry.isError).eligibleAt

    return eligible > latest + Self.tolerance ? eligible : nil
  }

  private func hasReady(at now: TimeInterval) -> Bool {
    pending.contains { isReady($0, at: now) }
  }

  /// Gives the next turn to the first waiting entry that is ready. A source's error goes before its
  /// non-error. The source's other entries then go to the back, so sources take turns.
  private mutating func show(at now: TimeInterval) -> Bool {
    guard var index = pending.firstIndex(where: { isReady($0, at: now) }) else { return false }

    let key = pending[index].key

    if key != .uniterm, !pending[index].isError,
      let error = pending.firstIndex(where: { $0.key == key && $0.isError && isReady($0, at: now) })
    {
      index = error
    }

    let next = pending.remove(at: index)

    pending = pending.filter { $0.key != key } + pending.filter { $0.key == key }

    if key != .uniterm { spend(next, at: now) }

    current = StatusDisplay(message: next.message, collapsedErrors: next.collapsed)
    shownAt = now
    return true
  }

  private mutating func spend(_ entry: Pending, at now: TimeInterval) {
    let source = entry.message.source

    var budget =
      budgets[entry.key]
      ?? Budget(
        source: source, main: bucket(entry.key, error: false),
        error: bucket(entry.key, error: true))

    if entry.isError {
      budget.error.spend(at: now)
    } else {
      budget.main.spend(at: now)
    }

    budgets[entry.key] = budget
  }

  /// Puts a new message among the waiting ones.
  private mutating func enqueue(_ message: StatusMessage, at now: TimeInterval) {
    let key = message.source.key
    let isError = message.level == .error

    guard key != .uniterm else {
      pending.append(Pending(message: message))
      return
    }

    if !bucket(key, error: isError).canSpend(at: now) {
      beginStretch(of: message.source, at: now)
    }

    guard let index = pending.firstIndex(where: { $0.key == key && $0.isError == isError }) else {
      pending.append(Pending(message: message))
      return
    }

    if isError {
      pending[index].folded.append(pending[index].message)
      pending[index].message = message
      Self.trimFolded(&pending[index], policy: policy)
    } else if message.level >= pending[index].message.level {
      pending[index].message = message
      turnedAway(key, count: 1)
    } else {
      turnedAway(key, count: 1)
    }
  }

  // MARK: Limited stretches

  /// Starts a limited stretch for a source that has none, and posts the notice. The notice comes
  /// from the host, so a script cannot fake it, and it is never budgeted.
  private mutating func beginStretch(of source: StatusSource, at now: TimeInterval) {
    let key = source.key

    var budget =
      budgets[key]
      ?? Budget(
        source: source, main: bucket(key, error: false), error: bucket(key, error: true))

    guard budget.stretch == nil else { return }

    budget.stretch = 0
    budgets[key] = budget

    let text =
      "\(source.historyLabel) is posting faster than the bar can show. Its newest post shows as "
      + "its turns come back, and the history keeps every post."

    let notice = admit(
      level: .info, source: .uniterm,
      text: StatusText.bounded(text, maximumBytes: policy.maximumTextBytes), at: now,
      raisesSignal: false)

    pending.append(Pending(message: notice))
  }

  /// Counts posts of a source that ended without a turn, while it is limited.
  private mutating func turnedAway(_ key: StatusSourceKey, count: Int) {
    guard let held = budgets[key]?.stretch else { return }

    budgets[key]?.stretch = held + count
  }

  /// Ends the stretch of every source whose buckets are whole again, and forgets the budget of a
  /// source with nothing to remember.
  private mutating func settleBudgets(at now: TimeInterval) {
    for (key, budget) in budgets where now >= budget.whenWhole - Self.tolerance {
      endBudget(key, at: now)
    }
  }

  /// Returns true when it recorded the stretch's row.
  @discardableResult
  private mutating func endBudget(_ key: StatusSourceKey, at now: TimeInterval) -> Bool {
    guard let budget = budgets.removeValue(forKey: key) else { return false }

    guard let held = budget.stretch, held > 0 else { return false }

    let noun = held == 1 ? "post was" : "posts were"

    _ = admit(
      level: .info, source: budget.source,
      text: "\(held) \(noun) held back and never got a turn on the bar. The history keeps them.",
      at: now, raisesSignal: false)

    return true
  }

  // MARK: Waiting bounds

  /// Holds the waiting messages to their count and byte bounds. A non-error line of another source
  /// leaves first, then an error of another source, which joins the tally, then a line of the
  /// host's own, and last an error of the host's own. Nothing that leaves is lost from the history.
  /// An error is never dropped, only counted.
  private mutating func boundPending(at now: TimeInterval) {
    while pending.count > policy.pendingLimit
      || pending.reduce(0, { $0 + $1.message.storageBytes }) > policy.pendingBytes
    {
      if let index = pending.firstIndex(where: { $0.key != .uniterm && !$0.isError }) {
        let entry = pending.remove(at: index)
        turnedAway(entry.key, count: 1)
      } else if let index = pending.firstIndex(where: { $0.key != .uniterm && $0.isError }) {
        tally(pending.remove(at: index), at: now)
      } else if let index = pending.firstIndex(where: { !$0.isError }) {
        pending.remove(at: index)
      } else if let index = pending.firstIndex(where: { $0.isError && !$0.isTally }) {
        tally(pending.remove(at: index), at: now)
      } else {
        return
      }
    }
  }

  /// Counts an error that left the waiting area. Its history record and unseen mark stay.
  private mutating func tally(_ entry: Pending, at now: TimeInterval) {
    let count = 1 + entry.collapsed

    turnedAway(entry.key, count: count)

    if let index = pending.firstIndex(where: \.isTally) {
      pending[index].tallied += count
      pending[index].message = Self.tallyMessage(
        pending[index].message, count: pending[index].tallied, policy: policy)
      return
    }

    let first = StatusMessage(
      id: nextID, level: .error, source: .uniterm, text: "", postedAt: now)
    nextID += 1

    var line = Pending(message: Self.tallyMessage(first, count: count, policy: policy))
    line.isTally = true
    line.tallied = count
    pending.append(line)
  }

  private static func tallyMessage(
    _ message: StatusMessage, count: Int, policy: StatusPolicy
  ) -> StatusMessage {
    let noun = count == 1 ? "error" : "errors"

    return StatusMessage(
      id: message.id, level: .error, source: .uniterm,
      text: "\(count) more \(noun) from other sources wait in the history.",
      postedAt: message.postedAt)
  }

  private static func trimFolded(_ entry: inout Pending, policy: StatusPolicy) {
    var bytes = entry.folded.reduce(0) { $0 + $1.storageBytes }

    while entry.folded.count > policy.foldedLimit || bytes > policy.foldedBytes {
      guard !entry.folded.isEmpty else { return }

      bytes -= entry.folded.removeFirst().storageBytes
      entry.foldedLost += 1
    }
  }
}

/// A bucket of bar turns for one source and one kind of post. It refills one turn every `refill`
/// seconds, up to `turns`. It keeps one number, the time at which it would be full, so a refill is
/// exact and a whole bucket has nothing to remember.
public struct TurnBucket: Sendable, Equatable {
  public let turns: Int
  public let refill: TimeInterval

  /// When the bucket is full again. A time in the past means it is already full.
  public var fullAt: TimeInterval = -.infinity

  public init(turns: Int, refill: TimeInterval) {
    self.turns = turns
    self.refill = refill
  }

  /// The first time a turn is available.
  public var eligibleAt: TimeInterval { fullAt - Double(turns - 1) * refill }

  public func canSpend(at now: TimeInterval) -> Bool { now >= eligibleAt - 1e-9 }

  /// True once every turn has come back. A full bucket holds nothing to remember.
  public func isFull(at now: TimeInterval) -> Bool { now >= fullAt - 1e-9 }

  public mutating func spend(at now: TimeInterval) {
    fullAt = max(fullAt, now) + refill
  }

  /// Takes back the last spend. A bucket that comes out full stays full.
  public mutating func refund() {
    fullAt -= refill
  }
}
