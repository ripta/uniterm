import XCTest

@testable import ControllerPackage

/// The spelling of a key a controller binds. A stored approval holds these spellings, so a spelling
/// that changed meaning would widen an approval with no consent.
final class ControllerKeyTests: XCTestCase {
  private func key(_ spelling: String) throws -> ControllerKey {
    try ControllerKey(spelling: spelling)
  }

  /// Catches a canonical spelling that moves. The expected texts are written out here, apart from
  /// the table that makes them, so a changed name or modifier order fails.
  func testCanonicalSpellingsAreFixed() throws {
    let cases: [(String, String)] = [
      ("right", "right"), ("page-down", "page-down"), ("space", "space"), ("f5", "f5"),
      ("cmd-shift-g", "cmd-shift-g"), ("shift-cmd-g", "cmd-shift-g"),
      ("opt-ctrl-cmd-shift-a", "cmd-ctrl-opt-shift-a"),
      ("command-left-bracket", "cmd-left-bracket"),
      ("control-alt-x", "ctrl-opt-x"), ("cmd--", "cmd--"), ("cmd-shift--", "cmd-shift--"),
      ("-", "-"), ("cmd-=", "cmd-="), ("cmd-.", "cmd-."), ("cmd-/", "cmd-/"),
      ("cmd-G", "cmd-shift-g"), ("cmd-+", "cmd-shift-="),
      ("cmd-right-brace", "cmd-shift-right-bracket"),
      ("cmd-left-paren", "cmd-shift-9"), ("cmd-pipe", "cmd-shift-backslash"),
      ("cmd-double-quote", "cmd-shift-quote"), ("cmd-tilde", "cmd-shift-backtick"),
      ("cmd-hash", "cmd-shift-3"), ("cmd-?", "cmd-shift-/"), ("cmd-_", "cmd-shift--"),
      ("é", "é"), ("cmd-É", "cmd-shift-é"),
    ]

    for (written, canonical) in cases {
      XCTAssertEqual(try key(written).spelling, canonical, written)
      XCTAssertEqual(try key(canonical).spelling, canonical, "\(canonical) is not stable")
    }
  }

  /// Catches two spellings of one chord comparing unequal, which would ask the user again for a key
  /// they approved, and two chords comparing equal, which would widen an approval.
  func testTwoSpellingsOfOneChordAreEqualAndTwoChordsAreNot() throws {
    XCTAssertEqual(try key("cmd-shift-g"), try key("shift-command-g"))
    XCTAssertEqual(try key("cmd-G"), try key("cmd-shift-g"))
    XCTAssertEqual(try key("cmd-right-brace"), try key("cmd-shift-right-bracket"))
    XCTAssertEqual(try key("left-bracket"), try key("left-bracket"))
    XCTAssertEqual(
      Set([try key("alt-x"), try key("opt-x"), try key("option-x")]).count, 1)

    XCTAssertNotEqual(try key("cmd-g"), try key("ctrl-g"))
    XCTAssertNotEqual(try key("g"), try key("shift-g"))
    XCTAssertNotEqual(try key("left"), try key("left-bracket"))
    XCTAssertNotEqual(try key("cmd--"), try key("cmd-="))
  }

  /// Catches a key that a key chord can hold and the spelling cannot name. Every printable ASCII
  /// character, each special key, and the function keys must have a spelling that reads back as
  /// the same key.
  func testEveryKeyAChordCanHoldHasASpelling() throws {
    var held: [String] = (0x20...0x7E).map { String(UnicodeScalar($0)!) }

    held += ["\r", "\u{3}", "\t", "\u{1B}", "\u{8}", "\u{7F}", "\u{19}"]
    held += (0xF700...0xF703).map { String(UnicodeScalar($0)!) }
    held += (0xF704...0xF717).map { String(UnicodeScalar($0)!) }
    held += ["\u{F727}", "\u{F728}", "\u{F729}", "\u{F72B}", "\u{F72C}", "\u{F72D}"]

    for text in held {
      let made = try ControllerKey(key: text)

      XCTAssertEqual(
        try ControllerKey(spelling: made.spelling), made, "U+\(text.unicodeScalars.first!.value)")
      XCTAssertFalse(made.spelling.contains(" "), made.spelling)
      XCTAssertFalse(
        made.spelling.contains(where: { "[](){}\"',;`~#|\\".contains($0) }),
        "\(made.spelling) holds a character a keyword cannot")
    }
  }

  /// Catches a key a keyword spells that reads as nothing, and a modifier named twice.
  func testAnUnknownKeyAndARepeatedModifierAreRefused() {
    for bad in [
      "", "cmd-", "shift", "cmd-shift", "hyper-g", "cmd-cmd-g", "page", "f21", "f0", "gg",
      "cmd-shift-", "cmd- g", String(repeating: "a", count: 60),
    ] {
      XCTAssertThrowsError(try ControllerKey(spelling: bad), bad)
    }

    XCTAssertThrowsError(try ControllerKey(key: "\u{1}"))
    XCTAssertThrowsError(try ControllerKey(key: ""))
    XCTAssertThrowsError(try ControllerKey(key: "ab"))
  }

  /// Catches a digit, Return, Escape, Home, or End that a controller cannot bind as itself, and a
  /// Shift-needing digit that matches the plain one. A layout whose digit row needs Shift, such as
  /// AZERTY, sends Shift with the digit, which is another key than the plain digit the presenter
  /// binds. That is why typed numbers do not reach it there.
  func testTheDigitRowAndTheGoToSlideKeysSpellAsThemselvesAndAShiftedDigitIsAnotherKey() throws {
    for digit in 0...9 {
      let spelled = try key("\(digit)")

      XCTAssertEqual(spelled.spelling, "\(digit)")
      XCTAssertEqual(spelled.modifiers, [])
      XCTAssertNotEqual(spelled, try ControllerKey(key: "\(digit)", modifiers: .shift))
    }

    for name in ["return", "escape", "home", "end"] {
      XCTAssertEqual(try key(name).spelling, name)
      XCTAssertEqual(try key(name).modifiers, [])
    }

    XCTAssertEqual(try ControllerKey(key: "&").spelling, "shift-7")
  }
}
