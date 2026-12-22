import Foundation
import QuestionForm

/// Which day the system shows for each day an answer names.
///
/// Answers use the proleptic Gregorian calendar. Every system calendar with the Gregorian months is
/// Julian before 1582-10-15, in the date picker and in the date formatter alike, and neither offers
/// another. That holds for one that counts its own years too, such as the Buddhist calendar.
///
/// For a user of such a calendar, a day here is the one the system labels with the answer's month
/// and day, in the answer's year as that calendar counts it, so what is shown and what is answered
/// read the same. A user of a calendar with months of its own sees their own, and the answer is the
/// Gregorian date of the very same day.
///
/// Ten labels, 1582-10-05 to 1582-10-14, name no day in the system's calendar, so a default on one
/// of them shows ten days later.
struct PickerDays {
  /// Whether the user's calendar has the Gregorian months and is Julian before the change.
  private let isHybrid: Bool

  /// Asks the calendar how it reads two days of 1500, rather than listing the calendars that make
  /// the Julian switch, so that one the system adds later is covered. Two days, either side of the
  /// Julian leap day, so that no calendar with its own months reads both this way by chance.
  init(_ calendar: Calendar) {
    var utc = calendar
    utc.timeZone = .gmt

    isHybrid = [(3, 1, 2, 20), (7, 1, 6, 21)].allSatisfy { month, day, julianMonth, julianDay in
      let noon =
        CivilDate(year: 1500, month: month, day: day)!.daysSinceEpoch * Self.secondsPerDay + 43_200
      let read = utc.dateComponents(
        [.month, .day], from: Date(timeIntervalSince1970: Double(noon)))

      return read.month == julianMonth && read.day == julianDay
    }
  }

  private static let secondsPerDay: Int64 = 86_400

  /// The first Gregorian day of the system's calendar, and the same day counted as Julian.
  private static let change = CivilDate(year: 1582, month: 10, day: 15)!.daysSinceEpoch
  private static let julianChange = julianCount(year: 1582, month: 10, day: 5)

  /// The day, counted from 1970-01-01, that the system labels as `date`.
  func day(showing date: CivilDate) -> Int64 {
    let day = date.daysSinceEpoch

    guard isHybrid, day < Self.change else { return day }

    return Self.julianCount(year: date.year, month: date.month, day: date.day) - Self.julianChange
      + Self.change
  }

  /// The date an answer names for a day the system shows. Nil when the label is no day of the
  /// answer's calendar, as with 1500-02-29, or when its year is outside 0000 to 9999.
  func date(shownOn day: Int64) -> CivilDate? {
    guard isHybrid, day < Self.change else { return CivilDate(daysSinceEpoch: day) }

    // The Julian calendar repeats every four years, counted here from a year that starts in March.
    let count = day - Self.change + Self.julianChange
    let era = (count >= 0 ? count : count - 1460) / 1461
    let dayOfEra = count - era * 1461
    let yearOfEra = (dayOfEra - dayOfEra / 1460) / 365
    let dayOfYear = dayOfEra - 365 * yearOfEra
    let shiftedMonth = (5 * dayOfYear + 2) / 153
    let dayOfMonth = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
    let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
    let year = yearOfEra + era * 4 + (month <= 2 ? 1 : 0)

    return CivilDate(year: Int(year), month: Int(month), day: Int(dayOfMonth))
  }

  private static func julianCount(year: Int, month: Int, day: Int) -> Int64 {
    let marchYear = Int64(month <= 2 ? year - 1 : year)
    let era = (marchYear >= 0 ? marchYear : marchYear - 3) / 4
    let dayOfYear = Int64((153 * ((month + 9) % 12) + 2) / 5 + day - 1)

    return era * 1461 + (marchYear - era * 4) * 365 + dayOfYear
  }

  /// The instant to give a picker so that it shows the date `instant` has in the zone.
  func pickerInstant(for instant: Int64, in zone: TimeZone) -> Int64 {
    let local = instant + Int64(LocalTime.offset(at: instant, in: zone))

    guard let date = CivilDate(daysSinceEpoch: Self.dayNumber(local)) else { return instant }

    return instant + (day(showing: date) - date.daysSinceEpoch) * Self.secondsPerDay
  }

  /// The instant a picker's value answers, by the date it shows. A label with no day in the
  /// answer's calendar gives the next one that has, with the picker value that shows it.
  func instant(forPicker value: Int64, in zone: TimeZone) -> (instant: Int64, shown: Int64) {
    var shown = value

    while true {
      let day = Self.dayNumber(shown + Int64(LocalTime.offset(at: shown, in: zone)))

      if let date = date(shownOn: day) {
        return (shown + (date.daysSinceEpoch - day) * Self.secondsPerDay, shown)
      }

      // Past the last year there is no later day to find.
      guard day < Self.change else { return (shown, shown) }

      shown += Self.secondsPerDay
    }
  }

  private static func dayNumber(_ local: Int64) -> Int64 {
    local / secondsPerDay - (local % secondsPerDay < 0 ? 1 : 0)
  }
}
