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
}
