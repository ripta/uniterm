import Foundation

/// The time a form's date questions read. It is taken when the form opens and holds for as long as
/// the form does, so a change of time zone never moves what a field already shows.
struct FormClock {
  let timeZone: TimeZone

  /// The calendar and locale the user sees dates in. Neither reaches an answer.
  let calendar: Calendar
  let locale: Locale
  let now: @MainActor () -> Date
}
