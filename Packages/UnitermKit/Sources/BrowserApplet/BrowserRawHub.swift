import AppletKit
import BrowserInspector
import Foundation

/// The bounds on raw events. Every number is the proposal's, and none has a setting. A test with a
/// small bound reaches it without a flood.
struct RawEventLimits: Sendable, Equatable {
  /// The most events and bytes one ring keeps. The ring drops its oldest first.
  var events = 1024
  var bytes = 1024 * 1024

  /// The largest single event. A larger one is dropped and counted, and never stored alone.
  var eventBytes = 16 * 1024

  /// What every ring of one run keeps together.
  var runBytes = 8 * 1024 * 1024

  /// The most bytes of records one reply carries, by their encoded size. It sits under a script
  /// reply's 63 KiB payload, which leaves room for the reply's own fields.
  var replyBytes = 48 * 1024

  /// The most subscriptions, and the most waiting reads of one tab.
  var subscriptions = InspectorRawAdmission.maxSubscriptions
}

/// One tab's raw events for one bridge session. Entries carry a cursor that never repeats in the
/// ring, so a reader that fell behind the oldest entry can tell how much it missed.
struct RawEventRing {
  struct Entry {
    var cursor: UInt64
    var value: JSONValue
    var bytes: Int
  }

  private(set) var entries: [Entry] = []
  private(set) var newest: UInt64 = 0
  private(set) var retained = 0

  /// What the ring dropped since its session began, by reason, and the sum. A reader compares the
  /// sum with the one it saw last.
  private(set) var dropped: [String: Int] = [:]
  private(set) var dropTotal = 0

  let limits: RawEventLimits

  init(limits: RawEventLimits = RawEventLimits()) {
    self.limits = limits
  }

  /// Stores an event. An event past its own limit, or past the run's, is dropped and counted. The
  /// ring then drops its oldest entries until it fits. Returns the bytes freed by evictions.
  @discardableResult
  mutating func append(_ value: JSONValue, runBytes: Int) -> Int {
    guard let data = try? JSONEncoder().encode(value) else {
      noteDrop("invalid")

      return 0
    }

    let size = data.count

    guard size <= limits.eventBytes else {
      noteDrop("oversized")

      return 0
    }

    guard runBytes + size <= limits.runBytes else {
      noteDrop("run-limit")

      return 0
    }

    newest += 1
    entries.append(Entry(cursor: newest, value: value, bytes: size))
    retained += size

    var freed = 0

    while entries.count > limits.events || retained > limits.bytes {
      let oldest = entries.removeFirst()

      retained -= oldest.bytes
      freed += oldest.bytes

      noteDrop("evicted")
    }

    return freed
  }

  /// Counts events the lane or the frontend dropped, by reason.
  mutating func noteDrop(_ reason: String, count: Int = 1) {
    dropped[reason, default: 0] += count
    dropTotal += count
  }

  func hasNews(after cursor: UInt64, droppedSeen: Int) -> Bool {
    newest > cursor || dropTotal > droppedSeen
  }

  /// The entries after `cursor` that fit in `budget` bytes, in order, and the cursor to pass next.
  /// An entry that does not fit stays behind the cursor. The first one always fits, since no entry
  /// is larger than `eventBytes`. A reader that fell behind the oldest entry continues from it.
  func read(after cursor: UInt64, budget: Int) -> (events: [JSONValue], cursor: UInt64) {
    var taken: [JSONValue] = []
    var used = 0
    var last = cursor

    for entry in entries where entry.cursor > cursor {
      guard used + entry.bytes + 1 <= budget || taken.isEmpty else { break }

      taken.append(entry.value)
      used += entry.bytes + 1
      last = entry.cursor
    }

    return (taken, last)
  }
}

/// The raw events of the tabs controllers opened, and the next-raw-events calls waiting on them.
///
/// A ring belongs to one tab and one bridge session. It is separate from the typed buffer, so raw
/// traffic never evicts navigation or console history. A waiting call fails when its tab leaves
/// the controller, when the bridge session ends, when the grant lapses, and when the pane closes.
/// Each completes exactly once.
@MainActor
final class BrowserRawHub {
  private struct Log {
    var ring: RawEventRing
    var owner: AppletCaller
    var generation: Int
  }

  private struct Waiter {
    let serial: Int
    let tab: AppletTabID
    let cursor: UInt64
    let droppedSeen: Int
    let generation: Int
    let reply: PendingReply
    let cancelTimer: @MainActor () -> Void
  }

