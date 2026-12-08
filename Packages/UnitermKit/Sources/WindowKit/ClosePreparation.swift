import AppletKit
import Foundation

/// The restore value of one closed pane, prepared off the main thread when the pane closes.
///
/// The box is a reference type so every copy of a ledger entry reads the live result. The result
/// sits behind a condition. A reopen that finds it filled reads it at once. A reopen that finds it
/// empty blocks the main thread on the condition until the step ends.
///
/// The wait cannot deadlock on its own step. The lock is held only to store or read the result.
/// The step is a synchronous, nonisolated function, so it cannot await the main actor. It runs on a
/// thread of its own, so it queues behind no pool the waiting thread could starve. `prepare` never
/// throws, so the result is always stored.
final class ClosePreparation: @unchecked Sendable {
  private let condition = NSCondition()
  private var result: PreparedApplet?

  #if DEBUG
    /// Called on the waiting thread, with the lock held, when a reopen finds no result yet and is
    /// about to block. A test uses it to learn that the main thread waits. Tests reset it.
    nonisolated(unsafe) static var onMainThreadWait: (@Sendable () -> Void)?
  #endif

  /// Starts a thread that runs a block. It answers false when the thread could not be made.
  typealias Spawn = @Sendable (_ body: @escaping @Sendable () -> Void) -> Bool

  /// The step for a box whose thread could not start. The first reopen runs it on the spot.
  private var inlineStep: (@Sendable () -> PreparedApplet)?

  private init() {}

  /// Starts the type's step on a thread of its own, at user-initiated priority, and returns the
  /// box that will hold the result.
  ///
  /// The thread has the stack the launch's read has, since a step decodes recursively. It captures
  /// the description and the restorers, never a controller. It holds the box weakly, so a box the
  /// ledger dropped is freed at once, and a step that has not begun is skipped.
  ///
  /// `pthread_create` reports a failure, and `Thread.start` does not. A thread that cannot be made
  /// would leave a reopen waiting for a result nothing ever stores. So the box keeps the step, and
  /// the first reopen runs it on the waiting thread. That reopen decodes on the main thread.
  ///
  /// `spawn` is the thread maker, and only a test replaces it.
  @MainActor
  static func start(
    _ description: AppletDescription, restorers: AppletRestorers, spawn: Spawn? = nil
  ) -> ClosePreparation {
    let box = ClosePreparation()
    let stackSize = LayoutPersistence.readStackSize
    let spawn = spawn ?? { body in Self.spawnThread(stackSize: stackSize, body: body) }

    let started = spawn { [weak box] in
      guard box != nil else { return }

      let prepared = restorers.prepare(description)

      box?.fill(prepared)
    }

    if !started {
      box.inlineStep = { restorers.prepare(description) }
    }

    return box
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

  /// The prepared applet. It blocks until the step ends when the result is not there yet.
  ///
  /// ADR-08 does not allow the main thread to wait on work it cannot bound. The user accepted this
  /// one wait, for a reopen typed before its pane's step ends. It is not a nested run loop, so
  /// nothing else on the main thread runs during it.
  func wait() -> PreparedApplet {
    condition.lock()

    if result == nil, let inlineStep {
      condition.unlock()

      let prepared = inlineStep()

      fill(prepared)

      return prepared
    }

    defer { condition.unlock() }

    #if DEBUG
      if result == nil { Self.onMainThreadWait?() }
    #endif

    while true {
      if let result { return result }

      condition.wait()
    }
  }

  private func fill(_ prepared: PreparedApplet) {
    condition.lock()
    result = prepared
    condition.broadcast()
    condition.unlock()
  }
}
