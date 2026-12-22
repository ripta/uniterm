import Foundation

/// Checks answers against a question's rules.
///
/// Every keyword but `pattern` runs here in time linear in the answer, which a hard byte cap
/// bounds. `pattern` runs through `PatternProgram`, off the main thread. `FieldValidator` joins
/// the two for a widget.
public enum FormChecker {
  /// What a question's answer needs from `pattern`, once the linear checks pass.
  public enum Verdict: Equatable, Sendable {
    case valid

    /// The linear checks fail, with the message to show.
    case invalid(String)

    /// The linear checks pass. The text must still match the question's pattern.
    case needsPattern(String)
  }

  public static let required = "This question needs an answer."
  public static let couldNotCheck = "Could not check this answer."
  public static let notMatching = "Does not match the required format."

  /// The result of the checks that run in linear time.
  public static func verdict(_ question: FormQuestion, _ answer: FormAnswer) -> Verdict {
    let answered = isAnswered(answer)

    guard answered else { return question.isRequired ? .invalid(required) : .valid }

    switch (question.type, answer) {
    case (.boolean, .boolean):
      return .valid

    case (.choice(let choices, let allowsOther, _), .choice(let pick)):
      switch pick {
      case .value(let value):
        return choices.contains { $0.value == value }
          ? .valid : .invalid("Choose one of the listed choices.")

      case .other(let text):
        guard allowsOther else { return .invalid("Choose one of the listed choices.") }

        return other(text, choices)
      }

    case (.multi(let choices, let allowsOther, _), .choices(let picks)):
      let entries = picks.filter { !isEmpty($0) }
      let values = Set(choices.map(\.value))
      var typed: [String] = []
      var named: [String] = []

      for entry in entries {
        switch entry {
        case .value(let value): named.append(value)
        case .other(let text): typed.append(text)
        }
      }

      guard Set(named).count == named.count, named.allSatisfy(values.contains),
        typed.count <= (allowsOther ? 1 : 0)
      else { return .invalid("Choose from the listed choices, each once.") }

      if let text = typed.first {
        let verdict = other(text, choices)

        guard verdict == .valid else { return verdict }
      }

      return count(entries.count, question.validation)

    case (.string, .text(let text)):
      guard !text.contains(where: \.isNewline) else { return .invalid("Use one line.") }

      return string(text, question)

    case (.text, .text(let text)):
      return string(text, question)

    case (.email, .text(let text)), (.url, .text(let text)):
      return address(text, question)

    case (.date, .text(let text)), (.dateTime, .text(let text)):
      if let message = dateFailure(text, question) { return .invalid(message) }

      return .valid

    case (.integer, .number(let literal)):
      return number(literal, question, whole: true)

    case (.number, .number(let literal)):
      return number(literal, question, whole: false)

    case (.color, .text(let text)):
      return normalizedColor(text) == nil ? .invalid("Use a color such as #1a2b3c.") : .valid

    case (.file(_, let multiple, _), .list(let paths)) where multiple:
      guard paths.allSatisfy(isPath) else { return .invalid("A path is empty or too long.") }

      guard paths.count <= FormLimits.maxFilePaths else {
        return .invalid("Pick at most \(FormLimits.maxFilePaths) files.")
      }

      return count(paths.count, question.validation)

    case (.file(_, let multiple, _), .text(let path)) where !multiple:
      return isPath(path) ? .valid : .invalid("A path is empty or too long.")

    default:
      return .invalid("This answer is not the kind this question takes.")
    }
  }

  /// Checks a whole form's answers and blocks while a `pattern` runs, at most its time limit
  /// each. A caller on the main thread must not use it. The widgets use `FieldValidator`.
  public static func check(
    _ spec: FormSpec, answers: [String: FormAnswer],
    limit: TimeInterval = FormLimits.patternTimeLimit
  ) -> FormErrors {
    var errors = FormErrors()

    for question in spec.questions {
      switch verdict(question, answers[question.id] ?? .unanswered) {
      case .valid:
        break

      case .invalid(let message):
        errors.messages[question.id] = message

      case .needsPattern(let text):
        guard let pattern = question.validation.pattern else { break }

        switch pattern.search(text, limit: limit) {
        case .matched: break
        case .noMatch: errors.messages[question.id] = notMatching
        case .timedOut, .inputTooLong, .stopped, .failed:
          errors.messages[question.id] = couldNotCheck
        }
      }
    }

    return errors
  }

  /// The color as `#rrggbbaa` in lowercase, or nil when it is not `#rrggbb` or `#rrggbbaa`.
  public static func normalizedColor(_ text: String) -> String? {
    let digits = Array(text.utf8)

    guard digits.first == 0x23, digits.count == 7 || digits.count == 9,
      digits.dropFirst().allSatisfy({
        (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0)
      })
    else { return nil }

    let lowered = text.lowercased()

    return digits.count == 7 ? lowered + "ff" : lowered
  }