  let limits: RawEventLimits
  private let scheduler: BrowserWaitScheduler
  private var logs: [AppletTabID: Log] = [:]
  private var waiters: [Waiter] = []
  private var nextSerial = 0
  private var nextGeneration = 0

  /// Why each tab's last session ended, so a script that reads after the end is told.
  private var lastEnd: [AppletTabID: String] = [:]

  /// The change of control that ended each tab's last session, when one did.
  private var lastChange: [AppletTabID: UInt64] = [:]

  /// The numbers of the change of control that is ending sessions right now. It is set for the
  /// duration of that end only, so a session that ends for another reason carries no number.
  private var changing: [AppletTabID: UInt64] = [:]

  func noteChangeOfControl(_ numbers: [AppletTabID: UInt64]) { changing = numbers }

  func endChangeOfControl() { changing = [:] }

  /// The words for an ended session, which name the change of control that ended it when one did.
  private func endedText(_ reason: String, change: UInt64?) -> String {
    guard let change else { return "bridge-ended: the raw session ended (\(reason))" }

    return "bridge-ended: the raw session ended (\(reason)) with the change of control \(change)"
  }

  func lastEnded(_ tab: AppletTabID) -> String? { lastEnd[tab] }

  /// The change of control that ended the tab's last session, when one did.
  func lastChangeOfControl(_ tab: AppletTabID) -> UInt64? { lastChange[tab] }

  init(limits: RawEventLimits, scheduler: @escaping BrowserWaitScheduler) {
    self.limits = limits
    self.scheduler = scheduler
  }

  var waitCount: Int { waiters.count }

  func hasRing(for tab: AppletTabID) -> Bool { logs[tab] != nil }

  func generation(of tab: AppletTabID) -> Int? { logs[tab]?.generation }

  /// What a run's rings hold now.
  func bytes(ownedBy caller: AppletCaller) -> Int {
    logs.values.filter { $0.owner == caller }.reduce(0) { $0 + $1.ring.retained }
  }

  /// Starts a ring for a new bridge session of `tab`. An earlier ring of the tab ends first. The
  /// number it returns names the session, and a read of an earlier one is refused.
  @discardableResult
  func begin(tab: AppletTabID, owner: AppletCaller) -> Int {
    end(tab: tab, reason: "restarted")

    nextGeneration += 1
    lastEnd[tab] = nil
    lastChange[tab] = nil
    logs[tab] = Log(ring: RawEventRing(limits: limits), owner: owner, generation: nextGeneration)

    return nextGeneration
  }

  /// Discards the tab's ring and fails the call waiting on it.
  func end(tab: AppletTabID, reason: String) {
    guard logs[tab] != nil || waiters.contains(where: { $0.tab == tab }) else { return }

    logs[tab] = nil
    lastEnd[tab] = reason
    lastChange[tab] = changing[tab]

    fail(
      waitersOn: tab,
      AppletCommandError(.notFound, endedText(reason, change: changing[tab])))
  }

  /// Follows the applet's owner table. A tab that lost its owner or changed it loses its ring.
  func reconcile(owners: [AppletTabID: AppletCaller]) {
    for (tab, log) in logs where owners[tab] != log.owner { end(tab: tab, reason: "left-owner") }
  }

  // MARK: Writing

  func record(_ value: JSONValue, on tab: AppletTabID) {
    guard var log = logs[tab] else { return }

    let others = bytes(ownedBy: log.owner) - log.ring.retained

    log.ring.append(value, runBytes: others)
    logs[tab] = log

    wake(tab)
  }

  func noteDrop(_ reason: String, count: Int, on tab: AppletTabID) {
    guard var log = logs[tab] else { return }

    log.ring.noteDrop(reason, count: count)
    logs[tab] = log

    wake(tab)
  }

  // MARK: Reading

