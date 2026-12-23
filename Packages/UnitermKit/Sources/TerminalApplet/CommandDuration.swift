/// How a command's duration reads. Times are cut, never rounded, so 59.96 seconds never reads as
/// `60s`.
enum CommandDuration {
  /// The shortest duration that shows at the end of a command's first row.
  static let shortestShown: Duration = .seconds(2)

  /// What the end of a command's first row shows: `4.2s`, `48s`, `1m 12s`, or `1h 03m`. Nil for a
  /// command too quick to be worth the room.
  static func shown(_ duration: Duration) -> String? {
    guard duration >= shortestShown else { return nil }

    let parts = Parts(duration)

    if parts.hours > 0 { return "\(parts.hours)h \(padded(parts.minutes))m" }
    if parts.minutes > 0 { return "\(parts.minutes)m \(padded(parts.seconds))s" }
    if parts.seconds >= 10 { return "\(parts.seconds)s" }

    return "\(parts.seconds).\(parts.tenths)s"
  }

  /// The duration in words, for the stripe's tooltip and its VoiceOver label. It names every
  /// duration, however short.
  static func spoken(_ duration: Duration) -> String {
    guard duration >= .milliseconds(100) else { return "under 0.1 seconds" }

    let parts = Parts(duration)

    if parts.hours > 0 { return "\(count(parts.hours, "hour")) \(count(parts.minutes, "minute"))" }
    if parts.minutes > 0 {
      return "\(count(parts.minutes, "minute")) \(count(parts.seconds, "second"))"
    }
    if parts.seconds >= 10 { return count(parts.seconds, "second") }

    let value = "\(parts.seconds).\(parts.tenths)"

    return value == "1.0" ? "1.0 second" : "\(value) seconds"
  }

  private struct Parts {
    let hours: Int64
    let minutes: Int64
    let seconds: Int64
    let tenths: Int64

    init(_ duration: Duration) {
      let (whole, attoseconds) = duration.components

      hours = whole / 3600
      minutes = whole / 60 % 60
      seconds = whole % 60
      tenths = attoseconds / 100_000_000_000_000_000
    }
  }

  private static func padded(_ value: Int64) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }

  private static func count(_ value: Int64, _ unit: String) -> String {
    value == 1 ? "1 \(unit)" : "\(value) \(unit)s"
  }
}
