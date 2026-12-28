import Foundation

/// How a watcher treats events, and a name that could not be watched.
public struct WatchPolicy: Sendable, Equatable {
  /// Seconds of quiet before a change is delivered. Zero delivers every event at once.
  public var settle: Double

  /// The longest a continuous burst delays a delivery.
  public var ceiling: Double

  /// Seconds before the second try at a name that could not be watched. Each further wait doubles.
  public var retryInterval: Double

  /// The longest of those waits. A user is waiting for the file, so it stays a few seconds.
  public var longestRetryInterval: Double

  /// The map viewer's watch: every event at once.
  public static let map = WatchPolicy(settle: 0, ceiling: 0, retryInterval: 0.5)

  /// The document viewer's watch: bursts merged.
  public static let document = WatchPolicy(settle: 0.15, ceiling: 1, retryInterval: 0.5)

  public init(
    settle: Double, ceiling: Double, retryInterval: Double, longestRetryInterval: Double = 5
  ) {
    self.settle = settle
    self.ceiling = ceiling
    self.retryInterval = retryInterval
    self.longestRetryInterval = longestRetryInterval
  }
}

/// Calls back when a file is written, renamed, deleted, put back, or given another mode or owner.
///
/// Every name that leads to the file is watched apart: each link on the path, and the file. A name
/// is watched in its folder, so it may be missing, and one an editor renames over is still seen. A
/// name is watched before it is looked at, so no change between the two is lost.
///
/// The callback gets the path's signature at delivery, which says whether a file is there. A look
/// that could not be checked delivers nothing, so it never reads as a removal.
///
/// Nothing here touches a file system. `FileLooking` answers, so a drive that stopped answering
/// holds no thread in this process, and `stop` waits for nothing.
///
/// A folder that is not there, or a name that could not be watched, is tried again after a wait that
/// doubles from `retryInterval` up to `longestRetryInterval`. The waits go on for as long as the
/// watcher does, since a try is cheap and nothing else says that the folder came back. They start
/// over once every name has been watched for `steadyRun` seconds.
///
/// A watch lost to a crash is set up again at once. One lost because uniterm ended its helper waits
/// for the keyboard to arrive, or recovers by itself while the pane has it, at most once in
/// `RecoveryPace.interval` seconds. One that is given up is not set up again, and `onGiveUp` says
/// why.
///
/// A rename of a folder above a watched one is not seen. A manual reload covers that case.
@MainActor
public final class FileWatcher {
  /// How long every name is watched before the waits between tries start over.
  static let steadyRun = 10.0

  /// The most links one path is followed through.
  static let links = 32

  public let url: URL

  /// Says why the watch was given up. It is not called after `stop`.
  public var onGiveUp: (@MainActor (String) -> Void)?

  /// Whether the pane that shows the file has the keyboard.
  public var hasKeyboard: @MainActor () -> Bool = { false }

  /// Why the watch was given up, or nil while it goes on.
  public private(set) var givenUp: String?

  private let looking: any FileLooking
  private let policy: WatchPolicy
  private let scheduler: any WatchScheduler
  private let onChange: @MainActor (FileSignature) -> Void
  private let holds = WatchHolds()
  private let pace: RecoveryPace
  private var coalescer: ChangeCoalescer?

  private var names: [String: Name] = [:]
  private var seen: FileSignature?
  private var ask: FileAsk
  private var stopped = false

  /// The pass that runs, and its number. A pass that was replaced changes nothing.
  private var pass: Task<Void, Never>?
  private var passNumber = 0
  private var running: Reason?

  /// Set when a change arrived, or a watch was lost, while a pass ran.
  private var changedMeanwhile = false
  private var lostMeanwhile = false

  private var isFirstPassOver = false
  private var armed: [CheckedContinuation<Void, Never>] = []

  private var tries = 0
  private var retry: (any ScheduledWork)?
  private var steady: (any ScheduledWork)?

  /// Set while a watch that was ended waits for the user, or for its turn to recover.
  public private(set) var isEnded = false

  private enum Reason {
    /// The first walk, which a caller reads the file after.
    case first

    /// A watch reported a change, which is delivered whatever the look shows.
    case change

    /// Looking again, which delivers only a difference.
    case again

    /// As `again`, after an end, by itself.
    case recovery
  }

  private final class Name {
    let handle: any FileWatchHandle
    var isWatched = false

    /// The pass that set the watch up.
    var watchedIn = 0

