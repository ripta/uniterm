import AppletKit

/// What the browser tells a controller when a change of control ended something the controller held.
///
/// Every change of the pane's control takes its own number in the events' numbering. A controller
/// that holds a cursor, a waiter, or a handle from before the change is refused with a reason that
/// names the change and its number. The reason uses the error kind the refusal used before, so no
/// command schema changes.
enum ChangeOfControl {
  /// The reason a held item ended with the change. `what` names the item in lowercase, such as
  /// "its events".
  static func reason(_ number: UInt64, ended what: String) -> String {
    "the pane's control changed (change of control \(number)), so \(what) ended"
  }

  /// The refusal for a stale `next-events` cursor. The controller reads the number with a call that
  /// has no cursor, and continues from it.
  static func staleCursor(_ cursor: UInt64, change number: UInt64) -> AppletCommandError {
    AppletCommandError(
      .ended,
      "the cursor \(cursor) is from before the change of control \(number), so its events ended. "
        + "Call next-events with no cursor to read the change's number and start again")
  }

  static func ended(_ number: UInt64, _ what: String) -> AppletCommandError {
    AppletCommandError(.ended, reason(number, ended: what))
  }
}
