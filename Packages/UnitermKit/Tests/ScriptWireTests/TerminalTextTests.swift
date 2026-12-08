import XCTest

@testable import ScriptWire

/// The one guard that keeps a control character out of a line the command prints. A copy that let
/// an escape or a line break through would let hostile refusal text rewrite the terminal.
final class TerminalTextTests: XCTestCase {
  func testPrintableReplacesControlsAndLineSeparatorsWithSpaces() {
    let cases: [(String, String)] = [
      ("plain text", "plain text"),
      ("a\nb", "a b"),
      ("a\r\nb", "a  b"),
      ("a\u{1B}[31mb", "a [31mb"),
      ("a\u{7}b\u{0}c", "a b c"),
      ("a\u{85}b", "a b"),
      ("a\u{2028}b\u{2029}c", "a b c"),
      ("tab\there", "tab here"),
      ("caf\u{E9} \u{1F600}", "caf\u{E9} \u{1F600}"),
      ("", ""),
    ]

    for (input, expected) in cases {
      XCTAssertEqual(TerminalText.printable(input), expected, "input \(input.debugDescription)")
    }
  }
}
