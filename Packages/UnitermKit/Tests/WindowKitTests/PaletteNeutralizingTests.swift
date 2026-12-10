import XCTest

@testable import WindowKit

/// A sequence of scalars that counts how many the reader pulls.
private final class CountingScalars: Sequence, IteratorProtocol {
  private(set) var pulled = 0
  private let total: Int
  private let scalar: Unicode.Scalar

  init(total: Int, scalar: Unicode.Scalar = "a") {
    self.total = total
    self.scalar = scalar
  }

  func next() -> Unicode.Scalar? {
    guard pulled < total else { return nil }

    pulled += 1

    return scalar
  }
}

final class PaletteNeutralizingTests: XCTestCase {
  /// Catches a neutralizer that reads a whole program-set title before it cuts to the cap. A title
  /// of a million scalars costs a pass over all of them, on whichever thread neutralizes it. The
  /// reader stops once it holds more than the cap.
  func testNeutralizingStopsReadingAtItsCap() {
    let scalars = CountingScalars(total: 1_000_000)
    let result = PaletteText.neutralized(scalars: scalars)

    XCTAssertEqual(result.unicodeScalars.count, PaletteText.maximumLength)
    XCTAssertLessThanOrEqual(scalars.pulled, PaletteText.maximumLength + 2)
  }

  /// Catches a join of details that builds one unbounded string first. Many long parts read no more
  /// than the cap, and the parts read as if a space joined them.
  func testJoiningDetailsStopsReadingAtTheCapToo() {
    let parts = Array(repeating: String(repeating: "d", count: 100_000), count: 50)
    let result = PaletteText.neutralized(joining: parts)

    XCTAssertEqual(result.unicodeScalars.count, PaletteText.maximumLength)
    XCTAssertEqual(PaletteText.neutralized(joining: ["a", "b\nc", " d "]), "a b c d")
    XCTAssertEqual(PaletteText.neutralized(joining: []), "")
  }

  /// Catches a cut that leaves a space dangling at the end of a row. The cut can land on a break, so
  /// the end is trimmed after it.
  func testACutThatLandsOnASpaceIsTrimmed() {
    let text = String(repeating: "a", count: PaletteText.maximumLength - 1) + " tail"
    let result = PaletteText.neutralized(text)

    XCTAssertEqual(result, String(repeating: "a", count: PaletteText.maximumLength - 1))
  }

  /// Catches the cap counting characters. One letter with thousands of combining marks is one
  /// character and many scalars.
  func testTheCapCountsScalars() {
    let text = "e" + String(repeating: "\u{0301}", count: 5_000)

    XCTAssertEqual(PaletteText.neutralized(text).unicodeScalars.count, PaletteText.maximumLength)
  }

  /// Catches a change to what neutralizing keeps below the cap: breaks collapse, bidirectional
  /// controls go, and a joiner inside an emoji sequence stays.
  func testShortTextIsNeutralizedAsBefore() {
    XCTAssertEqual(PaletteText.neutralized("  a\u{202E}b\tc\n\nd  "), "ab c d")
    XCTAssertEqual(
      PaletteText.neutralized("\u{1F468}\u{200D}\u{1F469}"), "\u{1F468}\u{200D}\u{1F469}")
    XCTAssertEqual(PaletteText.neutralized("a\u{200D}"), "a")
    XCTAssertEqual(PaletteText.tabTitle(" \u{200B} "), "Untitled")
  }
}
