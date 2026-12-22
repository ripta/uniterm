import Foundation

/// A day of the proleptic Gregorian calendar, in years 0000 to 9999. It is the calendar of RFC
/// 3339, whatever calendar the user has set.
public struct CivilDate: Hashable, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int

  /// Nil for a day the calendar does not have.
  public init?(year: Int, month: Int, day: Int) {
    guard (0...9999).contains(year), (1...12).contains(month),
      (1...Self.length(of: month, in: year)).contains(day)
    else { return nil }

    self.year = year
    self.month = month
    self.day = day
  }

  /// The day `days` days after 1970-01-01, or nil outside years 0000 to 9999.
  public init?(daysSinceEpoch days: Int64) {
    // Howard Hinnant's `civil_from_days`, with a year that starts in March.
    let shifted = days + 719_468
    let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
    let dayOfEra = shifted - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shiftedMonth = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
    let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
    let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)

    self.init(year: Int(year), month: Int(month), day: Int(day))
  }

  public var daysSinceEpoch: Int64 {
    let marchYear = Int64(month <= 2 ? year - 1 : year)
    let era = (marchYear >= 0 ? marchYear : marchYear - 399) / 400
    let yearOfEra = marchYear - era * 400
    let dayOfYear = Int64((153 * ((month + 9) % 12) + 2) / 5 + day - 1)
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear

    return era * 146_097 + dayOfEra - 719_468
  }

  /// `YYYY-MM-DD`.
  public var text: String {
    "\(Self.padded(year, 4))-\(Self.padded(month, 2))-\(Self.padded(day, 2))"
  }

  static func padded(_ value: Int, _ width: Int) -> String {
    let digits = String(value)

    return String(repeating: "0", count: max(0, width - digits.count)) + digits
  }

  private static func length(of month: Int, in year: Int) -> Int {
    switch month {
    case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
  }
}

/// An instant as a `date-time` default names it. The fraction of its second stays text, so no
/// digit of it is ever lost to a floating-point number.
public struct FormInstant: Hashable, Sendable {
  /// Whole seconds since 1970-01-01T00:00:00Z.
  public let seconds: Int64

  /// The ASCII digits after the point as written, or nothing.
  public let fraction: String

  public init(seconds: Int64, fraction: String = "") {
    self.seconds = seconds
    self.fraction = fraction
  }

  /// The whole seconds of the instants a default may name, from 0000-01-02T00:00:00Z to
  /// 9999-12-30T23:59:59Z. Each stays in years 0000 to 9999 in every time zone, so a spec reads
  /// the same for every user.
  public static let defaultRange: ClosedRange<Int64> = -62_167_132_800...253_402_214_399
}

/// The `full-date` and `date-time` rules of RFC 3339 section 5.6. Nothing is trimmed, and a space
/// does not stand for the `T`.
public enum RFC3339 {
  public enum Failure: Error, Equatable, Sendable {
    case malformed
    case notADay
    case noOffset
    case leapSecond
  }

  /// The longest offset an instant is written with, in bytes.
  static let offsetBytes = 6

  public static func date(_ text: String) -> Result<CivilDate, Failure> {
    let bytes = Array(text.utf8)

    guard bytes.count == 10 else { return .failure(.malformed) }

    return day(bytes[...])
  }

  /// A `date-time` with the offset it was written with, in seconds east of UTC.
  public static func dateTime(
    _ text: String
  ) -> Result<(instant: FormInstant, offset: Int), Failure> {
    let bytes = Array(text.utf8)

    guard bytes.count >= 19, bytes[10] == UInt8(ascii: "T") || bytes[10] == UInt8(ascii: "t"),
      bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
      let hour = number(bytes[11..<13]), let minute = number(bytes[14..<16]),
      let second = number(bytes[17..<19]), hour < 24, minute < 60, second <= 60
    else { return .failure(.malformed) }

    let date: CivilDate

    switch day(bytes[0..<10]) {
    case .success(let value): date = value
    case .failure(let failure): return .failure(failure)
    }

    var rest = bytes[19...]
    var fraction = ""

    if rest.first == UInt8(ascii: ".") {
      let digits = rest.dropFirst().prefix(while: isDigit)

      guard !digits.isEmpty else { return .failure(.malformed) }

      fraction = String(decoding: digits, as: UTF8.self)
      rest = rest[digits.endIndex...]
    }

    guard !rest.isEmpty else { return .failure(.noOffset) }

    guard let offset = offset(rest) else { return .failure(.malformed) }

    guard second < 60 else { return .failure(.leapSecond) }

    let local = date.daysSinceEpoch * 86_400 + Int64(hour * 3600 + minute * 60 + second)

    return .success((FormInstant(seconds: local - Int64(offset), fraction: fraction), offset))
  }

