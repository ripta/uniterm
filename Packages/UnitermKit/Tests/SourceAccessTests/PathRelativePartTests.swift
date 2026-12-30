import XCTest

@testable import SourceAccess

/// The part of a base folder below a granted one, which a lookup of a slide's image walks.
final class PathRelativePartTests: XCTestCase {
  /// Catches the base folder's spelling being used to start the walk. The caller's spelling folds to
  /// the folder on a case-insensitive volume, and the walk still starts at the canonical one. A base
  /// folder that only a case-insensitive volume would put inside is outside on one that tells case
  /// apart.
  func testTheRelativePartKeepsTheCallersSpellingAndTheFolderIsCanonical() {
    let insensitive = PathComparison(isCaseSensitive: false)

    XCTAssertEqual(insensitive.relativePart(of: "/G/sub/deck", inside: "/g"), ["sub", "deck"])
    XCTAssertNil(PathComparison(isCaseSensitive: true).relativePart(of: "/G/sub", inside: "/g"))
    XCTAssertEqual(PathComparison.exact.relativePart(of: "/g", inside: "/g"), [])
    XCTAssertNil(PathComparison.exact.relativePart(of: "/gx/a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g/../a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g/./a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g//a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g/a\u{1}b", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "relative", inside: "/g"))
  }

  /// Catches a name that starts with a combining mark hiding the slash before it. The protected
  /// place that holds such a name is then not found, and a scope on the home folder reaches it.
  func testAMarkedNameInAProtectedPlaceIsStillInThatPlace() {
    let places = ProtectedLocations(home: "/Users/pat")

    for below in ["Documents/\u{301}a", "Documents/\u{301}d/inner"] {
      let names = PathComparison.plainComponents(of: "/Users/pat/" + below) ?? []

      XCTAssertEqual(
        places.place(holding: names, strictlyInside: ["Users", "pat"]),
        ["Users", "pat", "Documents"], below)
    }
  }

  /// Catches a `..` hidden before a marked name, which would read as part of one plain name.
  func testAMarkedNameDoesNotHideADotDot() {
    XCTAssertNil(PathComparison.plainComponents(of: "/g/../\u{301}a"))
  }

  /// Catches names coming to be compared as bytes, which would end an approval that was written
  /// with the other spelling of a name.
  func testBothSpellingsOfANameAreInsideOneFolder() {
    XCTAssertEqual(
      PathComparison.exact.relativePart(of: "/g/cafe\u{301}/a", inside: "/g/caf\u{E9}"), ["a"])
    XCTAssertEqual(
      PathComparison.exact.relativePart(of: "/g/caf\u{E9}/a", inside: "/g/cafe\u{301}"), ["a"])
  }

  /// Catches a home folder that leads to the root coming to add a place, since a test of names
  /// inside the root holds for every place.
  func testAHomeThatResolvesToTheRootAddsNoPlace() {
    let places = ProtectedLocations(home: "/Users/pat")
    let added = places.adding(resolvedHome: "/")

    func named(_ list: ProtectedLocations) -> [[String]] {
      list.entries.compactMap { $0.path.flatMap(PathComparison.plainComponents(of:)) }
    }

    XCTAssertEqual(named(added), named(places))
  }
}