    init(handle: any FileWatchHandle) {
      self.handle = handle
    }
  }

  private struct Walk {
    /// What the path holds, or nil when that could not be checked.
    var signature: FileSignature?

    /// False when a name on the way is not watched, so only another try can tell of it.
    var isComplete = true

    var givenUp: String?

    /// A path through more links than are followed leads to no file.
    static var looping: Walk { Walk(signature: .missing, isComplete: false) }
  }

  public init(
    url: URL, looking: any FileLooking, policy: WatchPolicy = .map, ask: FileAsk = FileAsk(),
    scheduler: (any WatchScheduler)? = nil,
    onChange: @escaping @MainActor (FileSignature) -> Void
  ) {
    let scheduler = scheduler ?? DispatchWatchScheduler()

    self.url = url
    self.looking = looking
    self.policy = policy
    self.ask = ask
    self.scheduler = scheduler
    self.onChange = onChange
    pace = RecoveryPace(scheduler: scheduler)

    coalescer = ChangeCoalescer(
      settle: policy.settle, ceiling: policy.ceiling, scheduler: scheduler
    ) { [weak self] in self?.run(.change) }

    run(.first)
  }

  deinit {
    holds.end()
  }

  /// Returns once the file and the links to it are watched, or could not be, so a caller that reads
  /// the file next sees every change after that read. It returns at once after `stop`.
  public func whenArmed() async {
    guard !isFirstPassOver, !stopped else { return }

    await withCheckedContinuation { armed.append($0) }
  }

  /// What the path held at the last look after it was watched, or nil when no look could check it. A
  /// viewer that read a file it was handed open compares the two, since the path may have held
  /// another before the watch was armed.
  public func signature() async -> FileSignature? {
    await whenArmed()

    return seen
  }

