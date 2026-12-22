import AppKit
import QuestionForm

// MARK: Date and time

/// The system's date picker, with Tab leaving it. Left alone, Tab and Shift-Tab go round its month,
/// day, and year forever, so no key reaches the next question. The arrow keys move between those
/// parts.
final class FormDatePicker: NSDatePicker {
  /// Whether the last key or click was a typed digit, which tells a typed value from a stepped one.
  private(set) var isTypingDigits = false

  /// macOS 26 measures this picker without the trailing inset it lays the stepper out with, so the
  /// text field comes up that much short and cuts the last glyph. The measured size already holds
  /// the text in the user's font and locale, so only the inset is added back.
  override var intrinsicContentSize: NSSize {
    var size = super.intrinsicContentSize

    size.width += alignmentRectInsets.right

    return size
  }

  override func mouseDown(with event: NSEvent) {
    isTypingDigits = false

    super.mouseDown(with: event)
  }

  override func keyDown(with event: NSEvent) {
    isTypingDigits = event.characters?.allSatisfy(\.isNumber) == true

    let modifiers = event.modifierFlags.intersection([.control, .option, .command])

    guard event.keyCode == 48, modifiers.isEmpty else {
      super.keyDown(with: event)

      return
    }

    if event.modifierFlags.contains(.shift) {
      window?.selectKeyView(preceding: self)
    } else {
      window?.selectKeyView(following: self)
    }
  }
}

/// A `date` or a `date-time`, in the system's date picker.
///
/// The picker always shows some day, so a question with no answer shows "No date" and a button
/// instead. A question with a default starts in the picker and reports nothing until the user
/// edits it, so the form keeps the default's own digits. From the first edit the answer is what the
/// picker shows, to the minute.
///
/// Return and Escape need nothing here. The picker passes both up to the form once it has taken a
/// typed digit.
@MainActor
final class DateField: FieldWidget {
  private let picker = FormDatePicker()
  private let chooseButton = NSButton(title: "Choose date\u{2026}", target: nil, action: nil)
  private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
  private let empty: NSTextField
  private let clock: FormClock
  private let days: PickerDays
  private let asksTime: Bool

  /// The zone the picker runs in. A date names a day in no zone, and a zone can have skipped one,
  /// so a date question's picker runs in UTC, where every day has its noon.
  private let zone: TimeZone
  private var isSet = false

  /// The start of year 1, for a default in year 0000 whose calendar counts that as another era.
  private var commonEraStart: Int64?

  init(question: FormQuestion, styler: FormStyler, clock: FormClock) {
    self.clock = clock
    days = PickerDays(clock.calendar)
    empty = styler.plainLabel("No date", color: .subtext1)

    if case .dateTime = question.type { asksTime = true } else { asksTime = false }
    zone = asksTime ? clock.timeZone : .gmt

    super.init(question: question, styler: styler)

    picker.datePickerStyle = .textFieldAndStepper
    picker.datePickerMode = .single
    picker.datePickerElements = asksTime ? [.yearMonthDay, .hourMinute] : .yearMonthDay
    var calendar = clock.calendar
    calendar.timeZone = zone

    picker.calendar = calendar
    picker.locale = clock.locale
    picker.timeZone = zone
    picker.target = self
    picker.action = #selector(picked(_:))
    picker.setAccessibilityIdentifier("question-\(question.id)")
    picker.setAccessibilityLabel(question.text)

    let initial = initialValue()
    let first = pickerValue(CivilDate(year: 1, month: 1, day: 1)!, second: 0)
    let last = pickerValue(CivilDate(year: 9999, month: 12, day: 31)!, second: 86_399)

    // A default in year 0000 lowers the bound, or the picker would show another day for it.
    picker.minDate = Self.date(min(first, initial ?? first))
    picker.maxDate = Self.date(last)

    if let initial {
      if initial < first { allowTypingOutOfYearZero(since: first) }

      picker.dateValue = Self.date(initial)
      isSet = true
    }

    if asksTime { chooseButton.title = "Choose date and time\u{2026}" }

    chooseButton.target = self
    chooseButton.action = #selector(choose(_:))
    chooseButton.setAccessibilityIdentifier("question-\(question.id)-set")
    chooseButton.setAccessibilityLabel(
      "Choose \(asksTime ? "date and time" : "date") for \(question.text)")

    empty.setAccessibilityIdentifier("question-\(question.id)-state")
    empty.setAccessibilityLabel("No date for \(question.text)")

    configureClear(clearButton, action: #selector(cleared(_:)))

    let row = NSStackView(views: [chooseButton, picker, empty, clearButton])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8

    root.addArrangedSubview(row)

    render()
  }

  override var focusTarget: NSView? { isSet ? picker : chooseButton }

  override var keyViews: [NSView] { [chooseButton, picker, clearButton] }

  override func lock() {
    picker.isEnabled = false
    chooseButton.isEnabled = false
    clearButton.isEnabled = false
  }

  /// A digit the picker holds while it waits for a second one is taken only when the picker gives
  /// up the keyboard. A click on a button leaves the keyboard where it is, so a press asks first.
  override func commitPendingEdit() {
    guard let window = picker.window, window.firstResponder === picker else { return }

    window.makeFirstResponder(nil)
    window.makeFirstResponder(picker)
  }

  private static func date(_ seconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(seconds))
  }

