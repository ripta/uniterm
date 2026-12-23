import Foundation

@testable import QuestionsApplet

extension FormClock {
  /// A clock that reads nothing of the machine's. Its default moment is 2026-12-22T03:00:37.5Z,
  /// which is still the evening of the 21st in Los Angeles.
  static func fixed(
    zone: String = "America/Los_Angeles", calendar: Calendar.Identifier = .gregorian,
    locale: String = "en_US", now: TimeInterval = 1_797_908_437.5
  ) -> FormClock {
    let timeZone = TimeZone(identifier: zone)!
    var chosen = Calendar(identifier: calendar)

    chosen.timeZone = timeZone
    chosen.locale = Locale(identifier: locale)

    return FormClock(
      timeZone: timeZone, calendar: chosen, locale: Locale(identifier: locale),
      now: { Date(timeIntervalSince1970: now) })
  }
}
