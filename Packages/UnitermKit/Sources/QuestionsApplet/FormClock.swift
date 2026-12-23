import Foundation

/// The time a form's date questions read. The time zone, calendar, and locale are taken when the form
/// opens and hold for as long as the form does, so a change of time zone never moves what a field
/// already shows.
///
/// `now` is not fixed. It is read each time the user presses Choose.
struct FormClock {
  let timeZone: TimeZone

  /// The calendar and locale the user sees dates in. Neither reaches an answer.
  let calendar: Calendar
  let locale: Locale
  let now: @MainActor () -> Date
}
