import Foundation
import XCTest

@testable import QuestionForm

/// Proves the RFC 3339 reader and the answers written from an instant, by integer arithmetic on the
/// proleptic Gregorian calendar. Expected values are written out, not computed by the code under
/// test. It cannot prove what a picker shows, which the applet's tests hold.
final class CivilTimeTests: XCTestCase {
  private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
  private let utc = TimeZone(identifier: "UTC")!

  private func instant(_ text: String, line: UInt = #line) throws -> FormInstant {
    try RFC3339.dateTime(text).get().instant
  }

  private func dateTimeFailure(_ text: String) -> RFC3339.Failure? {
    if case .failure(let failure) = RFC3339.dateTime(text) { return failure }

    return nil
  }

  func testDatesReadOnlyRealDaysOfTheCalendar() throws {
    for text in ["2026-12-21", "0000-02-29", "2000-02-29", "1500-03-01", "9999-12-31"] {
      XCTAssertEqual(try RFC3339.date(text).get().text, text)
    }

    for text in [
      "1900-02-29", "1500-02-29", "2026-02-30", "2026-13-01", "2026-00-01", "2026-04-31",
    ] {
      XCTAssertEqual(RFC3339.date(text), .failure(.notADay), text)
    }

    for text in [
      "", "2026-1-01", "10000-01-01", "-001-01-01", "2026-12-21 ", " 2026-12-21", "2026/12/21",
      "\u{662}026-12-21", "2026-12-21T00:00:00Z",
    ] {
      XCTAssertEqual(RFC3339.date(text), .failure(.malformed), text)
    }
  }

  func testDateTimesReadAnyOffsetAndAnyFraction() throws {
    // 2026-12-21T12:00:00Z, counted by hand: 20808 days and half a day.
    let noon: Int64 = 1_797_854_400

    for text in [
      "2026-12-21T12:00:00Z", "2026-12-21t12:00:00z", "2026-12-21T17:45:00+05:45",
      "2026-12-21T12:00:00-00:00", "2026-12-21T12:00:00+00:00", "2026-12-22T11:59:00+23:59",
    ] {
      XCTAssertEqual(try instant(text), FormInstant(seconds: noon), text)
    }

    for fraction in ["5", "000", "123456789", "123456789012345678901234567890"] {
      XCTAssertEqual(
        try instant("2026-12-21T12:00:00.\(fraction)Z"),
        FormInstant(seconds: noon, fraction: fraction))
    }
  }

  func testDateTimesRefuseWhatRFC3339DoesNotAllow() {
    XCTAssertEqual(dateTimeFailure("2026-12-21T12:00:00"), .noOffset)
    XCTAssertEqual(dateTimeFailure("2026-12-21T12:00:00.5"), .noOffset)
    XCTAssertEqual(dateTimeFailure("2016-12-31T23:59:60Z"), .leapSecond)
    XCTAssertEqual(dateTimeFailure("2026-02-30T12:00:00Z"), .notADay)

    for text in [
      "2026-12-21T12:00:61Z", "2026-12-21T24:00:00Z", "2026-12-21T12:60:00Z",
      "2026-12-21T12:00:00+24:00", "2026-12-21T12:00:00+05:60", "2026-12-21T12:00:00+0800",
      "2026-12-21 12:00:00Z", "2026-12-21T12:00:00.Z", "2026-12-21T12:00Z",
      "2026-12-21T12:00:00ZZ", "2026-12-21T12:00:00 Z", "2026-12-21",
    ] {
      XCTAssertEqual(dateTimeFailure(text), .malformed, text)
    }
  }

  func testDaysAndDatesRoundTrip() throws {
    XCTAssertEqual(CivilDate(year: 1970, month: 1, day: 1)?.daysSinceEpoch, 0)
    XCTAssertEqual(CivilDate(year: 2026, month: 12, day: 21)?.daysSinceEpoch, 20_808)
    XCTAssertEqual(CivilDate(year: 0, month: 1, day: 1)?.daysSinceEpoch, -719_528)
    XCTAssertEqual(CivilDate(year: 9999, month: 12, day: 31)?.daysSinceEpoch, 2_932_896)
    XCTAssertNil(CivilDate(daysSinceEpoch: -719_529))
    XCTAssertNil(CivilDate(daysSinceEpoch: 2_932_897))

    var previous = try XCTUnwrap(CivilDate(daysSinceEpoch: -719_528))

    for day in Int64(-719_527)...2_932_896 {
      let date = try XCTUnwrap(CivilDate(daysSinceEpoch: day))

      // Each day follows the one before it, and reads back as itself.
      let next =
        date.day == previous.day + 1 && date.month == previous.month && date.year == previous.year
        || date.day == 1
          && (date.month == previous.month + 1 && date.year == previous.year
            || date.month == 1 && previous.month == 12 && date.year == previous.year + 1)

      guard next, date.daysSinceEpoch == day else {
        return XCTFail("day \(day) reads as \(date.text), after \(previous.text)")
      }

      previous = date
    }
  }

