import XCTest

@testable import FileExplorerApplet

/// The titles of tabs, from their folders' paths.
final class FolderTabTitlesTests: XCTestCase {
  private func assertTitles(
    _ paths: [String], _ titles: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(FolderTabTitles.titles(for: paths), titles, file: file, line: line)
  }

  /// Catches two tabs that read alike while their folders differ, and a title that shows more of
  /// its path than it takes to tell them apart.
  func testFoldersThatShareANameShowMoreOfTheirPathsUntilTheyDiffer() {
    assertTitles(["/w/uniterm", "/w/notes"], ["uniterm", "notes"])
    assertTitles(["/w/uniterm/spec", "/w/other/spec"], ["uniterm/spec", "other/spec"])
    assertTitles(["/a/x/y/spec", "/b/x/y/spec", "/c"], ["a/x/y/spec", "b/x/y/spec", "c"])
    assertTitles(["/a/spec", "/x/a/spec"], ["/a/spec", "x/a/spec"])
    assertTitles(["/spec", "/a/spec"], ["/spec", "a/spec"])
    assertTitles(["/", "/w"], ["/", "w"])
  }

  /// Catches tabs on one path that grow without end, or that a third folder of the name leaves
  /// alone.
  func testTabsOnOnePathKeepOneTitle() {
    assertTitles(["/a/spec", "/a/spec/"], ["spec", "spec"])
    assertTitles(["/a/spec", "/a/spec", "/b/spec"], ["a/spec", "a/spec", "b/spec"])
  }

  /// Catches a path cut by characters. A combining mark makes one character with the slash before
  /// it, which would join two folders into one name.
  func testPathsAreCutAtTheSlashByte() {
    assertTitles(["/a/\u{301}x", "/b/\u{301}x"], ["a/\u{301}x", "b/\u{301}x"])
  }
}
