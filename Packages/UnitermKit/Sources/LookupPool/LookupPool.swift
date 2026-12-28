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

  /// The user asked for this by name, so it does not wait for a helper that is started again. The
  /// drive's crashes still count, so the next one waits longer. It holds for every call the lookup
  /// makes from now on.
  ///
  /// Only a user's own Try Again or Reload asks for this, here or with `skippingRestartWait`. A
  /// program's request and a retry uniterm makes on its own keep to the wait, or a drive that
  /// crashes its helpers gets a new one as often as they ask.
  public func skipRestartWait() {
    pool?.skipRestartWait(number)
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

/// One watch: of the folder a tab shows, or of one name in its folder. Every listing of a folder
/// names its watch, so the helper keeps one stream across them. A `watch` lookup names the watch of
/// a name. A running watch holds no helper alive.
///
/// Each name gets a handle of its own. The crashes counted against a watch are the handle's, so a
/// `watch` lookup that names another name through it keeps them.
public final class LookupWatchHandle: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false
  private weak var pool: LookupPool?
  let number: UInt64
  private let deliver: @Sendable (LookupWatchEvent) -> Void

  // Everything below is guarded by the pool's lock.

  /// The drive whose helper watches the folder now.
  fileprivate var upOn: LookupDriveKey?

  /// The helper crashes that no lookup explained while the watch was up, since the user last asked.
  fileprivate var crashes = 0

  /// Those of them since the watch last ran for the trial.
  fileprivate var recentCrashes = 0

  /// The last `watch` call sent for this watch. The helper holds what that one asked for.
  fileprivate var nameCall: UInt64 = 0

  /// Set when the listing that sets the watch up again takes a turn of its own, and whether it goes
  /// ahead of the others that wait for one.
  fileprivate var takesTurn = false
  fileprivate var goesFirst = false

  fileprivate var cancelTrial: (@Sendable () -> Void)?
  fileprivate var trial = 0

  fileprivate init(
    number: UInt64, pool: LookupPool, deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) {
    self.number = number
    self.pool = pool
    self.deliver = deliver
  }

  var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }

    return stopped
  }

  /// Ends the watch for good, and returns at once. A listing that still names it starts none, and
  /// a `watch` lookup that waits is answered as withdrawn. Safe to call more than once.
  public func stop() {
    lock.lock()

    let first = !stopped
    stopped = true

    lock.unlock()

    if first { pool?.stop(self) }
  }

  /// The user asked for what is watched, so the crashes so far no longer count against the watch.
  public func renew() {
    pool?.renew(self)
  }

  fileprivate func report(_ event: LookupWatchEvent) {
    if !isStopped { deliver(event) }
  }
}

