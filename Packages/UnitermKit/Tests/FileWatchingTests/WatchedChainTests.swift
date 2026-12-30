import XCTest

@testable import FileWatching

final class WatchedChainTests: XCTestCase {
  /// Catches a `..` in a link's target dropped behind a name that was not looked at, which names
  /// another folder when that name is a link.
  func testAParentIsDroppedOnlyBehindNamesKnownToBeNoLink() {
    XCTAssertEqual(
      WatchedChain.follow("../c", in: ["a", "b"], then: []),
      .init(next: ["a", "c"], rest: []))
    XCTAssertEqual(
      WatchedChain.follow("d/../c", in: ["a"], then: []),
      .init(next: ["a", "d"], rest: ["..", "c"]))
    XCTAssertEqual(
      WatchedChain.follow("/e/./f", in: ["a"], then: ["g"]),
      .init(next: ["e", "f", "g"], rest: []))
    XCTAssertEqual(
      WatchedChain.follow("../../..", in: ["a"], then: ["g"]), .init(next: ["g"], rest: []))
  }

  /// Catches a cut by characters, which joins two names where the second starts with a combining
  /// mark, and reads a link's target in `/` that starts with one as relative.
  func testNamesAreCutAtTheSlashByte() {
    XCTAssertEqual(WatchedChain.components("/a/\u{301}b"), ["a", "\u{301}b"])
    XCTAssertEqual(
      WatchedChain.follow("/\u{301}t", in: ["a"], then: []), .init(next: ["\u{301}t"], rest: []))
  }
}
