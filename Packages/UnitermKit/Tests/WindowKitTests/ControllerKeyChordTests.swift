import AppKit
import AppletKit
import ControllerPackage
import XCTest

@testable import WindowKit

/// A controller's key against the chord a menu item names. They fold keys alike, so a key a chord
/// can hold has a spelling, and two spellings of one key are one chord.
final class ControllerKeyChordTests: XCTestCase {
  /// Catches a controller key that folds differently from a chord. For each character a chord
  /// holds, in a few modifier sets, the controller key made from it is the chord with the same
  /// modifiers, and its canonical spelling reads back as that chord.
  func testEveryKeyAChordHoldsFoldsAsTheChordDoes() throws {
    var keys: [String] = (0x20...0x7E).map { String(UnicodeScalar($0)!) }

    keys += ["\r", "\u{3}", "\t", "\u{1B}", "\u{8}", "\u{7F}", "\u{19}"]
    keys += (0xF700...0xF717).map { String(UnicodeScalar($0)!) }
    keys += ["\u{F727}", "\u{F728}", "\u{F729}", "\u{F72B}", "\u{F72C}", "\u{F72D}"]

    let sets: [(NSEvent.ModifierFlags, ControllerKey.Modifiers)] = [
      ([], []), ([.command], [.command]), ([.command, .shift], [.command, .shift]),
      ([.control, .option], [.control, .option]),
    ]

    for key in keys {
      for (flags, modifiers) in sets {
        let made = try ControllerKey(key: key, modifiers: modifiers)

        XCTAssertEqual(KeyChord(made), KeyChord(key, flags), "U+\(key.unicodeScalars.first!.value)")
        XCTAssertEqual(KeyChord(try ControllerKey(spelling: made.spelling)), KeyChord(key, flags))
      }
    }
  }

  /// Catches two spellings that name two chords, and two chords that share a spelling.
  func testTwoSpellingsOfOneChordAreEqualAndTwoChordsAreNot() throws {
    XCTAssertEqual(
      KeyChord(try ControllerKey(spelling: "cmd-right-brace")),
      KeyChord(try ControllerKey(spelling: "shift-command-right-bracket")))
    XCTAssertEqual(
      KeyChord(try ControllerKey(spelling: "cmd-G")), KeyChord("g", [.command, .shift]))
    XCTAssertNotEqual(
      KeyChord(try ControllerKey(spelling: "cmd-g")), KeyChord(try ControllerKey(spelling: "g")))
  }
}
