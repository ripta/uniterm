import Darwin
import Foundation
import Synchronization

/// The places for drag checks still out, shared by every explorer pane in the app.
///
/// A check on a mount that does not answer holds its thread until the mount does, after its tab or
/// pane has closed too. The threads come from the pool the whole app draws on, so a check keeps its
/// place until it returns, and with no place left none starts.
final class DragCheckSlots: Sendable {
  static let limit = 4
  static let app = DragCheckSlots()

  private let out = Mutex(0)

  func take() -> Bool {
    out.withLock { out in
      guard out < Self.limit else { return false }

      out += 1

      return true
    }
  }

  func giveBack() {
    out.withLock { $0 -= 1 }
  }
}

/// A look, off the main thread, at whether the files a drag would carry still answer. AppKit asks
/// the disk about each as the drag starts, on the main thread, and a mount that stopped answering
/// would hold the whole app there.
///
/// A look that never returns keeps its thread, so one still out is not to be started again.
final class DragCheck: Sendable {
  private static let queue = DispatchQueue(
    label: "uniterm.file-explorer.drag-check", qos: .userInteractive, attributes: .concurrent)

  let paths: [String]

  private let started = DispatchTime.now()
  private let looking = DispatchGroup()
  private let unanswered = Mutex(false)

  /// Nil, with nothing started, when no place is left. `answers` returns once the disk has said
  /// something of a path, or false when what it said is that it cannot be reached.
  init?(paths: [String], slots: DragCheckSlots, answers: @escaping @Sendable (String) -> Bool) {
    guard slots.take() else { return nil }

    self.paths = paths

    looking.enter()
    Self.queue.async { [self] in
      if !paths.allSatisfy(answers) { unanswered.withLock { $0 = true } }

      slots.giveBack()
      looking.leave()
    }
  }

  var isOut: Bool { looking.wait(timeout: .now()) == .timedOut }

  /// True once every path has answered, waiting until `patience` has passed since the look began.
  func allAnswered(within patience: TimeInterval) -> Bool {
    looking.wait(timeout: started + patience) == .success && !unanswered.withLock { $0 }
  }

  /// A path that is gone or refused has answered.
  static let system: @Sendable (String) -> Bool = { path in
    var info = stat()

    guard stat(path, &info) != 0 else { return true }

    return ![ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH].contains(errno)
  }
}
