import Foundation
import PathNames
import XCTest

/// The split of a path at its slash bytes. Names are held to their bytes here, since `String`
/// equality would take two spellings of a name as one.
final class PathNamesTests: XCTestCase {
  /// The marks that join the slash before them into one character: a combining mark, a zero-width
  /// joiner, and a variation selector.
  private let marks = ["\u{301}", "\u{200D}", "\u{FE0F}"]

  private func assertSplits(
    _ path: String, into names: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    let bytes = names.map { Data($0.utf8) }

    XCTAssertEqual(
      PathNames.keepingEmpty(path).map { Data($0.utf8) }, bytes, path, file: file, line: line)
    XCTAssertEqual(PathNames.keepingEmpty(Data(path.utf8)), bytes, path, file: file, line: line)

    let named = bytes.filter { !$0.isEmpty }

    XCTAssertEqual(
      PathNames.droppingEmpty(path).map { Data($0.utf8) }, named, path, file: file, line: line)
    XCTAssertEqual(PathNames.droppingEmpty(Data(path.utf8)), named, path, file: file, line: line)
  }

  /// Catches a split by characters, which gives one name for a `..` or a link and the name after
  /// it.
  func testAMarkAfterASlashDoesNotHideIt() {
    for mark in marks {
      assertSplits("../\(mark)x", into: ["..", "\(mark)x"])
      assertSplits("link/\(mark)x", into: ["link", "\(mark)x"])
      assertSplits("/\(mark)x/y", into: ["", "\(mark)x", "y"])
    }
  }

  /// Catches a name ending in U+0600, which joins the slash after it, swallowing that slash.
  func testANameEndingInAPrependedMarkDoesNotHideTheSlashAfterIt() {
    assertSplits("a\u{600}/b", into: ["a\u{600}", "b"])
    assertSplits("\u{600}/", into: ["\u{600}", ""])
  }

  /// Catches empty names lost from the form that keeps them, or kept in the other.
  func testEmptyNamesAreKeptByOneFormAndDroppedByTheOther() {
    assertSplits("", into: [""])
    assertSplits("/", into: ["", ""])
    assertSplits("//a//b/", into: ["", "", "a", "", "b", ""])
  }

  /// Catches an absolute path taken as relative because its first name starts with a mark, or a
  /// relative one taken as absolute.
  func testAPathIsAbsoluteByItsFirstByte() {
    for path in ["/", "/a"] + marks.map({ "/\($0)a" }) {
      XCTAssertTrue(PathNames.isAbsolute(path), path)
      XCTAssertTrue(PathNames.isAbsolute(Data(path.utf8)), path)
    }

    for path in ["", "a", "a/b", "\u{301}/a"] {
      XCTAssertFalse(PathNames.isAbsolute(path), path)
    }
  }

  /// Catches a slash that a mark hides being missed in what should be one name.
  func testAHiddenSlashIsStillASlash() {
    for path in ["a/b", "a/\u{301}b", "a\u{600}/"] {
      XCTAssertTrue(PathNames.holdsSlash(path), path)
    }

    XCTAssertFalse(PathNames.holdsSlash("a\u{301}b"))
  }
}
