import Darwin
import Foundation
import HelperHost
import LookupWire

/// Stands for one lookup, to withdraw it.
public final class LookupTicket: @unchecked Sendable {
  private let lock = NSLock()
  private var withdrawn = false
  private weak var pool: LookupPool?
  fileprivate let number: UInt64
  private let deliver: @Sendable (LookupEvent) -> Void

  fileprivate init(
    number: UInt64, pool: LookupPool, deliver: @escaping @Sendable (LookupEvent) -> Void
  ) {
    self.number = number
    self.pool = pool
    self.deliver = deliver
  }

  /// Nobody wants the lookup, or the watch, any more, and no further event is delivered. One that
  /// is being delivered as this is called may still arrive. Safe to call more than once, and after
  /// the last event.
  public func withdraw() {
    lock.lock()

    let first = !withdrawn
    withdrawn = true

    lock.unlock()

    if first { pool?.withdraw(number) }
  }

  /// Moves a lookup that waits, and every call it makes from now on.
  public func setPriority(_ priority: LookupPriority) {
    pool?.setPriority(number, to: priority)
  }

  fileprivate func report(_ event: LookupEvent) {
    lock.lock()
    let gone = withdrawn
    lock.unlock()

    if !gone { deliver(event) }
  }
}

/// The lookup helpers, one for each drive, and every lookup that waits for one.
///
/// A lookup stuck in the kernel holds only its drive's helper. Once nobody waits on the drive and a
/// withdrawn lookup has not returned for the stated wait, the helper is stuck, and it is ended. A
/// helper that somebody waits on is never ended by a time limit, and an idle one stays.
///
/// Every method returns at once and may be called from any thread. Events arrive in order on a queue
/// of the pool's own, never on the caller's, so a caller may wait for one on the main thread. A
/// `deliver` closure must not block, since every lookup shares that queue.
public final class LookupPool: @unchecked Sendable {
  private let starter: any LookupHelperStarting
  private let mounts: @Sendable () -> [MountedVolume]?
  private let schedule: LookupSchedule
  private let limits: LookupPoolLimits
  private let delivery = DispatchQueue(label: "uniterm.lookup.pool.delivery")

  // Everything below is guarded by the lock. Nothing under it spawns, sends, or calls a caller.
  private let lock = NSLock()
  private var requests: [UInt64: Request] = [:]
  private var drives: [LookupDriveKey: Drive] = [:]
  private var numbers: UInt64 = 0
  private var isQuitting = false

  /// Every helper that has started and not exited.
  private var processes: [ObjectIdentifier: Helper] = [:]

  public init(
    starter: any LookupHelperStarting = LookupHelperStarter(),
    mounts: @escaping @Sendable () -> [MountedVolume]? = { MountTable.read() },
    limits: LookupPoolLimits = LookupPoolLimits(),
    schedule: @escaping LookupSchedule = LookupPool.systemSchedule
  ) {
    self.starter = starter
    self.mounts = mounts
    self.limits = limits
    self.schedule = schedule
  }

  public static let systemSchedule: LookupSchedule = { delay, body in
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
    let (seconds, attoseconds) = delay.components

    timer.schedule(deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18)
    timer.setEventHandler {
      body()
      timer.cancel()
    }
    timer.activate()

    let cancellation = TimerCancellation(timer: timer)

    return { cancellation.timer.cancel() }
  }

  private struct TimerCancellation: @unchecked Sendable {
    let timer: any DispatchSourceTimer
  }

  /// The volume that holds a path, read from the mount table alone.
  public func volume(of path: LookupPath) -> MountedVolume? {
    guard let volumes = mounts() else { return nil }

    return LookupRouting.volume(of: path, in: volumes)
  }

