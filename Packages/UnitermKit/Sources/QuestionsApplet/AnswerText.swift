import Foundation
import QuestionForm

/// Words for what a form was answered with, shown on a resolved tab. It is the user's own answer
/// read back, so it holds nothing the script chose except the question's text and the labels of
/// the choices the user picked.
enum AnswerText {
  /// A date or a date and time reads in the user's own `calendar` and `locale`, at the offset its
  /// answer carries.
  static func describe(
    _ answer: FormAnswer, for question: FormQuestion, calendar: Calendar, locale: Locale
  ) -> String {
    switch answer {
    case .unanswered:
      return "No answer"

    case .boolean(let value):
      return value ? "Yes" : "No"

    case .text(let text):
      guard !text.isEmpty else { return "No answer" }

      return date(text, for: question, calendar: calendar, locale: locale) ?? text

    case .list(let entries):
      return entries.isEmpty ? "No answer" : entries.joined(separator: ", ")

    case .choice(let pick):
      return words([pick], for: question)

    case .choices(let picks):
      return words(picks, for: question)

    case .number(let literal):
      return literal
    }
  }

  /// The words for a `date` or `date-time` answer, or nil for any other text.
  private static func date(
    _ text: String, for question: FormQuestion, calendar: Calendar, locale: Locale
  ) -> String? {
    let day: CivilDate
    var secondOfDay = 43_200
    var offset = 0
    var timeStyle = DateFormatter.Style.none

    switch question.type {
    case .date:
      guard case .success(let value) = RFC3339.date(text) else { return nil }

      day = value

    case .dateTime:
      guard case .success(let (instant, written)) = RFC3339.dateTime(text) else { return nil }

      let local = instant.seconds + Int64(written)

      secondOfDay = Int((local % 86_400 + 86_400) % 86_400)

      guard let value = CivilDate(daysSinceEpoch: (local - Int64(secondOfDay)) / 86_400) else {
        return nil
      }

      day = value
      offset = written

      let isWholeMinute = secondOfDay % 60 == 0 && instant.fraction.allSatisfy { $0 == "0" }

      timeStyle = isWholeMinute ? .short : .medium

    default:
      return nil
    }

    let formatter = DateFormatter()

    formatter.calendar = calendar
    formatter.locale = locale
    formatter.timeZone = TimeZone(secondsFromGMT: offset)
    formatter.dateStyle = .medium
    formatter.timeStyle = timeStyle

    // A medium date names no era, so a year before the common one would read as year 1.
    if day.year == 0 {
      let time: String

      switch timeStyle {
      case .none: time = ""
      case .short: time = "jmm"
      default: time = "jmmss"
      }

      formatter.setLocalizedDateFormatFromTemplate("GyMMMd" + time)
    }

    // The same day the picker showed for this answer.
    let shown = PickerDays(calendar).day(showing: day)
    let instant = shown * 86_400 + Int64(secondOfDay - offset)

    return formatter.string(from: Date(timeIntervalSince1970: Double(instant)))
  }

  /// The labels the user saw, and the free text as typed.
  private static func words(_ picks: [FormPick], for question: FormQuestion) -> String {
    let choices: [FormChoice]

    switch question.type {
    case .choice(let list, _, _), .multi(let list, _, _): choices = list
    default: choices = []
    }

    let words = picks.map { pick in
      switch pick {
      case .value(let value): return choices.first { $0.value == value }?.label ?? value
      case .other(let text): return text
      }
    }.filter { !$0.isEmpty }

    return words.isEmpty ? "No answer" : words.joined(separator: ", ")
  }

  /// What a resolved tab says happened, with the requester named.
  static func outcome(_ outcome: FormOutcome, spec: FormSpec, requester: String) -> String {
    switch outcome {
    case .submitted(_, let action, _):
      let label = spec.buttons.first { $0.id == action }?.label ?? action

      return "You chose \u{201C}\(label)\u{201D}. The answers went to \(requester)."

    case .cancelled(let action):
      let label = spec.buttons.first { $0.id == action }?.label ?? action

      return "You chose \u{201C}\(label)\u{201D}. \(requester) was told you cancelled."

    case .dismissed:
      return "This form was closed. \(requester) was told."

    case .ended:
      return "\(requester) closed this form before you answered. Nothing was sent."
    }
  }
}
