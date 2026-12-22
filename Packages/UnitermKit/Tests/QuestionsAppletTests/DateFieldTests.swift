import AppKit
import QuestionForm
import ScriptWire
import XCTest

@testable import QuestionsApplet

/// Proves the date widgets: what they answer, what they show beside it, and what Return, Escape,
/// and a press do with the picker holding the keyboard. The clock is injected, so nothing here
/// reads the machine's zone, calendar, locale, or time. It cannot prove how the picker looks, or
/// the Tab order in the running app, which the UI tests hold.
@MainActor
final class DateFieldTests: XCTestCase {
  private func question(_ body: String) throws -> FormSpec {
    try FormSpecReader.decode(
      Data(#"{"items": [{"id": "q", "text": "Q?", \#(body)}]}"#.utf8))
  }

  private func widget(
    _ body: String, clock: FormClock = .fixed()
  ) throws -> (FieldWidget, FormSpec) {
    let spec = try question(body)
    let widget = FieldWidget.make(
      spec.questions[0], styler: FormStyler(palette: .latte), clock: clock)

    return (widget, spec)
  }

  private func find<T: NSView>(_ type: T.Type, _ identifier: String, in view: NSView) -> T? {
    if let match = view as? T, view.accessibilityIdentifier() == identifier { return match }

    for subview in view.subviews {
      if let found = find(type, identifier, in: subview) { return found }
    }

    return nil
  }

  private func picker(_ widget: FieldWidget) throws -> NSDatePicker {
    try XCTUnwrap(find(NSDatePicker.self, "question-q", in: widget.root))
  }

  private func button(_ identifier: String, _ widget: FieldWidget) throws -> NSButton {
    try XCTUnwrap(find(NSButton.self, identifier, in: widget.root))
  }

  private func record(_ widget: FieldWidget) -> () -> [FormAnswer] {
    var all: [FormAnswer] = []

    widget.onChange = { all.append($0) }

    return { all }
  }

  private func seconds(_ text: String) throws -> Date {
    Date(timeIntervalSince1970: Double(try RFC3339.dateTime(text).get().instant.seconds))
  }

  /// Sets the picker and sends its action, as an edit of a field does.
  private func pick(_ picker: NSDatePicker, _ text: String) throws {
    picker.dateValue = try seconds(text)
    picker.sendAction(picker.action, to: picker.target)
  }

  /// The day the system's own calendar gives what the picker holds, as the picker draws it.
  private func shown(_ picker: NSDatePicker) throws -> String {
    var calendar = try XCTUnwrap(picker.calendar)

    calendar.timeZone = try XCTUnwrap(picker.timeZone)

    let parts = calendar.dateComponents(
      [.year, .month, .day, .hour, .minute], from: picker.dateValue)

    return String(
      format: "%04d-%02d-%02d %02d:%02d", parts.year!, parts.month!, parts.day!, parts.hour!,
      parts.minute!)
  }

  private func window(_ view: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: true)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(view)

    return window
  }

  private func press(_ code: UInt16, _ characters: String, in window: NSWindow) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))

    window.sendEvent(event)
  }

  // MARK: No date

  func testAnOptionalQuestionWithNoDefaultStartsWithNoDate() throws {
    for type in ["date", "date-time"] {
      let (widget, _) = try widget(#""type": "\#(type)""#)
      let answers = record(widget)
      let choose = try button("question-q-set", widget)
      let state = try XCTUnwrap(find(NSTextField.self, "question-q-state", in: widget.root))

      XCTAssertTrue(try picker(widget).isHidden, type)
      XCTAssertTrue(try button("question-q-clear", widget).isHidden, type)
      XCTAssertFalse(choose.isHidden, type)
      XCTAssertFalse(state.isHidden, type)
      XCTAssertEqual(state.stringValue, "No date", type)
      XCTAssertEqual(state.accessibilityLabel(), "No date for Q?", type)
      XCTAssertEqual(
        choose.accessibilityLabel(),
        type == "date" ? "Choose date for Q?" : "Choose date and time for Q?")
      XCTAssertIdentical(widget.focusTarget, choose, type)
      XCTAssertEqual(answers(), [], type)
    }
  }

  /// The clock reads 37.5 seconds past the minute in the evening of the 21st in Los Angeles.
  func testChooseAnswersTodayAtOnceAndClearTakesItBack() throws {
    for (type, answer) in [
      ("date", "2026-12-21"), ("date-time", "2026-12-21T19:00:00-08:00"),
    ] {
      let (widget, _) = try widget(#""type": "\#(type)""#)
      let answers = record(widget)
      let window = window(widget.root)

      defer { window.close() }

      try button("question-q-set", widget).performClick(nil)

      let picker = try picker(widget)
      let clear = try button("question-q-clear", widget)

      XCTAssertEqual(answers(), [.text(answer)], type)
      XCTAssertFalse(picker.isHidden, type)
      XCTAssertFalse(clear.isHidden, type)
      XCTAssertEqual(clear.accessibilityLabel(), "Clear Q?", type)
      XCTAssertIdentical(window.firstResponder, picker, type)

      clear.performClick(nil)

      XCTAssertEqual(answers().last, .unanswered, type)
      XCTAssertTrue(picker.isHidden, type)
      XCTAssertIdentical(window.firstResponder, try button("question-q-set", widget), type)
    }
  }

  func testARequiredQuestionHasNoClearAndStartsUnanswered() throws {
    let (widget, spec) = try widget(#""type": "date", "required": true"#)
    let session = FormSession(spec: spec, timeZone: FormClock.fixed().timeZone)

    XCTAssertEqual(session.answer(for: "q"), .unanswered)
    XCTAssertFalse(session.isValid)

    try button("question-q-set", widget).performClick(nil)

    XCTAssertTrue(try button("question-q-clear", widget).isHidden)
  }

  // MARK: Defaults and edits

  /// Catches a widget that reports a default it only shows, which would round the script's own
  /// seconds and fraction away.
  func testAnUntouchedDefaultReportsNothingAndAnEditAnswersToTheMinute() throws {
    let (widget, _) = try widget(
      #""type": "date-time", "default": "2026-12-21T23:11:07.25Z""#)
    let answers = record(widget)
    let window = window(widget.root)
    let picker = try picker(widget)

    defer { window.close() }

    XCTAssertFalse(picker.isHidden)
    XCTAssertEqual(try shown(picker), "2026-12-21 15:11")
    XCTAssertTrue(window.makeFirstResponder(picker))

    widget.commitPendingEdit()

    XCTAssertEqual(answers(), [], "taking a pending edit reported one that was not there")

    picker.sendAction(picker.action, to: picker.target)

    XCTAssertEqual(answers(), [.text("2026-12-21T15:11:00-08:00")])
  }

  func testADateDefaultShowsItsOwnDayInAnyZone() throws {
    for zone in ["America/Los_Angeles", "Pacific/Kiritimati", "Pacific/Pago_Pago"] {
      let (widget, _) = try widget(
        #""type": "date", "default": "2026-12-21""#, clock: .fixed(zone: zone))

      XCTAssertEqual(try shown(picker(widget)).prefix(10), "2026-12-21", zone)
    }
  }

  /// Catches a date picker that runs in the form's zone, where a day the zone skipped shows as the
  /// next one while the answer and the resolved tab name the day itself.
  func testADayTheZoneSkippedShowsAsItself() throws {
    let (widget, _) = try widget(
      #""type": "date", "default": "2011-12-30""#, clock: .fixed(zone: "Pacific/Apia"))
    let answers = record(widget)
    let picker = try picker(widget)

    XCTAssertEqual(try shown(picker).prefix(10), "2011-12-30")

    picker.sendAction(picker.action, to: picker.target)

    XCTAssertEqual(answers(), [.text("2011-12-30")])
  }

  /// A date names a day in no zone, so no daylight-saving change moves it.
  func testADateIsTheSameDayOnEachSideOfAZonesClockChange() throws {
    for zone in [
      "America/Los_Angeles", "Pacific/Kiritimati", "Pacific/Pago_Pago", "Pacific/Apia", "UTC",
    ] {
      for date in [
        "2011-12-29", "2011-12-30", "2011-12-31", "2026-03-07", "2026-03-08", "2026-03-09",
        "2026-04-04", "2026-04-05", "2026-09-26", "2026-09-27", "2026-10-31", "2026-11-01",
        "2026-11-02",
      ] {
        let (widget, _) = try widget(
          #""type": "date", "default": "\#(date)""#, clock: .fixed(zone: zone))
        let answers = record(widget)
        let picker = try picker(widget)

        XCTAssertEqual(try shown(picker).prefix(10), date[...], "\(zone) \(date)")

        picker.sendAction(picker.action, to: picker.target)

        XCTAssertEqual(answers(), [.text(date)], "\(zone) \(date)")
      }
    }
  }

  private func arrow(_ code: UInt16, in window: NSWindow) throws {
    let characters = [123: "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}"]

    try press(code, try XCTUnwrap(characters[Int(code)]), in: window)
  }

  /// Catches the time a picker gives for an hour the clock skips changing from what the proposal
  /// says: the time an hour later when stepped up or typed, and the hour before when stepped down.
  func testATimeTheClockSkipsBecomesATimeBesideIt() throws {
    for (start, key, characters, answer) in [
      ("2026-03-08T09:30:00Z", 126, "\u{F700}", "2026-03-08T03:30:00-07:00"),
      ("2026-03-08T09:30:00Z", 19, "2", "2026-03-08T03:30:00-07:00"),
      ("2026-03-08T10:30:00Z", 125, "\u{F701}", "2026-03-08T01:30:00-08:00"),
    ] {
      let (widget, _) = try widget(#""type": "date-time", "default": "\#(start)""#)
      let answers = record(widget)
      let window = window(widget.root)

      defer { window.close() }

      XCTAssertTrue(window.makeFirstResponder(try picker(widget)))

      // From the month, past the day and the year, to the hour.
      for _ in 0..<3 { try arrow(124, in: window) }

      try press(UInt16(key), characters, in: window)
      widget.commitPendingEdit()

      XCTAssertEqual(answers().last, .text(answer), "\(start) \(key)")
    }
  }

  /// Types into the year field of an `en_US` date picker.
  private func typeYear(_ year: String, in window: NSWindow) throws {
    let codes: [Character: UInt16] = [
      "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25,
    ]

    for _ in 0..<2 { try arrow(124, in: window) }

    for digit in year { try press(try XCTUnwrap(codes[digit]), String(digit), in: window) }
  }

  /// Catches a year field that looks stuck. A year-0000 default puts the picker before the common
  /// era without showing it, where a typed year is one before that era and is refused.
  func testAYearTypedIntoAYearZeroDefaultIsThatYear() throws {
    for (typed, answer) in [("2026", "2026-06-15"), ("1999", "1999-06-15"), ("7", "0007-06-15")] {
      let (widget, _) = try widget(
        #""type": "date", "default": "0000-06-15""#, clock: .fixed(zone: "UTC"))
      let answers = record(widget)
      let window = window(widget.root)

      defer { window.close() }

      XCTAssertTrue(window.makeFirstResponder(try picker(widget)))

      try typeYear(typed, in: window)
      widget.commitPendingEdit()

      XCTAssertEqual(answers().last, .text(answer), typed)
    }
  }

  func testAYearTypedIntoAYearZeroDateTimeDefaultKeepsItsTime() throws {
    let (widget, _) = try widget(
      #""type": "date-time", "default": "0000-06-15T12:34:00Z""#, clock: .fixed(zone: "UTC"))
    let answers = record(widget)
    let window = window(widget.root)

    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(try picker(widget)))

    try typeYear("2026", in: window)
    widget.commitPendingEdit()

    XCTAssertEqual(answers().last, .text("2026-06-15T12:34:00+00:00"))
  }

  /// Only a typed year moves to the common era. A step below year 0000 stays where it was, and an
  /// edit of another field stays in year 0000.
  func testAYearZeroDefaultStaysInItsYearUnlessAYearIsTyped() throws {
    let (widget, _) = try widget(
      #""type": "date", "default": "0000-06-15""#, clock: .fixed(zone: "UTC"))
    let answers = record(widget)
    let window = window(widget.root)
    let picker = try picker(widget)

    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(picker))

    // The month, one up.
    try arrow(126, in: window)

    XCTAssertEqual(answers().last, .text("0000-07-15"))

    for _ in 0..<2 { try arrow(124, in: window) }

    try arrow(125, in: window)

    XCTAssertEqual(try shown(picker).prefix(10), "0001-07-15")
    XCTAssertEqual(
      answers().last, .text("0000-07-15"), "a step below year 0000 moved to the common era")
  }

  /// Catches an offset taken from another instant than the picked one.
  func testAPickedTimeOnEachSideOfADaylightSavingChangeHasItsOwnOffset() throws {
    let (widget, _) = try widget(#""type": "date-time", "default": "2026-01-01T00:00:00Z""#)
    let answers = record(widget)
    let picker = try picker(widget)

    for (instant, answer) in [
      ("2026-03-08T09:59:00Z", "2026-03-08T01:59:00-08:00"),
      ("2026-03-08T10:00:00Z", "2026-03-08T03:00:00-07:00"),
      ("2026-11-01T08:30:00Z", "2026-11-01T01:30:00-07:00"),
      ("2026-11-01T09:30:00Z", "2026-11-01T01:30:00-08:00"),
    ] {
      try pick(picker, instant)

      XCTAssertEqual(answers().last, .text(answer), instant)
    }
  }

  func testAYearOutsideTheRangeCannotBePicked() throws {
    let (widget, _) = try widget(
      #""type": "date", "default": "2026-12-21""#, clock: .fixed(zone: "UTC"))
    let answers = record(widget)
    let picker = try picker(widget)

    for (value, answer) in [(1e12, "9999-12-31"), (-1e12, "0001-01-01")] {
      picker.dateValue = Date(timeIntervalSince1970: value)
      picker.sendAction(picker.action, to: picker.target)

      XCTAssertEqual(answers().last, .text(answer))
    }
  }

  // MARK: Before 1582

  /// Catches a date before the Gregorian change that the picker shows as one day and the script
  /// receives as another. The system's calendar is Julian there.
  func testADateBeforeTheGregorianChangeIsShownAndAnsweredAsTheSameDay() throws {
    for calendar in [Calendar.Identifier.gregorian, .iso8601] {
      let (widget, _) = try widget(
        #""type": "date", "default": "1500-03-01""#,
        clock: .fixed(zone: "UTC", calendar: calendar))
      let answers = record(widget)
      let picker = try picker(widget)

      XCTAssertEqual(try shown(picker).prefix(10), "1500-03-01", "\(calendar)")

      picker.dateValue = picker.dateValue.addingTimeInterval(86_400)
      picker.sendAction(picker.action, to: picker.target)

      XCTAssertEqual(answers().last, .text("1500-03-02"), "\(calendar)")
      XCTAssertEqual(try shown(picker).prefix(10), "1500-03-02", "\(calendar)")
    }
  }

  func testADateTimeBeforeTheGregorianChangeShowsTheDayItsDefaultNames() throws {
    let (widget, _) = try widget(
      #""type": "date-time", "default": "1500-03-01T12:34:00Z""#, clock: .fixed(zone: "UTC"))
    let answers = record(widget)
    let picker = try picker(widget)

    XCTAssertEqual(try shown(picker), "1500-03-01 12:34")

    picker.sendAction(picker.action, to: picker.target)

    XCTAssertEqual(answers(), [.text("1500-03-01T12:34:00+00:00")])
  }

  /// The system's calendar has a 29 February 1500, and the answer's does not.
  func testAJulianLeapDayMovesToTheNextDayInThePickerToo() throws {
    let (widget, _) = try widget(
      #""type": "date", "default": "1500-03-01""#, clock: .fixed(zone: "UTC"))
    let answers = record(widget)
    let picker = try picker(widget)

    picker.dateValue = picker.dateValue.addingTimeInterval(-86_400)

    XCTAssertEqual(try shown(picker).prefix(10), "1500-02-29")

    picker.sendAction(picker.action, to: picker.target)

    XCTAssertEqual(answers().last, .text("1500-03-01"))
    XCTAssertEqual(try shown(picker).prefix(10), "1500-03-01")
  }

  /// Checks the Julian arithmetic against the system's calendar, which is what the picker draws.
  func testEveryShownDayMatchesTheSystemsCalendar() throws {
    var calendar = Calendar(identifier: .gregorian)

    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))

    let days = PickerDays(calendar)
    let first = try XCTUnwrap(CivilDate(year: 1, month: 1, day: 1)).daysSinceEpoch
    let last = try XCTUnwrap(CivilDate(year: 1700, month: 1, day: 1)).daysSinceEpoch

    for day in stride(from: first, through: last, by: 13) {
      let date = try XCTUnwrap(CivilDate(daysSinceEpoch: day))

      // Ten labels name no day in the system's calendar.
      if date.year == 1582, date.month == 10, (5...14).contains(date.day) { continue }

      let shownDay = days.day(showing: date)
      let parts = calendar.dateComponents(
        [.year, .month, .day],
        from: Date(timeIntervalSince1970: Double(shownDay * 86_400 + 43_200)))

      XCTAssertEqual(
        [parts.year, parts.month, parts.day], [date.year, date.month, date.day], date.text)
      XCTAssertEqual(days.date(shownOn: shownDay), date, date.text)
    }
  }

  /// Catches a calendar that counts its own years but is Julian before the change too, whose user
  /// would read one day in the picker and the tab while the script received another.
  func testACalendarWithItsOwnYearsShowsTheAnswersMonthAndDayBeforeTheChange() throws {
    for calendar in [Calendar.Identifier.buddhist, .japanese, .republicOfChina] {
      let (widget, _) = try widget(
        #""type": "date", "default": "1500-03-01""#,
        clock: .fixed(zone: "UTC", calendar: calendar))
      let answers = record(widget)
      let picker = try picker(widget)

      XCTAssertEqual(try shown(picker).suffix(11).prefix(5), "03-01", "\(calendar)")

      picker.dateValue = picker.dateValue.addingTimeInterval(86_400)
      picker.sendAction(picker.action, to: picker.target)

      XCTAssertEqual(answers().last, .text("1500-03-02"), "\(calendar)")
      XCTAssertEqual(try shown(picker).suffix(11).prefix(5), "03-02", "\(calendar)")

      let tab = try words("1500-03-01", "date", calendar: calendar)

      XCTAssertTrue(tab.contains("Mar 1,"), "\(calendar): \(tab)")
    }
  }

  /// Every calendar Foundation names, with those a later macOS added.
  private var everyCalendar: [Calendar.Identifier] {
    var all: [Calendar.Identifier] = [
      .gregorian, .buddhist, .chinese, .coptic, .ethiopicAmeteMihret, .ethiopicAmeteAlem, .hebrew,
      .iso8601, .indian, .islamic, .islamicCivil, .japanese, .persian, .republicOfChina,
      .islamicTabular, .islamicUmmAlQura,
    ]

    if #available(macOS 26, *) {
      all += [
        .bangla, .gujarati, .kannada, .malayalam, .marathi, .odia, .tamil, .telugu, .vikram, .dangi,
        .vietnamese,
      ]
    }

    return all
  }

  /// Why a calendar's months and days cannot be compared with an answer's, or nil when they can.
  private func reasonNotComparable(_ calendar: Calendar.Identifier) -> String? {
    switch calendar {
    case .gregorian, .iso8601, .buddhist, .japanese, .republicOfChina: return nil
    case .chinese, .dangi, .vietnamese, .hebrew, .gujarati, .kannada, .marathi, .telugu, .vikram:
      return "lunisolar, with leap months"
    case .islamic, .islamicCivil, .islamicTabular, .islamicUmmAlQura: return "lunar"
    case .coptic, .ethiopicAmeteMihret: return "solar, with thirteen months of its own"
    case .indian, .persian, .bangla, .malayalam, .odia, .tamil:
      return "solar, with months of its own"
    // Its name promises thirteen months, and macOS 27 reads it as Gregorian. Either is right here,
    // by what the system reads today.
    case .ethiopicAmeteAlem:
      return reads(calendar, "2026-12-21") == "12-21" ? nil : "solar, with thirteen months"
    // A calendar the SDK adds warns here, and belongs in the list above too.
    @unknown default: return nil
    }
  }

  /// The month and day a calendar gives noon of a proleptic Gregorian day.
  private func reads(_ identifier: Calendar.Identifier, _ text: String) -> String {
    var calendar = Calendar(identifier: identifier)

    calendar.timeZone = TimeZone(identifier: "UTC")!

    let day = try! RFC3339.date(text).get().daysSinceEpoch
    let parts = calendar.dateComponents(
      [.month, .day], from: Date(timeIntervalSince1970: Double(day * 86_400 + 43_200)))

    return String(format: "%02d-%02d", parts.month!, parts.day!)
  }

  /// Catches a calendar, one added later included, that shows another month or day than the
  /// answer names, and one wrongly listed as not comparable.
  func testEveryCalendarShowsTheAnswersMonthAndDayOrIsNamedAsUnableTo() throws {
    let dates = [
      "0001-03-01", "0100-01-10", "0900-12-31", "1500-03-01", "1582-10-04", "1582-10-15",
      "1600-02-29", "1900-03-01", "2026-12-21", "2027-03-15",
    ]

    for identifier in everyCalendar {
      var utc = Calendar(identifier: identifier)

      utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))

      if let reason = reasonNotComparable(identifier) {
        XCTAssertNotEqual(
          reads(identifier, "2026-12-21"), "12-21",
          "\(identifier) is listed as \(reason), and reads as the answer does")

        continue
      }

      let days = PickerDays(utc)

      for text in dates {
        let date = try RFC3339.date(text).get()
        let parts = utc.dateComponents(
          [.month, .day],
          from: Date(timeIntervalSince1970: Double(days.day(showing: date) * 86_400 + 43_200)))

        XCTAssertEqual(
          [parts.month, parts.day], [date.month, date.day], "\(identifier) \(text)")
        XCTAssertEqual(days.date(shownOn: days.day(showing: date)), date, "\(identifier) \(text)")
      }
    }
  }

  /// A user of a calendar with months of its own sees their own, and the answer is the Gregorian
  /// date of the very same day, on both sides of the change.
  func testACalendarWithItsOwnMonthsAnswersTheGregorianDateOfTheSameDay() throws {
    for calendar in [Calendar.Identifier.islamicUmmAlQura, .hebrew, .persian] {
      let (widget, _) = try widget(
        #""type": "date", "default": "2026-12-21""#,
        clock: .fixed(zone: "UTC", calendar: calendar, locale: "th_TH"))
      let answers = record(widget)
      let picker = try picker(widget)

      XCTAssertEqual(picker.calendar?.identifier, calendar)

      for date in ["0900-12-31", "1500-03-01", "1582-10-10", "2027-01-01"] {
        picker.dateValue = try seconds("\(date)T12:00:00Z")
        picker.sendAction(picker.action, to: picker.target)

        XCTAssertEqual(answers().last, .text(date), "\(calendar)")
      }
    }
  }

  // MARK: Width

  /// The rightmost column of text the picker draws, in pixels. The stepper at the trailing end is
  /// left out, and the field's border is too light to count.
  private func lastInkColumn(_ picker: NSDatePicker) throws -> Int {
    let scale = 4
    let image = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(picker.bounds.width) * scale,
        pixelsHigh: Int(picker.bounds.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0))

    image.size = picker.bounds.size
    picker.cacheDisplay(in: picker.bounds, to: image)

    let stepper = try XCTUnwrap(
      picker.cell?.accessibilityChildren()?.first as? NSAccessibilityElementProtocol)
    let text = Int(picker.bounds.width - stepper.accessibilityFrame().width) * scale
    let columns = (0..<text).reversed()
    let last = columns.first { x in
      (0..<image.pixelsHigh).contains { y in
        guard let color = image.colorAt(x: x, y: y) else { return false }

        return color.alphaComponent > 0.5 && color.brightnessComponent < 0.3
      }
    }

    return try XCTUnwrap(last, "the picker drew no text")
  }

  /// Catches a picker laid out too narrow for its text, which cuts the last glyph at the edge of
  /// the field. The picker's own measured size cannot show it, since that size is what was too
  /// small. So the text the form draws is compared with what the same picker draws with room to
  /// spare. The values are about the longest each locale writes.
  func testAPickerIsWideEnoughForItsWholeText() throws {
    for locale in ["en_US", "de_DE", "ko_KR", "bg_BG"] {
      for (type, value) in [("date", "9999-12-31"), ("date-time", "9999-12-30T20:59:00Z")] {
        let spec = try question(#""type": "\#(type)", "default": "\#(value)""#)
        let panel = FormPanelView(
          spec: spec, requester: QuestionsRequester(key: "a", name: "Script"), palette: .latte,
          clock: .fixed(locale: locale))
        let window = window(panel)

        defer { window.close() }

        window.appearance = NSAppearance(named: .aqua)
        panel.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView?.layoutSubtreeIfNeeded()

        let picker = try XCTUnwrap(find(NSDatePicker.self, "question-q", in: panel))
        let laidOut = try lastInkColumn(picker)

        picker.widthAnchor.constraint(equalToConstant: picker.frame.width + 40).isActive = true
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(laidOut, try lastInkColumn(picker), "\(locale) \(type) is cut off")
      }
    }
  }

  // MARK: Keys and presses

  private func panel(_ body: String) throws -> (FormPanelView, NSWindow, () -> [FormOutcome]) {
    let panel = FormPanelView(
      spec: try question(body), requester: QuestionsRequester(key: "a", name: "Script"),
      palette: .latte, clock: .fixed())
    let window = window(panel)
    var outcomes: [FormOutcome] = []

    panel.onFinish = { outcomes.append($0) }

    return (panel, window, { outcomes })
  }

  private func submitted(_ answer: String) -> FormOutcome {
    .submitted(submission: 1, action: "ok", answers: ["q": .text(answer)])
  }

  /// Types "1", which the month field holds while it waits for a second digit.
  private func typeAPendingMonth(in window: NSWindow) throws {
    try press(18, "1", in: window)
  }

  /// Catches a Return that leaves a typed digit out of the answer, and an Escape that the picker
  /// keeps.
  func testReturnInThePickerSubmitsWithTheTypedDigitAndEscapeCancels() throws {
    let body = #""type": "date", "default": "2026-06-15""#

    do {
      let (panel, window, outcomes) = try panel(body)

      defer { window.close() }

      panel.focusFirst()
      try typeAPendingMonth(in: window)
      try press(36, "\r", in: window)

      XCTAssertEqual(outcomes(), [submitted("2026-01-15")])
    }

    let (panel, window, outcomes) = try panel(body)

    defer { window.close() }

    panel.focusFirst()
    try press(53, "\u{1b}", in: window)

    XCTAssertEqual(outcomes(), [.cancelled(action: "cancel")])
  }

  /// A click on a button leaves the keyboard in the picker, so nothing else takes the digit.
  func testAPressTakesTheDigitThePickerStillHolds() throws {
    let (panel, window, outcomes) = try panel(#""type": "date", "default": "2026-06-15""#)

    defer { window.close() }

    panel.focusFirst()
    try typeAPendingMonth(in: window)

    let ok = try XCTUnwrap(find(NSButton.self, "form-button-ok", in: panel))

    ok.performClick(nil)

    XCTAssertEqual(outcomes(), [submitted("2026-01-15")])
  }

  /// The system's picker keeps Tab for itself, which would end the form's Tab order at it.
  func testTabAndShiftTabLeaveThePicker() throws {
    let spec = try FormSpecReader.decode(
      Data(
        """
        {"items": [
          {"id": "a", "text": "A?", "type": "string"},
          {"id": "q", "text": "Q?", "type": "date", "default": "2026-06-15", "required": true},
          {"id": "b", "text": "B?", "type": "string"}]}
        """.utf8))
    let panel = FormPanelView(
      spec: spec, requester: QuestionsRequester(key: "a", name: "Script"), palette: .latte,
      clock: .fixed())
    let window = window(panel)

    defer { window.close() }

    let picker = try XCTUnwrap(find(NSDatePicker.self, "question-q", in: panel))

    for (shift, expected) in [(false, "b"), (true, "a")] {
      XCTAssertTrue(window.makeFirstResponder(picker))

      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: "\t",
          charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))

      window.sendEvent(event)

      XCTAssertEqual(panel.question(holding: window.firstResponder), expected)
    }
  }

  func testAResolvedTabShowsTheDateAsTheUserWritesIt() throws {
    let (panel, window, outcomes) = try panel(#""type": "date", "default": "2026-12-21""#)

    defer { window.close() }

    panel.pressPrimary()
    panel.showOutcome(try XCTUnwrap(outcomes().first))

    func texts(_ view: NSView) -> [String] {
      (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(texts)
    }

    XCTAssertTrue(texts(panel).contains("Dec 21, 2026"), "\(texts(panel))")
  }

  // MARK: Words

  private func words(
    _ text: String, _ type: String, calendar: Calendar.Identifier = .gregorian,
    locale: String = "en_US"
  ) throws -> String {
    let clock = FormClock.fixed(calendar: calendar, locale: locale)

    return AnswerText.describe(
      .text(text), for: try question(#""type": "\#(type)""#).questions[0],
      calendar: clock.calendar, locale: clock.locale)
  }

  func testAnswerWordsUseTheUsersCalendarAndLocaleAndTheAnswersOwnOffset() throws {
    XCTAssertEqual(try words("2026-12-21", "date"), "Dec 21, 2026")
    XCTAssertEqual(try words("2026-12-21", "date", locale: "de_DE"), "21.12.2026")
    XCTAssertTrue(
      try words("2026-12-21", "date", calendar: .buddhist, locale: "th_TH").contains("2569"))

    let time = try words("2026-12-21T15:11:00+05:45", "date-time")

    XCTAssertTrue(time.contains("Dec 21, 2026"), time)
    XCTAssertTrue(time.contains("3:11"), time)
    XCTAssertFalse(time.contains("3:11:00"), time)

    let exact = try words("2026-12-21T15:11:07.5-08:00", "date-time")

    XCTAssertTrue(exact.contains("3:11:07"), exact)
  }

  /// The tab and the picker show one day for an answer, and a year before the common one names its
  /// era.
  func testAnswerWordsNameTheSameDayBeforeTheGregorianChange() throws {
    XCTAssertEqual(try words("1500-03-01", "date"), "Mar 1, 1500")
    XCTAssertTrue(try words("1500-03-01T12:00:00+00:00", "date-time").contains("Mar 1, 1500"))

    let ancient = try words("0000-06-15", "date")

    XCTAssertTrue(ancient.contains("BC"), ancient)
  }

  /// Catches a year before the common one whose time drops its seconds, since naming the era takes a
  /// format of its own.
  func testAnswerWordsKeepTheSecondsOfATimeThatNamesItsEra() throws {
    let exact = try words("0000-07-15T10:00:07Z", "date-time")

    XCTAssertTrue(exact.contains("BC"), exact)
    XCTAssertTrue(exact.contains("10:00:07"), exact)

    let fraction = try words("0000-07-15T10:00:00.5Z", "date-time")

    XCTAssertTrue(fraction.contains("10:00:00"), fraction)

    let minute = try words("0000-07-15T10:00:00Z", "date-time")

    XCTAssertTrue(minute.contains("10:00"), minute)
    XCTAssertFalse(minute.contains("10:00:00"), minute)
  }
}
