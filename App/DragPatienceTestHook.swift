#if DEBUG
  import Foundation

  /// Raises how long a drag from a File Explorer waits for its files to answer. A UI test sets
  /// `UNITERM_TEST_DRAG_PATIENCE` to the seconds, so that a loaded machine refuses no drag the test
  /// expects to start.
  enum DragPatienceTestHook {
    static func patience(environment: [String: String]) -> TimeInterval? {
      guard let text = environment["UNITERM_TEST_DRAG_PATIENCE"], let seconds = TimeInterval(text),
        seconds.isFinite, seconds >= 0
      else { return nil }

      return seconds
    }
  }
#endif
