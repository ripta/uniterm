import AppletKit
import Foundation

/// Runs `action` after `seconds` and returns a closure that cancels it. A test hands the pane a
/// scheduler it fires by hand, so no test sleeps for a timeout.
public typealias BrowserWaitScheduler =
  @MainActor (
    _ seconds: Double, _ action: @escaping @MainActor () -> Void
  ) -> @MainActor () -> Void

extension BrowserServices {
  public static let realWaitScheduler: BrowserWaitScheduler = { seconds, action in
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))

      guard !Task.isCancelled else { return }

      action()
    }

    return { task.cancel() }
  }
}

/// The page events of the tabs controllers opened, and the next-events calls waiting on them.
///
/// A buffer exists only while a controller owns its tab, and only for the kinds that controller's
/// powers cover. The applet tells the hub who owns each tab. The hub learns a caller's powers from
/// the commands it sends, so a caller's first events are kept only from its first command on. Only
/// a power that stands for the whole run counts. A power the user allowed once for one command
/// never starts a standing record of the tab. A reply filters by the powers of the command that
/// asks.
///
/// A waiting call fails when its tab leaves the controller, when the pane closes, and when the
/// dispatcher cancels it. Each completes exactly once.
@MainActor
final class BrowserEventHub {
  private struct Waiter {
    let serial: Int
    let tab: AppletTabID
    let cursor: UInt64
    let kinds: Set<BrowserEventKind>
    let reply: PendingReply
    let cancelTimer: @MainActor () -> Void
  }

  let limits: BrowserEventLimits
  private let scheduler: BrowserWaitScheduler

  private var logs: [AppletTabID: BrowserEventLog] = [:]
  private var owners: [AppletTabID: AppletCaller] = [:]
  private var held: [AppletCaller: Set<AppletCommandPermission>] = [:]
  private var waiters: [Waiter] = []
  private var nextSerial = 0

  init(limits: BrowserEventLimits, scheduler: @escaping BrowserWaitScheduler) {
    self.limits = limits
    self.scheduler = scheduler
  }

  var waitCount: Int { waiters.count }

  func hasLog(for tab: AppletTabID) -> Bool { logs[tab] != nil }

  /// The powers the tab's owner is known to hold for its whole run. A tab no controller owns has
  /// none.
  func powers(ownerOf tab: AppletTabID) -> Set<AppletCommandPermission> {
    guard let owner = owners[tab] else { return [] }

    return held[owner] ?? []
  }

  func log(for tab: AppletTabID) -> BrowserEventLog? { logs[tab] }

  /// The run's bytes across every tab it owns.
  func bytes(ownedBy caller: AppletCaller) -> Int {
    owners.filter { $0.value == caller }.reduce(0) { $0 + (logs[$1.key]?.bytes ?? 0) }
  }

  /// Follows the applet's owner table. A tab that lost its owner or changed it loses its buffer, and
  /// the calls waiting on it fail.
  func reconcile(owners now: [AppletTabID: AppletCaller]) {
    let left = logs.keys.filter { now[$0] != owners[$0] }

    for tab in left {
      logs[tab] = nil
      fail(
        waitersOn: tab,
        AppletCommandError(.notOwned, "the tab left this controller, so its events ended"))
    }

    for tab in now.keys where logs[tab] == nil { logs[tab] = BrowserEventLog() }

    owners = now

    let owning = Set(now.values)

    held = held.filter { owning.contains($0.key) }
  }

  /// Notes the powers a caller holds for its whole run, as it sends a command.
  func note(_ caller: AppletCaller?, standing: Set<AppletCommandPermission>) {
    guard let caller, !standing.isEmpty else { return }

    held[caller, default: []].formUnion(standing)
  }

  /// Buffers an event for a tab, when a controller owns it and its powers cover the kind.
  func record(_ kind: BrowserEventKind, _ fields: [String: JSONValue], on tab: AppletTabID) {
    guard var log = logs[tab], let owner = owners[tab],
      BrowserEventKind.visible(to: held[owner] ?? []).contains(kind)
    else { return }

    let others = bytes(ownedBy: owner) - log.bytes

    log.append(kind, fields, limits: limits, runBytes: others)
    logs[tab] = log

    wake(tab)
  }

  // MARK: Reading

