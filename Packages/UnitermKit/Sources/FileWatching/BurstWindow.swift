/// When a burst of change notes is due.
///
/// A burst is due once its notes have been quiet for `settle` seconds, so its last note is always
/// covered. One that never goes quiet, such as a file a program rewrites all the time, is due
/// `ceiling` seconds after its first note.
struct BurstWindow: Sendable {
  private let settle: Double
  private let ceiling: Double
  private var first: Double?

  /// The ceiling is raised to the settle time when it is lower, since a burst cannot be due before
  /// the quiet it waits for.
  init(settle: Double, ceiling: Double) {
    self.settle = settle
    self.ceiling = max(ceiling, settle)
  }

  var isOpen: Bool { first != nil }

  /// Takes a note made at `now`, and returns the time the burst is due.
  mutating func note(at now: Double) -> Double {
    let first = first ?? now
    self.first = first

    return min(now + settle, first + ceiling)
  }

  /// Ends the burst, so the next note opens another.
  mutating func close() {
    first = nil
  }
}