  /// Returns once no pass runs and every event reported so far has been taken in. Tests use it.
  /// The app never waits.
  public func settle() async {
    while true {
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }

      guard let pass else { return }

      await pass.value
    }
  }

  public func stop() {
    stopped = true
    coalescer?.cancel()
    retry?.cancel()
    steady?.cancel()
    pace.reset()
    pass?.cancel()
    pass = nil
    running = nil
    names = [:]
    holds.end()
    releaseCallers()
  }

  /// Somebody looks at the file now, so what is still asked for goes ahead.
  public func hurry() {
    guard ask.isBackground else { return }

    ask.isBackground = false

    guard let running else { return }

    // The new pass is the same asking as the one it replaces.
    let skips = ask.skipsRestartWait

    abandonPass()
    ask.skipsRestartWait = skips
    start(running)
  }

  /// The file was put on screen by something other than the user choosing it, so a watch that was
  /// ended comes back, with the pace of its recoveries and its count of crashes as they were.
  public func shown() {
    guard isEnded else { return }

    isEnded = false
    run(.again)
  }

  /// The user arrived at the file, as its pane gained the keyboard or its tab was selected, so a
  /// watch that was ended comes back.
  public func keyboardArrived() {
    guard isEnded else { return }

    isEnded = false
    pace.reset()
    holds.renew()
    run(.again)
  }

  /// The pane lost the keyboard. A recovery that nobody asked for is withdrawn, so the pane lets go
  /// of its drive, and waits for the user as one that never had the keyboard does.
  public func keyboardLeft() {
    guard running == .recovery else { return }

    abandonPass()
    isEnded = true
  }

  /// The file was asked for, so a watch that waits is set up now.
  ///
  /// `atOnce` says that the user asked. Only then does the watch skip the wait before a new helper,
  /// and start its count of crashes and the pace of its recoveries over. A program's asking could
  /// otherwise keep a watch that crashes its helper from ever being given up.
  public func asked(atOnce: Bool) {
    guard !stopped, givenUp == nil, isEnded || retry != nil || running != nil else { return }

    isEnded = false

    if atOnce {
      pace.reset()
      holds.renew()
    }

    ask.isBackground = false
    abandonPass()
    ask.skipsRestartWait = atOnce
    start(.again)
  }

  // MARK: Passes

  private func run(_ reason: Reason) {
    guard !stopped, givenUp == nil, !isEnded else { return }

    if running != nil {
      if reason == .change { changedMeanwhile = true } else { lostMeanwhile = true }

      return
    }

    start(reason)
  }

  /// Starts a pass in place of the one that runs.
  private func start(_ reason: Reason) {
    abandonPass()
    retry?.cancel()
    retry = nil

    let reason = isFirstPassOver ? reason : .first
    let number = passNumber

    running = reason
    pass = Task { [weak self] in
      guard let walk = await self?.walk(number) else { return }

      self?.finish(walk, reason)
    }
    holds.set(pass)
  }

  private func abandonPass() {
    // What the user asked for ends with its pass, so no later one skips the restart wait.
    if running != nil { ask.skipsRestartWait = false }

    pass?.cancel()
    pass = nil
    running = nil
    passNumber += 1
  }

  private func finish(_ walk: Walk, _ reason: Reason) {
    pass = nil
    running = nil
    ask.skipsRestartWait = false

    if let why = walk.givenUp {
      giveUp(why)
      return
    }

    let isFirst = !isFirstPassOver
    let before = seen

    if let signature = walk.signature { seen = signature }

    isFirstPassOver = true

    if walk.isComplete {
      if steady == nil {
        steady = scheduler.schedule(after: Self.steadyRun) { [weak self] in
          self?.steady = nil
          self?.tries = 0
        }
      }
    } else {
      endSteadyRun()
      scheduleRetry()
    }

    releaseCallers()

    // A look that could not be checked says nothing, so nothing is delivered for it.
    if let signature = walk.signature, !isFirst, reason == .change || signature != before {
      onChange(signature)
    }

    guard !stopped, !isEnded else { return }

    if lostMeanwhile {
      lostMeanwhile = false
      run(.again)
    }

    if changedMeanwhile {
      changedMeanwhile = false
      coalescer?.note()
    }
  }

  /// Walks the path a name at a time: watches the name, looks at it, and follows it when it is a
  /// link. Nil when the pass was replaced.
  private func walk(_ number: Int) async -> Walk? {
    var step = WatchedChain.step(from: [], WatchedChain.components(url.path))
    var walked: Set<String> = []
    var followed = 0

    while true {
      let path = WatchedChain.path(step.next)
      let name = name(at: path)
      walked.insert(path)

      if !name.isWatched {
        let answer = await looking.watch(path, on: name.handle, ask: ask)

        guard number == passNumber, !stopped else { return nil }

        switch answer {
        case .watching:
          name.isWatched = true
          name.watchedIn = number

        case .link(let at, let target):
          // The link is watched as a name of its own, and looked at once it is.
          followed += 1

          guard followed <= Self.links else { return .looping }

          guard let next = before(at: at, in: step, target: target) else {
            return Walk(signature: nil, isComplete: false)
          }

          step = next
          continue

        case .refused(let code) where code == ENOENT || code == ENOTDIR:
          return Walk(signature: .missing, isComplete: false)

        case .refused(let code) where code == EINVAL || code == ENAMETOOLONG:
          return Walk(
            signature: nil,
            givenUp: "The file\u{2019}s path cannot be watched: \(String(cString: strerror(code)))."
          )

        // What may not be watched stays so however often it is asked, so it is said at once.
        case .refused(let code) where code == EACCES || code == EPERM:
          return Walk(
            signature: nil,
            givenUp: "The file cannot be watched: \(String(cString: strerror(code)))."
          )

        case .refused, .unchecked:
          return Walk(signature: nil, isComplete: false)

        case .givenUp(let why):
          return Walk(signature: nil, givenUp: why)
        }
      }

      let looked = await looking.look(path, ask: ask)

      guard number == passNumber, !stopped else { return nil }

      switch looked {
      case .found(let signature):
        guard !step.rest.isEmpty else {
          forget(allBut: walked)

          return Walk(signature: signature)
        }

        step = WatchedChain.step(from: step.next, step.rest)

      case .link(let target):
        followed += 1

        guard followed <= Self.links else { return .looping }

        step = WatchedChain.follow(target, in: step.next.dropLast(), then: step.rest)

      case .linkOnTheWay(let at, let target):
        // A name before this one is a link now, so it is watched in its place.
        name.isWatched = false
        followed += 1

        guard followed <= Self.links else { return .looping }

        guard let next = before(at: at, in: step, target: target) else {
          return Walk(signature: nil, isComplete: false)
        }

        step = next

      case .missing:
        forget(allBut: walked)

        return Walk(signature: .missing)

      case .unchecked:
        return Walk(signature: nil, isComplete: false)

      case .givenUp(let why):
        return Walk(signature: nil, givenUp: why)
      }
    }
  }

  /// The step that watches a link found on the way to `step`, with the rest behind it. Nil when the
  /// link named is not on the way.
  private func before(
    at: String, in step: WatchedChain.Step, target: String
  ) -> WatchedChain.Step? {
    let link = WatchedChain.components(at)

    guard link.count < step.next.count, Array(step.next.prefix(link.count)) == link else {
      return nil
    }

    return WatchedChain.Step(next: link, rest: Array(step.next.dropFirst(link.count)) + step.rest)
  }

  private func name(at path: String) -> Name {
    if let name = names[path] { return name }

    let handle = looking.makeWatch { [weak self] event in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.reported(event, at: path) }
      }
    }
    let name = Name(handle: handle)

    names[path] = name
    holds.hold(handle, at: path)

    return name
  }

  /// Ends the watches of names that no longer lead to the file.
  private func forget(allBut walked: Set<String>) {
    for path in names.keys where !walked.contains(path) {
      names[path] = nil
      holds.release(path)
    }
  }

  // MARK: Events

  private func reported(_ event: FileNameEvent, at path: String) {
    guard !stopped, givenUp == nil, let name = names[path] else { return }

    switch event {
    case .changed:
      if running != nil {
        changedMeanwhile = true
      } else if !isEnded {
        coalescer?.note()
      }

    case .lost(.crashed):
      name.isWatched = false
      endSteadyRun()
      run(.again)

    case .lost(.unwatched):
      name.isWatched = false
      endSteadyRun()

      // The first try is at once, so a folder that went is said to have taken the file.
      if tries == 0 {
        tries = 1
        run(.again)
      } else if running == nil {
        scheduleRetry()
      } else {
        lostMeanwhile = true
      }

    case .lost(.ended):
      name.isWatched = false
      endSteadyRun()

      // One end takes every watch of a drive, and each says so on its own. A recovery that started
      // on the first of them goes on past the others.
      if running == .recovery, name.watchedIn < passNumber {
        lostMeanwhile = true
        return
      }

      let wasFirst = !isFirstPassOver

      abandonPass()
      retry?.cancel()
      retry = nil
      isEnded = true

      if wasFirst {
        isFirstPassOver = true
        releaseCallers()
      }

      recoverIfDue()

    case .lost(.givenUp(let why)):
      giveUp(why)
    }
  }

  private func recoverIfDue() {
    guard !stopped, isEnded, hasKeyboard(),
      pace.begin(elapsed: { [weak self] in self?.recoverIfDue() })
    else { return }

    isEnded = false
    start(.recovery)
  }

  private func scheduleRetry() {
    guard !stopped, givenUp == nil, !isEnded, retry == nil else { return }

    let wait = min(
      policy.retryInterval * Double(1 << min(tries, 16)), policy.longestRetryInterval)

    tries += 1
    retry = scheduler.schedule(after: wait) { [weak self] in
      self?.retry = nil
      self?.run(.again)
    }
  }

  private func endSteadyRun() {
    steady?.cancel()
    steady = nil
  }

  private func giveUp(_ why: String) {
    guard !stopped, givenUp == nil else { return }

    givenUp = why
    isFirstPassOver = true
    abandonPass()
    coalescer?.cancel()
    retry?.cancel()
    retry = nil
    steady?.cancel()
    pace.reset()
    names = [:]
    holds.end()
    releaseCallers()
    onGiveUp?(why)
  }

  private func releaseCallers() {
    let waiting = armed

    armed = []

    for caller in waiting { caller.resume() }
  }
}

/// The handles and the pass of one watcher, which its end lets go of from any thread.
private final class WatchHolds: @unchecked Sendable {
  private let lock = NSLock()
  private var handles: [String: any FileWatchHandle] = [:]
  private var pass: Task<Void, Never>?

  func hold(_ handle: any FileWatchHandle, at path: String) {
    lock.withLock { handles[path] = handle }
  }

  func release(_ path: String) {
    lock.withLock { handles.removeValue(forKey: path) }?.stop()
  }

  func renew() {
    for handle in lock.withLock({ Array(handles.values) }) { handle.renew() }
  }

  func set(_ task: Task<Void, Never>?) {
    lock.withLock { pass = task }
  }

  func end() {
    let (ending, task) = lock.withLock {
      defer {
        handles = [:]
        pass = nil
      }

      return (Array(handles.values), pass)
    }

    task?.cancel()

    for handle in ending { handle.stop() }
  }
}