  /// Why the text is no answer to an `email` or `url` question, whatever its length keys say, or
  /// nil when it is one. It passes the answer cap before the grammar reads it. A text this refuses
  /// never reaches a script.
  static func formatFailure(_ text: String, _ question: FormQuestion) -> String? {
    guard text.utf8.count <= question.answerByteLimit else {
      return "Keep this under \(question.answerByteLimit) bytes."
    }

    let message: String
    let noun: String

    switch question.type {
    case .email:
      noun = "address"

      switch MailboxGrammar.failure(in: text) {
      case nil: return nil
      case .tooLong:
        message = "An email address can be at most \(FormLimits.maxEmailAddressBytes) bytes."
      case .localPartTooLong:
        message = "The part before @ can be at most \(FormLimits.maxEmailLocalPartBytes) bytes."
      case .notASCII: message = "Use only ASCII characters in an email address."
      case .malformed: message = "Enter an email address, such as name@example.com."
      }

    case .url:
      noun = "URL"

      switch URIGrammar.failure(in: text) {
      case nil: return nil
      case .noScheme: message = "Include a scheme, such as https://."
      case .notASCII: message = "Use only ASCII. Write any other character as a % code."
      case .malformed: message = "Enter a URL, such as https://example.com/."
      }

    default:
      return nil
    }

    // A stray space from a paste is hard to see, so it is named before what else it breaks.
    if text.first?.isWhitespace == true || text.last?.isWhitespace == true {
      return "Remove the space before or after the \(noun)."
    }

    return message
  }

  /// Why the text is no answer to a `date` or `date-time` question, or nil when it is one.
  static func dateFailure(_ text: String, _ question: FormQuestion) -> String? {
    let fits = text.utf8.count <= question.answerByteLimit

    switch question.type {
    case .date:
      if fits, case .success = RFC3339.date(text) { return nil }

      return "Choose a date from year 0000 to 9999."

    case .dateTime:
      if fits, case .success = RFC3339.dateTime(text) { return nil }

      return "Choose a date and time from year 0000 to 9999."

    default:
      return nil
    }
  }

  private static func isAnswered(_ answer: FormAnswer) -> Bool {
    switch answer {
    case .unanswered: return false
    case .boolean, .number: return true
    case .text(let text): return !text.isEmpty
    case .list(let entries): return !entries.isEmpty
    case .choice(let pick): return !isEmpty(pick)
    case .choices(let picks): return picks.contains { !isEmpty($0) }
    }
  }

  private static func isEmpty(_ pick: FormPick) -> Bool {
    switch pick {
    case .value(let text), .other(let text): return text.isEmpty
    }
  }

  /// A free text may not read as a choice the user can see, or the script could not tell which of
  /// the two the user meant. A value behind another label is nothing the user knows to avoid.
  private static func other(_ text: String, _ choices: [FormChoice]) -> Verdict {
    guard text.utf8.count <= FormLimits.maxOtherBytes else {
      return .invalid("Keep this under \(FormLimits.maxOtherBytes) bytes.")
    }

    if let choice = choices.first(where: { $0.label == text }) {
      return .invalid("\u{201C}\(choice.label)\u{201D} is one of the choices. Choose it instead.")
    }

    return .valid
  }

  private static func isPath(_ path: String) -> Bool {
    !path.isEmpty && path.utf8.count <= FormLimits.maxPathBytes && !path.utf8.contains(0)
  }

  private static func count(_ count: Int, _ validation: FormValidation) -> Verdict {
    if let minimum = validation.minItems, count < minimum {
      return .invalid("Choose at least \(minimum).")
    }

    if let maximum = validation.maxItems, count > maximum {
      return .invalid("Choose at most \(maximum).")
    }

    return .valid
  }

  private static func string(_ text: String, _ question: FormQuestion) -> Verdict {
    guard text.utf8.count <= question.answerByteLimit else {
      return .invalid("Keep this under \(question.answerByteLimit) bytes.")
    }

    // JSON Schema counts code points, so a combining mark and an emoji each count as one.
    let length = text.unicodeScalars.count

    if let minimum = question.validation.minLength, length < minimum {
      return .invalid("Use at least \(minimum) characters.")
    }

    if let maximum = question.validation.maxLength, length > maximum {
      return .invalid("Use at most \(maximum) characters.")
    }

    return question.validation.pattern == nil ? .valid : .needsPattern(text)
  }

  private static func address(_ text: String, _ question: FormQuestion) -> Verdict {
    if let message = formatFailure(text, question) { return .invalid(message) }

    return string(text, question)
  }

  private static func number(_ literal: String, _ question: FormQuestion, whole: Bool) -> Verdict {
    guard let value = ExactDecimal(literal: literal) else { return .invalid("Enter a number.") }

    if whole {
      guard value.isWhole else { return .invalid("Enter a whole number.") }

      guard value.wholeNumber != nil else { return .invalid("That number is too large.") }
    }

    let validation = question.validation

    if let minimum = validation.minimum, value < minimum {
      return .invalid("Use \(minimum.literal) or more.")
    }

    if let maximum = validation.maximum, value > maximum {
      return .invalid("Use \(maximum.literal) or less.")
    }

    if let bound = validation.exclusiveMinimum, value <= bound {
      return .invalid("Use more than \(bound.literal).")
    }

    if let bound = validation.exclusiveMaximum, value >= bound {
      return .invalid("Use less than \(bound.literal).")
    }

    if let step = validation.multipleOf, !value.isMultiple(of: step) {
      return .invalid("Use a multiple of \(step.literal).")
    }

    return .valid
  }
}
