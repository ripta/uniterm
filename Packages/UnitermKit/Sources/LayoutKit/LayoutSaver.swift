import Foundation

/// Runs a closure after a delay and returns a way to cancel it. It matches the shape of the status
/// center's scheduler, so a test fires wakeups by hand.
public typealias LayoutScheduler =
  @MainActor (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) ->
  @MainActor () ->
  Void

/// The layout file's saver.
public typealias LayoutSaver = DebouncedSaver<SavedLayout>

/// Saves a snapshot after a short quiet period, and at once when asked.
///
/// Every change restarts the wait, so a burst of changes writes once. A stream of changes that
/// never goes quiet still writes once the maximum wait has passed since the first of them.
///
/// The caller asks for an immediate save on quit, which also drops any wait still pending.
///
/// Saving stays off until the caller turns it on, so a half-restored layout never replaces the
/// file.
///
/// The snapshot is taken on the main actor, where the state lives. The write encodes and stores
/// the snapshot on a background queue, so the file's size never stalls the windows.
/// One write runs at a time. A snapshot taken while a write runs replaces the one waiting behind
/// it, so only the newest waits. Quit calls `waitForWrites` to be sure the last snapshot is on
/// disk.
@MainActor
public final class DebouncedSaver<Snapshot: Sendable> {
  public nonisolated static var defaultScheduler: LayoutScheduler {
    { delay, action in
      let task = Task { @MainActor in
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled else { return }

        action()
      }

      return { task.cancel() }
    }
  }

  /// How long the state must stay unchanged before it is written.
  public let debounce: TimeInterval

  /// The longest a change waits for a save, however many changes follow it.
  public let maximumWait: TimeInterval

  private let scheduler: LayoutScheduler
  private let snapshot: @MainActor () -> Snapshot
  private let onFailure: @MainActor (any Error) -> Void
  private let writer: SnapshotWriteQueue<Snapshot>
  private var cancelPending: (@MainActor () -> Void)?
  private var cancelDeadline: (@MainActor () -> Void)?
  private var lastFailure: String?

  public private(set) var isEnabled = false

  /// `snapshot` reads the state now, on the main actor. `write` stores it, on a background queue.
  /// A failed write goes to `onFailure`, once for each distinct failure until a write succeeds.
  public init(
    debounce: TimeInterval = 1, maximumWait: TimeInterval = 10,
    scheduler: @escaping LayoutScheduler = DebouncedSaver.defaultScheduler,
    snapshot: @escaping @MainActor () -> Snapshot,
    write: @escaping @Sendable (Snapshot) throws -> Void,
    onFailure: @escaping @MainActor (any Error) -> Void
  ) {
    self.debounce = debounce
    self.maximumWait = maximumWait
    self.scheduler = scheduler
    self.snapshot = snapshot
    self.onFailure = onFailure
    writer = SnapshotWriteQueue(write: write)
  }

  public func enable() {
    isEnabled = true
  }

  /// Turns saving off and drops a pending save, along with a snapshot still waiting to be written.
  /// A write already running finishes. Nothing else is written afterwards.
  public func disable() {
    isEnabled = false
    cancelWaits()
    writer.dropWaiting()
  }

  private func cancelWaits() {
    cancelPending?()
    cancelPending = nil
    cancelDeadline?()
    cancelDeadline = nil
  }

  /// True while a change waits for its save.
  public var hasPendingSave: Bool { cancelPending != nil || cancelDeadline != nil }

  /// True while a write runs or waits behind the one that runs.
  public var isWriting: Bool { writer.isRunning }

  /// True when the newest write that finished failed. A saver that never wrote has not failed.
  public var newestWriteFailed: Bool { writer.newestFailed }

  /// The state changed. A save follows once the quiet period passes.
  public func layoutDidChange() {
    guard isEnabled else { return }

    cancelPending?()
    cancelPending = scheduler(debounce) { [weak self] in
      self?.saveNow()
    }

    if cancelDeadline == nil {
      cancelDeadline = scheduler(maximumWait) { [weak self] in
        self?.saveNow()
      }
    }
  }

