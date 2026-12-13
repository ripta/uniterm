import AppletKit
import CanvasModel
import Foundation

/// Runs `action` after `seconds` and returns a closure that cancels it. A test hands the canvas a
/// scheduler it fires by hand, so no test sleeps for a timeout.
public typealias CanvasWaitScheduler =
  @MainActor (
    _ seconds: Double, _ action: @escaping @MainActor () -> Void
  ) -> @MainActor () -> Void

public enum CanvasWaits {
  /// Waits on the real clock.
  public static let realScheduler: CanvasWaitScheduler = { seconds, action in
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))

      guard !Task.isCancelled else { return }

      action()
    }

    return { task.cancel() }
  }
}

/// The clicks each program has not read, and the `next-clicks` calls waiting on them.
///
/// Only the program that owns the scene has a queue. Its first commit makes the queue, so a click
/// between that commit and its first read waits for it. A program that owns nothing has no queue,
/// and its read is refused, so no program ever reads another's clicks.
///
/// A waiting call fails when its program's grant ends, when the user revokes it, when another
/// program comes to own the scene, when the pane closes, and when the dispatcher cancels it. Each
/// completes exactly once.
@MainActor
final class CanvasClickHub {
  /// How long a call waits when it names no time.
  nonisolated static let defaultWaitMilliseconds = 10_000

  private struct Waiter {
    let serial: Int
    let caller: AppletCaller
    let cursor: UInt64
    let reply: PendingReply
    let cancelTimer: @MainActor () -> Void
  }

  private let scheduler: CanvasWaitScheduler
  private var queues: [AppletCaller: CanvasClickQueue] = [:]
  private var waiters: [Waiter] = []
  private var nextSerial = 0

  init(scheduler: @escaping CanvasWaitScheduler) {
    self.scheduler = scheduler
  }

  var waitCount: Int { waiters.count }

  func queue(of caller: AppletCaller) -> CanvasClickQueue? { queues[caller] }

  /// `owner`'s commit made the scene. Its queue starts now, or goes on when it already owned the
  /// scene. Every other program's queue goes, and its waiting calls fail.
  func owned(by owner: AppletCaller) {
    if queues[owner] == nil { queues[owner] = CanvasClickQueue() }

    for caller in queues.keys where caller != owner {
      end(caller, AppletCommandError(.notOwned, Self.notOwnedMessage))
    }
  }

  /// Queues a click for the scene's owner, and answers its waiting calls.
  func record(_ click: CanvasClick, for owner: AppletCaller) {
    queues[owner, default: CanvasClickQueue()].append(click)

    guard let queue = queues[owner] else { return }

    for waiter in waiters where waiter.caller == owner && queue.hasNews(after: waiter.cursor) {
      finish(waiter, with: Self.answer(queue, cursor: waiter.cursor))
    }
  }

  /// Answers a `next-clicks` call. It answers at once when a click came after the cursor, read or
  /// dropped, or when the timeout is 0. Otherwise it holds for the timeout. Cursor 0, the default,
  /// reads from the oldest click the queue holds.
  func read(_ caller: AppletCaller, cursor: UInt64, timeout: Int) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let queue = queues[caller] else {
      throw AppletCommandError(.notOwned, Self.notOwnedMessage)
    }

    guard cursor <= queue.newest else {
      throw AppletCommandError(
        .badArgument, "the cursor is past the newest click, which is \(queue.newest)")
    }

    if queue.hasNews(after: cursor) || timeout == 0 {
      return .immediate(Self.answer(queue, cursor: cursor))
    }

    let reply = PendingReply()

    nextSerial += 1

    let serial = nextSerial
    let cancelTimer = scheduler(Double(timeout) / 1000) { [weak self] in self?.expire(serial) }

    waiters.append(
      Waiter(
        serial: serial, caller: caller, cursor: cursor, reply: reply, cancelTimer: cancelTimer))

    reply.onCancel = { [weak self] in self?.drop(serial) }

    return .pending(reply)
  }

  /// Fails `caller`'s waiting calls with `error`, and keeps its queue. A revoked program goes on
  /// owning its scene, so its clicks still queue for it.
  func fail(waitersOf caller: AppletCaller, _ error: AppletCommandError) {
    for waiter in waiters where waiter.caller == caller {
      waiters.removeAll { $0.serial == waiter.serial }
      waiter.cancelTimer()
      waiter.reply.fail(error)
    }
  }

  /// True while `caller` has a call waiting.
  func isWaiting(_ caller: AppletCaller) -> Bool { waiters.contains { $0.caller == caller } }

  /// `caller` is done with the canvas: its grant ended, or another program owns the scene. Its
  /// queue goes, and its waiting calls fail with `error`.
  func end(_ caller: AppletCaller, _ error: AppletCommandError) {
    queues[caller] = nil
    fail(waitersOf: caller, error)
  }

  /// The pane closed. Every call fails, since nothing ran for it, and every queue goes.
  func closeAll() {
    let all = waiters

    waiters = []
    queues = [:]

    let closed = AppletCommandError(.notFound, "the pane closed")

    for waiter in all {
      waiter.cancelTimer()
      waiter.reply.fail(closed)
    }
  }

  private func expire(_ serial: Int) {
    guard let waiter = waiters.first(where: { $0.serial == serial }),
      let queue = queues[waiter.caller]
    else { return }

    finish(waiter, with: Self.answer(queue, cursor: waiter.cursor))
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

  nonisolated static let notOwnedMessage =
    "the canvas sends clicks only to the program whose commit made the scene it shows, while that "
    + "program runs. Commit a drawing first"

  nonisolated static func answer(_ queue: CanvasClickQueue, cursor: UInt64) -> JSONValue {
    let dropped = queue.dropped(after: cursor)
    let read = queue.read(after: cursor)

    return .object([
      "clicks": .array(read.clicks.map(Self.value)),
      "cursor": .number(Double(read.cursor)),
      "dropped": .number(Double(dropped)),
    ])
  }

  /// A click as a reply and an event carry it. A click that hit no clickable shape has no `shape`.
  nonisolated static func value(_ click: CanvasClick) -> JSONValue {
    var fields: [String: JSONValue] = [
      "x": .number(click.x), "y": .number(click.y), "revision": .number(Double(click.revision)),
    ]

    if let shape = click.shape { fields["shape"] = .string(shape) }

    return .object(fields)
  }
}
