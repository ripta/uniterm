import AppletKit
import Foundation

/// The restore value of one closed pane, prepared off the main thread when the pane closes.
///
/// The box is a reference type so every copy of a ledger entry reads the live result. A box is in
/// one of three states, all behind one condition. It is not begun, running, or filled. A reopen
/// reads a filled box at once. It waits on a running box until the step ends. It claims a box that
/// has not begun and runs the step itself, so it never waits behind another pane's step.
///
/// The claim is atomic under the condition. A step runs exactly once, on whichever thread claims
/// it first. A queued worker that finds the box claimed skips it.
///
/// The wait cannot deadlock on its own step. The lock is held only to change or read the state,
/// never across a step. The step is a synchronous, nonisolated function, so it cannot await the
/// main actor. A running step is on a thread the scheduler owns, and no pool the waiting thread
/// could starve sits between them. `prepare` never throws, so the result is always stored.
final class ClosePreparation: @unchecked Sendable {
  private enum State {
    case notBegun(@Sendable () -> PreparedApplet)
    case running
    case filled(PreparedApplet)
  }

  private let condition = NSCondition()
  private var state: State

  #if DEBUG
    /// Called on the waiting thread, with the lock held, when a reopen finds a step running and is
    /// about to block. A test uses it to learn that the main thread waits. Tests reset it.
    nonisolated(unsafe) static var onMainThreadWait: (@Sendable () -> Void)?
  #endif

  /// Starts a thread that runs a block. It answers false when the thread could not be made.
  typealias Spawn = @Sendable (_ body: @escaping @Sendable () -> Void) -> Bool

  private init(step: @escaping @Sendable () -> PreparedApplet) {
    state = .notBegun(step)
  }

  /// Queues the type's step for a preparation thread and returns the box that will hold the result.
  ///
  /// The step captures the description and the restorers, never a controller. The scheduler holds
  /// the box weakly. A box the ledger dropped is freed at once, and its step is skipped when it
  /// has not begun. A dropped box that is still queued never holds a slot.
  ///
  /// `scheduler` is the thread owner, and only a test replaces it.
  @MainActor
  static func start(
    _ description: AppletDescription, restorers: AppletRestorers, scheduler: Scheduler? = nil
  ) -> ClosePreparation {
    let box = ClosePreparation(step: { restorers.prepare(description) })

    (scheduler ?? Scheduler.shared).submit(box)

    return box
  }

  /// Runs queued steps on at most `limit` threads at once.
  ///
  /// A close past the limit queues its step. A thread that finishes a step takes the next queued
  /// one, so the threads end only when the queue is empty. Each thread has the stack the launch's
  /// read has, since a step decodes recursively.
  ///
  /// `pthread_create` reports a failure, and `Thread.start` does not. A thread that cannot be made
  /// leaves its box not begun. The first reopen then claims the step like any other not-begun box,
  /// so no reopen waits for a result nothing stores. That reopen decodes on the main thread.
  final class Scheduler: @unchecked Sendable {
    /// One thread per processor, never fewer than two. A step is CPU-bound decoding, so more
    /// threads than processors only slow each other. The floor keeps one slow pane from holding
    /// the only thread on a one-processor machine.
    @MainActor static let shared: Scheduler = {
      let stackSize = LayoutPersistence.readStackSize

      return Scheduler(
        limit: max(2, ProcessInfo.processInfo.activeProcessorCount),
        spawn: { body in ClosePreparation.spawnThread(stackSize: stackSize, body: body) })
    }()

    private struct Queued {
      weak var box: ClosePreparation?
    }

    private let lock = NSLock()
    private let limit: Int
    private let spawn: Spawn
    private var running = 0
    private var pending: [Queued] = []

    init(limit: Int, spawn: @escaping Spawn) {
      self.limit = limit
      self.spawn = spawn
    }

    func submit(_ box: ClosePreparation) {
      lock.lock()

      guard running < limit else {
        pending.append(Queued(box: box))
        lock.unlock()

        return
      }

      running += 1
      lock.unlock()

      let first = Queued(box: box)

      if !spawn({ [self] in work(startingWith: first) }) {
        lock.lock()
        running -= 1
        lock.unlock()
      }
    }

    private func work(startingWith first: Queued) {
      var next: Queued? = first

      while let current = next {
        if let step = current.box?.claim() {
          let prepared = step()

          current.box?.fill(prepared)
        }

        next = takeNext()
      }
    }

    private func takeNext() -> Queued? {
      lock.lock()
      defer { lock.unlock() }

      while !pending.isEmpty {
        let queued = pending.removeFirst()

        if queued.box != nil { return queued }
      }

      running -= 1

      return nil
    }
  }

  private final class Entry: @unchecked Sendable {
    let body: @Sendable () -> Void

    init(_ body: @escaping @Sendable () -> Void) {
      self.body = body
    }
  }

  private static func spawnThread(stackSize: Int, body: @escaping @Sendable () -> Void) -> Bool {
    var attributes = pthread_attr_t()

    guard pthread_attr_init(&attributes) == 0 else { return false }

    defer { pthread_attr_destroy(&attributes) }

    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED)
    pthread_attr_setstacksize(&attributes, stackSize)
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0)

    let entry = Unmanaged.passRetained(Entry(body))
    var thread: pthread_t?

    let result = pthread_create(
      &thread, &attributes,
      { raw in
        pthread_setname_np("dev.uniterm.close-prepare")
        Unmanaged<Entry>.fromOpaque(raw).takeRetainedValue().body()

        return nil
      }, entry.toOpaque())

    guard result == 0 else {
      entry.release()
      return false
    }

    return true
  }

  /// The prepared applet. It runs the step here when it has not begun, and blocks until the step
  /// ends when another thread runs it.
  ///
  /// ADR-08 does not allow the main thread to wait on work it cannot bound. The user accepted this
  /// one wait, for a reopen typed while its own pane's step runs. The wait is one pane's decode. A
  /// reopen never waits behind another pane's step, since it claims its own step when it has not
  /// begun. It is not a nested run loop, so nothing else on the main thread runs during it.
  func wait() -> PreparedApplet {
    condition.lock()

    switch state {
    case .filled(let prepared):
      condition.unlock()

      return prepared

    case .notBegun(let step):
      state = .running
      condition.unlock()

      let prepared = step()

      fill(prepared)

      return prepared

    case .running:
      defer { condition.unlock() }

      #if DEBUG
        Self.onMainThreadWait?()
      #endif

      while true {
        if case .filled(let prepared) = state { return prepared }

        condition.wait()
      }
    }
  }

  /// Takes the step when it has not begun. The caller then owns running it and filling the box.
  private func claim() -> (@Sendable () -> PreparedApplet)? {
    condition.lock()
    defer { condition.unlock() }

    guard case .notBegun(let step) = state else { return nil }

    state = .running

    return step
  }

  private func fill(_ prepared: PreparedApplet) {
    condition.lock()
    state = .filled(prepared)
    condition.broadcast()
    condition.unlock()
  }
}
