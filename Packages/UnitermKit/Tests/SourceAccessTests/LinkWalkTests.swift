import Foundation
import SourceAccess
import XCTest

/// The walk that finds which parts of a written path are links, apart from who looks.
final class LinkWalkTests: XCTestCase {
  private let real = FolderResolution.real(path: "/w/work", comparison: .exact, isFolder: true)

  private func file(_ inode: UInt64) -> FileIdentity {
    FileIdentity(device: 1, inode: inode)
  }

  /// Catches a part that changed between the open of a folder and the looks at its parts. The open
  /// went through a link that the looks no longer see, so nothing may be concluded from the two.
  func testAnOpenedFolderThatIsNotWhereTheWalkEndedConcludesNothing() throws {
    var walk = try XCTUnwrap(LinkWalk("/w/work"))

    walk.passed(file(2))
    walk.passed(file(3))

    XCTAssertEqual(walk.conclude(real, identity: file(3)), real)
    XCTAssertEqual(walk.conclude(real, identity: file(9)), .unchecked(LinkWalk.changedReason))
  }

  /// Catches the same where the looks see a link that the open did not go through.
  func testALinkTheOpenDidNotGoThroughConcludesNothing() throws {
    var walk = try XCTUnwrap(LinkWalk("/w/work"))

    walk.passed(file(2))
    walk.linked(to: ("/elsewhere", file(4)))

    XCTAssertNil(walk.next)
    XCTAssertEqual(walk.conclude(real, identity: file(3)), .unchecked(LinkWalk.changedReason))
  }

  /// Catches the parts after a link being looked for under the written path, not where it leads.
  func testThePartsAfterALinkAreLookedForWhereItLeads() throws {
    var walk = try XCTUnwrap(LinkWalk("/w/shown/work"))

    walk.passed(file(2))
    walk.linked(to: ("/elsewhere", file(4)))

    XCTAssertEqual(walk.next, "/elsewhere/work")
    XCTAssertEqual(walk.links, [LinkPart(path: "/w/shown", target: "/elsewhere")])
  }

  /// Catches a marked name joined to the link before it, so the link is never looked at as a part
  /// and an approval records no link there.
  func testAMarkedNameAfterALinkIsAPartOfItsOwn() throws {
    var walk = try XCTUnwrap(LinkWalk("/a/link/\u{301}b"))

    XCTAssertEqual(walk.next, "/a")
    walk.passed(file(2))

    XCTAssertEqual(walk.next, "/a/link")
    walk.linked(to: ("/elsewhere", file(4)))

    XCTAssertEqual(walk.next, "/elsewhere/\u{301}b")
    XCTAssertEqual(walk.links, [LinkPart(path: "/a/link", target: "/elsewhere")])
  }
}