  /// Starts a lookup.
  @discardableResult
  public func start(
    _ lookup: Lookup, for asker: LookupAsker, priority: LookupPriority = .normal,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> LookupTicket {
    lock.lock()
    defer { lock.unlock() }

    numbers += 1

    let ticket = LookupTicket(number: numbers, pool: self, deliver: deliver)
    let request = Request(lookup: lookup, asker: asker, handle: ticket)

    request.priority = priority

    requests[ticket.number] = request

    if isQuitting {
      finish(request, .unchecked(.quitting))
    } else {
      begin(request)
    }

    return ticket
  }

  /// One answer, for a lookup that has one. A cancelled task withdraws it. A listing's entries and
  /// a watch's changes need `start`.
  public func answer(_ lookup: Lookup, for asker: LookupAsker) async -> LookupAnswer {
    let waiting = LookupWaiting()

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiting.set(continuation)

        let ticket = start(lookup, for: asker) { event in
          if case .finished(let answer) = event { waiting.resume(answer) }
        }

        waiting.set { ticket.withdraw() }
      }
    } onCancel: {
      waiting.cancel()
    }
  }

  /// Ends every helper and answers nothing more, for a quit. It waits for no exit, since a helper
  /// stuck on a dead drive may not exit until the drive answers.
  public func endAll() {
    lock.lock()
    defer { lock.unlock() }

    isQuitting = true

    for request in Array(requests.values) {
      finish(request, .unchecked(.quitting))
    }

    for drive in drives.values {
      cancelTimers(drive)
      drive.queue = Queue()
      drive.line = []
      drive.current = nil
      drive.out = [:]
      drive.watches = [:]

      if let helper = drive.helper {
        helper.isRetired = true
        helper.link?.kill()
        drive.helper = nil
      }
    }
  }

  /// The processes of the helpers that have not exited.
  public var helperProcessIDs: [pid_t] {
    lock.lock()
    defer { lock.unlock() }

    return processes.values.compactMap { $0.link?.processID }.sorted()
  }

  /// Returns once every send and every event queued so far is done.
  func settle() {
    lock.lock()

    let helpers = Array(processes.values) + drives.values.compactMap(\.helper)

    lock.unlock()

    for helper in helpers { helper.sends.sync {} }

    delivery.sync {}
  }

  // MARK: Requests

  private func report(_ request: Request, _ event: LookupEvent) {
    let ticket = request.handle

    delivery.async { ticket.report(event) }
  }

  private func finish(_ request: Request, _ answer: LookupAnswer) {
    guard !request.isDone else { return }

    request.isDone = true
    request.call = nil
    requests[request.handle.number] = nil
    report(request, .finished(answer))
  }

  private func path(of lookup: Lookup) -> LookupPath? {
    switch lookup {
    case .info(let path, _), .list(let path, _), .watch(let path, _), .makeBookmark(let path),
      .open(let path):
      return path

    case .resolveBookmark(_, let hint):
      return hint
    }
  }

  private func followsLast(_ lookup: Lookup) -> Bool {
    if case .info(_, let follows) = lookup { return follows }

    return true
  }

  private func begin(_ request: Request) {
    let asked = path(of: request.lookup)

    guard let asked else {
      place(request, .answer, at: nil)
      return
    }

    let names = MountPaths.components(asked.bytes)

    // A `..` after a link means the link's target's parent, so the names before it are followed
    // first. A bookmark's calls can look past a link at the end, so its path is followed first too.
    var walksFirst = names.contains(Data("..".utf8))

    // A bookmark is resolved on the drive its hint leads to, so the hint's links are followed too.
    switch request.lookup {
    case .makeBookmark, .resolveBookmark: walksFirst = true
    default: break
    }

    if walksFirst {
      request.walk = Walk(remaining: names)
      advance(request)
    } else {
      place(request, .answer, at: asked)
    }
  }

  /// Takes the walk to its next call.
  private func advance(_ request: Request) {
    guard var walk = request.walk else { return }

    while walk.remaining.first == Data("..".utf8) {
      walk.remaining.removeFirst()

      if !walk.resolved.isEmpty { walk.resolved.removeLast() }
    }

    request.walk = walk

    // The last name of a lookup that reports a link needs no look of its own.
    let isDone =
      walk.remaining.isEmpty || walk.remaining.count == 1 && !followsLast(request.lookup)
    let names = walk.resolved + (isDone ? walk.remaining : [walk.remaining[0]])

    guard let next = LookupRouting.path(names) else {
      walkFailed(request, .no(.posix(ENAMETOOLONG)))
      return
    }

    place(request, isDone ? .answer : .step, at: next)
  }

  /// What a step of a walk found.
  private func stepped(_ request: Request, _ info: LookupInfo) {
    guard var walk = request.walk, !walk.remaining.isEmpty else { return }

    let name = walk.remaining.removeFirst()

    if info.kind == .link, let target = info.linkTarget {
      request.links += 1

      guard request.links <= limits.links else {
        walkFailed(request, .no(.posix(ELOOP)))
        return
      }

      if target.first == UInt8(ascii: "/") { walk.resolved = [] }

      walk.remaining = MountPaths.components(target) + walk.remaining
    } else {
      guard walk.remaining.isEmpty || info.kind == .folder else {
        walkFailed(request, .no(.posix(ENOTDIR)))
        return
      }

      walk.resolved.append(name)

      // The look at the last name is itself the answer of a lookup that asks what is there.
      if walk.remaining.isEmpty, case .info = request.lookup,
        let at = LookupRouting.path(walk.resolved)
      {
        finish(request, .yes(.info(info, at: at)))
        return
      }
    }

    request.walk = walk
    advance(request)
  }

  /// A walk that a file system's refusal stops is the lookup's answer. A bookmark's hint only says
  /// where to ask, so the bookmark is then resolved on the drive the walk had reached.
  private func walkFailed(_ request: Request, _ answer: LookupAnswer) {
    if case .resolveBookmark = request.lookup, case .no = answer, let walk = request.walk {
      request.walk = nil
      place(request, .answer, at: LookupRouting.path(walk.resolved))
    } else {
      finish(request, answer)
    }
  }

  /// Puts a call in its drive's queue.
  private func place(_ request: Request, _ purpose: Call.Purpose, at path: LookupPath?) {
    guard let volumes = mounts(),
      let key = LookupRouting.drive(of: path ?? LookupPath("/")!, in: volumes)
    else {
      finish(request, .unchecked(.mountTableUnreadable))
      return
    }

    retireUnmounted(volumes)

    let drive = drives[key] ?? Drive(key: key)
    drives[key] = drive

    if request.asker == .noPane, drive.ended != nil, drive.isEndedDelayed {
      finish(request, .unchecked(.driveNotAnswering))
      return
    }

    numbers += 1

    let call = Call(number: numbers, request: request, purpose: purpose, path: path, drive: drive)

    request.call = call
    drive.queue.append(call)
    pump(drive)
    reconsider(drive)
  }

  /// A helper of a drive that is no longer mounted can never be asked again, so an idle one goes.
  private func retireUnmounted(_ volumes: [MountedVolume]) {
    let mounted = Set(volumes.map { LookupDriveKey(volume: $0) })

    for drive in drives.values
    where !mounted.contains(drive.key) && !drive.isStartupDisk && !drive.isAwaited
      && drive.out.isEmpty && drive.watches.isEmpty
    {
      retire(drive)

      if drive.ended == nil { drives[drive.key] = nil }
    }
  }

  fileprivate func withdraw(_ number: UInt64) {
    lock.lock()
    defer { lock.unlock() }

    guard let request = requests.removeValue(forKey: number) else { return }

    request.isDone = true

    guard let call = request.call else { return }

    request.call = nil
    call.isWithdrawn = true

    let drive = call.drive

    if drive.watches.removeValue(forKey: call.number) != nil {
      send(.stop(request: call.number), to: drive)
    } else if drive.out[call.number] != nil {
      send(.withdraw(request: call.number), to: drive)

      // It keeps its place until it returns, and the line goes on without it.
      if drive.current === call { stepDone(drive) }
    } else {
      drive.queue.remove(call)
      drive.line.removeAll { $0 === call }
    }

    pump(drive)
    reconsider(drive)
  }

  fileprivate func setPriority(_ number: UInt64, to priority: LookupPriority) {
    lock.lock()
    defer { lock.unlock() }

    guard let request = requests[number], request.priority != priority else { return }

    request.priority = priority

    guard let call = request.call else { return }

    call.drive.queue.reorder(call)
    pump(call.drive)
  }

  private func proceed(_ request: UInt64, send sends: Int) {
    lock.lock()
    defer { lock.unlock() }

    guard let call = requests[request]?.call, call.sends == sends,
      call.drive.out[call.number] === call
    else { return }

    send(.proceed(request: call.number), to: call.drive)
  }

  // MARK: Sending

  private func send(_ message: LookupAppMessage, to drive: Drive) {
    guard let helper = drive.helper else { return }

    helper.sends.async { [self] in
      lock.lock()
      let link = helper.link
      lock.unlock()

      // A send fails only once the connection is over, and the reader then says so. The kill
      // makes sure that it does.
      do {
        try link?.send(message)
      } catch {
        link?.kill()
      }
    }
  }

  /// Whether a call may go now: a helper runs so many at once, and some places are kept.
  private func hasPlace(_ call: Call, on drive: Drive) -> Bool {
    guard drive.out.count < limits.callsPerDrive else { return false }

    if call.isTerminalCheck { return true }

    if call.isBackground,
      drive.out.values.filter(\.isBackground).count >= limits.backgroundCalls
    {
      return false
    }

    return drive.out.values.filter { !$0.isTerminalCheck }.count
      < limits.callsPerDrive - limits.keptForTerminals
  }

  private func pump(_ drive: Drive) {
    guard !isQuitting else { return }

    guard let helper = drive.helper else {
      guard drive.ended == nil, !drive.queue.isEmpty || !drive.line.isEmpty else { return }

      if isMounted(drive.key) {
        startHelper(drive)
      } else {
        reroute(drive)
      }

      return
    }

    guard helper.isGreeted else { return }

    if drive.current == nil, let next = drive.line.first, hasPlace(next, on: drive) {
      drive.line.removeFirst()
      drive.current = next
      dispatch(next, on: drive)

      drive.stepTimer += 1

      let timer = drive.stepTimer

      drive.cancelStepTimer = schedule(resendStep(for: next)) { [weak self, key = drive.key] in
        self?.stepElapsed(key, timer: timer)
      }
    }

    // While calls are sent again, only a terminal's check joins them, since places are kept for it.
    let othersJoin = drive.current == nil && drive.line.isEmpty

    while let next = drive.queue.take(
      terminalsOnly: !othersJoin, hasPlace: { hasPlace($0, on: drive) })
    {
      dispatch(next, on: drive)
    }
  }

  private func resendStep(for call: Call) -> Duration {
    let doublings = min(max(call.crashes - 1, 0), 16)

    return min(limits.resendStep * (1 << doublings), limits.longestResendStep)
  }

  private func isMounted(_ key: LookupDriveKey) -> Bool {
    guard key != .startupDisk, let volumes = mounts() else { return true }

    return volumes.contains { LookupDriveKey(volume: $0) == key }
  }

  /// What waited for a drive that is gone is routed again, so a share that was mounted again is
  /// asked through a helper of its own.
  private func reroute(_ drive: Drive) {
    let waiting = drive.line + drive.queue.all

    drive.line = []
    drive.queue = Queue()

    for call in waiting {
      call.request.call = nil
      place(call.request, call.purpose, at: call.path)
    }
  }

  private func dispatch(_ call: Call, on drive: Drive) {
    call.sends += 1
    call.sawFolder = false
    drive.out[call.number] = call
    send(call.message, to: drive)
  }

  private func stepElapsed(_ key: LookupDriveKey, timer: Int) {
    lock.lock()
    defer { lock.unlock() }

    guard let drive = drives[key], drive.stepTimer == timer, drive.current != nil else { return }

    stepDone(drive)
    pump(drive)
  }

  /// The line may send its next call.
  private func stepDone(_ drive: Drive) {
    drive.current = nil
    drive.cancelStepTimer?()
    drive.cancelStepTimer = nil
    drive.stepTimer += 1
  }

  // MARK: Helpers

  private func startHelper(_ drive: Drive) {
    let helper = Helper()

    drive.helper = helper

    helper.sends.async { [self, key = drive.key] in
      do {
        let link = try starter.start { [weak self] event in
          self?.received(event, from: helper, drive: key)
        }

        lock.lock()
        defer { lock.unlock() }

        helper.link = link

        if helper.isRetired { link.kill() }
      } catch {
        lock.lock()
        defer { lock.unlock() }

        processes[ObjectIdentifier(helper)] = nil
        abandon(helper, drive: key, .cannotStart, hasProcess: false)
      }
    }

    processes[ObjectIdentifier(helper)] = helper
  }

  /// Every lookup that waited on a helper that never served gets an answer. Only a new one tries
  /// again.
  private func abandon(
    _ helper: Helper, drive key: LookupDriveKey, _ reason: LookupUnchecked, hasProcess: Bool
  ) {
    guard let drive = drives[key] else { return }

    if !hasProcess, drive.ended === helper {
      drive.ended = nil
      drive.isEndedDelayed = false
      pump(drive)
    }

    guard drive.helper === helper else { return }

    let waiting = (drive.line + drive.queue.all).map(\.request)

    drive.line = []
    drive.queue = Queue()
    stepDone(drive)
    retire(drive)

    // A start that failed left no process behind.
    if !hasProcess { drive.ended = nil }

    for request in waiting { finish(request, .unchecked(reason)) }
  }

  /// Ends the drive's helper, which then counts as ended until it exits.
  private func retire(_ drive: Drive) {
    drive.cancelStuckTimer?()
    drive.cancelStuckTimer = nil
    drive.stuckTimer += 1

    guard let helper = drive.helper else { return }

    helper.isRetired = true
    helper.link?.kill()
    drive.helper = nil

    if !drive.isStartupDisk {
      drive.ended = helper
      drive.isEndedDelayed = false
    }
  }

  private func loseWatches(of drive: Drive, _ loss: LookupWatchLoss) {
    let lost = drive.watches.values.sorted { $0.number < $1.number }

    drive.watches = [:]

    for call in lost {
      let request = call.request

      request.isDone = true
      request.call = nil
      requests[request.handle.number] = nil
      report(request, .watchLost(loss))
    }
  }

  /// The helper ended by itself, or sent what the pool refuses.
  private func crashed(_ drive: Drive) {
    guard let helper = drive.helper else { return }

    guard helper.isGreeted else {
      abandon(helper, drive: drive.key, .cannotStart, hasProcess: true)
      return
    }

    let sent = drive.out.values.sorted { $0.number < $1.number }
    let alone = sent.count == 1
    let current = drive.current
    var suspects: [Call] = []

    for call in sent where !call.isWithdrawn {
      call.crashes += 1

      // With others out, which call ended the helper cannot be told. So only a crash with one
      // call out fails it, short of the limit that ends a round with no end.
      if alone && call.crashes >= 2 || call.crashes >= limits.crashesBeside {
        finish(call.request, .unchecked(.crashedAgain))

        // The call that ends a helper alone is found, so the crashes before it say nothing more
        // about those that wait to be sent again.
        if alone {
          for waiting in drive.line { waiting.crashes = min(waiting.crashes, 1) }
        }
      } else {
        suspects.append(call)

        if call.request.sentEntries {
          call.request.sentEntries = false
          report(call.request, .restarted)
        }
      }
    }

    // The one that was sent last goes first, and alone, whoever asked it. It is how one that
    // crashes its helper gets to do so alone, once its step is long enough. A terminal's check
    // goes ahead of the others, and those that had stuck go last among their kind.
    let first = suspects.filter { $0 === current }
    let rest = drive.line + suspects.filter { $0 !== current }

    drive.line = first + rest.filter(\.isTerminalCheck) + rest.filter { !$0.isTerminalCheck }

    drive.out = [:]
    stepDone(drive)
    loseWatches(of: drive, .crashed)
    retire(drive)
    pump(drive)
  }

  private func reconsider(_ drive: Drive) {
    // A helper that has not said hello counts too, since it may be stuck in its own start.
    let isStuckCandidate =
      drive.helper.map { helper in
        !drive.isAwaited && (!drive.out.isEmpty || !helper.isGreeted)
      } ?? false

    guard isStuckCandidate else {
      drive.cancelStuckTimer?()
      drive.cancelStuckTimer = nil
      drive.stuckTimer += 1
      return
    }

    guard drive.cancelStuckTimer == nil else { return }

    drive.stuckTimer += 1

    let timer = drive.stuckTimer

    drive.cancelStuckTimer = schedule(limits.stuckAfter) { [weak self, key = drive.key] in
      self?.stuck(key, timer: timer)
    }
  }

  private func stuck(_ key: LookupDriveKey, timer: Int) {
    lock.lock()
    defer { lock.unlock() }

    guard let drive = drives[key], drive.stuckTimer == timer, !drive.isAwaited else { return }

    drive.out = [:]
    stepDone(drive)
    loseWatches(of: drive, .ended)
    retire(drive)
    pump(drive)
  }

  private func cancelTimers(_ drive: Drive) {
    drive.cancelStuckTimer?()
    drive.cancelStuckTimer = nil
    drive.stuckTimer += 1
    stepDone(drive)
  }

  // MARK: Receiving

  private func received(
    _ event: HelperRead<LookupIncoming>, from helper: Helper, drive key: LookupDriveKey
  ) {
    lock.lock()
    defer { lock.unlock() }

    if case .exited = event { processes[ObjectIdentifier(helper)] = nil }

    guard let drive = drives[key] else { return }

    let isCurrent = drive.helper === helper

    switch event {
    case .message(let incoming):
      if isCurrent {
        handle(incoming, on: drive, from: helper)
        reconsider(drive)
      }

    case .violation, .closed:
      if isCurrent {
        crashed(drive)
        reconsider(drive)
      }

    case .exitDelayed:
      guard drive.ended === helper else { return }

      drive.isEndedDelayed = true

      let refused = (drive.line + drive.queue.all).filter { $0.request.asker == .noPane }

      drive.line.removeAll { $0.request.asker == .noPane }
      for call in refused { drive.queue.remove(call) }

      for call in refused { finish(call.request, .unchecked(.driveNotAnswering)) }

    case .exited:
      if drive.ended === helper {
        drive.ended = nil
        drive.isEndedDelayed = false
        pump(drive)
        reconsider(drive)
      }
    }
  }

  private func handle(_ incoming: LookupIncoming, on drive: Drive, from helper: Helper) {
    guard helper.isGreeted else {
      greet(incoming.message, on: drive, from: helper)
      return
    }

    let number: UInt64

    switch incoming.message {
    case .hello:
      crashed(drive)
      return

    case .refused:
      mismatched(helper, drive: drive)
      return

    // A change can cross the `stop` that ended its watch.
    case .changed(let request):
      if let watch = drive.watches[request] { report(watch.request, .changed) }

      return

    case .info(let request, _), .folder(let request, _), .entries(let request, _),
      .listed(let request),
      .watching(let request), .bookmark(let request, _), .resolved(let request, _, _),
      .opened(let request), .failed(let request, _), .withdrawn(let request):
      number = request
    }

    guard let call = drive.out[number], fits(incoming.message, call) else {
      crashed(drive)
      return
    }

    if case .folder(_, let realPath) = incoming.message {
      call.sawFolder = true

      if !call.isWithdrawn {
        let hold = LookupHold {
          [weak self, number = call.request.handle.number, sends = call.sends]
          in
          self?.proceed(number, send: sends)
        }

        report(call.request, .opened(realPath: realPath, hold))
      }

      return
    }

    if case .entries(_, let entries) = incoming.message {
      if !call.isWithdrawn {
        call.request.sentEntries = true
        report(call.request, .entries(entries))
      }

      return
    }

    drive.out[number] = nil

    if drive.current === call { stepDone(drive) }

    if !call.isWithdrawn {
      complete(call, incoming)
    } else if case .watching = incoming.message {
      send(.stop(request: number), to: drive)
    }

    pump(drive)
  }

  /// Whether a reply is one its call can have.
  private func fits(_ message: LookupHelperMessage, _ call: Call) -> Bool {
    switch message {
    case .failed: return true
    case .withdrawn: return call.isWithdrawn
    default: break
    }

    if call.purpose == .step {
      if case .info = message { return true }

      return false
    }

    // The folder of a listing is named once, before any of its entries.
    switch message {
    case .folder:
      if case .list = call.request.lookup { return !call.sawFolder }

      return false

    case .entries, .listed:
      guard call.sawFolder else { return false }

    default:
      break
    }

    switch (call.request.lookup, message) {
    case (.info, .info), (.list, .entries), (.list, .listed), (.watch, .watching),
      (.makeBookmark, .bookmark), (.resolveBookmark, .resolved), (.open, .opened):
      return true

    default:
      return false
    }
  }

  private func complete(_ call: Call, _ incoming: LookupIncoming) {
    let request = call.request

    if case .watching = incoming.message {
      call.drive.watches[call.number] = call
      report(request, .watching)
      return
    }

    request.call = nil

    switch incoming.message {
    case .info(_, let info):
      if call.purpose == .step {
        stepped(request, info)
      } else if info.kind == .link, followsLast(request.lookup), let at = call.path {
        // No name before the link is one, so the walk starts with what was found at it.
        var names = MountPaths.components(at.bytes)

        guard let last = names.popLast() else { return }

        request.walk = Walk(resolved: names, remaining: [last])
        stepped(request, info)
      } else if let at = call.path {
        finish(request, .yes(.info(info, at: at)))
      }

    case .listed:
      if let at = call.path { finish(request, .yes(.listed(at: at))) }

    case .bookmark(_, let data):
      finish(request, .yes(.bookmark(data)))

    case .resolved(_, let path, let isStale):
      finish(request, .yes(.resolved(path, isStale: isStale)))

    case .opened:
      if let file = incoming.file, let at = call.path {
        finish(request, .yes(.opened(file, at: at)))
      }

    case .failed(_, let failure) where call.purpose == .step:
      walkFailed(request, LookupAnswer(failure: failure))

    case .failed(_, let failure):
      // A path is sent as it is first. A link on it, or at its end, is what fails with a loop,
      // and then the path is followed a name at a time.
      if failure == .posix(ELOOP), call.purpose == .answer, let at = call.path,
        request.links < limits.links
      {
        if case .resolveBookmark = request.lookup {
          finish(request, LookupAnswer(failure: failure))
          return
        }

        // A link that appears after its walk is counted, so a path that keeps changing ends.
        if request.walk != nil { request.links += 1 }

        request.walk = Walk(remaining: MountPaths.components(at.bytes))
        advance(request)
      } else {
        finish(request, LookupAnswer(failure: failure))
      }

    case .hello, .refused, .folder, .entries, .watching, .changed, .withdrawn:
      break
    }
  }

  private func greet(_ message: LookupHelperMessage, on drive: Drive, from helper: Helper) {
    switch message {
    case .hello(let version) where version == LookupProtocol.version:
      send(.hello(version: LookupProtocol.version), to: drive)
      helper.isGreeted = true
      pump(drive)

    case .hello, .refused:
      mismatched(helper, drive: drive)

    default:
      crashed(drive)
    }
  }

  private func mismatched(_ helper: Helper, drive: Drive) {
    // A refusal can follow a greeting, so what was sent is answered with what was waiting.
    let sent = drive.out.values.filter { !$0.isWithdrawn }.sorted { $0.number < $1.number }

    drive.out = [:]
    loseWatches(of: drive, .ended)
    abandon(helper, drive: drive.key, .versionMismatch, hasProcess: true)

    for call in sent { finish(call.request, .unchecked(.versionMismatch)) }
  }
}

/// One caller that waits for one answer, resumed once.
public final class LookupWaiting: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<LookupAnswer, Never>?
  private var withdraw: (@Sendable () -> Void)?
  private var isCancelled = false

  public init() {}

  public func set(_ continuation: CheckedContinuation<LookupAnswer, Never>) {
    lock.lock()

    let cancelled = isCancelled

    if !cancelled { self.continuation = continuation }

    lock.unlock()

    if cancelled { continuation.resume(returning: .unchecked(.withdrawn)) }
  }

  /// What withdraws the lookup, which runs at once when the caller was already cancelled.
  public func set(_ withdraw: @escaping @Sendable () -> Void) {
    lock.lock()

    let cancelled = isCancelled

    if !cancelled { self.withdraw = withdraw }

    lock.unlock()

    if cancelled { withdraw() }
  }

  public func resume(_ answer: LookupAnswer) {
    lock.lock()

    let waiting = continuation
    continuation = nil

    lock.unlock()

    waiting?.resume(returning: answer)
  }

  public func cancel() {
    lock.lock()

    isCancelled = true

    let running = withdraw

    lock.unlock()

    running?()
    resume(.unchecked(.withdrawn))
  }
}
