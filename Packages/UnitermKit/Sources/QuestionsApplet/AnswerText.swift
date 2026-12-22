import Foundation
import QuestionForm

/// Words for what a form was answered with, shown on a resolved tab. It is the user's own answer
/// read back, so it holds nothing the script chose except the question's text and the labels of
/// the choices the user picked.
enum AnswerText {
  static func describe(_ answer: FormAnswer, for question: FormQuestion) -> String {
    switch answer {
    case .unanswered:
      return "No answer"

    case .boolean(let value):
      return value ? "Yes" : "No"

    case .text(let text):
      return text.isEmpty ? "No answer" : text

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