  /// Starts a write of the state now. A save pending from a change is dropped, since this one
  /// covers it. The write finishes on its own time. `waitForWrites` waits for it.
  public func saveNow() {
    guard isEnabled else { return }

    cancelWaits()
    writer.submit(snapshot()) { [weak self] in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.reportFinishedWrites() } }
    }
  }

  /// Blocks until every write started so far has finished, and reports their failures. Quit uses it
  /// so the last snapshot is on disk before the lock is let go. The wait covers the write in flight
  /// and at most one behind it, so its length is at most two writes.
  ///
  /// Returns true when the newest write finished without an error. A saver that never wrote
  /// returns false, since nothing it holds is known to be on disk.
  @discardableResult
  public func waitForWrites() -> Bool {
    writer.waitUntilIdle()
    reportFinishedWrites()

    return writer.newestSucceeded
  }

  private func reportFinishedWrites() {
    for outcome in writer.takeOutcomes() {
      guard let error = outcome else {
        lastFailure = nil
        continue
      }

      let text = "\(error)"

      if text != lastFailure {
        lastFailure = text
        onFailure(error)
      }
    }
  }
}

/// Runs the writes one at a time on a background queue, and keeps only the newest snapshot waiting
/// behind the one being written.
///
/// Its state sits behind one condition lock. The writer thread and the main actor both touch it.
private final class SnapshotWriteQueue<Snapshot: Sendable>: @unchecked Sendable {
  private let write: @Sendable (Snapshot) throws -> Void
  private let queue = DispatchQueue(label: "dev.uniterm.debounced-save", qos: .userInitiated)
  private let condition = NSCondition()

  private var waiting: Snapshot?
  private var running = false
  private var finished: [(any Error)?] = []
  private var newest: Bool?

  init(write: @escaping @Sendable (Snapshot) throws -> Void) {
    self.write = write
  }

  /// Queues `snapshot` behind the write in flight, replacing any snapshot already waiting.
  /// `finished` is called from the writer thread after each write.
  func submit(_ snapshot: Snapshot, finished notify: @escaping @Sendable () -> Void) {
    condition.lock()
    defer { condition.unlock() }

    waiting = snapshot

    guard !running else { return }

    running = true
    queue.async { [self] in drain(notify) }
  }

  /// The outcome of each write since the last call, oldest first. A nil is a write that worked.
  func takeOutcomes() -> [(any Error)?] {
    condition.lock()
    defer { condition.unlock() }

    let taken = finished
    finished = []
    return taken
  }

  /// True when the newest write that finished worked. Taking the outcomes leaves it as it is.
  var newestSucceeded: Bool {
    condition.lock()
    defer { condition.unlock() }

    return newest == true
  }

  /// True when the newest write that finished failed.
  var newestFailed: Bool {
    condition.lock()
    defer { condition.unlock() }

    return newest == false
  }

  var isRunning: Bool {
    condition.lock()
    defer { condition.unlock() }

    return running
  }

  /// Forgets the snapshot waiting behind the write in flight, if there is one.
  func dropWaiting() {
    condition.lock()
    waiting = nil
    condition.unlock()
  }

  func waitUntilIdle() {
    condition.lock()
    defer { condition.unlock() }

    while running { condition.wait() }
  }

  private func drain(_ notify: @Sendable () -> Void) {
    while true {
      condition.lock()

      guard let snapshot = waiting else {
        running = false
        condition.broadcast()
        condition.unlock()
        return
      }

      waiting = nil
      condition.unlock()

      let outcome: (any Error)?

      do {
        try write(snapshot)
        outcome = nil
      } catch {
        outcome = error
      }

      condition.lock()
      finished.append(outcome)
      newest = outcome == nil
      condition.unlock()

      notify()
    }
  }
}
