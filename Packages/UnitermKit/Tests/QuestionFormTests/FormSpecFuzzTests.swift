import Foundation
import TableTestSupport
import XCTest

@testable import QuestionForm

/// A seeded mutation fuzzer for the spec reader and the pattern parser. Each input is a valid
/// spec with bytes flipped, cut, or inserted.
///
/// `make test-package` runs it at a small count. `make fuzz` runs it under the address sanitizer
/// at a large one, through `UNITERM_FUZZ_ITERATIONS`. `UNITERM_FUZZ_SEED` repeats a run.
///
/// It proves that no mutated spec or pattern traps the reader, and that an accepted spec always
/// has a result that fits one reply. It cannot prove that a refusal names the right field.
final class FormSpecFuzzTests: XCTestCase {
  private var iterations: Int {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_ITERATIONS"].flatMap(Int.init) ?? 300
  }

  private var seed: UInt64 {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x22_0001
  }

  private static let seedSpec = """
    {"title": "T", "items": [
      {"block": "notice", "level": "warning", "text": "n"},
      {"block": "table", "rows": {"a": "b"}},
      {"id": "r", "text": "t", "type": "choice", "choices": [{"value": "a"}, {"value": "b"}], "other": true},
      {"id": "o", "text": "t", "type": "choice", "choices": [{"value": "a", "label": "A", "detail": "d"}],
       "other": true, "default": {"other": "x"}},
      {"id": "m", "text": "t", "type": "multi", "choices": [{"value": "a", "label": "A"}, {"value": "b"}],
       "other": true, "default": ["b", {"other": "x"}], "validate": {"minItems": 1, "maxItems": 3}},
      {"id": "n", "text": "t", "type": "number", "default": 1.5,
       "validate": {"minimum": -1, "multipleOf": 0.1}},
      {"id": "s", "text": "t", "type": "string",
       "validate": {"minLength": 1, "pattern": "^(?:[a-z]+|\\\\d{2,3})\\\\b$"}},
      {"id": "f", "text": "t", "type": "file", "multiple": true, "validate": {"maxItems": 3}},
      {"id": "e", "text": "t", "type": "email", "default": "\\"a b\\"@[IPv6:1:2::192.0.2.1]",
       "validate": {"minLength": 1, "maxLength": 320}},
      {"id": "u", "text": "t", "type": "url", "default": "http://a:b@[v1.x]:80/%20?q#f",
       "validate": {"minLength": 1, "maxLength": 4096}},
      {"id": "d", "text": "t", "type": "date", "default": "2026-12-21"},
      {"id": "w", "text": "t", "type": "date-time", "default": "2026-12-21T15:11:07.25-08:00"},
      {"id": "b", "text": "t", "detail": "d", "type": "boolean", "required": true, "default": true},
      {"id": "x", "text": "t", "type": "text", "multiline": true, "placeholder": "p", "default": "a\\nb",
       "validate": {"maxLength": 100}},
      {"id": "i", "text": "t", "type": "integer", "placeholder": "p", "default": 3,
       "validate": {"minimum": 0, "exclusiveMaximum": 10}},
      {"id": "k", "text": "t", "type": "color", "default": "#1a2B3c"},
      {"id": "p", "text": "t", "type": "file", "mode": "directory", "types": ["public.folder"]}],
     "actions": [{"id": "ok", "role": "primary"}, {"id": "c", "role": "cancel"}]}
    """

  /// Catches a mutated spec that traps the reader, or that is accepted with a result too large for
  /// a reply.
  func testMutatedSpecsReadWithoutTrapping() throws {
    var random = SplitMix64(seed: seed)
    let base = [UInt8](Self.seedSpec.utf8)

    XCTAssertNoThrow(try FormSpecReader.decode(Data(base)))

    for iteration in 0..<iterations {
      var bytes = base

      for _ in 0..<Int(1 + random.next() % 4) { mutate(&bytes, using: &random) }

      guard let spec = try? FormSpecReader.decode(Data(bytes)) else { continue }

      XCTAssertFalse(spec.buttons.isEmpty, "seed \(seed), iteration \(iteration)")
      XCTAssertLessThanOrEqual(spec.questions.count, FormLimits.maxItems)
    }
  }

