import Darwin
import Foundation
import Synchronization

/// A look, off the main thread, at whether the files a drag would carry still answer. AppKit asks
/// the disk about each as the drag starts, on the main thread, and a mount that stopped answering
/// would hold the whole app there.
///
/// A look that never returns keeps its thread, so one still out is not to be started again.
final class DragCheck: Sendable {
  let paths: [String]

  private let started = DispatchTime.now()
  private let looking = DispatchGroup()
  private let unanswered = Mutex(false)

  /// `answers` returns once the disk has said something of a path, or false when what it said is
  /// that it cannot be reached.
  init(paths: [String], answers: @escaping @Sendable (String) -> Bool) {
    self.paths = paths

    looking.enter()
    DispatchQueue.global(qos: .userInteractive).async { [self] in
      if !paths.allSatisfy(answers) { unanswered.withLock { $0 = true } }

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