  private static func day(_ bytes: ArraySlice<UInt8>) -> Result<CivilDate, Failure> {
    let at = bytes.startIndex

    guard bytes[at + 4] == UInt8(ascii: "-"), bytes[at + 7] == UInt8(ascii: "-"),
      let year = number(bytes[at..<(at + 4)]), let month = number(bytes[(at + 5)..<(at + 7)]),
      let day = number(bytes[(at + 8)..<(at + 10)])
    else { return .failure(.malformed) }

    guard let date = CivilDate(year: year, month: month, day: day) else {
      return .failure(.notADay)
    }

    return .success(date)
  }

  /// `Z`, or a sign with `HH:MM`. `-00:00` reads as no offset from UTC.
  private static func offset(_ bytes: ArraySlice<UInt8>) -> Int? {
    let at = bytes.startIndex

    if bytes.count == 1 {
      return bytes[at] == UInt8(ascii: "Z") || bytes[at] == UInt8(ascii: "z") ? 0 : nil
    }

    guard bytes.count == offsetBytes,
      bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-"),
      bytes[at + 3] == UInt8(ascii: ":"), let hour = number(bytes[(at + 1)..<(at + 3)]),
      let minute = number(bytes[(at + 4)..<(at + 6)]), hour < 24, minute < 60
    else { return nil }

    let seconds = hour * 3600 + minute * 60

    return bytes[at] == UInt8(ascii: "-") ? -seconds : seconds
  }

  private static func number(_ bytes: ArraySlice<UInt8>) -> Int? {
    guard bytes.allSatisfy(isDigit) else { return nil }

    return bytes.reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
  }

  private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
}

/// Instants as the wall clock of one time zone shows them, and the answers written from them.
///
/// The only thing asked of the system is the zone's offset at an instant. The rest is integer
/// arithmetic, so no calendar, locale, or formatter of the user's reaches an answer.
public enum LocalTime {
  /// The zone's offset from UTC at an instant, in seconds east.
  public static func offset(at seconds: Int64, in zone: TimeZone) -> Int {
    zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(seconds)))
  }

  /// The instant whose wall clock reads `local`, in seconds since 1970 on that clock. A time the
  /// clock skips or shows twice gives one of the instants beside it.
  public static func instant(local: Int64, in zone: TimeZone) -> Int64 {
    let guess = local - Int64(offset(at: local, in: zone))

    return local - Int64(offset(at: guess, in: zone))
  }

  /// The day the zone's wall clock shows, or nil outside years 0000 to 9999.
  public static func date(at seconds: Int64, in zone: TimeZone) -> CivilDate? {
    CivilDate(daysSinceEpoch: split(seconds + Int64(offset(at: seconds, in: zone))).day)
  }

  /// The answer of an untouched default: its own instant, with its fraction as written, in the
  /// zone's offset. Nil when the zone's clock shows a year outside 0000 to 9999.
  ///
  /// An offset with seconds, from before standard time zones, is rounded to the minute RFC 3339
  /// can write. The wall time moves with it, so the instant stays.
  public static func answer(for instant: FormInstant, in zone: TimeZone) -> String? {
    let written = writtenOffset(offset(at: instant.seconds, in: zone))

    return text(instant.seconds + Int64(written), fraction: instant.fraction, offset: written)
  }

  /// The answer of a picked time: the minute the zone's wall clock shows, with seconds `00`.
  public static func minuteAnswer(at seconds: Int64, in zone: TimeZone) -> String? {
    let offset = offset(at: seconds, in: zone)
    let local = seconds + Int64(offset)

    return text(local - split(local).second % 60, fraction: "", offset: writtenOffset(offset))
  }

  private static func writtenOffset(_ offset: Int) -> Int {
    (offset + (offset < 0 ? -30 : 30)) / 60 * 60
  }

  /// A wall clock reading as a day and the seconds into it.
  private static func split(_ local: Int64) -> (day: Int64, second: Int64) {
    var day = local / 86_400

    if local % 86_400 < 0 { day -= 1 }

    return (day, local - day * 86_400)
  }

  private static func text(_ local: Int64, fraction: String, offset: Int) -> String? {
    let parts = split(local)

    guard let date = CivilDate(daysSinceEpoch: parts.day) else { return nil }

    let second = Int(parts.second)
    let minutes = abs(offset) / 60
    let pad = { CivilDate.padded($0, 2) }

    return "\(date.text)T\(pad(second / 3600)):\(pad(second / 60 % 60)):\(pad(second % 60))"
      + (fraction.isEmpty ? "" : ".\(fraction)")
      + "\(offset < 0 ? "-" : "+")\(pad(minutes / 60)):\(pad(minutes % 60))"
  }
}
