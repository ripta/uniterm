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
}