  /// Answers a next-raw-events call. With no cursor, it answers at once with the ring's newest
  /// position and nothing else, so a reader starts from now. With a cursor, it answers at once when
  /// an event or a drop waits, and otherwise holds for `timeout` milliseconds. One call waits per
  /// tab.
  func read(
    tab: AppletTabID, cursor: UInt64?, generation: Int?, timeout: Int
  ) throws(AppletCommandError) -> AppletCommandReply {
    guard let log = logs[tab] else {
      if let why = lastEnd[tab] {
        throw AppletCommandError(.notFound, endedText(why, change: lastChange[tab]))
      }

      throw AppletCommandError(
        .notFound,
        "not-watching: start the raw feature with watch-raw, and wait for its ready record")
    }

    if let generation, generation != log.generation {
      throw AppletCommandError(
        .notFound, "bridge-ended: that cursor belongs to an earlier raw session")
    }

    guard let cursor else {
      return .immediate(Self.reply(log, events: [], cursor: log.ring.newest))
    }

    guard cursor <= log.ring.newest else {
      throw AppletCommandError(
        .badArgument, "the cursor is past the newest raw event, which is \(log.ring.newest)")
    }

    if log.ring.newest > cursor || timeout == 0 {
      return .immediate(answer(log, cursor: cursor))
    }

    guard !waiters.contains(where: { $0.tab == tab }) else {
      throw AppletCommandError(.busy, "busy: another next-raw-events call waits on this tab")
    }

    let reply = PendingReply()

    nextSerial += 1

    let serial = nextSerial
    let cancelTimer = scheduler(Double(timeout) / 1000) { [weak self] in self?.expire(serial) }

    waiters.append(
      Waiter(
        serial: serial, tab: tab, cursor: cursor, droppedSeen: log.ring.dropTotal,
        generation: log.generation, reply: reply,
        cancelTimer: cancelTimer))

    reply.onCancel = { [weak self] in self?.drop(serial) }

    return .pending(reply)
  }

  private func answer(_ log: Log, cursor: UInt64) -> JSONValue {
    let read = log.ring.read(after: cursor, budget: limits.replyBytes)

    return Self.reply(log, events: read.events, cursor: read.cursor)
  }

  private static func reply(_ log: Log, events: [JSONValue], cursor: UInt64) -> JSONValue {
    .object([
      "events": .array(events), "cursor": .number(Double(cursor)),
      "generation": .number(Double(log.generation)),
      "dropped": .object(log.ring.dropped.mapValues { .number(Double($0)) }),
    ])
  }

  // MARK: Waiting

  private func wake(_ tab: AppletTabID) {
    guard let log = logs[tab] else { return }

    for waiter in waiters
    where waiter.tab == tab
      && log.ring.hasNews(after: waiter.cursor, droppedSeen: waiter.droppedSeen)
    {
      settle(waiter, log: log)
    }
  }

  private func expire(_ serial: Int) {
    guard let waiter = waiters.first(where: { $0.serial == serial }) else { return }

    guard let log = logs[waiter.tab] else {
      let text =
        lastChange[waiter.tab].map { endedText(lastEnd[waiter.tab] ?? "run-ended", change: $0) }
        ?? "bridge-ended: the raw session ended"

      finishFailing(waiter, AppletCommandError(.notFound, text))

      return
    }

    settle(waiter, log: log)
  }

  /// A waiting call rechecks its grant and its session when it completes, so what it kept for the
  /// caller cannot outlive either.
  private func settle(_ waiter: Waiter, log: Log) {
    if let now = waiter.reply.currentPermissions?(), !now.contains(.browserInspectorRaw) {
      finishFailing(
        waiter,
        AppletCommandError(
          .permissionMissing, "the caller no longer holds browser inspector raw"))

      return
    }

    guard log.generation == waiter.generation else {
      finishFailing(
        waiter, AppletCommandError(.notFound, "bridge-ended: the raw session was replaced"))

      return
    }

    waiters.removeAll { $0.serial == waiter.serial }
    waiter.cancelTimer()
    waiter.reply.complete(answer(log, cursor: waiter.cursor))
  }

  private func finishFailing(_ waiter: Waiter, _ error: AppletCommandError) {
    waiters.removeAll { $0.serial == waiter.serial }
    waiter.cancelTimer()
    waiter.reply.fail(error)
  }

  private func drop(_ serial: Int) {
    waiters.first { $0.serial == serial }?.cancelTimer()
    waiters.removeAll { $0.serial == serial }
  }

  private func fail(waitersOn tab: AppletTabID, _ error: AppletCommandError) {
    for waiter in waiters where waiter.tab == tab { finishFailing(waiter, error) }
  }

  /// The pane closed. Every call fails, and every ring goes.
  func close() {
    let all = waiters

    waiters = []
    logs = [:]

    let closed = AppletCommandError(.notFound, "the pane closed")

    for waiter in all {
      waiter.cancelTimer()
      waiter.reply.fail(closed)
    }
  }
}