  /// Answers a next-events call. With no cursor, it answers at once with the buffer's newest
  /// position and no events, so a reader starts from now. With a cursor, it answers at once when an
  /// event or a drop is waiting, and otherwise holds for `timeout` milliseconds.
  func read(
    tab: AppletTabID, cursor: UInt64?, timeout: Int, kinds: Set<BrowserEventKind>
  ) throws(AppletCommandError) -> AppletCommandReply {
    guard let log = logs[tab] else {
      throw AppletCommandError(.notFound, "the tab has no event buffer")
    }

    guard let cursor else {
      return .immediate(Self.reply(events: [], cursor: log.newest, dropped: 0, kinds: kinds))
    }

    guard cursor <= log.newest else {
      throw AppletCommandError(
        .badArgument, "the cursor is past the newest event, which is \(log.newest)")
    }

    if log.hasNews(after: cursor, kinds: kinds) || timeout == 0 {
      return .immediate(answer(log, cursor: cursor, kinds: kinds))
    }

    let reply = PendingReply()

    nextSerial += 1

    let serial = nextSerial
    let cancelTimer = scheduler(Double(timeout) / 1000) { [weak self] in
      self?.expire(serial)
    }

    waiters.append(
      Waiter(
        serial: serial, tab: tab, cursor: cursor, kinds: kinds, reply: reply,
        cancelTimer: cancelTimer))

    reply.onCancel = { [weak self] in self?.drop(serial) }

    return .pending(reply)
  }

  private func answer(_ log: BrowserEventLog, cursor: UInt64, kinds: Set<BrowserEventKind>)
    -> JSONValue
  {
    let dropped = log.dropped(after: cursor, kinds: kinds)
    let read = log.read(after: cursor, kinds: kinds, limits: limits)

    return Self.reply(
      events: read.events.map(\.value), cursor: read.cursor, dropped: dropped, kinds: kinds)
  }

  nonisolated static func reply(
    events: [JSONValue], cursor: UInt64, dropped: Int, kinds: Set<BrowserEventKind>
  ) -> JSONValue {
    .object([
      "events": .array(events), "cursor": .number(Double(cursor)),
      "dropped": .number(Double(dropped)),
      "kinds": .array(kinds.map(\.rawValue).sorted().map { .string($0) }),
    ])
  }

  // MARK: Waiting

  private func wake(_ tab: AppletTabID) {
    guard let log = logs[tab] else { return }

    for waiter in waiters where waiter.tab == tab {
      let kinds = liveKinds(of: waiter)

      guard log.hasNews(after: waiter.cursor, kinds: kinds) else { continue }

      answerOrRefuse(waiter, log: log, kinds: kinds)
    }
  }

  private func expire(_ serial: Int) {
    guard let waiter = waiters.first(where: { $0.serial == serial }), let log = logs[waiter.tab]
    else { return }

    answerOrRefuse(waiter, log: log, kinds: liveKinds(of: waiter))
  }

  /// The kinds a waiting call may still read. The call asked under the permissions it held when it
  /// began, so what it reads now is that set cut to what its caller holds now. A retained event
  /// of a kind the caller lost never reaches it.
  private func liveKinds(of waiter: Waiter) -> Set<BrowserEventKind> {
    guard let now = waiter.reply.currentPermissions?() else { return waiter.kinds }

    return waiter.kinds.intersection(BrowserEventKind.visible(to: now))
  }

  private func answerOrRefuse(_ waiter: Waiter, log: BrowserEventLog, kinds: Set<BrowserEventKind>)
  {
    guard !kinds.isEmpty else {
      waiters.removeAll { $0.serial == waiter.serial }
      waiter.cancelTimer()
      waiter.reply.fail(
        AppletCommandError(.permissionMissing, "the caller no longer holds a permission for events")
      )

      return
    }

    finish(waiter, with: answer(log, cursor: waiter.cursor, kinds: kinds))
  }

  private func finish(_ waiter: Waiter, with value: JSONValue) {
    waiters.removeAll { $0.serial == waiter.serial }
    waiter.cancelTimer()
    waiter.reply.complete(value)
  }

  private func drop(_ serial: Int) {
    waiters.first { $0.serial == serial }?.cancelTimer()
    waiters.removeAll { $0.serial == serial }
  }

  private func fail(waitersOn tab: AppletTabID, _ error: AppletCommandError) {
    for waiter in waiters where waiter.tab == tab {
      waiters.removeAll { $0.serial == waiter.serial }
      waiter.cancelTimer()
      waiter.reply.fail(error)
    }
  }

  /// The pane closed. Every call fails, since nothing ran for it, and every buffer goes.
  func close() {
    let all = waiters

    waiters = []
    logs = [:]
    owners = [:]
    held = [:]

    let closed = AppletCommandError(.notFound, "the pane closed")

    for waiter in all {
      waiter.cancelTimer()
      waiter.reply.fail(closed)
    }
  }
}
