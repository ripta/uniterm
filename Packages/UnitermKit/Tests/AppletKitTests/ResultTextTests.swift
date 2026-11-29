import AppletKit
import XCTest

/// The two text forms a result is kept in. These prove the mapping from a value to bytes and the
/// bounds both forms share. The Janet form is parsed back by Janet's own reader in
/// `DeclaredScriptFuzzTests`, and a real page's values are checked in the browser's tests.
final class ResultTextTests: XCTestCase {
  private func text(_ value: ResultValue, _ kind: AppletCallerKind) throws -> String {
    String(decoding: try ResultText.write(value, as: kind, maxBytes: 1 << 20), as: UTF8.self)
  }

  /// Catches a mapping that differs between forms, or one that writes a key as a keyword, a null as
  /// nil, or a non-finite number as a number a reader cannot hold.
  func testTheMappingIsFixedInBothForms() throws {
    let value = ResultValue.object([
      "a": .null, "foo bar": .bool(true), "nan": .number(.nan), "inf": .number(.infinity),
      "ninf": .number(-.infinity), "list": .array([.number(1), .number(-2.5), .string("x")]),
    ])

    XCTAssertEqual(
      try text(value, .script),
      #"{"a" :null "foo bar" true "inf" "Infinity" "list" [1 -2.5 "x"] "nan" "NaN" "ninf" "-Infinity"}"#
    )
    XCTAssertEqual(
      try text(value, .driver),
      #"{"a":null,"foo bar":true,"inf":"Infinity","list":[1,-2.5,"x"],"nan":"NaN","ninf":"-Infinity"}"#
    )
  }

  /// Catches a double that loses digits. Each prints in the fewest digits that read back as the same
  /// value, so 0.1, the smallest subnormal, and the largest finite double survive a text round trip.
  func testDoublesPrintInTheirShortestExactForm() throws {
    for value in [0.1, 5e-324, 1.7976931348623157e308, -0.0, 1e16, 123456789.125, 2.0e-10] {
      for kind in [AppletCallerKind.script, .driver] {
        let printed = try text(.number(value), kind)

        XCTAssertEqual(Double(printed), value, "\(printed) as \(kind)")
      }
    }

    XCTAssertEqual(try text(.number(-0.0), .script), "-0.0")
    XCTAssertEqual(try text(.number(3), .script), "3")
  }

  /// Catches a nesting cap that differs between forms, and a result that is written past the cap
  /// before it is refused.
  func testANestingPastTheCapAndATextPastTheByteCapAreRefusedInBothForms() {
    var deep = ResultValue.null

    for _ in 0...ResultText.maxDepth + 1 { deep = .array([deep]) }

    for kind in [AppletCallerKind.script, .driver] {
      XCTAssertThrowsError(try ResultText.write(deep, as: kind, maxBytes: 1 << 20)) {
        XCTAssertEqual($0 as? ResultText.Failure, .tooDeep)
      }

      XCTAssertThrowsError(
        try ResultText.write(
          .array([.string(String(repeating: "x", count: 5000))]), as: kind, maxBytes: 1000)
      ) {
        XCTAssertEqual($0 as? ResultText.Failure, .tooLarge)
      }
    }
  }

  /// Catches control characters that are written raw in either form, which would end a driver's line
  /// or break the Janet reader.
  func testControlCharactersAreEscapedInBothForms() throws {
    let value = ResultValue.string("a\u{0}b\u{1F}\"\\\n\u{7F}")

    XCTAssertEqual(try text(value, .script), "\"a\\x00b\\x1f\\\"\\\\\\n\\x7f\"")
    XCTAssertEqual(try text(value, .driver), "\"a\\u0000b\\u001f\\\"\\\\\\n\\u007f\"")
  }
}