  /// Catches an offset taken from another instant than the answer's own, on each side of both
  /// daylight-saving changes, and a fraction that passed through a floating-point number.
  func testAnUntouchedDefaultKeepsItsInstantAndEveryDigit() throws {
    let digits = "123456789012345678901234567890"

    for (input, expected) in [
      ("2026-03-08T09:59:00Z", "2026-03-08T01:59:00-08:00"),
      ("2026-03-08T10:00:00Z", "2026-03-08T03:00:00-07:00"),
      ("2026-11-01T08:30:00Z", "2026-11-01T01:30:00-07:00"),
      ("2026-11-01T09:30:00Z", "2026-11-01T01:30:00-08:00"),
      ("2026-11-01T09:30:15.250Z", "2026-11-01T01:30:15.250-08:00"),
      ("2026-12-21T23:11:07.\(digits)Z", "2026-12-21T15:11:07.\(digits)-08:00"),
      ("2026-12-21T23:11:07.000z", "2026-12-21T15:11:07.000-08:00"),
      ("2027-01-01T00:30:00+09:00", "2026-12-31T07:30:00-08:00"),
    ] {
      XCTAssertEqual(LocalTime.answer(for: try instant(input), in: losAngeles), expected, input)
    }

    let noon = try instant("2026-06-15T12:00:00Z")

    for (zone, expected) in [
      ("UTC", "2026-06-15T12:00:00+00:00"),
      ("Asia/Kathmandu", "2026-06-15T17:45:00+05:45"),
      ("America/St_Johns", "2026-06-15T09:30:00-02:30"),
      ("Australia/Lord_Howe", "2026-06-15T22:30:00+10:30"),
    ] {
      XCTAssertEqual(
        LocalTime.answer(for: noon, in: try XCTUnwrap(TimeZone(identifier: zone))), expected, zone)
    }
  }

  /// Local mean time has an offset with seconds, which RFC 3339 cannot write. The answer rounds the
  /// offset to the minute and keeps the instant.
  func testAnOffsetWithSecondsRoundsToTheMinuteAndKeepsTheInstant() throws {
    let early = try instant("1800-01-01T12:00:00Z")
    let answer = try XCTUnwrap(LocalTime.answer(for: early, in: losAngeles))

    XCTAssertEqual(answer, "1800-01-01T04:07:00-07:53")
    XCTAssertEqual(try instant(answer), early)
  }

  func testAPickedTimeAnswersItsMinute() throws {
    for (input, expected) in [
      ("2026-12-21T23:11:59.999Z", "2026-12-21T15:11:00-08:00"),
      ("2026-03-08T09:59:30Z", "2026-03-08T01:59:00-08:00"),
      ("2026-03-08T10:00:30Z", "2026-03-08T03:00:00-07:00"),
      ("2026-11-01T08:30:30Z", "2026-11-01T01:30:00-07:00"),
      ("2026-11-01T09:30:30Z", "2026-11-01T01:30:00-08:00"),
    ] {
      XCTAssertEqual(
        LocalTime.minuteAnswer(at: try instant(input).seconds, in: losAngeles), expected, input)
    }
  }

  /// Catches a default range that reaches a year some zone cannot write, or an answer that wraps
  /// into another year.
  func testEveryZoneWritesEveryDefaultInTheRange() throws {
    let edges = [FormInstant.defaultRange.lowerBound, FormInstant.defaultRange.upperBound]

    XCTAssertEqual(edges[0], try instant("0000-01-02T00:00:00Z").seconds)
    XCTAssertEqual(edges[1], try instant("9999-12-30T23:59:59Z").seconds)

    for zone in ["UTC", "America/Los_Angeles", "Pacific/Kiritimati", "Pacific/Pago_Pago"] {
      for edge in edges {
        XCTAssertNotNil(
          LocalTime.answer(
            for: FormInstant(seconds: edge), in: try XCTUnwrap(TimeZone(identifier: zone))),
          "\(zone) \(edge)")
      }
    }

    let last = try instant("9999-12-31T23:59:59Z")

    XCTAssertNil(
      LocalTime.answer(
        for: last, in: try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))))
    XCTAssertEqual(LocalTime.answer(for: last, in: utc), "9999-12-31T23:59:59+00:00")
  }
}
