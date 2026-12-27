import Foundation

/// The clock, calendar, and time zone the Modified column reads. A test sets them.
struct ExplorerTimes: Sendable {
  var now: @Sendable () -> Date
  var calendar: @Sendable () -> Calendar
  var timeZone: @Sendable () -> TimeZone

  static let system = ExplorerTimes(
    now: { Date() }, calendar: { .autoupdatingCurrent }, timeZone: { .autoupdatingCurrent })
}

/// The text of the Modified column. It holds its formatters, and is made again when the system's
/// day, clock, or time zone changes.
///
/// An entry changed today shows its time. One changed on any other day shows its date, a later day
/// included, since a time alone would read as today.
struct ModifiedText {
  private let times: ExplorerTimes
  private let calendar: Calendar
  private let time: DateFormatter
  private let date: DateFormatter
  private let both: DateFormatter

  init(times: ExplorerTimes) {
    let zone = times.timeZone()
    var calendar = times.calendar()
    calendar.timeZone = zone

    func formatter(_ format: String) -> DateFormatter {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.calendar = Calendar(identifier: .gregorian)
      formatter.timeZone = zone
      formatter.dateFormat = format

      return formatter
    }

    self.times = times
    self.calendar = calendar
    time = formatter("HH:mm:ss")
    date = formatter("yyyy-MM-dd")
    both = formatter("yyyy-MM-dd HH:mm:ss")
  }

  func short(_ modified: Double) -> String {
    let changed = Date(timeIntervalSince1970: modified)

    return calendar.isDate(changed, inSameDayAs: times.now())
      ? time.string(from: changed) : date.string(from: changed)
  }

  func full(_ modified: Double) -> String {
    both.string(from: Date(timeIntervalSince1970: modified))
  }
}

/// Tells a pane that what "today" means may have moved: at midnight, after a sleep that passed it,
/// and when the user sets the clock or the time zone.
final class TimeChangeObserver {
  /// Starts telling `handler`, and stops once the returned object is released.
  typealias Subscribe = @MainActor (_ handler: @escaping @MainActor () -> Void) -> AnyObject

  static let system: Subscribe = { TimeChangeObserver(handler: $0) }

  private let tokens: [any NSObjectProtocol]

  private init(handler: @escaping @MainActor () -> Void) {
    let names: [Notification.Name] = [
      .NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
    ]

    tokens = names.map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { handler() }
      }
    }
  }

  deinit {
    for token in tokens { NotificationCenter.default.removeObserver(token) }
  }
}
