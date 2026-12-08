import AppletKit
import XCTest

@testable import WindowKit

/// What the Pane Inspector draws for a value a program may have set. The escape set belongs to
/// `LaunchApprovalText`, so these tests prove how the inspector uses it, not the set itself.
final class InspectorTextTests: XCTestCase {
  /// Catches a value that can fake a line, reorder text, or hide a scalar. A newline, a bidi
  /// override, a control character, a zero-width space, and a joiner each draw as one visible
  /// escape, and the drawn text holds none of the raw scalars.
  func testUnsafeScalarsDrawAsVisibleEscapes() {
    let drawn = InspectorText.plain("a\nb\u{202E}c\u{7}d\u{200B}e\u{200D}f").text

    XCTAssertEqual(drawn, "a\\nb\\u{202E}c\\u{7}d\\u{200B}e\\u{200D}f")

    for raw in ["\n", "\u{202E}", "\u{7}", "\u{200B}", "\u{200D}"] {
      XCTAssertFalse(drawn.contains(raw))
    }
  }

  /// Catches a second copy of the escape set: whatever the shared helper draws, the inspector draws
  /// the same for a joined emoji sequence.
  func testAJoinedEmojiDrawsAsTheSharedHelperDrawsIt() {
    let family = "\u{1F468}\u{200D}\u{1F469}"

    XCTAssertEqual(InspectorText.plain(family).text, LaunchApprovalText.escaped(family))
  }

  /// Catches a JSON string that is escaped twice or not at all. A raw U+202E and a raw newline in a
  /// key and in a string value each draw as one escape, not as an escape of an escape.
  func testAPayloadEscapesEachKeyAndStringOnce() {
    let value = JSONValue.object(["k\u{202E}ey": .string("line\nbreak")])

    XCTAssertEqual(
      InspectorText.json(value).text, "{\n  \"k\\u{202E}ey\": \"line\\nbreak\"\n}")
  }

  /// Catches a quote or backslash that reads as a JSON delimiter. A value `a"b\c` draws with the
  /// quote escaped by one backslash and the backslash doubled, so the string cannot end early and
  /// the panel's own escapes read apart from the program's.
  func testAQuoteAndABackslashCannotReadAsDelimiters() {
    let drawn = InspectorText.json(.string("a\"b\\c")).text

    XCTAssertEqual(drawn, "\"a\\\"b\\\\c\"")

    let closing = InspectorText.json(.string("\", \"injected\": \"")).text

    XCTAssertEqual(closing, "\"\\\", \\\"injected\\\": \\\"\"")
  }

  /// Catches a cap that cuts inside a scalar or an escape, or one that miscounts what it cut. The
  /// cut lands on a scalar boundary of the source, and the count is source bytes.
  func testTheCapCutsOnAScalarBoundaryAndSaysHowMuch() {
    let text = String(repeating: "\u{00E9}", count: 10)

    let drawn = InspectorText.plain(text, cap: 7)

    XCTAssertEqual(drawn.text, String(repeating: "\u{00E9}", count: 3))
    XCTAssertEqual(drawn.cutBytes, 20 - 6)

    let escapes = InspectorText.plain(String(repeating: "\n", count: 10), cap: 3)

    XCTAssertEqual(escapes.text, "\\n\\n\\n")
    XCTAssertEqual(escapes.cutBytes, 7)
  }

  /// Catches a renderer whose work grows with the value. The work is bounded by structure: a
  /// payload of a million entries and one of ten megabytes each draw no more than the cap allows,
  /// and each says what it cut.
  func testTheCapBoundsWhatIsDrawnNoMatterHowLargeTheValueIs() {
    let big = JSONValue.string(String(repeating: "x", count: 10_000_000))
    let drawnBig = InspectorText.json(big)

    XCTAssertLessThanOrEqual(drawnBig.text.utf8.count, InspectorText.cap + 8)
    XCTAssertEqual(drawnBig.cutBytes, 10_000_000 - InspectorText.cap)

    let many = JSONValue.array(Array(repeating: .null, count: 1_000_000))
    let drawnMany = InspectorText.json(many, cap: 100)

    XCTAssertLessThan(drawnMany.text.utf8.count, 1_000)

    let object = JSONValue.object(
      Dictionary(uniqueKeysWithValues: (0..<5_000).map { ("key\($0)", JSONValue.string("v")) }))
    let drawnObject = InspectorText.json(object, cap: 200)

    XCTAssertLessThan(drawnObject.text.utf8.count, 4_000)
    XCTAssertGreaterThan(drawnObject.cutBytes, 0)
  }

  /// Catches verbatim bytes that are not shown as hex when they are not UTF-8, and UTF-8 ones that
  /// are. A cap that cuts inside a scalar at the end does not turn text into hex.
  func testVerbatimBytesShowAsTextWhenUTF8AndAsHexWhenNot() {
    XCTAssertEqual(InspectorText.bytes(Data("caf\u{00E9}\n".utf8)).text, "caf\u{00E9}\\n")

    let binary = Data([0xFF, 0x00, 0x41, 0x80])

    XCTAssertEqual(InspectorText.bytes(binary).text, "ff 00 41 80")

    let text = Data(String(repeating: "\u{00E9}", count: 4).utf8)
    let cut = InspectorText.bytes(text, cap: 5)

    XCTAssertEqual(cut.text, "\u{00E9}\u{00E9}")
    XCTAssertEqual(cut.cutBytes, 3)

    XCTAssertEqual(
      InspectorText.hex(Data(repeating: 0xAB, count: 17)).split(separator: "\n").count, 2)
  }

  /// Catches a Copy that copies what the panel draws. The copy is the whole raw value: pretty JSON
  /// with no escapes, UTF-8 verbatim as text, and anything else as the hex the panel shows.
  func testCopyTextIsTheFullRawValue() {
    let value = JSONValue.object(["a\u{202E}": .string("x\ny"), "b": .number(1)])

    XCTAssertEqual(
      InspectorText.copyText(of: value), "{\n  \"a\u{202E}\" : \"x\\ny\",\n  \"b\" : 1\n}")

    XCTAssertEqual(InspectorText.copyText(of: Data("raw\n".utf8)), "raw\n")
    XCTAssertEqual(InspectorText.copyText(of: Data([0xFF, 0x01])), "ff 01")
  }

  /// Catches a wide object that is sorted whole before it is cut, or one whose cut is miscounted.
  /// The drawn keys are the smallest in order, and the cut is the bytes of every field left out.
  func testAWideObjectDrawsItsSmallestKeysAndCountsTheRest() {
    let fields = Dictionary(
      uniqueKeysWithValues: (0..<1_000).map {
        (String(format: "k%04d", $0), JSONValue.string("vv"))
      })

    let drawn = InspectorText.json(.object(fields), cap: 40)
    let lines = drawn.text.split(separator: "\n")

    XCTAssertTrue(lines[1].contains("\"k0000\""), "\(lines[1])")
    XCTAssertTrue(lines[2].contains("\"k0001\""), "\(lines[2])")

    let total = 1_000 * (5 + 2)
    let drawnKeys = lines.filter { $0.contains("\"k0") }.count

    XCTAssertEqual(drawn.cutBytes, total - drawnKeys * 7)
    XCTAssertEqual(
      InspectorText.smallest(3, of: fields.keys), ["k0000", "k0001", "k0002"])
  }
}