  private static func seconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded(.down))
  }

  /// The picker value that shows a day, at a second into it.
  private func pickerValue(_ date: CivilDate, second: Int64) -> Int64 {
    LocalTime.instant(local: days.day(showing: date) * 86_400 + second, in: zone)
  }

  /// The value of a date question's picker for a day. It runs in UTC.
  private func noon(_ date: CivilDate) -> Int64 { pickerValue(date, second: 43_200) }

  /// The Gregorian and ISO 8601 calendars count year 0000 as 1 BC, and the picker names no era. A
  /// year typed there is then one before the common era, which the lower bound refuses, and the
  /// field looks stuck. So the bound comes off, and the picker's delegate holds it instead: a typed
  /// year is taken as one of the common era.
  private func allowTypingOutOfYearZero(since start: Int64) {
    let calendar = picker.calendar ?? clock.calendar
    let modern = calendar.dateComponents(
      [.era, .year], from: Date(timeIntervalSince1970: 961_000_000))

    // Only a calendar that reads 2000 as year 2000 of its second era splits its years this way.
    guard modern.era == 1, modern.year == 2000 else { return }

    commonEraStart = start
    // Date.distantPast is year 1, which is no lower than the bound this replaces.
    picker.minDate = Date(timeIntervalSince1970: -200_000_000_000)
    (picker.cell as? NSDatePickerCell)?.delegate = self
  }

  private func initialValue() -> Int64? {
    switch question.type {
    case .date(let value?): return noon(value)
    case .dateTime(let value?):
      return days.pickerInstant(for: value.seconds, in: zone)
    default: return nil
    }
  }

  /// Reports what the picker shows.
  private func report() {
    let value = Self.seconds(picker.dateValue)
    let (instant, shown) = days.instant(forPicker: value, in: zone)

    if shown != value { picker.dateValue = Self.date(shown) }

    let text =
      asksTime
      ? LocalTime.minuteAnswer(at: instant, in: zone)
      : LocalTime.date(at: instant, in: zone)?.text

    onChange(text.map(FormAnswer.text) ?? .unanswered)
  }

  private func render() {
    chooseButton.isHidden = isSet
    empty.isHidden = isSet
    picker.isHidden = !isSet
    clearButton.isHidden = question.isRequired || !isSet
  }

  /// Moves between "No date" and the picker, and the keyboard with it.
  private func show(set: Bool) {
    isSet = set

    // The form sets the next help on whatever now takes the keyboard.
    picker.setAccessibilityHelp(nil)
    chooseButton.setAccessibilityHelp(nil)

    render()
    onKeyViewsChange()

    if let focusTarget { focusTarget.window?.makeFirstResponder(focusTarget) }
  }

  @objc private func picked(_ sender: Any?) {
    report()
  }

  /// The picker has no empty state, so the day it opens on is answered at once. Today is the day
  /// it is in the form's zone.
  @objc private func choose(_ sender: Any?) {
    let now = Self.seconds(clock.now())

    if asksTime {
      let local = now + Int64(LocalTime.offset(at: now, in: clock.timeZone))
      let minute = now - ((local % 60) + 60) % 60

      picker.dateValue = Self.date(days.pickerInstant(for: minute, in: zone))
    } else {
      guard let today = LocalTime.date(at: now, in: clock.timeZone) else { return }

      picker.dateValue = Self.date(noon(today))
    }

    show(set: true)
    report()
  }

  @objc private func cleared(_ sender: Any?) {
    show(set: false)
    onChange(.unanswered)
  }
}

extension DateField: NSDatePickerCellDelegate {
  /// Holds the lower bound that a default in year 0000 took off the picker.
  func datePickerCell(
    _ cell: NSDatePickerCell,
    validateProposedDateValue value: AutoreleasingUnsafeMutablePointer<NSDate>,
    timeInterval: UnsafeMutablePointer<TimeInterval>?
  ) {
    guard let start = commonEraStart, let calendar = picker.calendar else { return }

    let proposed = value.pointee as Date

    guard Self.seconds(proposed) < start else { return }

    var parts = calendar.dateComponents(
      [.era, .year, .month, .day, .hour, .minute, .second, .nanosecond], from: proposed)

    // Year 1 before the common era is year 0000, which an answer can name.
    guard parts.year != 1 else { return }

    // A step further back goes nowhere, and only a typed year moves to the common era.
    parts.era = 1

    guard picker.isTypingDigits, let moved = calendar.date(from: parts) else {
      value.pointee = cell.dateValue as NSDate

      return
    }

    value.pointee = moved as NSDate
  }
}