  /// Catches a reader that assumes a key its type needs is there. Byte mutation cannot reach
  /// that: dropping a whole key and its value takes a cut at both ends, and a renamed key is
  /// refused as unknown. So each question type is read with its required keys alone, and each item
  /// of the seed with one key removed at a time.
  func testSpecsMissingAKeyReadWithoutTrapping() throws {
    let types = [
      "boolean", "choice", "multi", "string", "text", "email", "url", "integer", "number",
      "color", "file", "date", "date-time",
    ]

    for type in types {
      let spec = #"{"items": [{"id": "q", "text": "t", "type": "\#(type)"}]}"#

      _ = try? FormSpecReader.decode(Data(spec.utf8))
    }

    let seeded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(Self.seedSpec.utf8)) as? [String: Any])
    let items = try XCTUnwrap(seeded["items"] as? [[String: Any]])

    for item in items {
      for key in item.keys {
        var cut = item
        var spec = seeded

        cut[key] = nil
        spec["items"] = [cut]
        _ = try? FormSpecReader.decode(try JSONSerialization.data(withJSONObject: spec))
      }
    }
  }

  /// Catches a mutated pattern that traps the parser or the emitter, or that compiles into ICU
  /// text the parser did not mean.
  func testMutatedPatternsParseWithoutTrapping() throws {
    var random = SplitMix64(seed: seed &+ 1)
    let base = [UInt8](#"^(?:[a-z\d]+|\p{Lu}{2,3}|[^\s&&x])(?=\b).*?\u{1F600}\x41$"#.utf8)

    for _ in 0..<iterations {
      var bytes = base

      for _ in 0..<Int(1 + random.next() % 3) { mutate(&bytes, using: &random) }

      guard let source = String(validating: bytes, as: UTF8.self),
        let program = try? PatternProgram(source: source)
      else { continue }

      _ = program.search("abc DEF 12\n", limit: 0.05)
    }
  }

  /// Catches a grammar that traps on a mutated address or URL, such as by an index past the end.
  /// The seeds hold every part each grammar reads, and the inputs that would make a backtracking
  /// matcher slow, the mailbox ones short enough to be scanned.
  func testMutatedAddressesAndURLsReadWithoutTrapping() {
    var random = SplitMix64(seed: seed &+ 2)
    let seeds =
      [
        #""a \"b"@example.com"#, "first.last@[IPv6:1:2::ffff:192.0.2.1]", "a@[tag:content]",
        "a@[192.168.0.1]", longestAddress,
        "https://user:pw@[2001:db8::1]:8080/a%20b?q=/?#frag", "http://[v1.fe80:a]/", "urn:a:b",
      ] + adversarialMailboxes + adversarialURLs

    for iteration in 0..<iterations {
      var bytes = [UInt8](seeds[iteration % seeds.count].utf8)

      for _ in 0..<Int(1 + random.next() % 4) { mutate(&bytes, using: &random) }

      let text = String(decoding: bytes, as: UTF8.self)

      _ = MailboxGrammar.failure(in: text)
      _ = URIGrammar.failure(in: text)
    }
  }

  /// Catches a date reader that traps on a mutated date or time, and an answer written from a
  /// parsed instant that does not read back as the same instant with the same fraction.
  func testMutatedDatesReadWithoutTrapping() throws {
    var random = SplitMix64(seed: seed &+ 3)
    let zones = try ["UTC", "America/Los_Angeles", "Asia/Kathmandu"].map {
      try XCTUnwrap(TimeZone(identifier: $0))
    }
    let seeds = [
      "2026-12-21", "0000-01-02T00:00:00Z", "9999-12-30T23:59:59.999999999+23:59",
      "1500-03-01T12:00:00-07:52", "2016-12-31T23:59:60Z",
    ]

    for iteration in 0..<iterations {
      var bytes = [UInt8](seeds[iteration % seeds.count].utf8)

      for _ in 0..<Int(1 + random.next() % 3) { mutate(&bytes, using: &random) }

      let text = String(decoding: bytes, as: UTF8.self)

      _ = RFC3339.date(text)

      guard case .success(let (instant, _)) = RFC3339.dateTime(text),
        FormInstant.defaultRange.contains(instant.seconds)
      else { continue }

      for zone in zones {
        let answer = try XCTUnwrap(LocalTime.answer(for: instant, in: zone), text)

        XCTAssertEqual(try RFC3339.dateTime(answer).get().instant, instant, "\(text) \(answer)")
      }
    }
  }

  private func mutate(_ bytes: inout [UInt8], using random: inout SplitMix64) {
    guard !bytes.isEmpty else { return }

    let at = Int(random.next() % UInt64(bytes.count))

    switch random.next() % 4 {
    case 0: bytes[at] = UInt8(truncatingIfNeeded: random.next())
    case 1: bytes.insert(UInt8(truncatingIfNeeded: random.next()), at: at)
    case 2: bytes.remove(at: at)
    default: bytes = Array(bytes[..<at])
    }
  }
}
