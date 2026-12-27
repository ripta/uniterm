import XCTest

@testable import FileExplorerApplet

/// A folder's place worked out from its path's text. No test here touches the disk, as the type
/// does not.
final class FolderPathTests: XCTestCase {
  private func crumbs(_ path: String, realPath: String? = nil) -> [String]? {
    FolderPath.standing(at: path, realPath: realPath)?.crumbs.map(\.path)
  }

  /// Catches a breadcrumb that leads somewhere other than the folder it names, and an enclosing
  /// folder above the root.
  func testEachFolderOnTheWayIsACrumb() {
    XCTAssertEqual(crumbs("/"), ["/"])
    XCTAssertEqual(crumbs("/a/b/c"), ["/", "/a", "/a/b", "/a/b/c"])
    XCTAssertEqual(crumbs("//a///b/"), ["/", "/a", "/a/b"])
    XCTAssertEqual(
      FolderPath.standing(at: "/a/b", realPath: nil)?.crumbs.map(\.name), ["/", "a", "b"])

    XCTAssertNil(FolderPath.standing(at: "/", realPath: nil)?.enclosing)
    XCTAssertEqual(FolderPath.standing(at: "/a", realPath: nil)?.enclosing, "/")
    XCTAssertEqual(FolderPath.standing(at: "/a/b/", realPath: nil)?.enclosing, "/a")
  }

  /// Catches a path with `..` cut as text, which names another folder than the one that holds it,
  /// and a link's target shown in place of a path that needs no resolving.
  func testAPathWithDotsStandsWhereItsListingFoundIt() {
    XCTAssertNil(crumbs("/a/link/.."))
    XCTAssertNil(crumbs("/a/./b"))
    XCTAssertEqual(crumbs("/a/link/..", realPath: "/x/y"), ["/", "/x", "/x/y"])
    XCTAssertEqual(crumbs("/a/link", realPath: "/x/y"), ["/", "/a", "/a/link"])
    XCTAssertEqual(crumbs("/a/..b"), ["/", "/a", "/a/..b"])
  }

  /// Catches the wrong row picked after a move up, or one picked for a folder that does not hold
  /// this one.
  func testTheChildOfAnAncestorLeadsBackDown() throws {
    let place = try XCTUnwrap(FolderPath.standing(at: "/a/b/c", realPath: nil))

    XCTAssertEqual(place.child(of: "/"), "a")
    XCTAssertEqual(place.child(of: "/a"), "b")
    XCTAssertEqual(place.child(of: "/a/b"), "c")
    XCTAssertNil(place.child(of: "/a/b/c"))
    XCTAssertNil(place.child(of: "/synthetic/home"))
  }

  /// Catches a path cut by characters, where a name that starts with a combining mark joins the
  /// slash before it and the folder above goes missing.
  func testANameThatStartsWithACombiningMarkIsItsOwnFolder() throws {
    let path = "/s/a/\u{301}x"
    let place = try XCTUnwrap(FolderPath.standing(at: path, realPath: nil))

    XCTAssertEqual(place.crumbs.map(\.name), ["/", "s", "a", "\u{301}x"])
    XCTAssertEqual(place.enclosing, "/s/a")
    XCTAssertEqual(place.child(of: "/s/a"), "\u{301}x")
    XCTAssertEqual(FileExplorerFolder(path: path, state: .shown).title, "\u{301}x")
  }

  /// Catches a saved folder refused as relative because a combining mark follows its first slash.
  func testASavedFolderThatStartsWithACombiningMarkRestores() throws {
    let description = FileExplorerDescription.description(
      trees: [FileExplorerDescription.tree(folder: "/\u{301}x")], selected: 0)

    XCTAssertEqual(try FileExplorerDescription.restore(description).folders, ["/\u{301}x"])
  }

  func testNamesAreAppendedWithOneSlash() {
    XCTAssertEqual(FolderPath.appending("x", to: "/"), "/x")
    XCTAssertEqual(FolderPath.appending("x", to: "/a"), "/a/x")
    XCTAssertEqual(FolderPath.appending("x", to: "/a/"), "/a/x")
    XCTAssertTrue(FolderPath.same("/a/b", "//a/b/"))
    XCTAssertFalse(FolderPath.same("/a/b", "/a/B"))
  }
}
