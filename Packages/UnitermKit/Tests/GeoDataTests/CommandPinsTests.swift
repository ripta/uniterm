import ThemeCore
import XCTest

@testable import GeoData

final class CommandPinsTests: XCTestCase {
  private func patch(
    label: String? = nil, accent: String? = nil, glyph: String? = nil, latitude: Double? = 1,
    longitude: Double? = 2
  ) throws -> PinPatch {
    try CommandPins.patch(
      latitude: latitude, longitude: longitude, label: label, accent: accent, glyph: glyph)
  }

  // MARK: Rules

  /// Catches a text cap that counts graphemes. A family emoji is one grapheme and 25 bytes, so
  /// five of them are five graphemes and 125 bytes. A grapheme count would let a label of any
  /// size through.
  func testTextCapsCountBytesNotGraphemes() throws {
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"

    XCTAssertEqual(family.count, 1)
    XCTAssertEqual(family.utf8.count, 25)
    XCTAssertNoThrow(try patch(label: String(repeating: family, count: 5)))
    XCTAssertThrowsError(try patch(label: String(repeating: family, count: 6)))
    XCTAssertThrowsError(try CommandPins.pinID(String(repeating: "x", count: 65)))
    XCTAssertNoThrow(try CommandPins.pinID(String(repeating: "x", count: 64)))
  }

  /// Catches a label that carries a bidirectional override or a control into the callout, an empty
  /// ID, and an unknown accent.
  func testLabelsAreCleanedAndBadValuesRefused() throws {
    XCTAssertEqual(try patch(label: "a\u{202E}b\u{7}c").label, .set("a b c"))
    XCTAssertEqual(try patch(label: " \u{7} ").label, .set(nil))
    XCTAssertThrowsError(try CommandPins.pinID(""))
    XCTAssertThrowsError(try CommandPins.pinID("a\u{202E}"))
    XCTAssertThrowsError(try patch(accent: "chartreuse"))
    XCTAssertThrowsError(try patch(latitude: 91, longitude: 2))
    XCTAssertThrowsError(try patch(latitude: 1, longitude: .nan))
    XCTAssertThrowsError(try patch(glyph: "no way"))
    XCTAssertThrowsError(try patch(latitude: 1, longitude: nil))
  }

  /// Catches an omitted field that resets a pin, and an empty one that is read as a value. An
  /// omitted field keeps the pin's value, and an empty label, accent, or glyph sets the default.
  func testOmittedKeepsAndEmptyResets() throws {
    let kept = try CommandPins.patch(
      latitude: nil, longitude: nil, label: nil, accent: nil, glyph: nil)

    XCTAssertEqual(kept, PinPatch())

    let reset = try CommandPins.patch(
      latitude: nil, longitude: nil, label: "", accent: "", glyph: "")

    XCTAssertEqual(reset.label, .set(nil))
    XCTAssertEqual(reset.accent, .set(nil))
    XCTAssertEqual(reset.glyph, .set(nil))
    XCTAssertNil(reset.coordinate)

    let set = try patch(label: "One", accent: "peach", glyph: "T")

    XCTAssertEqual(set.label, .set("One"))
    XCTAssertEqual(set.accent, .set(ThemeToken(accent: "peach")))
    XCTAssertEqual(set.glyph, .set(PinGlyph("T")))
  }

  // MARK: Prefixes

  /// Catches a prefix that matches without a slash boundary, one equal to an ID, and one so long
  /// that no ID could be longer. Bytes are compared as bytes, so a canonically equivalent spelling
  /// is another ID.
  func testAPrefixMatchesAtASlashBoundaryOnly() throws {
    let scope = try CommandPins.scope("trucks")

    XCTAssertEqual(scope.scope, "trucks/")
    XCTAssertEqual(try CommandPins.scope("trucks/").scope, "trucks/")
    XCTAssertTrue(scope.matches("trucks/7"))
    XCTAssertTrue(scope.matches("trucks/a/b"))
    XCTAssertFalse(scope.matches("trucks"))
    XCTAssertFalse(scope.matches("trucks/"))
    XCTAssertFalse(scope.matches("trucks2/7"))
    XCTAssertFalse(scope.matches("Trucks/7"))

    let decomposed = try CommandPins.scope("caf\u{65}\u{301}")

    XCTAssertFalse(decomposed.matches("caf\u{E9}/1"))
    XCTAssertTrue(decomposed.matches("caf\u{65}\u{301}/1"))

    XCTAssertThrowsError(try CommandPins.scope(""))
    XCTAssertThrowsError(try CommandPins.scope("/"))
    XCTAssertThrowsError(try CommandPins.scope("a\u{202E}"))
  }

  /// Catches a prefix that passes the limit and leaves no room for an ID byte. The longest prefix
  /// gives a scope under the ID bound, with or without its own slash, and one byte more is
  /// refused. An ID of the longest length then fits past the longest scope.
  func testTheLongestPrefixLeavesRoomForAnIDByte() throws {
    let limit = CommandPinLimits.maxPrefixBytes

    XCTAssertEqual(limit, CommandPinLimits.maxIDBytes - 2)

    for prefix in [
      String(repeating: "x", count: limit), String(repeating: "x", count: limit - 1) + "/",
    ] {
      let scope = try CommandPins.scope(prefix)
      let room = CommandPinLimits.maxIDBytes - scope.scope.utf8.count
      let id = scope.scope + String(repeating: "y", count: room)

      XCTAssertLessThan(scope.scope.utf8.count, CommandPinLimits.maxIDBytes)
      XCTAssertEqual(id.utf8.count, CommandPinLimits.maxIDBytes)
      XCTAssertTrue(scope.matches(id))
      XCTAssertNoThrow(try CommandPins.pinID(id))
    }

    for prefix in [
      String(repeating: "x", count: limit + 1), String(repeating: "x", count: limit) + "/",
    ] {
      XCTAssertThrowsError(try CommandPins.scope(prefix), "\(prefix.utf8.count) bytes")
      XCTAssertNil(PinIDScope(prefix: prefix))
    }
  }

  // MARK: Sizing

  /// Catches a cap that does not follow the smallest bound. The frame binds here, and a larger
  /// frame lifts the cap until the value bound binds.
  func testThePerCommandCapIsTheSmallestBound() {
    let bytes = CommandFrameSizing.pinsFitting(
      frameBytes: CommandFrameSizing.frameBytes, maxValues: .max / 2,
      retainedBytes: CommandFrameSizing.retainedBytes)
    let values = CommandFrameSizing.pinsFitting(
      frameBytes: .max / 2, maxValues: 2_064, retainedBytes: .max / 2)
    let retained = CommandFrameSizing.pinsFitting(
      frameBytes: .max / 2, maxValues: .max / 2, retainedBytes: 100_000)

    XCTAssertEqual(CommandPinLimits.maxPinsPerCommand, bytes)
    XCTAssertEqual(values, 100)
    XCTAssertEqual(
      retained, (100_000 - CommandFrameSizing.envelopeBytes) / CommandFrameSizing.worstPinBytes)
  }
}
