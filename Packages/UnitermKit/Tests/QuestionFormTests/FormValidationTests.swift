import Foundation
import ScriptWire
import XCTest

@testable import QuestionForm

/// Proves each validation keyword, the required rule, and the shared error shape through the
/// spec reader and `FormChecker`, the way a form's answers meet them. It does not time patterns,
/// which `PatternTests` holds.
final class FormValidationTests: XCTestCase {
  private func question(_ type: String, _ validate: String, extra: String = "") throws
    -> FormQuestion
  {
    let rule = validate.isEmpty ? "" : #", "validate": {\#(validate)}"#

    return try decodeSpec(oneQuestion(#""type": "\#(type)"\#(extra)\#(rule)"#)).questions[0]
  }

  private func message(_ question: FormQuestion, _ answer: FormAnswer) -> String? {
    switch FormChecker.verdict(question, answer) {
    case .invalid(let text): return text
    case .valid: return nil
    case .needsPattern: return "needs pattern"
    }
  }

  /// Catches a keyword that is not enforced, or is enforced at the wrong edge.
  func testEachKeywordAcceptsAndRefusesAtItsEdge() throws {
    struct Case {
      let type: String
      let validate: String
      let extra: String
      let good: [FormAnswer]
      let bad: [FormAnswer]
    }

    let cases = [
      Case(
        type: "string", validate: #""minLength": 2"#, extra: "", good: [.text("ab")],
        bad: [.text("a")]),
      Case(
        type: "string", validate: #""maxLength": 2"#, extra: "", good: [.text("ab")],
        bad: [.text("abc")]),
      Case(
        type: "integer", validate: #""minimum": 3"#, extra: "", good: [.number("3"), .number("4")],
        bad: [.number("2")]),
      Case(
        type: "integer", validate: #""maximum": 3"#, extra: "", good: [.number("3")],
        bad: [.number("4")]),
      Case(
        type: "number", validate: #""exclusiveMinimum": 0"#, extra: "", good: [.number("0.001")],
        bad: [.number("0"), .number("-1")]),
      Case(
        type: "number", validate: #""exclusiveMaximum": 1.5"#, extra: "", good: [.number("1.4999")],
        bad: [.number("1.5")]),
      Case(
        type: "number", validate: #""multipleOf": 0.1"#, extra: "",
        good: [.number("0.3"), .number("0.7"), .number("-1.2")], bad: [.number("0.35")]),
      Case(
        type: "integer", validate: #""multipleOf": 5"#, extra: "",
        good: [.number("10"), .number("0")], bad: [.number("12")]),
      Case(
        type: "multi", validate: #""minItems": 2"#,
        extra: #", "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}]"#,
        good: [picked("a", "b")], bad: [picked("a")]),
      Case(
        type: "multi", validate: #""maxItems": 1"#,
        extra: #", "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}]"#,
        good: [picked("a")], bad: [picked("a", "b")]),
      Case(
        type: "file", validate: #""minItems": 2, "maxItems": 3"#, extra: #", "multiple": true"#,
        good: [.list(["/a", "/b"])], bad: [.list(["/a"]), .list(["/a", "/b", "/c", "/d"])]),
    ]

    for item in cases {
      let question = try question(item.type, item.validate, extra: item.extra)

      for answer in item.good {
        XCTAssertNil(message(question, answer), "\(item.validate) \(answer)")
      }

      for answer in item.bad {
        XCTAssertNotNil(message(question, answer), "\(item.validate) \(answer)")
      }
    }
  }

  /// Catches a double-based comparison. 0.3 is not a multiple of 0.1 in binary floating point.
  func testDecimalsCompareExactly() throws {
    XCTAssertNotEqual(0.3.truncatingRemainder(dividingBy: 0.1), 0)

    let multiple = try question("number", #""multipleOf": 0.1"#)

    XCTAssertNil(message(multiple, .number("0.3")))

    let bounded = try question("number", #""minimum": 0.1, "maximum": 0.3"#)

    XCTAssertNil(message(bounded, .number("0.1")))
    XCTAssertNil(message(bounded, .number("0.3")))
    XCTAssertNotNil(message(bounded, .number("0.30000000000000001")))
  }

  func testNumbersMustBeNumbersAndIntegersWhole() throws {
    let integer = try question("integer", "")

    for text in ["abc", "1.5", "1e2x", "", "+1", "01", ".5", "9007199254740992"] where !text.isEmpty
    {
      XCTAssertNotNil(message(integer, .number(text)), text)
    }

    XCTAssertNil(message(integer, .number("100")))
    XCTAssertNil(message(integer, .number("1e2")))
    XCTAssertNil(message(integer, .number("-9007199254740991")))
  }

  /// Catches counting UTF-16 units or grapheme clusters. JSON Schema counts code points: "e" with
  /// a combining acute is two, and an emoji outside the BMP is one.
  func testLengthCountsCodePoints() throws {
    let text = "e\u{301}\u{1F600}"

    XCTAssertEqual(text.unicodeScalars.count, 3)
    XCTAssertEqual(text.count, 2)
    XCTAssertEqual(text.utf16.count, 4)

    let exact = try question("string", #""minLength": 3, "maxLength": 3"#)

    XCTAssertNil(message(exact, .text(text)))
    XCTAssertNotNil(message(exact, .text("e\u{301}")))
    XCTAssertNotNil(message(exact, .text(text + "x")))
  }

  /// Catches a message that does not say what to do, above all for a URL typed with no scheme.
  func testARefusedAddressOrURLSaysWhatToDo() throws {
    let email = try question("email", "")
    let link = try question("url", "")
    let space = "Remove the space before or after the address."
    let urlSpace = "Remove the space before or after the URL."
    let cases: [(FormQuestion, String, String)] = [
      (link, "example.com", "Include a scheme, such as https://."),
      (link, "https://a b", "Enter a URL, such as https://example.com/."),
      (link, "https://\u{E9}", "Use only ASCII. Write any other character as a % code."),
      (link, " https://example.com", urlSpace),
      (link, "https://example.com\n", urlSpace),
      (link, url(ofBytes: FormLimits.maxURLAnswerBytes + 1), "Keep this under 4096 bytes."),
      (email, "nobody", "Enter an email address, such as name@example.com."),
      (email, "jos\u{E9}@example.com", "Use only ASCII characters in an email address."),
      (email, "a@b.co ", space),
      (email, longestAddress + "d", "An email address can be at most 254 bytes."),
      (
        email, String(repeating: "l", count: 65) + "@b",
        "The part before @ can be at most 64 bytes."
      ),
      (email, String(repeating: "x", count: 1025), "Keep this under 1024 bytes."),
    ]

    for (question, text, expected) in cases {
      XCTAssertEqual(message(question, .text(text)), expected, String(text.prefix(40)))
    }

    XCTAssertNil(message(email, .text("a@b.co")))
    XCTAssertNil(message(link, .text("https://example.com/doc#s2")))
    XCTAssertNil(message(link, .text(url(ofBytes: FormLimits.maxURLAnswerBytes))))
  }

  /// Catches a length key that counts wrongly at its edge, and an address that waits for a
  /// pattern check it has none of.
  func testAnEmailOrURLCountsItsLengthKeys() throws {
    for (type, text) in [("email", "ab@cd.ef"), ("url", "https:ab")] {
      let exact = try question(type, #""minLength": 8, "maxLength": 8"#)
      let short = try question(type, #""minLength": 9"#)
      let long = try question(type, #""maxLength": 7"#)

      XCTAssertEqual(FormChecker.verdict(exact, .text(text)), .valid, type)
      XCTAssertEqual(message(short, .text(text)), "Use at least 9 characters.", type)
      XCTAssertEqual(message(long, .text(text)), "Use at most 7 characters.", type)
    }
  }

  /// A button that does not validate submits whatever the fields hold. Catches a cut or malformed
  /// address that reaches the script, and a whole one that is dropped for its length keys.
  func testPastAButtonThatDoesNotValidateAnUnreadableAddressIsNull() throws {
    func value(_ type: String, _ text: String, _ rest: String = "") throws -> ScriptValue {
      FormAnswerValue.value(
        try decodeSpec(oneQuestion(#""type": "\#(type)"\#(rest)"#)).questions[0], .text(text))
    }

    let longURL = url(ofBytes: FormLimits.maxURLAnswerBytes + 1)

    XCTAssertEqual(try value("email", "nobody"), .null)
    XCTAssertEqual(try value("email", longestAddress + "d"), .null)
    XCTAssertEqual(try value("email", String(repeating: "x", count: 2000)), .null)
    XCTAssertEqual(try value("email", ""), .null)
    XCTAssertEqual(try value("url", "example.com"), .null)
    XCTAssertEqual(try value("url", longURL), .null)
    XCTAssertEqual(try value("url", ""), .null)

    XCTAssertEqual(try value("email", longestAddress), .string(longestAddress))
    XCTAssertEqual(
      try value("url", url(ofBytes: FormLimits.maxURLAnswerBytes)),
      .string(url(ofBytes: FormLimits.maxURLAnswerBytes)))
    XCTAssertEqual(
      try value("email", "a@b.co", #", "validate": {"maxLength": 2}"#), .string("a@b.co"))
    XCTAssertEqual(
      try value("url", "x:y", #", "validate": {"minLength": 9}"#), .string("x:y"))
  }

  /// Catches a date answer that reaches a script without reading as one, and a readable one that
  /// is changed on its way.
  func testADateAnswerReadsOrIsRefused() throws {
    for (type, good, message) in [
      ("date", "2026-12-21", "Choose a date from year 0000 to 9999."),
      ("date-time", "2026-12-21T15:11:00-08:00", "Choose a date and time from year 0000 to 9999."),
    ] {
      let optional = try question(type, "")
      let required = try question(type, "", extra: #", "required": true"#)

      XCTAssertNil(self.message(optional, .text(good)), type)
      XCTAssertNil(self.message(optional, .unanswered), type)
      XCTAssertEqual(self.message(required, .unanswered), FormChecker.required, type)
      XCTAssertEqual(FormAnswerValue.value(optional, .text(good)), .string(good), type)
      XCTAssertEqual(FormAnswerValue.value(optional, .unanswered), .null, type)

      for bad in ["10000-01-01", "-001-01-01T00:00:00Z", "soon"] {
        XCTAssertEqual(self.message(optional, .text(bad)), message, bad)
        XCTAssertEqual(FormAnswerValue.value(optional, .text(bad)), .null, bad)
      }
    }
  }

  func testRequiredAndOptionalAnswers() throws {
    for type in ["boolean", "string", "email", "url", "integer", "color"] {
      let optional = try decodeSpec(oneQuestion(#""type": "\#(type)""#)).questions[0]
      let required = try decodeSpec(oneQuestion(#""type": "\#(type)", "required": true"#))
        .questions[0]

      XCTAssertNil(message(optional, .unanswered), type)
      XCTAssertEqual(message(required, .unanswered), FormChecker.required, type)
    }

    let text = try decodeSpec(oneQuestion(#""type": "text", "required": true"#)).questions[0]

    XCTAssertEqual(message(text, .text("")), FormChecker.required)

    let multi = try decodeSpec(
      oneQuestion(#""type": "multi", "choices": [{"value": "a"}], "required": true"#)
    )
    .questions[0]

    XCTAssertEqual(message(multi, picked()), FormChecker.required)

    let optionalLength = try question("string", #""minLength": 3"#)

    XCTAssertNil(message(optionalLength, .unanswered))
    XCTAssertNil(message(optionalLength, .text("")))
  }

  func testChoiceColorFileAndHardCaps() throws {
    let choice = try decodeSpec(
      oneQuestion(#""type": "choice", "choices": [{"value": "a"}, {"value": "b"}]"#)
    ).questions[
      0]
    let other = try decodeSpec(
      oneQuestion(#""type": "choice", "choices": [{"value": "a"}], "other": true"#)
    )
    .questions[0]

    XCTAssertNil(message(choice, .choice(.value("a"))))
    XCTAssertNotNil(message(choice, .choice(.value("c"))))
    XCTAssertNotNil(
      message(choice, .choice(.other("anything"))), "a choice without other took text")
    XCTAssertNil(message(other, .choice(.other("anything"))))
    XCTAssertNotNil(
      message(
        other, .choice(.other(String(repeating: "x", count: FormLimits.maxOtherBytes + 1)))))

    let color = try question("color", "")

    XCTAssertNil(message(color, .text("#aabbcc")))
    XCTAssertNil(message(color, .text("#AABBCC80")))
    XCTAssertNotNil(message(color, .text("#abc")))
    XCTAssertEqual(FormChecker.normalizedColor("#AABBCC"), "#aabbccff")

    let multi = try decodeSpec(
      oneQuestion(#""type": "multi", "choices": [{"value": "a"}, {"value": "b"}]"#)
    ).questions[0]

    XCTAssertNotNil(message(multi, picked("a", "a")))
    XCTAssertNotNil(message(multi, picked("z")))

    let file = try question("file", "", extra: #", "mode": "directory""#)

    XCTAssertNil(message(file, .text("/tmp")))
    XCTAssertNotNil(
      message(file, .text(String(repeating: "x", count: FormLimits.maxPathBytes + 1))))

    let single = try question("string", "")

    XCTAssertNotNil(
      message(single, .text(String(repeating: "x", count: FormLimits.maxStringAnswerBytes + 1))))
    XCTAssertNotNil(message(single, .text("two\nlines")))

    let limited = try question("text", #""maxLength": 10"#)

    XCTAssertEqual(limited.answerByteLimit, 40)
    XCTAssertNotNil(message(limited, .text(String(repeating: "😀", count: 11))))
  }

  /// Catches a free text that a program could read as a choice. The label is what the user saw, so
  /// text equal to one is refused by name. A value behind another label is nothing the user knows
  /// to avoid, so it passes.
  func testAFreeTextEqualToALabelIsRefusedAndNamesTheChoice() throws {
    let choices =
      #""choices": [{"value": "eu", "label": "Europe"}, {"value": "Asia Pacific", "label": "APAC"}], "other": true"#

    for type in ["choice", "multi"] {
      let question = try decodeSpec(oneQuestion(#""type": "\#(type)", \#(choices)"#)).questions[0]
      func typed(_ text: String) -> FormAnswer {
        type == "choice" ? .choice(.other(text)) : .choices([.other(text)])
      }

      XCTAssertEqual(
        message(question, typed("Europe")),
        "\u{201C}Europe\u{201D} is one of the choices. Choose it instead.", type)
      XCTAssertNil(message(question, typed("eu")), type)
      XCTAssertNil(message(question, typed("Asia Pacific")), type)
      XCTAssertNil(message(question, typed("Africa")), type)
    }
  }

  /// Catches a free text that is not counted as an entry, and a second one that slips in.
  func testTheFreeTextCountsAsOneEntryAndComesAtMostOnce() throws {
    let extra = #", "choices": [{"value": "a"}, {"value": "b"}], "other": true"#
    let atLeast = try question("multi", #""minItems": 2"#, extra: extra)
    let atMost = try question("multi", #""maxItems": 1"#, extra: extra)

    XCTAssertNil(message(atLeast, .choices([.value("a"), .other("x")])))
    XCTAssertNotNil(message(atLeast, .choices([.other("x")])))
    XCTAssertNil(message(atMost, .choices([.other("x")])))
    XCTAssertNotNil(message(atMost, .choices([.value("a"), .other("x")])))

    // An empty free text is no entry, as when Other is checked and nothing is typed.
    XCTAssertNotNil(message(atLeast, .choices([.value("a"), .other("")])))
    XCTAssertNil(message(atMost, .choices([.value("a"), .other("")])))

    let open = try question("multi", "", extra: extra)

    XCTAssertNil(message(open, .choices([.value("a"), .value("b"), .other("x")])))
    XCTAssertNotNil(message(open, .choices([.other("x"), .other("y")])))
    XCTAssertNotNil(message(open, .choices([.value("x")])), "a free text passed as a value")
  }

  /// Catches an answer that names a label, and a free text a program cannot tell from a value.
  func testAnswersNameValuesAndCarryAFreeTextApart() throws {
    let choices = #""choices": [{"value": "v1", "label": "One"}, {"value": "v2", "label": "Two"}]"#
    let spec = try decodeSpec(
      #"{"items": [{"id": "c", "text": "t", "type": "choice", \#(choices)}, {"id": "o", "text": "t", "type": "choice", "other": true, \#(choices)}, {"id": "m", "text": "t", "type": "multi", \#(choices)}, {"id": "n", "text": "t", "type": "multi", "other": true, \#(choices)}, {"id": "e", "text": "t", "type": "choice", "other": true, \#(choices)}]}"#
    )

    XCTAssertEqual(
      FormAnswerValue.answers(
        spec: spec,
        answers: [
          "c": .choice(.value("v2")), "o": .choice(.other("mine")), "m": picked("v1", "v2"),
          "n": .choices([.value("v1"), .other("mine")]), "e": .choice(.other("")),
        ]),
      .record([
        "c": .string("v2"), "o": .record(["other": .string("mine")]),
        "m": .array([.string("v1"), .string("v2")]),
        "n": .array([.string("v1"), .record(["other": .string("mine")])]), "e": .null,
      ]))
  }

  /// Catches an error that is not keyed by question id, which is the shape a later script-side
  /// rejection shares.
  func testErrorShape() throws {
    let spec = try decodeSpec(
      #"{"items": [{"id": "n", "text": "t", "type": "integer", "validate": {"minimum": 5}}, {"id": "s", "text": "t", "type": "string", "required": true}, {"id": "ok", "text": "t", "type": "boolean"}]}"#
    )

    let errors = FormChecker.check(spec, answers: ["n": .number("2")])

    XCTAssertEqual(Set(errors.messages.keys), ["n", "s"])
    XCTAssertEqual(
      errors.scriptValue,
      .record([
        "errors": .record(["n": .string(errors.messages["n"]!), "s": .string(FormChecker.required)])
      ]))
    XCTAssertTrue(FormChecker.check(spec, answers: ["n": .number("9"), "s": .text("x")]).isEmpty)
  }

  func testAnswerValues() throws {
    let spec = try decodeSpec(
      #"{"items": [{"id": "i", "text": "t", "type": "integer"}, {"id": "n", "text": "t", "type": "number"}, {"id": "m", "text": "t", "type": "multi", "choices": [{"value": "a"}, {"value": "b"}]}, {"id": "c", "text": "t", "type": "color"}, {"id": "f", "text": "t", "type": "file", "multiple": true}, {"id": "b", "text": "t", "type": "boolean"}]}"#
    )

    let value = FormAnswerValue.answers(
      spec: spec,
      answers: [
        "i": .number("12"), "n": .number("0.5"), "m": picked("b", "a"), "c": .text("#AABBCC"),
        "f": .list(["/a"]), "b": .boolean(false),
      ])

    XCTAssertEqual(
      value,
      .record([
        "i": .integer(12), "n": .number(0.5), "m": .array([.string("b"), .string("a")]),
        "c": .string("#aabbccff"), "f": .array([.string("/a")]), "b": .bool(false),
      ]))

    let unchecked = FormAnswerValue.answers(
      spec: spec, answers: ["i": .number("abc"), "m": picked()])

    XCTAssertEqual(
      unchecked, .record(["i": .null, "n": .null, "m": .null, "c": .null, "f": .null, "b": .null]))
  }
}
