import Foundation

/// Whether a link navigation follows a real click, which only the view can see.
///
/// WebKit reports a script's `a.click()` as a followed link, so the navigation type cannot tell a
/// person from a page. The web view notes a real mouse-up here instead. The first link decision
/// within a short bound after it takes the note, and a note is used once. A navigation with no
/// note is a page's own, and a page never opens another app.
///
/// A key press that activates a focused link leaves no note, so it counts as a page's own.
public struct LinkGesture: Sendable, Equatable {
  /// How long a mouse-up stays good. WebKit decides a click's navigation within milliseconds, so
  /// a second is slack for a busy machine, and short enough that a page cannot wait it out.
  public static let bound: TimeInterval = 1

  /// What a decision found. A decision with no note and one whose note was too old both count as
  /// a page's own, but they point at different causes when a user's click is refused: a note
  /// another decision spent, or a decision that came late.
  public enum Verdict: Equatable, Sendable {
    case noNote

    /// The note's age in seconds, within the bound.
    case onTime(TimeInterval)

    /// The note's age in seconds, past the bound or from the future.
    case late(TimeInterval)

    public var counts: Bool {
      if case .onTime = self { return true }

      return false
    }
  }

  private var lastMouseUp: Date?

  public init() {}

  public mutating func noteMouseUp(at now: Date) {
    lastMouseUp = now
  }

  /// True when a mouse-up came within the bound before `now`. Either way the note is gone, so the
  /// next decision needs a click of its own. A note from the future, as when the clock stepped
  /// back, never counts.
  public mutating func consume(at now: Date) -> Bool {
    take(at: now).counts
  }

  /// Spends the note as `consume` does, and says what the decision found.
  public mutating func take(at now: Date) -> Verdict {
    defer { lastMouseUp = nil }

    guard let lastMouseUp else { return .noNote }

    let age = now.timeIntervalSince(lastMouseUp)

    return age >= 0 && age <= Self.bound ? .onTime(age) : .late(age)
  }
}
