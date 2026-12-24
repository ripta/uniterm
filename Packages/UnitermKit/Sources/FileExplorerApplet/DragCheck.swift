import Darwin
import Foundation
import Synchronization

/// The places for drag checks still out, shared by every explorer pane in the app.
///
/// A check on a mount that does not answer holds its thread until the mount does, after its tab or
/// pane has closed too. The threads come from the pool the whole app draws on, so a check keeps its
/// place until it returns, and with no place left none starts. Nor does a second check of the same
/// paths, from any tab, while the first is out.
final class DragCheckSlots: Sendable {
  static let limit = 4
  static let app = DragCheckSlots()

  private let out = Mutex<[DragCheck]>([])

  /// The look at `paths` that is still out, or else a new one. Nil, with nothing started, when
  /// there is none of these paths out and no place is left.
  func look(at paths: [String], answers: @escaping @Sendable (String) -> Bool) -> DragCheck? {
    out.withLock { out in
      // Compared by their bytes, since a volume may hold two names that differ only in form.
      let same = out.first { check in
        check.paths.elementsEqual(paths) { $0.utf8.elementsEqual($1.utf8) }
      }

      if let same { return same }

      guard out.count < Self.limit else { return nil }

      let check = DragCheck(paths: paths, slots: self, answers: answers)
      out.append(check)

      return check
    }
  }

  func giveBack(_ check: DragCheck) {
    out.withLock { $0.removeAll { $0 === check } }
  }
}

/// A look, off the main thread, at whether the files a drag would carry still answer. AppKit asks
/// the disk about each as the drag starts, on the main thread, and a mount that stopped answering
/// would hold the whole app there.
///
/// A look that never returns keeps its thread. `DragCheckSlots` makes every look, so one still out
/// is not started again.
final class DragCheck: Sendable {
  private static let queue = DispatchQueue(
    label: "uniterm.file-explorer.drag-check", qos: .userInteractive, attributes: .concurrent)

  let paths: [String]

  private let started = DispatchTime.now()
  private let looking = DispatchGroup()
  private let unanswered = Mutex(false)

  /// `answers` returns once the disk has said something of a path, or false when what it said is
  /// that it cannot be reached.
  fileprivate init(
    paths: [String], slots: DragCheckSlots, answers: @escaping @Sendable (String) -> Bool
  ) {
    self.paths = paths

    looking.enter()
    Self.queue.async { [self] in
      if !paths.allSatisfy(answers) { unanswered.withLock { $0 = true } }

      slots.giveBack(self)
      looking.leave()
    }
  }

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
