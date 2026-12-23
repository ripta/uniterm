import ControllerPackage
import Foundation
import ScriptWire
import XCTest

@testable import QuestionForm

func decodeSpec(_ json: String) throws -> FormSpec {
  try FormSpecReader.decode(Data(json.utf8))
}

func refusal(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> FormSpecError? {
  do {
    _ = try decodeSpec(json)
    XCTFail("the spec was accepted: \(json)", file: file, line: line)

    return nil
  } catch let error as FormSpecError {
    return error
  } catch {
    XCTFail("a non-spec error: \(error)", file: file, line: line)

    return nil
  }
}

/// A `multi` answer that names these values.
func picked(_ values: String...) -> FormAnswer { .choices(values.map(FormPick.value)) }

private func long(_ count: Int) -> String { String(repeating: "x", count: count) }

func oneQuestion(_ body: String) -> String {
  #"{"items": [{"id": "q", "text": "Q?", \#(body)}]}"#
}

/// Proves the spec reader's contract: every answer type, content block, and button role reads,
/// and every unknown key, misapplied keyword, and cap refuses with the spec's own field name.
/// It cannot prove the widget side, which reads the model and the caps this file pins.
final class FormSpecTests: XCTestCase {
  func testTheSpecInTheProposalReads() throws {
    let spec = try decodeSpec(
      """
      {"title": "Deploy settings", "items": [
        {"block": "notice", "level": "warning", "text": "This deploys to production."},
        {"id": "region", "text": "Which region?", "type": "choice",
         "choices": [{"value": "us-east"}, {"value": "eu-west"}], "other": true, "required": true},
        {"id": "replicas", "text": "How many replicas?", "type": "integer",
         "default": 3, "validate": {"minimum": 1, "maximum": 20}},
        {"id": "notes", "text": "Anything else?", "type": "text", "multiline": true,
         "validate": {"maxLength": 500}}],
       "actions": [
        {"id": "deploy", "label": "Deploy", "role": "primary"},
        {"id": "skip", "label": "Skip", "validates": false},
        {"id": "cancel", "role": "cancel"}]}
      """)

    XCTAssertEqual(spec.title, "Deploy settings")
    XCTAssertEqual(spec.items.count, 4)
    XCTAssertEqual(spec.questions.map(\.id), ["region", "replicas", "notes"])
    XCTAssertEqual(
      spec.buttons.map(\.role), [.primary, .normal, .cancel])
    XCTAssertEqual(spec.buttons.map(\.validates), [true, false, false])
    XCTAssertEqual(spec.buttons[2].label, "Cancel")
  }

  func testNoActionsGivesOKAndCancel() throws {
    let spec = try decodeSpec(oneQuestion(#""type": "boolean""#))

    XCTAssertEqual(spec.buttons, FormSpec.defaultButtons)
    XCTAssertEqual(spec.buttons.map(\.role), [.primary, .cancel])
  }

  func testEveryAnswerTypeReads() throws {
    let bodies: [(String, String)] = [
      (#""type": "boolean", "default": true"#, "boolean"),
      (
        #""type": "choice", "choices": [{"value": "a"}, {"value": "b"}], "other": true, "default": "a""#,
        "choice"
      ),
      (#""type": "multi", "choices": [{"value": "a"}, {"value": "b"}], "default": ["b"]"#, "multi"),
      (#""type": "string", "default": "x", "placeholder": "p""#, "string"),
      (#""type": "text", "multiline": true"#, "text"),
      (
        #""type": "email", "default": "a@b.co", "placeholder": "p", "validate": {"minLength": 1, "maxLength": 9}"#,
        "email"
      ),
      (
        #""type": "url", "default": "x:y", "placeholder": "p", "validate": {"minLength": 1, "maxLength": 9}"#,
        "url"
      ),
      (#""type": "date", "default": "2026-12-21""#, "date"),
      (#""type": "date-time", "default": "2026-12-21T15:11:00-08:00""#, "date-time"),
      (#""type": "integer", "default": -4"#, "integer"),
      (#""type": "number", "default": 2.5"#, "number"),
      (##""type": "color", "default": "#1A2b3c""##, "color"),
      (#""type": "file", "mode": "save", "multiple": false, "types": ["public.json"]"#, "file"),
    ]

    for (body, name) in bodies {
      let spec = try decodeSpec(oneQuestion(body + #", "detail": "d", "required": true"#))

      XCTAssertEqual(spec.questions[0].type.name, name)
      XCTAssertEqual(spec.questions[0].detail, "d")
      XCTAssertTrue(spec.questions[0].isRequired)
    }

    let color = try decodeSpec(oneQuestion(##""type": "color", "default": "#1A2b3c""##))

    XCTAssertEqual(color.questions[0].type, .color(defaultValue: "#1a2b3cff"))
  }

  func testEveryContentBlockReads() throws {
    let spec = try decodeSpec(
      """
      {"items": [
        {"block": "paragraph", "text": "p"},
        {"block": "list", "items": ["a", "b"]},
        {"block": "code", "text": "ls -l"},
        {"block": "table", "rows": {"Region": "us-east", "Replicas": "3"}},
        {"block": "notice", "text": "n"},
        {"block": "notice", "level": "danger", "text": "n"}]}
      """)

    XCTAssertEqual(
      spec.items,
      [
        .block(.paragraph("p")), .block(.list(["a", "b"])), .block(.code("ls -l")),
        .block(
          .table([
            FormTableRow(key: "Region", value: "us-east"),
            FormTableRow(key: "Replicas", value: "3"),
          ])),
        .block(.notice(level: .info, text: "n")), .block(.notice(level: .danger, text: "n")),
      ])
    XCTAssertEqual(spec.questions, [])
  }

  func testEveryButtonRoleReads() throws {
    let spec = try decodeSpec(
      """
      {"items": [{"block": "paragraph", "text": "p"}], "actions": [
        {"id": "a", "role": "primary"}, {"id": "b", "role": "normal"},
        {"id": "c", "role": "destructive", "label": "Wipe"}, {"id": "d", "role": "cancel"}]}
      """)

    XCTAssertEqual(spec.buttons.map(\.role), [.primary, .normal, .destructive, .cancel])
    XCTAssertEqual(spec.buttons.map(\.validates), [true, true, true, false])
    XCTAssertEqual(spec.buttons.map(\.label), ["a", "b", "Wipe", "Cancel"])
  }

  /// Catches a reader that ignores a key it does not know, which would close a script's form
  /// while the script believed a later feature had run.
  func testEveryUnknownKeyRefusesAtItsLevel() {
    let cases: [(String, String)] = [
      (#"{"items": [{"block": "paragraph", "text": "p"}], "extra": 1}"#, "extra"),
      (#"{"items": [{"block": "paragraph", "text": "p", "x": 1}]}"#, "items[0].x"),
      (#"{"items": [{"block": "table", "rows": {"a": "b"}, "x": 1}]}"#, "items[0].x"),
      (oneQuestion(#""type": "boolean", "review": true"#), "items[0].review"),
      (
        oneQuestion(#""type": "string", "validate": {"minLength": 1, "format": "x"}"#),
        "items[0].validate.format"
      ),
      (
        #"{"items": [{"block": "paragraph", "text": "p"}], "actions": [{"id": "a", "icon": "x"}]}"#,
        "actions[0].icon"
      ),
    ]

    for (json, field) in cases {
      XCTAssertEqual(refusal(json)?.field, field, json)
    }
  }

  /// Catches a keyword or field applied to a type that cannot use it.
  func testMisappliedKeywordsRefuse() {
    let cases: [(String, String)] = [
      (#""type": "integer", "validate": {"minLength": 2}"#, "items[0].validate.minLength"),
      (#""type": "string", "validate": {"minimum": 2}"#, "items[0].validate.minimum"),
      (#""type": "string", "validate": {"minItems": 2}"#, "items[0].validate.minItems"),
      (#""type": "boolean", "validate": {}"#, "items[0].validate"),
      (#""type": "choice", "choices": [{"value": "a"}], "validate": {}"#, "items[0].validate"),
      (#""type": "color", "validate": {"pattern": "a"}"#, "items[0].validate"),
      (
        #""type": "multi", "choices": [{"value": "a"}], "validate": {"maxLength": 1}"#,
        "items[0].validate.maxLength"
      ),
      (#""type": "file", "validate": {"minItems": 1}"#, "items[0].validate.minItems"),
      (#""type": "integer", "multiline": true"#, "items[0].multiline"),
      (#""type": "boolean", "placeholder": "p""#, "items[0].placeholder"),
      (#""type": "file", "default": "x""#, "items[0].default"),
      (#""type": "email", "validate": {"pattern": "a"}"#, "items[0].validate.pattern"),
      (#""type": "url", "validate": {"pattern": "a"}"#, "items[0].validate.pattern"),
      (#""type": "email", "validate": {"minimum": 1}"#, "items[0].validate.minimum"),
      (#""type": "url", "validate": {"minItems": 1}"#, "items[0].validate.minItems"),
      (#""type": "email", "multiline": true"#, "items[0].multiline"),
      (#""type": "url", "choices": [{"value": "a"}]"#, "items[0].choices"),
      (#""type": "url", "other": true"#, "items[0].other"),
      (#""type": "email", "mode": "open""#, "items[0].mode"),
      (#""type": "date", "placeholder": "p""#, "items[0].placeholder"),
      (#""type": "date-time", "placeholder": "p""#, "items[0].placeholder"),
      (#""type": "date", "validate": {"minimum": 1}"#, "items[0].validate"),
      (#""type": "date-time", "validate": {}"#, "items[0].validate"),
      (#""type": "date", "minimum": "2026-01-01""#, "items[0].minimum"),
      (#""type": "date-time", "maximum": "2026-01-01""#, "items[0].maximum"),
    ]

    for (body, field) in cases {
      XCTAssertEqual(refusal(oneQuestion(body))?.field, field, body)
    }

    XCTAssertTrue(
      refusal(oneQuestion(#""type": "integer", "validate": {"minLength": 2}"#))!.reason
        .contains("does not apply to an integer question"))

    for (type, words) in [("email", "an email question"), ("url", "a url question")] {
      XCTAssertEqual(
        refusal(oneQuestion(#""type": "\#(type)", "validate": {"pattern": "a"}"#))?.reason,
        "does not apply to \(words). Use a string question with a pattern")
    }
  }

  /// Catches a length limit that refuses a schema's common `maxLength` of 320 for an address, one
  /// that takes a minimum no address could meet, and a default the form could never submit.
  func testAnEmailOrURLTakesLengthsAndDefaultsToItsOwnLimits() throws {
    func body(_ type: String, _ rest: String) -> String {
      oneQuestion(#""type": "\#(type)", \#(rest)"#)
    }

    let reads = [
      body("email", #""validate": {"maxLength": \#(FormLimits.maxEmailAnswerBytes)}"#),
      body("email", #""validate": {"maxLength": 320}"#),
      body("email", #""validate": {"minLength": \#(FormLimits.maxEmailAddressBytes)}"#),
      body("url", #""validate": {"maxLength": \#(FormLimits.maxURLAnswerBytes)}"#),
      body("url", #""validate": {"minLength": \#(FormLimits.maxURLAnswerBytes)}"#),
      body("email", #""default": """#),
      body("url", #""default": """#),
      body("url", #""default": "\#(url(ofBytes: FormLimits.maxURLAnswerBytes))""#),
    ]

    for spec in reads { XCTAssertNoThrow(try decodeSpec(spec), String(spec.prefix(100))) }

    let refused: [(String, String)] = [
      (
        body("email", #""validate": {"maxLength": \#(FormLimits.maxEmailAnswerBytes + 1)}"#),
        "items[0].validate.maxLength"
      ),
      (
        body("email", #""validate": {"minLength": \#(FormLimits.maxEmailAddressBytes + 1)}"#),
        "items[0].validate.minLength"
      ),
      (
        body("url", #""validate": {"maxLength": \#(FormLimits.maxURLAnswerBytes + 1)}"#),
        "items[0].validate.maxLength"
      ),
      (body("email", #""default": "nobody""#), "items[0].default"),
      (body("url", #""default": "example.com""#), "items[0].default"),
      (body("email", #""default": "\#(longestAddress)d""#), "items[0].default"),
      (
        body("email", #""default": "\#(long(FormLimits.maxEmailAnswerBytes + 1))""#),
        "items[0].default"
      ),
      (
        body("url", #""default": "\#(url(ofBytes: FormLimits.maxURLAnswerBytes + 1))""#),
        "items[0].default"
      ),
      (body("url", #""default": "x:y", "validate": {"maxLength": 2}"#), "items[0].default"),
      (body("email", #""required": true, "default": """#), "items[0].default"),
    ]

    for (spec, field) in refused {
      XCTAssertEqual(refusal(spec)?.field, field, String(spec.prefix(100)))
    }
  }

  /// Catches a `maxLength` that lowers an `email` or `url` cap, which would let a field cut a
  /// paste into another valid value, and a budget that counts less than the cap.
  func testAnEmailOrURLAnswerCapIsFlatAndTheBudgetCountsIt() throws {
    let caps = [("email", 1024), ("url", 4096)]

    for (type, cap) in caps {
      for rest in ["", #", "validate": {"maxLength": 10}"#] {
        let question = try decodeSpec(oneQuestion(#""type": "\#(type)"\#(rest)"#)).questions[0]

        XCTAssertEqual(question.answerByteLimit, cap, type)
        XCTAssertEqual(FormSpecReader.worstCase(question), .string(long(cap)), type)
      }
    }

    func reads(_ count: Int, _ type: String) -> Bool {
      let items = (0..<count).map { #"{"id": "q\#($0)", "text": "t", "type": "\#(type)"}"# }

      return (try? decodeSpec(#"{"items": [\#(items.joined(separator: ","))]}"#)) != nil
    }

    func most(_ type: String) -> Int {
      var count = 0

      while count < FormLimits.maxItems, reads(count + 1, type) { count += 1 }

      return count
    }

    XCTAssertEqual(most("url"), most("text"))
    XCTAssertEqual(most("email"), most("string"))
  }

  func testEveryMalformedDateDefaultRefusesNamingTheFieldAndSaysWhy() {
    let shape = "must be a date such as 2026-12-21"
    let timeShape = "must be a date and time with an offset, such as 2026-12-21T15:11:00-08:00"
    let range = "is outside 0000-01-02T00:00:00Z to 9999-12-30T23:59:59Z"

    for (type, value, reason) in [
      ("date", #""""#, "must not be empty"),
      ("date", #""tomorrow""#, shape),
      ("date", #""2026-12-2""#, shape),
      ("date", #""2026-12-211""#, "is 11 bytes, over the limit of 10"),
      ("date", #""2026-02-30""#, "is not a day of the calendar"),
      ("date", "20261221", "must be a string"),
      ("date-time", #""""#, "must not be empty"),
      ("date-time", #""2026-12-21""#, timeShape),
      ("date-time", #""2026-12-21T15:11:00""#, timeShape),
      ("date-time", #""2026-12-21 15:11:00Z""#, timeShape),
      ("date-time", #""2026-02-30T15:11:00Z""#, "is not a day of the calendar"),
      ("date-time", #""2016-12-31T23:59:60Z""#, "names a leap second"),
      ("date-time", #""0000-01-01T23:59:59Z""#, range),
      ("date-time", #""9999-12-31T00:00:00Z""#, range),
      ("date-time", #""0000-01-02T00:00:00+00:01""#, range),
    ] {
      let error = refusal(oneQuestion(#""type": "\#(type)", "default": \#(value)"#))

      XCTAssertEqual(error?.field, "items[0].default", value)
      XCTAssertEqual(error?.reason, reason, value)
    }

    for value in ["0000-01-02T00:00:00Z", "9999-12-30T23:59:59.999Z"] {
      XCTAssertNoThrow(
        try decodeSpec(oneQuestion(#""type": "date-time", "default": "\#(value)""#)), value)
    }
  }

  /// Catches a `date-time` answer longer than the budget counted, which the longest default gives
  /// once its `Z` is written as an offset.
  func testADateTimeDefaultIsCappedAndTheBudgetCountsItsLongestAnswer() throws {
    func spec(_ digits: Int) -> String {
      oneQuestion(
        #""type": "date-time", "default": "2026-12-21T15:11:00.\#(String(repeating: "7", count: digits))Z""#
      )
    }

    XCTAssertEqual(refusal(spec(44))?.reason, "is 65 bytes, over the limit of 64")

    let question = try decodeSpec(spec(43)).questions[0]

    XCTAssertEqual(question.answerByteLimit, 69)
    XCTAssertEqual(FormSpecReader.worstCase(question), .string(long(69)))

    guard case .dateTime(let value?) = question.type else { return XCTFail("\(question.type)") }

    let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))

    XCTAssertEqual(LocalTime.answer(for: value, in: zone)?.utf8.count, 69)

    let date = try decodeSpec(oneQuestion(#""type": "date""#)).questions[0]

    XCTAssertEqual(date.answerByteLimit, 10)
    XCTAssertEqual(FormSpecReader.worstCase(date), .string(long(10)))
  }

  func testBadValuesRefuseNamingTheField() {
    let cases: [(String, String)] = [
      (#"{"items": []}"#, "items"),
      (#"{}"#, "items"),
      (#"{"items": [3]}"#, "items[0]"),
      (#"{"items": [{"text": "a"}]}"#, "items[0]"),
      (#"{"items": [{"block": "paragraph", "type": "boolean", "text": "a"}]}"#, "items[0]"),
      (#"{"items": [{"block": "image", "text": "a"}]}"#, "items[0].block"),
      (oneQuestion(#""type": "slider""#), "items[0].type"),
      (oneQuestion(#""type": "boolean", "required": "yes""#), "items[0].required"),
      (oneQuestion(#""type": "choice", "choices": []"#), "items[0].choices"),
      (
        oneQuestion(#""type": "choice", "choices": [{"value": "a"}, {"value": "a"}]"#),
        "items[0].choices[1].value"
      ),
      (
        oneQuestion(#""type": "choice", "choices": [{"value": "a"}], "default": "b""#),
        "items[0].default"
      ),
      (
        oneQuestion(#""type": "multi", "choices": [{"value": "a"}], "default": ["a", "a"]"#),
        "items[0].default"
      ),
      (oneQuestion(#""type": "integer", "default": 1.5"#), "items[0].default"),
      (
        oneQuestion(#""type": "integer", "default": 5, "validate": {"maximum": 4}"#),
        "items[0].default"
      ),
      (oneQuestion(#""type": "color", "default": "red""#), "items[0].default"),
      (
        oneQuestion(#""type": "string", "validate": {"minLength": 5, "maxLength": 2}"#),
        "items[0].validate.minLength"
      ),
      (
        oneQuestion(#""type": "string", "validate": {"maxLength": -1}"#),
        "items[0].validate.maxLength"
      ),
      (
        oneQuestion(#""type": "integer", "validate": {"minimum": 5, "maximum": 2}"#),
        "items[0].validate"
      ),
      (
        oneQuestion(#""type": "integer", "validate": {"multipleOf": 0}"#),
        "items[0].validate.multipleOf"
      ),
      (
        oneQuestion(#""type": "integer", "validate": {"minimum": "1"}"#),
        "items[0].validate.minimum"
      ),
      (
        oneQuestion(#""type": "integer", "validate": {"minimum": 1e99}"#),
        "items[0].validate.minimum"
      ),
      (
        oneQuestion(#""type": "file", "multiple": true, "validate": {"maxItems": 17}"#),
        "items[0].validate.maxItems"
      ),
      (oneQuestion(#""type": "file", "mode": "browse""#), "items[0].mode"),
      (
        #"{"items": [{"id": "a", "text": "t", "type": "boolean"}, {"id": "a", "text": "t", "type": "boolean"}]}"#,
        "items[1].id"
      ),
      (#"{"items": [{"id": "has space", "text": "t", "type": "boolean"}]}"#, "items[0].id"),
      (#"{"items": [{"id": "", "text": "t", "type": "boolean"}]}"#, "items[0].id"),
      (#"{"items": [{"id": "é", "text": "t", "type": "boolean"}]}"#, "items[0].id"),
      (#"{"items": [{"block": "notice", "level": "fatal", "text": "t"}]}"#, "items[0].level"),
      (#"{"items": [{"block": "list", "items": []}]}"#, "items[0].items"),
    ]

    for (json, field) in cases {
      let error = refusal(json.hasPrefix("{") ? json : json)

      XCTAssertEqual(error?.field, field, json)
      XCTAssertFalse(error?.description.contains("controller.json") ?? true)
    }
  }

  func testButtonRulesRefuse() {
    let items = #""items": [{"block": "paragraph", "text": "p"}]"#
    let cases: [(String, String)] = [
      (#"{\#(items), "actions": []}"#, "actions"),
      (
        #"{\#(items), "actions": [{"id": "a", "role": "primary"}, {"id": "b", "role": "primary"}]}"#,
        "actions[1].role"
      ),
      (
        #"{\#(items), "actions": [{"id": "a"}, {"id": "b", "role": "cancel"}, {"id": "c", "role": "cancel"}]}"#,
        "actions[2].role"
      ),
      (#"{\#(items), "actions": [{"id": "a", "role": "cancel"}]}"#, "actions"),
      (#"{\#(items), "actions": [{"id": "a"}, {"id": "a"}]}"#, "actions[1].id"),
      (#"{\#(items), "actions": [{"id": "a", "role": "default"}]}"#, "actions[0].role"),
      (
        #"{\#(items), "actions": [{"id": "a"}, {"id": "b", "role": "cancel", "validates": true}]}"#,
        "actions[1].validates"
      ),
      (#"{\#(items), "actions": [{"label": "x"}]}"#, "actions[0].id"),
      (#"{\#(items), "actions": [{"id": "a", "validates": "no"}]}"#, "actions[0].validates"),
    ]

    for (json, field) in cases {
      XCTAssertEqual(refusal(json)?.field, field, json)
    }
  }

  /// Catches a cap that is missing or off, one cap at a time. Each case is just over its limit.
  func testEachCapRefuses() {

    let items = #""items": [{"block": "paragraph", "text": "p"}]"#
    let tooManyItems = (0...FormLimits.maxItems).map { _ in #"{"block": "paragraph", "text": "p"}"#
    }
    let tooManyChoices = (0...FormLimits.maxChoices).map { #"{"value": "c\#($0)"}"# }.joined(
      separator: ",")
    let tooManyButtons = (0...FormLimits.maxButtons).map { #"{"id": "b\#($0)"}"# }.joined(
      separator: ",")
    let tooManyRows = (0...FormLimits.maxTableRows).map { "\"k\($0)\": \"v\"" }.joined(
      separator: ",")
    let tooManyEntries = (0...FormLimits.maxListEntries).map { _ in "\"e\"" }.joined(separator: ",")

    let cases: [(String, String)] = [
      (#"{"items": [\#(tooManyItems.joined(separator: ","))]}"#, "items"),
      (#"{"title": "\#(long(FormLimits.maxTitleBytes + 1))", \#(items)}"#, "title"),
      (
        #"{"items": [{"block": "paragraph", "text": "\#(long(FormLimits.maxBlockTextBytes + 1))"}]}"#,
        "items[0].text"
      ),
      (#"{"items": [{"block": "list", "items": [\#(tooManyEntries)]}]}"#, "items[0].items"),
      (
        #"{"items": [{"block": "list", "items": ["\#(long(FormLimits.maxListEntryBytes + 1))"]}]}"#,
        "items[0].items[0]"
      ),
      (#"{"items": [{"block": "table", "rows": {\#(tooManyRows)}}]}"#, "items[0].rows"),
      (
        #"{"items": [{"block": "table", "rows": {"\#(long(FormLimits.maxTableKeyBytes + 1))": "v"}}]}"#,
        "items[0].rows.\(long(FormLimits.maxTableKeyBytes + 1))"
      ),
      (#"{\#(items), "actions": [\#(tooManyButtons)]}"#, "actions"),
      (
        #"{\#(items), "actions": [{"id": "\#(long(FormLimits.maxIDBytes + 1))"}]}"#, "actions[0].id"
      ),
      (
        #"{\#(items), "actions": [{"id": "a", "label": "\#(long(FormLimits.maxLabelBytes + 1))"}]}"#,
        "actions[0].label"
      ),
      (oneQuestion(#""type": "choice", "choices": [\#(tooManyChoices)]"#), "items[0].choices"),
      (
        oneQuestion(
          #""type": "string", "default": "\#(long(FormLimits.maxStringAnswerBytes + 1))""#),
        "items[0].default"
      ),
      (
        oneQuestion(
          #""type": "string", "validate": {"maxLength": \#(FormLimits.maxStringAnswerBytes + 1)}"#),
        "items[0].validate.maxLength"
      ),
      (
        oneQuestion(
          #""type": "text", "validate": {"maxLength": \#(FormLimits.maxTextAnswerBytes + 1)}"#),
        "items[0].validate.maxLength"
      ),
      (
        oneQuestion(
          #""type": "string", "validate": {"pattern": "\#(long(FormLimits.maxPatternBytes + 1))"}"#),
        "items[0].validate.pattern"
      ),
      (
        oneQuestion(
          #""type": "string", "placeholder": "\#(long(FormLimits.maxPlaceholderBytes + 1))""#),
        "items[0].placeholder"
      ),
      (
        oneQuestion(
          #""type": "file", "types": [\#((0...FormLimits.maxFileTypes).map { "\"t\($0)\"" }.joined(separator: ","))]"#
        ), "items[0].types"
      ),
      (oneQuestion(#""type": "integer", "default": 123456789012345678901"#), "items[0].default"),
      (oneQuestion(#""type": "integer", "default": 1e21"#), "items[0].default"),
    ]

    for (json, field) in cases {
      XCTAssertEqual(refusal(json)?.field, field, String(json.prefix(120)))
    }
  }

  /// A label defaults to the value, so the smallest choice is a value alone.
  func testChoiceObjectsRead() throws {
    let spec = try decodeSpec(
      oneQuestion(
        #""type": "multi", "other": true, "choices": [{"value": "Red"}, {"value": "g", "label": "Green", "detail": "Calm."}], "default": [{"other": "Teal"}, "g"]"#
      ))

    XCTAssertEqual(
      spec.questions[0].type,
      .multi(
        choices: [
          FormChoice(value: "Red"), FormChoice(value: "g", label: "Green", detail: "Calm."),
        ],
        allowsOther: true, defaultValue: [.other("Teal"), .value("g")]))
    XCTAssertEqual(FormChoice(value: "Red").label, "Red")

    let typed = try decodeSpec(
      oneQuestion(
        #""type": "choice", "other": true, "choices": [{"value": "a"}], "default": {"other": "b"}"#)
    )

    XCTAssertEqual(
      typed.questions[0].type,
      .choice(choices: [FormChoice(value: "a")], allowsOther: true, defaultValue: .other("b")))
  }

  /// Catches a choice read some other way than the spec says, such as a bare string taken for a
  /// value, and a refusal that does not say which field to fix.
  func testEveryBrokenChoiceRefusesNamingTheField() throws {
    let over = long(FormLimits.maxChoiceBytes + 1)
    let longDetail = long(FormLimits.maxChoiceDetailBytes + 1)
    let cases: [(String, String)] = [
      (#""a""#, "items[0].choices[0]"),
      (#"{"label": "A"}"#, "items[0].choices[0].value"),
      (#"{"value": "a"}, {"value": "a", "label": "B"}"#, "items[0].choices[1].value"),
      (#"{"value": "a", "label": "X"}, {"value": "b", "label": "X"}"#, "items[0].choices[1].label"),
      (#"{"value": "a", "label": "b"}, {"value": "b"}"#, "items[0].choices[1].label"),
      (#"{"value": "a", "hint": "h"}"#, "items[0].choices[0].hint"),
      (#"{"value": "\#(over)"}"#, "items[0].choices[0].value"),
      (#"{"value": "a", "label": "\#(over)"}"#, "items[0].choices[0].label"),
      (#"{"value": "a", "detail": "\#(longDetail)"}"#, "items[0].choices[0].detail"),
      (#"{"value": ""}"#, "items[0].choices[0].value"),
      (#"{"value": "a", "label": ""}"#, "items[0].choices[0].label"),
      (#"{"value": "a", "detail": ""}"#, "items[0].choices[0].detail"),
      (#"{"value": 1}"#, "items[0].choices[0].value"),
    ]

    for type in ["choice", "multi"] {
      for (choices, field) in cases {
        let json = oneQuestion(#""type": "\#(type)", "choices": [\#(choices)]"#)

        XCTAssertEqual(refusal(json)?.field, field, String(json.prefix(120)))
      }
    }

    let string = try XCTUnwrap(refusal(oneQuestion(#""type": "choice", "choices": ["a"]"#)))

    XCTAssertTrue(string.reason.contains("choices are objects"), string.reason)

    let full = long(FormLimits.maxChoiceBytes)
    let detail = long(FormLimits.maxChoiceDetailBytes)

    XCTAssertNoThrow(
      try decodeSpec(
        oneQuestion(
          #""type": "choice", "choices": [{"value": "\#(full)", "label": "\#(full)", "detail": "\#(detail)"}]"#
        )))
  }

  /// Catches a default that loads as something the user could not have answered, such as a typo
  /// taken for free text.
  func testADefaultTakesTheAnswersShape() {
    let choices = #""choices": [{"value": "a", "label": "Alpha"}, {"value": "b"}]"#
    let over = long(FormLimits.maxOtherBytes + 1)
    let cases: [(String, String, String)] = [
      ("choice", #""default": "c""#, "items[0].default"),
      ("choice", #""default": "Alpha""#, "items[0].default"),
      ("choice", #""default": {"other": "x"}"#, "items[0].default"),
      ("choice", #""other": true, "default": "c""#, "items[0].default"),
      ("choice", #""other": true, "default": {"other": ""}"#, "items[0].default.other"),
      ("choice", #""other": true, "default": {"other": "\#(over)"}"#, "items[0].default.other"),
      ("choice", #""other": true, "default": {"other": "x", "y": 1}"#, "items[0].default.y"),
      ("choice", #""other": true, "default": {}"#, "items[0].default.other"),
      ("choice", #""other": true, "default": {"other": "Alpha"}"#, "items[0].default"),
      ("choice", #""other": true, "default": {"other": "b"}"#, "items[0].default"),
      ("multi", #""default": ["a", "c"]"#, "items[0].default[1]"),
      ("multi", #""default": [{"other": "x"}]"#, "items[0].default[0]"),
      ("multi", #""other": true, "default": ["c"]"#, "items[0].default[0]"),
      ("multi", #""other": true, "default": [{"other": "x"}, {"other": "y"}]"#, "items[0].default"),
      ("multi", #""other": true, "default": [{"other": "Alpha"}]"#, "items[0].default"),
    ]

    for (type, rest, field) in cases {
      let json = oneQuestion(#""type": "\#(type)", \#(choices), \#(rest)"#)

      XCTAssertEqual(refusal(json)?.field, field, String(json.prefix(160)))
    }
  }

  /// Catches a `choice` or `multi` with no `choices` key that traps the reader instead of being
  /// refused. The key is optional to the key check, so the type's own reader must ask for it.
  func testAChoiceOrMultiWithoutChoicesRefusesNamingTheField() {
    for type in ["choice", "multi"] {
      for rest in ["", #", "other": true"#, #", "default": "a""#] {
        let error = refusal(oneQuestion(#""type": "\#(type)"\#(rest)"#))

        XCTAssertEqual(error?.field, "items[0].choices", "\(type) \(rest)")
        XCTAssertEqual(error?.reason, "is missing", "\(type) \(rest)")
      }
    }
  }

  /// Catches a free-text default written the old way, as a plain string, refused without saying
  /// what to write instead. The hint shows only where it would work.
  func testAPlainDefaultThatNamesNoValueSaysHowToWriteAFreeText() {
    let choices = #""choices": [{"value": "a", "label": "Alpha"}]"#
    let plain = #"is "teal", which is no choice's value"#
    let hint = plain + #". Write a free text as {"other": "teal"}"#

    func reason(_ rest: String) -> String? {
      refusal(oneQuestion(rest + ", " + choices))?.reason
    }

    XCTAssertEqual(reason(#""type": "choice", "other": true, "default": "teal""#), hint)
    XCTAssertEqual(reason(#""type": "multi", "other": true, "default": ["teal"]"#), hint)
    XCTAssertEqual(reason(#""type": "choice", "default": "teal""#), plain)
    XCTAssertEqual(reason(#""type": "multi", "default": ["teal"]"#), plain)
    XCTAssertEqual(
      reason(#""type": "choice", "other": true, "default": "Alpha""#),
      #"is "Alpha", which is no choice's value"#)
  }

  /// Catches a `multi` that takes one entry too few once `other` is set, at the one size where
  /// the free text passes the cap on choices.
  func testAMultiWithOtherTakesOneEntryPastItsChoices() throws {
    func body(_ count: Int, _ rest: String) -> String {
      let choices = (0..<count).map { #"{"value": "c\#($0)"}"# }.joined(separator: ",")

      return oneQuestion(#""type": "multi", "choices": [\#(choices)]\#(rest)"#)
    }

    let few = try decodeSpec(body(3, #", "other": true"#)).questions[0]

    XCTAssertEqual(few.answerEntryLimit, 4)

    let all = (0..<FormLimits.maxChoices).map { #""c\#($0)""# } + [#"{"other": "x"}"#]
    let past = FormLimits.maxChoices + 1
    let full = try decodeSpec(
      body(
        FormLimits.maxChoices,
        #", "other": true, "default": [\#(all.joined(separator: ","))], "validate": {"minItems": \#(past), "maxItems": \#(past)}"#
      )
    ).questions[0]

    XCTAssertEqual(full.answerEntryLimit, past)

    for rest in ["minItems", "maxItems"] {
      let validate = #", "validate": {"\#(rest)": \#(past)}"#

      XCTAssertNotNil(refusal(body(FormLimits.maxChoices, validate)), rest)
      XCTAssertNotNil(refusal(body(3, #", "other": true\#(validate)"#)), rest)
    }

    XCTAssertEqual(
      refusal(
        body(3, #", "other": true, "default": [\#(all.joined(separator: ","))]"#))?.field,
      "items[0].default")
  }

  /// Catches a budget that counts a free text as a short value. Its record, at the cap and with
  /// its key, is the largest entry, and every other entry is a value.
  func testTheBudgetCountsTheFreeTextsRecordAtItsCap() throws {
    let record = ScriptValue.record([
      "other": .string(String(repeating: "x", count: FormLimits.maxOtherBytes))
    ])
    let choices = #""choices": [{"value": "a", "label": "\#(long(200))"}, {"value": "bb"}]"#

    func worst(_ body: String) throws -> ScriptValue {
      FormSpecReader.worstCase(try decodeSpec(oneQuestion(body + ", " + choices)).questions[0])
    }

    XCTAssertEqual(try worst(#""type": "choice""#), .string("xx"), "a label was counted")
    XCTAssertEqual(try worst(#""type": "choice", "other": true"#), record)
    XCTAssertEqual(
      try worst(#""type": "multi", "other": true"#),
      .array([record, .string("xx"), .string("x")]))
    XCTAssertEqual(
      try worst(#""type": "multi", "other": true, "validate": {"maxItems": 1}"#), .array([record]))

    // Text questions fill the reply until one more will not fit, and a last one is cut to leave
    // just room for a multi without other. The same multi with other then does not fit.
    func form(full: Int, last: Int, other: Bool) -> String {
      var items = (0..<full).map { #"{"id": "q\#($0)", "text": "t", "type": "text"}"# }

      items.append(
        #"{"id": "m", "text": "t", "type": "multi", "other": \#(other), "choices": [{"value": "a"}]}"#
      )
      items.append(
        #"{"id": "l", "text": "t", "type": "text", "validate": {"maxLength": \#(last)}}"#)

      return #"{"items": [\#(items.joined(separator: ","))]}"#
    }

    // The largest size that reads, found by halving, since each try decodes a near-full reply.
    func largest(below limit: Int, _ reads: (Int) -> Bool) -> Int {
      var low = 0
      var high = limit

      while high - low > 1 {
        let middle = (low + high) / 2

        if reads(middle) { low = middle } else { high = middle }
      }

      return low
    }

    let full = largest(below: FormLimits.maxItems - 1) {
      (try? decodeSpec(form(full: $0, last: 0, other: false))) != nil
    }
    let last = largest(below: FormLimits.maxTextAnswerBytes + 1) {
      (try? decodeSpec(form(full: full, last: $0, other: false))) != nil
    }

    XCTAssertLessThan(last, FormLimits.maxTextAnswerBytes)
    XCTAssertEqual(refusal(form(full: full, last: last, other: true))?.field, "items[\(full + 1)]")
  }

  func testTheSpecIsCappedInBytesAndDepthAndStrictness() {
    let big =
      #"{"items": [{"block": "paragraph", "text": "\#(String(repeating: "x", count: FormLimits.maxSpecBytes))"}]}"#

    XCTAssertEqual(refusal(big)?.field, "spec")
    XCTAssertEqual(
      refusal(#"{"items": [{"block": "paragraph", "text": "a", "text": "b"}]}"#)?.field, "spec")
    XCTAssertEqual(refusal(#"{"items": [[[[[[[[[1]]]]]]]]]}"#)?.field, "spec")
    XCTAssertEqual(refusal(#"[]"#)?.field, "spec")
    XCTAssertEqual(
      refusal("{\"items\": [{\"block\": \"paragraph\", \"text\": \"a\\u0000\"}]}")?.field, "spec")
  }

  /// Catches a spec whose answers could not fit one reply. A cut answer would reach the script as
  /// if it were whole.
  func testTheWorstCaseResultMustFitOneReply() throws {
    func strings(_ count: Int) -> String {
      let items = (0..<count).map { #"{"id": "q\#($0)", "text": "t", "type": "text"}"# }

      return #"{"items": [\#(items.joined(separator: ","))]}"#
    }

    var fitting = 0

    while (try? decodeSpec(strings(fitting + 1))) != nil { fitting += 1 }

    XCTAssertGreaterThanOrEqual(fitting, 14)
    XCTAssertEqual(refusal(strings(fitting + 1))?.field, "items[\(fitting)]")

    let spec = try decodeSpec(strings(fitting))
    let full = String(repeating: "é", count: FormLimits.maxTextAnswerBytes / 2)
    let answers = Dictionary(
      uniqueKeysWithValues: spec.questions.map { ($0.id, FormAnswer.text(full)) })
    let result = FormOutcome.submitted(
      submission: Int(ScriptProtocol.maxID), action: "x", answers: answers
    )
    .scriptValue(form: ScriptProtocol.maxID, spec: spec)!
    let bytes = try result.encoded()

    XCTAssertLessThanOrEqual(bytes.count, ScriptProtocol.maxReplyPayload)
    XCTAssertGreaterThan(bytes.count, spec.questions.count * FormLimits.maxTextAnswerBytes)

    guard case .record(let top) = result, case .record(let fields)? = top["answers"] else {
      return XCTFail("no answers record")
    }

    for value in fields.values { XCTAssertEqual(value, .string(full)) }
  }

  /// The answers record is a reply record, so the spec's question count meets the encoder's field
  /// cap and every id is a legal key.
  func testAFormOfEveryQuestionTheCapAllowsFitsOneReply() throws {
    let items = (0..<FormLimits.maxItems).map {
      #"{"id": "q\#($0)", "text": "t", "type": "integer"}"#
    }
    let spec = try decodeSpec(#"{"items": [\#(items.joined(separator: ","))]}"#)
    let answers = Dictionary(
      uniqueKeysWithValues: spec.questions.map { ($0.id, FormAnswer.number("-9007199254740991")) })
    let bytes = try FormOutcome.submitted(submission: 1, action: "ok", answers: answers)
      .scriptValue(form: 1, spec: spec)!.encoded()

    XCTAssertLessThanOrEqual(bytes.count, ScriptProtocol.maxReplyPayload)
  }

  func testResultShapes() throws {
    let spec = try decodeSpec(
      #"{"items": [{"id": "a", "text": "t", "type": "integer"}, {"id": "b", "text": "t", "type": "string"}, {"id": "c", "text": "t", "type": "boolean"}]}"#
    )

    XCTAssertEqual(
      FormOutcome.submitted(
        submission: 1, action: "ok", answers: ["a": .number("-3"), "b": .text("hi")]
      ).scriptValue(form: 7, spec: spec),
      .record([
        "form": .integer(7), "submission": .integer(1), "action": .string("ok"),
        "answers": .record(["a": .number(-3), "b": .string("hi"), "c": .null]),
      ]))
    XCTAssertEqual(
      FormOutcome.cancelled(action: "cancel").scriptValue(form: 7, spec: spec),
      .record(["form": .integer(7), "outcome": .string("cancelled"), "action": .string("cancel")]))
    XCTAssertEqual(
      FormOutcome.dismissed.scriptValue(form: 7, spec: spec),
      .record(["form": .integer(7), "outcome": .string("dismissed")]))
    XCTAssertNil(FormOutcome.ended.scriptValue(form: 7, spec: spec))
  }

  /// Catches a result that leans on the widgets for its caps. A button that does not validate
  /// submits whatever is filled in, and the reply encoder would cut an overlong string silently.
  func testEveryCapHoldsInTheResultWhateverIsSubmitted() throws {
    let spec = try decodeSpec(
      """
      {"items": [
        {"id": "s", "text": "t", "type": "string"},
        {"id": "t", "text": "t", "type": "text", "validate": {"maxLength": 10}},
        {"id": "c", "text": "t", "type": "color"},
        {"id": "m", "text": "t", "type": "multi", "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}],
         "validate": {"maxItems": 2}},
        {"id": "f", "text": "t", "type": "file", "multiple": true, "validate": {"maxItems": 2}},
        {"id": "p", "text": "t", "type": "file"},
        {"id": "i", "text": "t", "type": "integer"},
        {"id": "o", "text": "t", "type": "choice", "choices": [{"value": "a"}], "other": true}]}
      """)

    let long = String(repeating: "é", count: 5000)
    let result = FormOutcome.submitted(
      submission: -5, action: String(repeating: "x", count: 100),
      answers: [
        "s": .text(long), "t": .text(long), "c": .text("#12345"), "o": .choice(.other(long)),
        "m": picked("a", "b", "c"), "f": .list([long, "/b", "/c"]), "p": .list([long, "/b"]),
        "i": .number("1.5"),
      ]
    ).scriptValue(form: 1, spec: spec)!

    guard case .record(let top) = result, case .record(let answers)? = top["answers"] else {
      return XCTFail("no answers record")
    }

    func size(_ value: ScriptValue?) -> Int {
      guard case .string(let text)? = value else { return -1 }

      return text.utf8.count
    }

    XCTAssertEqual(top["submission"], .integer(0))
    XCTAssertEqual(size(top["action"]), FormLimits.maxIDBytes)
    XCTAssertEqual(size(answers["s"]), FormLimits.maxStringAnswerBytes)
    XCTAssertEqual(size(answers["t"]), 40)
    guard case .record(let typed)? = answers["o"] else { return XCTFail("no free text") }

    XCTAssertEqual(size(typed["other"]), FormLimits.maxOtherBytes)
    XCTAssertEqual(answers["c"], .null)
    XCTAssertEqual(answers["i"], .null)
    XCTAssertEqual(answers["m"], .array([.string("a"), .string("b")]))

    guard case .array(let paths)? = answers["f"] else { return XCTFail("no paths") }

    XCTAssertEqual(paths.count, 2)
    XCTAssertEqual(size(paths[0]), FormLimits.maxPathBytes)
    XCTAssertEqual(size(answers["p"]), FormLimits.maxPathBytes)

    XCTAssertEqual(
      FormAnswerValue.value(spec.questions[2], .text("#ABCDEF")), .string("#abcdefff"))
    XCTAssertLessThanOrEqual(try result.encoded().count, FormLimits.maxResultBytes)
  }
}