/// The lookup helpers, one for each drive, and every lookup that waits for one.
///
/// A lookup stuck in the kernel holds only its drive's helper. Once nobody waits on the drive and a
/// withdrawn lookup has not returned for the stated wait, the helper is stuck, and it is ended. A
/// helper that somebody waits on is never ended by a time limit, and an idle one stays.
///
/// A drive whose helpers crash one after another is given a new one only after a wait, which grows
/// with each crash. No other drive waits.
///
/// Every method returns at once and may be called from any thread. Events arrive in order on a queue
/// of the pool's own, never on the caller's, so a caller may wait for one on the main thread. A
/// `deliver` closure must not block, since every lookup shares that queue.
public final class LookupPool: @unchecked Sendable {
  private let starter: any LookupHelperStarting
  private let mounts: @Sendable () -> [MountedVolume]?
  private let bookmarkVolume: @Sendable (Data) -> LookupPath?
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
    schedule: @escaping LookupSchedule = LookupPool.systemSchedule,
    bookmarkVolume: @escaping @Sendable (Data) -> LookupPath? = LookupPool.systemBookmarkVolume
  ) {
    self.starter = starter
    self.bookmarkVolume = bookmarkVolume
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

    return MountTable.volume(of: path, in: volumes)
  }

  /// The drive that a lookup of `path`, still out, has reached. Nil when none is out.
  public func drive(waitingOn path: LookupPath) -> LookupWaitDrive? {
    lock.lock()
    defer { lock.unlock() }

    let keys = Set(
      requests.values.filter { self.path(of: $0.lookup) == path }.compactMap(\.call?.drive.key))

    guard let key = keys.first else { return nil }

    // Lookups of one path that are on different drives say nothing sure of either.
    guard keys.count == 1, let name = mounts().flatMap({ key.shownName(in: $0) }) else {
      return .unnamed
    }

    return .named(name)
  }

  /// A watch that nothing runs yet. A listing or a `watch` lookup that names it starts it.
  /// `deliver` gets its events as a lookup's does.
  public func makeWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle {
    lock.lock()
    defer { lock.unlock() }

    numbers += 1

    return LookupWatchHandle(number: numbers, pool: self, deliver: deliver)
  }

  /// Starts a lookup.
  ///
  /// With `folder`, a listing reads only that folder, and an open reads only a name of it. Another
  /// folder at the path is `LookupFailure.otherFolder`.
  @discardableResult
  public func start(
    _ lookup: Lookup, for asker: LookupAsker, priority: LookupPriority = .normal,
    links: LookupLinks = .follow, skippingRestartWait: Bool = false, folder: LookupFolderID? = nil,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> LookupTicket {
    lock.lock()
    defer { lock.unlock() }

    numbers += 1

    let ticket = LookupTicket(number: numbers, pool: self, deliver: deliver)
    let request = Request(lookup: lookup, asker: asker, handle: ticket)

    request.priority = priority
    request.linkRule = links
    request.skipsRestartWait = skippingRestartWait
    request.folder = folder

    requests[ticket.number] = request

    if isQuitting {
      finish(request, .unchecked(.quitting))
    } else {
      begin(request)
    }

    return ticket
  }

  /// One answer, for a lookup that has one. A cancelled task withdraws it. A listing's entries
  /// need `start`.
  public func answer(
    _ lookup: Lookup, for asker: LookupAsker, priority: LookupPriority = .normal,
    links: LookupLinks = .follow, skippingRestartWait: Bool = false, folder: LookupFolderID? = nil
  ) async -> LookupAnswer {
    let waiting = LookupWaiting()

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiting.set(continuation)

        let ticket = start(
          lookup, for: asker, priority: priority, links: links,
          skippingRestartWait: skippingRestartWait, folder: folder
        ) { event in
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

      for watch in drive.watches.values { endTrial(watch) }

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

  /// Returns once every send and every event queued so far is done. Tests use it.
  public func settle() {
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

  /// `answer`, naming the drive of `key` where it says that the drive does not answer.
  private func naming(_ answer: LookupAnswer, on key: LookupDriveKey) -> LookupAnswer {
    guard case .unchecked(let reason) = answer, reason.saysNoAnswer,
      let name = mounts().flatMap({ key.shownName(in: $0) })
    else { return answer }

    return .unchecked(.onDrive("\u{201C}\(name)\u{201D}", reason))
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
      .open(let path), .openHeld(let path):
      return path

    case .resolveBookmark(_, let hint):
      return hint

    case .reach(let folder, _):
      return folder
    }
  }

  private func followsLast(_ lookup: Lookup) -> Bool {
    switch lookup {
    case .info(_, let follows): return follows

    // A bookmark of a link names the link, and the watch of a name is of the name itself.
    case .makeBookmark, .watch: return false

    default: return true
    }
  }

  private func begin(_ request: Request) {
    // A watch that was stopped starts nothing.
    if request.watchesName, request.watch?.isStopped == true {
      finish(request, .unchecked(.withdrawn))
      return
    }

    // The helper would refuse the message and end, and with it every other lookup it holds.
    if case .reach(let folder, let names) = request.lookup {
      let size = names.reduce(folder.bytes.count) { $0 + $1.count + 4 }

      if names.count > LookupProtocol.maxReachNames || size > LookupProtocol.maxReachBody - 16
        || names.contains(where: { $0.count > LookupProtocol.maxNameBytes })
      {
        finish(request, .unchecked(.failed(E2BIG)))
        return
      }
    }

    // The same holds for a bookmark, which comes from saved data.
    if case .resolveBookmark(let data, _) = request.lookup {
      if data.isEmpty || data.count > LookupProtocol.maxBookmarkBytes {
        finish(request, .unchecked(.failed(data.isEmpty ? EINVAL : E2BIG)))
        return
      }
    }

    let asked = path(of: request.lookup)

    if request.linkRule == .report, isUnfit(request.lookup, asked) {
      finish(request, .unchecked(.failed(EINVAL)))
      return
    }

    if case .resolveBookmark(let data, _) = request.lookup, let volume = mountPoint(of: data) {
      place(request, .answer, at: volume)
      return
    }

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

    if let volumes = mounts(), LookupRouting.awaitsAutomount(asked, in: volumes) {
      walksFirst = true
    }

    if walksFirst {
      request.walk = Walk(remaining: names)
      advance(request)
    } else {
      place(request, .answer, at: asked)
    }
  }

  /// The volume a bookmark names, when something is mounted there now. The drive of that volume is
  /// asked, so a bookmark that leads to a dead drive does not tie up the helper of its old path.
  private func mountPoint(of bookmark: Data) -> LookupPath? {
    guard let volume = bookmarkVolume(bookmark), let volumes = mounts(),
      volumes.contains(where: { $0.mountPoint == volume.bytes })
    else { return nil }

    return volume
  }

  /// The path of the volume a bookmark was made on, read from the bookmark itself, which asks no
  /// file system.
  public static let systemBookmarkVolume: @Sendable (Data) -> LookupPath? = { bookmark in
    let stored = URL.resourceValues(forKeys: [.volumeURLKey], fromBookmarkData: bookmark)

    return stored?.volume.flatMap { LookupPath($0.path) }
  }

  /// Whether a lookup that follows no link cannot be asked: a `..` is resolved against names that
  /// were not looked at yet, and a bookmark's calls follow by their nature.
  private func isUnfit(_ lookup: Lookup, _ path: LookupPath?) -> Bool {
    switch lookup {
    case .makeBookmark, .resolveBookmark: return true

    default:
      return path.map { MountPaths.components($0.bytes).contains(Data("..".utf8)) } ?? false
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

    // What is left after a link goes whole to the drive that holds it, so a deep target costs no
    // more than a shallow one.
    if !isDone, walk.remaining.count > 1, walk.triesWhole,
      let whole = wholePath(of: walk, for: request.lookup)
    {
      place(request, .whole, at: whole)
      return
    }

    let names = walk.resolved + (isDone ? walk.remaining : [walk.remaining[0]])

    guard let next = LookupRouting.path(names) else {
      walkFailed(request, .no(.posix(ENAMETOOLONG)))
      return
    }

    place(request, isDone ? .answer : .step, at: next)
  }

  /// All of a walk as one path, when one helper may be asked about it. A `..` that is left depends
  /// on what the names before it are. A mount inside another would take the inner drive's helper
  /// through the outer drive, and an automount would take its own helper into the share. A
  /// bookmark's calls can look past a link, so its hint is walked.
  private func wholePath(of walk: Walk, for lookup: Lookup) -> LookupPath? {
    switch lookup {
    case .makeBookmark, .resolveBookmark: return nil
    default: break
    }

    guard !walk.remaining.contains(Data("..".utf8)),
      let path = LookupRouting.path(walk.resolved + walk.remaining), let volumes = mounts(),
      !MountPaths.passesNestedMounts(path.bytes, volumes: volumes),
      !MountPaths.passesAutomount(path.bytes, volumes: volumes)
    else { return nil }

    return path
  }

  /// What a step of a walk found.
  private func stepped(_ request: Request, _ info: LookupInfo) {
    guard var walk = request.walk, !walk.remaining.isEmpty else { return }

    let name = walk.remaining.removeFirst()

    if info.kind == .link, let target = info.linkTarget {
      follow(request, walk, link: name, to: target)
      return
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

  /// Goes on from a link: `walk` holds what stands before it and what comes after. The caller of a
  /// lookup that follows none is told of it instead.
  private func follow(_ request: Request, _ walk: Walk, link name: Data, to target: Data) {
    var walk = walk

    if request.linkRule == .report {
      if let at = LookupRouting.path(walk.resolved + [name]) {
        finish(request, .yes(.link(at: at, target: target)))
      } else {
        finish(request, .no(.posix(ENAMETOOLONG)))
      }

      return
    }

    request.links += 1

    guard request.links <= limits.links else {
      walkFailed(request, .no(.posix(ELOOP)))
      return
    }

    // A member that is a link leads elsewhere, where the folder it was listed in says nothing. A
    // link above it leaves the expectation, since the folder it leads to still has to be that one.
    if walk.remaining.isEmpty {
      switch request.lookup {
      case .open, .openHeld: request.folder = nil
      default: break
      }
    }

    if target.first == UInt8(ascii: "/") { walk.resolved = [] }

    walk.remaining = MountPaths.components(target) + walk.remaining
    walk.triesWhole = true
    request.walk = walk
    advance(request)
  }

  /// A helper found a link on the path of a call, where it stands among the path's names. So the
  /// names before it are no links, and the walk goes on from there.
  private func found(_ link: LookupLink, on call: Call) {
    let request = call.request

    guard let path = call.path else { return }

    let names = MountPaths.components(path.bytes)
    var rest = Array(names[(link.name + 1)...])

    // A step sends one name of its walk, and what comes after it is still to be done.
    if call.purpose == .step, let walk = request.walk { rest += walk.remaining.dropFirst() }

    let walk = Walk(resolved: Array(names[..<link.name]), remaining: rest)

    // A link at the end that the lookup does not follow is what was asked about. It is here only
    // when the name changed under the call, so the path is asked again.
    if rest.isEmpty, !followsLast(request.lookup) {
      request.links += 1

      guard request.links <= limits.links else {
        walkFailed(request, .no(.posix(ELOOP)))
        return
      }

      request.walk = Walk(resolved: walk.resolved, remaining: [names[link.name]])
      advance(request)
      return
    }

    follow(request, walk, link: names[link.name], to: link.target)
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
      finish(request, naming(.unchecked(.driveNotAnswering), on: key))
      return
    }

    if request.skipsRestartWait { endRestartWait(drive) }

    // The main thread waits for a drag, and every wait for a helper is at least as long as a drag may.
    if request.priority == .drag, drive.restartWait != nil {
      finish(request, .unchecked(.restarting))
      return
    }

    // A drag does not wait for a place. A withdrawn check that holds one is stuck, or all but, and
    // waiting for it is what the drag cannot afford. Nothing is queued, so the wait after which the
    // drive's helper counts as stuck goes on.
    if request.priority == .drag,
      drive.out.values.filter({ $0.isDragCheck && $0.isWithdrawn }).count >= limits.backgroundCalls
    {
      finish(request, .unchecked(.placesTaken))
      return
    }

    numbers += 1

    let call = Call(number: numbers, request: request, purpose: purpose, path: path, drive: drive)

    request.call = call

    if let watch = call.watch, watch.takesTurn, !watch.isStopped {
      call.keepsTurn = true

      // The turns stay behind what is sent again after a crash.
      let firstTurn = drive.line.firstIndex(where: \.keepsTurn) ?? drive.line.endIndex
      drive.line.insert(call, at: watch.goesFirst ? firstTurn : drive.line.endIndex)
      watch.goesFirst = false
    } else {
      drive.queue.append(call)
    }

    pump(drive)
    reconsider(drive)
  }

  /// A helper of a drive that is no longer mounted can never be asked again, so an idle one goes.
  private func retireUnmounted(_ volumes: [MountedVolume]) {
    let mounted = Set(volumes.map { LookupDriveKey(volume: $0) })

    for drive in drives.values
    where !mounted.contains(drive.key) && !drive.isStartupDisk && drive.out.isEmpty {
      // What a wait for a new helper holds back has nothing to wait for now.
      if drive.helper == nil, drive.isAwaited { pump(drive) }

      guard !drive.isAwaited else { continue }

      loseWatches(of: drive, .ended)
      retire(drive)

      if drive.ended == nil {
        endRestartWait(drive)
        drives[drive.key] = nil
      }
    }
  }

  fileprivate func withdraw(_ number: UInt64) {
    lock.lock()
    defer { lock.unlock() }

    guard let request = requests.removeValue(forKey: number) else { return }

    request.isDone = true
    abandon(request)
  }

  /// Gives up the call of a request that nobody wants an answer to.
  private func abandon(_ request: Request) {
    guard let call = request.call else { return }

    request.call = nil
    call.isWithdrawn = true

    let drive = call.drive

    if drive.out[call.number] != nil {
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

  // MARK: Waiting for a new helper

  /// No wait after the first crash in a row. Each further one waits twice as long as the one before,
  /// up to the longest wait.
  private func wait(after crashes: Int) -> Duration {
    guard crashes >= 2 else { return .zero }

    return min(limits.restartWait * (1 << min(crashes - 2, 16)), limits.longestRestartWait)
  }

  private func startRestartWait(_ delay: Duration, on drive: Drive) {
    endRestartWait(drive)
    numbers += 1

    let number = numbers
    let cancel = schedule(delay) { [weak self, key = drive.key] in
      self?.restartWaitElapsed(key, number: number)
    }

    drive.restartWait = DriveTimer(number: number, cancel: cancel)
  }

  private func endRestartWait(_ drive: Drive) {
    drive.restartWait?.cancel()
    drive.restartWait = nil
  }

  private func restartWaitElapsed(_ key: LookupDriveKey, number: UInt64) {
    lock.lock()
    defer { lock.unlock() }

    guard let drive = drives[key], drive.restartWait?.number == number else { return }

    drive.restartWait = nil
    pump(drive)
    reconsider(drive)
  }

  private func startSteadyRun(_ drive: Drive) {
    endSteadyRun(drive)
    numbers += 1

    let number = numbers
    let cancel = schedule(limits.restartReset) { [weak self, key = drive.key] in
      self?.steadyRunElapsed(key, number: number)
    }

    drive.steadyRun = DriveTimer(number: number, cancel: cancel)
  }

  private func endSteadyRun(_ drive: Drive) {
    drive.steadyRun?.cancel()
    drive.steadyRun = nil
  }

  private func steadyRunElapsed(_ key: LookupDriveKey, number: UInt64) {
    lock.lock()
    defer { lock.unlock() }

    guard let drive = drives[key], drive.steadyRun?.number == number else { return }

    drive.steadyRun = nil
    drive.crashesInARow = 0
  }

  fileprivate func skipRestartWait(_ number: UInt64) {
    lock.lock()
    defer { lock.unlock() }

    guard let request = requests[number] else { return }

    request.skipsRestartWait = true

    guard let drive = request.call?.drive, drive.restartWait != nil else { return }

    endRestartWait(drive)
    pump(drive)
    reconsider(drive)
  }

  // MARK: Watches

  fileprivate func stop(_ watch: LookupWatchHandle) {
    lock.lock()
    defer { lock.unlock() }

    for request in Array(requests.values) where request.watchesName && request.watch === watch {
      abandon(request)
      finish(request, .unchecked(.withdrawn))
    }

    endTrial(watch)
    watch.upOn = nil

    for drive in drives.values { drop(watch, from: drive) }
  }

  fileprivate func renew(_ watch: LookupWatchHandle) {
    lock.lock()
    defer { lock.unlock() }

    watch.crashes = 0
    watch.recentCrashes = 0
    watch.takesTurn = false
    watch.goesFirst = false

    // The user waits for it now, so it goes with what else was asked for.
    for drive in drives.values {
      let waiting = drive.line.filter { $0.keepsTurn && $0.watch === watch }
      guard !waiting.isEmpty else { continue }

      drive.line.removeAll { call in waiting.contains { $0 === call } }

      for call in waiting {
        call.keepsTurn = false
        drive.queue.insert(call)
      }

      pump(drive)
    }
  }

  private func drop(_ watch: LookupWatchHandle, from drive: Drive) {
    if drive.watches.removeValue(forKey: watch.number) != nil {
      send(.stop(watch: watch.number), to: drive)
    }
  }

  private func report(_ watch: LookupWatchHandle, _ event: LookupWatchEvent) {
    delivery.async { watch.report(event) }
  }

  /// A listing's folder is open, or a name's watch is set up, on the drive whose helper did it, so
  /// it is watched there or nowhere.
  private func armed(_ watch: LookupWatchHandle, on drive: Drive, isWatched: Bool) {
    for other in drives.values where other !== drive { drop(watch, from: other) }

    watch.takesTurn = false

    guard isWatched else {
      endTrial(watch)
      watch.upOn = nil
      drop(watch, from: drive)
      return
    }

    guard watch.upOn != drive.key else { return }

    watch.upOn = drive.key
    endTrial(watch)

    guard watch.crashes > 0 else { return }

    if watch.recentCrashes > 0 {
      after(limits.watchTrial, watch) { pool, watch in pool.trialElapsed(watch) }
    } else {
      after(limits.watchQuiet, watch) { _, watch in watch.crashes = 0 }
    }
  }

  /// Runs `body` under the pool's lock after `delay`, unless the watch is lost or set up elsewhere
  /// before then.
  private func after(
    _ delay: Duration, _ watch: LookupWatchHandle,
    _ body: @escaping @Sendable (LookupPool, LookupWatchHandle) -> Void
  ) {
    let trial = watch.trial

    watch.cancelTrial = schedule(delay) { [weak self, weak watch] in
      guard let self, let watch else { return }

      lock.lock()
      defer { lock.unlock() }

      if watch.trial == trial { body(self, watch) }
    }
  }

  private func endTrial(_ watch: LookupWatchHandle) {
    watch.cancelTrial?()
    watch.cancelTrial = nil
    watch.trial += 1
  }

  /// The watch ran through its trial, and its quiet time goes on.
  private func trialElapsed(_ watch: LookupWatchHandle) {
    watch.recentCrashes = 0

    let rest = max(limits.watchQuiet - limits.watchTrial, .zero)

    after(rest, watch) { _, watch in watch.crashes = 0 }
  }

  /// A lookup that ended with no watch of its own up leaves none behind in the helper.
  ///
  /// The helper replaces the watch of a name with each `watch` call, so only the last one sent says
  /// what is left. One that failed, or that nobody wants any more, leaves nothing.
  ///
  /// An `unwatched` that came before the call's reply may be of the watch that the call replaced.
  /// The helper may then hold one that the pool no longer counts, so it is told to stop.
  private func dropUnarmed(_ call: Call, on drive: Drive, isWatching: Bool) {
    guard let watch = call.watch else { return }

    if call.request.watchesName {
      guard watch.nameCall == call.number else { return }

      let isLost = drive.watches[watch.number] !== watch

      guard !isWatching || call.isWithdrawn || isLost else { return }

      endTrial(watch)
      watch.upOn = nil

      // A stopped watch was told to stop already.
      if isLost, !watch.isStopped {
        send(.stop(watch: watch.number), to: drive)
        return
      }
    } else {
      guard watch.upOn != drive.key,
        !drive.out.values.contains(where: { $0.watch === watch })
      else { return }
    }

    drop(watch, from: drive)
  }

  /// The watches whose own lookup is not finished, which sets each up again.
  private func pendingWatches() -> Set<UInt64> {
    Set(requests.values.compactMap { $0.watch?.number })
  }

  /// What a helper's crash does to the watches that were up on it, of folders and of names alike. A
  /// watch whose lookup is not finished says nothing, since the lookup is sent again.
  ///
  /// A crash that no lookup explains counts against every watch that was up, and which of them ended
  /// the helper is not told. So from the second on, each is set up again in a turn of its own, the one
  /// whose turn it was first. A watch is given up when the helper ends with it alone on it and that
  /// is not its first crash since its last trial, or after the most crashes it may be counted for.
  private func loseWatchesToCrash(
    of drive: Drive, explained: Bool, lookupsOut: Bool, pending: Set<UInt64>,
    turn: LookupWatchHandle?
  ) {
    let isAlone = drive.watches.count == 1 && !lookupsOut
    let lost = drive.watches.values.sorted {
      ($0 === turn ? 0 : 1, $0.number) < ($1 === turn ? 0 : 1, $1.number)
    }

    drive.watches = [:]

    for watch in lost {
      endTrial(watch)
      watch.upOn = nil

      guard !pending.contains(watch.number) else { continue }

      if !explained {
        watch.crashes += 1
        watch.recentCrashes += 1
      }

      let isFound = !explained && isAlone && watch.recentCrashes >= 2

      guard !isFound, watch.crashes < limits.crashesBeside else {
        // The one that ends a helper alone is found, so the crashes before it say nothing more
        // about those that wait for their turns.
        if isFound {
          for waiting in drive.line.compactMap(\.watch) {
            waiting.crashes = min(waiting.crashes, 1)
            waiting.recentCrashes = min(waiting.recentCrashes, 1)
          }
        }

        report(watch, .lost(.crashedAgain))
        continue
      }

      watch.takesTurn = watch.recentCrashes >= 2
      watch.goesFirst = watch === turn
      report(watch, .lost(.crashed))
    }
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

    if call.isCapped, drive.out.values.filter(\.isCapped).count >= limits.backgroundCalls {
      return false
    }

    return drive.out.values.filter { !$0.isTerminalCheck }.count
      < limits.callsPerDrive - limits.keptForTerminals
  }

  private func pump(_ drive: Drive) {
    guard !isQuitting else { return }

    guard let helper = drive.helper else {
      guard drive.ended == nil, !drive.queue.isEmpty || !drive.line.isEmpty else { return }

      // A drive that is gone holds nothing back, so this comes before the wait.
      if !isMounted(drive.key) {
        reroute(drive)
      } else if drive.restartWait == nil {
        startHelper(drive)
      }

      return
    }

    guard helper.isGreeted else { return }

    if drive.current == nil, let next = drive.line.first, !holdsTurn(next, on: drive),
      hasPlace(next, on: drive), !isKeptOut(next, of: drive)
    {
      drive.line.removeFirst()
      drive.current = next
      dispatch(next, on: drive)

      drive.stepTimer += 1

      let timer = drive.stepTimer

      drive.cancelStepTimer = schedule(resendStep(for: next)) { [weak self, key = drive.key] in
        self?.stepElapsed(key, timer: timer)
      }
    }

    // While calls are sent again, only a terminal's check and a drag's join them. Places are kept
    // for the one, and the main thread waits half a second for the other.
    let othersJoin = drive.current == nil && drive.line.isEmpty

    while let next = drive.queue.take(
      othersJoin ? .all : .urgent, hasPlace: { hasPlace($0, on: drive) },
      where: { !isKeptOut($0, of: drive) })
    {
      dispatch(next, on: drive)
    }
  }

  /// Whether a call waits because it would set a watch up beside a lookup that is being sent again.
  private func isKeptOut(_ call: Call, of drive: Drive) -> Bool {
    call.startsWatch && drive.isKeptFromWatches
  }

  /// A lookup sent again after a crash may be the one that ended the helper, and only a helper with
  /// no watch can show that. So no watch is set up until it has answered, or for as long as the
  /// longest step when it is slower than that.
  private func keepWatchesOut(for call: Call, on drive: Drive) {
    call.watchHold += 1
    call.keepsWatchesOut = call.crashes > 0 && !call.isDragCheck

    guard call.keepsWatchesOut else { return }

    let hold = call.watchHold

    _ = schedule(limits.longestResendStep) {
      [weak self, key = drive.key, number = call.number] in
      self?.watchHoldElapsed(key, number: number, hold: hold)
    }
  }

  private func watchHoldElapsed(_ key: LookupDriveKey, number: UInt64, hold: Int) {
    lock.lock()
    defer { lock.unlock() }

    guard let drive = drives[key], let call = drive.out[number], call.watchHold == hold else {
      return
    }

    call.keepsWatchesOut = false
    pump(drive)
  }

  /// Lets what a user asked for go ahead of a watch's turn, and holds the turn until that is back,
  /// so a watch that ends the helper is still alone on it. The hold lasts one step at most, since a
  /// lookup may never return.
  private func holdsTurn(_ next: Call, on drive: Drive) -> Bool {
    guard next.keepsTurn, !drive.isHoldOver else { return false }

    // A watch with a crash against it is being set up again, which nobody asked for, and one more
    // watch in the helper would keep the turn's from being alone.
    while let asked = drive.queue.take(
      .asked, hasPlace: { hasPlace($0, on: drive) },
      where: { ($0.watch?.crashes ?? 0) == 0 && !isKeptOut($0, of: drive) })
    {
      dispatch(asked, on: drive)
      asked.wentAhead = true
    }

    guard drive.out.values.contains(where: { $0.wentAhead && !$0.isWithdrawn }) else {
      return false
    }

    if drive.cancelHoldTimer == nil {
      let timer = drive.holdTimer

      drive.cancelHoldTimer = schedule(limits.resendStep) { [weak self, key = drive.key] in
        self?.holdElapsed(key, timer: timer)
      }
    }

    return true
  }

  private func holdElapsed(_ key: LookupDriveKey, timer: Int) {
    lock.lock()
    defer { lock.unlock() }

    guard let drive = drives[key], drive.holdTimer == timer else { return }

    drive.isHoldOver = true
    pump(drive)
  }

  /// The next turn may be held again.
  private func endHold(_ drive: Drive) {
    drive.cancelHoldTimer?()
    drive.cancelHoldTimer = nil
    drive.holdTimer += 1
    drive.isHoldOver = false
  }

  private func resendStep(for call: Call) -> Duration {
    let watchCrashes = call.keepsTurn ? (call.watch?.recentCrashes ?? 0) - 1 : 0
    let doublings = min(max(max(call.crashes, watchCrashes) - 1, 0), 16)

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
    call.sawFolder = false
    call.wentAhead = false
    drive.out[call.number] = call

    if let watch = call.watch, call.request.watchesName {
      // The message names it, stopped since or not, so it is held until a `stop` can be sent.
      watch.nameCall = call.number
      drive.watches[watch.number] = watch

      for other in drives.values where other !== drive { drop(watch, from: other) }

      if watch.upOn != drive.key { watch.upOn = nil }
    } else if let watch = call.watch, !watch.isStopped {
      drive.watches[watch.number] = watch
    }

    keepWatchesOut(for: call, on: drive)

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
    endHold(drive)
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
    endSteadyRun(drive)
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

  /// Tells every watch of a helper that is gone. After a crash the watches were told before.
  private func loseWatches(of drive: Drive, _ loss: LookupWatchLoss) {
    let pending = pendingWatches()

    for watch in drive.watches.values.sorted(by: { $0.number < $1.number }) {
      endTrial(watch)
      watch.upOn = nil

      if !pending.contains(watch.number) { report(watch, .lost(loss)) }
    }

    drive.watches = [:]
  }

  /// The helper ended by itself, or sent what the pool refuses.
  private func crashed(_ drive: Drive) {
    guard let helper = drive.helper else { return }

    guard helper.isGreeted else {
      abandon(helper, drive: drive.key, .cannotStart, hasProcess: true)
      return
    }

    let sent = drive.out.values.sorted { $0.number < $1.number }

    // A watch can end a helper as a lookup can. So a crash is laid to a lookup only when it was the
    // one call out and no watch but its own was running or being set up.
    let alone =
      sent.count == 1 && drive.watches.values.allSatisfy { $0 === sent[0].watch }
    let current = drive.current

    drive.crashesInARow += 1

    let delay = wait(after: drive.crashesInARow)

    if delay > .zero { startRestartWait(delay, on: drive) }

    // A drag's check waits in no line, which could outlast the half second its drag has. It goes
    // back to the queue, which it joins the next helper from at once.
    var drags: [Call] = []
    var suspects: [Call] = []
    var explained = false

    // Read before any of them fails, since a listing that fails says so itself.
    let pending = pendingWatches()

    for call in sent where !call.isWithdrawn {
      call.crashes += 1

      // With another call out or a watch up, what ended the helper cannot be told. So only a crash
      // with the call alone fails it, short of the limit that ends a round with no end.
      if alone && call.crashes >= 2 || call.crashes >= limits.crashesBeside {
        finish(call.request, .unchecked(.crashedAgain))
        explained = true

        // The call that ends a helper alone is found, so the crashes before it say nothing more
        // about those that wait to be sent again.
        if alone {
          for waiting in drive.line { waiting.crashes = min(waiting.crashes, 1) }
        }
      } else if call.isDragCheck, delay > .zero {
        finish(call.request, .unchecked(.restarting))
      } else if call.isDragCheck {
        drags.append(call)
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
    // goes ahead of the others, those that had stuck go last among their kind, and the watches'
    // turns go after all of them.
    let first = suspects.filter { $0 === current }
    let rest = drive.line + suspects.filter { $0 !== current }

    let others = rest.filter { !$0.isTerminalCheck }

    drive.line =
      first + rest.filter(\.isTerminalCheck) + others.filter { !$0.keepsTurn }
      + others.filter(\.keepsTurn)

    for call in drags { drive.queue.insert(call) }

    // Those that waited for a place are refused too, since no drag waits out a wait.
    if delay > .zero {
      for call in drive.queue.all where call.isDragCheck {
        drive.queue.remove(call)
        finish(call.request, .unchecked(.restarting))
      }
    }

    drive.out = [:]
    stepDone(drive)
    loseWatchesToCrash(
      of: drive, explained: explained, lookupsOut: sent.contains { !$0.isWithdrawn },
      pending: pending, turn: current?.keepsTurn == true ? current?.watch : nil)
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
    endRestartWait(drive)
    endSteadyRun(drive)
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

      for call in refused {
        finish(call.request, naming(.unchecked(.driveNotAnswering), on: key))
      }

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
    case .changed(let number):
      if let watch = drive.watches[number] { report(watch, .changed) }

      return

    case .unwatched(let number):
      guard let watch = drive.watches.removeValue(forKey: number) else { return }

      endTrial(watch)
      watch.upOn = nil

      if !pendingWatches().contains(number) { report(watch, .lost(.unwatched)) }

      return

    case .info(let request, _), .reached(let request, _), .unreached(let request, _, _),
      .folder(let request, _, _),
      .entries(let request, _),
      .listed(let request),
      .watching(let request), .bookmark(let request, _), .resolved(let request, _, _, _),
      .opened(let request, _), .linked(let request, _), .failed(let request, _),
      .withdrawn(let request):
      number = request
    }

    guard let call = drive.out[number], fits(incoming, call) else {
      crashed(drive)
      return
    }

    if case .folder(_, let realPath, let isWatched) = incoming.message {
      call.sawFolder = true

      if let watch = call.watch, drive.watches[watch.number] === watch {
        armed(watch, on: drive, isWatched: isWatched)
      }

      if !call.isWithdrawn {
        report(call.request, .opened(realPath: realPath, isWatched: isWatched))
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

    var isWatching = false

    if case .watching = incoming.message {
      isWatching = true

      if !call.isWithdrawn, let watch = call.watch, drive.watches[watch.number] === watch {
        armed(watch, on: drive, isWatched: true)
      }
    }

    dropUnarmed(call, on: drive, isWatching: isWatching)

    let keepsTurn = call.keepsTurn && call.watch?.upOn == drive.key

    if drive.current === call, !keepsTurn { stepDone(drive) }

    if !call.isWithdrawn { complete(call, incoming) }

    pump(drive)
  }

  /// Whether a reply is one its call can have.
  private func fits(_ incoming: LookupIncoming, _ call: Call) -> Bool {
    let message = incoming.message

    switch message {
    case .failed: return true
    case .withdrawn: return call.isWithdrawn

    case .linked(_, let link):
      // The link names one of what was sent, so nothing that was not asked about is followed.
      return call.path.map { link.name < MountPaths.components($0.bytes).count } ?? false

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
      (.makeBookmark, .bookmark), (.resolveBookmark, .resolved):
      return true

    case (.open, .opened(_, let facts)):
      return !facts.passesFolder
        && (facts.info.kind == .regularFile && !incoming.isUnchecked) == (incoming.file != nil)

    case (.openHeld, .opened(_, let facts)):
      return (facts.info.kind == .regularFile || facts.passesFolder)
        && incoming.isUnchecked == (incoming.file == nil)

    case (.reach(_, let names), .reached(_, let elsewhere)):
      // Each names one of what was asked about, once, so no lookup follows one that was not.
      return zip(elsewhere, elsewhere.dropFirst()).allSatisfy(<)
        && elsewhere.allSatisfy { $0 < names.count }

    case (.reach(_, let names), .unreached(_, let row, .posix(let code))):
      return row < names.count && !LookupFailure.posix(code).isAnswer

    default:
      return false
    }
  }

  private func complete(_ call: Call, _ incoming: LookupIncoming) {
    let request = call.request

    request.call = nil

    switch incoming.message {
    case .watching:
      // A watch that was lost before its reply came is not watching.
      if let watch = request.watch, call.drive.watches[watch.number] !== watch {
        finish(request, .unchecked(.failed(EAGAIN)))
      } else if let at = call.path {
        finish(request, .yes(.watching(at: at)))
      }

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

    case .resolved(_, let path, let isStale, let isInTrash):
      finish(request, .yes(.resolved(path, isStale: isStale, isInTrash: isInTrash)))

    case .opened(_, let facts):
      if incoming.isUnchecked {
        finish(request, naming(.unchecked(.driveNotAnswering), on: call.drive.key))
      } else if let at = call.path {
        let opened = LookupOpened(
          info: facts.info, realPath: facts.realPath, file: incoming.file,
          isCaseSensitive: facts.isCaseSensitive)

        finish(request, .yes(.opened(opened, at: at)))
      }

    case .linked(_, let link):
      found(link, on: call)

    case .reached(_, let elsewhere):
      if let at = call.path {
        finish(request, .yes(.reached(at: at, elsewhere: elsewhere.map { Int($0) })))
      }

    case .unreached(_, let row, .posix(let code)):
      finish(request, .yes(.unreached(row: Int(row), code: code)))

    case .unreached:
      break

    case .failed(_, let failure) where call.purpose == .step:
      walkFailed(request, naming(LookupAnswer(failure: failure), on: call.drive.key))

    case .failed(_, .posix(ELOOP)) where call.purpose == .whole:
      // Another link is on the way. It is looked for a name at a time, from what is already known.
      request.walk?.triesWhole = false
      advance(request)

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
        finish(request, naming(LookupAnswer(failure: failure), on: call.drive.key))
      }

    case .hello, .refused, .folder, .entries, .changed, .unwatched, .withdrawn:
      break
    }
  }

  private func greet(_ message: LookupHelperMessage, on drive: Drive, from helper: Helper) {
    switch message {
    case .hello(let version) where version == LookupProtocol.version:
      send(.hello(version: LookupProtocol.version), to: drive)
      helper.isGreeted = true

      if drive.crashesInARow > 0 { startSteadyRun(drive) }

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
